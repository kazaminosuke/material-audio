// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public enum TrackSource: Codable, Hashable, Sendable {
    /// Synthesized by the app itself (DemoSynth): original, and no network.
    case demo(seed: UInt64)
    /// A file the person brought in, by its name in the app's music folder.
    case file(name: String)
}

public struct Track: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var album: String
    public var albumID: String
    public var durationMs: Int
    public var source: TrackSource

    public init(id: String, title: String, artist: String, album: String, albumID: String,
                durationMs: Int, source: TrackSource) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.albumID = albumID
        self.durationMs = durationMs
        self.source = source
    }

    public var isLocalFile: Bool { if case .file = source { return true }; return false }
    /// What the artwork is drawn from when there is no picture.
    public var artworkSeed: UInt64 { stableHash(albumID.isEmpty ? id : albumID) }
}

public struct Album: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var year: Int
    public var tracks: [Track]
    public var artworkSeed: UInt64 { stableHash(id) }
}

public struct Playlist: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var trackIDs: [String]
    /// The catalog's own playlists can be played but not changed.
    public var isEditable: Bool

    public init(id: String, title: String, trackIDs: [String], isEditable: Bool) {
        self.id = id
        self.title = title
        self.trackIDs = trackIDs
        self.isEditable = isEditable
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
