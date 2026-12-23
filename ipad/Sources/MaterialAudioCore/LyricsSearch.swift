// SPDX-License-Identifier: GPL-3.0-or-later
// Searches songs by a line of their lyrics across kept/attached lyrics, local
// files, and cached lyrics. Port of PC `src/library/LyricsSearch.h/.cpp`.
import Foundation
import Observation

@MainActor
@Observable
public final class LyricsSearch {
    public struct Line: Identifiable, Equatable, Hashable, Sendable {
        public var id: String { "\(track.id):\(startMs):\(before.count):\(hit.count)" }
        public var track: Track
        /// Full matched line text (`before + hit + after`).
        public var text: String
        /// Start timestamp in milliseconds, or -1 if untimed.
        public var startMs: Int
        public var timed: Bool { startMs >= 0 }
        public var before: String
        public var hit: String
        public var after: String

        public init(track: Track, text: String, startMs: Int, before: String, hit: String, after: String) {
            self.track = track
            self.text = text
            self.startMs = startMs
            self.before = before
            self.hit = hit
            self.after = after
        }
    }

    public struct Document: Sendable {
        public struct Entry: Sendable {
            /// UTF-16 offset where this line begins in `Document.text`.
            public var at: Int
            public var startMs: Int
            public var words: String
        }
        public var track: Track
        public var text: String
        public var lines: [Entry]
        public var timed: Bool
    }

    public struct Match: Equatable, Sendable {
        public var line: Int
        public var before: String
        public var hit: String
        public var after: String
    }

    public nonisolated static let maxMatches = 20
    public nonisolated static let defaultDebounceMs = 150
    /// How long before a matched line playback starts (ms).
    public nonisolated static let leadMs = 500

    public var query: String {
        get { storedQuery }
        set { setQuery(newValue) }
    }
    public var count: Int { songs.count }
    public var phrase: Bool { Self.isPhrase(storedQuery) }
    public private(set) var songs: [Track] = []
    public private(set) var lines: [Line] = []

    @ObservationIgnored private let store: LyricsStore
    @ObservationIgnored private let recentTracksProvider: @MainActor () -> [Track]
    @ObservationIgnored private let localTracksProvider: @MainActor () -> [(track: Track, file: URL)]
    @ObservationIgnored private let embeddedLyricsReader: @Sendable (URL) -> String?
    @ObservationIgnored private let playFromHandler: @MainActor (Track, Int) -> Void
    @ObservationIgnored private let debounceMs: Int

    private var storedQuery = ""
    @ObservationIgnored private var index: [Document] = []
    @ObservationIgnored private var indexed = false
    @ObservationIgnored private var indexing = false
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var indexTask: Task<Void, Never>?

    public init(store: LyricsStore,
                recentTracks: @escaping @MainActor () -> [Track] = { [] },
                localTracks: @escaping @MainActor () -> [(track: Track, file: URL)] = { [] },
                embeddedLyrics: @escaping @Sendable (URL) -> String? = { _ in nil },
                playFrom: @escaping @MainActor (Track, Int) -> Void = { _, _ in },
                debounceMs: Int = LyricsSearch.defaultDebounceMs) {
        self.store = store
        self.recentTracksProvider = recentTracks
        self.localTracksProvider = localTracks
        self.embeddedLyricsReader = embeddedLyrics
        self.playFromHandler = playFrom
        self.debounceMs = debounceMs
    }

    public func invalidateIndex() {
        indexed = false
    }

    private func setQuery(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != storedQuery else { return }
        let began = storedQuery.isEmpty
        storedQuery = trimmed
        if began { indexed = false }

        debounceTask?.cancel()
        debounceTask = nil
        if !Self.isEnough(Self.plain(storedQuery)) {
            clearResults()
            return
        }
        let delay = debounceMs
        debounceTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            guard !Task.isCancelled, let self else { return }
            self.debounceTask = nil
            self.ensureIndex()
        }
    }

    private func clearResults() {
        guard !songs.isEmpty || !lines.isEmpty else { return }
        songs = []
        lines = []
    }

    private func ensureIndex() {
        if indexed {
            runSearch()
            return
        }
        if indexing { return }
        indexing = true
        let store = self.store
        let recent = recentTracksProvider()
        let locals = localTracksProvider()
        let readEmbedded = embeddedLyricsReader
        indexTask = Task { [weak self] in
            let built = await Task.detached(priority: .utility) {
                Self.buildIndex(store: store, recent: recent, locals: locals, embeddedLyrics: readEmbedded)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.index = built
            self.indexing = false
            self.indexed = true
            self.indexTask = nil
            self.runSearch()
        }
    }

    private func runSearch() {
        let plainQuery = Self.plain(storedQuery)
        guard Self.isEnough(plainQuery) else {
            clearResults()
            return
        }
        var found: [(document: Document, match: Match, rank: Int)] = []
        for doc in index {
            guard let m = Self.match(doc, query: plainQuery) else { continue }
            let rank = !m.before.isEmpty ? 2 : !m.after.isEmpty ? 1 : 0
            found.append((doc, m, rank))
        }
        let ordered = found.enumerated().sorted { a, b in
            if a.element.rank != b.element.rank { return a.element.rank < b.element.rank }
            return a.offset < b.offset
        }.prefix(Self.maxMatches).map(\.element)

        songs = ordered.map(\.document.track)
        lines = ordered.map { item in
            let start = item.document.timed ? item.document.lines[item.match.line].startMs : -1
            let full = item.match.before + item.match.hit + item.match.after
            return Line(track: item.document.track, text: full, startMs: start,
                        before: item.match.before, hit: item.match.hit, after: item.match.after)
        }
    }

    public func playLine(_ row: Int) {
        guard songs.indices.contains(row), lines.indices.contains(row) else { return }
        let startMs = lines[row].startMs
        playFromHandler(songs[row], max(0, startMs - Self.leadMs))
    }

    public func waitForSearch() async {
        await debounceTask?.value
        await indexTask?.value
    }

    // MARK: Text folding & matching (matching PC `textmatch::folded` + `LyricsSearch`)

    nonisolated static func isSpaced(_ unit: UInt16) -> Bool {
        if Letters.isSurrogate(unit) { return false }
        switch Letters.script(unit) {
        case .han, .hiragana, .katakana, .thai, .lao, .khmer, .myanmar:
            return false
        default:
            return unit != 0x30FC && Letters.isLetterOrNumber(unit)
        }
    }

    /// Exact port of PC `textmatch::folded` (`src/library/SongQuery.cpp`).
    public nonisolated static func folded(_ text: String) -> String {
        if text.utf16.allSatisfy({ $0 < 0x80 }) {
            return Lyrics.simplified(text.lowercased())
        }
        let decomposed = text.decomposedStringWithCompatibilityMapping.lowercased()
        var outUnits: [UInt16] = []
        outUnits.reserveCapacity(decomposed.utf16.count)
        for var u in decomposed.utf16 {
            // Strip combining accents on Latin/Greek/Cyrillic; keep kana voicing (0x3099/0x309A).
            if u >= 0x0300 && u <= 0x036F { continue }
            if u >= 0x30A1 && u <= 0x30F6 { u -= 0x60 }
            else if u == 0x30FD || u == 0x30FE { u -= 0x60 }
            else if u == 0x2018 || u == 0x2019 || u == 0x02BC { u = 0x27 }
            else if u == 0x201C || u == 0x201D { u = 0x22 }
            else if (u >= 0x2010 && u <= 0x2015) || u == 0x2212 { u = 0x2D }
            else if u == 0x301C { u = 0x7E }
            outUnits.append(u)
        }
        let recomposed = String(decoding: outUnits, as: UTF16.self).precomposedStringWithCanonicalMapping
        return Lyrics.simplified(recomposed)
    }

    /// Folded, punctuation-stripped search text; optionally outputs UTF-16 origin offsets in `text`.
    public nonisolated static func plain(_ text: String) -> String {
        var unused: [Int]?
        return plain(text, origins: &unused)
    }

    public nonisolated static func plain(_ text: String, origins: inout [Int]?) -> String {
        var foldedUnits: [UInt16] = []
        var fromOffsets: [Int] = []
        let trackOrigins = origins != nil

        if !trackOrigins {
            foldedUnits = Array(folded(text).utf16)
        } else {
            var utf16Pos = 0
            for ch in text {
                let s = String(ch)
                let len = s.utf16.count
                let firstUnit = s.utf16.first ?? 0
                let piece = Letters.isSpace(firstUnit) ? " " : folded(s)
                for u in piece.utf16 {
                    foldedUnits.append(u)
                    fromOffsets.append(utf16Pos)
                }
                utf16Pos += len
            }
            origins = []
        }

        var out: [UInt16] = []
        out.reserveCapacity(foldedUnits.count)
        var outOrigins: [Int] = []
        var apart = false
        for i in foldedUnits.indices {
            let u = foldedUnits[i]
            if u == 0x27 { continue } // apostrophe
            if !Letters.isLetterOrNumber(u) && !Letters.isMark(u) && !Letters.isSurrogate(u) {
                apart = true
                continue
            }
            if apart {
                apart = false
                if let last = out.last, isSpaced(last), isSpaced(u) {
                    out.append(0x20)
                    if trackOrigins { outOrigins.append(fromOffsets[i]) }
                }
            }
            out.append(u)
            if trackOrigins { outOrigins.append(fromOffsets[i]) }
        }
        if trackOrigins { origins = outOrigins }
        return String(decoding: out, as: UTF16.self)
    }

    public nonisolated static func isEnough(_ plainQuery: String) -> Bool {
        let latin = plainQuery.utf16.allSatisfy { $0 < 0x250 }
        return plainQuery.utf16.count >= (latin ? 4 : 2)
    }

    public nonisolated static func isPhrase(_ query: String) -> Bool {
        let p = plain(query)
        let spaces = p.utf16.filter { $0 == 0x20 }.count
        if spaces >= 2 { return true }
        guard let first = p.utf16.first else { return false }
        return p.utf16.count >= 6 && !isSpaced(first)
    }

    public nonisolated static func document(track: Track, lyrics: Lyrics) -> Document {
        var docText: [UInt16] = []
        var docLines: [Document.Entry] = []

        func add(_ words: String, startMs: Int) {
            let p = plain(words)
            guard !p.isEmpty else { return }
            let pUnits = Array(p.utf16)
            if let last = docText.last, let first = pUnits.first, isSpaced(last), isSpaced(first) {
                docText.append(0x20)
            }
            docLines.append(Document.Entry(at: docText.count, startMs: startMs, words: Lyrics.simplified(words)))
            docText.append(contentsOf: pUnits)
        }

        for line in lyrics.lines where !line.rest {
            add(line.text, startMs: line.startMs)
            if !line.background.isEmpty { add(line.background, startMs: line.startMs) }
        }
        return Document(track: track, text: String(decoding: docText, as: UTF16.self),
                        lines: docLines, timed: lyrics.synchronized)
    }

    public nonisolated static func match(_ document: Document, query: String) -> Match? {
        guard !query.isEmpty else { return nil }
        let hay = Array(document.text.utf16)
        let needle = Array(query.utf16)
        guard needle.count <= hay.count else { return nil }

        var searchFrom = 0
        while searchFrom <= hay.count - needle.count {
            guard let at = indexOf(needle, in: hay, startingAt: searchFrom) else { return nil }
            searchFrom = at + 1
            // Not in the middle of a spaced word.
            if at > 0 && isSpaced(needle[0]) && isSpaced(hay[at - 1]) { continue }
            var low = 0, high = document.lines.count
            while low < high {
                let mid = (low + high) / 2
                if document.lines[mid].at <= at { low = mid + 1 } else { high = mid }
            }
            guard low > 0 else { return nil }
            let lineIndex = low - 1
            let entry = document.lines[lineIndex]
            var result = Match(line: lineIndex, before: entry.words, hit: "", after: "")
            var origins: [Int]? = []
            let linePlain = Array(plain(entry.words, origins: &origins).utf16)
            let start = at - entry.at
            let end = min(start + needle.count, linePlain.count)
            if start >= 0, start < end, let origins,
               Array(linePlain[start ..< end]) == Array(needle[0 ..< (end - start)]) {
                let wordUnits = Array(entry.words.utf16)
                let from = origins[start]
                var to = wordUnits.count
                for next in end ..< origins.count where origins[next] > origins[end - 1] {
                    to = origins[next]
                    break
                }
                if end < linePlain.count {
                    while to > from {
                        let prev = wordUnits[to - 1]
                        if Letters.isLetterOrNumber(prev) || Letters.isMark(prev) || Letters.isSurrogate(prev) { break }
                        to -= 1
                    }
                }
                let clampedFrom = min(max(from, 0), wordUnits.count)
                let clampedTo = min(max(to, clampedFrom), wordUnits.count)
                result.before = String(decoding: wordUnits[0 ..< clampedFrom], as: UTF16.self)
                result.hit = String(decoding: wordUnits[clampedFrom ..< clampedTo], as: UTF16.self)
                result.after = String(decoding: wordUnits[clampedTo...], as: UTF16.self)
            }
            return result
        }
        return nil
    }

    private nonisolated static func indexOf(_ needle: [UInt16], in haystack: [UInt16], startingAt start: Int) -> Int? {
        let limit = haystack.count - needle.count
        guard start <= limit else { return nil }
        let first = needle[0]
        var i = start
        while i <= limit {
            if haystack[i] == first {
                var matched = true
                for j in 1 ..< needle.count {
                    if haystack[i + j] != needle[j] { matched = false; break }
                }
                if matched { return i }
            }
            i += 1
        }
        return nil
    }

    // MARK: Index builder

    private nonisolated static func buildIndex(store: LyricsStore, recent: [Track],
                                               locals: [(track: Track, file: URL)],
                                               embeddedLyrics: @Sendable (URL) -> String?) -> [Document] {
        var recency: [String: Int] = [:]
        var knownTracks: [String: Track] = [:]
        for track in recent {
            if recency[track.id] == nil {
                recency[track.id] = recency.count
                knownTracks[track.id] = track
            }
        }
        for item in locals {
            knownTracks[item.track.id] = item.track
        }

        var taken: Set<String> = []
        var documents: [Document] = []

        func append(_ track: Track, _ lyrics: Lyrics?) {
            guard !taken.contains(track.id), let lyrics else { return }
            let doc = document(track: track, lyrics: lyrics)
            guard !doc.text.isEmpty else { return }
            taken.insert(track.id)
            documents.append(doc)
        }

        // 1. User's saved / attached / edited lyrics come first.
        for entry in store.allLocalEntries() {
            guard let track = entry.track ?? knownTracks[entry.trackID],
                  let data = try? Data(contentsOf: entry.url) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            let parsed = entry.isTtml ? Lyrics.fromTtml(text) : Lyrics.fromLrc(text, durationMs: track.durationMs)
            append(track, parsed)
        }

        // 2. Local music files (sidecars, then embedded tags).
        for (track, file) in locals where !taken.contains(track.id) {
            let dir = file.deletingLastPathComponent()
            let base = file.deletingPathExtension().lastPathComponent
            var found: Lyrics?
            for suffix in [".swiftify.ttml", ".lrc", ".LRC", ".Lrc", ".ttml", ".TTML"] {
                let candidate = dir.appendingPathComponent(base + suffix)
                if let data = try? Data(contentsOf: candidate), data.count <= Lyrics.sidecarLimit {
                    let text = String(decoding: data, as: UTF8.self)
                    found = suffix.lowercased().hasSuffix(".ttml")
                        ? Lyrics.fromTtml(text) : Lyrics.fromLrc(text, durationMs: track.durationMs)
                    if found != nil { break }
                }
            }
            if found == nil, let raw = embeddedLyrics(file) {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                found = trimmed.hasPrefix("<")
                    ? Lyrics.fromTtml(raw) : Lyrics.fromLrc(raw, durationMs: track.durationMs)
            }
            append(track, found)
        }

        // 3. Cached provider replies.
        for url in store.cachedFiles() {
            guard let entry = LyricsStore.readCached(at: url), !taken.contains(entry.track.id) else { continue }
            let track = entry.track
            let parsed = entry.fromExternal
                ? Lyrics.fromLrclib(Data(entry.reply.utf8), durationMs: entry.durationMs)
                : Lyrics.fromYoutubeMusic(Data(entry.reply.utf8))
            append(track, parsed)
        }

        let fallbackRank = recency.count
        return documents.enumerated().sorted { a, b in
            let ra = recency[a.element.track.id] ?? fallbackRank
            let rb = recency[b.element.track.id] ?? fallbackRank
            if ra != rb { return ra < rb }
            return a.offset < b.offset
        }.map(\.element)
    }
}
