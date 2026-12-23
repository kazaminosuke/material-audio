// SPDX-License-Identifier: GPL-3.0-or-later
// Line-by-line and full-text lyrics editor with LCS timestamp preservation.
// Port of PC `src/playback/LyricsEditor.h/.cpp`.
import Foundation
import Observation

@MainActor
@Observable
public final class LyricsEditor {
    public struct Row: Identifiable, Equatable, Hashable, Sendable {
        public let id: Int
        public var words: String
        /// Start time in milliseconds, or -1 if untimed.
        public var timeMs: Int
        /// Earlier than the preceding timed row.
        public var early: Bool
        public var hasWordTimings: Bool

        public init(id: Int, words: String, timeMs: Int = -1, early: Bool = false, hasWordTimings: Bool = false) {
            self.id = id
            self.words = words
            self.timeMs = timeMs
            self.early = early
            self.hasWordTimings = hasWordTimings
        }
    }

    private struct InternalRow {
        let id: Int
        var line: LyricLine
        var timed: Bool
    }

    public nonisolated static let maxLines = 1500
    public nonisolated static let maxLineLength = 500
    public nonisolated static let usualLineMs = 3000
    private nonisolated static let maxTimeMs = 24 * 60 * 60 * 1000

    public private(set) var rows: [Row] = []
    public var count: Int { rows.count }
    public var untimed: Int { internalRows.filter { !$0.timed }.count }
    public private(set) var changed = false
    public var playing: Bool {
        guard let editingTrack, let current = lyrics.currentTrack else { return false }
        return current.id == editingTrack.id
    }

    @ObservationIgnored private let lyrics: SongLyrics
    @ObservationIgnored private let tools: LyricsTools
    @ObservationIgnored private let seekHandler: @MainActor (Int) -> Void
    @ObservationIgnored private let isPlayingProvider: @MainActor () -> Bool
    @ObservationIgnored private let togglePlaybackHandler: @MainActor () -> Void

    private var editingTrack: Track?
    @ObservationIgnored private var provider = ""
    @ObservationIgnored private var language = ""
    private var internalRows: [InternalRow] = []
    @ObservationIgnored private var nextRowID = 1

    public init(lyrics: SongLyrics,
                tools: LyricsTools,
                seek: @escaping @MainActor (Int) -> Void = { _ in },
                isPlaying: @escaping @MainActor () -> Bool = { false },
                togglePlayback: @escaping @MainActor () -> Void = {}) {
        self.lyrics = lyrics
        self.tools = tools
        self.seekHandler = seek
        self.isPlayingProvider = isPlaying
        self.togglePlaybackHandler = togglePlayback
    }

    private func allocID() -> Int {
        let id = nextRowID
        nextRowID += 1
        return id
    }

    private nonisolated static func clampedTime(_ ms: Int, by delta: Int = 0) -> Int {
        min(max(ms + delta, 0), maxTimeMs)
    }

    /// Shifts a line, its word timings, and backing timings to start at `ms`.
    public nonisolated static func begunAt(_ line: LyricLine, ms: Int) -> LyricLine {
        var out = line
        let by = ms - out.startMs
        out.startMs = ms
        if out.words.isEmpty && out.backgroundWords.isEmpty {
            out.endMs = 0
            out.hasKnownEnd = false
        } else {
            out.endMs = clampedTime(out.endMs, by: by)
        }
        for i in out.words.indices {
            out.words[i].startMs = clampedTime(out.words[i].startMs, by: by)
            if out.words[i].endMs > 0 { out.words[i].endMs = clampedTime(out.words[i].endMs, by: by) }
        }
        for i in out.backgroundWords.indices {
            out.backgroundWords[i].startMs = clampedTime(out.backgroundWords[i].startMs, by: by)
            if out.backgroundWords[i].endMs > 0 {
                out.backgroundWords[i].endMs = clampedTime(out.backgroundWords[i].endMs, by: by)
            }
        }
        return out
    }

    private func isEarly(_ index: Int) -> Bool {
        guard internalRows.indices.contains(index), internalRows[index].timed else { return false }
        var above = index - 1
        while above >= 0 {
            if internalRows[above].timed {
                return internalRows[index].line.startMs < internalRows[above].line.startMs
            }
            above -= 1
        }
        return false
    }

    private func syncPublishedRows() {
        rows = internalRows.indices.map { i in
            let r = internalRows[i]
            return Row(
                id: r.id,
                words: r.line.text,
                timeMs: r.timed ? r.line.startMs : -1,
                early: isEarly(i),
                hasWordTimings: !r.line.words.isEmpty
            )
        }
    }

    // MARK: Editing operations (contract.md §4)

    @discardableResult
    public func begin(line: Int = -1) -> Int {
        var found = -1
        editingTrack = lyrics.currentTrack
        provider = ""
        language = ""
        var next: [InternalRow] = []
        if let shown = lyrics.shown {
            provider = shown.provider
            language = shown.language
            for (index, shownLine) in shown.lines.enumerated() {
                if shownLine.rest || (shownLine.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                      && shownLine.background.isEmpty) { continue }
                if index == line { found = next.count }
                next.append(InternalRow(id: allocID(), line: shownLine, timed: shown.synchronized))
            }
        }
        internalRows = next
        changed = false
        syncPublishedRows()
        return found
    }

    public func setWords(_ row: Int, _ words: String) {
        guard internalRows.indices.contains(row) else { return }
        let clean = String(Lyrics.simplified(words).prefix(Self.maxLineLength))
        guard internalRows[row].line.text != clean else { return }
        internalRows[row].line.text = clean
        internalRows[row].line.words.removeAll()
        changed = true
        syncPublishedRows()
    }

    public func setTime(_ row: Int, _ ms: Int) {
        guard internalRows.indices.contains(row) else { return }
        let at = Self.clampedTime(ms)
        if internalRows[row].timed && internalRows[row].line.startMs == at { return }
        internalRows[row].line = Self.begunAt(internalRows[row].line, ms: at)
        internalRows[row].timed = true
        changed = true
        syncPublishedRows()
    }

    public func nudge(_ row: Int, by ms: Int) {
        guard internalRows.indices.contains(row), internalRows[row].timed else { return }
        setTime(row, Self.clampedTime(internalRows[row].line.startMs, by: ms))
    }

    public func mark(_ row: Int) {
        guard playing else { return }
        setTime(row, Int(lyrics.playheadMs()))
    }

    public func clearTimes() {
        for i in internalRows.indices {
            internalRows[i].timed = false
            internalRows[i].line.startMs = 0
            internalRows[i].line.endMs = 0
            internalRows[i].line.hasKnownEnd = false
            internalRows[i].line.words.removeAll()
            internalRows[i].line.backgroundWords.removeAll()
        }
        changed = true
        syncPublishedRows()
    }

    public func insertAfter(_ row: Int) {
        guard row >= -1, row < internalRows.count, internalRows.count < Self.maxLines else { return }
        internalRows.insert(InternalRow(id: allocID(), line: LyricLine(text: ""), timed: false), at: row + 1)
        changed = true
        syncPublishedRows()
    }

    public func remove(_ row: Int) {
        guard internalRows.indices.contains(row) else { return }
        internalRows.remove(at: row)
        changed = true
        syncPublishedRows()
    }

    public func playFrom(_ row: Int) {
        guard playing, internalRows.indices.contains(row), internalRows[row].timed else { return }
        seekHandler(max(0, internalRows[row].line.startMs + lyrics.offsetMs))
        if !isPlayingProvider() { togglePlaybackHandler() }
    }

    public func row(atMs ms: Double) -> Int {
        var found = -1
        for i in internalRows.indices {
            let cand = internalRows[i]
            guard cand.timed, Double(cand.line.startMs) <= ms else { continue }
            if found < 0 || cand.line.startMs >= internalRows[found].line.startMs { found = i }
        }
        return found
    }

    public func row(atMs ms: Int) -> Int {
        row(atMs: Double(ms))
    }

    // MARK: Full-text editing with LCS timestamp matching

    public var text: String {
        internalRows.map(\.line.text).joined(separator: "\n")
    }

    public func setText(_ newText: String) {
        if let timed = Lyrics.fromLrc(newText), timed.synchronized {
            var next: [InternalRow] = []
            for line in timed.lines {
                if !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && next.count < Self.maxLines {
                    next.append(InternalRow(id: allocID(), line: line, timed: true))
                }
            }
            internalRows = next
            changed = true
            syncPublishedRows()
            return
        }

        var next: [InternalRow] = []
        for raw in newText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let words = String(Lyrics.simplified(String(raw)).prefix(Self.maxLineLength))
            if !words.isEmpty && next.count < Self.maxLines {
                next.append(InternalRow(id: allocID(), line: LyricLine(text: words), timed: false))
            }
        }

        func same(_ b: Int, _ a: Int) -> Bool {
            Lyrics.simplified(internalRows[b].line.text) == next[a].line.text
        }

        if next.count == internalRows.count {
            var unchanged = true
            for i in next.indices where !same(i, i) { unchanged = false; break }
            if unchanged { return }
        }

        let before = min(internalRows.count, Self.maxLines)
        let after = next.count
        let rowWidth = after + 1
        var common = [UInt16](repeating: 0, count: (before + 1) * rowWidth)
        if before > 0 && after > 0 {
            for b in stride(from: before - 1, through: 0, by: -1) {
                for a in stride(from: after - 1, through: 0, by: -1) {
                    if same(b, a) {
                        common[b * rowWidth + a] = common[(b + 1) * rowWidth + (a + 1)] &+ 1
                    } else {
                        common[b * rowWidth + a] = max(common[(b + 1) * rowWidth + a], common[b * rowWidth + (a + 1)])
                    }
                }
            }
        }

        var b = 0, a = 0, lastB = 0, lastA = 0
        func reword(toB: Int, toA: Int) {
            guard toB - lastB == toA - lastA else { return }
            for step in 0 ..< (toB - lastB) {
                var row = internalRows[lastB + step]
                row.line.text = next[lastA + step].line.text
                row.line.words.removeAll()
                next[lastA + step] = row
            }
        }
        while b < before && a < after {
            if same(b, a) {
                reword(toB: b, toA: a)
                next[a] = internalRows[b]
                b += 1
                a += 1
                lastB = b
                lastA = a
            } else if common[(b + 1) * rowWidth + a] >= common[b * rowWidth + (a + 1)] {
                b += 1
            } else {
                a += 1
            }
        }
        reword(toB: before, toA: after)
        internalRows = next
        changed = true
        syncPublishedRows()
    }

    // MARK: Result & save

    public func result() -> Lyrics {
        var lyrics = Lyrics(lines: [], synchronized: false, language: language, provider: provider)
        var kept = internalRows.filter { !$0.line.text.isEmpty || !$0.line.background.isEmpty }
        lyrics.synchronized = kept.contains(where: \.timed)
        if lyrics.synchronized {
            var from = 0
            while from < kept.count {
                if kept[from].timed { from += 1; continue }
                var to = from
                while to < kept.count && !kept[to].timed { to += 1 }
                let steps = to - from + 1
                let start = from > 0 ? kept[from - 1].line.startMs : 0
                let end = to < kept.count ? max(start, kept[to].line.startMs) : start + steps * Self.usualLineMs
                for row in from ..< to {
                    let interpolated = start + (end - start) * (row - from + 1) / steps
                    kept[row].line = Self.begunAt(kept[row].line, ms: interpolated)
                    kept[row].timed = true
                }
                from = to
            }
            let ordered = kept.enumerated().sorted { a, b in
                if a.element.line.startMs != b.element.line.startMs {
                    return a.element.line.startMs < b.element.line.startMs
                }
                return a.offset < b.offset
            }.map(\.element)
            kept = ordered
        }
        lyrics.lines = kept.map(\.line)
        return lyrics
    }

    @discardableResult
    public func save() -> Bool {
        let built = result()
        guard let editingTrack, !built.lines.isEmpty,
              tools.keepEdited(track: editingTrack, lyrics: built) else { return false }
        changed = false
        return true
    }
}
