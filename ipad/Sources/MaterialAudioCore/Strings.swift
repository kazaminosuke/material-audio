// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The PC app's catalogues (translations/ja.json) with the English text as the
/// key, and beside them those of the iPad alone (App/Strings).
public enum Strings {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var catalogue: [String: String] = [:]
    nonisolated(unsafe) private static var current = "en"

    /// Later catalogues win. The app calls it at the start and when the
    /// language is changed, and then draws everything again.
    public static func use(language: String, catalogues: [URL]) {
        var merged: [String: String] = [:]
        for url in catalogues {
            guard let data = try? Data(contentsOf: url),
                  let entries = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            for (key, value) in entries {
                // a count's forms; Japanese has the one
                if let text = value as? String ?? (value as? [String])?.last, !text.isEmpty { merged[key] = text }
            }
        }
        lock.withLock {
            current = language
            catalogue = merged
        }
    }

    /// "en" or "ja": what the app speaks now.
    public static var language: String { lock.withLock { current } }
    public static var locale: Locale { Locale(identifier: language) }

    static func translated(_ text: String) -> String { lock.withLock { catalogue[text] } ?? text }
}

/// `text` in the app's language, as qsTr gives it on the PC: `%1`, `%2` … stand
/// for `values` and `%n` for the count. Write the PC's own English where it
/// has the same text, or its translation is not found.
public func tr(_ text: String, _ values: Any..., n: Int? = nil) -> String {
    let found = Strings.translated(text)
    guard found.contains("%"), n != nil || !values.isEmpty else { return found }
    var out = ""
    var rest = found[...]
    while let mark = rest.firstIndex(of: "%") {
        out += rest[..<mark]
        let next = rest.index(after: mark)
        guard next < rest.endIndex else { rest = rest[mark...]; break }
        if rest[next] == "n", let n {
            out += n.formatted(.number.locale(Strings.locale))
        } else if let place = rest[next].wholeNumberValue, values.indices.contains(place - 1) {
            out += "\(values[place - 1])"
        } else {
            out += rest[mark ... next]
        }
        rest = rest[rest.index(after: next)...]
    }
    return out + rest
}
