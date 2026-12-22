// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public enum TrackSource: Codable, Hashable, Sendable {
    /// A song on YouTube Music, by its video ID.
    case youtube(String)
    /// A file the person brought in, by its name in the app's music folder.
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

    public init(id: String, title: String, artist: String, album: String = "", albumID: String = "",
                artistID: String = "", durationMs: Int, artworkURL: String? = nil, source: TrackSource) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.albumID = albumID
        self.artistID = artistID
        self.durationMs = durationMs
        self.artworkURL = artworkURL
        self.source = source
    }

    public var isLocalFile: Bool { if case .file = source { return true }; return false }
    public var videoID: String? { if case let .youtube(id) = source { return id }; return nil }
    /// What the artwork is drawn from when there is no picture.
    public var artworkSeed: UInt64 { stableHash(albumID.isEmpty ? id : albumID) }
}

/// An album, artist or playlist shown as a tile or a row.
public struct Card: Identifiable, Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case album, artist, playlist }
    public var kind: Kind
    public var id: String
    public var title: String
    public var detail: String
    public var artworkURL: String?
    /// The signed-in account may change this playlist.
    public var owned: Bool

    public init(kind: Kind, id: String, title: String, detail: String = "", artworkURL: String? = nil,
                owned: Bool = false) {
        self.kind = kind
        self.id = id
        self.title = title
        self.detail = detail
        self.artworkURL = artworkURL
        self.owned = owned
    }
}

/// A playlist kept on this iPad.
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

/// FNV-1a. Swift's own `hashValue` changes on every launch.
public func stableHash(_ text: String) -> UInt64 {
    text.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
}

/// Case, width, diacritics and hiragana/katakana do not tell songs apart.
public func searchFolded(_ text: String) -> String {
    let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    var scalars = String.UnicodeScalarView()
    // Folding also strips dakuten, which do tell Japanese words apart.
    let source = text.precomposedStringWithCompatibilityMapping.lowercased()
    if source.unicodeScalars.contains(where: { (0x3040...0x30ff).contains($0.value) }) {
        for scalar in source.unicodeScalars {
            if (0x30a1...0x30f6).contains(scalar.value), let kana = Unicode.Scalar(scalar.value - 0x60) {
                scalars.append(kana)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }
    return folded.lowercased()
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
