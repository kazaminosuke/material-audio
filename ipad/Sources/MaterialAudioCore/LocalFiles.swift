// SPDX-License-Identifier: GPL-3.0-or-later
// The person's own music files and local playlists (src/library/LocalLibrary.cpp).
import CSwiftifyCore
import Foundation
import Observation

public struct LocalTags: Codable, Hashable, Sendable {
    public var title: String?
    public var artist: String?
    public var album: String?
    public var albumArtist: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var date: String?
    public var genre: String?
    public var durationMs: Int
    public var hasLyrics: Bool?
    public var artworkPath: String?

    public init(title: String? = nil, artist: String? = nil, album: String? = nil,
                albumArtist: String? = nil, trackNumber: Int? = nil, discNumber: Int? = nil,
                date: String? = nil, genre: String? = nil, durationMs: Int = 0,
                hasLyrics: Bool? = nil, artworkPath: String? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.date = date
        self.genre = genre
        self.durationMs = durationMs
        self.hasLyrics = hasLyrics
        self.artworkPath = artworkPath
    }
}

/// Manages local music folders, imported files, embedded tag editing and
/// playlists kept on this device.
@MainActor
@Observable
public final class LocalFiles {
    public struct Source: Identifiable, Codable, Hashable, Sendable {
        public var id: String
        public var name: String
        public var detail: String

        public init(id: String, name: String, detail: String) {
            self.id = id
            self.name = name
            self.detail = detail
        }
    }

    public typealias TagReader = @Sendable (_ url: URL, _ artworkDir: URL?) -> LocalTags?
    public typealias TagWriter = @Sendable (_ url: URL, _ tags: TrackTags, _ coverJPEG: Data?, _ removesCover: Bool) -> String?

    public nonisolated static let audioExtensions: Set<String> = [
        "mp3", "flac", "ogg", "oga", "opus", "webm", "mka", "m4a", "mp4", "aac", "alac", "wav", "aif", "aiff",
    ]
    private nonisolated static let folderCoverStems: Set<String> = ["cover", "folder", "front", "album", "albumart", "artwork"]
    private nonisolated static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp"]
    private static let maxLocalPlaylists = 200
    private static let maxNameLength = 200
    private static let maxDescriptionLength = 2000

    private struct IndexedFile: Codable, Hashable, Sendable {
        var path: String
        var size: Int64
        var modifiedMs: Int64
        var title: String
        var artist: String
        var album: String
        var albumArtist: String
        var genre: String
        var date: String
        var trackNumber: Int
        var discNumber: Int
        var durationMs: Int
        var hasLyrics: Bool
        var artworkPath: String?
    }

    private struct StoredPlaylist: Codable, Hashable, Sendable {
        var id: String
        var name: String
        var description: String
        var coverFile: String?
        var songs: [Track]
        /// Maps a copied local file's canonical path to the original source path for deduplication.
        var origins: [String: String]?
    }

    private struct PlaylistFile: Codable {
        var version: Int
        var playlists: [StoredPlaylist]
    }

    private struct SourcesFile: Codable {
        var version: Int
        var sources: [String]
        var bookmarks: [String: Data]?
    }

    private struct CacheFile: Codable {
        var version: Int
        var entries: [IndexedFile]
    }

    public private(set) var sources: [Source] = []
    public private(set) var songs: [Track] = []
    public private(set) var playlists: [Card] = []
    public private(set) var scanning = false
    public private(set) var copying = false

    @ObservationIgnored public let directory: URL
    @ObservationIgnored public let covers: PlaylistCovers
    @ObservationIgnored public var onScanned: (() -> Void)?
    @ObservationIgnored public var onPlaylistsChanged: (() -> Void)?
    @ObservationIgnored public var onTagsEdited: ((Track) -> Void)?
    @ObservationIgnored public var onPlaylistCopyFinished: ((Int, String?) -> Void)?

    @ObservationIgnored private let errors: Errors?
    @ObservationIgnored private let tagReader: TagReader
    @ObservationIgnored private let tagWriter: TagWriter
    @ObservationIgnored private var sourcePaths: [String] = []
    @ObservationIgnored private var sourceBookmarks: [String: Data] = [:]
    @ObservationIgnored private var activeScopedURLs: [String: URL] = [:]
    @ObservationIgnored private var entries: [IndexedFile] = []
    @ObservationIgnored private var entriesByPath: [String: IndexedFile] = [:]
    @ObservationIgnored private var pathByTrackID: [String: String] = [:]
    @ObservationIgnored private var storedPlaylists: [StoredPlaylist] = []
    @ObservationIgnored private var playlistsReadable = true
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var copyTask: Task<Void, Never>?
    @ObservationIgnored private var activeCopyCount = 0
    @ObservationIgnored private var rescanQueued = false
    @ObservationIgnored private var scanGeneration = 0

    public var musicDirectory: URL { directory.appendingPathComponent("Music", isDirectory: true) }
    public var artworkDirectory: URL { directory.appendingPathComponent("local-artwork", isDirectory: true) }
    public var playlistTracksDirectory: URL { directory.appendingPathComponent("local-playlist-tracks", isDirectory: true) }
    private var sourcesFile: URL { directory.appendingPathComponent("local-sources.json") }
    private var cacheFile: URL { directory.appendingPathComponent("local-files.json") }
    private var playlistsFile: URL { directory.appendingPathComponent("local-playlists.json") }

    public init(directory: URL, errors: Errors? = nil,
                tagReader: @escaping TagReader = { LocalFiles.tags(of: $0, artworkInto: $1) },
                tagWriter: @escaping TagWriter = { LocalFiles.writeTags(to: $0, tags: $1, coverJPEG: $2, removesCover: $3) }) {
        self.directory = directory
        self.covers = PlaylistCovers(directory: directory.appendingPathComponent("playlist-covers", isDirectory: true))
        self.errors = errors
        self.tagReader = tagReader
        self.tagWriter = tagWriter
        // Before anything else reads what songs lie where.
        let moved = ContainerMove(directory: directory)
        loadSources()
        loadCache()
        loadPlaylists()
        rebuildPublishedSongs()
        publishPlaylists()
        sweepUnusedPlaylistFiles()
        if let moved {
            if !moved.former.isEmpty {
                let lyrics = LyricsStore(directory: directory.appendingPathComponent("Lyrics", isDirectory: true))
                for id in pathByTrackID.keys {
                    for old in moved.formerNames(of: id) { lyrics.move(from: old, to: id) }
                }
            }
            moved.finish()
        }
    }

    deinit {
        scanTask?.cancel()
        copyTask?.cancel()
        #if !os(Linux)
        for url in activeScopedURLs.values {
            url.stopAccessingSecurityScopedResource()
        }
        #endif
    }

    /// All tracked local songs: scanned sources plus any local files copied into playlists.
    public var allSongs: [Track] {
        var result = songs
        var seen = Set(songs.map(\.id))
        for list in storedPlaylists {
            for song in list.songs where song.isLocalFile && seen.insert(song.id).inserted {
                result.append(song)
            }
        }
        return result
    }

    // MARK: - Static Core Bridge Helpers

    public nonisolated static func isMusicFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return !ext.isEmpty && audioExtensions.contains(ext)
    }

    /// nil when the file is not audio the core can play.
    public nonisolated static func tags(of url: URL, artworkInto directory: URL?) -> LocalTags? {
        var error: UnsafeMutablePointer<CChar>?
        let found: UnsafeMutablePointer<CChar>?
        if let directory {
            found = swiftify_read_local_tags(url.path, directory.path, &error)
        } else {
            found = swiftify_read_local_tags(url.path, nil, &error)
        }
        _ = CoreBridge.take(error)
        guard let json = CoreBridge.take(found) else { return nil }
        return try? JSONDecoder().decode(LocalTags.self, from: Data(json.utf8))
    }

    /// The words kept inside a file, as LRC, TTML or plain text.
    public nonisolated static func lyrics(of url: URL) -> String? {
        CoreBridge.take(swiftify_read_local_lyrics(url.path))
    }

    /// Convenience alias for `lyrics(of:)`.
    public nonisolated static func embeddedLyrics(at url: URL) -> String? {
        lyrics(of: url)
    }

    public nonisolated static func writeTags(to url: URL, tags: TrackTags, coverJPEG: Data?, removesCover: Bool) -> String? {
        struct EditsPayload: Encodable {
            var title: String
            var artist: String
            var album: String
            var albumArtist: String
            var genre: String
            var date: String
            var trackNumber: String
            var discNumber: String
            var removeArtwork: Bool
        }
        let payload = EditsPayload(
            title: tags.title, artist: tags.artist, album: tags.album, albumArtist: tags.albumArtist,
            genre: tags.genre, date: tags.date, trackNumber: tags.trackNumber, discNumber: tags.discNumber,
            removeArtwork: removesCover
        )
        guard let jsonData = try? JSONEncoder().encode(payload),
              let jsonString = String(data: jsonData, encoding: .utf8) else {
            return tr("Could not prepare tag edits.")
        }
        let result: UnsafeMutablePointer<CChar>?
        if let coverJPEG, !coverJPEG.isEmpty {
            result = coverJPEG.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self).baseAddress
                return swiftify_write_local_tags(url.path, jsonString, bytes, coverJPEG.count)
            }
        } else {
            result = swiftify_write_local_tags(url.path, jsonString, nil, 0)
        }
        return CoreBridge.take(result)
    }

    // MARK: - Sources & Scanning

    /// Adds folders or audio files as library sources. Returns the number of new sources accepted.
    @discardableResult
    public func addSources(_ urls: [URL]) -> Int {
        var added = 0
        let fm = FileManager.default
        for rawURL in urls {
            guard rawURL.isFileURL else { continue }
            #if !os(Linux)
            let scoped = rawURL.startAccessingSecurityScopedResource()
            var keptScoped = false
            defer { if scoped && !keptScoped { rawURL.stopAccessingSecurityScopedResource() } }
            #endif
            let canonical = Self.canonicalPath(rawURL)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: canonical, isDirectory: &isDir) else { continue }
            if !isDir.boolValue && !Self.isMusicFile(URL(fileURLWithPath: canonical)) { continue }
            if sourcePaths.contains(canonical) { continue }
            // Already covered by a parent directory source.
            if sourcePaths.contains(where: { Self.isParent(parent: $0, of: canonical) }) { continue }
            // Adding a parent folder subsumes any existing child sources inside it.
            if isDir.boolValue {
                let removed = sourcePaths.filter { Self.isParent(parent: canonical, of: $0) }
                sourcePaths.removeAll { Self.isParent(parent: canonical, of: $0) }
                for child in removed {
                    releaseScopedAccess(for: child)
                    sourceBookmarks.removeValue(forKey: child)
                }
            }
            #if !os(Linux)
            if scoped {
                activeScopedURLs[canonical]?.stopAccessingSecurityScopedResource()
                activeScopedURLs[canonical] = rawURL
                keptScoped = true
            }
            if let bookmark = try? rawURL.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                sourceBookmarks[canonical] = bookmark
            }
            #endif
            sourcePaths.append(canonical)
            added += 1
        }
        guard added > 0 else { return 0 }
        publishSources()
        saveSources()
        rescan()
        return added
    }

    /// Copies chosen files into the app's Music directory (or directly into a local playlist).
    public func addFiles(_ urls: [URL], to playlist: Card? = nil) {
        guard !urls.isEmpty else { return }
        if let playlist, !playlist.isLocal { return }
        let targetPlaylistID = playlist?.id
        let previousCopy = copyTask
        activeCopyCount += 1
        copying = true
        let musicDir = musicDirectory
        let playlistDir = playlistTracksDirectory
        let artDir = artworkDirectory
        let reader = tagReader

        copyTask = Task { [weak self] in
            if let previousCopy { await previousCopy.value }
            guard let self else { return }
            defer {
                self.activeCopyCount = max(0, self.activeCopyCount - 1)
                self.copying = self.activeCopyCount > 0
            }
            guard !Task.isCancelled else { return }
            if let targetPlaylistID {
                let existingOrigins = self.storedPlaylists.first(where: { $0.id == targetPlaylistID })?.origins ?? [:]
                let copied = await Task.detached {
                    Self.copyFilesForPlaylist(urls, playlistID: targetPlaylistID, baseDir: playlistDir,
                                              artworkDir: artDir, existingOrigins: existingOrigins, reader: reader)
                }.value
                guard !Task.isCancelled else { return }
                self.finishPlaylistCopy(copied, playlistID: targetPlaylistID)
            } else {
                let copiedCount = await Task.detached {
                    Self.copyFilesToLibrary(urls, musicDirectory: musicDir)
                }.value
                guard !Task.isCancelled else { return }
                if copiedCount > 0 {
                    let musicPath = Self.canonicalPath(musicDir)
                    if !self.sourcePaths.contains(musicPath)
                        && !self.sourcePaths.contains(where: { Self.isParent(parent: $0, of: musicPath) }) {
                        self.sourcePaths.append(musicPath)
                        self.publishSources()
                        self.saveSources()
                    }
                    self.rescan()
                }
            }
        }
    }

    public func removeSource(_ id: String) {
        let before = sourcePaths.count
        sourcePaths.removeAll { $0 == id }
        guard sourcePaths.count != before else { return }
        releaseScopedAccess(for: id)
        sourceBookmarks.removeValue(forKey: id)
        publishSources()
        saveSources()
        rescan()
    }

    private func releaseScopedAccess(for path: String) {
        #if !os(Linux)
        if let url = activeScopedURLs.removeValue(forKey: path) {
            url.stopAccessingSecurityScopedResource()
        }
        #endif
    }

    public func rescan() {
        if scanning {
            rescanQueued = true
            return
        }
        scanning = true
        rescanQueued = false
        scanGeneration += 1
        let generation = scanGeneration
        let paths = sourcePaths
        let existing = entriesByPath
        let artDir = artworkDirectory
        let reader = tagReader

        scanTask = Task { [weak self] in
            let scanned = await Task.detached {
                Self.scanPaths(paths, cached: existing, artworkDir: artDir, reader: reader)
            }.value
            guard let self, !Task.isCancelled, self.scanGeneration == generation else { return }
            self.entries = scanned
            self.entriesByPath = Dictionary(uniqueKeysWithValues: scanned.map { ($0.path, $0) })
            self.rebuildPublishedSongs()
            self.saveCache()
            self.publishPlaylists()
            self.scanning = false
            self.onScanned?()
            if self.rescanQueued {
                self.rescanQueued = false
                self.rescan()
            }
        }
    }

    public func waitForScan() async {
        while let task = scanTask, scanning {
            await task.value
            await Task.yield()
        }
    }

    public func waitForCopy() async {
        if let task = copyTask { await task.value }
        await waitForScan()
    }

    // MARK: - Tag Reading & Editing

    public func tags(of track: Track) -> TrackTags? {
        guard track.isLocalFile else { return nil }
        if let path = resolvedPath(for: track), let entry = entriesByPath[path] {
            return TrackTags(
                title: entry.title, artist: entry.artist, album: entry.album,
                albumArtist: entry.albumArtist, genre: entry.genre, date: entry.date,
                trackNumber: entry.trackNumber > 0 ? String(entry.trackNumber) : "",
                discNumber: entry.discNumber > 0 ? String(entry.discNumber) : "",
                artworkURL: entry.artworkPath.map { URL(fileURLWithPath: $0).absoluteString }
            )
        }
        guard let fileURL = url(of: track) else { return nil }
        let read = tagReader(fileURL, artworkDirectory)
        return TrackTags(
            title: read?.title ?? track.title,
            artist: read?.artist ?? track.artist,
            album: read?.album ?? track.album,
            albumArtist: read?.albumArtist ?? "",
            genre: read?.genre ?? "",
            date: read?.date ?? "",
            trackNumber: read?.trackNumber.map(String.init) ?? "",
            discNumber: read?.discNumber.map(String.init) ?? "",
            artworkURL: read?.artworkPath.map { URL(fileURLWithPath: $0).absoluteString } ?? track.artworkURL
        )
    }

    public func edit(_ track: Track, tags: TrackTags, coverJPEG: Data?, removesCover: Bool) async -> String? {
        guard track.isLocalFile, let fileURL = url(of: track) else {
            return tr("Only music files in Local Files can be edited.")
        }
        let writer = tagWriter
        let reader = tagReader
        let artDir = artworkDirectory
        let writeError = await Task.detached {
            writer(fileURL, tags, coverJPEG, removesCover)
        }.value
        if let writeError, !writeError.isEmpty {
            errors?.show(writeError)
            return writeError
        }
        let canonical = Self.canonicalPath(fileURL)
        let refreshed = await Task.detached {
            Self.indexFile(at: fileURL, canonicalPath: canonical, artworkDir: artDir, reader: reader)
        }.value
        if let refreshed {
            entriesByPath[canonical] = refreshed
            if let idx = entries.firstIndex(where: { $0.path == canonical }) {
                entries[idx] = refreshed
            }
            entries.sort(by: Self.entryOrder)
            rebuildPublishedSongs()
            saveCache()
            let updatedTrack = Self.track(from: refreshed)
            updatePlaylistTracks(matching: canonical, with: updatedTrack)
            onTagsEdited?(updatedTrack)
            onScanned?()
        } else {
            entriesByPath.removeValue(forKey: canonical)
            rescan()
        }
        return nil
    }

    public func hasLyricsInside(_ track: Track) -> Bool {
        guard track.isLocalFile, let path = resolvedPath(for: track) else { return false }
        return entriesByPath[path]?.hasLyrics ?? false
    }

    public func url(of track: Track) -> URL? {
        guard track.isLocalFile else { return nil }
        if let path = resolvedPath(for: track) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    // MARK: - Local Playlists

    @discardableResult
    public func createPlaylist(name: String, description: String = "", coverJPEG: Data? = nil,
                               first: Track? = nil) -> Card? {
        guard playlistsReadable, storedPlaylists.count < Self.maxLocalPlaylists else { return nil }
        let cleanName = Self.cleanLine(name, limit: Self.maxNameLength)
        guard !cleanName.isEmpty else { return nil }
        let id = "local:" + UUID().uuidString.lowercased()
        let coverFile = coverJPEG.flatMap { covers.save(jpeg: $0, for: id) }
        let cleanDesc = String(description.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxDescriptionLength))
        let initialSongs = first.map { [$0] } ?? []
        let stored = StoredPlaylist(id: id, name: cleanName, description: cleanDesc,
                                    coverFile: coverFile, songs: initialSongs, origins: [:])
        storedPlaylists.insert(stored, at: 0)
        guard savePlaylists() else {
            storedPlaylists.removeFirst()
            if let coverFile { covers.remove(filename: coverFile) }
            return nil
        }
        publishPlaylists()
        onPlaylistsChanged?()
        return card(for: stored)
    }

    @discardableResult
    public func updatePlaylist(id: String, name: String, description: String,
                               coverJPEG: Data? = nil, removesCover: Bool = false) -> Card? {
        guard playlistsReadable, let idx = storedPlaylists.firstIndex(where: { $0.id == id }) else { return nil }
        let cleanName = Self.cleanLine(name, limit: Self.maxNameLength)
        guard !cleanName.isEmpty else { return nil }
        let previous = storedPlaylists[idx]
        var updated = previous
        updated.name = cleanName
        updated.description = String(description.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxDescriptionLength))
        if removesCover {
            if let old = updated.coverFile { covers.remove(filename: old) }
            updated.coverFile = nil
        }
        if let coverJPEG, !coverJPEG.isEmpty {
            if let saved = covers.save(jpeg: coverJPEG, for: id, replacing: updated.coverFile) {
                updated.coverFile = saved
            }
        }
        storedPlaylists[idx] = updated
        guard savePlaylists() else {
            storedPlaylists[idx] = previous
            return nil
        }
        publishPlaylists()
        onPlaylistsChanged?()
        return card(for: updated)
    }

    @discardableResult
    public func deletePlaylist(_ id: String) -> Bool {
        guard playlistsReadable, let idx = storedPlaylists.firstIndex(where: { $0.id == id }) else { return false }
        let removed = storedPlaylists.remove(at: idx)
        guard savePlaylists() else {
            storedPlaylists.insert(removed, at: idx)
            return false
        }
        if let cover = removed.coverFile { covers.remove(filename: cover) }
        publishPlaylists()
        sweepUnusedPlaylistFiles()
        onPlaylistsChanged?()
        return true
    }

    @discardableResult
    public func addSongs(_ tracks: [Track], to playlistID: String) -> Bool {
        guard playlistsReadable, !tracks.isEmpty,
              let idx = storedPlaylists.firstIndex(where: { $0.id == playlistID }) else { return false }
        let previous = storedPlaylists[idx]
        var existingIDs = Set(storedPlaylists[idx].songs.map(\.id))
        var appended = false
        for track in tracks where existingIDs.insert(track.id).inserted {
            storedPlaylists[idx].songs.append(track)
            appended = true
        }
        guard appended else { return true }
        guard savePlaylists() else {
            storedPlaylists[idx] = previous
            return false
        }
        publishPlaylists()
        onPlaylistsChanged?()
        return true
    }

    @discardableResult
    public func removeSong(_ trackID: String, from playlistID: String) -> Bool {
        guard playlistsReadable,
              let idx = storedPlaylists.firstIndex(where: { $0.id == playlistID }) else { return false }
        let previous = storedPlaylists[idx]
        storedPlaylists[idx].songs.removeAll { $0.id == trackID }
        guard storedPlaylists[idx].songs.count != previous.songs.count else { return false }
        guard savePlaylists() else {
            storedPlaylists[idx] = previous
            return false
        }
        publishPlaylists()
        sweepUnusedPlaylistFiles()
        onPlaylistsChanged?()
        return true
    }

    @discardableResult
    public func reorder(in playlistID: String, from: Int, to: Int) -> Bool {
        guard playlistsReadable,
              let idx = storedPlaylists.firstIndex(where: { $0.id == playlistID }) else { return false }
        let count = storedPlaylists[idx].songs.count
        guard (0..<count).contains(from), (0..<count).contains(to), from != to else { return false }
        let previous = storedPlaylists[idx]
        let moved = storedPlaylists[idx].songs.remove(at: from)
        storedPlaylists[idx].songs.insert(moved, at: to)
        guard savePlaylists() else {
            storedPlaylists[idx] = previous
            return false
        }
        publishPlaylists()
        onPlaylistsChanged?()
        return true
    }

    public func songs(of playlistID: String) -> [Track] {
        storedPlaylists.first(where: { $0.id == playlistID })?.songs ?? []
    }

    public func playlist(_ id: String) -> Card? {
        storedPlaylists.first(where: { $0.id == id }).map(card(for:))
    }

    // MARK: - Private Helpers

    private func resolvedPath(for track: Track) -> String? {
        if let mapped = pathByTrackID[track.id] { return mapped }
        if track.id.hasPrefix("file://"), let url = URL(string: track.id), url.isFileURL {
            return url.path
        }
        if case let .file(name) = track.source {
            if name.hasPrefix("/") { return name }
            guard !name.contains("/"), name != ".." else { return nil }
            let inMusic = musicDirectory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: inMusic.path) { return inMusic.path }
        }
        return nil
    }

    private func publishSources() {
        sources = sourcePaths.map { path in
            let url = URL(fileURLWithPath: path)
            return Source(id: path, name: url.lastPathComponent.isEmpty ? path : url.lastPathComponent, detail: path)
        }
    }

    private func rebuildPublishedSongs() {
        var newSongs: [Track] = []
        newSongs.reserveCapacity(entries.count)
        var map: [String: String] = [:]
        map.reserveCapacity(entries.count)
        for entry in entries {
            let track = Self.track(from: entry)
            newSongs.append(track)
            map[track.id] = entry.path
        }
        for list in storedPlaylists {
            for song in list.songs where song.isLocalFile {
                if map[song.id] == nil, case let .file(path) = song.source, path.hasPrefix("/") {
                    map[song.id] = path
                }
            }
        }
        pathByTrackID = map
        songs = newSongs
    }

    private func publishPlaylists() {
        playlists = storedPlaylists.map(card(for:))
    }

    private func card(for stored: StoredPlaylist) -> Card {
        var artworkURL: String?
        if let coverFile = stored.coverFile, let url = covers.url(for: coverFile) {
            artworkURL = url.absoluteString
        } else {
            artworkURL = stored.songs.first(where: { !($0.artworkURL ?? "").isEmpty })?.artworkURL
        }
        return Card(
            kind: .playlist, id: stored.id, title: stored.name, detail: tr("Local Files"),
            artworkURL: artworkURL, owned: true, description: stored.description,
            songCount: stored.songs.count, visibility: .private
        )
    }

    private func updatePlaylistTracks(matching canonicalPath: String, with updated: Track) {
        var changed = false
        for i in storedPlaylists.indices {
            for j in storedPlaylists[i].songs.indices {
                let candidate = storedPlaylists[i].songs[j]
                if candidate.id == updated.id || resolvedPath(for: candidate) == canonicalPath {
                    storedPlaylists[i].songs[j] = updated
                    changed = true
                }
            }
        }
        if changed {
            _ = savePlaylists()
            publishPlaylists()
            onPlaylistsChanged?()
        }
    }

    private func finishPlaylistCopy(_ copied: (tracks: [Track], origins: [String: String]), playlistID: String) {
        guard playlistsReadable, let idx = storedPlaylists.firstIndex(where: { $0.id == playlistID }) else {
            onPlaylistCopyFinished?(0, tr("Could not add to the playlist."))
            return
        }
        guard !copied.tracks.isEmpty else {
            onPlaylistCopyFinished?(0, nil)
            return
        }
        var origins = storedPlaylists[idx].origins ?? [:]
        for (dest, src) in copied.origins { origins[dest] = src }
        storedPlaylists[idx].origins = origins
        var existingIDs = Set(storedPlaylists[idx].songs.map(\.id))
        var newlyAdded = 0
        for track in copied.tracks {
            if case let .file(path) = track.source, path.hasPrefix("/") {
                pathByTrackID[track.id] = path
            }
            if existingIDs.insert(track.id).inserted {
                storedPlaylists[idx].songs.append(track)
                newlyAdded += 1
            }
        }
        _ = savePlaylists()
        publishPlaylists()
        onPlaylistsChanged?()
        onPlaylistCopyFinished?(newlyAdded, nil)
    }

    private func sweepUnusedPlaylistFiles() {
        // What cannot be read may still name them.
        guard playlistsReadable else { return }
        let activeCovers = Set(storedPlaylists.compactMap(\.coverFile))
        covers.sweep(keeping: activeCovers)

        let fm = FileManager.default
        let activePlaylistDirs = Set(storedPlaylists.map { Self.playlistFolderName($0.id) })
        if let children = try? fm.contentsOfDirectory(atPath: playlistTracksDirectory.path) {
            for child in children where !activePlaylistDirs.contains(child) {
                try? fm.removeItem(at: playlistTracksDirectory.appendingPathComponent(child))
            }
        }
    }

    // MARK: - Persistence

    private func loadSources() {
        if let file = load(SourcesFile.self, from: sourcesFile), file.version == 1 {
            var seen: Set<String> = []
            sourcePaths = file.sources.filter { seen.insert($0).inserted }
            sourceBookmarks = file.bookmarks ?? [:]
            #if !os(Linux)
            var refreshedBookmarks = false
            for i in sourcePaths.indices {
                let path = sourcePaths[i]
                guard let data = sourceBookmarks[path] else { continue }
                var stale = false
                if let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
                    if url.startAccessingSecurityScopedResource() {
                        activeScopedURLs[path] = url
                    }
                    if stale, let fresh = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                        sourceBookmarks[path] = fresh
                        refreshedBookmarks = true
                    }
                }
            }
            if refreshedBookmarks { saveSources() }
            #endif
            publishSources()
        }
    }

    private func saveSources() {
        let bookmarks = sourceBookmarks.isEmpty ? nil : sourceBookmarks
        try? save(SourcesFile(version: 1, sources: sourcePaths, bookmarks: bookmarks), to: sourcesFile)
    }

    private func loadCache() {
        guard let file = load(CacheFile.self, from: cacheFile), file.version == 1 else { return }
        entriesByPath = Dictionary(file.entries.map { ($0.path, $0) }, uniquingKeysWith: { $1 })
        entries = entriesByPath.values.sorted(by: Self.entryOrder)
    }

    private func saveCache() {
        try? save(CacheFile(version: 1, entries: entries), to: cacheFile)
    }

    private func loadPlaylists() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: playlistsFile.path) else {
            playlistsReadable = true
            return
        }
        guard let file = load(PlaylistFile.self, from: playlistsFile), file.version == 1 else {
            playlistsReadable = false
            // for whoever wants to save something from it, as on the PC
            try? fm.copyItem(at: playlistsFile, to: playlistsFile.appendingPathExtension("unreadable"))
            return
        }
        playlistsReadable = true
        storedPlaylists = file.playlists
    }

    private func savePlaylists() -> Bool {
        guard playlistsReadable else { return false }
        do {
            try save(PlaylistFile(version: 1, playlists: storedPlaylists), to: playlistsFile)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Background Scanning & Copying

    private nonisolated static func canonicalPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private nonisolated static func isParent(parent: String, of child: String) -> Bool {
        let prefix = parent.hasSuffix("/") ? parent : parent + "/"
        return child.hasPrefix(prefix)
    }

    private nonisolated static func cleanLine(_ text: String, limit: Int) -> String {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(collapsed.prefix(limit))
    }

    private nonisolated static func playlistFolderName(_ id: String) -> String {
        String(format: "%012llx", stableHash(id) & 0xFFFF_FFFF_FFFF)
    }

    private nonisolated static func entryOrder(_ a: IndexedFile, _ b: IndexedFile) -> Bool {
        let aa = (a.albumArtist.isEmpty ? a.artist : a.albumArtist).lowercased()
        let ba = (b.albumArtist.isEmpty ? b.artist : b.albumArtist).lowercased()
        if aa != ba { return aa < ba }
        let al = a.album.lowercased()
        let bl = b.album.lowercased()
        if al != bl { return al < bl }
        if a.discNumber != b.discNumber { return a.discNumber < b.discNumber }
        if a.trackNumber != b.trackNumber { return a.trackNumber < b.trackNumber }
        return a.path < b.path
    }

    private nonisolated static func track(from entry: IndexedFile) -> Track {
        let url = URL(fileURLWithPath: entry.path)
        let albumID = entry.album.isEmpty ? "" : "local-album-" + String(stableHash(entry.albumArtist + "\0" + entry.album))
        return Track(
            id: url.absoluteString,
            title: entry.title,
            artist: entry.artist,
            album: entry.album,
            albumID: albumID,
            artistID: "",
            durationMs: entry.durationMs,
            artworkURL: entry.artworkPath.map { URL(fileURLWithPath: $0).absoluteString },
            source: .file(name: entry.path)
        )
    }

    private nonisolated static func scanPaths(_ paths: [String], cached: [String: IndexedFile],
                                            artworkDir: URL, reader: TagReader) -> [IndexedFile] {
        let fm = FileManager.default
        var found: [IndexedFile] = []
        var visitedFiles = Set<String>()
        var visitedDirs = Set<String>()

        func handleFile(_ url: URL) {
            guard isMusicFile(url) else { return }
            let canonical = canonicalPath(url)
            guard visitedFiles.insert(canonical).inserted else { return }
            let fileURL = URL(fileURLWithPath: canonical)
            guard let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  vals.isRegularFile == true else { return }
            let size = Int64(vals.fileSize ?? 0)
            let mtime = Int64(((vals.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000).rounded())
            if let old = cached[canonical], old.size == size, old.modifiedMs == mtime {
                found.append(old)
                return
            }
            if let indexed = indexFile(at: fileURL, canonicalPath: canonical, artworkDir: artworkDir, reader: reader) {
                found.append(indexed)
            }
        }

        for rootPath in paths {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: rootPath, isDirectory: &isDir) else { continue }
            let rootURL = URL(fileURLWithPath: rootPath)
            if !isDir.boolValue {
                handleFile(rootURL)
                continue
            }
            let canonicalRoot = canonicalPath(rootURL)
            guard visitedDirs.insert(canonicalRoot).inserted else { continue }
            if let enumerator = fm.enumerator(at: rootURL, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                                              options: [.skipsHiddenFiles]) {
                for case let item as URL in enumerator {
                    let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
                    if values?.isDirectory == true {
                        let canonicalDir = canonicalPath(item)
                        if !visitedDirs.insert(canonicalDir).inserted {
                            enumerator.skipDescendants()
                        }
                        continue
                    }
                    if values?.isRegularFile == true {
                        handleFile(item)
                    }
                }
            }
        }
        found.sort(by: entryOrder)
        return found
    }

    private nonisolated static func indexFile(at fileURL: URL, canonicalPath: String,
                                            artworkDir: URL, reader: TagReader) -> IndexedFile? {
        let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(vals?.fileSize ?? 0)
        let mtime = Int64(((vals?.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000).rounded())
        try? FileManager.default.createDirectory(at: artworkDir, withIntermediateDirectories: true)
        guard let tags = reader(fileURL, artworkDir) else { return nil }
        let fallbackTitle = fileURL.deletingPathExtension().lastPathComponent
        let title = (tags.title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle
        let artist = tags.artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let album = tags.album?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let albumArtist = tags.albumArtist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return IndexedFile(
            path: canonicalPath, size: size, modifiedMs: mtime,
            title: title, artist: artist, album: album, albumArtist: albumArtist,
            genre: tags.genre?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            date: tags.date?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            trackNumber: tags.trackNumber ?? 0, discNumber: tags.discNumber ?? 0,
            durationMs: max(0, tags.durationMs), hasLyrics: tags.hasLyrics ?? false,
            artworkPath: tags.artworkPath
        )
    }

    private nonisolated static func copyFilesToLibrary(_ urls: [URL], musicDirectory: URL) -> Int {
        let fm = FileManager.default
        try? fm.createDirectory(at: musicDirectory, withIntermediateDirectories: true)
        var copied = 0
        for source in urls where source.isFileURL {
            #if !os(Linux)
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            #endif
            guard isMusicFile(source) else { continue }
            let target = uniqueDestination(named: source.lastPathComponent, in: musicDirectory)
            if (try? fm.copyItem(at: source, to: target)) != nil {
                copyCompanionFiles(nextTo: source, to: target)
                copied += 1
            }
        }
        return copied
    }

    private nonisolated static func copyFilesForPlaylist(_ urls: [URL], playlistID: String, baseDir: URL,
                                                         artworkDir: URL, existingOrigins: [String: String],
                                                         reader: TagReader) -> (tracks: [Track], origins: [String: String]) {
        let fm = FileManager.default
        let playlistFolder = baseDir.appendingPathComponent(playlistFolderName(playlistID), isDirectory: true)
        var reverseOrigin: [String: String] = [:]
        for (dest, orig) in existingOrigins { reverseOrigin[orig] = dest }
        var tracks: [Track] = []
        var newOrigins: [String: String] = [:]

        for source in urls where source.isFileURL {
            #if !os(Linux)
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            #endif
            guard isMusicFile(source) else { continue }
            let canonicalSrc = canonicalPath(source)
            if let existingDest = reverseOrigin[canonicalSrc], fm.fileExists(atPath: existingDest) {
                let existingURL = URL(fileURLWithPath: existingDest)
                if let entry = indexFile(at: existingURL, canonicalPath: existingDest, artworkDir: artworkDir, reader: reader) {
                    tracks.append(track(from: entry))
                }
                continue
            }
            let parentName = sanitizeFolderSegment(source.deletingLastPathComponent().lastPathComponent)
            let destDir = playlistFolder.appendingPathComponent(parentName, isDirectory: true)
            try? fm.createDirectory(at: destDir, withIntermediateDirectories: true)
            let target = uniqueDestination(named: source.lastPathComponent, in: destDir)
            guard (try? fm.copyItem(at: source, to: target)) != nil else { continue }
            copyCompanionFiles(nextTo: source, to: target)
            let canonicalDest = canonicalPath(target)
            if let entry = indexFile(at: target, canonicalPath: canonicalDest, artworkDir: artworkDir, reader: reader) {
                tracks.append(track(from: entry))
                newOrigins[canonicalDest] = canonicalSrc
                reverseOrigin[canonicalSrc] = canonicalDest
            } else {
                try? fm.removeItem(at: target)
            }
        }
        return (tracks, newOrigins)
    }

    private nonisolated static func copyCompanionFiles(nextTo source: URL, to destination: URL) {
        let fm = FileManager.default
        let sourceDir = source.deletingLastPathComponent()
        let destDir = destination.deletingLastPathComponent()
        // Companion .lrc file with the same stem.
        let lrcSource = source.deletingPathExtension().appendingPathExtension("lrc")
        let lrcDest = destination.deletingPathExtension().appendingPathExtension("lrc")
        if fm.fileExists(atPath: lrcSource.path), !fm.fileExists(atPath: lrcDest.path) {
            try? fm.copyItem(at: lrcSource, to: lrcDest)
        }
        // Album folder cover beside the file.
        if let siblings = try? fm.contentsOfDirectory(at: sourceDir, includingPropertiesForKeys: nil) {
            for sibling in siblings {
                let stem = sibling.deletingPathExtension().lastPathComponent.lowercased()
                let ext = sibling.pathExtension.lowercased()
                if folderCoverStems.contains(stem), imageExtensions.contains(ext) {
                    let coverDest = destDir.appendingPathComponent(sibling.lastPathComponent)
                    if !fm.fileExists(atPath: coverDest.path) {
                        try? fm.copyItem(at: sibling, to: coverDest)
                    }
                    break
                }
            }
        }
    }

    private nonisolated static func uniqueDestination(named filename: String, in directory: URL) -> URL {
        let fm = FileManager.default
        var candidate = directory.appendingPathComponent(filename)
        if !fm.fileExists(atPath: candidate.path) { return candidate }
        let stem = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        for n in 2...9999 {
            let next = ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)"
            candidate = directory.appendingPathComponent(next)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        let fallback = ext.isEmpty ? UUID().uuidString : "\(UUID().uuidString).\(ext)"
        return directory.appendingPathComponent(fallback)
    }

    private nonisolated static func sanitizeFolderSegment(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else { return "Tracks" }
        return trimmed.replacingOccurrences(of: "/", with: "_")
    }
}

extension LibraryStore {
    /// The picture that came with an imported file, kept beside it.
    public func pictureURL(of track: Track) -> URL? { url(of: track)?.appendingPathExtension("picture") }

    /// Copy one chosen file in. Throws for what cannot be played.
    @discardableResult
    public func bringIn(_ source: URL) async throws -> Track {
        let track = try await Task.detached { [musicDirectory] in
            try Self.copyIn(source, to: musicDirectory)
        }.value
        add(track)
        return track
    }

    /// With what its tags say, and its picture.
    private nonisolated static func copyIn(_ source: URL, to musicDirectory: URL) throws -> Track {
        let pictures = FileManager.default.temporaryDirectory
            .appendingPathComponent("covers-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: pictures) }
        guard let found = LocalFiles.tags(of: source, artworkInto: pictures), found.durationMs > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let track = try copyIn(source, to: musicDirectory, title: found.title, artist: found.artist,
                               album: found.album, durationMs: found.durationMs)
        if let cover = found.artworkPath,
           let target = url(of: track, in: musicDirectory)?.appendingPathExtension("picture"),
           let size = try? URL(fileURLWithPath: cover).resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size <= 8 * 1024 * 1024 {
            try? FileManager.default.copyItem(at: URL(fileURLWithPath: cover), to: target)
        }
        return track
    }
}
