// SPDX-License-Identifier: GPL-3.0-or-later
// TTML lyrics, which some sources answer with for word-by-word times.
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

private final class TTMLReader: NSObject, XMLParserDelegate {
    var lines: [LyricLine] = []
    private var line: LyricLine?
    private var word: (start: Int, end: Int, from: Int)?
    /// elements inside a line whose text is not sung: translations and the like
    private var skipped = 0
    private var depth = 0

    static func milliseconds(_ text: String?) -> Int? {
        guard var text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        let scale = text.hasSuffix("ms") ? 1.0 : 1000
        if scale == 1 { text.removeLast(2) } else if text.hasSuffix("s") { text.removeLast() }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var seconds = 0.0
        for part in parts {
            guard let value = Double(part), value >= 0, value.isFinite else { return nil }
            seconds = seconds * 60 + value
        }
        // beyond that it is no song, and might not fit an Int
        return seconds * scale < 100 * 3_600_000 ? Int((seconds * scale).rounded()) : nil
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) {
        depth += 1
        guard depth < 64, lines.count < Lyrics.maxLines else { return parser.abortParsing() }
        let name = name.split(separator: ":").last.map(String.init) ?? name
        let begin = Self.milliseconds(attributes["begin"])
        let end = Self.milliseconds(attributes["end"])
        if name == "p" {
            line = LyricLine(startMs: begin ?? 0, endMs: end ?? 0, text: "")
        } else if line != nil && name == "span" {
            let role = attributes["ttm:role"] ?? attributes["role"] ?? ""
            if skipped > 0 || role.hasPrefix("x-") {
                skipped += 1
            } else if let begin, let end {
                word = (begin, end, line!.text.utf16.count)
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard line != nil, skipped == 0 else { return }
        // Line breaks between elements are layout, not words.
        line!.text += string.replacingOccurrences(of: "\n", with: "")
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        depth -= 1
        let name = name.split(separator: ":").last.map(String.init) ?? name
        if name == "span" {
            if skipped > 0 {
                skipped -= 1
            } else if let open = word, line != nil {
                let length = line!.text.utf16.count - open.from
                if length > 0 {
                    line!.words.append(LyricWord(startMs: open.start, endMs: open.end, at: open.from, length: length))
                }
                word = nil
            }
        } else if name == "p", var finished = line {
            line = nil
            // Trim, keeping each word's place in the text.
            let lead = finished.text.prefix { $0 == " " || $0 == "\t" }.utf16.count
            finished.text = finished.text.trimmingCharacters(in: .whitespaces)
            let total = finished.text.utf16.count
            finished.words = finished.words.compactMap { word in
                var word = word
                word.at = max(0, word.at - lead)
                word.length = min(word.length, total - word.at)
                return word.length > 0 ? word : nil
            }
            if !finished.text.isEmpty { lines.append(finished) }
        }
    }
}

extension Lyrics {
    static func parseTTML(_ text: String) -> Lyrics? {
        // No document types: nothing outside the text is ever read.
        guard !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY") else { return nil }
        let parser = XMLParser(data: Data(text.utf8))
        parser.shouldResolveExternalEntities = false
        let reader = TTMLReader()
        parser.delegate = reader
        guard parser.parse() else { return nil }
        var lines = reader.lines.sorted { $0.startMs < $1.startMs }
        guard lines.contains(where: \.isSung) else { return nil }
        let timed = lines.contains { $0.startMs > 0 || $0.endMs > 0 }
        for i in lines.indices where timed && lines[i].endMs <= lines[i].startMs {
            lines[i].endMs = i + 1 < lines.count ? lines[i + 1].startMs : lines[i].startMs + 4000
        }
        return Lyrics(lines: lines,
                      timing: !timed ? .none : (lines.contains { $0.words.count > 1 } ? .word : .line))
    }
}
