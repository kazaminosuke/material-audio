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
    public var hasKnownEnd: Bool
    /// Backing vocal sung over the line (TTML `ttm:role="x-bg"`).
    public var background: String
    public var backgroundWords: [LyricWord]
    /// Duet's other singer (TTML `ttm:agent`), shown from the far side.
    public var alternate: Bool
    /// Nothing is sung: an intro, a break or an outro.
    public var rest: Bool

    public init(startMs: Int = 0, endMs: Int = 0, text: String, words: [LyricWord] = [],
                hasKnownEnd: Bool = false, background: String = "", backgroundWords: [LyricWord] = [],
                alternate: Bool = false, rest: Bool = false) {
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
        self.words = words
        self.hasKnownEnd = hasKnownEnd
        self.background = background
        self.backgroundWords = backgroundWords
        self.alternate = alternate
        self.rest = rest
    }

    private enum CodingKeys: String, CodingKey {
        case startMs, endMs, text, words, hasKnownEnd, background, backgroundWords, alternate, rest
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startMs = try c.decodeIfPresent(Int.self, forKey: .startMs) ?? 0
        endMs = try c.decodeIfPresent(Int.self, forKey: .endMs) ?? 0
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        words = try c.decodeIfPresent([LyricWord].self, forKey: .words) ?? []
        hasKnownEnd = try c.decodeIfPresent(Bool.self, forKey: .hasKnownEnd) ?? false
        background = try c.decodeIfPresent(String.self, forKey: .background) ?? ""
        backgroundWords = try c.decodeIfPresent([LyricWord].self, forKey: .backgroundWords) ?? []
        alternate = try c.decodeIfPresent(Bool.self, forKey: .alternate) ?? false
        rest = try c.decodeIfPresent(Bool.self, forKey: .rest) ?? false
    }

    public var isSung: Bool {
        !rest && text.utf16.contains { Letters.isLetterOrNumber($0) }
    }

    public var hasWordTimings: Bool {
        words.contains { $0.endMs > $0.startMs }
    }

    public var hasBackgroundTimings: Bool {
        backgroundWords.contains { $0.endMs > $0.startMs }
    }
}

public struct Lyrics: Codable, Hashable, Sendable {
    public enum Timing: String, Codable, Sendable { case none, line, word }

    public var lines: [LyricLine]
    public var synchronized: Bool
    public var language: String
    public var provider: String
    public var originalVersion: Bool

    public var timing: Timing {
        guard synchronized else { return .none }
        return lines.contains { $0.words.count > 1 } ? .word : .line
    }

    public init(lines: [LyricLine], synchronized: Bool = false, language: String = "",
                provider: String = "", originalVersion: Bool = false) {
        self.lines = lines
        self.synchronized = synchronized
        self.language = language
        self.provider = provider
        self.originalVersion = originalVersion
    }

    public init(lines: [LyricLine], timing: Timing, language: String = "",
                provider: String = "", originalVersion: Bool = false) {
        self.lines = lines
        self.synchronized = timing != .none
        self.language = language
        self.provider = provider
        self.originalVersion = originalVersion
    }

    private enum CodingKeys: String, CodingKey {
        case lines, synchronized, timing, language, provider, originalVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lines = try c.decodeIfPresent([LyricLine].self, forKey: .lines) ?? []
        if let sync = try c.decodeIfPresent(Bool.self, forKey: .synchronized) {
            synchronized = sync
        } else if let t = try c.decodeIfPresent(Timing.self, forKey: .timing) {
            synchronized = t != .none
        } else {
            synchronized = false
        }
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? ""
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? ""
        originalVersion = try c.decodeIfPresent(Bool.self, forKey: .originalVersion) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(lines, forKey: .lines)
        try c.encode(synchronized, forKey: .synchronized)
        try c.encode(timing, forKey: .timing)
        try c.encode(language, forKey: .language)
        try c.encode(provider, forKey: .provider)
        try c.encode(originalVersion, forKey: .originalVersion)
    }

    /// as many as can be timed
    public static let maxLines = 512
    /// as many as the editor writes
    static let maxReadLines = LyricsEditor.maxLines
    public static let sidecarLimit = 512 * 1024
    static let maxTimeMs = Int(UInt32.max) - 5000
    static let ttmlFileProvider = "TTML file"
    static let lrcFileProvider = "LRC file"
    static let musicFileProvider = "Music file"

    static func boundedTime(_ ms: Int) -> Int {
        min(max(ms, 0), maxTimeMs)
    }

    static func simplified(_ text: String) -> String {
        var out = ""
        var inSpace = false
        for scalar in text.unicodeScalars {
            let isSpace = scalar.utf16.count == 1 && Letters.isSpace(scalar.utf16.first!)
            if isSpace {
                if !out.isEmpty { inSpace = true }
            } else {
                if inSpace { out.append(" "); inSpace = false }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Sort timed lines, fill missing end times, and clamp word timings inside their line.
    static func sortAndFinish(_ lines: inout [LyricLine], durationMs: Int = 0, fallbackDurationMs: Int = 5000) {
        let indexed = lines.enumerated().sorted { a, b in
            if a.element.startMs != b.element.startMs { return a.element.startMs < b.element.startMs }
            return a.offset < b.offset
        }
        lines = indexed.map(\.element)
        for index in lines.indices {
            if !lines[index].hasKnownEnd, let last = lines[index].words.last,
               last.endMs > last.startMs {
                let tailOffset = last.at + last.length
                let utf16 = lines[index].text.utf16
                let tailEmpty: Bool
                if tailOffset >= utf16.count {
                    tailEmpty = true
                } else {
                    let tail = String(decoding: Array(utf16)[tailOffset...], as: UTF16.self)
                    tailEmpty = tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                if tailEmpty {
                    lines[index].endMs = lines[index].endMs > lines[index].startMs
                        ? min(lines[index].endMs, last.endMs) : last.endMs
                    lines[index].hasKnownEnd = lines[index].endMs > lines[index].startMs
                }
            }
            if lines[index].endMs <= lines[index].startMs {
                lines[index].hasKnownEnd = false
                let nextStart = index + 1 < lines.count ? lines[index + 1].startMs : lines[index].startMs
                if nextStart > lines[index].startMs {
                    lines[index].endMs = nextStart
                } else {
                    lines[index].endMs = max(durationMs, lines[index].startMs + fallbackDurationMs)
                }
                for word in lines[index].words {
                    lines[index].endMs = max(lines[index].endMs, word.endMs)
                }
            }
            for j in lines[index].words.indices {
                if lines[index].words[j].endMs <= lines[index].words[j].startMs {
                    let nextWord = j + 1 < lines[index].words.count
                        ? lines[index].words[j + 1].startMs : lines[index].endMs
                    lines[index].words[j].endMs = max(lines[index].words[j].startMs, nextWord)
                }
                lines[index].words[j].startMs = min(max(lines[index].words[j].startMs, lines[index].startMs), lines[index].endMs)
                lines[index].words[j].endMs = min(lines[index].words[j].endMs, lines[index].endMs)
            }
            var bgEnd = lines[index].endMs
            for word in lines[index].backgroundWords { bgEnd = max(bgEnd, word.endMs) }
            for j in lines[index].backgroundWords.indices {
                lines[index].backgroundWords[j].startMs = min(max(lines[index].backgroundWords[j].startMs, lines[index].startMs), bgEnd)
                lines[index].backgroundWords[j].endMs = min(lines[index].backgroundWords[j].endMs, bgEnd)
            }
        }
    }

    static func finish(_ lyrics: inout Lyrics, durationMs: Int = 0, fallbackDurationMs: Int = 5000) {
        if lyrics.synchronized {
            sortAndFinish(&lyrics.lines, durationMs: durationMs, fallbackDurationMs: fallbackDurationMs)
            lyrics.synchronized = lyrics.lines.count == 1
                || (!lyrics.lines.isEmpty && lyrics.lines.first!.startMs != lyrics.lines.last!.startMs)
        }
        if !lyrics.synchronized {
            for i in lyrics.lines.indices {
                lyrics.lines[i].startMs = 0
                lyrics.lines[i].endMs = 0
                lyrics.lines[i].hasKnownEnd = false
                lyrics.lines[i].words.removeAll()
                lyrics.lines[i].backgroundWords.removeAll()
            }
        }
    }

    /// LRC, Enhanced LRC, TTML or plain text. nil when nothing could be sung.
    public static func parse(_ text: String, durationMs: Int = 0) -> Lyrics? {
        let trimmedHead = text.drop { $0.isWhitespace || $0 == "\u{feff}" }
        let head = trimmedHead.prefix(9)
        if head.hasPrefix("<?xml") || head.hasPrefix("<tt") || text.hasPrefix("<!DOCTYPE") {
            return parseTTML(text)
        }
        return parseLRC(text, durationMs: durationMs, requireSung: true)
    }

    /// PC `Lyrics::fromLrc`: parses LRC, Enhanced LRC, or plain text.
    public static func fromLrc(_ text: String, durationMs: Int = 0) -> Lyrics? {
        guard var parsed = parseLRC(text, durationMs: durationMs, requireSung: false) else { return nil }
        parsed.provider = lrcFileProvider
        return parsed
    }

    public static func fromTtml(_ text: String) -> Lyrics? {
        parseTTML(text)
    }

    private static func parseLRC(_ text: String, durationMs: Int, requireSung: Bool) -> Lyrics? {
        var offset = 0
        var timed: [(order: Int, line: LyricLine)] = []
        var plain: [LyricLine] = []
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var cleaned = Substring(raw)
            if cleaned.first == "\u{feff}" { cleaned = cleaned.dropFirst() }
            var rest = Substring(cleaned.trimmingCharacters(in: .whitespaces))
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
                } else if let colon = tag.firstIndex(of: ":"),
                          !tag[..<colon].isEmpty,
                          tag[..<colon].allSatisfy({ $0.isLetter || $0 == "#" }) {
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
            let (words, stripped, finalStamp) = enhanced(rest, start: starts[0])
            for start in starts {
                let shift = starts.count > 1 ? start - starts[0] : 0
                let moved = words.map {
                    LyricWord(startMs: boundedTime($0.startMs + shift),
                              endMs: $0.endMs == 0 ? 0 : boundedTime($0.endMs + shift),
                              at: $0.at, length: $0.length)
                }
                let end = finalStamp.map { boundedTime($0 + shift) } ?? 0
                timed.append((timed.count,
                              LyricLine(startMs: start, endMs: end, text: stripped, words: moved,
                                        hasKnownEnd: end > start, rest: stripped.isEmpty)))
            }
        }
        if timed.isEmpty {
            let lines = Array(plain.prefix(maxReadLines))
            guard !lines.isEmpty else { return nil }
            if requireSung && !lines.contains(where: \.isSung) { return nil }
            return Lyrics(lines: lines, synchronized: false)
        }
        var lines = timed.sorted { ($0.line.startMs, $0.order) < ($1.line.startMs, $1.order) }
            .prefix(maxReadLines).map(\.line)
        // A positive [offset:] brings the lyrics earlier.
        if offset != 0 {
            for i in lines.indices {
                lines[i].startMs = boundedTime(lines[i].startMs - offset)
                if lines[i].endMs > 0 { lines[i].endMs = boundedTime(lines[i].endMs - offset) }
                for j in lines[i].words.indices {
                    lines[i].words[j].startMs = boundedTime(lines[i].words[j].startMs - offset)
                    if lines[i].words[j].endMs > 0 {
                        lines[i].words[j].endMs = boundedTime(lines[i].words[j].endMs - offset)
                    }
                }
            }
        }
        if requireSung && !lines.contains(where: \.isSung) { return nil }
        var lyrics = Lyrics(lines: lines, synchronized: true)
        finish(&lyrics, durationMs: durationMs, fallbackDurationMs: 4000)
        return lyrics
    }

    /// "01:02.50", "01:02:50", or "1:02" in milliseconds.
    static func milliseconds(_ text: Substring) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              let minutes = Int(parts[0]), (0..<10_000).contains(minutes) else { return nil }
        if parts.count == 3 {
            guard !parts[1].isEmpty, parts[1].allSatisfy(\.isNumber),
                  let seconds = Int(parts[1]), (0..<60).contains(seconds),
                  !parts[2].isEmpty, parts[2].count <= 6, parts[2].allSatisfy(\.isNumber) else { return nil }
            let three = String(parts[2].prefix(3))
            guard let frac = Int(three) else { return nil }
            let ms = frac * (three.count == 1 ? 100 : three.count == 2 ? 10 : 1)
            return minutes * 60_000 + seconds * 1000 + ms
        }
        guard !parts[1].isEmpty, parts[1].allSatisfy({ $0.isNumber || $0 == "." }),
              let seconds = Double(parts[1]), seconds >= 0, seconds < 60 else { return nil }
        return minutes * 60_000 + Int((seconds * 1000).rounded())
    }

    private static func enhanced(_ text: Substring, start: Int) -> (words: [LyricWord], text: String, end: Int?) {
        func lead(_ text: some StringProtocol) -> Int {
            text.unicodeScalars.prefix { CharacterSet.whitespaces.contains($0) }.reduce(0) { $0 + UTF16.width($1) }
        }
        var out = ""
        var words: [LyricWord] = []
        var pending: Int?
        var previous = start
        var rest = text
        var sawStamp = false
        func flush(_ piece: Substring) {
            let start = out.utf16.count
            out += piece
            let trimmed = piece.trimmingCharacters(in: .whitespaces)
            if let stamp = pending, !trimmed.isEmpty {
                words.append(LyricWord(startMs: stamp, endMs: 0, at: start + lead(piece), length: trimmed.utf16.count))
                pending = nil
            }
        }
        while let open = rest.firstIndex(of: "<"), let close = rest[open...].firstIndex(of: ">"),
              let written = milliseconds(rest[rest.index(after: open) ..< close]) {
            // never before its line or the word ahead of it
            let stamp = max(previous, written)
            previous = stamp
            flush(rest[..<open])
            if !words.isEmpty && words[words.count - 1].endMs == 0 { words[words.count - 1].endMs = stamp }
            pending = stamp
            sawStamp = true
            rest = rest[rest.index(after: close)...]
        }
        flush(rest)
        let outer = lead(out)
        for i in words.indices { words[i].at -= outer }
        return (words, out.trimmingCharacters(in: .whitespaces), sawStamp ? pending : nil)
    }

    // MARK: JSON / YouTube Music / LRCLIB parsers (matching PC Lyrics.cpp)

    public static func fromJson(_ data: Data) -> Lyrics? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawLines = object["lines"] as? [[String: Any]] else { return nil }
        var lyrics = Lyrics(
            lines: [],
            synchronized: (object["syncType"] as? String) == "lineSynced",
            language: object["language"] as? String ?? "",
            provider: object["provider"] as? String ?? ""
        )
        for row in rawLines {
            let start = boundedTime((row["startTimeMs"] as? NSNumber)?.intValue ?? 0)
            let end = boundedTime((row["endTimeMs"] as? NSNumber)?.intValue ?? 0)
            let words = row["words"] as? String ?? ""
            lyrics.lines.append(LyricLine(startMs: start, endMs: end, text: words, hasKnownEnd: end > 0))
        }
        finish(&lyrics)
        return lyrics
    }

    public static func fromYoutubeMusic(_ data: Data) -> Lyrics? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawLines = object["lines"] as? [[String: Any]], !rawLines.isEmpty else { return nil }
        var lyrics = Lyrics(
            lines: [],
            synchronized: object["timed"] as? Bool ?? false,
            provider: object["source"] as? String ?? ""
        )
        for row in rawLines {
            let start = boundedTime((row["startMs"] as? NSNumber)?.intValue ?? 0)
            let end = boundedTime((row["endMs"] as? NSNumber)?.intValue ?? 0)
            let text = row["text"] as? String ?? ""
            lyrics.lines.append(LyricLine(startMs: start, endMs: end, text: text, hasKnownEnd: end > 0))
        }
        guard lyrics.lines.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return nil
        }
        finish(&lyrics)
        return lyrics
    }

    public static func fromLrclib(_ data: Data, durationMs: Int = 0) -> Lyrics? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let rawProvider = object["provider"] as? String ?? ""
        let providerName = rawProvider.isEmpty ? "LRCLIB" : rawProvider
        let original = object["originalVersion"] as? Bool ?? false
        let syncedText = object["syncedLyrics"] as? String ?? ""
        let isTtml = syncedText.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<")
        let timed = syncedText.isEmpty ? nil : (isTtml ? fromTtml(syncedText) : fromLrc(syncedText, durationMs: durationMs))
        let withinDuration = durationMs <= 0
            || (timed.map { !$0.lines.isEmpty && $0.lines.last!.startMs <= durationMs + 15_000 } ?? false)
        if var found = timed, !original, found.synchronized,
           found.lines.contains(where: { !$0.text.isEmpty }), withinDuration {
            found.provider = providerName
            return found
        }
        let plain = (object["plainLyrics"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if plain.isEmpty {
            if var found = timed, !found.synchronized {
                found.provider = providerName
                found.originalVersion = original
                return found
            }
            return nil
        }
        let lines = plain.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { LyricLine(text: $0.trimmingCharacters(in: .whitespaces)) }
        return Lyrics(lines: lines, synchronized: false, provider: providerName, originalVersion: original)
    }

    // MARK: Credits removal & rest marking (matching PC Lyrics.cpp)

    private static func bare(_ text: String) -> String {
        var out = ""
        for unit in text.precomposedStringWithCompatibilityMapping.utf16 {
            if Letters.isLetterOrNumber(unit), let scalar = Unicode.Scalar(Letters.lowered(unit)) {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static let wrappedRegex = try! NSRegularExpression(pattern: #"^[\s(（\[【「『]+|[\s)）\]】」』]+$"#)
    private static let byRegex = try! NSRegularExpression(
        pattern: #"^(?:(?:lyrics?|words|music|written|composed|produced|arranged|mixed|mastered|recorded|performed|engineered|published|all rights)(?:,|\s|&|and)*)+ by\b"#,
        options: [.caseInsensitive]
    )
    private static let latinCreditRegex = try! NSRegularExpression(
        pattern: #"\b(?:lyrics?|lyricists?|words|music|compos(?:ers?|ed|ition)|writ(?:ers?|ten)|songwriters?|arrang(?:ers?|ed|ements?)|produc(?:ers?|ed|tion)|mix(?:ed|er|ing)?|master(?:ed|ing)?|engineer(?:s|ed)?|record(?:ed|ing)|vocals?|guitars?|bass|drums?|piano|keyboards?|strings|synth(?:esizers?)?|violins?|viola|cello|percussion|chorus|programming|publish(?:ers?|ed)|copyright|isrc|o\.?p|s\.?p|illust(?:rator|ration)?|movie|tuning|label)\b"#,
        options: [.caseInsensitive]
    )
    private static let hanCreditRegex = try! NSRegularExpression(
        pattern: "作[词詞曲]|[词詞]曲|[编編]曲|填[词詞]|制作|製作|[监監][制製]|混音|母[带帶]|[录錄録]音|和[声聲音]|吉他|[贝貝]斯|[键鍵][盘盤]|"
            + "弦[乐樂]|提琴|[钢鋼]琴|ピアノ|ギター|ベース|ドラム|キーボード|ボーカル|コーラス|ミックス|マスタリング|演唱|原唱|翻唱|歌唱|"
            + "[调調][教声]|曲[绘繪]|イラスト|[动動][画畫]|映像|出品|[发發]行|版[权權]|策[划劃]|[统統][筹籌]|企[划劃]|宣[发發]|翻[译譯]|歌[词詞]"
    )
    private static let rightsRegex = try! NSRegularExpression(pattern: "未[经經]|[许許]可|授[权權]|不得|[请請]勿|使用|版[权權]|享有")
    private static let asideRegex = try! NSRegularExpression(pattern: #"[(（\[【].*$|\bfeat\b.*$"#, options: [.caseInsensitive])
    private static let severalRegex = try! NSRegularExpression(pattern: #"[,、，/／&＆;；]|\bfeat\b\.?|\bft\b\.?|\bx\b"#, options: [.caseInsensitive])

    private static func matchesRegex(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(location: 0, length: text.utf16.count)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    private static func stripRegex(_ regex: NSRegularExpression, in text: String) -> String {
        let range = NSRange(location: 0, length: text.utf16.count)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    static func isCredit(_ line: String) -> Bool {
        let text = stripRegex(wrappedRegex, in: line)
        guard !text.isEmpty, text.utf16.count <= 200 else { return false }
        if matchesRegex(byRegex, in: text) { return true }
        let fullRange = NSRange(location: 0, length: text.utf16.count)
        if rightsRegex.numberOfMatches(in: text, options: [], range: fullRange) >= 3 { return true }
        let asciiColon = text.firstIndex(of: ":")
        let wideColon = text.firstIndex(of: "：")
        let colonIndex: String.Index?
        switch (asciiColon, wideColon) {
        case let (a?, b?): colonIndex = min(a, b)
        case let (a?, nil): colonIndex = a
        case let (nil, b?): colonIndex = b
        case (nil, nil): colonIndex = nil
        }
        guard let colonIndex else { return false }
        let prefix = text[..<colonIndex]
        let prefixLen = prefix.utf16.count
        guard prefixLen > 0, prefixLen <= 40 else { return false }
        let role = simplified(String(prefix))
        if role.count == 1, let ch = role.first {
            return "词詞曲歌唄絵鼓".contains(ch)
        }
        return matchesRegex(hanCreditRegex, in: role) || matchesRegex(latinCreditRegex, in: role)
    }

    public mutating func dropCredits(title: String, artists: String) {
        func words(_ index: Int) -> String { lines[index].text.trimmingCharacters(in: .whitespacesAndNewlines) }
        func credit(_ index: Int) -> Bool { let w = words(index); return w.isEmpty || Self.isCredit(w) }
        func between(_ index: Int, _ step: Int) -> Bool {
            let w = words(index)
            guard w.contains(":") || w.contains("：") else { return false }
            var next = index + step
            var left = 3
            while left > 0 && next >= 0 && next < lines.count {
                if Self.isCredit(words(next)) { return true }
                next += step
                left -= 1
            }
            return false
        }
        var first = 0
        if !lines.isEmpty && words(0).contains(" - ") {
            let heading = Self.bare(words(0))
            let nsArtists = artists as NSString
            let fullRange = NSRange(location: 0, length: nsArtists.length)
            var names: [String] = []
            var cursor = 0
            for match in Self.severalRegex.matches(in: artists, options: [], range: fullRange) {
                let piece = nsArtists.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                if !piece.isEmpty { names.append(piece) }
                cursor = match.range.location + match.range.length
            }
            let tail = nsArtists.substring(from: cursor)
            if !tail.isEmpty { names.append(tail) }
            names.append(Self.stripRegex(Self.asideRegex, in: title))
            let named = names.contains { name in
                let plain = Self.bare(Self.stripRegex(Self.asideRegex, in: name))
                return !plain.isEmpty && heading.contains(plain)
            }
            if named || (lines.count > 1 && Self.isCredit(words(1))) { first = 1 }
        }
        while first < lines.count && (credit(first) || (first > 0 && between(first, 1))) { first += 1 }
        var last = lines.count
        while last > first && (credit(last - 1) || (last < lines.count && between(last - 1, -1))) { last -= 1 }
        if first >= last { return }
        lines = Array(lines[first ..< last])
    }

    private static let vowelUnits: Set<UInt16> = Set("aeiouyàáâãäåæèéêëìíîïòóôõöøùúûüаеёиоуыэюя".utf16)

    private static func syllables(_ text: String.UTF16View.SubSequence) -> Double {
        var count = 0.0
        var inWord = false
        var vowel = false
        for unit in text {
            var letter = false
            switch Letters.script(unit) {
            case .han: count += 1.8
            case .hiragana, .katakana, .hangul: count += 1
            default: letter = Letters.isLetterOrNumber(unit)
            }
            let sung = letter && (Letters.isDigit(unit) || vowelUnits.contains(Letters.lowered(unit)))
            if sung && !vowel { count += 1 }
            if letter && !inWord && !sung { count += 0.2 }
            inWord = letter
            vowel = sung
        }
        return max(count, 1.0)
    }

    private static let namedCueRegex = try! NSRegularExpression(
        pattern: #"^[\s\p{P}\p{S}]*(?:instrumental(?:\s+(?:break|bridge|interlude|intro|outro|solo))?|interlude|(?:guitar|piano|bass|drum|sax|violin|synth|keyboard)\s+solo|間奏中?|间奏|前奏|後奏|后奏|尾奏)[\s\p{P}\p{S}]*$"#,
        options: [.caseInsensitive])
    private static let bracketedCueRegex = try! NSRegularExpression(
        pattern: #"^\s*[(（\[【〔*♪♫]\s*(?:intro|outro|music|solo|break|音楽|音乐)\s*[)）\]】〕*♪♫]\s*$"#,
        options: [.caseInsensitive])

    /// A provider's word for a passage without any: "(Instrumental)", "間奏".
    /// What a singer may well sing, such as "music", is one in brackets only.
    static func isInstrumentalCue(_ text: String) -> Bool {
        matchesRegex(namedCueRegex, in: text) || matchesRegex(bracketedCueRegex, in: text)
    }

    /// What makes a line the same one sung again.
    private static func sameLine(_ text: String) -> String { simplified(text).lowercased() }

    /// Exact port of PC `Lyrics::markRests`.
    public mutating func markRests(durationMs: Int) {
        guard synchronized else { return }
        let shortest = 5000
        let longest = 150_000
        let adjoining = 60

        var sung: [LyricLine] = []
        sung.reserveCapacity(lines.count + 4)
        for line in lines {
            if line.rest { continue }
            let silent = line.background.isEmpty
                && (!line.text.utf16.contains { Letters.isLetterOrNumber($0) } || Self.isInstrumentalCue(line.text))
            if !silent {
                sung.append(line)
            } else if !sung.isEmpty && !sung[sung.count - 1].hasKnownEnd && line.startMs > sung[sung.count - 1].startMs {
                sung[sung.count - 1].endMs = line.startMs
                sung[sung.count - 1].hasKnownEnd = true
            }
        }
        lines = sung
        guard !lines.isEmpty else { return }

        // How long a syllable of this song takes, for lines that don't say when
        // they end. A line sung again, as in a chorus, took as long before.
        var paces: [Double] = []
        var takes: [String: Int] = [:]
        for i in 0 ..< (lines.count - 1) {
            let taken = lines[i + 1].startMs - lines[i].startMs
            guard taken > 400, taken < 12_000 else { continue }
            paces.append(Double(taken) / Self.syllables(lines[i].text.utf16[...]))
            let same = Self.sameLine(lines[i].text)
            takes[same] = min(takes[same] ?? taken, taken)
        }
        var pace = 350.0
        if paces.count >= 4 {
            paces.sort()
            pace = min(max(paces[paces.count * 3 / 5], 120.0), 1200.0)
        }

        var marked: [LyricLine] = []
        marked.reserveCapacity(lines.count + 4)
        func appendRest(from: Int, until: Int) {
            guard until - from >= shortest, until - from <= longest else { return }
            marked.append(LyricLine(startMs: from, endMs: until, text: "", hasKnownEnd: true, rest: true))
        }
        appendRest(from: 0, until: lines[0].startMs)
        var sungUntil = 0
        var next = 0
        for index in lines.indices {
            var line = lines[index]
            if index == next {
                next += 1
                while next < lines.count && lines[next].startMs == line.startMs { next += 1 }
            }
            let last = next >= lines.count
            let until = last ? durationMs : lines[next].startMs
            let word = line.hasWordTimings ? line.words.last : nil
            let from = word?.startMs ?? line.startMs
            let utf16 = line.text.utf16
            let tailSlice: String.UTF16View.SubSequence
            if let word, word.at >= 0, word.at <= utf16.count {
                let start = utf16.index(utf16.startIndex, offsetBy: word.at)
                tailSlice = utf16[start...]
            } else {
                tailSlice = utf16[...]
            }
            let guess = if word == nil, let again = takes[Self.sameLine(line.text)] {
                line.startMs + max(again, 1500)
            } else {
                from + min(max(Int(Self.syllables(tailSlice) * pace * 1.25) + 600, 1500), 12_000)
            }
            let told = line.hasKnownEnd && line.endMs > line.startMs
                && !(until > 0 && line.endMs + adjoining >= until && guess < until)
            var end = told ? line.endMs : (until > 0 ? min(guess, max(until, line.startMs)) : guess)
            if until - end >= shortest && !told {
                line.endMs = Self.boundedTime(end)
                line.hasKnownEnd = false
            } else if !told {
                end = max(end, until > 0 && !last ? until : end)
                if !line.hasKnownEnd && durationMs > 0 && line.startMs < durationMs && line.endMs > durationMs {
                    line.endMs = durationMs
                }
            }
            for part in line.backgroundWords { end = max(end, part.endMs) }
            // a line's end that comes before its last word's is the one that errs
            if told, let word, word.endMs < until { end = max(end, word.endMs) }
            sungUntil = max(sungUntil, end)
            marked.append(line)
            if next == index + 1 { appendRest(from: sungUntil, until: until) }
        }
        lines = marked
    }

    // MARK: Playback queries (matching PC Lyrics.cpp)

    /// The line playing at `ms`; nil before the first, or without times.
    /// Coincident entries return the first (lead vocal) as scroll target.
    public func lineIndex(at ms: Int) -> Int? {
        guard synchronized, !lines.isEmpty else { return nil }
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].startMs <= ms { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let targetStart = lines[low - 1].startMs
        var first = low - 1
        while first > 0 && lines[first - 1].startMs == targetStart { first -= 1 }
        return first
    }

    /// The first and last of the lines being sung when `index` is the active line at `ms`.
    public func sungLines(index: Int, at ms: Int) -> ClosedRange<Int>? {
        guard lines.indices.contains(index) else { return nil }
        let start = lines[index].startMs
        var last = index
        while last + 1 < lines.count && lines[last + 1].startMs == start && start <= ms { last += 1 }
        let overlap = 700
        var first = index
        var row = index - 1
        let floorRow = max(0, index - 2)
        while row >= floorRow {
            let line = lines[row]
            if line.rest || !line.hasKnownEnd { break }
            if line.endMs > ms && line.endMs >= start + overlap { first = row }
            row -= 1
        }
        return first ... last
    }

    public func wordIndex(line row: Int, at ms: Int) -> Int? {
        guard lines.indices.contains(row) else { return nil }
        let words = lines[row].words
        guard !words.isEmpty else { return nil }
        var low = 0, high = words.count
        while low < high {
            let mid = (low + high) / 2
            if words[mid].startMs <= ms { low = mid + 1 } else { high = mid }
        }
        guard low > 0, ms < words[low - 1].endMs else { return nil }
        return low - 1
    }

    public func nextChange(index: Int, at ms: Int) -> Int? {
        guard synchronized, !lines.isEmpty else { return nil }
        var next: Int?
        func consider(_ at: Int) {
            if at > ms && (next == nil || at < next!) { next = at }
        }
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].startMs <= ms { low = mid + 1 } else { high = mid }
        }
        if low < lines.count { consider(lines[low].startMs) }
        guard lines.indices.contains(index) else { return next }
        let start = lines[index].startMs
        let overlap = 700
        var row = index - 1
        let floorRow = max(0, index - 2)
        while row >= floorRow {
            let line = lines[row]
            if line.rest || !line.hasKnownEnd { break }
            if line.endMs >= start + overlap { consider(line.endMs) }
            row -= 1
        }
        let words = lines[index].words
        var wLow = 0, wHigh = words.count
        while wLow < wHigh {
            let mid = (wLow + wHigh) / 2
            if words[mid].startMs <= ms { wLow = mid + 1 } else { wHigh = mid }
        }
        if wLow > 0 { consider(words[wLow - 1].endMs) }
        if wLow < words.count { consider(words[wLow].startMs) }
        return next
    }

    /// How much of a line has been sung, in UTF-16 units of its text.
    public func sungLength(line: Int, at ms: Int) -> Double {
        guard lines.indices.contains(line), synchronized else { return 0 }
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

    /// Language of lyrics by their letters: "ja", "en", "ko", "ru", "zh", etc., or "".
    /// Exact port of PC `LyricsTools::languageOf`.
    public static func languageOf(_ lines: [String]) -> String {
        var kana = 0, hangul = 0, han = 0, cyrillic = 0, latin = 0
        for line in lines {
            for unit in line.utf16 {
                switch Letters.script(unit) {
                case .hiragana, .katakana: kana += 1
                case .hangul: hangul += 1
                case .han: han += 1
                case .cyrillic: cyrillic += 1
                case .latin: latin += 1
                default: break
                }
            }
        }
        let most = max(kana + han, max(hangul, max(cyrillic, latin)))
        if most == 0 { return "" }
        if kana > 0 && (kana + han) * 6 >= latin { return "ja" }
        if hangul > 0 && hangul * 6 >= latin { return "ko" }
        if cyrillic == most { return "ru" }
        if han == most { return "zh" }

        let small: [(String, Set<String>)] = [
            ("en", ["the", "you", "and", "i", "my", "is", "it", "i'm", "that", "of"]),
            ("de", ["ich", "und", "nicht", "du", "der", "das", "ist", "mir", "wir", "ein"]),
            ("es", ["que", "el", "yo", "y", "en", "mi", "los", "por", "con", "tu"]),
            ("fr", ["je", "et", "les", "pas", "le", "dans", "tu", "est", "mon", "des"]),
            ("it", ["che", "non", "di", "il", "mi", "per", "sono", "un", "è", "io"]),
            ("pt", ["que", "eu", "não", "você", "o", "de", "meu", "um", "pra", "com"]),
            ("id", ["aku", "yang", "kau", "dan", "di", "tak", "ini", "ku", "cinta", "untuk"]),
        ]
        var found = [Int](repeating: 0, count: small.count)
        var words = 0
        for line in lines {
            let lowered = line.lowercased().replacingOccurrences(of: "’", with: "'")
            for word in lowered.split(separator: " ", omittingEmptySubsequences: true) {
                words += 1
                let w = String(word)
                for i in small.indices where small[i].1.contains(w) { found[i] += 1 }
            }
        }
        var best = ""
        var hits = 0
        for i in small.indices where found[i] > hits {
            hits = found[i]
            best = small[i].0
        }
        return hits * 12 >= words ? best : ""
    }
}
