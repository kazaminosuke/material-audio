// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MaterialAudioCore

@MainActor
final class M3uPlaylistTests: XCTestCase {
    private func fakeReader(_ overrides: [String: LocalTags] = [:]) -> LocalFiles.TagReader {
        { url, _ in
            if let custom = overrides[url.lastPathComponent] { return custom }
            return LocalTags(
                title: url.deletingPathExtension().lastPathComponent,
                artist: "Local Artist", album: "Local Album", albumArtist: "Local Artist",
                trackNumber: 1, discNumber: 1, date: "2025", genre: "Indie",
                durationMs: 185_000, hasLyrics: false, artworkPath: nil
            )
        }
    }

    func testParsesExtendedM3uWithUtf8BomAndCrLf() {
        var raw = Data([0xEF, 0xBB, 0xBF])
        raw.append(Data(
            """
            #EXTM3U\r
            #PLAYLIST:  夜のお気に入り  \r
            # a plain comment\r
            #EXTINF:215.4,YOASOBI - アイドル\r
            tracks/idol.flac\r
            \r
            #EXTINF:-1,Title Only Song\r
            title_only.mp3\r
            #EXTINF:180 tvg-id="x",Artist One - Track - Remix\r
            /music/remix.opus\r
            """.utf8
        ))

        let doc = M3uPlaylist.parse(data: raw, fallbackName: "Fallback")
        XCTAssertTrue(doc.isValid)
        XCTAssertTrue(doc.extended)
        XCTAssertFalse(doc.truncated)
        XCTAssertEqual(doc.playlistName, "夜のお気に入り")
        XCTAssertEqual(doc.entries.count, 3)

        XCTAssertEqual(doc.entries[0].kind, .localPath)
        XCTAssertEqual(doc.entries[0].target, "tracks/idol.flac")
        XCTAssertEqual(doc.entries[0].artist, "YOASOBI")
        XCTAssertEqual(doc.entries[0].title, "アイドル")
        XCTAssertEqual(doc.entries[0].durationMs, 215_400)

        XCTAssertEqual(doc.entries[1].artist, "")
        XCTAssertEqual(doc.entries[1].title, "Title Only Song")
        XCTAssertEqual(doc.entries[1].durationMs, 0)

        XCTAssertEqual(doc.entries[2].artist, "Artist One")
        XCTAssertEqual(doc.entries[2].title, "Track - Remix")
        XCTAssertEqual(doc.entries[2].durationMs, 180_000)
    }

    func testParsesYouTubeSpotifyAndFileURLs() {
        let raw = Data(
            """
            #EXTM3U
            https://music.youtube.com/watch?v=NPdgPZ0u3zQ
            https://youtu.be/Pk9vPMurHVo?si=abc
            https://m.youtube.com/watch?v=eSW2LVbPThw
            http://www.youtube.com/watch?v=ScK0tLE_YS4
            youtube:track:ovhB2g13uPk
            ytm:track:abcdefgh123
            ytm:abcdefgh124
            spotify:track:4uLU6hMCjMI75M1A2tKUQC
            https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC
            file:///music/My%20Song.flac
            file://evil.example/share/secret.mp3
            https://music.youtube.com.evil.org/watch?v=NPdgPZ0u3zQ
            https://music.youtube.com/playlist?list=PLexample123
            https://example.com/stream.mp3
            """.utf8
        )

        let doc = M3uPlaylist.parse(data: raw, fallbackName: "Mixed")
        XCTAssertTrue(doc.isValid)
        XCTAssertEqual(doc.playlistName, "Mixed")
        XCTAssertEqual(doc.entries.count, 14)

        for i in 0..<7 {
            XCTAssertEqual(doc.entries[i].kind, .youtubeTrack)
        }
        XCTAssertEqual(doc.entries[0].target, "NPdgPZ0u3zQ")
        XCTAssertEqual(doc.entries[1].target, "Pk9vPMurHVo")
        XCTAssertEqual(doc.entries[2].target, "eSW2LVbPThw")
        XCTAssertEqual(doc.entries[3].target, "ScK0tLE_YS4")
        XCTAssertEqual(doc.entries[4].target, "ovhB2g13uPk")
        XCTAssertEqual(doc.entries[5].target, "abcdefgh123")
        XCTAssertEqual(doc.entries[6].target, "abcdefgh124")

        XCTAssertEqual(doc.entries[7].kind, .spotifyTrack)
        XCTAssertEqual(doc.entries[7].target, "4uLU6hMCjMI75M1A2tKUQC")
        XCTAssertEqual(doc.entries[8].kind, .spotifyTrack)

        XCTAssertEqual(doc.entries[9].kind, .localPath)
        XCTAssertEqual(doc.entries[9].target, "/music/My Song.flac")

        XCTAssertEqual(doc.entries[10].kind, .unsupportedURL)
        XCTAssertEqual(doc.entries[11].kind, .unsupportedURL)
        XCTAssertEqual(doc.entries[12].kind, .unsupportedURL)
        XCTAssertEqual(doc.entries[13].kind, .unsupportedURL)
    }

    func testEnforcesBoundsAndRejectsInvalidUtf8AndOverlongLines() {
        let oversized = Data(repeating: 0x61, count: M3uPlaylist.maxFileBytes + 1)
        XCTAssertFalse(M3uPlaylist.parse(data: oversized).isValid)

        XCTAssertFalse(M3uPlaylist.parse(data: Data([0xFF, 0xFE, 0x80, 0x81])).isValid)
        XCTAssertFalse(M3uPlaylist.parse(data: Data([0x23, 0x45, 0x58, 0x54, 0x0A, 0x00, 0x61])).isValid)

        var many = "#EXTM3U\n"
        for i in 0..<(M3uPlaylist.maxEntries + 25) {
            many += "track_\(i).mp3\n"
        }
        let capped = M3uPlaylist.parse(data: Data(many.utf8))
        XCTAssertTrue(capped.isValid)
        XCTAssertTrue(capped.truncated)
        XCTAssertEqual(capped.entries.count, M3uPlaylist.maxEntries)

        let overlong = "#EXTM3U\n#EXTINF:99,Stale Artist - Stale Title\n"
            + String(repeating: "x", count: M3uPlaylist.maxLineChars + 32)
            + "\nclean.flac\n"
        let skipped = M3uPlaylist.parse(data: Data(overlong.utf8))
        XCTAssertTrue(skipped.isValid)
        XCTAssertEqual(skipped.entries.count, 1)
        XCTAssertEqual(skipped.entries[0].target, "clean.flac")
        XCTAssertEqual(skipped.entries[0].title, "")
        XCTAssertEqual(skipped.entries[0].artist, "")
    }

    func testMatchesStrictlyAgainstIndexedLocalTracksOnly() {
        let indexed: [Track] = [
            Track(id: "file:///library/AlbumA/01.flac", title: "Avalon", artist: "Artist One",
                  durationMs: 180_000, source: .file(name: "/library/AlbumA/01.flac")),
            Track(id: "file:///library/AlbumB/01.flac", title: "Bluebird", artist: "Artist Two",
                  durationMs: 190_000, source: .file(name: "/library/AlbumB/01.flac")),
            Track(id: "file:///library/JP/idol.flac", title: "アイドル", artist: "YOASOBI",
                  durationMs: 210_000, source: .file(name: "/library/JP/idol.flac")),
            Track(id: "file:///library/Unique/comet.wav", title: "Comet", artist: "Solo",
                  durationMs: 200_000, source: .file(name: "/library/Unique/comet.wav")),
        ]
        let localURL: (Track) -> URL? = { track in
            if case let .file(path) = track.source { return URL(fileURLWithPath: path) }
            return nil
        }

        let raw = Data(
            """
            #EXTM3U
            /library/Unique/comet.wav
            AlbumA/01.flac
            C:\\Users\\Demo\\Music\\AlbumB\\01.flac
            #EXTINF:210,yoasobi - あいどる
            /completely/different/renamed_file.mp3
            /etc/passwd
            ../outside/unindexed_secret.flac
            """.utf8
        )

        let doc = M3uPlaylist.parse(data: raw)
        XCTAssertTrue(doc.isValid)
        let matched = M3uPlaylist.match(entries: doc.entries, indexedLocalTracks: indexed,
                                        localURL: localURL, baseDirectory: "/library")
        XCTAssertEqual(matched.localTracks.map(\.title), ["Comet", "Avalon", "Bluebird", "アイドル"])
        XCTAssertEqual(matched.unmatchedCount, 2)
    }

    func testFormatsAndRoundTripsM3u8WithSanitization() {
        let local = Track(id: "file:///library/tracks/song.flac",
                          title: "First\n#EXTINF:0,Injected",
                          artist: "Bad\r\nArtist",
                          durationMs: 185_600,
                          source: .file(name: "/library/tracks/song.flac"))
        let yt = Track(id: "NPdgPZ0u3zQ", title: "夜に駆ける", artist: "YOASOBI",
                       durationMs: 0, source: .youtube("NPdgPZ0u3zQ"))
        let localURL: (Track) -> URL? = { track in
            if case let .file(path) = track.source { return URL(fileURLWithPath: path) }
            return nil
        }

        let formatted = M3uPlaylist.formatM3u8(playlistName: "My\r\n#EXTM3U\nList",
                                               tracks: [local, yt], localURL: localURL)
        XCTAssertEqual(formatted.exportedCount, 2)
        XCTAssertEqual(formatted.skippedCount, 0)

        let text = String(decoding: formatted.data, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("#EXTM3U\n#PLAYLIST:My #EXTM3U List\n"))
        XCTAssertTrue(text.contains("#EXTINF:186,Bad Artist - First #EXTINF:0,Injected\n/library/tracks/song.flac\n"))
        XCTAssertTrue(text.contains("#EXTINF:-1,YOASOBI - 夜に駆ける\nhttps://music.youtube.com/watch?v=NPdgPZ0u3zQ\n"))

        let reparsed = M3uPlaylist.parse(data: formatted.data)
        XCTAssertTrue(reparsed.isValid)
        XCTAssertEqual(reparsed.playlistName, "My #EXTM3U List")
        XCTAssertEqual(reparsed.entries.count, 2)
        XCTAssertEqual(reparsed.entries[0].kind, .localPath)
        XCTAssertEqual(reparsed.entries[0].target, "/library/tracks/song.flac")
        XCTAssertEqual(reparsed.entries[1].kind, .youtubeTrack)
        XCTAssertEqual(reparsed.entries[1].target, "NPdgPZ0u3zQ")

        XCTAssertEqual(M3uPlaylist.suggestedFilename(for: "Road / Trip: 2026?"), "Road - Trip- 2026-.m3u8")
        XCTAssertEqual(M3uPlaylist.suggestedFilename(for: "...   "), "playlist.m3u8")
    }

    func testLibraryImportsStrictlyWithinRootsAndExportsRoundTrip() async throws {
        let dir = libraryTempDirectory()
        let appDir = dir.appendingPathComponent("app", isDirectory: true)
        let musicRoot = dir.appendingPathComponent("MusicRoot", isDirectory: true)
        let outsideRoot = dir.appendingPathComponent("Outside", isDirectory: true)
        let exportDir = dir.appendingPathComponent("Export", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: musicRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideRoot, withIntermediateDirectories: true)

        let song1 = musicRoot.appendingPathComponent("avalon.flac")
        let song2 = musicRoot.appendingPathComponent("bluebird.flac")
        let secret = outsideRoot.appendingPathComponent("secret.flac")
        try Data([1, 2, 3]).write(to: song1)
        try Data([4, 5, 6]).write(to: song2)
        try Data([7, 8, 9]).write(to: secret)

        let reader = fakeReader([
            "avalon.flac": LocalTags(title: "Avalon", artist: "Band A", album: "LP", durationMs: 180_000),
            "bluebird.flac": LocalTags(title: "Bluebird", artist: "Band B", album: "LP", durationMs: 195_000),
            "secret.flac": LocalTags(title: "Secret", artist: "Outside", album: "Forbidden", durationMs: 100_000),
        ])

        let catalog = FakeCatalog()
        let errors = Errors()
        let localFiles = LocalFiles(directory: appDir, errors: errors, tagReader: reader)
        let history = PlayHistory(fileURL: nil)
        let smart = SmartPlaylists(history: history, localFiles: localFiles, directory: appDir)
        let library = Library(catalog: catalog, localFiles: localFiles, smartPlaylists: smart,
                              errors: errors, directory: appDir)
        localFiles.onPlaylistsChanged = { [weak library] in library?.syncDeviceCollections() }

        XCTAssertEqual(localFiles.addSources([musicRoot]), 1)
        await localFiles.waitForScan()
        XCTAssertEqual(localFiles.songs.count, 2)

        let m3uURL = musicRoot.appendingPathComponent("roadtrip.m3u8")
        let canonicalSecret = secret.resolvingSymlinksInPath().standardizedFileURL.path
        let m3uContent = """
        #EXTM3U
        #PLAYLIST:Road Trip
        avalon.flac
        #EXTINF:195,Band B - Bluebird
        moved/renamed.mp3
        \(canonicalSecret)
        https://example.com/not-a-track
        """
        try Data(m3uContent.utf8).write(to: m3uURL)

        let outcome = await library.importM3uPlaylist(from: m3uURL, localOnly: true)
        XCTAssertTrue(outcome.ok)
        XCTAssertEqual(outcome.importedCount, 2)
        XCTAssertEqual(outcome.unmatchedCount, 2)
        XCTAssertEqual(outcome.playlistName, "Road Trip")
        let created = try XCTUnwrap(outcome.playlist)
        XCTAssertTrue(created.isLocal)
        XCTAssertEqual(localFiles.songs(of: created.id).map(\.title), ["Avalon", "Bluebird"])

        let exportedURL = try XCTUnwrap(library.exportM3u8(for: created, directory: exportDir))
        let reparsed = M3uPlaylist.parseFile(at: exportedURL)
        XCTAssertTrue(reparsed.isValid)
        XCTAssertEqual(reparsed.playlistName, "Road Trip")
        XCTAssertEqual(reparsed.entries.count, 2)
        XCTAssertEqual(reparsed.entries[0].artist, "Band A")
        XCTAssertEqual(reparsed.entries[0].title, "Avalon")
        XCTAssertEqual(reparsed.entries[1].artist, "Band B")
        XCTAssertEqual(reparsed.entries[1].title, "Bluebird")
    }

    func testLibraryImportsYouTubeM3uWhenSignedIn() async throws {
        let dir = libraryTempDirectory()
        let catalog = FakeCatalog()
        let errors = Errors()
        let localFiles = LocalFiles(directory: dir, errors: errors, tagReader: fakeReader())
        let history = PlayHistory(fileURL: nil)
        let smart = SmartPlaylists(history: history, localFiles: localFiles, directory: dir)
        let library = Library(catalog: catalog, localFiles: localFiles, smartPlaylists: smart,
                              errors: errors, directory: dir)
        library.setSignedIn(true)
        await library.waitForCollections()

        let m3uURL = dir.appendingPathComponent("ytm.m3u8")
        let content = """
        #EXTM3U
        #PLAYLIST:YouTube Mix
        #EXTINF:210,Artist - First
        https://music.youtube.com/watch?v=NPdgPZ0u3zQ
        ytm:Pk9vPMurHVo
        https://example.com/ignored
        """
        try Data(content.utf8).write(to: m3uURL)

        let outcome = await library.importM3uPlaylist(from: m3uURL, localOnly: false)
        XCTAssertTrue(outcome.ok)
        XCTAssertEqual(outcome.importedCount, 2)
        XCTAssertEqual(outcome.unmatchedCount, 1)
        let created = try XCTUnwrap(outcome.playlist)
        XCTAssertTrue(created.isYouTube)
        XCTAssertEqual(created.title, "YouTube Mix")
        XCTAssertTrue(catalog.actions.contains(.addToPlaylist(id: created.id, videoID: "NPdgPZ0u3zQ")))
        XCTAssertTrue(catalog.actions.contains(.addToPlaylist(id: created.id, videoID: "Pk9vPMurHVo")))
    }
}
