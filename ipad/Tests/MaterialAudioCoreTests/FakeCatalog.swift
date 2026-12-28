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
        var year: Int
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
    private var _radioPages: [String: [String: (tracks: [Track], continuation: String?)]] = [:]
    private var _radioPageRequests: [(trackID: String, continuation: String?)] = []
    private var _homeAsked = 0
    private var _searchAsked: [(query: String, filter: CatalogSearchFilter, continuation: String?)] = []
    private var _homePages: [String: HomePage] = [:]
    private var _customPages: [CatalogRoute: [String: CollectionPage]] = [:]
    private var _suggestions: [String: [String]] = [:]
    private var _extraTracks: [String: Track] = [:]
    private var _libraryPlaylists: [Card]?
    private var _libraryAlbums: [Card]?
    private var _libraryArtists: [Card]?
    private var _libraryPodcasts: [Card]?
    private var _podcastsHubPages: [String: PodcastHubPage] = [:]
    private var _playlistCounts: [String: Int] = [:]
    private var _artistReleases: [String: [Card]] = [:]
    private var _artistArtworks: [ResolvedArtistArtwork] = []
    private var _searchArtists: [Card] = []
    private var _searchPlaylists: [Card] = []
    private var _searchPodcasts: [Card] = []
    private var _searchEpisodes: [Track] = []
    private var _actionConfirmed: Bool?
    private var _nextPlaylistID = "PLnew"
    private var _delayMs = 0
    private var _refusesSongs = false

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
    var radioPageRequests: [(trackID: String, continuation: String?)] {
        lock.withLock { _radioPageRequests }
    }

    func setRadioPage(_ tracks: [Track], continuation next: String? = nil,
                      for trackID: String, cursor: String? = nil) {
        lock.withLock {
            var pages = _radioPages[trackID] ?? [:]
            pages[cursor ?? ""] = (tracks, next)
            _radioPages[trackID] = pages
        }
    }
    /// Playlists take no songs.
    var refusesSongs: Bool {
        get { lock.withLock { _refusesSongs } }
        set { lock.withLock { _refusesSongs = newValue } }
    }
    /// before a single song, an artist's releases or an action is answered
    var delayMs: Int {
        get { lock.withLock { _delayMs } }
        set { lock.withLock { _delayMs = newValue } }
    }
    var homeAsked: Int { lock.withLock { _homeAsked } }
    var searchAsked: [(query: String, filter: CatalogSearchFilter, continuation: String?)] {
        lock.withLock { _searchAsked }
    }
    /// what another source has, by track ID
    var better: [String: String] {
        get { lock.withLock { _better } }
        set { lock.withLock { _better = newValue } }
    }
    var betterAsked: [String] { lock.withLock { _betterAsked } }

    var suggestionsByQuery: [String: [String]] {
        get { lock.withLock { _suggestions } }
        set { lock.withLock { _suggestions = newValue } }
    }
    var extraTracks: [String: Track] {
        get { lock.withLock { _extraTracks } }
        set { lock.withLock { _extraTracks = newValue } }
    }
    var libraryPlaylists: [Card]? {
        get { lock.withLock { _libraryPlaylists } }
        set { lock.withLock { _libraryPlaylists = newValue } }
    }
    var libraryAlbums: [Card]? {
        get { lock.withLock { _libraryAlbums } }
        set { lock.withLock { _libraryAlbums = newValue } }
    }
    var libraryArtists: [Card]? {
        get { lock.withLock { _libraryArtists } }
        set { lock.withLock { _libraryArtists = newValue } }
    }
    var libraryPodcasts: [Card]? {
        get { lock.withLock { _libraryPodcasts } }
        set { lock.withLock { _libraryPodcasts = newValue } }
    }
    var playlistCountsByID: [String: Int] {
        get { lock.withLock { _playlistCounts } }
        set { lock.withLock { _playlistCounts = newValue } }
    }
    var artistReleasesByKey: [String: [Card]] {
        get { lock.withLock { _artistReleases } }
        set { lock.withLock { _artistReleases = newValue } }
    }
    var resolvedArtistArtworks: [ResolvedArtistArtwork] {
        get { lock.withLock { _artistArtworks } }
        set { lock.withLock { _artistArtworks = newValue } }
    }
    var searchArtists: [Card] {
        get { lock.withLock { _searchArtists } }
        set { lock.withLock { _searchArtists = newValue } }
    }
    var searchPlaylists: [Card] {
        get { lock.withLock { _searchPlaylists } }
        set { lock.withLock { _searchPlaylists = newValue } }
    }
    var searchPodcasts: [Card] {
        get { lock.withLock { _searchPodcasts } }
        set { lock.withLock { _searchPodcasts = newValue } }
    }
    var searchEpisodes: [Track] {
        get { lock.withLock { _searchEpisodes } }
        set { lock.withLock { _searchEpisodes = newValue } }
    }
    var actionConfirmed: Bool? {
        get { lock.withLock { _actionConfirmed } }
        set { lock.withLock { _actionConfirmed = newValue } }
    }
    var nextPlaylistID: String {
        get { lock.withLock { _nextPlaylistID } }
        set { lock.withLock { _nextPlaylistID = newValue } }
    }

    func setHomePage(_ page: HomePage, forContinuation continuation: String? = nil) {
        lock.withLock { _homePages[continuation ?? ""] = page }
    }

    func setPodcastsHubPage(_ page: PodcastHubPage, forContinuation continuation: String? = nil) {
        lock.withLock { _podcastsHubPages[continuation ?? ""] = page }
    }

    func setPage(_ page: CollectionPage, for route: CatalogRoute, continuation: String? = nil) {
        lock.withLock {
            var pages = _customPages[route] ?? [:]
            pages[continuation ?? ""] = page
            _customPages[route] = pages
        }
    }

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
            albums.append(Album(id: albumID, title: seed.title, artist: seed.artist, year: seed.year, tracks: tracks))
        }
        self.albums = albums
        lyricsByID = lyrics
    }

    var allTracks: [Track] { albums.flatMap(\.tracks) }
    private var all: [Track] { allTracks }

    private func check() throws { if let failure { throw failure } }
    private func wait() async throws { if delayMs > 0 { try await Task.sleep(for: .milliseconds(delayMs)) } }

    private func card(_ album: Album) -> Card {
        Card(kind: .album, id: album.id, title: album.title, detail: album.artist)
    }

    func home(continuation: String?) async throws -> HomePage {
        lock.withLock { _homeAsked += 1 }
        try check()
        if let custom = lock.withLock({ _homePages[continuation ?? ""] }) {
            return custom
        }
        if continuation != nil {
            return HomePage(shelves: [CatalogShelf(id: "more", title: "More", items: [.track(all[1])])])
        }
        return HomePage(shelves: [CatalogShelf(id: "picks", title: "Picks", items: all.prefix(3).map(CatalogItem.track)),
                                  CatalogShelf(id: "albums", title: "Albums", items: albums.map { .card(card($0)) })],
                        continuation: "next")
    }

    func search(_ query: String) async throws -> SearchResults {
        try await search(query, filter: .all, continuation: nil)
    }

    func search(_ query: String, filter: CatalogSearchFilter, continuation: String?) async throws -> SearchResults {
        lock.withLock { _searchAsked.append((query, filter, continuation)) }
        try check()
        let matchedTracks = all.filter { matches(query, [$0.title, $0.artist, $0.album]) }
        let matchedAlbums = albums.filter { matches(query, [$0.title, $0.artist]) }.map(card)
        let extraArtists = lock.withLock { _searchArtists }.filter { matches(query, [$0.title, $0.detail]) }
        let extraPlaylists = lock.withLock { _searchPlaylists }.filter { matches(query, [$0.title, $0.detail]) }
        let extraPodcasts = lock.withLock { _searchPodcasts }.filter { matches(query, [$0.title, $0.detail]) }
        let extraEpisodes = lock.withLock { _searchEpisodes }.filter { matches(query, [$0.title, $0.artist, $0.album]) }

        if let continuation {
            switch filter {
            case .songs:
                let more = try await moreSongs(query, continuation: continuation)
                return SearchResults(tracks: more.tracks, continuation: more.continuation)
            case .albums:
                return SearchResults(albums: [card(albums.last!)], continuation: nil)
            case .artists:
                return SearchResults(artists: extraArtists, continuation: nil)
            case .playlists:
                return SearchResults(playlists: extraPlaylists, continuation: nil)
            case .podcasts:
                return SearchResults(podcasts: extraPodcasts, continuation: nil)
            case .episodes:
                return SearchResults(tracks: extraEpisodes, continuation: nil)
            case .all:
                return SearchResults()
            }
        }

        switch filter {
        case .all:
            return SearchResults(tracks: matchedTracks, albums: matchedAlbums,
                                 artists: extraArtists, playlists: extraPlaylists,
                                 podcasts: extraPodcasts, continuation: "songs")
        case .songs:
            return SearchResults(tracks: matchedTracks, continuation: "songs-p2")
        case .albums:
            return SearchResults(albums: matchedAlbums, continuation: "albums-p2")
        case .artists:
            return SearchResults(artists: extraArtists, continuation: nil)
        case .playlists:
            return SearchResults(playlists: extraPlaylists, continuation: nil)
        case .podcasts:
            return SearchResults(podcasts: extraPodcasts, continuation: nil)
        case .episodes:
            return SearchResults(tracks: extraEpisodes, continuation: nil)
        }
    }

    func moreSongs(_ query: String, continuation: String) async throws -> (tracks: [Track], continuation: String?) {
        try check()
        return ([all[0], all.last!], nil)
    }

    func searchSuggestions(_ query: String) async throws -> [String] {
        try check()
        if let configured = lock.withLock({ _suggestions[query] }) {
            return configured
        }
        return all.map(\.title).filter { matches(query, [$0]) }
    }

    func track(_ id: String) async throws -> Track? {
        try await wait()
        try check()
        if let extra = lock.withLock({ _extraTracks[id] }) { return extra }
        return all.first { $0.id == id || $0.videoID == id }
    }

    func page(_ route: CatalogRoute, continuation: String?) async throws -> CollectionPage {
        try check()
        if let custom = lock.withLock({ _customPages[route]?[continuation ?? ""] }) {
            return custom
        }
        guard case let .album(id) = route, let album = albums.first(where: { $0.id == id }) else {
            throw CatalogError.unavailable
        }
        var page = CollectionPage(title: album.title, detail: album.artist, tracks: album.tracks)
        page.albumCategory = "album"
        page.albumYear = String(album.year)
        page.albumArtists = album.artist
        page.saved = false
        return page
    }

    func artistReleases(id: String, params: String) async throws -> [Card] {
        try await wait()
        try check()
        return lock.withLock { _artistReleases["\(id):\(params)"] ?? _artistReleases[params] ?? [] }
    }

    func playlistCounts(ids: [String]) async throws -> [String: Int] {
        try check()
        let map = lock.withLock { _playlistCounts }
        return ids.reduce(into: [:]) { out, id in
            if let value = map[id] { out[id] = value }
        }
    }

    func artistArtworks(_ artists: [(id: String, name: String)]) async throws -> [ResolvedArtistArtwork] {
        try check()
        return lock.withLock { _artistArtworks }
    }

    func radio(after track: Track, excluding: Set<String>) async throws -> [Track] {
        if radioDelayMs > 0 { try await Task.sleep(for: .milliseconds(radioDelayMs)) }
        try check()
        let others = all.filter { $0.id != track.id }
        let fresh = others.filter { !excluding.contains($0.id) }
        let pool = fresh.isEmpty ? others : fresh
        return Array(pool.sorted { stableHash(track.id + $0.id) < stableHash(track.id + $1.id) }.prefix(5))
    }

    func radioPage(after track: Track, continuation: String?) async throws
        -> (tracks: [Track], continuation: String?) {
        if let custom = lock.withLock({ _radioPages[track.id]?[continuation ?? ""] }) {
            if radioDelayMs > 0 { try await Task.sleep(for: .milliseconds(radioDelayMs)) }
            lock.withLock { _radioPageRequests.append((track.id, continuation)) }
            try check()
            return custom
        }
        lock.withLock { _radioPageRequests.append((track.id, continuation)) }
        return (try await radio(after: track, excluding: []), nil)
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
        switch kind {
        case .playlists:
            return (lock.withLock { _libraryPlaylists } ?? albums.map(card), nil)
        case .albums:
            return (lock.withLock { _libraryAlbums } ?? albums.map(card), nil)
        case .artists:
            return (lock.withLock { _libraryArtists } ?? [], nil)
        }
    }

    func podcasts(continuation: String?) async throws -> PodcastHubPage {
        try check()
        return lock.withLock { _podcastsHubPages[continuation ?? ""] } ?? PodcastHubPage()
    }

    func libraryPodcasts(continuation: String?) async throws -> (cards: [Card], continuation: String?) {
        try check()
        return (lock.withLock { _libraryPodcasts } ?? [], nil)
    }

    @discardableResult
    func perform(_ action: CatalogAction) async throws -> String? {
        try await wait()
        try check()
        if refusesSongs, case .addToPlaylist = action { throw CatalogError.refused }
        let createdID = lock.withLock { () -> String? in
            _actions.append(action)
            switch action {
            case .createPlaylist, .createYouTubePlaylist:
                return _nextPlaylistID
            default:
                return nil
            }
        }
        return createdID
    }

    func performAction(_ action: CatalogAction) async throws -> CatalogActionOutcome {
        let playlistID = try await perform(action)
        let confirmed = lock.withLock { _actionConfirmed }
        return CatalogActionOutcome(playlistID: playlistID, confirmed: confirmed, updated: true)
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
