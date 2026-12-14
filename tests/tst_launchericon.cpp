// SPDX-License-Identifier: GPL-3.0-or-later
#include "app/LauncherIcon.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QImage>
#include <QTemporaryDir>
#include <QtTest>

using namespace swiftify;

namespace {
const auto entry = QByteArray("[Desktop Entry]\nType=Application\nName=Material Audio\n"
                              "Exec=swiftify\nIcon=material-audio\nActions=PlayPause;\n"
                              "[Desktop Action PlayPause]\nName=Play\n"
                              "Exec=swiftify --play-pause\nIcon=media-playback-start\n");
QString desktop(const QString &dir) { return dir + QStringLiteral("/applications/swiftify.desktop"); }
bool write(const QString &path, const QByteArray &body)
{
    if (!QDir().mkpath(QFileInfo(path).absolutePath())) return false;
    QFile file(path);
    return file.open(QIODevice::WriteOnly | QIODevice::Truncate) && file.write(body) == body.size();
}
QByteArray read(const QString &path)
{
    QFile file(path);
    return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray();
}
}

class LauncherIconTest : public QObject {
    Q_OBJECT
private slots:
    void linuxResourcesUseTransparentSquircle()
    {
        for (const bool alternate : {false, true}) {
            const QImage img(launcherIcon::resource(alternate).mid(3));
            QVERIFY(!img.isNull());
            QCOMPARE(img.size(), QSize(256, 256));
            QVERIFY(img.hasAlphaChannel());
            for (const QPoint p : {QPoint(0, 0), QPoint(255, 0), QPoint(0, 255), QPoint(255, 255)}) {
                QCOMPARE(img.pixelColor(p).alpha(), 0);
            }
            QCOMPARE(img.pixelColor(128, 128).alpha(), 255);
        }
    }

    void systemEntryCanBeRestored()
    {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        const auto user = temp.filePath("user");
        const auto distro = temp.filePath("distro");
        QVERIFY(write(desktop(distro), entry));
        const QStringList places{user, distro};
        QCOMPARE(launcherIcon::applyLinux(true, user, places), launcherIcon::Result::Applied);
        const auto first = read(desktop(user));
        QVERIFY(first.contains("Icon=material-audio-alternate\n"));
        QVERIFY(first.contains("Icon=media-playback-start\n"));
        QCOMPARE(read(desktop(distro)), entry);
        auto updated = entry;
        updated.replace("Name=Material Audio", "Name=Material Audio (new package)");
        QVERIFY(write(desktop(distro), updated));
        QCOMPARE(launcherIcon::applyLinux(false, user, places), launcherIcon::Result::Applied);
        QVERIFY(!QFile::exists(desktop(user)));
    }

    void preservesLocalInstallationAndDesktopActions()
    {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        auto local = entry;
        local.replace("[Desktop Entry]\n", "[Desktop Entry]\nX-Swiftify-Install=user\n");
        local.replace("Exec=swiftify", "Exec=\"/example with space/bin/swiftify\"");
        QVERIFY(write(desktop(temp.path()), local));
        QCOMPARE(launcherIcon::applyLinux(true, temp.path(), {}), launcherIcon::Result::Applied);
        auto expected = local;
        expected.replace("Icon=material-audio\n", "Icon=material-audio-alternate\n");
        QCOMPARE(read(desktop(temp.path())), expected);
        QCOMPARE(launcherIcon::applyLinux(false, temp.path(), {}), launcherIcon::Result::Applied);
        QCOMPARE(read(desktop(temp.path())), local);
    }

    void leavesUnmanagedEntryAndSymlinkUntouched()
    {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        QVERIFY(write(desktop(temp.path()), entry));
        QCOMPARE(launcherIcon::applyLinux(true, temp.path(), {}), launcherIcon::Result::Unmanaged);
        QCOMPARE(read(desktop(temp.path())), entry);
        QVERIFY(QFile::remove(desktop(temp.path())));
        const auto peer = temp.filePath("other.desktop");
        QVERIFY(write(peer, entry));
        if (QFile::link(peer, desktop(temp.path())) && QFileInfo(desktop(temp.path())).isSymLink()) {
            QCOMPARE(launcherIcon::applyLinux(true, temp.path(), {}), launcherIcon::Result::Unmanaged);
            QCOMPARE(read(peer), entry);
        }
    }

    void preservesCustomEditsToCreatedOverride()
    {
        QTemporaryDir temp;
        const auto user = temp.filePath("user");
        const auto distro = temp.filePath("distro");
        QVERIFY(write(desktop(distro), entry));
        const QStringList places{user, distro};
        QCOMPARE(launcherIcon::applyLinux(true, user, places), launcherIcon::Result::Applied);
        auto changed = read(desktop(user));
        changed.replace("Name=Material Audio", "Name=My player");
        QVERIFY(write(desktop(user), changed));
        QCOMPARE(launcherIcon::applyLinux(false, user, places), launcherIcon::Result::Applied);
        const auto now = read(desktop(user));
        QVERIFY(now.contains("Name=My player\n"));
        QVERIFY(now.contains("Icon=material-audio\n"));
    }

    void noRegisteredLauncher()
    {
        QTemporaryDir temp;
        QCOMPARE(launcherIcon::applyLinux(true, temp.path(), {}), launcherIcon::Result::NotRegistered);
        QVERIFY(!QFile::exists(desktop(temp.path())));
    }

    void oldOrUpstreamEntriesAreNotShadowed()
    {
        QTemporaryDir temp;
        const auto user = temp.filePath("user");
        const auto distro = temp.filePath("distro");
        QByteArray legacy = entry;
        legacy.replace("Name=Material Audio", "Name=Swiftify");
        legacy.replace("Icon=material-audio\n", "Icon=swiftify\n");
        QVERIFY(write(desktop(distro), legacy));
        QCOMPARE(launcherIcon::applyLinux(true, user, {user, distro}), launcherIcon::Result::NotRegistered);
        QVERIFY(!QFile::exists(desktop(user)));

        legacy.replace("[Desktop Entry]\n", "[Desktop Entry]\nX-Swiftify-Install=user\n");
        QVERIFY(write(desktop(user), legacy));
        QCOMPARE(launcherIcon::applyLinux(true, user, {}), launcherIcon::Result::NotRegistered);
        QCOMPARE(read(desktop(user)), legacy);
    }

    void unableToWriteOverride()
    {
        QTemporaryDir temp;
        const auto user = temp.filePath("user");
        const auto distro = temp.filePath("distro");
        QVERIFY(write(desktop(distro), entry));
        QVERIFY(write(user + "/applications", "not a directory"));
        QCOMPARE(launcherIcon::applyLinux(true, user, {user, distro}), launcherIcon::Result::WriteFailed);
        QCOMPARE(read(desktop(distro)), entry);
    }

    void malformedEntryIsNotModified()
    {
        QTemporaryDir temp;
        auto malformed = entry;
        malformed.replace("Icon=material-audio\n", "Icon=material-audio\nIcon=other\n");
        QVERIFY(write(desktop(temp.path()), malformed));
        QCOMPARE(launcherIcon::applyLinux(true, temp.path(), {}), launcherIcon::Result::Unmanaged);
        QCOMPARE(read(desktop(temp.path())), malformed);
    }
};
QTEST_GUILESS_MAIN(LauncherIconTest)
#include "tst_launchericon.moc"
