// SPDX-License-Identifier: GPL-3.0-or-later
#include "app/Paths.h"

#include <QDir>
#include <QStandardPaths>

#ifdef Q_OS_LINUX
#include <QCryptographicHash>
#include <QFile>
#include <QFileInfo>
#include <QLockFile>
#include <QStorageInfo>
#include <QTemporaryDir>

#include <atomic>
#include <cerrno>
#include <cstdio>
#include <dirent.h>
#include <fcntl.h>
#include <memory>
#include <optional>
#include <sys/stat.h>
#include <unistd.h>
#include <utility>
#endif

namespace swiftify::paths {
namespace {

#ifdef Q_OS_LINUX
// Only the primary process selects a profile, before launching any workers.
// Looking up a missing lyric never falls back to a detached legacy copy.
std::atomic<bool> useCurrent{false};

const QString marker = QStringLiteral("/.content-v1");
const QString edits = QStringLiteral("/lyrics");
const QString playlists = QStringLiteral("/smart-playlists.json");

enum class Kind { Absent, File, Directory, Other };

Kind kind(const QString &path, struct stat *info = nullptr)
{
    struct stat local{};
    if (!info) info = &local;
    if (::lstat(QFile::encodeName(path).constData(), info) != 0)
        return errno == ENOENT ? Kind::Absent : Kind::Other;
    if (S_ISREG(info->st_mode)) return Kind::File;
    if (S_ISDIR(info->st_mode)) return Kind::Directory;
    return Kind::Other;
}

struct Inventory {
    QStringList names;
    QByteArray signature;
    qint64 bytes = 0;
};

// Read only the two stores that have no path identity of their own. Never
// mistake a directory that could not be enumerated for an empty directory.
std::optional<Inventory> inspect(const QString &source)
{
    Inventory result;
    const auto root = kind(source);
    if (root != Kind::Absent && root != Kind::Directory) return {};
    if (kind(source + playlists) != Kind::Absent) result.names.append(playlists);
    const QString lyrics = source + edits;
    if (kind(lyrics) != Kind::Absent) {
        if (kind(lyrics) != Kind::Directory) return {};
        const auto close = [](DIR *dir) { ::closedir(dir); };
        std::unique_ptr<DIR, decltype(close)> dir(::opendir(QFile::encodeName(lyrics).constData()));
        if (!dir) return {};
        for (;;) {
            errno = 0;
            auto *entry = ::readdir(dir.get());
            if (!entry) {
                if (errno) return {};
                break;
            }
            const QByteArray name(entry->d_name);
            if (name == "." || name == "..") continue;
            const auto decoded = QFile::decodeName(name);
            if (QFile::encodeName(decoded) != name || result.names.size() >= 100000) return {};
            result.names.append(edits + u'/' + decoded);
        }
    }
    result.names.sort();
    // Compare the legacy inventory on subsequent launches, not the two
    // live trees. New edits in Material Audio are expected to be different.
    QCryptographicHash signature(QCryptographicHash::Sha256);
    for (const QString &relative : std::as_const(result.names)) {
        struct stat st{};
        if (kind(source + relative, &st) != Kind::File || st.st_size < 0
            || st.st_size > 64LL * 1024 * 1024) return {};
        result.bytes += st.st_size;
        signature.addData(QFile::encodeName(relative) + '\0' + QByteArray::number(qint64(st.st_ino)) + ':'
            + QByteArray::number(qint64(st.st_size)) + ':' + QByteArray::number(qint64(st.st_ctim.tv_sec))
            + ':' + QByteArray::number(qint64(st.st_ctim.tv_nsec)) + '\n');
    }
    result.signature = signature.result().toHex();
    return result;
}

bool writeNew(const QString &path, const QByteArray &bytes)
{
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::NewOnly, QFile::ReadOwner | QFile::WriteOwner)
        || file.write(bytes) != bytes.size() || !file.flush() || ::fsync(file.handle()) != 0) return false;
    file.close();
    return file.open(QIODevice::ReadOnly) && file.read(bytes.size() + 1) == bytes && file.error() == QFile::NoError;
}

bool privateDirectory(const QString &path)
{
    struct stat st{};
    return kind(path, &st) == Kind::Directory && st.st_uid == ::geteuid() && (st.st_mode & 0077) == 0;
}

QByteArray origin(const QString &path)
{
    if (!privateDirectory(path) || kind(path + marker) != Kind::File) return {};
    QFile file(path + marker);
    if (!file.open(QIODevice::ReadOnly)) return {};
    const auto bytes = file.read(65);
    return bytes.size() == 64 && QByteArray::fromHex(bytes).toHex() == bytes ? bytes : QByteArray{};
}

bool publish(QTemporaryDir &dir, const QString &target)
{
    // Same parent, same volume, and no replacement even of an empty folder.
    if (::renameat2(AT_FDCWD, QFile::encodeName(dir.path()).constData(),
                    AT_FDCWD, QFile::encodeName(target).constData(), RENAME_NOREPLACE) != 0) return false;
    dir.setAutoRemove(false);
    return true;
}

bool migrate(const QString &source, const QString &target, const QString &backup, const Inventory &files)
{
    const QString parent = QFileInfo(target).absolutePath();
    const QStorageInfo disk(parent);
    if (!disk.isValid() || disk.bytesAvailable() < 2 * files.bytes + 64LL * 1024 * 1024) return false;
    QTemporaryDir saved(parent + QStringLiteral("/.material-audio-save-XXXXXX"));
    QTemporaryDir active(parent + QStringLiteral("/.material-audio-copy-XXXXXX"));
    if (!saved.isValid() || !active.isValid() || !privateDirectory(saved.path()) || !privateDirectory(active.path()))
        return false;
    if (!QDir().mkdir(saved.path() + edits) || !QDir().mkdir(active.path() + edits)) return false;
    for (const QString &relative : files.names) {
        QFile sourceFile(source + relative);
        if (!sourceFile.open(QIODevice::ReadOnly)) return false;
        const auto size = sourceFile.size();
        if (size < 0 || size > 64LL * 1024 * 1024) return false;
        const auto bytes = sourceFile.read(size + 1);
        if (sourceFile.error() != QFile::NoError || bytes.size() != size
            || !writeNew(saved.path() + relative, bytes) || !writeNew(active.path() + relative, bytes)) return false;
    }
    const auto after = inspect(source);
    if (!after || files.signature != after->signature) return false;
    if (!writeNew(saved.path() + marker, files.signature) || !writeNew(active.path() + marker, files.signature))
        return false;
    // If interrupted between these commits, the snapshot remains and signals
    // that a missing active directory must NOT be reconstructed automatically.
    return publish(saved, backup) && publish(active, target);
}
#endif

} // namespace

ContentStorage prepareContentStorage()
{
#ifdef Q_OS_LINUX
    useCurrent = false;
    const QString base = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation);
    if (base.isEmpty() || !QDir().mkpath(base)) return ContentStorage::Legacy;
    QLockFile lock(base + QStringLiteral("/.material-audio-content.lock"));
    if (!lock.tryLock(0)) return lock.error() == QLockFile::LockFailedError
        ? ContentStorage::Busy : ContentStorage::Legacy;
    const QString source = base + QStringLiteral("/Swiftify");
    const QString target = base + QStringLiteral("/material-audio");
    const QString backup = base + QStringLiteral("/.material-audio-backup-v1");
    if (kind(target) != Kind::Absent) {
        const auto initial = origin(target);
        if (initial.isEmpty()) return ContentStorage::Legacy;
        useCurrent = true;
        const auto legacy = inspect(source);
        return legacy && legacy->signature == initial && origin(backup) == initial
            ? ContentStorage::Ready : ContentStorage::Changed;
    }
    if (kind(backup) != Kind::Absent) return ContentStorage::Legacy;
    const auto files = inspect(source);
    if (!files || !migrate(source, target, backup, *files)) return ContentStorage::Legacy;
    useCurrent = true;
#endif
    return ContentStorage::Ready;
}

QString contentDirectory()
{
    const QString root = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation);
    if (root.isEmpty()) return {};
#ifdef Q_OS_LINUX
    if (useCurrent) return root + QStringLiteral("/material-audio");
#endif
    return root + QStringLiteral("/Swiftify");
}

} // namespace swiftify::paths
