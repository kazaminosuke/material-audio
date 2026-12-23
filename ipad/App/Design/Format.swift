// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Text formatting helpers matching `qml/design/Format.qml` 1:1.
enum Format {
    static var locale: Locale { Strings.locale }

    /// `"3:07"`, as `playbackTime()` writes a song's time.
    static func playbackTime(_ milliseconds: Double) -> String {
        let seconds = max(Int(floor(milliseconds / 1000.0)), 0)
        let remainder = seconds % 60
        let pad = remainder < 10 ? "0" : ""
        return String(seconds / 60) + ":" + pad + String(remainder)
    }

    static func playbackTime(_ milliseconds: Int) -> String {
        playbackTime(Double(milliseconds))
    }

    /// `"3 hr 24 min"`, a collection's running time; empty when nothing reports one.
    static func totalDuration(_ milliseconds: Double) -> String {
        guard milliseconds > 0 else { return "" }
        let totalMinutes = Int(floor(milliseconds / 60000.0))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            if minutes > 0 {
                return String(hours) + tr(" hr ") + String(minutes) + tr(" min")
            }
            return String(hours) + tr(" hr")
        }
        return String(minutes) + tr(" min")
    }

    static func totalDuration(_ milliseconds: Int) -> String {
        totalDuration(Double(milliseconds))
    }

    /// `"12 songs"`, `"1 song"`, or empty when the count is unknown (`< 0`).
    static func songCount(_ count: Int) -> String {
        guard count >= 0 else { return "" }
        return count == 1 ? tr("%n song", n: count) : tr("%n songs", n: count)
    }

    static func joined(_ parts: [String], _ separator: String = " · ") -> String {
        var result = ""
        for part in parts where !part.isEmpty {
            if !result.isEmpty { result += separator }
            result += part
        }
        return result
    }

    /// File size in decimal units, one decimal place below 100.
    static func fileSize(_ bytes: Double) -> String {
        guard bytes > 0 else { return tr("Zero KB") }
        if bytes < 1000 {
            return String(Int(bytes.rounded())) + tr(" bytes")
        }
        let units = [tr("KB"), tr("MB"), tr("GB"), tr("TB")]
        var value = bytes / 1000.0
        var unit = 0
        while value >= 1000 && unit < units.count - 1 {
            value /= 1000.0
            unit += 1
        }
        let formatted = value >= 100 ? String(Int(value.rounded())) : String(format: "%.1f", value)
        return formatted + " " + units[unit]
    }

    static func fileSize(_ bytes: Int64) -> String { fileSize(Double(bytes)) }
    static func fileSize(_ bytes: Int) -> String { fileSize(Double(bytes)) }
}
