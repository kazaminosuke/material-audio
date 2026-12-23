// SPDX-License-Identifier: GPL-3.0-or-later
// Query parsing and folded text matching (src/library/SongQuery.cpp).
import Foundation

public enum TextMatch {
    /// Text in the form it is compared in: compatibility forms joined (full- and half-width),
    /// case folded, katakana read as hiragana, combining accents stripped (kana voicing marks stay),
    /// quotes/dashes/wave-dash unified, and whitespace collapsed.
    public static func folded(_ text: String) -> String {
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            return collapseWhitespace(text.lowercased())
        }
        let decomposed = text.decomposedStringWithCompatibilityMapping.lowercased()
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(decomposed.unicodeScalars.count)
        for scalar in decomposed.unicodeScalars {
            let v = scalar.value
            // Combining diacritical marks of Latin, Greek, Cyrillic; kana voicing marks (U+3099/U+309A) stay.
            if v >= 0x0300 && v <= 0x036F { continue }
            if v >= 0x30A1 && v <= 0x30F6, let hira = Unicode.Scalar(v - 0x60) {
                scalars.append(hira)
            } else if (v == 0x30FD || v == 0x30FE), let hira = Unicode.Scalar(v - 0x60) {
                scalars.append(hira)
            } else if v == 0x2018 || v == 0x2019 || v == 0x02BC {
                scalars.append("'")
            } else if v == 0x201C || v == 0x201D {
                scalars.append("\"")
            } else if (v >= 0x2010 && v <= 0x2015) || v == 0x2212 {
                scalars.append("-")
            } else if v == 0x301C {
                scalars.append("~")
            } else {
                scalars.append(scalar)
            }
        }
        return collapseWhitespace(String(scalars).precomposedStringWithCanonicalMapping)
    }

    static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func stripPunctuation(_ text: String) -> String {
        let stripped = String(text.unicodeScalars.filter { !CharacterSet.punctuationCharacters.contains($0) })
        return collapseWhitespace(stripped)
    }

    public final class FoldCache {
        private struct FieldText {
            var literal: String
            var withoutPunctuation: String
        }
        private var cache: [String: FieldText] = [:]

        public init() {}

        public func contains(_ text: String, foldedTerm: String) -> Bool {
            if let existing = cache[text] {
                return existing.literal.contains(foldedTerm)
                    || (!existing.withoutPunctuation.isEmpty && existing.withoutPunctuation.contains(foldedTerm))
            }
            if cache.count > 100_000 { cache.removeAll(keepingCapacity: true) }
            let literal = TextMatch.folded(text)
            let hasPunct = literal.unicodeScalars.contains { CharacterSet.punctuationCharacters.contains($0) }
            let without = hasPunct ? TextMatch.stripPunctuation(literal) : ""
            cache[text] = FieldText(literal: literal, withoutPunctuation: without)
            return literal.contains(foldedTerm) || (!without.isEmpty && without.contains(foldedTerm))
        }

        public func clear() { cache.removeAll() }
    }
}

/// Filter query syntax matching PC `SongQuery`:
/// - `word`, `"two words"`, `-word`
/// - `title:word` (`t:`), `artist:` (`a:`), `album:` (`al:`)
/// - `time>3:00`, `length<=180`, `duration:3:05`
public struct SongQuery: Sendable {
    private struct Term: Sendable {
        enum Field: Sendable { case any, title, artist, album, time }
        var field: Field = .any
        var text: String = ""
        var negated = false
        /// -1 shorter, 1 longer, 0 exact second
        var compare = 0
        var inclusive = false
        var ms = 0
    }

    private var terms: [Term] = []

    public var isEmpty: Bool { terms.isEmpty }

    public init(_ text: String = "") {
        let normalized = text.precomposedStringWithCompatibilityMapping
        for raw in Self.splitWords(normalized) {
            var word = raw
            var term = Term()
            if word.count > 1 && word.hasPrefix("-") {
                term.negated = true
                word.removeFirst()
            }
            if let timeTerm = Self.parseTimeTerm(word, negated: term.negated) {
                terms.append(timeTerm)
                continue
            }
            if let colon = word.firstIndex(of: ":"),
               colon > word.startIndex,
               word.index(after: colon) < word.endIndex {
                let key = word[..<colon].lowercased()
                let field: Term.Field
                switch key {
                case "title", "t": field = .title
                case "artist", "a": field = .artist
                case "album", "al": field = .album
                default: field = .any
                }
                if field != .any {
                    term.field = field
                    word = String(word[word.index(after: colon)...])
                }
            }
            term.text = TextMatch.folded(word)
            if !term.text.isEmpty { terms.append(term) }
        }
    }

    public func matches(_ track: Track, cache: TextMatch.FoldCache = TextMatch.FoldCache()) -> Bool {
        terms.allSatisfy { Self.termMatches($0, track: track, cache: cache) != $0.negated }
    }

    public func matchesAny(_ fields: [String], cache: TextMatch.FoldCache = TextMatch.FoldCache()) -> Bool {
        terms.allSatisfy { term in
            if term.field != .any { return term.negated }
            let found = fields.contains { cache.contains($0, foldedTerm: term.text) }
            return found != term.negated
        }
    }

    private static func termMatches(_ term: Term, track: Track, cache: TextMatch.FoldCache) -> Bool {
        switch term.field {
        case .title: return cache.contains(track.title, foldedTerm: term.text)
        case .artist: return cache.contains(track.artist, foldedTerm: term.text)
        case .album: return cache.contains(track.album, foldedTerm: term.text)
        case .time:
            guard track.durationMs > 0 else { return false }
            let seconds = track.durationMs / 1000
            let wanted = term.ms / 1000
            if term.compare == 0 { return seconds == wanted }
            if seconds == wanted { return term.inclusive }
            return term.compare < 0 ? seconds < wanted : seconds > wanted
        case .any:
            return cache.contains(track.title, foldedTerm: term.text)
                || cache.contains(track.artist, foldedTerm: term.text)
                || cache.contains(track.album, foldedTerm: term.text)
        }
    }

    private static func splitWords(_ text: String) -> [String] {
        var out: [String] = []
        var word = ""
        var quoted = false
        for char in text {
            if char == "\"" || char == "\u{201C}" || char == "\u{201D}" || char == "\u{FF02}" {
                quoted.toggle()
                continue
            }
            if !quoted && char.isWhitespace {
                if !word.isEmpty { out.append(word); word.removeAll(keepingCapacity: true) }
                continue
            }
            word.append(char)
        }
        if !word.isEmpty { out.append(word) }
        return out
    }

    private static func parseTimeTerm(_ word: String, negated: Bool) -> Term? {
        let lower = word.lowercased()
        let prefixes = ["duration", "length", "time"]
        guard let prefix = prefixes.first(where: { lower.hasPrefix($0) }) else { return nil }
        var rest = word.dropFirst(prefix.count)
        let hadColon = rest.hasPrefix(":")
        if hadColon { rest = rest.dropFirst() }
        var op = ""
        for candidate in ["<=", ">=", "<", ">", "="] where rest.hasPrefix(candidate) {
            op = candidate
            rest = rest.dropFirst(candidate.count)
            break
        }
        guard hadColon || !op.isEmpty, let ms = parseDuration(String(rest)) else { return nil }
        return Term(field: .time, text: "", negated: negated,
                    compare: op.hasPrefix("<") ? -1 : op.hasPrefix(">") ? 1 : 0,
                    inclusive: op.hasSuffix("="), ms: ms)
    }

    private static func parseDuration(_ text: String) -> Int? {
        guard !text.isEmpty else { return nil }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var seconds = 0
        for (index, part) in parts.enumerated() {
            let maxLen = index == parts.count - 1 ? 5 : (index == 0 && parts.count == 3 ? 2 : 3)
            guard !part.isEmpty, part.count <= maxLen,
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(part) else { return nil }
            seconds = seconds * 60 + value
        }
        return seconds * 1000
    }
}
