/*
 * Swiftify, a spotify player for desktop
 * Copyright (C) 2026  shred0s
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

#include "app/Paths.h"

#include <QDir>
#include <QDirIterator>
#include <QElapsedTimer>
#include <QFile>
#include <QFileInfo>
#include <QLoggingCategory>
#include <QSettings>
#include <QStandardPaths>
#include <QStorageInfo>
#include <QTemporaryDir>

#include <vector>

#ifdef Q_OS_WIN
#include <windows.h>
#else
#include <unistd.h>
#endif

namespace swiftify::paths {

Q_LOGGING_CATEGORY(lcPaths, "swiftify.paths")

namespace {

QString ensured(const QString &path)
{
    QDir().mkpath(path);
    return path;
}

QString under(QStandardPaths::StandardLocation location, const char *name)
{
    return QStandardPaths::writableLocation(location) + u'/' + QLatin1StringView(name);
}

/// where QSettings would keep an organisation's and application's ini file
/// (it knows each platform's folder and file extension)
QString iniFile(const char *name)
{
    const QString both = QLatin1StringView(name);
    return QSettings(QSettings::IniFormat, QSettings::UserScope, both, both).fileName();
}

QString legacySettingsFile() { return iniFile(kLegacyStorageName); }
QString currentSettingsFile() { return iniFile(kStorageName); }

QString stagingPrefix() { return QStringLiteral(".%1-migration-").arg(QLatin1StringView(kStorageName)); }

/// copies of an earlier start that stopped halfway (a crash or power cut);
/// only ours, named after the folder they were for
void removeAbandonedCopies(const QString &parent, const QString &target)
{
    const QString prefix = stagingPrefix() + QFileInfo(target).fileName() + u'-';
    const auto entries = QDir(parent).entryInfoList({prefix + u'*'}, QDir::Dirs | QDir::Hidden | QDir::NoDotAndDotDot | QDir::NoSymLinks);
    for (const QFileInfo &entry : entries) {
        if (QDir(entry.absoluteFilePath()).removeRecursively()) {
            qCInfo(lcPaths) << "removed an unfinished copy" << entry.absoluteFilePath();
        }
    }
}

/// a downloaded model: gigabytes that are never written again once whole, so
/// shared with Swiftify's folder rather than copied (a partial download is
/// still appended to, so it is copied)
bool shareable(const QString &relative)
{
    return relative.startsWith(QStringLiteral("models/")) && !relative.endsWith(QStringLiteral(".part"));
}

/// another name for the file `from` at `to`, on the same volume
bool hardLink(const QString &from, const QString &to)
{
#ifdef Q_OS_WIN
    return CreateHardLinkW(reinterpret_cast<LPCWSTR>(QDir::toNativeSeparators(to).utf16()),
                           reinterpret_cast<LPCWSTR>(QDir::toNativeSeparators(from).utf16()), nullptr);
#else
    return ::link(QFile::encodeName(from).constData(), QFile::encodeName(to).constData()) == 0;
#endif
}

/// what is in `source`, copied into the empty folder `destination`. symbolic
/// links are made again as links, never followed out of the folder.
bool copyContents(const QString &source, const QString &destination, QString *problem)
{
    const QDir from(source);
    struct Folder { QString path; QFile::Permissions permissions; };
    std::vector<Folder> folders{{destination, QFileInfo(source).permissions()}};
    QDirIterator entries(source, QDir::AllEntries | QDir::Hidden | QDir::System | QDir::NoDotAndDotDot,
                         QDirIterator::Subdirectories);
    while (entries.hasNext()) {
        entries.next();
        const QFileInfo entry = entries.fileInfo();
        const QString relative = from.relativeFilePath(entry.filePath());
        const QString copy = destination + u'/' + relative;
#ifndef Q_OS_WIN
        if (entry.isSymLink()) {
            if (!QFile::link(entry.symLinkTarget(), copy)) {
                *problem = QStringLiteral("could not link ") + copy;
                return false;
            }
            continue;
        }
#endif
        if (entry.isDir()) {
            if (!QDir().mkpath(copy)) {
                *problem = QStringLiteral("could not create ") + copy;
                return false;
            }
            folders.push_back({copy, entry.permissions()});
        } else if (!entry.isFile()) {
            // a socket (the single-instance one may live here) or a pipe: nothing to keep
            qCInfo(lcPaths) << "not copying" << entry.filePath() << "as it is not a file";
        } else if (shareable(relative) && hardLink(entry.filePath(), copy)) {
            continue;
        } else if (!QFile::copy(entry.filePath(), copy)) {
            *problem = QStringLiteral("could not copy ") + entry.filePath();
            return false;
        } else {
            QFile::setPermissions(copy, entry.permissions());
            // caches judge their age by it, so a copy must not look newer
            QFile copied(copy);
            if (copied.open(QIODevice::ReadOnly)) {
                copied.setFileTime(entry.lastModified(), QFileDevice::FileModificationTime);
            }
        }
    }
    // private folders stay private (QTemporaryDir made the top one 0700)
    for (const Folder &folder : folders) QFile::setPermissions(folder.path, folder.permissions);
    return true;
}

/// what copying `folder` takes, leaving out the models that are shared
qint64 sizeOf(const QString &folder)
{
    const QDir from(folder);
    qint64 total = 0;
    QDirIterator files(folder, QDir::Files | QDir::Hidden | QDir::System | QDir::NoSymLinks, QDirIterator::Subdirectories);
    while (files.hasNext()) {
        files.next();
        if (!shareable(from.relativeFilePath(files.filePath()))) total += files.fileInfo().size();
    }
    return total;
}

QString describe(Migration outcome)
{
    switch (outcome) {
    case Migration::NothingToCopy: return QStringLiteral("nothing to copy");
    case Migration::AlreadyThere: return QStringLiteral("already there");
    case Migration::Copied: return QStringLiteral("copied");
    case Migration::Failed: return QStringLiteral("failed, using the old folder");
    }
    return {};
}

} // namespace

QString resolved(const QString &legacy, const QString &current)
{
    if (QFileInfo::exists(current) || !QFileInfo::exists(legacy)) return current;
    return legacy;
}

QString dataDirectory()
{
    return ensured(resolved(under(QStandardPaths::GenericDataLocation, kLegacyStorageName),
                            under(QStandardPaths::GenericDataLocation, kStorageName)));
}

QString cacheDirectory()
{
    // moved, not copied (see migrateLegacyStorage), and never read from the
    // old folder: whatever is missing is fetched again
    return ensured(under(QStandardPaths::GenericCacheLocation, kStorageName));
}

QString logDirectory()
{
    // logging starts before the copy: the run keeps the folder it began in
    static const QString directory = dataDirectory() + QStringLiteral("/logs");
    return ensured(directory);
}

QString logFilePath()
{
    return logDirectory() + QStringLiteral("/material-audio.log");
}

QString settingsFilePath()
{
    return resolved(legacySettingsFile(), currentSettingsFile());
}

Migration copyLegacyDirectory(const QString &legacy, const QString &target,
                              const std::function<bool(const QString &staging)> &beforeCommit)
{
    if (QFileInfo::exists(target)) return Migration::AlreadyThere;
    const QFileInfo old(legacy);
    if (!old.isDir()) return Migration::NothingToCopy;

    const QString parent = QFileInfo(target).absolutePath();
    if (!QDir().mkpath(parent)) {
        qCWarning(lcPaths) << "could not create" << parent << "to copy" << legacy;
        return Migration::Failed;
    }
    removeAbandonedCopies(parent, target);

    const qint64 needed = sizeOf(legacy);
    const QStorageInfo volume(parent);
    // a margin, so the copy never fills the disk the person's other things are on
    constexpr qint64 margin = 64ll * 1024 * 1024;
    if (volume.isValid() && volume.bytesAvailable() >= 0 && volume.bytesAvailable() < needed + margin) {
        qCWarning(lcPaths) << "not enough free space to copy" << legacy << "needs" << needed
                           << "bytes, has" << volume.bytesAvailable();
        return Migration::Failed;
    }

    // removed with whatever it holds unless it becomes `target`
    QTemporaryDir staging(parent + u'/' + stagingPrefix() + QFileInfo(target).fileName() + QStringLiteral("-XXXXXX"));
    if (!staging.isValid()) {
        qCWarning(lcPaths) << "could not make a folder beside" << target << staging.errorString();
        return Migration::Failed;
    }
    QString problem;
    if (!copyContents(legacy, staging.path(), &problem)) {
        qCWarning(lcPaths) << "copying" << legacy << "stopped:" << problem;
        return Migration::Failed;
    }
    if (beforeCommit && !beforeCommit(staging.path())) {
        qCWarning(lcPaths) << "copying" << legacy << "was abandoned before it was finished";
        return Migration::Failed;
    }
    // one rename: `target` is either missing or complete, never half there.
    // it never replaces a folder that appeared meanwhile
    if (QFileInfo::exists(target)) return Migration::AlreadyThere;
    if (!QDir().rename(staging.path(), target)) {
        if (QFileInfo::exists(target)) return Migration::AlreadyThere;
        qCWarning(lcPaths) << "could not move the copy of" << legacy << "to" << target;
        return Migration::Failed;
    }
    staging.setAutoRemove(false);
    return Migration::Copied;
}

QStringList migrateLegacyStorage()
{
    QStringList report;
    const auto record = [&report](const char *what, const QString &legacy, const QString &target, Migration outcome) {
        const QString line = QStringLiteral("%1: %2 -> %3: %4")
                                 .arg(QLatin1StringView(what), legacy, target, describe(outcome));
        if (outcome == Migration::Failed) qCWarning(lcPaths).noquote() << line;
        else if (outcome == Migration::Copied) qCInfo(lcPaths).noquote() << line;
        report.append(line);
    };
    QElapsedTimer timer;
    timer.start();

    // settings: the whole folder, with its file given the new name in the copy
    const QString legacyFile = legacySettingsFile();
    const QString currentFile = currentSettingsFile();
    const QString legacyConfig = QFileInfo(legacyFile).absolutePath();
    const QString currentConfig = QFileInfo(currentFile).absolutePath();
    Migration settings = Migration::AlreadyThere;
    if (QFileInfo::exists(currentFile)) {
        settings = Migration::AlreadyThere;
    } else if (!QFileInfo::exists(legacyFile)) {
        settings = Migration::NothingToCopy;
    } else if (QFileInfo::exists(currentConfig)) {
        // a folder without the file: copy the file alone, beside it, then rename
        const QString partial = currentFile + QStringLiteral(".migrating");
        QFile::remove(partial);
        settings = QFile::copy(legacyFile, partial) && QFile::rename(partial, currentFile)
            ? Migration::Copied : Migration::Failed;
        QFile::remove(partial);
    } else {
        settings = copyLegacyDirectory(legacyConfig, currentConfig, [&](const QString &staging) {
            const QString copied = staging + u'/' + QFileInfo(legacyFile).fileName();
            const QString renamed = staging + u'/' + QFileInfo(currentFile).fileName();
            return copied == renamed || QFile::rename(copied, renamed);
        });
    }
    record("settings", legacyFile, currentFile, settings);

    const QString legacyData = under(QStandardPaths::GenericDataLocation, kLegacyStorageName);
    const QString currentData = under(QStandardPaths::GenericDataLocation, kStorageName);
    record("data", legacyData, currentData, copyLegacyDirectory(legacyData, currentData));

    // the cache holds nothing that cannot be fetched again, and may be large:
    // it is moved, which takes no time or space, and is left behind if it
    // cannot be (it is then started anew)
    const QString legacyCache = under(QStandardPaths::GenericCacheLocation, kLegacyStorageName);
    const QString currentCache = under(QStandardPaths::GenericCacheLocation, kStorageName);
    Migration cache = Migration::NothingToCopy;
    if (QFileInfo::exists(currentCache)) cache = Migration::AlreadyThere;
    else if (QFileInfo(legacyCache).isDir()) cache = QDir().rename(legacyCache, currentCache) ? Migration::Copied : Migration::Failed;
    record("cache", legacyCache, currentCache, cache);
    if (timer.elapsed() > 1000) qCInfo(lcPaths) << "copying Swiftify's folders took" << timer.elapsed() << "ms";
    return report;
}

} // namespace swiftify::paths
