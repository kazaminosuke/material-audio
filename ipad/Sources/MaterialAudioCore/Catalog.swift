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

public struct Shelf: Identifiable, Hashable, Sendable {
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
    public var shelves: [Shelf]
    public var continuation: String?
    public init(shelves: [Shelf], continuation: String? = nil) {
        self.shelves = shelves
        self.continuation = continuation
    }
}

public struct SearchResults: Sendable, Equatable {
    public var tracks: [Track]
    public var albums: [Card]
    public var artists: [Card]
    public var playlists: [Card]
    /// more songs
    public var continuation: String?
    public var isEmpty: Bool { tracks.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty }
    public init(tracks: [Track] = [], albums: [Card] = [], artists: [Card] = [], playlists: [Card] = [],
                continuation: String? = nil) {
        self.tracks = tracks
        self.albums = albums
        self.artists = artists
        self.playlists = playlists
        self.continuation = continuation
    }
}

public enum CatalogRoute: Hashable, Sendable {
    case album(String)
    case playlist(String)
    case artist(String)
    /// the signed-in account's liked songs
    case liked
}

/// An album, playlist or artist, as far as it has been read.
public struct CollectionPage: Sendable, Equatable {
    public var title: String
    public var detail: String
    public var artworkURL: String?
    public var tracks: [Track]
    public var continuation: String?
    /// the artist's albums and singles
    public var releases: [Card] = []
    /// the account may change this playlist
    public var owned = false
    /// in the account's library; nil when the service does not say
    public var saved: Bool?
    public var subscribed: Bool?
    /// by track ID: what names that place in a playlist
    public var itemIDs: [String: String] = [:]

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
    /// what the service answered, to hold other sources' words up to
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

public enum LibraryKind: CaseIterable, Sendable { case playlists, albums, artists }

/// Changes to the signed-in account.
public enum CatalogAction: Sendable, Equatable {
    case like(videoID: String, Bool)
    case saveAlbum(id: String, Bool)
    case savePlaylist(id: String, Bool)
    case subscribe(artistID: String, Bool)
    case createPlaylist(title: String)
    case renamePlaylist(id: String, title: String)
    case deletePlaylist(id: String)
    case addToPlaylist(id: String, videoID: String)
    case removeFromPlaylist(id: String, videoID: String, itemID: String)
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
    func moreSongs(_ query: String, continuation: String) async throws -> (tracks: [Track], continuation: String?)
    func page(_ route: CatalogRoute, continuation: String?) async throws -> CollectionPage
    /// Songs to go on with once everything chosen has played.
    func radio(after track: Track, excluding: Set<String>) async throws -> [Track]
    /// The service's own lyrics.
    func lyrics(for track: Track) async -> CatalogLyrics?
    /// Something better from elsewhere, or nil.
    func betterLyrics(for track: Track, than known: CatalogLyrics?) async -> CatalogLyrics?
    func account() async throws -> AccountInfo
    func library(_ kind: LibraryKind, continuation: String?) async throws -> (cards: [Card], continuation: String?)
    /// The new playlist's ID for `createPlaylist`, else nil.
    @discardableResult
    func perform(_ action: CatalogAction) async throws -> String?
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
