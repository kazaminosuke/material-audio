// SPDX-License-Identifier: GPL-3.0-or-later

// the songs kept offline as the app sees them: what it asks of the core, what
// it makes of the answers, and the lyrics and covers that come from there.
// the keeping itself is tested with the core (spotify-core/src/offline/tests.rs)
#include "FakeCore.h"

#include "app/ErrorCenter.h"
#include "app/Settings.h"
#include "artwork/ArtworkCache.h"
#include "library/OfflineStore.h"
#include "library/SongListModel.h"
#include "playback/PlaybackController.h"
#include "spotify/SpotifySession.h"
#include "stats/PlayHistory.h"

#include <QImage>
#include <QJsonArray>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QTest>

using namespace swiftify;
using namespace swiftify::testing;

namespace {

Song youtubeSong(int number)
{
    Song song;
    song.uri = QStringLiteral("youtube:track:offline%1").arg(number, 4, 10, QLatin1Char('0'));
    song.name = QStringLiteral("Song %1").arg(number);
    song.artists = QStringLiteral("Artist");
    song.durationMs = 200'000;
    song.isPlayable = true;
    song.artworkUrl = QUrl(QStringLiteral("https://example.invalid/%1.jpg").arg(number));
    return song;
}

QJsonObject entry(const Song &song, bool pinned, qint64 bytes, qint64 savedAt)
{
    return {{QStringLiteral("id"), song.spotifyId()}, {QStringLiteral("song"), song.toJson()},
            {QStringLiteral("pinned"), pinned}, {QStringLiteral("bytes"), bytes}, {QStringLiteral("savedAt"), savedAt},
            {QStringLiteral("codec"), QStringLiteral("Opus")}, {QStringLiteral("bitrate"), 130'000},
            {QStringLiteral("artworkUrl"), song.artworkUrl.toString()},
            {QStringLiteral("artworkPath"), QStringLiteral("/covers/") + song.spotifyId()}};
}

QJsonObject job(const Song &song, const QString &state, bool pinned = true, qint64 received = 0, qint64 total = 0)
{
    return {{QStringLiteral("id"), song.spotifyId()}, {QStringLiteral("pinned"), pinned}, {QStringLiteral("state"), state},
            {QStringLiteral("received"), received}, {QStringLiteral("total"), total}};
}

QJsonObject queued(const Song &song, bool pinned = true)
{
    return {{QStringLiteral("id"), song.spotifyId()}, {QStringLiteral("song"), song.toJson()}, {QStringLiteral("pinned"), pinned}};
}

QJsonObject usage(qint64 bytes)
{
    return {{QStringLiteral("bytes"), bytes}};
}

void settle()
{
    for (int pass = 0; pass < 8; ++pass) QCoreApplication::processEvents();
}

struct Rig {
    QTemporaryDir directory;
    Settings settings {directory.filePath(QStringLiteral("swiftify.conf"))};
    ErrorCenter errors {nullptr};
    FakeCore core;
    OfflineStore offline {&core, &settings, &errors};

    explicit Rig(bool open = true)
    {
        core.offlineProblem.clear();
        if (open) offline.open(QStringLiteral("/kept"));
        settle();
    }
    ~Rig() { core.reset(); settle(); }

    QJsonObject config() const { return core.lastOffline(QStringLiteral("configure")).value(QStringLiteral("config")).toObject(); }
};

} // namespace

class OfflineTest : public QObject {
    Q_OBJECT

private slots:
    void initTestCase() { QStandardPaths::setTestModeEnabled(true); }

    void theSettingsReachTheCore()
    {
        Rig rig;
        QCOMPARE(rig.core.offlineDirectory, QStringLiteral("/kept"));
        QVERIFY(rig.offline.isAvailable());
        QJsonObject config = rig.config();
        QCOMPARE(config.value(QStringLiteral("preset")).toInt(), 0);
        QCOMPARE(config.value(QStringLiteral("smart")).toBool(), true);
        QCOMPARE(config.value(QStringLiteral("smartLiked")).toBool(), false);
        // 1 GB until chosen otherwise
        QCOMPARE(config.value(QStringLiteral("smartLimit")).toInteger(), 1'000'000'000);
        QCOMPARE(config.value(QStringLiteral("podcastsSmall")).toBool(), false);
        // nothing is fetched before the session is settled
        QCOMPARE(config.value(QStringLiteral("network")).toBool(), false);
        rig.offline.setReady(true);
        QCOMPARE(rig.config().value(QStringLiteral("network")).toBool(), true);

        rig.settings.setOfflineFormat(2);
        rig.settings.setOfflinePodcastsSmall(true);
        rig.settings.setOfflineSmartLiked(true);
        rig.settings.setOfflineSmartMegabytes(750);
        config = rig.config();
        QCOMPARE(config.value(QStringLiteral("preset")).toInt(), 2);
        QCOMPARE(config.value(QStringLiteral("podcastsSmall")).toBool(), true);
        QCOMPARE(config.value(QStringLiteral("smartLiked")).toBool(), true);
        QCOMPARE(config.value(QStringLiteral("smartLimit")).toInteger(), 750'000'000);
    }

    void theSettingsAreKeptAndBounded()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            Settings settings(path);
            QCOMPARE(settings.offlineSmartMegabytes(), 1000);
            QVERIFY(!settings.offlineWifiOnly());
            settings.setOfflineSmartMegabytes(3300);
            settings.setOfflineFormat(3);
            settings.setOfflineWifiOnly(true);
            settings.setOfflineSmart(false);
        }
        Settings settings(path);
        QCOMPARE(settings.offlineSmartMegabytes(), 3300);
        QCOMPARE(settings.offlineFormat(), 3);
        QVERIFY(settings.offlineWifiOnly());
        QVERIFY(!settings.offlineSmart());
        settings.setOfflineSmartMegabytes(1);
        QCOMPARE(settings.offlineSmartMegabytes(), Settings::kMinimumOfflineSmartMegabytes);
        settings.setOfflineFormat(9);
        QCOMPARE(settings.offlineFormat(), 3);
    }

    void aMeteredConnectionWaitsOnlyWhenAsked()
    {
        Rig rig;
        rig.offline.setReady(true);
        const auto network = [&] { return rig.config().value(QStringLiteral("network")).toBool(); };
        rig.offline.setNetwork(true, false);
        QVERIFY(network());
        rig.settings.setOfflineWifiOnly(true);
        QVERIFY(!network());
        rig.core.tellOffline({{QStringLiteral("waitingFor"), QStringLiteral("network")}});
        QTRY_VERIFY(!rig.offline.waitingFor().isEmpty());
        rig.offline.setNetwork(true, true);
        QVERIFY(network());
        rig.offline.setNetwork(false, true);
        QVERIFY(!network());
    }

    void aStoreThatCannotBeOpenedAsksNothing()
    {
        Rig rig(false);
        rig.core.offlineProblem = QStringLiteral("newer");
        rig.offline.open(QStringLiteral("/kept"));
        settle();
        QVERIFY(!rig.offline.isAvailable());
        QVERIFY(!rig.offline.problem().isEmpty());
        rig.offline.save(youtubeSong(1));
        rig.offline.clearAll();
        settle();
        QVERIFY(rig.core.offlineRequests.isEmpty());
    }

    void savingAndRemovingNameTheSongs()
    {
        Rig rig;
        const Song song = youtubeSong(1);
        rig.offline.save(song);
        const QJsonObject track = rig.core.lastOffline(QStringLiteral("save")).value(QStringLiteral("songs")).toArray().at(0).toObject();
        QCOMPARE(track.value(QStringLiteral("id")).toString(), song.spotifyId());
        QCOMPARE(track.value(QStringLiteral("durationMs")).toInt(), 200'000);
        QCOMPARE(track.value(QStringLiteral("artworkUrl")).toString(), song.artworkUrl.toString());
        QCOMPARE(track.value(QStringLiteral("podcast")).toBool(), false);
        QCOMPARE(Song::fromJson(track.value(QStringLiteral("song")).toObject()).uri, song.uri);

        Song episode = youtubeSong(2);
        episode.isEpisode = true;
        rig.offline.save(episode);
        QVERIFY(rig.core.lastOffline(QStringLiteral("save")).value(QStringLiteral("songs")).toArray().at(0).toObject()
                    .value(QStringLiteral("podcast")).toBool());

        rig.offline.remove(song);
        QCOMPARE(rig.core.lastOffline(QStringLiteral("remove")).value(QStringLiteral("ids")).toArray(), QJsonArray {song.spotifyId()});

        // a file of the person's own is here already
        Song local;
        local.uri = QStringLiteral("file:///music/one.flac");
        local.name = QStringLiteral("One");
        const auto before = rig.core.offlineRequests.size();
        QVERIFY(!rig.offline.canKeep(local));
        rig.offline.save(local);
        QCOMPARE(rig.core.offlineRequests.size(), before);
    }

    void whatTheCoreSaysIsShown()
    {
        Rig rig;
        const Song mine = youtubeSong(1), often = youtubeSong(2), coming = youtubeSong(3), unseen = youtubeSong(4);
        rig.core.tellOffline(
            {{QStringLiteral("jobs"), QJsonArray {job(coming, QStringLiteral("running"), true, 50, 200),
                                                   job(unseen, QStringLiteral("waiting"), false)}},
             {QStringLiteral("pinned"), usage(4'000'000)}, {QStringLiteral("smart"), usage(3'000'000)}},
            {{QStringLiteral("entries"), QJsonArray {entry(mine, true, 4'000'000, 1), entry(often, false, 3'000'000, 2)}},
             {QStringLiteral("jobs"), QJsonArray {queued(coming), queued(unseen, false)}}});
        QTRY_COMPARE(rig.offline.pinnedSongs()->count(), 1);
        QCOMPARE(rig.offline.state(mine.uri), OfflineStore::Pinned);
        QCOMPARE(rig.offline.state(often.uri), OfflineStore::Smart);
        QCOMPARE(rig.offline.state(coming.uri), OfflineStore::Downloading);
        // one the app picked is not announced before it is on its way
        QCOMPARE(rig.offline.state(unseen.uri), OfflineStore::None);
        QCOMPARE(rig.offline.state(youtubeSong(9).uri), OfflineStore::None);
        QCOMPARE(rig.offline.progress(coming.uri), 0.25);
        QCOMPARE(rig.offline.smartSongs()->songs().constFirst().uri, often.uri);
        QCOMPARE(rig.offline.queuedSongs()->count(), 1);
        QCOMPARE(rig.offline.pinnedBytes(), 4'000'000);
        QCOMPARE(rig.offline.smartBytes(), 3'000'000);
        QVERIFY(rig.offline.details(mine.uri).startsWith(QStringLiteral("Opus 130 kbps")));
        QCOMPARE(rig.offline.covers().value(mine.artworkUrl), QStringLiteral("/covers/") + mine.spotifyId());

        SongListModel album;
        album.setSongs({mine, often, coming, unseen, mine});
        const QVariantMap summary = rig.offline.summary(&album);
        // the same song twice is one, and one kept by itself is not kept by hand
        QCOMPARE(summary.value(QStringLiteral("total")).toInt(), 4);
        QCOMPARE(summary.value(QStringLiteral("kept")).toInt(), 1);
        QCOMPARE(summary.value(QStringLiteral("waiting")).toInt(), 1);
        QCOMPARE(summary.value(QStringLiteral("progress")).toDouble(), 1.25 / 4);

        // coming further changes the progress alone, and keeps the rows
        const int revision = rig.offline.revision();
        const quint64 row = rig.offline.pinnedSongs()->songs().constFirst().instanceId;
        rig.core.tellOffline({{QStringLiteral("jobs"), QJsonArray {job(coming, QStringLiteral("running"), true, 150, 200),
                                                                   job(unseen, QStringLiteral("waiting"), false)}},
                              {QStringLiteral("pinned"), usage(4'000'000)}, {QStringLiteral("smart"), usage(3'000'000)}});
        QTRY_COMPARE(rig.offline.progress(coming.uri), 0.75);
        QCOMPARE(rig.offline.revision(), revision);
        rig.core.tellOffline({{QStringLiteral("pinned"), usage(8'000'000)}},
                             {{QStringLiteral("entries"), QJsonArray {entry(mine, true, 4'000'000, 1), entry(coming, true, 4'000'000, 3)}}});
        QTRY_COMPARE(rig.offline.pinnedSongs()->count(), 2);
        QCOMPARE(rig.offline.pinnedSongs()->songs().constLast().instanceId, row);
        QCOMPARE(rig.offline.state(often.uri), OfflineStore::None);
        QVERIFY(rig.offline.revision() > revision);
    }

    void aWholeListIsSavedPausedAndStopped()
    {
        Rig rig;
        const Song kept = youtubeSong(1), coming = youtubeSong(2), fresh = youtubeSong(3);
        Song gone = youtubeSong(4);
        gone.isPlayable = false;
        rig.core.tellOffline({{QStringLiteral("jobs"), QJsonArray {job(coming, QStringLiteral("waiting"))}}},
                             {{QStringLiteral("entries"), QJsonArray {entry(kept, true, 1, 1)}}, {QStringLiteral("jobs"), QJsonArray {queued(coming)}}});
        QTRY_COMPARE(rig.offline.pinnedSongs()->count(), 1);
        SongListModel album;
        album.setSongs({kept, coming, fresh, fresh, gone});
        const auto ids = [&](const QString &operation, const QString &key = QStringLiteral("ids")) {
            QStringList found;
            const QJsonArray values = rig.core.lastOffline(operation).value(key).toArray();
            for (const auto &value : values) {
                found << (value.isObject() ? value.toObject().value(QStringLiteral("id")).toString() : value.toString());
            }
            return found;
        };
        rig.offline.saveAll(&album);
        QCOMPARE(ids(QStringLiteral("save"), QStringLiteral("songs")), QStringList({coming.spotifyId(), fresh.spotifyId()}));
        rig.offline.pause(&album);
        QCOMPARE(ids(QStringLiteral("pause")), QStringList({kept.spotifyId(), coming.spotifyId()}));
        rig.offline.resume(&album);
        QVERIFY(!rig.core.lastOffline(QStringLiteral("resume")).isEmpty());
        rig.offline.cancel(nullptr);
        // every one of them
        QVERIFY(!rig.core.lastOffline(QStringLiteral("cancel")).contains(QStringLiteral("ids")));
        rig.offline.removeAll(&album);
        QCOMPARE(ids(QStringLiteral("remove")), QStringList({kept.spotifyId(), coming.spotifyId()}));
        rig.offline.clearSmart();
        QVERIFY(!rig.core.lastOffline(QStringLiteral("clearSmart")).isEmpty());
        QVERIFY(rig.core.lastOffline(QStringLiteral("clearAll")).isEmpty());
    }

    void songsHeardAgainAreTheCandidates()
    {
        Rig rig;
        PlayHistory history {QString()};
        const Song often = youtubeSong(1), once = youtubeSong(2), liked = youtubeSong(3);
        Song episode = youtubeSong(4);
        episode.isEpisode = true;
        const QDateTime now = QDateTime::currentDateTime();
        QVERIFY(history.record(often, now.addDays(-40), 190'000));
        QVERIFY(history.record(often, now.addDays(-2), 190'000));
        QVERIFY(history.record(often, now.addSecs(-60), 190'000));
        QVERIFY(history.record(once, now, 190'000));
        QVERIFY(history.record(episode, now, 190'000));
        QVERIFY(history.record(episode, now, 190'000));
        rig.offline.setListening(&history, [&] { return QList<Song> {liked, often}; });
        const auto heard = [&] {
            QHash<QString, QJsonObject> songs;
            const QJsonArray values = rig.core.lastOffline(QStringLiteral("heard")).value(QStringLiteral("songs")).toArray();
            for (const auto &value : values) songs.insert(value.toObject().value(QStringLiteral("id")).toString(), value.toObject());
            return songs;
        };
        QTRY_COMPARE_WITH_TIMEOUT(heard().size(), 1, 6000);
        const QJsonObject song = heard().value(often.spotifyId());
        QCOMPARE(song.value(QStringLiteral("plays")).toInt(), 3);
        QCOMPARE(song.value(QStringLiteral("recentPlays")).toInt(), 2);
        QVERIFY(song.value(QStringLiteral("lastPlayedAt")).toInteger() > now.addSecs(-120).toMSecsSinceEpoch());
        QVERIFY(!song.value(QStringLiteral("liked")).toBool());

        rig.settings.setOfflineSmartLiked(true);
        QTRY_COMPARE_WITH_TIMEOUT(heard().size(), 2, 6000);
        QVERIFY(heard().value(liked.spotifyId()).value(QStringLiteral("liked")).toBool());
        QVERIFY(heard().value(often.spotifyId()).value(QStringLiteral("liked")).toBool());
        // heard a second time, the song tried once is one of them
        QVERIFY(history.record(once, now, 190'000));
        QTRY_COMPARE_WITH_TIMEOUT(heard().size(), 3, 6000);
    }

    void aFreshCoreIsToldAgain()
    {
        Rig rig;
        rig.offline.setReady(true);
        rig.core.tellOffline({}, {{QStringLiteral("entries"), QJsonArray {entry(youtubeSong(1), true, 1, 1)}}});
        QTRY_COMPARE(rig.offline.pinnedSongs()->count(), 1);
        rig.core.offlineRequests.clear();
        rig.core.reset();
        QTRY_VERIFY(!rig.core.lastOffline(QStringLiteral("configure")).isEmpty());
        QTRY_VERIFY(!rig.core.lastOffline(QStringLiteral("list")).isEmpty());
        QVERIFY(rig.config().value(QStringLiteral("network")).toBool());
    }

    void keptLyricsNeedNoNetwork()
    {
        Rig rig;
        QNetworkAccessManager network;
        SpotifySession session {&rig.core, nullptr, &network, &rig.errors, nullptr, false};
        PlaybackController player {&rig.core, &session, &rig.settings, &rig.errors, nullptr, true};
        rig.settings.setExternalLyricsEnabled(false);
        rig.settings.setLyricsLookahead(0);
        const Song timed = youtubeSong(21), plain = youtubeSong(22);
        rig.core.offlineLyrics.insert(timed.spotifyId(),
            {{QStringLiteral("reply"), QStringLiteral(R"({"lines":[{"text":"kept","startMs":1000}],"timed":true})")},
             {QStringLiteral("external"), false}, {QStringLiteral("durationMs"), 200'000}});
        rig.core.offlineLyrics.insert(plain.spotifyId(),
            {{QStringLiteral("reply"), QStringLiteral(R"({"lines":[{"text":"plain words"}],"timed":false})")},
             {QStringLiteral("external"), false}, {QStringLiteral("durationMs"), 200'000}});
        const auto start = [&](const Song &song) {
            player.play(song, {song});
            settle();
            if (const auto call = rig.core.take(QStringLiteral("playTrack"))) call->succeed();
            settle();
        };
        start(timed);
        QVERIFY(player.lyrics()->lineAt(0));
        QCOMPARE(player.lyrics()->lineAt(0)->words, QStringLiteral("kept"));
        QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));

        // better ones are looked for, and with no connection the plain ones do
        start(plain);
        auto asked = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(asked);
        asked->fail(QStringLiteral("offline"));
        settle();
        QVERIFY(player.shownLyrics());
        QCOMPARE(player.shownLyrics()->lines.constFirst().words, QStringLiteral("plain words"));
        player.pause();
        rig.core.reset();
        settle();
    }

    void lyricsFoundLaterAreKeptWithTheSong()
    {
        Rig rig;
        QNetworkAccessManager network;
        SpotifySession session {&rig.core, nullptr, &network, &rig.errors, nullptr, false};
        PlaybackController player {&rig.core, &session, &rig.settings, &rig.errors, nullptr, true};
        rig.settings.setExternalLyricsEnabled(false);
        rig.settings.setLyricsLookahead(0);
        const Song song = youtubeSong(31);
        player.play(song, {song});
        settle();
        if (const auto call = rig.core.take(QStringLiteral("playTrack"))) call->succeed();
        settle();
        const auto asked = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(asked);
        const QString reply = QStringLiteral(R"({"lines":[{"text":"found","startMs":1000}],"timed":true})");
        asked->succeed(reply);
        settle();
        const QJsonObject kept = rig.core.lastOffline(QStringLiteral("keepLyrics"));
        QCOMPARE(kept.value(QStringLiteral("id")).toString(), song.spotifyId());
        QCOMPARE(kept.value(QStringLiteral("lyrics")).toObject().value(QStringLiteral("reply")).toString(), reply);
        player.pause();
        rig.core.reset();
        settle();
    }

    void aSongFromTheDiskPlaysOnWhenTheSessionEnds()
    {
        for (const bool kept : {true, false}) {
            Rig rig;
            QNetworkAccessManager network;
            SpotifySession session {&rig.core, nullptr, &network, &rig.errors, nullptr, false};
            PlaybackController player {&rig.core, &session, &rig.settings, &rig.errors, nullptr, true};
            const Song song = youtubeSong(41);
            rig.core.streamFormat = {{QStringLiteral("codec"), QStringLiteral("Opus")}, {QStringLiteral("offline"), kept}};
            player.play(song, {song});
            settle();
            const auto call = rig.core.take(QStringLiteral("playTrack"));
            QVERIFY(call);
            call->succeed();
            settle();
            QVERIFY(player.isPlaying());
            player.youtubeSessionChanged(false);
            QCOMPARE(player.isPlaying(), kept);
            player.pause();
            rig.core.reset();
            settle();
        }
    }

    void keptCoversAreReadFromTheirFiles()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("cover.png"));
        QImage image(8, 8, QImage::Format_RGB32);
        image.fill(Qt::red);
        QVERIFY(image.save(path));
        // answers nothing, as with no connection
        class NoNetwork : public QNetworkAccessManager {
        public:
            int asked = 0;
        protected:
            QNetworkReply *createRequest(Operation operation, const QNetworkRequest &request, QIODevice *body) override
            {
                ++asked;
                QNetworkRequest nowhere(request);
                nowhere.setUrl(QUrl(QStringLiteral("https://127.0.0.1:1/")));
                return QNetworkAccessManager::createRequest(operation, nowhere, body);
            }
        } network;
        ArtworkCache artwork {&network, nullptr, ArtworkCache::Remote::YouTube};
        const auto url = [](const QString &size) { return QUrl(QStringLiteral("https://lh3.googleusercontent.com/kept=") + size); };
        artwork.setSaved({{url(QStringLiteral("w544")), path}});
        const auto shown = [&artwork](const QUrl &cover) {
            std::optional<QImage> found;
            artwork.image(cover, 32, [&found](const QImage &image) { found = image; });
            [&] { QTRY_VERIFY_WITH_TIMEOUT(found, 10'000); }();
            return found.value_or(QImage());
        };
        QCOMPARE(shown(url(QStringLiteral("w544"))).size(), QSize(8, 8));
        QCOMPARE(network.asked, 0);
        // another size of it is fetched, and only without a connection is it this one
        QCOMPARE(shown(url(QStringLiteral("w120"))).size(), QSize(8, 8));
        QCOMPARE(network.asked, 1);
        QVERIFY(shown(QUrl(QStringLiteral("https://lh3.googleusercontent.com/other=w120"))).isNull());
    }
};

QTEST_GUILESS_MAIN(OfflineTest)
#include "tst_offline.moc"
