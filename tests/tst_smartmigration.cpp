// SPDX-License-Identifier: GPL-3.0-or-later
#include "FakeCore.h"
#include "app/ErrorCenter.h"
#include "app/Paths.h"
#include "app/Settings.h"
#include "library/LocalLibrary.h"
#include "library/SmartPlaylists.h"
#include "playback/PlaybackController.h"
#include "spotify/SpotifySession.h"
#include "stats/PlayHistory.h"

#include <QFile>
#include <QNetworkAccessManager>
#include <QTemporaryDir>
#include <QTest>

using namespace swiftify;

class SmartMigrationTest : public QObject {
    Q_OBJECT
    static void checkStart(Settings &settings, const QList<Song> &songs, const QString &expected)
    {
        QCOMPARE(songs.size(), 1);
        QCOMPARE(songs.first().uri, expected);
        QVERIFY(QFileInfo::exists(songs.first().localPath()));
        ErrorCenter errors(nullptr);
        QNetworkAccessManager network;
        testing::FakeCore core;
        SpotifySession session(&core, nullptr, &network, &errors, nullptr, false);
        PlaybackController player(&core, &session, &settings, &errors);
        SongListModel rows;
        rows.setSongs(songs);
        player.playFromModel(&rows, 0);
        std::shared_ptr<testing::PendingCall> call;
        QTRY_VERIFY(call || (call = core.take("playFile")));
        QCOMPARE(call->argument, songs.first().localPath());
        call->succeed();
        QTRY_VERIFY(player.isPlaying());
        QCOMPARE(player.currentSong().uri, expected);
        core.reset();
    }

private slots:
    void historyRulesKeepPlayingTheSameManagedFile()
    {
        QTemporaryDir home;
        QVERIFY(home.isValid());
        QVERIFY(qputenv("XDG_DATA_HOME", QFile::encodeName(home.filePath("data"))));
        QVERIFY(qputenv("XDG_CACHE_HOME", QFile::encodeName(home.filePath("cache"))));
        Settings settings(home.filePath("settings.ini"));
        const auto old = paths::dataDirectory() + "/smart-playlists.json";
        const auto first = QUrl::fromLocalFile(QFINDTESTDATA("../native-audio/tests/audio/two-tones.opus"));
        const auto second = QUrl::fromLocalFile(QFINDTESTDATA("../native-audio/tests/audio/two-tones.webm"));
        QString id, uri;
        {
            LocalLibrary files(&settings);
            const auto list = files.createPlaylist("Local", {}, {}, {}).id;
            files.addFiles(list, {first, second});
            QTRY_VERIFY(!files.isCopying());
            const auto tracks = files.songsOf(list);
            QCOMPARE(tracks.size(), 2);
            uri = tracks.last().uri;
            PlayHistory history(PlayHistory::defaultPath());
            QVERIFY(history.record(tracks.last(), QDateTime::currentDateTimeUtc(), 60000));
            SmartPlaylists smart(&history, &files, old);
            const QVariantList rules{QVariantMap{{"field","source"},{"op","is"},{"value","file"}},
                                     QVariantMap{{"field","plays"},{"op","atLeast"},{"value",1}}};
            id = smart.save({}, {{"name","Played locally"},{"match","all"},{"rules",rules}});
            QVERIFY(SmartPlaylists::isSmartId(id));
            checkStart(settings, smart.songsOf(id), uri);
        }
        for (int run = 0; run < 2; ++run) {
            QCOMPARE(paths::prepareContentStorage(), paths::ContentStorage::Ready);
            const auto path = paths::contentDirectory() + "/smart-playlists.json";
            QVERIFY(path != old);
            LocalLibrary files(&settings);
            QTRY_VERIFY(!files.isScanning());
            PlayHistory history(PlayHistory::defaultPath());
            SmartPlaylists smart(&history, &files, path);
            QCOMPARE(smart.playlist(id).songCount, 1);
            QCOMPARE(smart.playlist(id).name, run == 0 ? "Played locally" : "Edited");
            checkStart(settings, smart.songsOf(id), uri);
            if (!run) {
                auto edited = smart.definition(id);
                edited["name"] = "Edited";
                QCOMPARE(smart.save(id, edited), id);
            }
        }
        SmartPlaylists legacy(nullptr, nullptr, old);
        QCOMPARE(legacy.playlist(id).name, "Played locally");
    }
};

QTEST_GUILESS_MAIN(SmartMigrationTest)
#include "tst_smartmigration.moc"
