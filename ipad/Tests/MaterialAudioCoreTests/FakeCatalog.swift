// SPDX-License-Identifier: GPL-3.0-or-later
// Original songs and words standing in for the service in tests.
import Foundation
@testable import MaterialAudioCore

final class FakeCatalog: CatalogService, @unchecked Sendable {
    private struct Seed {
        let title: String
        let artist: String
        let year: Int
        let songs: [(String, Int, String?)]
    }

    struct Album {
        var id: String
        var title: String
        var artist: String
        var tracks: [Track]
    }

    let albums: [Album]
    private let lyricsByID: [String: String]
    private let lock = NSLock()
    private var _failure: CatalogError?
    private var _actions: [CatalogAction] = []
    private var _better: [String: String] = [:]
    private var _betterAsked: [String] = []
    private var _radioDelayMs = 0
    private var _homeAsked = 0

    /// Every request fails with this.
    var failure: CatalogError? {
        get { lock.withLock { _failure } }
        set { lock.withLock { _failure = newValue } }
    }
    var actions: [CatalogAction] { lock.withLock { _actions } }
    var radioDelayMs: Int {
        get { lock.withLock { _radioDelayMs } }
        set { lock.withLock { _radioDelayMs = newValue } }
    }
    var homeAsked: Int { lock.withLock { _homeAsked } }
    /// what another source has, by track ID
    var better: [String: String] {
        get { lock.withLock { _better } }
        set { lock.withLock { _better = newValue } }
    }
    var betterAsked: [String] { lock.withLock { _betterAsked } }

    init() {
        var albums: [Album] = []
        var lyrics: [String: String] = [:]
        for (number, seed) in Self.seeds.enumerated() {
            let albumID = "demo-album-\(number)"
            var tracks: [Track] = []
            for (index, song) in seed.songs.enumerated() {
                let id = "demo-\(number)-\(index)"
                tracks.append(Track(id: id, title: song.0, artist: seed.artist, album: seed.title, albumID: albumID,
                                    durationMs: song.1 * 1000, source: .youtube(id)))
                if let text = song.2 { lyrics[id] = text }
            }
            albums.append(Album(id: albumID, title: seed.title, artist: seed.artist, tracks: tracks))
        }
        self.albums = albums
        lyricsByID = lyrics
    }

    private var all: [Track] { albums.flatMap(\.tracks) }

    private func check() throws { if let failure { throw failure } }

    private func card(_ album: Album) -> Card {
        Card(kind: .album, id: album.id, title: album.title, detail: album.artist)
    }

    func home(continuation: String?) async throws -> HomePage {
        lock.withLock { _homeAsked += 1 }
        try check()
        if continuation != nil {
            return HomePage(shelves: [Shelf(id: "more", title: "More", items: [.track(all[1])])])
        }
        return HomePage(shelves: [Shelf(id: "picks", title: "Picks", items: all.prefix(3).map(CatalogItem.track)),
                                  Shelf(id: "albums", title: "Albums", items: albums.map { .card(card($0)) })],
                        continuation: "next")
    }

    func search(_ query: String) async throws -> SearchResults {
        try check()
        return SearchResults(tracks: all.filter { matches(query, [$0.title, $0.artist, $0.album]) },
                             albums: albums.filter { matches(query, [$0.title, $0.artist]) }.map(card),
                             continuation: "songs")
    }

    func moreSongs(_ query: String, continuation: String) async throws -> (tracks: [Track], continuation: String?) {
        try check()
        return ([all[0], all.last!], nil)
    }

    func page(_ route: CatalogRoute, continuation: String?) async throws -> CollectionPage {
        try check()
        guard case let .album(id) = route, let album = albums.first(where: { $0.id == id }) else {
            throw CatalogError.unavailable
        }
        return CollectionPage(title: album.title, tracks: album.tracks)
    }

    func radio(after track: Track, excluding: Set<String>) async throws -> [Track] {
        if radioDelayMs > 0 { try await Task.sleep(for: .milliseconds(radioDelayMs)) }
        try check()
        let others = all.filter { $0.id != track.id }
        let fresh = others.filter { !excluding.contains($0.id) }
        let pool = fresh.isEmpty ? others : fresh
        return Array(pool.sorted { stableHash(track.id + $0.id) < stableHash(track.id + $1.id) }.prefix(5))
    }

    func lyrics(for track: Track) async -> CatalogLyrics? {
        lyricsByID[track.id].map { CatalogLyrics(text: $0, source: "service") }
    }

    func betterLyrics(for track: Track, than known: CatalogLyrics?) async -> CatalogLyrics? {
        lock.withLock { _betterAsked.append(track.id) }
        return better[track.id].map { CatalogLyrics(text: $0, source: "elsewhere") }
    }

    func account() async throws -> AccountInfo {
        try check()
        return AccountInfo(name: "Example Listener")
    }

    func library(_ kind: LibraryKind, continuation: String?) async throws
        -> (cards: [Card], continuation: String?) {
        try check()
        return (albums.map(card), nil)
    }

    @discardableResult
    func perform(_ action: CatalogAction) async throws -> String? {
        try check()
        lock.withLock { _actions.append(action) }
        if case .createPlaylist = action { return "PLnew" }
        return nil
    }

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
