// SPDX-License-Identifier: GPL-3.0-or-later
#include "app/LauncherIcon.h"

#include <QByteArray>
#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QSaveFile>

namespace swiftify::launcherIcon {
namespace {

constexpr auto managedKey = "X-Swiftify-Install=user";
constexpr auto overrideKey = "X-MaterialAudio-IconOverride=true";
constexpr auto digestKey = "X-MaterialAudio-IconDigest=";

struct DesktopEntry {
    QList<QByteArray> lines;
    qsizetype icon{-1};
    qsizetype header{-1};
    qsizetype digest{-1};
    bool managed{false};
    bool override{false};
    bool stableExec{false};
    bool hasTryExec{false};
    bool branded{false};
};

DesktopEntry readEntry(const QString &fileName)
{
    QFile file(fileName);
    DesktopEntry entry;
    if (!file.open(QIODevice::ReadOnly) || file.size() > 64 * 1024) return entry;
    entry.lines = file.readAll().replace("\r\n", "\n").split('\n');
    bool inMain = false;
    for (qsizetype i = 0; i < entry.lines.size(); ++i) {
        const QByteArray &line = entry.lines.at(i);
        if (line == "[Desktop Entry]") {
            if (entry.header != -1) return {};
            entry.header = i;
            inMain = true;
        } else if (line.startsWith('[')) {
            inMain = false; // never touch Icons in Desktop Actions
        } else if (inMain) {
            if (line.startsWith("Icon=")) {
                if (entry.icon != -1) return {};
                entry.icon = i;
                entry.branded = line == "Icon=material-audio" || line == "Icon=material-audio-alternate";
            }
            if (line.startsWith(digestKey)) {
                if (entry.digest != -1) return {};
                entry.digest = i;
            }
            entry.hasTryExec |= line.startsWith("TryExec=");
            entry.managed |= line == managedKey;
            entry.override |= line == overrideKey;
            entry.stableExec |= line == "Exec=swiftify";
        }
    }
    return entry;
}

QByteArray hash(const QList<QByteArray> &lines)
{
    return QCryptographicHash::hash(lines.join('\n'), QCryptographicHash::Sha256).toHex();
}

bool pristineOverride(const DesktopEntry &entry)
{
    if (!entry.override || entry.managed || entry.digest < 0) return false;
    auto lines = entry.lines;
    const auto stored = lines.takeAt(entry.digest).mid(qsizetype(sizeof("X-MaterialAudio-IconDigest=") - 1));
    return stored == hash(lines);
}

Result write(const QString &target, const DesktopEntry &entry)
{
    QSaveFile file(target);
    if (!file.open(QIODevice::WriteOnly)) return Result::WriteFailed;
    const auto body = entry.lines.join('\n');
    if (file.write(body) != body.size() || !file.commit()) return Result::WriteFailed;
    return Result::Applied;
}

} // namespace

QString resource(bool alternate)
{
    return alternate
        ? QStringLiteral("qrc:/qt/qml/Swiftify/resources/material-audio-alternate.png")
        : QStringLiteral("qrc:/qt/qml/Swiftify/resources/swiftify-icon.png");
}

Result applyLinux(bool alternate, const QString &userData, const QStringList &dataDirs)
{
    if (!QDir::isAbsolutePath(userData)) return Result::NotRegistered;
    const auto suffix = QStringLiteral("/applications/swiftify.desktop");
    const QString target = QDir::cleanPath(userData + suffix);
    const QFileInfo localFile(target);
    if (localFile.isSymLink() || (localFile.exists() && !localFile.isFile())) return Result::Unmanaged;
    DesktopEntry local;
    if (localFile.exists()) {
        local = readEntry(target);
        if (local.icon < 0 || (!local.managed && !local.override)) return Result::Unmanaged;
        if (!local.branded) return Result::NotRegistered;
    }

    DesktopEntry system;
    if (!local.managed) {
        for (const QString &root : dataDirs) {
            const auto path = QDir::cleanPath(root + suffix);
            if (!QDir::isAbsolutePath(root) || path == target || !QFileInfo(path).isFile()) continue;
            system = readEntry(path);
            break; // obey XDG priority; do not silently use a lower-priority launcher
        }
        if (!local.override && (!system.stableExec || !system.branded)) return Result::NotRegistered;
        // Only remove unedited generated files, even if a package update has
        // replaced or removed the original desktop entry in the meantime.
        if (!alternate && pristineOverride(local))
            return QFile::remove(target) ? Result::Applied : Result::WriteFailed;
    }

    if (!localFile.exists() && !alternate) return Result::Applied;
    const bool useTemplate = !localFile.exists()
        || (pristineOverride(local) && system.stableExec && system.branded);
    DesktopEntry updated = useTemplate ? system : local;
    updated.lines[updated.icon] = alternate ? "Icon=material-audio-alternate" : "Icon=material-audio";
    if (useTemplate) {
        const auto insertAt = updated.header + 1;
        updated.lines.insert(insertAt, overrideKey);
        if (!updated.hasTryExec) updated.lines.insert(insertAt + 1, "TryExec=swiftify");
        const auto digest = hash(updated.lines);
        updated.lines.insert(insertAt + 1, digestKey + digest);
    }
    if (!QDir().mkpath(QFileInfo(target).absolutePath())) return Result::WriteFailed;
    return write(target, updated);
}

} // namespace swiftify::launcherIcon
