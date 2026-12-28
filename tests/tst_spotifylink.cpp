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

#include "library/YoutubeCards.h"
#include "spotify/SpotifyJson.h"
#include "spotify/SpotifyLink.h"
#include "spotify/SpotifyTypes.h"

#include "youtube/YouTubeMusicLink.h"

#include <QJsonArray>
#include <QJsonObject>
#include <QTest>

using namespace swiftify;
using Kind = SpotifyLink::Kind;

Q_DECLARE_METATYPE(swiftify::SpotifyLink::Kind)

namespace {
const QString kId = QStringLiteral("4uLU6hMCjMI75M1A2tKUQC");
}

class SpotifyLinkTest : public QObject {
    Q_OBJECT

private:
    static void addLinkKinds()
    {
        QTest::addColumn<QString>("kindName");
        QTest::addColumn<Kind>("kind");

        QTest::newRow("track") << "track" << Kind::Track;
        QTest::newRow("album") << "album" << Kind::Album;
        QTest::newRow("playlist") << "playlist" << Kind::Playlist;
        QTest::newRow("artist") << "artist" << Kind::Artist;
    }

private slots:
    void playlistsWithNoOwnerUseTheirOwnProvider()
    {
        Playlist playlist;
        playlist.id = QStringLiteral("PLexample");
        playlist.uri = QStringLiteral("youtube:playlist:PLexample");
        QCOMPARE(playlist.ownerDisplayName(), QStringLiteral("YouTube Music"));
        playlist.ownerName = QStringLiteral("A listener");
        QCOMPARE(playlist.ownerDisplayName(), QStringLiteral("A listener"));
        playlist.uri = QStringLiteral("spotify:playlist:4uLU6hMCjMI75M1A2tKUQC");
        playlist.ownerName.clear();
        QCOMPARE(playlist.ownerDisplayName(), QStringLiteral("Spotify"));
    }

    void youtubeMusicLinkOpeningAndSharing()
    {
        using YoutubeKind = YouTubeMusicLink::Kind;
        const auto track = parseYouTubeMusicLink(QStringLiteral("https://youtu.be/NPdgPZ0u3zQ?si=tracking"));
        QVERIFY(track);
        QCOMPARE(track->kind, YoutubeKind::Track);
        QCOMPARE(youtubeMusicShareLink(track->kind, track->id),
                 QStringLiteral("https://music.youtube.com/watch?v=NPdgPZ0u3zQ"));
        const auto album = parseYouTubeMusicLink(QStringLiteral("youtube:album:MPREb_example"));
        QVERIFY(album);
        QCOMPARE(album->kind, YoutubeKind::Album);
        QCOMPARE(youtubeMusicShareLink(album->kind, album->id),
                 QStringLiteral("https://music.youtube.com/browse/MPREb_example"));
        const auto artist = parseYouTubeMusicLink(
            QStringLiteral("https://music.youtube.com/channel/UCabcdefghijklmnopqrstuv"));
        QVERIFY(artist);
        QCOMPARE(artist->kind, YoutubeKind::Artist);
        const auto playlist = parseYouTubeMusicLink(QStringLiteral("https://music.youtube.com/browse/VLPL_example"));
        QVERIFY(playlist);
        QCOMPARE(playlist->kind, YoutubeKind::Playlist);
        QCOMPARE(youtubeMusicShareLink(playlist->kind, playlist->id),
                 QStringLiteral("https://music.youtube.com/playlist?list=PL_example"));
    }

    void youtubeMusicLinkRejectsUnknownOriginsAndAmbiguousIds()
    {
        const QStringList invalid{
            QStringLiteral("https://music.youtube.com.example.org/watch?v=NPdgPZ0u3zQ"),
            QStringLiteral("https://user@music.youtube.com/watch?v=NPdgPZ0u3zQ"),
            QStringLiteral("https://music.youtube.com:444/watch?v=NPdgPZ0u3zQ"),
            QStringLiteral("http://music.youtube.com/watch?v=NPdgPZ0u3zQ"),
            QStringLiteral("https://music.youtube.com/watch?v=NPdgPZ0u3zQ&v=Pk9vPMurHVo"),
            QStringLiteral("https://music.youtube.com/watch?v=NPdgPZ0u3zQ%00"),
            QStringLiteral("https://youtu.be/NPdgPZ0u3zQ/extra"),
            QStringLiteral("youtube:artist:wrong-id"),
        };
        for (const auto &url : invalid) QVERIFY2(!parseYouTubeMusicLink(url), qPrintable(url));
        QVERIFY(youtubeMusicShareLink(YouTubeMusicLink::Kind::Playlist, QStringLiteral("VL")).isEmpty());

        Song debug;
        debug.uri = QStringLiteral("swiftify:debug:loading");
        QVERIFY(debug.shareUrl().isEmpty());
        Song yt;
        yt.uri = QStringLiteral("youtube:track:NPdgPZ0u3zQ");
        QCOMPARE(yt.shareUrl(), QStringLiteral("https://music.youtube.com/watch?v=NPdgPZ0u3zQ"));
        Song sp;
        sp.uri = QStringLiteral("spotify:track:") + kId;
        QCOMPARE(sp.shareUrl(), QStringLiteral("https://open.spotify.com/track/") + kId);
    }


    void aSpotifyUrlNamesWhatItOpens_data() { addLinkKinds(); }

    void aSpotifyUrlNamesWhatItOpens()
    {
        // Given
        QFETCH(QString, kindName);
        QFETCH(Kind, kind);
        const QString input = QStringLiteral("https://open.spotify.com/%1/%2").arg(kindName, kId);

        // When
        const auto link = parseSpotifyLink(input);

        // Then
        QVERIFY(link);
        QCOMPARE(link->kind, kind);
        QCOMPARE(link->id, kId);
    }

    void aSpotifyUriNamesWhatItOpens_data() { addLinkKinds(); }

    void aSpotifyUriNamesWhatItOpens()
    {
        // Given
        QFETCH(QString, kindName);
        QFETCH(Kind, kind);
        const QString input = QStringLiteral("spotify:%1:%2").arg(kindName, kId);

        // When
        const auto link = parseSpotifyLink(input);

        // Then
        QVERIFY(link);
        QCOMPARE(link->kind, kind);
        QCOMPARE(link->id, kId);
    }

    void aLocaleSegmentIsIgnored()
    {
        // Given
        const QString input = QStringLiteral("https://open.spotify.com/intl-de/album/%1").arg(kId);

        // When
        const auto link = parseSpotifyLink(input);

        // Then
        QVERIFY(link);
        QCOMPARE(link->kind, Kind::Album);
        QCOMPARE(link->id, kId);
    }

    void aQueryStringIsIgnored()
    {
        // Given
        const QString input = QStringLiteral("https://open.spotify.com/track/%1?si=abc123").arg(kId);

        // When
        const auto link = parseSpotifyLink(input);

        // Then
        QVERIFY(link);
        QCOMPARE(link->kind, Kind::Track);
        QCOMPARE(link->id, kId);
    }

    void aTrailingSlashAndSurroundingSpacesAreIgnored()
    {
        // Given
        const QString input = QStringLiteral(" https://open.spotify.com/artist/%1/ ").arg(kId);

        // When
        const auto link = parseSpotifyLink(input);

        // Then
        QVERIFY(link);
        QCOMPARE(link->kind, Kind::Artist);
        QCOMPARE(link->id, kId);
    }

    void httpIsAcceptedLikeHttps()
    {
        // Given
        const QString input = QStringLiteral("http://open.spotify.com/track/%1").arg(kId);

        // When
        const auto link = parseSpotifyLink(input);

        // Then
        QVERIFY(link);
        QCOMPARE(link->kind, Kind::Track);
        QCOMPARE(link->id, kId);
    }

    void somethingElseIsNotALink_data()
    {
        QTest::addColumn<QString>("input");

        QTest::newRow("empty") << QString();
        QTest::newRow("plain text") << QStringLiteral("radiohead");
        QTest::newRow("other host") << QStringLiteral("https://example.com/track/%1").arg(kId);
        QTest::newRow("host with spotify as prefix") << QStringLiteral("https://open.spotify.com.evil.test/track/%1").arg(kId);
        QTest::newRow("host with spotify as suffix") << QStringLiteral("https://evilopen.spotify.com/track/%1").arg(kId);
        QTest::newRow("user") << QStringLiteral("https://open.spotify.com/user/%1").arg(kId);
        QTest::newRow("show") << QStringLiteral("https://open.spotify.com/show/%1").arg(kId);
        QTest::newRow("episode") << QStringLiteral("https://open.spotify.com/episode/%1").arg(kId);
        QTest::newRow("one segment") << QStringLiteral("https://open.spotify.com/track");
        QTest::newRow("three segments") << QStringLiteral("https://open.spotify.com/track/%1/extra").arg(kId);
        QTest::newRow("uri without id") << QStringLiteral("spotify:track");
        QTest::newRow("uri with too many parts") << QStringLiteral("spotify:track:a:b");
        QTest::newRow("uri of user") << QStringLiteral("spotify:user:%1").arg(kId);
    }

    void somethingElseIsNotALink()
    {
        // Given
        QFETCH(QString, input);

        // When
        const auto link = parseSpotifyLink(input);

        // Then
        QVERIFY(!link);
    }

    void anIdOfTheWrongShapeIsRejected_data()
    {
        QTest::addColumn<QString>("input");

        QTest::newRow("too short") << QStringLiteral("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQ");
        QTest::newRow("with dash") << QStringLiteral("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKU-C");
        QTest::newRow("with underscore") << QStringLiteral("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKU_C");
        QTest::newRow("empty") << QStringLiteral("https://open.spotify.com/track/");
    }

    void anIdOfTheWrongShapeIsRejected()
    {
        // Given
        QFETCH(QString, input);

        // When
        const auto link = parseSpotifyLink(input);

        // Then
        QVERIFY(!link);
    }

    void songAndAlbumExposeIndividualArtistItems()
    {
        Artist first {QStringLiteral("UCartist1"), QStringLiteral("DECO*27"), {}, QStringLiteral("youtube:artist:UCartist1")};
        Artist second {QStringLiteral("UCartist2"), QStringLiteral("PinocchioP"), {}, QStringLiteral("youtube:artist:UCartist2")};
        Artist unnamed {QStringLiteral("UCartist3"), QString(), {}, QStringLiteral("youtube:artist:UCartist3")};

        Song song;
        song.name = QStringLiteral("Collab");
        song.artists = QStringLiteral("DECO*27, PinocchioP");
        song.albumId = QStringLiteral("MPREb_collab");
        song.albumName = QStringLiteral("Collab EP");
        song.albumUri = QStringLiteral("youtube:album:MPREb_collab");
        song.uri = QStringLiteral("youtube:track:abcdefghijk");
        song.artistItems = {first, second, unnamed};

        const QVariantList exposed = song.artistItemList();
        QCOMPARE(exposed.size(), 2);
        QCOMPARE(exposed.at(0).value<Artist>(), first);
        QCOMPARE(exposed.at(1).value<Artist>(), second);

        const Album destination = song.albumDestination();
        QCOMPARE(destination.artistItems.size(), 3);
        QCOMPARE(destination.artistItemList().size(), 2);
        QCOMPARE(destination.artistItemList().at(1).value<Artist>(), second);

        const QJsonObject ytCard {
            {QStringLiteral("id"), QStringLiteral("MPREb_collab")},
            {QStringLiteral("name"), QStringLiteral("Collab EP")},
            {QStringLiteral("artists"), QStringLiteral("DECO*27, PinocchioP")},
            {QStringLiteral("uri"), QStringLiteral("youtube:album:MPREb_collab")},
            {QStringLiteral("artistItems"), QJsonArray {
                QJsonObject {{QStringLiteral("id"), QStringLiteral("UCartist1")}, {QStringLiteral("name"), QStringLiteral("DECO*27")}},
                QJsonObject {{QStringLiteral("id"), QStringLiteral("UCartist2")}, {QStringLiteral("name"), QStringLiteral("PinocchioP")}},
            }},
        };
        const Album ytAlbum = youtubeAlbum(ytCard);
        QCOMPARE(ytAlbum.artistItems.size(), 2);
        QCOMPARE(ytAlbum.artistItems.at(0).uri, QStringLiteral("youtube:artist:UCartist1"));
        QCOMPARE(ytAlbum.artistItems.at(1).name, QStringLiteral("PinocchioP"));

        const QJsonObject spAlbumJson {
            {QStringLiteral("id"), kId},
            {QStringLiteral("uri"), QStringLiteral("spotify:album:") + kId},
            {QStringLiteral("name"), QStringLiteral("Split")},
            {QStringLiteral("artists"), QJsonArray {
                QJsonObject {{QStringLiteral("id"), QStringLiteral("a1")}, {QStringLiteral("uri"), QStringLiteral("spotify:artist:a1")}, {QStringLiteral("name"), QStringLiteral("One")}},
                QJsonObject {{QStringLiteral("id"), QStringLiteral("a2")}, {QStringLiteral("uri"), QStringLiteral("spotify:artist:a2")}, {QStringLiteral("name"), QStringLiteral("Two")}},
            }},
        };
        const auto spAlbum = json::album(spAlbumJson);
        QVERIFY(spAlbum);
        QCOMPARE(spAlbum->artistItems.size(), 2);
        QCOMPARE(spAlbum->artistItems.at(1).id, QStringLiteral("a2"));
        QCOMPARE(spAlbum->artistItemList().at(1).value<Artist>().name, QStringLiteral("Two"));
    }
};

QTEST_GUILESS_MAIN(SpotifyLinkTest)
#include "tst_spotifylink.moc"
