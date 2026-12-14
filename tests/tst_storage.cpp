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

    void trailingSlashPreservesExistingAndNewPlaylistCopies()
    {
        QTemporaryDir home;
        QVERIFY(home.isValid());
        const auto root = home.filePath("data");
        const auto library = root + "/Swiftify";
        const auto first = QUrl::fromLocalFile(QFINDTESTDATA("../native-audio/tests/audio/two-tones.opus"));
        const auto second = QUrl::fromLocalFile(QFINDTESTDATA("../native-audio/tests/audio/two-tones.webm"));
        Settings settings(home.filePath("settings.ini"));
        QString id, original, added;
        {
            LocalLibrary files(&settings, nullptr, library);
            id = files.createPlaylist("Test", {}, {}, {}).id;
            files.addFiles(id, {first});
            QTRY_VERIFY(!files.isCopying());
            QCOMPARE(files.songsOf(id).size(), 1);
            original = files.songsOf(id).first().uri;
        }

        // Older builds concatenated a slash even when XDG_DATA_HOME
        // already had one, in both the playlist URIs and the copies index.
        QFile manifest(library + "/local-playlists.json");
        QVERIFY(manifest.open(QIODevice::ReadOnly));
        auto bytes = manifest.readAll();
        manifest.close();
        QCOMPARE(bytes.count("/Swiftify/local-playlist-tracks/"), 2);
        bytes.replace("/Swiftify/local-playlist-tracks/", "//Swiftify/local-playlist-tracks/");
        QVERIFY(manifest.open(QIODevice::WriteOnly));
        QCOMPARE(manifest.write(bytes), bytes.size());
        manifest.close();

        QVERIFY(qputenv("XDG_DATA_HOME", QFile::encodeName(root + '/')));
        QVERIFY(qputenv("XDG_CACHE_HOME", QFile::encodeName(home.filePath("cache"))));
        {
            LocalLibrary files(&settings);
            QVERIFY(!files.isCopying());
            QTRY_VERIFY(!files.isScanning());
            QCOMPARE(files.songsOf(id).size(), 1);
            QCOMPARE(files.songsOf(id).first().uri, original);
            files.addFiles(id, {first, second});
            QTRY_VERIFY(!files.isCopying());
            QCOMPARE(files.songsOf(id).size(), 3);
            QCOMPARE(files.songsOf(id).at(1).uri, original); // reused the indexed copy
            added = files.songsOf(id).last().uri;
            QVERIFY(added != original);
        }
        LocalLibrary reopened(&settings);
        QVERIFY(!reopened.isCopying());
        QTRY_VERIFY(!reopened.isScanning());
        QCOMPARE(reopened.songsOf(id).size(), 3);
        QCOMPARE(reopened.songsOf(id).first().uri, original);
        QCOMPARE(reopened.songsOf(id).last().uri, added);
    }
};

QTEST_GUILESS_MAIN(StorageTest)
#include "tst_storage.moc"
