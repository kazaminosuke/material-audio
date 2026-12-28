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

#include "FakeCore.h"

#include "app/ErrorCenter.h"
#include "app/Settings.h"
#include "library/LibraryStore.h"
#include "library/LocalLibrary.h"
#include "library/M3uPlaylist.h"
#include "library/YoutubeCards.h"
#include "playback/PlaybackController.h"
#include "spotify/SpotifySession.h"
#include "youtube/YouTubeMusicLink.h"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QUrl>
#include <QtEndian>

#include <utility>

using namespace swiftify;

namespace {

void writeTaggedWav(const QString &path, const QList<std::pair<QByteArray, QByteArray>> &tags)
{
    const auto le32 = [](quint32 value) {
        QByteArray bytes(4, '\0');
        qToLittleEndian(value, bytes.data());
        return bytes;
    };
    const auto le16 = [](quint16 value) {
        QByteArray bytes(2, '\0');
        qToLittleEndian(value, bytes.data());
        return bytes;
    };
    QByteArray info = "INFO";
    for (const auto &[id, text] : tags) {
        QByteArray value = text + '\0';
        if (value.size() % 2) {
            value += '\0';
        }
        info += id + le32(quint32(value.size())) + value;
    }
    const quint32 frames = 22'050;
    const QByteArray format = "fmt " + le32(16) + le16(1) + le16(2) + le32(44'100) + le32(44'100 * 4) + le16(4) + le16(16);
    const QByteArray list = "LIST" + le32(quint32(info.size())) + info;
    const QByteArray data = "data" + le32(frames * 4) + QByteArray(frames * 4, '\0');
    const QByteArray body = "WAVE" + format + list + data;
    QFile file(path);
    QVERIFY(file.open(QIODevice::WriteOnly));
    file.write("RIFF" + le32(quint32(body.size())) + body);
}

Song makeLocalSong(const QString &path, const QString &title, const QString &artist, int durationMs = 180'000)
{
    Song song;
    song.uri = QUrl::fromLocalFile(path).toString();
    song.name = title;
    song.artists = artist;
    song.durationMs = durationMs;
    return song;
}

Song makeYoutubeSong(const QString &videoId, const QString &title, const QString &artist, int durationMs = 215'000)
{
    Song song;
    song.uri = QStringLiteral("youtube:track:") + videoId;
    song.name = title;
    song.artists = artist;
    song.durationMs = durationMs;
    return song;
}

} // namespace

class M3uPlaylistTest : public QObject {
    Q_OBJECT

private slots:
    void parsesExtendedM3uWithUtf8BomAndCrLf()
    {
        QByteArray raw("\xEF\xBB\xBF");
        raw += "#EXTM3U\r\n"
               "#PLAYLIST:  夜のお気に入り  \r\n"
               "# a plain comment\r\n"
               "#EXTINF:215.4,YOASOBI - アイドル\r\n"
               "tracks/idol.flac\r\n"
               "\r\n"
               "#EXTINF:-1,Title Only Song\r\n"
               "title_only.mp3\r\n"
               "#EXTINF:180 tvg-id=\"x\",Artist One - Track - Remix\r\n"
               "/music/remix.opus\r\n";

        const M3uDocument doc = m3u::parseBytes(raw, QStringLiteral("Fallback"));
        QVERIFY(doc.isValid());
        QVERIFY(doc.extended);
        QVERIFY(!doc.truncated);
        QCOMPARE(doc.playlistName, QStringLiteral("夜のお気に入り"));
        QCOMPARE(doc.entries.size(), 3);

        QCOMPARE(doc.entries[0].kind, M3uEntry::Kind::LocalPath);
        QCOMPARE(doc.entries[0].target, QStringLiteral("tracks/idol.flac"));
        QCOMPARE(doc.entries[0].artist, QStringLiteral("YOASOBI"));
        QCOMPARE(doc.entries[0].title, QStringLiteral("アイドル"));
        QCOMPARE(doc.entries[0].durationMs, 215'400);

        QCOMPARE(doc.entries[1].artist, QString());
        QCOMPARE(doc.entries[1].title, QStringLiteral("Title Only Song"));
        QCOMPARE(doc.entries[1].durationMs, 0);

        QCOMPARE(doc.entries[2].artist, QStringLiteral("Artist One"));
        QCOMPARE(doc.entries[2].title, QStringLiteral("Track - Remix"));
        QCOMPARE(doc.entries[2].durationMs, 180'000);
    }

    void parsesYouTubeSpotifyAndFileUrls()
    {
        const QByteArray raw =
            "#EXTM3U\n"
            "https://music.youtube.com/watch?v=NPdgPZ0u3zQ\n"
            "https://youtu.be/Pk9vPMurHVo?si=abc\n"
            "https://m.youtube.com/watch?v=eSW2LVbPThw\n"
            "http://www.youtube.com/watch?v=ScK0tLE_YS4\n"
            "youtube:track:ovhB2g13uPk\n"
            "ytm:track:abcdefgh123\n"
            "ytm:abcdefgh124\n"
            "spotify:track:4uLU6hMCjMI75M1A2tKUQC\n"
            "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC\n"
            "file:///music/My%20Song.flac\n"
            "file://evil.example/share/secret.mp3\n"
            "https://music.youtube.com.evil.org/watch?v=NPdgPZ0u3zQ\n"
            "https://music.youtube.com/playlist?list=PLexample123\n"
            "https://example.com/stream.mp3\n";

        const M3uDocument doc = m3u::parseBytes(raw, QStringLiteral("Mixed"));
        QVERIFY(doc.isValid());
        QCOMPARE(doc.playlistName, QStringLiteral("Mixed"));
        QCOMPARE(doc.entries.size(), 14);

        for (int i = 0; i < 7; ++i) {
            QCOMPARE(doc.entries[i].kind, M3uEntry::Kind::YouTubeTrack);
        }
        QCOMPARE(doc.entries[0].target, QStringLiteral("NPdgPZ0u3zQ"));
        QCOMPARE(doc.entries[1].target, QStringLiteral("Pk9vPMurHVo"));
        QCOMPARE(doc.entries[2].target, QStringLiteral("eSW2LVbPThw"));
        QCOMPARE(doc.entries[3].target, QStringLiteral("ScK0tLE_YS4"));
        QCOMPARE(doc.entries[4].target, QStringLiteral("ovhB2g13uPk"));
        QCOMPARE(doc.entries[5].target, QStringLiteral("abcdefgh123"));
        QCOMPARE(doc.entries[6].target, QStringLiteral("abcdefgh124"));

        QCOMPARE(doc.entries[7].kind, M3uEntry::Kind::SpotifyTrack);
        QCOMPARE(doc.entries[7].target, QStringLiteral("4uLU6hMCjMI75M1A2tKUQC"));
        QCOMPARE(doc.entries[8].kind, M3uEntry::Kind::SpotifyTrack);

        QCOMPARE(doc.entries[9].kind, M3uEntry::Kind::LocalPath);
        QCOMPARE(doc.entries[9].target, QStringLiteral("/music/My Song.flac"));

        QCOMPARE(doc.entries[10].kind, M3uEntry::Kind::UnsupportedUrl);
        QCOMPARE(doc.entries[11].kind, M3uEntry::Kind::UnsupportedUrl);
        QCOMPARE(doc.entries[12].kind, M3uEntry::Kind::UnsupportedUrl);
        QCOMPARE(doc.entries[13].kind, M3uEntry::Kind::UnsupportedUrl);
    }

    void enforcesBoundsAndRejectsInvalidUtf8AndOverlongLines()
    {
        // Exceeding 4 MiB byte bound is rejected.
        const QByteArray oversized(m3u::kMaxFileBytes + 1, 'a');
        const M3uDocument tooBig = m3u::parseBytes(oversized);
        QVERIFY(!tooBig.isValid());

        // Invalid UTF-8 and NUL bytes are rejected.
        const M3uDocument invalidUtf8 = m3u::parseBytes(QByteArray("\xFF\xFE\x80\x81", 4));
        QVERIFY(!invalidUtf8.isValid());
        const M3uDocument withNul = m3u::parseBytes(QByteArray("#EXTM3U\nsong\0.mp3\n", 18));
        QVERIFY(!withNul.isValid());

        // Entry cap at 5000 stops cleanly and marks truncated.
        QByteArray many = "#EXTM3U\n";
        many.reserve(5100 * 16);
        for (int i = 0; i < m3u::kMaxEntries + 25; ++i) {
            many += "track_" + QByteArray::number(i) + ".mp3\n";
        }
        const M3uDocument capped = m3u::parseBytes(many);
        QVERIFY(capped.isValid());
        QVERIFY(capped.truncated);
        QCOMPARE(capped.entries.size(), m3u::kMaxEntries);

        // Overlong line is skipped and clears pending #EXTINF so metadata does not bleed.
        const QByteArray overlong = "#EXTM3U\n#EXTINF:99,Stale Artist - Stale Title\n"
            + QByteArray(m3u::kMaxLineChars + 32, 'x') + "\n"
            + "clean.flac\n";
        const M3uDocument skipped = m3u::parseBytes(overlong);
        QVERIFY(skipped.isValid());
        QCOMPARE(skipped.entries.size(), 1);
        QCOMPARE(skipped.entries[0].target, QStringLiteral("clean.flac"));
        QVERIFY(skipped.entries[0].title.isEmpty());
        QVERIFY(skipped.entries[0].artist.isEmpty());
    }

    void matchesStrictlyAgainstIndexedLocalTracksOnly()
    {
        const QList<Song> indexed {
            makeLocalSong(QStringLiteral("/library/AlbumA/01.flac"), QStringLiteral("Avalon"), QStringLiteral("Artist One")),
            makeLocalSong(QStringLiteral("/library/AlbumB/01.flac"), QStringLiteral("Bluebird"), QStringLiteral("Artist Two")),
            makeLocalSong(QStringLiteral("/library/JP/idol.flac"), QStringLiteral("アイドル"), QStringLiteral("YOASOBI")),
            makeLocalSong(QStringLiteral("/library/Unique/comet.wav"), QStringLiteral("Comet"), QStringLiteral("Solo")),
        };

        const QByteArray raw =
            "#EXTM3U\n"
            // Tier 1: exact canonical path
            "/library/Unique/comet.wav\n"
            // Tier 1: relative path resolved against baseDirectory
            "AlbumA/01.flac\n"
            // Tier 2: filename disambiguated by parent directory (Windows separators)
            "C:\\Users\\Demo\\Music\\AlbumB\\01.flac\n"
            // Tier 3: renamed path matched via folded #EXTINF (hiragana vs katakana + case)
            "#EXTINF:210,yoasobi - あいどる\n"
            "/completely/different/renamed_file.mp3\n"
            // Security: path outside indexed library must stay unmatched
            "/etc/passwd\n"
            "../outside/unindexed_secret.flac\n";

        const M3uDocument doc = m3u::parseBytes(raw);
        QVERIFY(doc.isValid());
        const M3uMatchResult matched = m3u::matchEntries(doc.entries, indexed, QStringLiteral("/library"));

        QCOMPARE(matched.localSongs.size(), 4);
        QCOMPARE(matched.localSongs[0].name, QStringLiteral("Comet"));
        QCOMPARE(matched.localSongs[1].name, QStringLiteral("Avalon"));
        QCOMPARE(matched.localSongs[2].name, QStringLiteral("Bluebird"));
        QCOMPARE(matched.localSongs[3].name, QStringLiteral("アイドル"));
        QCOMPARE(matched.unmatchedCount, 2);
    }

    void formatsAndRoundTripsM3u8WithSanitization()
    {
        Song local = makeLocalSong(QStringLiteral("/library/tracks/song.flac"),
                                   QStringLiteral("First\n#EXTINF:0,Injected"),
                                   QStringLiteral("Bad\r\nArtist"),
                                   185'600);
        Song yt = makeYoutubeSong(QStringLiteral("NPdgPZ0u3zQ"), QStringLiteral("夜に駆ける"), QStringLiteral("YOASOBI"), 0);
        Song unexportable;
        unexportable.uri = QStringLiteral("swiftify:debug:invalid");
        unexportable.name = QStringLiteral("Debug");

        int exported = 0;
        int skipped = 0;
        const QByteArray bytes = m3u::formatM3u8(QStringLiteral("My\r\n#EXTM3U\nList"), {local, yt, unexportable},
                                                 &exported, &skipped);
        QCOMPARE(exported, 2);
        QCOMPARE(skipped, 1);

        const QString text = QString::fromUtf8(bytes);
        QVERIFY(text.startsWith(QStringLiteral("#EXTM3U\n#PLAYLIST:My #EXTM3U List\n")));
        QVERIFY(text.contains(QStringLiteral("#EXTINF:186,Bad Artist - First #EXTINF:0,Injected\n/library/tracks/song.flac\n")));
        QVERIFY(text.contains(QStringLiteral("#EXTINF:-1,YOASOBI - 夜に駆ける\nhttps://music.youtube.com/watch?v=NPdgPZ0u3zQ\n")));

        // Round-trip parse must yield exactly the 2 tracks and never an injected entry.
        const M3uDocument reparsed = m3u::parseBytes(bytes);
        QVERIFY(reparsed.isValid());
        QCOMPARE(reparsed.playlistName, QStringLiteral("My #EXTM3U List"));
        QCOMPARE(reparsed.entries.size(), 2);
        QCOMPARE(reparsed.entries[0].kind, M3uEntry::Kind::LocalPath);
        QCOMPARE(reparsed.entries[0].target, QStringLiteral("/library/tracks/song.flac"));
        QCOMPARE(reparsed.entries[0].durationMs, 186'000);
        QCOMPARE(reparsed.entries[1].kind, M3uEntry::Kind::YouTubeTrack);
        QCOMPARE(reparsed.entries[1].target, QStringLiteral("NPdgPZ0u3zQ"));
        QCOMPARE(reparsed.entries[1].durationMs, 0);

        QCOMPARE(m3u::suggestedFilename(QStringLiteral("Road / Trip: 2026?")), QStringLiteral("Road - Trip- 2026-.m3u8"));
        QCOMPARE(m3u::suggestedFilename(QStringLiteral("...   ")), QStringLiteral("playlist.m3u8"));
    }

    void libraryStoreImportsStrictlyWithinRootsAndExportsM3u8()
    {
        QTemporaryDir storage;
        QTemporaryDir musicRoot;
        QTemporaryDir outsideRoot;
        QTemporaryDir exchange;
        QVERIFY(storage.isValid() && musicRoot.isValid() && outsideRoot.isValid() && exchange.isValid());

        const QString song1Path = musicRoot.filePath(QStringLiteral("avalon.wav"));
        const QString song2Path = musicRoot.filePath(QStringLiteral("bluebird.wav"));
        const QString secretPath = outsideRoot.filePath(QStringLiteral("secret.wav"));
        writeTaggedWav(song1Path, {{"INAM", "Avalon"}, {"IART", "Band A"}, {"IPRD", "LP"}});
        writeTaggedWav(song2Path, {{"INAM", "Bluebird"}, {"IART", "Band B"}, {"IPRD", "LP"}});
        writeTaggedWav(secretPath, {{"INAM", "Secret"}, {"IART", "Outside"}, {"IPRD", "Forbidden"}});

        Settings settings(storage.filePath(QStringLiteral("settings.ini")));
        ErrorCenter errors {nullptr};
        QNetworkAccessManager network;
        testing::FakeCore core;
        SpotifySession session(&core, nullptr, &network, &errors, nullptr, false);
        LocalLibrary local(&settings, nullptr, storage.path());
        LibraryStore library(&session, &settings, &errors, nullptr, true);
        library.attachLocalFiles(&local);

        QSignalSpy scanned(&local, &LocalLibrary::scanned);
        QCOMPARE(local.addSources({QUrl::fromLocalFile(musicRoot.path())}), 1);
        QVERIFY(scanned.wait(5000));
        QCOMPARE(local.songs()->count(), 2);

        const QString m3uPath = musicRoot.filePath(QStringLiteral("roadtrip.m3u8"));
        {
            QFile m3uFile(m3uPath);
            QVERIFY(m3uFile.open(QIODevice::WriteOnly));
            const QByteArray payload =
                "#EXTM3U\n"
                "#PLAYLIST:Road Trip\n"
                "avalon.wav\n"
                "#EXTINF:1,Band B - Bluebird\n"
                "moved/renamed.flac\n"
                + QFileInfo(secretPath).canonicalFilePath().toUtf8() + "\n"
                + "https://example.com/not-a-track\n";
            m3uFile.write(payload);
        }

        const QVariantMap importRes = library.importM3uPlaylist(QUrl::fromLocalFile(m3uPath), true);
        QVERIFY(importRes.value(QStringLiteral("ok")).toBool());
        QVERIFY(!importRes.value(QStringLiteral("pending")).toBool());
        QCOMPARE(importRes.value(QStringLiteral("imported")).toInt(), 2);
        QCOMPARE(importRes.value(QStringLiteral("unmatched")).toInt(), 2);
        QCOMPARE(importRes.value(QStringLiteral("playlistName")).toString(), QStringLiteral("Road Trip"));
        const QString playlistId = importRes.value(QStringLiteral("playlistId")).toString();
        QVERIFY(playlistId.startsWith(QLatin1StringView("local:")));

        // Wait for LocalLibrary background copy into the local playlist store.
        QTRY_COMPARE_WITH_TIMEOUT(local.songsOf(playlistId).size(), 2, 5000);
        const QList<Song> storedSongs = local.songsOf(playlistId);
        QCOMPARE(storedSongs[0].name, QStringLiteral("Avalon"));
        QCOMPARE(storedSongs[1].name, QStringLiteral("Bluebird"));

        // Export to M3U8 and verify round-trip parse.
        const QString exportPath = exchange.filePath(QStringLiteral("exported.m3u8"));
        const QVariantMap exportRes = library.exportPlaylistM3u8(playlistId, QUrl::fromLocalFile(exportPath));
        QVERIFY(exportRes.value(QStringLiteral("ok")).toBool());
        QCOMPARE(exportRes.value(QStringLiteral("exported")).toInt(), 2);
        QCOMPARE(exportRes.value(QStringLiteral("skipped")).toInt(), 0);

        const M3uDocument exportedDoc = m3u::parseFile(exportPath);
        QVERIFY(exportedDoc.isValid());
        QCOMPARE(exportedDoc.playlistName, QStringLiteral("Road Trip"));
        QCOMPARE(exportedDoc.entries.size(), 2);
        QCOMPARE(exportedDoc.entries[0].artist, QStringLiteral("Band A"));
        QCOMPARE(exportedDoc.entries[0].title, QStringLiteral("Avalon"));
        QCOMPARE(exportedDoc.entries[1].artist, QStringLiteral("Band B"));
        QCOMPARE(exportedDoc.entries[1].title, QStringLiteral("Bluebird"));
    }

    void parsesPodcastLinksAndPodcastCardMetadata()
    {
        const auto fromUrl = parseYouTubeMusicLink(QStringLiteral("https://music.youtube.com/browse/MPSPPLshow_123"));
        QVERIFY(fromUrl.has_value());
        QCOMPARE(fromUrl->kind, YouTubeMusicLink::Kind::Podcast);
        QCOMPARE(fromUrl->id, QStringLiteral("MPSPPLshow_123"));

        const auto fromUri = parseYouTubeMusicLink(QStringLiteral("youtube:podcast:MPSPPLshow_123"));
        QVERIFY(fromUri.has_value());
        QCOMPARE(fromUri->kind, YouTubeMusicLink::Kind::Podcast);
        QCOMPARE(fromUri->id, QStringLiteral("MPSPPLshow_123"));

        QVERIFY(!parseYouTubeMusicLink(QStringLiteral("youtube:podcast:PLnotapodcast")).has_value());
        QVERIFY(!parseYouTubeMusicLink(QStringLiteral("https://music.youtube.com/browse/MPSP")).has_value());

        QCOMPARE(youtubeMusicShareLink(YouTubeMusicLink::Kind::Podcast, QStringLiteral("MPSPPLshow_123")),
                 QStringLiteral("https://music.youtube.com/browse/MPSPPLshow_123"));

        const Playlist card = youtubePodcast(QJsonObject {
            {QStringLiteral("id"), QStringLiteral("MPSPPLshow_123")},
            {QStringLiteral("name"), QStringLiteral("Tech Talk")},
            {QStringLiteral("ownerName"), QStringLiteral("Jane Doe")},
            {QStringLiteral("description"), QStringLiteral("Weekly audio notes")},
            {QStringLiteral("artworkURL"), QStringLiteral("https://lh3.googleusercontent.com/cover=w200-h200")},
        });
        QCOMPARE(card.id, QStringLiteral("MPSPPLshow_123"));
        QCOMPARE(card.uri, QStringLiteral("youtube:podcast:MPSPPLshow_123"));
        QCOMPARE(card.name, QStringLiteral("Tech Talk"));
        QCOMPARE(card.ownerName, QStringLiteral("Jane Doe"));
        QCOMPARE(card.description, QStringLiteral("Weekly audio notes"));
    }

    void podcastEpisodesResumeAtAnyDurationWhileShortMusicDoesNot()
    {
        QTemporaryDir storage;
        QVERIFY(storage.isValid());
        Settings settings(storage.filePath(QStringLiteral("swiftify.conf")));
        ErrorCenter errors {nullptr};
        QNetworkAccessManager network;
        testing::FakeCore core;
        SpotifySession session(&core, nullptr, &network, &errors, nullptr, false);
        PlaybackController player(&core, &session, &settings, &errors);

        const auto settle = [] {
            for (int pass = 0; pass < 5; ++pass) {
                QCoreApplication::processEvents();
            }
        };
        const auto finishLoad = [&] {
            settle();
            const auto call = core.take(QStringLiteral("playFile"));
            QVERIFY(call);
            call->succeed();
            settle();
        };

        // 5-minute podcast episode (well below the 15-minute long-song threshold)
        Song episode = makeLocalSong(QStringLiteral("/podcasts/ep1.flac"),
                                     QStringLiteral("Episode 1"), QStringLiteral("Host"), 5 * 60 * 1000);
        episode.albumUri = QStringLiteral("youtube:podcast:MPSPPLshow1");
        // 5-minute regular music track (should NOT save resume position)
        Song regular = makeLocalSong(QStringLiteral("/music/short.flac"),
                                     QStringLiteral("Regular Track"), QStringLiteral("Band"), 5 * 60 * 1000);

        QSignalSpy resumed(&player, &PlaybackController::longSongResumed);
        player.play(episode, {episode, regular});
        finishLoad();
        core.duration = 5 * 60 * 1000;
        core.position = 90'000;
        QTRY_COMPARE_WITH_TIMEOUT(player.livePositionMs(), 90'000u, 2000);

        // Switching to the regular song saves the episode's resume position.
        player.skipForward();
        finishLoad();
        QCOMPARE(player.resumePositionMs(episode), 90'000);

        // Regular 5-minute music track advances past 30s, then switches back to episode.
        core.duration = 5 * 60 * 1000;
        core.position = 110'000;
        QTRY_COMPARE_WITH_TIMEOUT(player.livePositionMs(), 110'000u, 2000);

        core.log.clear();
        player.playFromQueue(episode);
        finishLoad();
        QCOMPARE(player.resumePositionMs(regular), 0);
        QVERIFY(core.log.contains(QStringLiteral("seek 90000")));
        QCOMPARE(resumed.count(), 1);
        QCOMPARE(resumed.at(0).at(0).toInt(), 90'000);
    }
};

QTEST_MAIN(M3uPlaylistTest)
#include "tst_m3u.moc"
