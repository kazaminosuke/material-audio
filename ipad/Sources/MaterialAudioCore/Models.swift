// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Writes a value as JSON, replacing the file in one step.
func saveJSON<T: Encodable>(_ value: T, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(value).write(to: url, options: .atomic)
}

func loadJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
}

func save<T: Encodable>(_ value: T, to url: URL) throws {
    try saveJSON(value, to: url)
}

func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
    loadJSON(type, from: url)
}

public enum TrackSource: Codable, Hashable, Sendable {
    /// A song on YouTube Music, by its video ID.
    case youtube(String)
    /// A file the person brought in, by its name or path.
    case file(name: String)
}

public struct Track: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var album: String
    public var albumID: String
    public var artistID: String
    /// 0 when the service did not say; the player reads it from the stream.
    public var durationMs: Int
    public var artworkURL: String?
    public var source: TrackSource
    /// Artist links when the service returns more than one artist.
    public var artists: [Card]
    public var isExplicit: Bool
    public var isPlayable: Bool
    /// Said of an episode by the service, which does not always name its show.
    public var isEpisode: Bool
    /// What names this occurrence inside a YouTube Music playlist.
    public var playlistItemID: String?
    /// Feedback token for removing this row from YouTube Music watch history.
    public var historyToken: String?
    /// Rating/library states when reported by the catalog.
    public var liked: Bool?
    public var disliked: Bool?
    public var saved: Bool?

    public init(id: String, title: String, artist: String, album: String = "", albumID: String = "",
                artistID: String = "", durationMs: Int, artworkURL: String? = nil, source: TrackSource,
                artists: [Card] = [], isExplicit: Bool = false, isPlayable: Bool = true, isEpisode: Bool = false,
                playlistItemID: String? = nil, historyToken: String? = nil,
                liked: Bool? = nil, disliked: Bool? = nil, saved: Bool? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.albumID = albumID
        self.artistID = artistID
        self.durationMs = durationMs
        self.artworkURL = artworkURL
        self.source = source
        self.artists = artists
        self.isExplicit = isExplicit
        self.isPlayable = isPlayable
        self.isEpisode = isEpisode
        self.playlistItemID = playlistItemID
        self.historyToken = historyToken
        self.liked = liked
        self.disliked = disliked
        self.saved = saved
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, artist, album, albumID, artistID, durationMs, artworkURL, source
        case artists, isExplicit, isPlayable, isEpisode, playlistItemID, historyToken, liked, disliked, saved
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decode(String.self, forKey: .artist)
        album = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        albumID = try c.decodeIfPresent(String.self, forKey: .albumID) ?? ""
        artistID = try c.decodeIfPresent(String.self, forKey: .artistID) ?? ""
        durationMs = try c.decodeIfPresent(Int.self, forKey: .durationMs) ?? 0
        artworkURL = try c.decodeIfPresent(String.self, forKey: .artworkURL)
        source = try c.decode(TrackSource.self, forKey: .source)
        artists = try c.decodeIfPresent([Card].self, forKey: .artists) ?? []
        isExplicit = try c.decodeIfPresent(Bool.self, forKey: .isExplicit) ?? false
        isPlayable = try c.decodeIfPresent(Bool.self, forKey: .isPlayable) ?? true
        isEpisode = try c.decodeIfPresent(Bool.self, forKey: .isEpisode) ?? false
        playlistItemID = try c.decodeIfPresent(String.self, forKey: .playlistItemID)
        historyToken = try c.decodeIfPresent(String.self, forKey: .historyToken)
        liked = try c.decodeIfPresent(Bool.self, forKey: .liked)
        disliked = try c.decodeIfPresent(Bool.self, forKey: .disliked)
        saved = try c.decodeIfPresent(Bool.self, forKey: .saved)
    }

    public var isLocalFile: Bool { if case .file = source { return true }; return false }
    public var videoID: String? { if case let .youtube(id) = source { return id }; return nil }
    public var isYouTubeMusic: Bool { videoID != nil }
    /// An episode of a podcast: it has captions, not lyrics.
    public var isPodcastEpisode: Bool { isEpisode || albumID.hasPrefix("MPSP") }
    public var uri: String {
        switch source {
        case let .youtube(id): return "youtube:track:" + id
        case let .file(name): return id.hasPrefix("file://") ? id : "file:" + name
        }
    }
    public var shareURL: URL? {
        videoID.flatMap { YouTubeMusicLink.shareURL(kind: .track, id: $0) }
    }
    /// What the artwork is drawn from when there is no picture.
    public var artworkSeed: UInt64 { stableHash(albumID.isEmpty ? id : albumID) }
    /// Individual artists on this track with navigable artist IDs, deduplicated in order.
    public var navigableArtists: [Card] {
        guard !isLocalFile else { return [] }
        let linked = Card.navigableArtists(from: artists).map { entry in
            entry.title.isEmpty
                ? Card(kind: .artist, id: entry.id, title: artist, detail: entry.detail, artworkURL: entry.artworkURL)
                : entry
        }
        if !linked.isEmpty { return linked }
        let fallbackID = artistID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fallbackID.isEmpty else { return [] }
        return [Card(kind: .artist, id: fallbackID, title: artist)]
    }
}

/// An album, artist, playlist or podcast shown as a tile or a row.
public struct Card: Identifiable, Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case album, artist, playlist, podcast }
    public var kind: Kind
    public var id: String
    public var title: String
    public var detail: String
    public var artworkURL: String?
    /// The signed-in account may change this playlist.
    public var owned: Bool
    public var description: String
    /// -1 when the service did not say.
    public var songCount: Int
    public var releaseDate: String
    /// nil when the service did not say: never to be taken for private, or
    /// saving another change would hide a public playlist.
    public var visibility: PlaylistDraft.Visibility?

    public init(kind: Kind, id: String, title: String, detail: String = "", artworkURL: String? = nil,
                owned: Bool = false, description: String = "", songCount: Int = -1, releaseDate: String = "",
                visibility: PlaylistDraft.Visibility? = nil) {
        self.kind = kind
        self.id = id
        self.title = title
        self.detail = detail
        self.artworkURL = artworkURL
        self.owned = owned
        self.description = description
        self.songCount = songCount
        self.releaseDate = releaseDate
        self.visibility = visibility
    }

    private enum CodingKeys: String, CodingKey {
        case kind, id, title, detail, artworkURL, owned, description, songCount, releaseDate, visibility
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        artworkURL = try c.decodeIfPresent(String.self, forKey: .artworkURL)
        owned = try c.decodeIfPresent(Bool.self, forKey: .owned) ?? false
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        songCount = try c.decodeIfPresent(Int.self, forKey: .songCount) ?? -1
        releaseDate = try c.decodeIfPresent(String.self, forKey: .releaseDate) ?? ""
        visibility = try c.decodeIfPresent(PlaylistDraft.Visibility.self, forKey: .visibility)
    }

    public var isLocal: Bool { kind == .playlist && id.hasPrefix("local:") }
    public var isSmart: Bool { kind == .playlist && id.hasPrefix("smart:") }
    public var isPodcast: Bool { kind == .podcast }
    public var isYouTube: Bool { !isLocal && !isSmart }
    public var isPublic: Bool { visibility == .public }
    public var ownerDisplayName: String {
        if isSmart { return tr("Smart Playlists") }
        if isLocal { return tr("Local Files") }
        return detail.isEmpty ? "YouTube Music" : detail
    }
    public var shareURL: URL? { YouTubeMusicLink.shareURL(for: self) }

    /// Deduplicates artist cards down to entries with a non-empty navigable ID, preserving order.
    public static func navigableArtists(from cards: [Card]) -> [Card] {
        var seen = Set<String>()
        var out: [Card] = []
        for entry in cards {
            let cleanID = entry.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanID.isEmpty, seen.insert(cleanID).inserted else { continue }
            let cleanTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            out.append(Card(kind: .artist, id: cleanID, title: cleanTitle, detail: entry.detail, artworkURL: entry.artworkURL))
        }
        return out
    }
}

/// A playlist kept on this iPad (legacy store format).
public struct Playlist: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var trackIDs: [String]

    public init(id: String, title: String, trackIDs: [String]) {
        self.id = id
        self.title = title
        self.trackIDs = trackIDs
    }
}

/// Editable fields for creating or updating an account or local playlist.
public struct PlaylistDraft: Hashable, Sendable {
    public enum Visibility: String, Codable, Hashable, Sendable, CaseIterable {
        case `private` = "PRIVATE"
        case unlisted = "UNLISTED"
        case `public` = "PUBLIC"
    }

    /// nil when creating a new playlist.
    public var id: String?
    public var local: Bool
    public var name: String
    public var description: String
    /// nil leaves an account playlist's as it is.
    public var visibility: Visibility?
    public var first: Track?
    public var coverJPEG: Data?
    public var removesCover: Bool

    public init(id: String? = nil, local: Bool = false, name: String = "", description: String = "",
                visibility: Visibility? = .private, first: Track? = nil, coverJPEG: Data? = nil,
                removesCover: Bool = false) {
        self.id = id
        self.local = local
        self.name = name
        self.description = description
        self.visibility = visibility
        self.first = first
        self.coverJPEG = coverJPEG
        self.removesCover = removesCover
    }
}

/// What a local audio file's embedded tags say about it.
public struct TrackTags: Codable, Hashable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    public var albumArtist: String
    public var genre: String
    public var date: String
    public var trackNumber: String
    public var discNumber: String
    public var artworkURL: String?

    public init(title: String = "", artist: String = "", album: String = "", albumArtist: String = "",
                genre: String = "", date: String = "", trackNumber: String = "", discNumber: String = "",
                artworkURL: String? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist
        self.genre = genre
        self.date = date
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.artworkURL = artworkURL
    }
}

/// Parsing and formatting of YouTube Music share URLs and typed URIs (src/youtube/YouTubeMusicLink.cpp).
public struct YouTubeMusicLink: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable { case track, album, artist, playlist, podcast }

    public var kind: Kind
    public var id: String

    public init(kind: Kind, id: String) {
        self.kind = kind
        self.id = id
    }

    private static func isSafeIDByte(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39)
            || (byte >= 0x41 && byte <= 0x5A)
            || (byte >= 0x61 && byte <= 0x7A)
            || byte == 0x2D || byte == 0x5F
    }

    private static func isValidID(_ id: String, kind: Kind) -> Bool {
        let bytes = Array(id.utf8)
        guard bytes.allSatisfy(isSafeIDByte) else { return false }
        switch kind {
        case .track: return bytes.count == 11
        case .album: return id.hasPrefix("MPRE") && (6...192).contains(bytes.count)
        case .artist: return id.hasPrefix("UC") && bytes.count == 24
        case .playlist: return (2...192).contains(bytes.count)
        case .podcast: return id.hasPrefix("MPSP") && (6...192).contains(bytes.count)
        }
    }

    private static func checked(_ kind: Kind, _ id: String) -> YouTubeMusicLink? {
        isValidID(id, kind: kind) ? YouTubeMusicLink(kind: kind, id: id) : nil
    }

    public static func parse(_ input: String) -> YouTubeMusicLink? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 4096 else { return nil }
        if text.hasPrefix("youtube:") {
            let rest = text.dropFirst(8)
            guard let colon = rest.firstIndex(of: ":") else { return nil }
            let kindText = rest[..<colon]
            let id = String(rest[rest.index(after: colon)...])
            switch kindText {
            case "track": return checked(.track, id)
            case "playlist": return checked(.playlist, id)
            case "album": return checked(.album, id)
            case "artist": return checked(.artist, id)
            case "podcast": return checked(.podcast, id)
            default: return nil
            }
        }
        guard let components = URLComponents(string: text),
              components.scheme == "https",
              components.user == nil, components.password == nil,
              components.port == nil || components.port == 443,
              let host = components.host else { return nil }
        let path = components.percentEncodedPath
        if host == "youtu.be", path.hasPrefix("/") {
            return checked(.track, String(path.dropFirst()))
        }
        guard host == "music.youtube.com" || host == "www.youtube.com" || host == "youtube.com" else { return nil }
        func singleQuery(_ name: String, _ kind: Kind) -> YouTubeMusicLink? {
            let values = (components.queryItems ?? []).filter { $0.name == name }.compactMap(\.value)
            guard values.count == 1 else { return nil }
            return checked(kind, values[0])
        }
        if path == "/watch" { return singleQuery("v", .track) }
        if path == "/playlist" { return singleQuery("list", .playlist) }
        if path.hasPrefix("/channel/") { return checked(.artist, String(path.dropFirst(9))) }
        if path.hasPrefix("/browse/") {
            let id = String(path.dropFirst(8))
            if id.hasPrefix("UC") { return checked(.artist, id) }
            if id.hasPrefix("MPRE") { return checked(.album, id) }
            if id.hasPrefix("MPSP") { return checked(.podcast, id) }
            if id.hasPrefix("VL") { return checked(.playlist, id) }
        }
        return nil
    }

    public static func shareURL(kind: Kind, id: String) -> URL? {
        guard checked(kind, id) != nil else { return nil }
        let origin = "https://music.youtube.com"
        switch kind {
        case .track: return URL(string: origin + "/watch?v=" + id)
        case .album: return URL(string: origin + "/browse/" + id)
        case .artist: return URL(string: origin + "/channel/" + id)
        case .playlist:
            let listID = id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
            guard !listID.isEmpty else { return nil }
            return URL(string: origin + "/playlist?list=" + listID)
        case .podcast:
            return URL(string: origin + "/browse/" + id)
        }
    }

    public static func shareURL(for card: Card) -> URL? {
        guard card.isYouTube else { return nil }
        switch card.kind {
        case .album: return shareURL(kind: .album, id: card.id)
        case .artist: return shareURL(kind: .artist, id: card.id)
        case .playlist: return shareURL(kind: .playlist, id: card.id)
        case .podcast: return shareURL(kind: .podcast, id: card.id)
        }
    }

    public static func shareURL(for track: Track) -> URL? {
        track.videoID.flatMap { shareURL(kind: .track, id: $0) }
    }
}

/// FNV-1a. Swift's own `hashValue` changes on every launch.
public func stableHash(_ text: String) -> UInt64 {
    text.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
}

/// Case, width, diacritics and hiragana/katakana do not tell songs apart.
public func searchFolded(_ text: String) -> String {
    TextMatch.folded(text)
}

/// Every word of the query has to be found somewhere in the fields.
public func matches(_ query: String, _ fields: [String]) -> Bool {
    let haystack = searchFolded(fields.joined(separator: "\n"))
    return searchFolded(query).split(whereSeparator: \.isWhitespace).allSatisfy { haystack.contains($0) }
}

public func timeString(ms: Int) -> String {
    let seconds = max(0, ms) / 1000
    let (h, m, s) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
    let tail = (s < 10 ? "0" : "") + String(s)
    return h > 0 ? "\(h):\(m < 10 ? "0" : "")\(m):\(tail)" : "\(m):\(tail)"
}
