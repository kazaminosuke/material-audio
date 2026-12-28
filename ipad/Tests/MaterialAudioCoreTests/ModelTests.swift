// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

func libraryTempDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ma-lib-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

final class LyricsTests: XCTestCase {
    func testPlainLinesAndTags() {
        let plain = Lyrics.parse("[ar:someone]\none\n\ntwo\n")!
        XCTAssertEqual(plain.timing, .none)
        XCTAssertEqual(plain.lines.map(\.text), ["one", "two"])
        XCTAssertNil(plain.lineIndex(at: 1000))
        XCTAssertNil(Lyrics.parse("[00:01.00]\n...\n"))
        XCTAssertNil(Lyrics.parse(""))
        XCTAssertEqual(Lyrics.parse("[Chorus] sing")!.lines[0].text, "[Chorus] sing")
    }

    func testLineTimesOffsetAndRepeatedStamps() {
        let lyrics = Lyrics.parse("[offset:500]\n[00:10.00][00:30.00]again\n[00:20.00]middle", durationMs: 40_000)!
        XCTAssertEqual(lyrics.timing, .line)
        XCTAssertEqual(lyrics.lines.map(\.startMs), [9500, 19_500, 29_500])
        XCTAssertEqual(lyrics.lines.map(\.text), ["again", "middle", "again"])
        XCTAssertEqual(lyrics.lines.last!.endMs, 40_000)
        XCTAssertNil(lyrics.lineIndex(at: 9499))
        XCTAssertEqual(lyrics.lineIndex(at: 9500), 0)
        XCTAssertEqual(lyrics.lineIndex(at: 29_600), 2)
        XCTAssertEqual(lyrics.sungLength(line: 0, at: 9500), 5)
        XCTAssertEqual(lyrics.sungLength(line: 1, at: 9500), 0)
    }

    func testEnhancedWordsCountUtf16AndFillProportionally() {
        let lyrics = Lyrics.parse("[00:01.00]<00:01.00>𠮷 <00:02.00>ab<00:03.00>", durationMs: 9000)!
        XCTAssertEqual(lyrics.timing, .word)
        let line = lyrics.lines[0]
        XCTAssertEqual(line.text, "𠮷 ab")
        XCTAssertEqual(line.words.map(\.at), [0, 3])
        XCTAssertEqual(line.words.map(\.length), [2, 2])
        XCTAssertEqual(line.words.map(\.endMs), [2000, 3000])
        XCTAssertEqual(lyrics.sungLength(line: 0, at: 1500), 1)
        XCTAssertEqual(lyrics.sungLength(line: 0, at: 2000), 3)
        XCTAssertEqual(lyrics.sungLength(line: 0, at: 2500), 4)
        XCTAssertEqual(lyrics.sungLength(line: 0, at: 8000), 5)
    }

    func testStoreProtectsWordTimingsAndForgetsStalePCTiming() {
        let catalog = "[00:01.00]a b"
        var record = LyricsRecord()
        let base = LyricsStore.resolve(record: record, catalogText: catalog, durationMs: 9000)!
        record.timed = .init(sourceKey: LyricsStore.key(base.source!),
                             lyrics: Lyrics(lines: [LyricLine(startMs: 5, endMs: 9, text: "a b")], timing: .line),
                             model: "m")
        XCTAssertEqual(LyricsStore.resolve(record: record, catalogText: catalog, durationMs: 9000)!.origin, .pc)
        record.ignoresTimed = true
        XCTAssertEqual(LyricsStore.resolve(record: record, catalogText: catalog, durationMs: 9000)!.origin, .catalog)
        record.ignoresTimed = false
        record.userText = "other words"
        XCTAssertEqual(LyricsStore.resolve(record: record, catalogText: catalog, durationMs: 9000)!.origin, .user)
        record.userText = "[00:01.00]<00:01.00>a<00:02.00>b"
        let worded = LyricsStore.resolve(record: record, catalogText: catalog, durationMs: 9000)!
        XCTAssertNil(worded.source)
        XCTAssertEqual(worded.origin, .user)
    }

    func testSearchFolding() {
        XCTAssertTrue(matches("ｗｅｅｋｅｎｄ", ["Weekend Geometry"]))
        XCTAssertTrue(matches("cafe noir", ["Noir", "Café"]))
        XCTAssertTrue(matches("すいっち", ["スイッチひとつ"]))
        XCTAssertFalse(matches("か", ["が"]))
        XCTAssertFalse(matches("weekend zzz", ["Weekend"]))
        XCTAssertEqual(timeString(ms: 3_725_000), "1:02:05")
        XCTAssertEqual(timeString(ms: -1), "0:00")
    }
}

@MainActor
final class LibraryTests: XCTestCase {
    func testLikesPlaylistsAndImportsPersist() throws {
        let directory = libraryTempDirectory()
        let source = directory.appendingPathComponent("曲 one.m4a")
        try Data([1, 2, 3]).write(to: source)
        let store = LibraryStore(directory: directory)
        let a = FakeCatalog().albums[0].tracks[0], b = FakeCatalog().albums[0].tracks[1]
        store.setLiked(a, true)
        store.setLiked(b, true)
        store.setLiked(a, false)
        XCTAssertNil(store.createPlaylist("   "))
        let list = store.createPlaylist(" Mine ")!
        store.add(a, to: list.id)
        store.add(a, to: list.id)
        store.add(b, to: list.id)
        store.move(in: list.id, from: [1], to: 0)
        store.rename(list.id, to: "")
        let track = try store.importFile(at: source, title: " ", artist: "X", album: nil, durationMs: 1000)
        XCTAssertEqual(track.title, "曲 one")
        XCTAssertThrowsError(try store.importFile(at: source, title: nil, artist: nil, album: nil, durationMs: 0))
        store.add(track, to: list.id)

        let again = LibraryStore(directory: directory)
        XCTAssertEqual(again.likedIDs, [b.id])
        // a song is remembered while something names it
        XCTAssertEqual(again.track(a.id), a)
        XCTAssertEqual(again.playlists[0].title, "Mine")
        XCTAssertEqual(again.playlists[0].trackIDs, [b.id, a.id, track.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: again.url(of: track)!.path))
        again.deleteImport(track.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: again.url(of: track)!.path))
        XCTAssertEqual(again.playlists[0].trackIDs, [b.id, a.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        again.remove(a.id, from: list.id)
        again.deletePlaylist(list.id)
        let last = LibraryStore(directory: directory)
        XCTAssertTrue(last.playlists.isEmpty)
        XCTAssertNil(last.track(a.id))
        XCTAssertEqual(last.track(b.id), b)
    }

    func testDamagedLibraryIsKeptAside() throws {
        let directory = libraryTempDirectory()
        try Data("{".utf8).write(to: directory.appendingPathComponent("library.json"))
        let store = LibraryStore(directory: directory)
        XCTAssertTrue(store.playlists.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("library.damaged.json").path))
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

final class ModelsAndQueryTests: XCTestCase {
    func testLegacyTrackAndCardDecodeWithDefaults() throws {
        let trackJSON = """
        {"id":"abc12345678","title":"Sky","artist":"Band","album":"LP","albumID":"MPRE123","artistID":"UC123","durationMs":180000,"source":{"youtube":{"_0":"abc12345678"}}}
        """
        let track = try JSONDecoder().decode(Track.self, from: Data(trackJSON.utf8))
        XCTAssertTrue(track.isYouTubeMusic)
        XCTAssertTrue(track.isPlayable)
        XCTAssertFalse(track.isExplicit)
        XCTAssertEqual(track.uri, "youtube:track:abc12345678")
        XCTAssertEqual(track.shareURL?.absoluteString, "https://music.youtube.com/watch?v=abc12345678")

        let cardJSON = """
        {"kind":"playlist","id":"PLtest123","title":"Mix","detail":"Owner","owned":true}
        """
        let card = try JSONDecoder().decode(Card.self, from: Data(cardJSON.utf8))
        XCTAssertTrue(card.isYouTube)
        XCTAssertFalse(card.isLocal)
        XCTAssertFalse(card.isSmart)
        XCTAssertEqual(card.songCount, -1)
        XCTAssertNil(card.visibility) // the service did not say
        XCTAssertEqual(card.shareURL?.absoluteString, "https://music.youtube.com/playlist?list=PLtest123")

        let localCard = Card(kind: .playlist, id: "local:abc", title: "Local")
        XCTAssertTrue(localCard.isLocal)
        XCTAssertNil(localCard.shareURL)

        let smartCard = Card(kind: .playlist, id: "smart:abc", title: "Smart")
        XCTAssertTrue(smartCard.isSmart)
        XCTAssertNil(smartCard.shareURL)
    }

    func testYouTubeMusicLinkParsingAndFormatting() {
        XCTAssertEqual(YouTubeMusicLink.parse("https://music.youtube.com/watch?v=dQw4w9WgXcQ"),
                       YouTubeMusicLink(kind: .track, id: "dQw4w9WgXcQ"))
        XCTAssertEqual(YouTubeMusicLink.parse("https://youtu.be/dQw4w9WgXcQ"),
                       YouTubeMusicLink(kind: .track, id: "dQw4w9WgXcQ"))
        XCTAssertEqual(YouTubeMusicLink.parse("https://music.youtube.com/playlist?list=PL12345"),
                       YouTubeMusicLink(kind: .playlist, id: "PL12345"))
        XCTAssertEqual(YouTubeMusicLink.parse("https://music.youtube.com/browse/MPREb_abc123"),
                       YouTubeMusicLink(kind: .album, id: "MPREb_abc123"))
        let artistID = "UC" + String(repeating: "a", count: 22)
        XCTAssertEqual(YouTubeMusicLink.parse("https://music.youtube.com/channel/\(artistID)"),
                       YouTubeMusicLink(kind: .artist, id: artistID))
        XCTAssertEqual(YouTubeMusicLink.parse("https://music.youtube.com/browse/\(artistID)"),
                       YouTubeMusicLink(kind: .artist, id: artistID))
        XCTAssertEqual(YouTubeMusicLink.parse("https://music.youtube.com/browse/VLPL12345"),
                       YouTubeMusicLink(kind: .playlist, id: "VLPL12345"))
        XCTAssertEqual(YouTubeMusicLink.parse("youtube:track:dQw4w9WgXcQ"),
                       YouTubeMusicLink(kind: .track, id: "dQw4w9WgXcQ"))

        // Rejected forms
        XCTAssertNil(YouTubeMusicLink.parse("http://music.youtube.com/watch?v=dQw4w9WgXcQ"))
        XCTAssertNil(YouTubeMusicLink.parse("https://evil.example/watch?v=dQw4w9WgXcQ"))
        XCTAssertNil(YouTubeMusicLink.parse("https://music.youtube.com/watch?v=short"))
        XCTAssertNil(YouTubeMusicLink.parse("https://music.youtube.com/watch?v=dQw4w9WgXcQ&v=other123456"))
        XCTAssertNil(YouTubeMusicLink.parse("https://music.youtube.com:8443/watch?v=dQw4w9WgXcQ"))

        // VL prefix stripped when formatting playlist share URL
        XCTAssertEqual(YouTubeMusicLink.shareURL(kind: .playlist, id: "VLPL999")?.absoluteString,
                       "https://music.youtube.com/playlist?list=PL999")
    }

    func testSongQueryFiltersFieldsPhrasesNegationAndDuration() {
        let track1 = Track(id: "1", title: "Don't Stop Me Now", artist: "Queen", album: "Jazz", durationMs: 209_000, source: .youtube("1"))
        let track2 = Track(id: "2", title: "Radio Ga Ga", artist: "Queen", album: "The Works", durationMs: 348_000, source: .youtube("2"))
        let track3 = Track(id: "3", title: "スイッチひとつ", artist: "薄荷回路", album: "深夜", durationMs: 54_000, source: .youtube("3"))

        XCTAssertTrue(SongQuery("dont stop").matches(track1))
        XCTAssertTrue(SongQuery("\"stop me\" -radio").matches(track1))
        XCTAssertFalse(SongQuery("\"stop me\" -stop").matches(track1))
        XCTAssertTrue(SongQuery("a:queen al:works").matches(track2))
        XCTAssertFalse(SongQuery("a:queen al:works").matches(track1))
        XCTAssertTrue(SongQuery("time>5:00").matches(track2))
        XCTAssertFalse(SongQuery("time>5:00").matches(track1))
        XCTAssertTrue(SongQuery("length<=60").matches(track3))
        XCTAssertTrue(SongQuery("duration:3:29").matches(track1))
        XCTAssertTrue(SongQuery("すいっち").matches(track3))
    }

    func testPlaylistCoversSaveReplaceValidateAndSweep() throws {
        let dir = libraryTempDirectory().appendingPathComponent("covers", isDirectory: true)
        let covers = PlaylistCovers(directory: dir)
        XCTAssertFalse(PlaylistCovers.isValidFilename("../escape.jpg"))
        XCTAssertFalse(PlaylistCovers.isValidFilename("bad.png"))
        XCTAssertTrue(PlaylistCovers.isValidFilename("abc_123-def.jpg"))

        let first = try XCTUnwrap(covers.save(jpeg: Data([0xFF, 0xD8, 0xFF]), for: "local:pl1"))
        XCTAssertNotNil(covers.url(for: first))

        let second = try XCTUnwrap(covers.save(jpeg: Data([0xFF, 0xD8, 0x00]), for: "local:pl1", replacing: first))
        XCTAssertNotEqual(first, second)
        XCTAssertNil(covers.url(for: first))
        XCTAssertNotNil(covers.url(for: second))

        let orphan = dir.appendingPathComponent("orphan.jpg")
        try Data([1, 2, 3]).write(to: orphan)
        covers.sweep(keeping: [second])
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertNotNil(covers.url(for: second))
    }

    func testTrackNavigableArtistsDeduplicatesAndFallsBack() {
        let multi = Track(
            id: "v1",
            title: "Collab",
            artist: "Alpha, Beta",
            artistID: "UCalpha00000000000000001",
            durationMs: 200_000,
            source: .youtube("v1"),
            artists: [
                Card(kind: .artist, id: "UCalpha00000000000000001", title: "Alpha"),
                Card(kind: .artist, id: "", title: "Unlinked"),
                Card(kind: .artist, id: "UCbeta000000000000000002", title: "Beta"),
                Card(kind: .artist, id: "UCalpha00000000000000001", title: "Alpha"),
            ]
        )
        XCTAssertEqual(multi.navigableArtists.map(\.id), ["UCalpha00000000000000001", "UCbeta000000000000000002"])
        XCTAssertEqual(multi.navigableArtists.map(\.title), ["Alpha", "Beta"])

        let legacy = Track(
            id: "v2",
            title: "Solo",
            artist: "Solo Artist",
            artistID: "UCsolo000000000000000003",
            durationMs: 180_000,
            source: .youtube("v2")
        )
        XCTAssertEqual(legacy.navigableArtists.map(\.id), ["UCsolo000000000000000003"])
        XCTAssertEqual(legacy.navigableArtists.map(\.title), ["Solo Artist"])

        let local = Track(
            id: "file:1",
            title: "Local",
            artist: "Local Artist",
            artistID: "UCsolo000000000000000003",
            durationMs: 180_000,
            source: .file(name: "song.m4a")
        )
        XCTAssertTrue(local.navigableArtists.isEmpty)
    }

    func testCoreReplyAlbumAndTrackParseMultiArtistLinks() throws {
        let albumReply = try CoreReply.object("""
        {
            "id": "MPREb_multi",
            "title": "Split EP",
            "year": "2026",
            "category": "ep",
            "artists": [
                {"id": "UCartist0000000000000001", "name": "First Artist"},
                {"id": "UCartist0000000000000002", "name": "Second Artist"},
                {"id": "UCartist0000000000000001", "name": "First Artist"}
            ],
            "items": [
                {
                    "id": "track123456",
                    "name": "Track One",
                    "artists": "First Artist, Second Artist",
                    "artistItems": [
                        {"id": "", "name": "Unlinked"},
                        {"id": "UCartist0000000000000001", "name": "First Artist"},
                        {"id": "UCartist0000000000000002", "name": "Second Artist"}
                    ],
                    "durationMs": 210000,
                    "isPlayable": true
                }
            ]
        }
        """)

        let page = CoreReply.page(albumReply, route: .album("MPREb_multi"))
        XCTAssertEqual(page.albumArtistItems.map(\.id), ["UCartist0000000000000001", "UCartist0000000000000002"])
        XCTAssertEqual(page.albumArtistItems.map(\.title), ["First Artist", "Second Artist"])
        XCTAssertEqual(page.albumArtists, "First Artist, Second Artist")

        let track = try XCTUnwrap(page.tracks.first)
        XCTAssertEqual(track.artistID, "UCartist0000000000000001")
        XCTAssertEqual(track.navigableArtists.map(\.id), ["UCartist0000000000000001", "UCartist0000000000000002"])

        let explicitReply = try CoreReply.object("""
        {
            "id": "MPREb_explicit",
            "title": "Duet",
            "artists": "A, B",
            "artistItems": [
                {"id": "UCa000000000000000000001", "name": "A"},
                {"id": "UCb000000000000000000002", "name": "B"}
            ],
            "items": []
        }
        """)
        let explicitPage = CoreReply.page(explicitReply, route: .album("MPREb_explicit"))
        XCTAssertEqual(explicitPage.albumArtists, "A, B")
        XCTAssertEqual(explicitPage.albumArtistItems.map(\.id), ["UCa000000000000000000001", "UCb000000000000000000002"])
    }

    @MainActor
    func testCollectionModelLoadsAlbumArtistLinks() async {
        let dir = libraryTempDirectory()
        let catalog = FakeCatalog()
        let errors = Errors()
        let localFiles = LocalFiles(directory: dir, errors: errors)
        let history = PlayHistory(fileURL: nil)
        let smart = SmartPlaylists(history: history, localFiles: localFiles, directory: dir)
        let library = Library(catalog: catalog, localFiles: localFiles, smartPlaylists: smart,
                              errors: errors, directory: dir)

        let artistA = Card(kind: .artist, id: "UCa000000000000000000001", title: "Artist A")
        let artistB = Card(kind: .artist, id: "UCb000000000000000000002", title: "Artist B")
        var page = CollectionPage(title: "Dual LP", tracks: [])
        page.albumArtists = "Artist A, Artist B"
        page.albumArtistItems = [artistA, Card(kind: .artist, id: "", title: "NoID"), artistB]
        catalog.setPage(page, for: .album("MPREb_dual"))

        let model = library.collection(.album(Card(kind: .album, id: "MPREb_dual", title: "Dual LP")))
        model.load()
        await model.waitForLoad()
        XCTAssertEqual(model.artists.map(\.id), [artistA.id, artistB.id])
        XCTAssertEqual(model.artists.map(\.title), ["Artist A", "Artist B"])

        // Compilation with "Various Artists" does not falsely bind to a single track's artist.
        let guestTrack = Track(
            id: "vcomp1",
            title: "Guest Track",
            artist: "Artist A",
            artistID: artistA.id,
            durationMs: 180_000,
            source: .youtube("vcomp1"),
            artists: [artistA]
        )
        var compilation = CollectionPage(title: "Comp", tracks: [guestTrack])
        compilation.albumArtists = "Various Artists"
        catalog.setPage(compilation, for: .album("MPREb_comp"))
        let compModel = library.collection(.album(Card(kind: .album, id: "MPREb_comp", title: "Comp")))
        compModel.load()
        await compModel.waitForLoad()
        XCTAssertTrue(compModel.artists.isEmpty)
    }
}
