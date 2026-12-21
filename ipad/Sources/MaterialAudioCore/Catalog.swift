// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public struct HomeSection: Identifiable, Sendable {
    public enum Kind: String, Sendable { case quickPicks, albums, playlists }
    public var id: Kind
    public var tracks: [Track] = []
    public var albums: [Album] = []
    public var playlists: [Playlist] = []
}

public struct SearchResults: Sendable, Equatable {
    public var tracks: [Track] = []
    public var albums: [Album] = []
    public var artists: [String] = []
    public var isEmpty: Bool { tracks.isEmpty && albums.isEmpty && artists.isEmpty }
    public init(tracks: [Track] = [], albums: [Album] = [], artists: [String] = []) {
        self.tracks = tracks
        self.albums = albums
        self.artists = artists
    }
}

public enum CatalogError: Error, Equatable { case unreachable, notFound }

/// Where music comes from. The YouTube Music core will replace the demo
/// implementation behind this boundary.
public protocol CatalogService: Sendable {
    func home() async throws -> [HomeSection]
    func search(_ query: String) async throws -> SearchResults
    func album(id: String) async throws -> Album
    func tracks(by artist: String) async throws -> [Track]
    func track(id: String) -> Track?
    /// Songs to go on with once everything chosen has played.
    func radio(after track: Track, excluding: Set<String>) async throws -> [Track]
    /// Lyrics the catalog itself has, as LRC or plain text.
    func lyricsText(for track: Track) async -> String?
}

/// Original demonstration songs, synthesized on the device, so that every
/// screen and control works before a real catalog exists.
public final class DemoCatalog: CatalogService, @unchecked Sendable {
    private struct Seed {
        let title: String
        let artist: String
        let year: Int
        let songs: [(String, Int, String?)]
    }

    public let albums: [Album]
    private let byID: [String: Track]
    private let lyrics: [String: String]
    private let lock = NSLock()
    private var failing = false

    /// Makes every request fail, to see the error screens.
    public var simulatesFailure: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }

    public init() {
        var albums: [Album] = []
        var byID: [String: Track] = [:]
        var lyrics: [String: String] = [:]
        for (number, seed) in Self.seeds.enumerated() {
            let albumID = "demo-album-\(number)"
            var tracks: [Track] = []
            for (index, song) in seed.songs.enumerated() {
                let id = "demo-\(number)-\(index)"
                let track = Track(id: id, title: song.0, artist: seed.artist, album: seed.title,
                                  albumID: albumID, durationMs: song.1 * 1000,
                                  source: .demo(seed: stableHash(id)))
                tracks.append(track)
                byID[id] = track
                if let text = song.2 { lyrics[id] = text }
            }
            albums.append(Album(id: albumID, title: seed.title, artist: seed.artist, year: seed.year,
                                tracks: tracks))
        }
        self.albums = albums
        self.byID = byID
        self.lyrics = lyrics
    }

    private var all: [Track] { albums.flatMap(\.tracks) }

    public var playlists: [Playlist] {
        let all = self.all
        return [
            Playlist(id: "demo-list-morning", title: "朝のはじまり",
                     trackIDs: all.enumerated().filter { $0.offset % 3 == 0 }.map(\.element.id), isEditable: false),
            Playlist(id: "demo-list-night", title: "Night Drive",
                     trackIDs: all.enumerated().filter { $0.offset % 4 == 1 }.map(\.element.id), isEditable: false),
        ]
    }

    private func check() throws {
        if simulatesFailure { throw CatalogError.unreachable }
    }

    public func home() async throws -> [HomeSection] {
        try check()
        let all = self.all
        return [
            HomeSection(id: .quickPicks, tracks: all.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)),
            HomeSection(id: .albums, albums: albums),
            HomeSection(id: .playlists, playlists: playlists),
        ]
    }

    public func search(_ query: String) async throws -> SearchResults {
        try check()
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return SearchResults() }
        var artists: [String] = []
        for album in albums where matches(query, [album.artist]) && !artists.contains(album.artist) {
            artists.append(album.artist)
        }
        return SearchResults(
            tracks: all.filter { matches(query, [$0.title, $0.artist, $0.album]) },
            albums: albums.filter { matches(query, [$0.title, $0.artist]) },
            artists: artists)
    }

    public func album(id: String) async throws -> Album {
        try check()
        guard let album = albums.first(where: { $0.id == id }) else { throw CatalogError.notFound }
        return album
    }

    public func tracks(by artist: String) async throws -> [Track] {
        try check()
        return all.filter { $0.artist == artist }
    }

    public func track(id: String) -> Track? { byID[id] }

    public func radio(after track: Track, excluding: Set<String>) async throws -> [Track] {
        try check()
        let others = all.filter { $0.id != track.id }
        let fresh = others.filter { !excluding.contains($0.id) }
        // Everything has been heard: go round again rather than stop.
        let pool = fresh.isEmpty ? others : fresh
        return Array(pool.sorted { stableHash(track.id + $0.id) < stableHash(track.id + $1.id) }.prefix(5))
    }

    public func lyricsText(for track: Track) async -> String? { lyrics[track.id] }

    private static let seeds: [Seed] = [
        Seed(title: "窓辺の設計図", artist: "灯台ノート", year: 2025, songs: [
            ("朝の定規", 48, """
            [00:04.00]<00:04.00>ひ<00:04.45>か<00:04.90>り<00:05.35>が<00:05.80>線<00:06.60>を<00:07.00>引<00:07.60>く
            [00:09.00]<00:09.00>机<00:09.80>の<00:10.20>上<00:11.00>に
            [00:13.00]<00:13.00>ま<00:13.40>だ<00:13.90>名<00:14.50>前<00:15.10>の<00:15.60>な<00:16.00>い<00:16.50>朝
            [00:20.00]<00:20.00>小<00:20.60>さ<00:21.00>く<00:21.50>測<00:22.40>る
            [00:26.00]<00:26.00>次<00:26.70>の<00:27.20>一<00:27.90>歩<00:28.80>を
            [00:32.00]<00:32.00>窓<00:32.80>は<00:33.30>開<00:34.00>い<00:34.40>た<00:35.00>ま<00:35.60>ま
            """),
            ("紙飛行機の速度", 52, """
            [00:05.00]折り目をひとつ増やして
            [00:11.00]風の向きを確かめる
            [00:18.00]遠くまで行かなくていい
            [00:25.00]隣の席まで届けば
            [00:34.00]それで今日は晴れになる
            """),
            ("静かな配線", 45, nil),
            ("午後三時の余白", 60, """
            書きかけのまま置いておく
            続きは夕方の自分に頼む
            余白があるから線が引ける
            """),
        ]),
        Seed(title: "Low Tide Radio", artist: "Harbor Index", year: 2024, songs: [
            ("Signal in the Fog", 56, """
            [00:06.00]<00:06.00>Turn <00:06.60>the <00:07.00>dial <00:07.90>a <00:08.20>quarter <00:09.20>more
            [00:12.00]<00:12.00>Something <00:13.00>answers <00:14.00>from <00:14.50>the <00:14.90>shore
            [00:19.00]<00:19.00>Faint <00:19.80>but <00:20.30>steady, <00:21.40>keeping <00:22.20>time
            [00:27.00]<00:27.00>Every <00:27.90>lighthouse <00:29.00>draws <00:29.70>a <00:30.00>line
            """),
            ("Paper Harbor", 50, "[00:04.00]Fold the map along the bay\n[00:11.00]Leave the pencil, walk away\n[00:19.00]Tide will write the rest of it"),
            ("Slack Water", 64, nil),
            ("Return Line", 47, "[00:08.00]I kept the ticket, just in case\n[00:16.00]The last train knows the way to this place"),
        ]),
        Seed(title: "深夜の植物園", artist: "薄荷回路", year: 2026, songs: [
            ("温室の電源", 54, """
            [00:06.00]スイッチひとつ 緑がめざめる
            [00:13.00]ガラスの向こうで 雨が数える
            [00:21.00]眠れない夜は 葉の数をかぞえて
            [00:30.00]朝が来るまで ここにいようか
            """),
            ("露の回路図", 58, nil),
            ("月下のカタログ", 49, "[00:05.00]一輪ごとに番号をつけて\n[00:14.00]呼ばれた順にひらいていく"),
        ]),
        Seed(title: "Weekend Geometry", artist: "Plain Parade", year: 2023, songs: [
            ("Right Angles", 44, "[00:04.00]Square the corners of the day\n[00:12.00]Measure twice and drift away"),
            ("Loose Circle", 62, nil),
            ("Tangent Summer", 55, "[00:07.00]We only touched it once\n[00:15.00]and kept on going"),
            ("Half a Hexagon", 51, nil),
        ]),
    ]
}
