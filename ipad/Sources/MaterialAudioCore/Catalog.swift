// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public enum CatalogItem: Identifiable, Hashable, Sendable {
    case track(Track)
    case card(Card)
    public var id: String {
        switch self {
        case let .track(track): return "track:" + track.id
        case let .card(card): return card.kind.rawValue + ":" + card.id
        }
    }
}

public struct CatalogShelf: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var items: [CatalogItem]
    public init(id: String, title: String, subtitle: String = "", items: [CatalogItem]) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.items = items
    }
    public var tracks: [Track] { items.compactMap { if case let .track(t) = $0 { return t }; return nil } }
    public var cards: [Card] { items.compactMap { if case let .card(c) = $0 { return c }; return nil } }
}

public struct HomePage: Sendable {
    public var shelves: [CatalogShelf]
    public var continuation: String?
    public init(shelves: [CatalogShelf], continuation: String? = nil) {
        self.shelves = shelves
        self.continuation = continuation
    }
}

public struct PodcastHubPage: Sendable, Equatable {
    public var shows: [Card]
    public var episodes: [Track]
    public var continuation: String?
    public init(shows: [Card] = [], episodes: [Track] = [], continuation: String? = nil) {
        self.shows = shows
        self.episodes = episodes
        self.continuation = continuation
    }
}

public enum CatalogSearchFilter: String, CaseIterable, Codable, Hashable, Sendable {
    case all, songs, albums, artists, playlists, podcasts, episodes
}

public struct SearchResults: Sendable, Equatable {
    public var tracks: [Track]
    public var albums: [Card]
    public var artists: [Card]
    public var playlists: [Card]
    public var podcasts: [Card]
    /// Continuation cursor for paginated filtered search.
    public var continuation: String?
    public var isEmpty: Bool {
        tracks.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty && podcasts.isEmpty
    }
    public init(tracks: [Track] = [], albums: [Card] = [], artists: [Card] = [], playlists: [Card] = [],
                podcasts: [Card] = [], continuation: String? = nil) {
        self.tracks = tracks
        self.albums = albums
        self.artists = artists
        self.playlists = playlists
        self.podcasts = podcasts
        self.continuation = continuation
    }
}

public enum CatalogRoute: Hashable, Sendable {
    case album(String)
    case playlist(String)
    case artist(String)
    case podcast(String)
    /// The signed-in account's liked songs.
    case liked
    /// The signed-in account's library songs.
    case saved
    /// The signed-in account's watch history.
    case history
}

/// An album, playlist, artist, or account list, as far as it has been read.
public struct CollectionPage: Sendable, Equatable {
    public var title: String
    public var detail: String
    public var artworkURL: String?
    public var tracks: [Track]
    public var continuation: String?
    /// Artist's top songs (distinct from `videos`).
    public var topSongs: [Track] = []
    /// Artist's music videos.
    public var videos: [Track] = []
    /// Artist's albums and singles.
    public var releases: [Card] = []
    /// The account may change this playlist.
    public var owned = false
    /// In the account's library; nil when the service does not say.
    public var saved: Bool?
    public var subscribed: Bool?
    /// By track ID: what names that place in a playlist.
    public var itemIDs: [String: String] = [:]
    /// Artist header details and links to full lists.
    public var subscribers: String = ""
    public var songsPlaylistID: String?
    public var videosPlaylistID: String?
    public var albumsParams: String?
    public var singlesParams: String?
    /// Album metadata ("single", "ep", "album").
    public var albumCategory: String = ""
    public var albumYear: String = ""
    public var albumArtists: String = ""
    /// Individual artist links on an album page when reported by the catalog.
    public var albumArtistItems: [Card] = []
    /// Playlist metadata.
    public var songCount: Int?
    public var privacy: PlaylistDraft.Visibility?
    public var completePlaylistOrder = false

    public init(title: String, detail: String = "", artworkURL: String? = nil, tracks: [Track],
                continuation: String? = nil) {
        self.title = title
        self.detail = detail
        self.artworkURL = artworkURL
        self.tracks = tracks
        self.continuation = continuation
    }
}

public struct CatalogLyrics: Sendable, Equatable {
    /// LRC, Enhanced LRC, TTML or plain text
    public var text: String
    public var source: String
    /// What the service answered, to hold other sources' words up to.
    public var reference: String?
    public init(text: String, source: String = "", reference: String? = nil) {
        self.text = text
        self.source = source
        self.reference = reference
    }
}

public struct AccountInfo: Sendable, Equatable {
    public var name: String
    public var handle: String
    public var artworkURL: String?
    public init(name: String, handle: String = "", artworkURL: String? = nil) {
        self.name = name
        self.handle = handle
        self.artworkURL = artworkURL
    }
}

public struct ResolvedArtistArtwork: Sendable, Equatable {
    public var id: String
    public var name: String
    public var artworkURL: String?
    public init(id: String, name: String, artworkURL: String? = nil) {
        self.id = id
        self.name = name
        self.artworkURL = artworkURL
    }
}

public enum LibraryKind: CaseIterable, Sendable { case playlists, albums, artists }

/// Changes to the signed-in account.
public enum CatalogAction: Sendable, Equatable {
    case like(videoID: String, Bool)
    case dislike(videoID: String, Bool)
    case saveSong(videoID: String, albumID: String, Bool)
    case saveAlbum(id: String, Bool)
    case savePlaylist(id: String, Bool)
    case savePodcast(id: String, Bool)
    case subscribe(artistID: String, Bool)
    case createPlaylist(title: String)
    case createYouTubePlaylist(title: String, description: String, visibility: PlaylistDraft.Visibility)
    case renamePlaylist(id: String, title: String)
    case updatePlaylist(id: String, title: String, description: String, visibility: PlaylistDraft.Visibility?)
    case deletePlaylist(id: String)
    case addToPlaylist(id: String, videoID: String)
    case removeFromPlaylist(id: String, videoID: String, itemID: String)
    case moveInPlaylist(id: String, itemID: String, beforeItemID: String?)
    case removeFromHistory(token: String)
    case recordHistory(videoID: String)
}

public struct CatalogActionOutcome: Sendable, Equatable {
    public var playlistID: String?
    public var confirmed: Bool?
    public var updated: Bool
    public init(playlistID: String? = nil, confirmed: Bool? = nil, updated: Bool = true) {
        self.playlistID = playlistID
        self.confirmed = confirmed
        self.updated = updated
    }
}

public enum CatalogError: Error, Equatable, Sendable {
    case unreachable
    case unavailable
    case refused
    case sessionExpired
    case failed
}

/// Where music comes from.
public protocol CatalogService: Sendable {
    func home(continuation: String?) async throws -> HomePage
    func search(_ query: String) async throws -> SearchResults
    func search(_ query: String, filter: CatalogSearchFilter, continuation: String?) async throws -> SearchResults
    func moreSongs(_ query: String, continuation: String) async throws -> (tracks: [Track], continuation: String?)
    func searchSuggestions(_ query: String) async throws -> [String]
    func track(_ id: String) async throws -> Track?
    func page(_ route: CatalogRoute, continuation: String?) async throws -> CollectionPage
    func artistReleases(id: String, params: String) async throws -> [Card]
    func playlistCounts(ids: [String]) async throws -> [String: Int]
    func artistArtworks(_ artists: [(id: String, name: String)]) async throws -> [ResolvedArtistArtwork]
    /// Songs to go on with once everything chosen has played.
    func radio(after track: Track, excluding: Set<String>) async throws -> [Track]
    func radioPage(after track: Track, continuation: String?) async throws -> (tracks: [Track], continuation: String?)
    /// The service's own lyrics.
    func lyrics(for track: Track) async -> CatalogLyrics?
    /// Something better from elsewhere, or nil.
    func betterLyrics(for track: Track, than known: CatalogLyrics?) async -> CatalogLyrics?
    func account() async throws -> AccountInfo
    func library(_ kind: LibraryKind, continuation: String?) async throws -> (cards: [Card], continuation: String?)
    func podcasts(continuation: String?) async throws -> PodcastHubPage
    func libraryPodcasts(continuation: String?) async throws -> (cards: [Card], continuation: String?)
    /// The new playlist's ID for `createPlaylist`, else nil.
    @discardableResult
    func perform(_ action: CatalogAction) async throws -> String?
    func performAction(_ action: CatalogAction) async throws -> CatalogActionOutcome
}

public extension CatalogService {
    func search(_ query: String, filter: CatalogSearchFilter, continuation: String?) async throws -> SearchResults {
        if let continuation, filter == .songs {
            let more = try await moreSongs(query, continuation: continuation)
            return SearchResults(tracks: more.tracks, continuation: more.continuation)
        }
        let all = try await search(query)
        switch filter {
        case .all: return all
        case .songs: return SearchResults(tracks: all.tracks, continuation: all.continuation)
        case .albums: return SearchResults(albums: all.albums)
        case .artists: return SearchResults(artists: all.artists)
        case .playlists: return SearchResults(playlists: all.playlists)
        case .podcasts: return SearchResults(podcasts: all.podcasts)
        case .episodes: return SearchResults(tracks: all.tracks)
        }
    }

    func podcasts(continuation: String?) async throws -> PodcastHubPage { PodcastHubPage() }
    func libraryPodcasts(continuation: String?) async throws -> (cards: [Card], continuation: String?) { ([], nil) }

    func searchSuggestions(_ query: String) async throws -> [String] { [] }
    func track(_ id: String) async throws -> Track? { nil }
    func artistReleases(id: String, params: String) async throws -> [Card] { [] }
    func playlistCounts(ids: [String]) async throws -> [String: Int] { [:] }
    func artistArtworks(_ artists: [(id: String, name: String)]) async throws -> [ResolvedArtistArtwork] { [] }
    func radioPage(after track: Track, continuation: String?) async throws -> (tracks: [Track], continuation: String?) {
        (try await radio(after: track, excluding: []), nil)
    }
    func performAction(_ action: CatalogAction) async throws -> CatalogActionOutcome {
        let playlistID = try await perform(action)
        return CatalogActionOutcome(playlistID: playlistID, confirmed: true, updated: true)
    }
}

/// The address of a cover at a size fit for a large tile. The service's image
/// host writes the size at the end of the address; only https is followed.
public func artworkAddress(_ text: String?, size: Int = 544) -> URL? {
    guard var text, !text.isEmpty else { return nil }
    if text.hasPrefix("//") { text = "https:" + text }
    if text.contains("googleusercontent.com"), let mark = text.lastIndex(of: "="),
       text[text.index(after: mark)...].first == "w" {
        text = String(text[..<mark]) + "=w\(size)-h\(size)-l90-rj"
    }
    guard let url = URL(string: text), url.scheme == "https" else { return nil }
    return url
}
