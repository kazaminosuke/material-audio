// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MaterialAudioCore

@MainActor
final class LocalFilesTests: XCTestCase {
    private func fakeReader(_ overrides: [String: LocalTags] = [:]) -> LocalFiles.TagReader {
        { url, _ in
            if let custom = overrides[url.lastPathComponent] { return custom }
            return LocalTags(
                title: url.deletingPathExtension().lastPathComponent,
                artist: "Local Artist", album: "Local Album", albumArtist: "Local Artist",
                trackNumber: 1, discNumber: 1, date: "2025", genre: "Indie",
                durationMs: 185_000, hasLyrics: true, artworkPath: nil
            )
        }
    }

    /// Every update and new signature may put the app's data somewhere else.
    func testMusicSurvivesAMoveOfTheAppsContainer() async throws {
        let containers = libraryTempDirectory().appendingPathComponent("Containers/Data/Application", isDirectory: true)
        let before = containers.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let after = containers.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let other = containers.appendingPathComponent(UUID().uuidString).appendingPathComponent("Documents/x.flac")
        let inside = "Library/Application Support/MaterialAudio"
        let manager = FileManager.default
        try manager.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([9]).write(to: other)

        do {
            let directory = before.appendingPathComponent(inside, isDirectory: true)
            let files = LocalFiles(directory: directory, tagReader: fakeReader())
            try manager.createDirectory(at: files.musicDirectory, withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: files.musicDirectory.appendingPathComponent("a song.flac"))
            files.addSources([files.musicDirectory, other.deletingLastPathComponent()])
            await files.waitForScan()
            XCTAssertEqual(files.songs.count, 2)
            let song = try XCTUnwrap(files.songs.first { $0.title == "a song" })
            XCTAssertNotNil(files.createPlaylist(name: "Mine", description: "", coverJPEG: nil, first: song))
            PlayHistory(directory: directory).record(song, startedAt: Date(), listenedMs: 60_000)
            LyricsStore(directory: directory.appendingPathComponent("Lyrics")).setDelayMs(250, for: song.id)
            // as it is for whoever updates to this version
            try? manager.removeItem(at: directory.appendingPathComponent("container-id"))
        }

        for (from, to) in [(before, after), (after, before)] {
            try manager.moveItem(at: from, to: to)
            let directory = to.appendingPathComponent(inside, isDirectory: true)
            let files = LocalFiles(directory: directory, tagReader: fakeReader())
            let song = try XCTUnwrap(files.songs.first { $0.title == "a song" })
            XCTAssertTrue(manager.fileExists(atPath: try XCTUnwrap(files.url(of: song)).path))
            XCTAssertEqual(PlayHistory(directory: directory).records.map(\.track.id), [song.id])
            XCTAssertEqual(LyricsStore(directory: directory.appendingPathComponent("Lyrics")).delayMs(for: song.id), 250)
            files.rescan()
            await files.waitForScan()
            // the other app's folder has not moved
            XCTAssertEqual(files.songs.count, 2)
            XCTAssertEqual(files.allSongs.count, 2)
        }
    }

    func testAnUnreadablePlaylistFileCostsNoSongs() throws {
        let directory = libraryTempDirectory()
        let copies = directory.appendingPathComponent("local-playlist-tracks/0123456789ab", isDirectory: true)
        try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
        let song = copies.appendingPathComponent("song.flac")
        try Data([1]).write(to: song)
        try Data("{\"version\":1,\"playl".utf8).write(to: directory.appendingPathComponent("local-playlists.json"))
        let files = LocalFiles(directory: directory, tagReader: fakeReader())
        XCTAssertTrue(files.playlists.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: song.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("local-playlists.json.unreadable").path))
    }

    func testSourcesDeduplicationScanningAndCaching() async throws {
        let dir = libraryTempDirectory()
        let rootFolder = dir.appendingPathComponent("MusicRoot", isDirectory: true)
        let subFolder = rootFolder.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: subFolder, withIntermediateDirectories: true)

        let songA = subFolder.appendingPathComponent("02_beta.flac")
        let songB = rootFolder.appendingPathComponent("01_alpha.mp3")
        let notes = rootFolder.appendingPathComponent("readme.txt")
        try Data([1, 2, 3, 4]).write(to: songA)
        try Data([5, 6, 7, 8]).write(to: songB)
        try Data("hello".utf8).write(to: notes)

        let readCount = Counter()
        let reader: LocalFiles.TagReader = { url, _ in
            readCount.add()
            let num = url.lastPathComponent.hasPrefix("01") ? 1 : 2
            return LocalTags(title: url.deletingPathExtension().lastPathComponent,
                             artist: "Band", album: "LP", albumArtist: "Band",
                             trackNumber: num, discNumber: 1, date: "2024", genre: "Rock",
                             durationMs: 120_000, hasLyrics: false, artworkPath: nil)
        }

        let files = LocalFiles(directory: dir.appendingPathComponent("app", isDirectory: true), tagReader: reader)
        XCTAssertEqual(files.addSources([subFolder, notes]), 1) // notes skipped
        await files.waitForScan()
        XCTAssertEqual(files.songs.count, 1)

        // Adding parent subsumes child
        XCTAssertEqual(files.addSources([rootFolder]), 1)
        await files.waitForScan()
        XCTAssertEqual(files.sources.count, 1)
        XCTAssertEqual(files.songs.map(\.title), ["01_alpha", "02_beta"])
        let readsAfterFirstFullScan = readCount.value

        // Adding child again is ignored (already covered by parent)
        XCTAssertEqual(files.addSources([subFolder]), 0)

        // Rescan hits size+mtime cache and does not re-read tags
        files.rescan()
        await files.waitForScan()
        XCTAssertEqual(readCount.value, readsAfterFirstFullScan)

        // Tags lookup & URL resolution
        let first = files.songs[0]
        XCTAssertEqual(files.tags(of: first)?.genre, "Rock")
        XCTAssertEqual(files.url(of: first)?.lastPathComponent, "01_alpha.mp3")

        // Remove source clears indexed tracks
        files.removeSource(files.sources[0].id)
        await files.waitForScan()
        XCTAssertTrue(files.songs.isEmpty)
    }

    func testTagEditingAndLocalPlaylistsCRUD() async throws {
        let dir = libraryTempDirectory()
        let folder = dir.appendingPathComponent("Album", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let songFile = folder.appendingPathComponent("track.flac")
        let lrcFile = folder.appendingPathComponent("track.lrc")
        try Data([1, 2, 3]).write(to: songFile)
        try Data("[00:01.00]hello".utf8).write(to: lrcFile)

        let updatedTitle = LockedBox("Original")
        let reader: LocalFiles.TagReader = { _, _ in
            LocalTags(title: updatedTitle.value, artist: "Artist", album: "LP", durationMs: 90_000)
        }
        let writer: LocalFiles.TagWriter = { _, tags, _, _ in
            updatedTitle.value = tags.title
            return nil
        }

        let files = LocalFiles(directory: dir.appendingPathComponent("app", isDirectory: true),
                               tagReader: reader, tagWriter: writer)
        files.addFiles([songFile], to: nil)
        await files.waitForCopy()
        XCTAssertEqual(files.songs.count, 1)
        XCTAssertEqual(files.songs[0].title, "Original")
        // Companion .lrc was copied beside the audio file
        let copiedAudio = try XCTUnwrap(files.url(of: files.songs[0]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedAudio.deletingPathExtension().appendingPathExtension("lrc").path))

        // Edit tags
        let editError = await files.edit(files.songs[0], tags: TrackTags(title: "Renamed", artist: "Artist", album: "LP"),
                                         coverJPEG: nil, removesCover: false)
        XCTAssertNil(editError)
        XCTAssertEqual(files.songs[0].title, "Renamed")

        // Rejects non-local tracks
        let yt = Track(id: "yt1", title: "Online", artist: "X", durationMs: 100_000, source: .youtube("yt1"))
        let nonLocalErr = await files.edit(yt, tags: TrackTags(title: "No"), coverJPEG: nil, removesCover: false)
        XCTAssertNotNil(nonLocalErr)

        // Local playlist CRUD + addFiles to playlist with dedup
        let playlist = try XCTUnwrap(files.createPlaylist(name: "Favorites", description: "Mine",
                                                          coverJPEG: Data([0xFF, 0xD8, 0xFF]), first: files.songs[0]))
        XCTAssertTrue(playlist.isLocal)
        XCTAssertNotNil(playlist.artworkURL)

        files.addFiles([songFile], to: playlist)
        await files.waitForCopy()
        // Add same source again -> deduplicated by origin
        files.addFiles([songFile], to: playlist)
        await files.waitForCopy()
        XCTAssertEqual(files.songs(of: playlist.id).count, 2) // initial library song + copied playlist song once

        XCTAssertTrue(files.reorder(in: playlist.id, from: 0, to: 1))
        XCTAssertTrue(files.removeSong(files.songs[0].id, from: playlist.id))
        XCTAssertTrue(files.deletePlaylist(playlist.id))
        XCTAssertTrue(files.playlists.isEmpty)
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value
    init(_ value: Value) { _value = value }
    var value: Value {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
