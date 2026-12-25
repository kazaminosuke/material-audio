// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// What the person has said about one song's lyrics, and what the PC timed.
public struct LyricsRecord: Codable, Equatable, Sendable {
    /// Lyrics typed, pasted or imported here. They replace the catalog's.
    public var userText: String?
    /// Positive shows the lyrics later.
    public var offsetMs = 0
    public var hasManualDelay = false
    public struct Timed: Codable, Equatable, Sendable {
        /// of the text it was made from: other words make it stale
        public var sourceKey: UInt64
        public var lyrics: Lyrics
        public var model: String
        public init(sourceKey: UInt64, lyrics: Lyrics, model: String) {
            self.sourceKey = sourceKey
            self.lyrics = lyrics
            self.model = model
        }
    }
    public var timed: Timed?
    public var ignoresTimed = false

    private enum CodingKeys: String, CodingKey {
        case userText, offsetMs, hasManualDelay, timed, ignoresTimed
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userText = try c.decodeIfPresent(String.self, forKey: .userText)
        offsetMs = try c.decodeIfPresent(Int.self, forKey: .offsetMs) ?? 0
        hasManualDelay = try c.decodeIfPresent(Bool.self, forKey: .hasManualDelay) ?? (offsetMs != 0)
        timed = try c.decodeIfPresent(Timed.self, forKey: .timed)
        ignoresTimed = try c.decodeIfPresent(Bool.self, forKey: .ignoresTimed) ?? false
    }
}

public struct ResolvedLyrics: Equatable, Sendable {
    public enum Origin: Sendable, Equatable { case catalog, user, pc }
    public var lyrics: Lyrics
    public var origin: Origin
    /// What a PC would be asked to time: nil when the words are timed by
    /// someone already, which is never replaced.
    public var source: Lyrics?
}

/// Persistent lyrics storage: per-song delays, attached/edited/kept lyrics files,
/// and cached provider replies (for instant replay and LyricsSearch indexing).
public struct LyricsStore: Sendable {
    public struct CachedEntry: Codable, Equatable, Sendable {
        public var key: String
        public var track: Track
        public var reply: String
        public var fromExternal: Bool
        public var durationMs: Int
        public var cachedAt: TimeInterval

        public init(key: String, track: Track, reply: String, fromExternal: Bool,
                    durationMs: Int, cachedAt: TimeInterval = Date().timeIntervalSince1970) {
            self.key = key
            self.track = track
            self.reply = reply
            self.fromExternal = fromExternal
            self.durationMs = durationMs
            self.cachedAt = cachedAt
        }
    }

    public struct SavedEntry: Sendable {
        public var track: Track?
        public var trackID: String
        public var url: URL
        public var isTtml: Bool
    }

    public static let maxOffsetMs = 60_000
    public static let maxCachedFiles = 3000
    public static let maxCacheAgeSeconds: TimeInterval = 90 * 24 * 60 * 60
    public static let maxFileBytes = 1024 * 1024

    public let directory: URL
    private var keptDirectory: URL { directory.appendingPathComponent("kept", isDirectory: true) }
    private var cacheDirectory: URL { directory.appendingPathComponent("cache", isDirectory: true) }

    public init(directory: URL) { self.directory = directory }

    private static func hashHex(_ text: String) -> String {
        String(stableHash(text), radix: 16)
    }

    private func recordURL(_ id: String) -> URL {
        directory.appendingPathComponent(Self.hashHex(id) + ".json")
    }

    private func keptURL(_ id: String, suffix: String) -> URL {
        keptDirectory.appendingPathComponent(Self.hashHex(id) + suffix)
    }

    /// The song goes by another ID now.
    func move(from old: String, to new: String) {
        let files = [(recordURL(old), recordURL(new))]
            + (Self.localSuffixes + [".meta.json"]).map { (keptURL(old, suffix: $0), keptURL(new, suffix: $0)) }
        // Neither replaces what is there: the move fails.
        for (source, target) in files { try? FileManager.default.moveItem(at: source, to: target) }
    }

    private func cacheURL(trackID: String, key: String) -> URL {
        cacheDirectory.appendingPathComponent(Self.hashHex(trackID) + "-" + Self.hashHex(key) + ".lyrics")
    }

    // MARK: Per-song record & delay

    private static func readJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    public func record(for id: String) -> LyricsRecord { Self.readJSON(LyricsRecord.self, from: recordURL(id)) ?? LyricsRecord() }

    public func update(_ id: String, _ change: (inout LyricsRecord) -> Void) throws {
        var record = record(for: id)
        change(&record)
        record.offsetMs = max(-Self.maxOffsetMs, min(Self.maxOffsetMs, record.offsetMs))
        try Self.writeJSON(record, to: recordURL(id))
    }

    public func forget(_ id: String) {
        try? FileManager.default.removeItem(at: recordURL(id))
        removeLocalLyrics(for: id)
        forgetCached(trackID: id)
    }

    public func delayMs(for trackID: String) -> Int {
        record(for: trackID).offsetMs
    }

    public func hasManualDelay(for trackID: String) -> Bool {
        let r = record(for: trackID)
        return r.hasManualDelay && r.offsetMs != 0
    }

    public func setDelayMs(_ ms: Int, for trackID: String) {
        let clamped = max(-Self.maxOffsetMs, min(Self.maxOffsetMs, ms))
        try? update(trackID) {
            $0.offsetMs = clamped
            $0.hasManualDelay = clamped != 0
        }
    }

    // MARK: Kept / attached local lyrics files (matching PC .swiftify.ttml / .lrc / .ttml precedence)

    private static let localSuffixes = [".swiftify.ttml", ".lrc", ".ttml"]

    public func hasLocalLyrics(for trackID: String) -> Bool {
        Self.localSuffixes.contains { FileManager.default.fileExists(atPath: keptURL(trackID, suffix: $0).path) }
    }

    public func hasEditedLyrics(for trackID: String) -> Bool {
        FileManager.default.fileExists(atPath: keptURL(trackID, suffix: ".swiftify.ttml").path)
    }

    public func loadLocalLyrics(for trackID: String) -> Lyrics? {
        for suffix in Self.localSuffixes {
            let url = keptURL(trackID, suffix: suffix)
            guard let data = readBounded(url, limit: Lyrics.sidecarLimit) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            let parsed = suffix.hasSuffix(".ttml") ? Lyrics.fromTtml(text) : Lyrics.fromLrc(text)
            if let parsed { return parsed }
        }
        return nil
    }

    public func keptLyrics(for trackID: String) -> Data? {
        readBounded(keptURL(trackID, suffix: ".swiftify.ttml"), limit: Lyrics.sidecarLimit)
    }

    @discardableResult
    public func saveKeptLyrics(_ ttml: Data?, for track: Track) -> Bool {
        let url = keptURL(track.id, suffix: ".swiftify.ttml")
        guard let ttml else {
            if FileManager.default.fileExists(atPath: url.path) {
                do { try FileManager.default.removeItem(at: url) } catch { return false }
            }
            if !hasLocalLyrics(for: track.id) {
                try? FileManager.default.removeItem(at: keptURL(track.id, suffix: ".meta.json"))
            }
            return true
        }
        guard ttml.count <= Lyrics.sidecarLimit,
              let parsed = Lyrics.fromTtml(String(decoding: ttml, as: UTF8.self)),
              !parsed.lines.isEmpty else { return false }
        do {
            try FileManager.default.createDirectory(at: keptDirectory, withIntermediateDirectories: true)
            try ttml.write(to: url, options: .atomic)
            try? Self.writeJSON(track, to: keptURL(track.id, suffix: ".meta.json"))
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public func saveAttachedLyrics(_ data: Data, ttml: Bool, for track: Track) -> Bool {
        guard !data.isEmpty, data.count <= Lyrics.sidecarLimit else { return false }
        let chosenSuffix = ttml ? ".ttml" : ".lrc"
        let destination = keptURL(track.id, suffix: chosenSuffix)
        do {
            try FileManager.default.createDirectory(at: keptDirectory, withIntermediateDirectories: true)
            try data.write(to: destination, options: .atomic)
            for suffix in Self.localSuffixes where suffix != chosenSuffix {
                try? FileManager.default.removeItem(at: keptURL(track.id, suffix: suffix))
            }
            try? Self.writeJSON(track, to: keptURL(track.id, suffix: ".meta.json"))
            return true
        } catch {
            return false
        }
    }

    public func removeLocalLyrics(for trackID: String) {
        for suffix in Self.localSuffixes + [".meta.json"] {
            try? FileManager.default.removeItem(at: keptURL(trackID, suffix: suffix))
        }
    }

    public func allLocalEntries() -> [SavedEntry] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: keptDirectory, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles
        ) else { return [] }
        // Group by stem hash, preferring .swiftify.ttml > .lrc > .ttml.
        var byHash: [String: [String: URL]] = [:]
        var metas: [String: Track] = [:]
        for url in items {
            let name = url.lastPathComponent
            if name.hasSuffix(".meta.json") {
                let hash = String(name.dropLast(".meta.json".count))
                if let track = Self.readJSON(Track.self, from: url) { metas[hash] = track }
                continue
            }
            for suffix in Self.localSuffixes where name.hasSuffix(suffix) {
                let hash = String(name.dropLast(suffix.count))
                byHash[hash, default: [:]][suffix] = url
                break
            }
        }
        var results: [SavedEntry] = []
        for (hash, map) in byHash {
            for suffix in Self.localSuffixes {
                if let url = map[suffix] {
                    let track = metas[hash]
                    results.append(SavedEntry(track: track, trackID: track?.id ?? hash, url: url,
                                              isTtml: suffix.hasSuffix(".ttml")))
                    break
                }
            }
        }
        return results
    }

    // MARK: Provider reply cache

    public func loadCached(key: String, trackID: String) -> CachedEntry? {
        let url = cacheURL(trackID: trackID, key: key)
        guard let data = readBounded(url, limit: Self.maxFileBytes),
              let entry = try? JSONDecoder().decode(CachedEntry.self, from: data),
              entry.key == key, entry.cachedAt > 0 else { return nil }
        let now = Date().timeIntervalSince1970
        guard entry.cachedAt <= now + 60, now - entry.cachedAt <= Self.maxCacheAgeSeconds else { return nil }
        return entry
    }

    public func saveCached(_ entry: CachedEntry) {
        guard !entry.reply.isEmpty else { return }
        guard let encoded = try? JSONEncoder().encode(entry), encoded.count <= Self.maxFileBytes else { return }
        let url = cacheURL(trackID: entry.track.id, key: entry.key)
        do {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try encoded.write(to: url, options: .atomic)
        } catch {}
    }

    public func forgetCached(trackID: String) {
        let prefix = Self.hashHex(trackID) + "-"
        guard let items = try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) else {
            return
        }
        for url in items where url.lastPathComponent.hasPrefix(prefix) && url.pathExtension == "lyrics" {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func clearCache() {
        guard let items = try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) else {
            return
        }
        for url in items where url.pathExtension == "lyrics" {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func cachedFiles() -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles
        ) else { return [] }
        return items.filter { $0.pathExtension == "lyrics" }.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
    }

    public static func readCached(at url: URL) -> CachedEntry? {
        guard let data = readBounded(url, limit: maxFileBytes) else { return nil }
        return try? JSONDecoder().decode(CachedEntry.self, from: data)
    }

    public func pruneCache() {
        let files = cachedFiles()
        let cutoff = Date().addingTimeInterval(-Self.maxCacheAgeSeconds)
        for (index, url) in files.enumerated() {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if index >= Self.maxCachedFiles || modified < cutoff {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private static func readBounded(_ url: URL, limit: Int) -> Data? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size >= 0, size <= limit else { return nil }
        return try? Data(contentsOf: url)
    }

    private func readBounded(_ url: URL, limit: Int) -> Data? {
        Self.readBounded(url, limit: limit)
    }

    // MARK: Legacy compatibility helpers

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
