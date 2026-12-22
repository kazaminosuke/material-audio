// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// Writes a value as JSON, replacing the file in one step.
func save<T: Encodable>(_ value: T, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(value).write(to: url, options: .atomic)
}

func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
}

/// Liked songs, the person's playlists and the files they brought in.
@MainActor
@Observable
public final class LibraryStore {
    private struct Saved: Codable {
        var liked: [String] = []
        var playlists: [Playlist] = []
        var imports: [Track] = []
        var recent: [String] = []
        /// the YouTube Music songs the lists above name
        var known: [String: Track]?
    }

    private var saved: Saved
    public private(set) var failedToSave = false
    public let directory: URL
    public var musicDirectory: URL { directory.appendingPathComponent("Music", isDirectory: true) }
    private var file: URL { directory.appendingPathComponent("library.json") }

    public init(directory: URL) {
        self.directory = directory
        let file = directory.appendingPathComponent("library.json")
        if let saved = load(Saved.self, from: file) {
            self.saved = saved
        } else {
            saved = Saved()
            // A damaged file is kept aside, never silently overwritten.
            if FileManager.default.fileExists(atPath: file.path) {
                let aside = directory.appendingPathComponent("library.damaged.json")
                try? FileManager.default.removeItem(at: aside)
                try? FileManager.default.moveItem(at: file, to: aside)
            }
        }
    }

    public var likedIDs: [String] { saved.liked }
    public var playlists: [Playlist] { saved.playlists }
    public var imports: [Track] { saved.imports }
    public var recentIDs: [String] { saved.recent }

    /// A song on this iPad or one named by a list here.
    public func track(_ id: String) -> Track? {
        saved.imports.first { $0.id == id } ?? saved.known?[id]
    }

    public func remember(_ tracks: [Track]) {
        var known = saved.known ?? [:]
        for track in tracks where !track.isLocalFile { known[track.id] = track }
        saved.known = known
    }

    private func commit() {
        if let known = saved.known {
            var named = Set(saved.liked + saved.recent)
            for list in saved.playlists { named.formUnion(list.trackIDs) }
            saved.known = known.filter { named.contains($0.key) }
        }
        do {
            try save(saved, to: file)
            failedToSave = false
        } catch {
            failedToSave = true
        }
    }

    public func isLiked(_ id: String) -> Bool { saved.liked.contains(id) }

    public func setLiked(_ track: Track, _ on: Bool) {
        remember([track])
        saved.liked.removeAll { $0 == track.id }
        if on { saved.liked.insert(track.id, at: 0) }
        commit()
    }

    public func played(_ track: Track) {
        remember([track])
        saved.recent.removeAll { $0 == track.id }
        saved.recent.insert(track.id, at: 0)
        saved.recent = Array(saved.recent.prefix(30))
        commit()
    }

    @discardableResult
    public func createPlaylist(_ title: String, tracks: [Track] = []) -> Playlist? {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        remember(tracks)
        let list = Playlist(id: "user-" + UUID().uuidString, title: String(name.prefix(100)),
                            trackIDs: tracks.map(\.id))
        saved.playlists.append(list)
        commit()
        return list
    }

    private func edit(_ id: String, _ change: (inout Playlist) -> Void) {
        guard let index = saved.playlists.firstIndex(where: { $0.id == id }) else { return }
        change(&saved.playlists[index])
        commit()
    }

    public func rename(_ id: String, to title: String) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { edit(id) { $0.title = String(name.prefix(100)) } }
    }

    public func deletePlaylist(_ id: String) {
        saved.playlists.removeAll { $0.id == id }
        commit()
    }

    /// A song is in a playlist once.
    public func add(_ track: Track, to id: String) {
        remember([track])
        edit(id) { if !$0.trackIDs.contains(track.id) { $0.trackIDs.append(track.id) } }
    }

    public func remove(_ track: String, from id: String) {
        edit(id) { $0.trackIDs.removeAll { $0 == track } }
    }

    public func move(in id: String, from source: IndexSet, to destination: Int) {
        edit(id) { list in
            let valid = source.filter { list.trackIDs.indices.contains($0) }
            guard !valid.isEmpty, (0...list.trackIDs.count).contains(destination) else { return }
            let moved = valid.map { list.trackIDs[$0] }
            let before = valid.filter { $0 < destination }.count
            for index in valid.reversed() { list.trackIDs.remove(at: index) }
            list.trackIDs.insert(contentsOf: moved, at: destination - before)
        }
    }

    /// Copy a chosen file into the app. The original is left alone.
    public func importFile(at source: URL, title: String?, artist: String?, album: String?,
                           durationMs: Int) throws -> Track {
        let track = try Self.copyIn(source, to: musicDirectory, title: title, artist: artist, album: album,
                                    durationMs: durationMs)
        add(track)
        return track
    }

    func add(_ track: Track) {
        saved.imports.append(track)
        commit()
    }

    /// The part of an import that takes time, for any thread.
    nonisolated static func copyIn(_ source: URL, to musicDirectory: URL, title: String?, artist: String?,
                                   album: String?, durationMs: Int) throws -> Track {
        guard durationMs > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let uuid = UUID().uuidString
        let kind = source.pathExtension.lowercased()
        let name = kind.isEmpty ? uuid : "\(uuid).\(kind)"
        try FileManager.default.createDirectory(at: musicDirectory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: musicDirectory.appendingPathComponent(name))
        func text(_ value: String?, or fallback: String) -> String {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? fallback : trimmed
        }
        let albumName = text(album, or: "")
        return Track(id: "file-" + uuid,
                     title: text(title, or: source.deletingPathExtension().lastPathComponent),
                     artist: text(artist, or: ""), album: albumName,
                     albumID: albumName.isEmpty ? "" : "local-" + String(stableHash(albumName)),
                     durationMs: durationMs, source: .file(name: name))
    }

    public func url(of track: Track) -> URL? { Self.url(of: track, in: musicDirectory) }

    nonisolated static func url(of track: Track, in musicDirectory: URL) -> URL? {
        guard case let .file(name) = track.source, !name.contains("/"), name != ".." else { return nil }
        return musicDirectory.appendingPathComponent(name)
    }

    public func deleteImport(_ id: String) {
        guard let track = saved.imports.first(where: { $0.id == id }) else { return }
        if let url = url(of: track) {
            // and the picture kept beside it
            for file in [url, url.appendingPathExtension("picture")] { try? FileManager.default.removeItem(at: file) }
        }
        saved.imports.removeAll { $0.id == id }
        saved.liked.removeAll { $0 == id }
        saved.recent.removeAll { $0 == id }
        for index in saved.playlists.indices { saved.playlists[index].trackIDs.removeAll { $0 == id } }
        commit()
    }
}
