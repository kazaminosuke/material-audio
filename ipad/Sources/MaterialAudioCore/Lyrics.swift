// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public struct LyricWord: Codable, Hashable, Sendable {
    public var startMs: Int
    public var endMs: Int
    /// UTF-16 code units of the line's text, as the PC counts them.
    public var at: Int
    public var length: Int
    public init(startMs: Int, endMs: Int, at: Int, length: Int) {
        self.startMs = startMs
        self.endMs = endMs
        self.at = at
        self.length = length
    }
}

public struct LyricLine: Codable, Hashable, Sendable {
    public var startMs: Int
    public var endMs: Int
    public var text: String
    public var words: [LyricWord]
    /// Nothing is sung: a break between lines.
    public var rest: Bool
    public init(startMs: Int = 0, endMs: Int = 0, text: String, words: [LyricWord] = [], rest: Bool = false) {
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
        self.words = words
        self.rest = rest
    }
    public var isSung: Bool { !rest && text.contains { $0.isLetter || $0.isNumber } }
}

public struct Lyrics: Codable, Hashable, Sendable {
    public enum Timing: String, Codable, Sendable { case none, line, word }
    public var lines: [LyricLine]
    public var timing: Timing

    public init(lines: [LyricLine], timing: Timing) {
        self.lines = lines
        self.timing = timing
    }

    public static let maxLines = 512

    /// LRC, Enhanced LRC, TTML or plain text. nil when nothing could be sung.
    public static func parse(_ text: String, durationMs: Int = 0) -> Lyrics? {
        let head = text.drop { $0.isWhitespace || $0 == "\u{feff}" }.prefix(5)
        if head.hasPrefix("<?xml") || head.hasPrefix("<tt")
            || text.hasPrefix("<!DOCTYPE") { return parseTTML(text) }
        var offset = 0
        var timed: [(order: Int, line: LyricLine)] = []
        var plain: [LyricLine] = []
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var rest = Substring(raw.trimmingCharacters(in: .whitespaces))
            var starts: [Int] = []
            var tagged = false
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex) ..< close]
                if let ms = milliseconds(tag) {
                    starts.append(ms)
                } else if tag.lowercased().hasPrefix("offset:") {
                    let ms = Int(tag.dropFirst(7).trimmingCharacters(in: .whitespaces)) ?? 0
                    offset = max(-3_600_000, min(3_600_000, ms))
                    tagged = true
                } else if let colon = tag.firstIndex(of: ":"), tag[..<colon].allSatisfy({ $0.isLetter }) {
                    tagged = true
                } else {
                    break
                }
                rest = rest[rest.index(after: close)...]
            }
            if starts.isEmpty {
                let line = rest.trimmingCharacters(in: .whitespaces)
                if !line.isEmpty && !tagged { plain.append(LyricLine(text: line)) }
                continue
            }
            let (words, stripped, finalStamp) = enhanced(rest)
            for start in starts {
                let shift = starts.count > 1 ? start - starts[0] : 0
                let moved = words.map {
                    LyricWord(startMs: $0.startMs + shift, endMs: $0.endMs == 0 ? 0 : $0.endMs + shift,
                              at: $0.at, length: $0.length)
                }
                timed.append((timed.count, LyricLine(startMs: start, endMs: finalStamp.map { $0 + shift } ?? 0,
                                                    text: stripped, words: moved, rest: stripped.isEmpty)))
            }
        }
        if timed.isEmpty {
            let lines = Array(plain.prefix(maxLines))
            return lines.contains(where: \.isSung) ? Lyrics(lines: lines, timing: .none) : nil
        }
        var lines = timed.sorted { ($0.line.startMs, $0.order) < ($1.line.startMs, $1.order) }
            .prefix(maxLines).map(\.line)
        // A positive [offset:] brings the lyrics earlier.
        if offset != 0 {
            for i in lines.indices {
                lines[i].startMs = max(0, lines[i].startMs - offset)
                if lines[i].endMs > 0 { lines[i].endMs = max(0, lines[i].endMs - offset) }
                for j in lines[i].words.indices {
                    lines[i].words[j].startMs = max(0, lines[i].words[j].startMs - offset)
                    if lines[i].words[j].endMs > 0 {
                        lines[i].words[j].endMs = max(0, lines[i].words[j].endMs - offset)
                    }
                }
            }
        }
        for i in lines.indices {
            let next = i + 1 < lines.count ? lines[i + 1].startMs : max(durationMs, lines[i].startMs + 4000)
            if lines[i].endMs <= lines[i].startMs { lines[i].endMs = max(lines[i].startMs, next) }
            for j in lines[i].words.indices where lines[i].words[j].endMs <= lines[i].words[j].startMs {
                lines[i].words[j].endMs = j + 1 < lines[i].words.count ? lines[i].words[j + 1].startMs : lines[i].endMs
            }
        }
        guard lines.contains(where: \.isSung) else { return nil }
        return Lyrics(lines: lines, timing: lines.contains { $0.words.count > 1 } ? .word : .line)
    }

    /// "01:02.50" or "1:02" in milliseconds.
    static func milliseconds(_ text: Substring) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let minutes = Int(parts[0]), (0..<1000).contains(minutes),
              !parts[1].isEmpty, parts[1].allSatisfy({ $0.isNumber || $0 == "." }),
              let seconds = Double(parts[1]), seconds >= 0, seconds < 60 else { return nil }
        return minutes * 60_000 + Int((seconds * 1000).rounded())
    }

    private static func enhanced(_ text: Substring) -> (words: [LyricWord], text: String, end: Int?) {
        var out = ""
        var words: [LyricWord] = []
        var pending: Int?
        var rest = text
        var sawStamp = false
        func flush(_ piece: Substring) {
            let start = out.utf16.count
            out += piece
            let trimmed = piece.trimmingCharacters(in: .whitespaces)
            if let stamp = pending, !trimmed.isEmpty {
                let lead = piece.prefix { $0 == " " }.utf16.count
                words.append(LyricWord(startMs: stamp, endMs: 0, at: start + lead, length: trimmed.utf16.count))
                pending = nil
            }
        }
        while let open = rest.firstIndex(of: "<"), let close = rest[open...].firstIndex(of: ">"),
              let stamp = milliseconds(rest[rest.index(after: open) ..< close]) {
            flush(rest[..<open])
            // A stamp ends the word before it.
            if !words.isEmpty && words[words.count - 1].endMs == 0 { words[words.count - 1].endMs = stamp }
            pending = stamp
            sawStamp = true
            rest = rest[rest.index(after: close)...]
        }
        flush(rest)
        let lead = out.prefix { $0 == " " }.utf16.count
        for i in words.indices { words[i].at -= lead }
        return (words, out.trimmingCharacters(in: .whitespaces), sawStamp ? pending : nil)
    }

    /// The line playing at `ms`; nil before the first, or without times.
    public func lineIndex(at ms: Int) -> Int? {
        guard timing != .none else { return nil }
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].startMs <= ms { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? low - 1 : nil
    }

    /// How much of a line has been sung, in UTF-16 units of its text.
    /// Without word times a line is either wholly unsung or wholly sung.
    public func sungLength(line: Int, at ms: Int) -> Double {
        guard lines.indices.contains(line), timing != .none else { return 0 }
        let l = lines[line]
        if ms < l.startMs { return 0 }
        if l.words.isEmpty { return Double(l.text.utf16.count) }
        var sung = 0.0
        for word in l.words {
            if ms >= word.endMs {
                sung = Double(word.at + word.length)
            } else if ms >= word.startMs {
                let part = Double(ms - word.startMs) / Double(max(1, word.endMs - word.startMs))
                return Double(word.at) + part * Double(word.length)
            } else {
                break
            }
        }
        return sung
    }

    public var plainText: String { lines.filter { !$0.rest }.map(\.text).joined(separator: "\n") }
}
