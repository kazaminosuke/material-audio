// SPDX-License-Identifier: GPL-3.0-or-later
#include "app/Paths.h"
#include "app/Settings.h"
#include "library/LocalLibrary.h"

#include <QDir>
#include <QFile>
#include <QSettings>
#include <QTemporaryDir>
#include <QTest>

using namespace swiftify;

// Separate process: QSettings::setPath changes where all default-constructed
// settings look, including their organisation and system fallbacks.
class StorageTest : public QObject {
    Q_OBJECT
private slots:
    void displayRenameKeepsTheSameProfileInBothDirections()
    {
        QTemporaryDir home;
        QVERIFY(home.isValid());
        const QString config = home.filePath("config");
        const QString system = home.filePath("etc");
        const QString data = home.filePath("data");
        const QString cache = home.filePath("cache");
        QVERIFY(qputenv("XDG_CONFIG_HOME", QFile::encodeName(config)));
        QVERIFY(qputenv("XDG_CONFIG_DIRS", QFile::encodeName(system)));
        QVERIFY(qputenv("XDG_DATA_HOME", QFile::encodeName(data)));
        QVERIFY(qputenv("XDG_CACHE_HOME", QFile::encodeName(cache)));
        QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, config);
        QSettings::setPath(QSettings::IniFormat, QSettings::SystemScope, system);

        const QString ini = config + "/Swiftify/Swiftify.ini";
        const QString library = data + "/Swiftify";
        QString playlistId;
        QString uri;
        {
            QSettings defaults(system + "/Swiftify/Swiftify.ini", QSettings::IniFormat);
            defaults.setValue("systemPreference", true);
            Settings old(ini);
            old.setWindowControlsOnRight(true);
            LocalLibrary files(&old, nullptr, library);
            playlistId = files.createPlaylist("Test", {}, {}, {}).id;
            const QString track = QFINDTESTDATA("../native-audio/tests/audio/two-tones.opus");
            QVERIFY(!track.isEmpty());
            files.addFiles(playlistId, {QUrl::fromLocalFile(track)});
            QTRY_VERIFY(!files.isCopying());
            QCOMPARE(files.songsOf(playlistId).size(), 1);
            uri = files.songsOf(playlistId).first().uri;
        }

        // Even a pre-existing folder with the display name must not hide
        // the library or split future edits between two profiles.
        QVERIFY(QDir().mkpath(data + "/material-audio"));
        QCOMPARE(paths::dataDirectory(), library);
        QCOMPARE(paths::cacheDirectory(), cache + "/Swiftify");
        QCOMPARE(paths::logDirectory(), library + "/logs");
        {
            Settings current(nullptr);
            QVERIFY(current.windowControlsOnRight());
            QVERIFY(current.value("systemPreference").toBool());
            LocalLibrary files(&current);
            QVERIFY(!files.isCopying());
            QTRY_VERIFY(!files.isScanning());
            QCOMPARE(files.songsOf(playlistId).size(), 1);
            // The URI also identifies attached lyrics, offsets and resume points.
            QCOMPARE(files.songsOf(playlistId).first().uri, uri);
            current.setWindowControlsOnRight(false);
        }
        QSettings rollback(ini, QSettings::IniFormat);
        QVERIFY(rollback.contains("windowControlsOnRight"));
        QVERIFY(!rollback.value("windowControlsOnRight").toBool());
    }
};

QTEST_GUILESS_MAIN(StorageTest)
#include "tst_storage.moc"
