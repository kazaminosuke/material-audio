// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// What the person has said about one song's lyrics, and what the PC timed.
public struct LyricsRecord: Codable, Equatable, Sendable {
    /// Lyrics typed, pasted or imported here. They replace the catalog's.
    public var userText: String?
    /// Positive shows the lyrics later.
    public var offsetMs = 0
    public struct Timed: Codable, Equatable, Sendable {
        /// of the text it was made from: other words make it stale
        public var sourceKey: UInt64
        public var lyrics: Lyrics
        public var model: String
    }
    public var timed: Timed?
    public var ignoresTimed = false
    public init() {}
}

public struct ResolvedLyrics: Equatable, Sendable {
    public enum Origin: Sendable, Equatable { case catalog, user, pc }
    public var lyrics: Lyrics
    public var origin: Origin
    /// What a PC would be asked to time: nil when the words are timed by
    /// someone already, which is never replaced.
    public var source: Lyrics?
}

/// One JSON file per song. PC timings are kept beside the person's own text,
/// never over it, so they can always be set aside.
public struct LyricsStore: Sendable {
    public static let maxOffsetMs = 60_000
    private let directory: URL
    public init(directory: URL) { self.directory = directory }

    private func url(_ id: String) -> URL {
        directory.appendingPathComponent(String(stableHash(id), radix: 16) + ".json")
    }

    public func record(for id: String) -> LyricsRecord { load(LyricsRecord.self, from: url(id)) ?? LyricsRecord() }

    public func update(_ id: String, _ change: (inout LyricsRecord) -> Void) throws {
        var record = record(for: id)
        change(&record)
        record.offsetMs = max(-Self.maxOffsetMs, min(Self.maxOffsetMs, record.offsetMs))
        try save(record, to: url(id))
    }

    public func forget(_ id: String) { try? FileManager.default.removeItem(at: url(id)) }

    static func key(_ lyrics: Lyrics) -> UInt64 {
        stableHash(lyrics.lines.map { "\($0.startMs)\t\($0.text)" }.joined(separator: "\n"))
    }

    public static func resolve(record: LyricsRecord, catalogText: String?, durationMs: Int) -> ResolvedLyrics? {
        let text = record.userText ?? catalogText
        guard let text, let base = Lyrics.parse(text, durationMs: durationMs) else { return nil }
        let origin: ResolvedLyrics.Origin = record.userText == nil ? .catalog : .user
        if base.timing == .word { return ResolvedLyrics(lyrics: base, origin: origin, source: nil) }
        if let timed = record.timed, !record.ignoresTimed, timed.sourceKey == key(base) {
            return ResolvedLyrics(lyrics: timed.lyrics, origin: .pc, source: base)
        }
        return ResolvedLyrics(lyrics: base, origin: origin, source: base)
    }
}
