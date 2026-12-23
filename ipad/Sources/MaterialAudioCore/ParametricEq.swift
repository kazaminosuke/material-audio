// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// One filter of an Equalizer APO / AutoEq parametric profile (src/audio/ParametricEq.h).
public struct ParametricFilter: Equatable, Hashable, Codable, Sendable {
    public enum Kind: Int, Codable, Hashable, Sendable, CaseIterable {
        case peaking = 0
        case lowShelf = 1
        case highShelf = 2
        case lowPass = 3
        case highPass = 4

        var apoToken: String {
            switch self {
            case .peaking: return "PK"
            case .lowShelf: return "LSC"
            case .highShelf: return "HSC"
            case .lowPass: return "LPQ"
            case .highPass: return "HPQ"
            }
        }

        var shapesLevel: Bool { self == .lowPass || self == .highPass }
    }

    public var kind: Kind
    public var frequency: Double
    public var gainDb: Double
    public var q: Double

    public init(kind: Kind = .peaking, frequency: Double = 1000, gainDb: Double = 0, q: Double = 0.707) {
        self.kind = kind
        self.frequency = frequency
        self.gainDb = gainDb
        self.q = q
    }
}

/// A parsed Equalizer APO / AutoEq parametric profile.
public struct ParametricProfile: Equatable, Hashable, Codable, Sendable {
    public var preampDb: Double
    public var filters: [ParametricFilter]
    /// nil when the text read cleanly as a usable profile.
    public var error: String?

    public init(preampDb: Double = 0, filters: [ParametricFilter] = [], error: String? = nil) {
        self.preampDb = preampDb
        self.filters = filters
        self.error = error
    }
}

/// Parser and serializer for Equalizer APO / AutoEq `ParametricEQ.txt` profiles.
public enum ParametricEq {
    /// Maximum filters accepted by the Rust DSP core (dsp::MAX_PARAMETRIC_BANDS).
    public static let maxFilters = 32
    /// Largest file read: AutoEq profiles are under a kilobyte.
    public static let maxFileBytes = 64 * 1024

    private static let kindNames: [String: ParametricFilter.Kind] = [
        "PK": .peaking,
        "PEQ": .peaking,
        "LS": .lowShelf,
        "LSC": .lowShelf,
        "LSQ": .lowShelf,
        "HS": .highShelf,
        "HSC": .highShelf,
        "HSQ": .highShelf,
        "LP": .lowPass,
        "LPQ": .lowPass,
        "HP": .highPass,
        "HPQ": .highPass,
    ]

    /// Parses the parametric part of an Equalizer APO / AutoEq configuration:
    /// a `Preamp` line and `Filter` lines of PK, LS(C/Q), HS(C/Q), LP(Q) and HP(Q)
    /// filters with Fc, Gain and Q. OFF filters, comments and other commands are skipped.
    public static func parse(_ text: String) -> ParametricProfile {
        var profile = ParametricProfile()
        var sawFilter = false

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let uncommented: Substring
            if let hash = rawLine.firstIndex(of: "#") {
                uncommented = rawLine[..<hash]
            } else {
                uncommented = rawLine
            }
            let line = uncommented.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            guard let colon = line.firstIndex(of: ":") else { continue }

            let command = line[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
            let rest = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            let words = rest.split(whereSeparator: \.isWhitespace).map(String.init)

            if command.caseInsensitiveCompare("Preamp") == .orderedSame {
                if let first = words.first, let preamp = parseNumber(first) {
                    profile.preampDb = min(max(preamp, -30.0), 30.0)
                }
                continue
            }

            guard command.lowercased().hasPrefix("filter") else { continue }
            sawFilter = true
            guard words.count >= 2, words[0].caseInsensitiveCompare("ON") == .orderedSame else { continue }
            guard let kind = kindNames[words[1].uppercased()],
                  let frequency = valueAfter(words, key: "Fc"),
                  frequency >= 10, frequency <= 24_000 else { continue }

            let gainDb = min(max(valueAfter(words, key: "Gain") ?? 0.0, -30.0), 30.0)
            let q = min(max(valueAfter(words, key: "Q") ?? 0.707, 0.05), 20.0)
            if !kind.shapesLevel && abs(gainDb) < 0.01 { continue }

            if profile.filters.count == maxFilters {
                profile.error = tr("The profile has more than %1 filters.", maxFilters)
                return profile
            }
            profile.filters.append(ParametricFilter(kind: kind, frequency: frequency, gainDb: gainDb, q: q))
        }

        if profile.filters.isEmpty {
            profile.error = sawFilter
                ? tr("None of the profile's filters can be used.")
                : tr("This is not a parametric equalizer profile.")
        }
        return profile
    }

    /// Serializes a profile into Equalizer APO / AutoEq text format.
    public static func serialize(_ profile: ParametricProfile) -> String {
        var lines: [String] = []
        let preamp = min(max(profile.preampDb.isFinite ? profile.preampDb : 0, -30.0), 30.0)
        lines.append("Preamp: \(formatNumber(preamp, maxFractionDigits: 2)) dB")
        for (index, filter) in profile.filters.prefix(maxFilters).enumerated() {
            let freq = min(max(filter.frequency.isFinite ? filter.frequency : 1000, 10.0), 24_000.0)
            let q = min(max(filter.q.isFinite ? filter.q : 0.707, 0.05), 20.0)
            let number = index + 1
            if filter.kind.shapesLevel {
                lines.append(
                    "Filter \(number): ON \(filter.kind.apoToken) Fc \(formatNumber(freq, maxFractionDigits: 2)) Hz Q \(formatNumber(q, maxFractionDigits: 3))"
                )
            } else {
                let gain = min(max(filter.gainDb.isFinite ? filter.gainDb : 0, -30.0), 30.0)
                lines.append(
                    "Filter \(number): ON \(filter.kind.apoToken) Fc \(formatNumber(freq, maxFractionDigits: 2)) Hz Gain \(formatNumber(gain, maxFractionDigits: 2)) dB Q \(formatNumber(q, maxFractionDigits: 3))"
                )
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func valueAfter(_ words: [String], key: String) -> Double? {
        guard words.count >= 2 else { return nil }
        for index in 0 ..< (words.count - 1) {
            if words[index].caseInsensitiveCompare(key) != .orderedSame { continue }
            guard var value = parseNumber(words[index + 1]) else { return nil }
            if index + 2 < words.count, words[index + 2].caseInsensitiveCompare("kHz") == .orderedSame {
                value *= 1000
            }
            return value
        }
        return nil
    }

    private static func parseNumber(_ text: String) -> Double? {
        guard let value = Double(text.replacingOccurrences(of: ",", with: ".")), value.isFinite else { return nil }
        return value
    }

    private static func formatNumber(_ value: Double, maxFractionDigits: Int) -> String {
        let normalized = abs(value) < 1e-9 ? 0.0 : value
        let formatted = String(format: "%.\(maxFractionDigits)f", locale: Locale(identifier: "en_US_POSIX"), normalized)
        guard formatted.contains(".") else { return formatted }
        var trimmed = formatted
        while trimmed.last == "0" { trimmed.removeLast() }
        if trimmed.last == "." { trimmed.removeLast() }
        return trimmed
    }
}
