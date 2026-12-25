// SPDX-License-Identifier: GPL-3.0-or-later
// TTML lyrics parsing and serialization matching PC `Lyrics::fromTtml` / `Lyrics::toTtml`.
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

private struct TTMLRates {
    var frames: Double = 30
    var nominalFrames: Double = 30
    var subFrames: Double = 1
    var ticks: Double = 1
}

private struct TTMLFrame {
    var localName: String
    var start: Int = 0
    var end: Int?
    var offset: Int = 0
    var childTimings: Int = 0
    var hasBegin = false
    var hasOwnTiming = false
    var hasOwnEnd = false
    var hasInheritedTiming = false
    var preserveSpace = false
    var background = false
    var aside = false
    var agent = ""
}

private final class TTMLReader: NSObject, XMLParserDelegate {
    private static let ttmlNs = "http://www.w3.org/ns/ttml"
    private static let ttmlMetadataNs = "http://www.w3.org/ns/ttml#metadata"
    private static let ttmlParameterNs = "http://www.w3.org/ns/ttml#parameter"
    private static let swiftifyNs = "urn:swiftify:lyrics"
    private static let xmlNs = "http://www.w3.org/XML/1998/namespace"

    var lines: [LyricLine] = []
    var provider = Lyrics.ttmlFileProvider
    var anyTimedLine = false
    var failed = false

    private var stack: [TTMLFrame] = []
    private var namespaces: [[String: String]] = []
    private var line: LyricLine?
    private var rates = TTMLRates()
    private var sawRoot = false
    private var apple = false
    private var declaredUntimed = false
    private var leadAgent = ""
    private var groupAgents: Set<String> = []
    private var lineAgent = ""

    private func local(_ qname: String) -> String {
        if let colon = qname.firstIndex(of: ":") {
            return String(qname[qname.index(after: colon)...])
        }
        return qname
    }

    private func prefix(of qname: String) -> String? {
        guard let colon = qname.firstIndex(of: ":") else { return nil }
        return String(qname[..<colon])
    }

    private func resolveNamespace(prefix: String?) -> String {
        if prefix == "xml" { return Self.xmlNs }
        let key = prefix ?? ""
        for scope in namespaces.reversed() {
            if let uri = scope[key] { return uri }
        }
        return ""
    }

    private func attrValue(_ attributes: [String: String], ns: String?, name: String) -> String? {
        for (key, value) in attributes {
            let localKey = local(key)
            guard localKey == name else { continue }
            if let ns {
                if let p = prefix(of: key), resolveNamespace(prefix: p) == ns {
                    return value
                }
            } else if prefix(of: key) == nil {
                return value
            }
        }
        return nil
    }

    private func parseRates(_ attributes: [String: String]) -> TTMLRates? {
        let timeBase = attrValue(attributes, ns: Self.ttmlParameterNs, name: "timeBase") ?? ""
        if !timeBase.isEmpty && timeBase != "media" { return nil }
        func positiveRate(_ raw: String?, _ fallback: Double) -> Double {
            guard let raw, !raw.isEmpty else { return fallback }
            guard let parsed = UInt(raw) else { return 0 }
            return Double(parsed)
        }
        let frameRateStr = attrValue(attributes, ns: Self.ttmlParameterNs, name: "frameRate")
        var r = TTMLRates()
        r.nominalFrames = positiveRate(frameRateStr, r.nominalFrames)
        r.frames = r.nominalFrames
        r.subFrames = positiveRate(attrValue(attributes, ns: Self.ttmlParameterNs, name: "subFrameRate"), r.subFrames)
        if let mult = attrValue(attributes, ns: Self.ttmlParameterNs, name: "frameRateMultiplier")?
            .trimmingCharacters(in: .whitespacesAndNewlines), !mult.isEmpty {
            let parts = mult.split(whereSeparator: \.isWhitespace)
            guard parts.count == 2, let num = UInt(parts[0]), let den = UInt(parts[1]), num > 0, den > 0 else {
                return nil
            }
            r.frames *= Double(num) / Double(den)
        }
        let defaultTicks = (frameRateStr?.isEmpty ?? true) ? r.ticks : r.frames * r.subFrames
        r.ticks = positiveRate(attrValue(attributes, ns: Self.ttmlParameterNs, name: "tickRate"), defaultTicks)
        guard r.frames > 0, r.subFrames > 0, r.ticks > 0 else { return nil }
        return r
    }

    static func parseTime(_ raw: String, rates: TTMLRates) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Frame clock: HH:MM:SS:FF(.sub)
        let colonParts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        var ms: Double?
        if colonParts.count == 4 {
            let fParts = colonParts[3].split(separator: ".", omittingEmptySubsequences: false)
            if (1 ... 2).contains(fParts.count),
               let h = UInt(colonParts[0]), colonParts[0].count <= 4,
               let m = UInt(colonParts[1]), colonParts[1].count == 2, m < 60,
               let s = UInt(colonParts[2]), colonParts[2].count == 2, s < 60,
               let frames = Double(fParts[0]), frames >= 0, frames < rates.nominalFrames {
                let subFrames = fParts.count == 2 ? (Double(fParts[1]) ?? -1) : 0
                if subFrames >= 0, subFrames < rates.subFrames {
                    ms = Double(h) * 3_600_000 + Double(m) * 60_000
                        + (Double(s) + (frames + subFrames / rates.subFrames) / rates.frames) * 1000
                }
            }
        } else if colonParts.count == 2 || colonParts.count == 3 {
            // Clock: (HH:)MM:SS(.frac)
            let hStr = colonParts.count == 3 ? colonParts[0] : ""
            let mStr = colonParts.count == 3 ? colonParts[1] : colonParts[0]
            let sStr = colonParts.last!
            let sParts = sStr.split(separator: ".", omittingEmptySubsequences: false)
            if (1 ... 2).contains(sParts.count),
               (hStr.isEmpty || (UInt(hStr) != nil && hStr.count <= 4)),
               let m = UInt(mStr), mStr.count <= 2, (hStr.isEmpty || m < 60),
               let s = UInt(sParts[0]), sParts[0].count <= 2, s < 60,
               (sParts.count == 1 || (!sParts[1].isEmpty && sParts[1].allSatisfy(\.isNumber))) {
                let h = hStr.isEmpty ? 0 : (UInt(hStr) ?? 0)
                let frac = sParts.count == 2 ? (Double("0." + sParts[1]) ?? 0) : 0
                ms = Double(h) * 3_600_000 + Double(m) * 60_000 + (Double(s) + frac) * 1000
            }
        } else {
            // Offset: <number>(ms|s|m|h|f|t)?
            let unit: String
            let numPart: Substring
            if trimmed.hasSuffix("ms") {
                unit = "ms"; numPart = trimmed.dropLast(2)
            } else if let last = trimmed.last, "smhft".contains(last) {
                unit = String(last); numPart = trimmed.dropLast()
            } else {
                unit = "s"; numPart = trimmed[...]
            }
            if !numPart.isEmpty, numPart.allSatisfy({ $0.isNumber || $0 == "." }),
               let value = Double(numPart), value >= 0, value.isFinite {
                let scale: Double
                switch unit {
                case "ms": scale = 1
                case "m": scale = 60_000
                case "h": scale = 3_600_000
                case "f": scale = 1000 / rates.frames
                case "t": scale = 1000 / rates.ticks
                default: scale = 1000
                }
                ms = value * scale
            }
        }
        guard let ms, ms.isFinite, ms >= 0, ms <= Double(Lyrics.maxTimeMs) else { return nil }
        return Int(ms.rounded())
    }

    private func trimCued(_ text: inout String, _ words: inout [LyricWord], dropParentheses: Bool) {
        let units = Array(text.utf16)
        var start = 0
        var end = units.count
        while start < end && Letters.isSpace(units[start]) { start += 1 }
        while end > start && Letters.isSpace(units[end - 1]) { end -= 1 }
        if dropParentheses && end - start >= 2
            && units[start] == 0x28 && units[end - 1] == 0x29
            && !units[(start + 1) ..< (end - 1)].contains(0x28)
            && !units[(start + 1) ..< (end - 1)].contains(0x29) {
            start += 1
            end -= 1
            while start < end && Letters.isSpace(units[start]) { start += 1 }
            while end > start && Letters.isSpace(units[end - 1]) { end -= 1 }
        }
        var kept: [LyricWord] = []
        kept.reserveCapacity(words.count)
        for var w in words {
            let s = max(w.at, start)
            let e = min(w.at + w.length, end)
            if e <= s { continue }
            w.at = s - start
            w.length = e - s
            kept.append(w)
        }
        text = String(decoding: units[start ..< end], as: UTF16.self)
        words = kept
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String]) {
        guard !failed else { return parser.abortParsing() }
        var scope: [String: String] = [:]
        for (key, value) in attributes {
            if key == "xmlns" {
                scope[""] = value
            } else if key.hasPrefix("xmlns:") {
                scope[String(key.dropFirst(6))] = value
            }
        }
        namespaces.append(scope)

        let name = local(elementName)
        let elemNs = resolveNamespace(prefix: prefix(of: elementName))
        if !sawRoot {
            guard name == "tt", elemNs.isEmpty || elemNs == Self.ttmlNs else {
                failed = true
                return parser.abortParsing()
            }
            sawRoot = true
            if let from = attrValue(attributes, ns: Self.swiftifyNs, name: "provider")?
                .trimmingCharacters(in: .whitespacesAndNewlines), !from.isEmpty {
                provider = String(from.prefix(80))
            }
            for (_, uri) in scope {
                if uri.hasPrefix("http://music.apple.com/lyric-ttml-internal") || uri.hasPrefix("http://lrc.red") {
                    apple = true
                }
            }
            for (key, value) in attributes where local(key) == "timing" {
                if value.caseInsensitiveCompare("none") == .orderedSame {
                    declaredUntimed = true
                }
            }
            if let parsedRates = parseRates(attributes) {
                rates = parsedRates
            } else if !declaredUntimed {
                failed = true
                return parser.abortParsing()
            }
        }

        let timed = !declaredUntimed && (name == "body" || name == "div" || name == "p" || name == "span")
        if stack.count >= 64 || (timed && attributes["timeContainer"] == "seq") {
            failed = true
            return parser.abortParsing()
        }

        let beginStr = timed ? (attributes["begin"] ?? "") : ""
        let endStr = timed ? (attributes["end"] ?? "") : ""
        let durStr = timed ? (attributes["dur"] ?? "") : ""
        let parentStart = stack.last?.start ?? 0
        let parentEnd = stack.last?.end

        let beginMs: Int? = beginStr.isEmpty ? 0 : Self.parseTime(beginStr, rates: rates)
        let endMs: Int? = endStr.isEmpty ? nil : Self.parseTime(endStr, rates: rates)
        let durMs: Int? = durStr.isEmpty ? nil : Self.parseTime(durStr, rates: rates)
        if beginMs == nil || (!endStr.isEmpty && endMs == nil) || (!durStr.isEmpty && durMs == nil) {
            failed = true
            return parser.abortParsing()
        }

        let base = apple ? 0 : parentStart
        var frame = TTMLFrame(localName: name)
        frame.start = beginStr.isEmpty ? parentStart : base + beginMs!
        frame.end = parentEnd
        frame.hasBegin = !beginStr.isEmpty
        frame.hasOwnEnd = endMs != nil || durMs != nil
        frame.hasOwnTiming = frame.hasBegin || frame.hasOwnEnd
        frame.hasInheritedTiming = (stack.last?.hasOwnTiming ?? false) || (stack.last?.hasInheritedTiming ?? false)
        let space = attrValue(attributes, ns: Self.xmlNs, name: "space") ?? ""
        frame.preserveSpace = space == "preserve" || (space.isEmpty && (stack.last?.preserveSpace ?? false))

        let role = name == "span"
            ? (attrValue(attributes, ns: Self.ttmlMetadataNs, name: "role") ?? attributes["role"] ?? "")
            : ""
        frame.background = (stack.last?.background ?? false) || role == "x-bg"
        frame.aside = (stack.last?.aside ?? false) || role == "x-translation" || role == "x-roman"
            || (role.hasPrefix("x-") && role != "x-bg")

        let agent = (attrValue(attributes, ns: Self.ttmlMetadataNs, name: "agent") ?? attributes["agent"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        frame.agent = !agent.isEmpty ? agent : (stack.last?.agent ?? "")
        if name == "agent" && elemNs == Self.ttmlMetadataNs {
            let id = (attrValue(attributes, ns: Self.xmlNs, name: "id") ?? attributes["id"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !id.isEmpty {
                if attributes["type"] == "group" {
                    groupAgents.insert(id)
                } else if leadAgent.isEmpty {
                    leadAgent = id
                }
            }
        }

        if let endMs {
            let candidate = base + endMs
            frame.end = frame.end.map { min($0, candidate) } ?? candidate
        }
        if let durMs {
            let candidate = frame.start + durMs
            frame.end = frame.end.map { min($0, candidate) } ?? candidate
        }
        if frame.start > Lyrics.maxTimeMs || (frame.end.map { $0 > Lyrics.maxTimeMs } ?? false) {
            failed = true
            return parser.abortParsing()
        }

        if name == "p" {
            if line != nil {
                failed = true
                return parser.abortParsing()
            }
            line = LyricLine(startMs: frame.start, endMs: frame.end ?? 0, text: "", hasKnownEnd: frame.hasOwnEnd)
            lineAgent = frame.agent
            if leadAgent.isEmpty && !lineAgent.isEmpty && !groupAgents.contains(lineAgent) {
                leadAgent = lineAgent
            }
        } else if let current = line, name == "span" {
            frame.offset = frame.background ? current.background.utf16.count : current.text.utf16.count
            frame.childTimings = frame.background ? current.backgroundWords.count : current.words.count
        } else if line != nil && name == "br" {
            if frame.background {
                if line!.background.hasSuffix(" ") { line!.background.removeLast() }
                line!.background += "\n"
            } else {
                if line!.text.hasSuffix(" ") { line!.text.removeLast() }
                line!.text += "\n"
            }
        }
        stack.append(frame)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard line != nil, let top = stack.last, !top.aside else { return }
        func appendText(_ target: inout String) {
            if top.preserveSpace {
                target += string
            } else {
                for ch in string {
                    if ch == " " || ch == "\n" || ch == "\r" || ch == "\t" {
                        if !target.isEmpty && !target.hasSuffix(" ") && !target.hasSuffix("\n") {
                            target.append(" ")
                        }
                    } else {
                        target.append(ch)
                    }
                }
            }
        }
        if top.background { appendText(&line!.background) } else { appendText(&line!.text) }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        if !namespaces.isEmpty { namespaces.removeLast() }
        guard let frame = stack.popLast() else { return }
        if line != nil && frame.localName == "span" && frame.hasOwnTiming {
            let currentCount = frame.background ? line!.backgroundWords.count : line!.words.count
            if frame.childTimings == currentCount {
                let targetText = frame.background ? line!.background : line!.text
                let units = Array(targetText.utf16)
                if frame.offset <= units.count {
                    var start = frame.offset
                    var end = units.count
                    while start < end && Letters.isSpace(units[start]) { start += 1 }
                    while end > start && Letters.isSpace(units[end - 1]) { end -= 1 }
                    let lastStart = (frame.background ? line!.backgroundWords.last?.startMs : line!.words.last?.startMs)
                    if end > start && frame.start >= line!.startMs
                        && (frame.end == nil || frame.end! >= frame.start)
                        && (lastStart == nil || frame.start >= lastStart!) {
                        let wordEnd = (frame.hasOwnEnd && frame.end != nil) ? frame.end! : 0
                        let word = LyricWord(startMs: frame.start, endMs: wordEnd, at: start, length: end - start)
                        if frame.background { line!.backgroundWords.append(word) } else { line!.words.append(word) }
                    }
                }
            }
        } else if frame.localName == "p", var finished = line {
            line = nil
            let timedLine = frame.hasOwnTiming || frame.hasInheritedTiming
                || !finished.words.isEmpty || !finished.backgroundWords.isEmpty
            if let end = frame.end, end < frame.start { return }
            trimCued(&finished.text, &finished.words, dropParentheses: false)
            trimCued(&finished.background, &finished.backgroundWords, dropParentheses: true)
            if finished.text.isEmpty {
                finished.text = finished.background
                finished.words = finished.backgroundWords
                finished.background = ""
                finished.backgroundWords = []
            }
            if finished.text.isEmpty && !timedLine { return }
            if !frame.hasBegin, let firstWord = finished.words.first {
                finished.startMs = firstWord.startMs
            }
            finished.alternate = !lineAgent.isEmpty && lineAgent != leadAgent && !groupAgents.contains(lineAgent)
            anyTimedLine = anyTimedLine || timedLine
            if lines.count < Lyrics.maxReadLines {
                lines.append(finished)
            }
        }
    }
}

extension Lyrics {
    static func parseTTML(_ text: String) -> Lyrics? {
        guard !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY") else { return nil }
        let parser = XMLParser(data: Data(text.utf8))
        parser.shouldResolveExternalEntities = false
        let reader = TTMLReader()
        parser.delegate = reader
        guard parser.parse(), !reader.failed else { return nil }
        guard reader.lines.contains(where: { !$0.text.isEmpty }) else { return nil }
        var lyrics = Lyrics(lines: reader.lines, synchronized: reader.anyTimedLine, provider: reader.provider)
        finish(&lyrics, fallbackDurationMs: 5000)
        return lyrics
    }

    private static func xmlEscape(_ text: String) -> String {
        var out = ""
        // by scalars: a mark behind one of these makes another character of it
        for ch in text.unicodeScalars {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default: out.unicodeScalars.append(ch)
            }
        }
        return out
    }

    /// Serializes lyrics as TTML matching PC `Lyrics::toTtml()`.
    public func toTtml() -> Data? {
        func stamp(_ ms: Int) -> String { "\(max(0, ms))ms" }
        let duet = lines.contains { $0.alternate }
        let backing = lines.contains { !$0.background.isEmpty }
        let hasCustomProvider = !provider.isEmpty
            && provider != Self.ttmlFileProvider
            && provider != Self.lrcFileProvider
            && provider != Self.musicFileProvider

        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
        xml += "<tt xmlns=\"http://www.w3.org/ns/ttml\""
        if duet || backing { xml += " xmlns:ttm=\"http://www.w3.org/ns/ttml#metadata\"" }
        xml += " xml:space=\"preserve\""
        if hasCustomProvider {
            xml += " xmlns:sw=\"urn:swiftify:lyrics\" sw:provider=\"\(Self.xmlEscape(provider))\""
        }
        xml += ">"
        if duet {
            xml += "<head><metadata>"
            xml += "<ttm:agent type=\"person\" xml:id=\"v1\"/>"
            xml += "<ttm:agent type=\"person\" xml:id=\"v2\"/>"
            xml += "</metadata></head>"
        }
        xml += "<body><div>"

        func appendCued(_ text: String, _ timings: [LyricWord], lineStart: Int) {
            let units = Array(text.utf16)
            var position = 0
            for word in timings {
                let from = min(max(word.at, position), units.count)
                let to = min(max(from, word.at + word.length), units.count)
                if from > position {
                    xml += Self.xmlEscape(String(decoding: units[position ..< from], as: UTF16.self))
                }
                xml += "<span begin=\"\(stamp(word.startMs - lineStart))\""
                if word.endMs > word.startMs {
                    xml += " end=\"\(stamp(word.endMs - lineStart))\""
                }
                xml += ">"
                xml += Self.xmlEscape(String(decoding: units[from ..< to], as: UTF16.self))
                xml += "</span>"
                position = to
            }
            if position < units.count {
                xml += Self.xmlEscape(String(decoding: units[position...], as: UTF16.self))
            }
        }

        for line in lines where !line.rest {
            xml += "<p"
            if synchronized {
                xml += " begin=\"\(stamp(line.startMs))\""
                if line.hasKnownEnd { xml += " end=\"\(stamp(line.endMs))\"" }
            }
            if duet {
                xml += " ttm:agent=\"\(line.alternate ? "v2" : "v1")\""
            }
            xml += ">"
            appendCued(line.text, synchronized ? line.words : [], lineStart: line.startMs)
            if !line.background.isEmpty {
                xml += " <span ttm:role=\"x-bg\">"
                appendCued(line.background, synchronized ? line.backgroundWords : [], lineStart: line.startMs)
                xml += "</span>"
            }
            xml += "</p>"
        }
        xml += "</div></body></tt>"
        let data = Data(xml.utf8)
        return data.count <= Self.sidecarLimit ? data : nil
    }
}
