// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The featured genres (qml/library/Genres.qml). The gradients are the Apple
/// system colours the Swift app names, in their dark variants.
struct FeaturedGenre: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let symbol: String
    let startColor: Color
    let endColor: Color
}

enum Genres {
    static let featured: [FeaturedGenre] = [
        FeaturedGenre(name: /* tr */ "Pop", symbol: "music_note", startColor: color(0xff375f), endColor: color(0xff9f0a)),
        FeaturedGenre(name: /* tr */ "Hip-Hop", symbol: "headphones", startColor: color(0x5e5ce6), endColor: color(0xbf5af2)),
        FeaturedGenre(name: /* tr */ "Electronic", symbol: "graphic_eq", startColor: color(0x64d2ff), endColor: color(0x30d158)),
        FeaturedGenre(name: /* tr */ "Alternative", symbol: "album", startColor: color(0xbf5af2), endColor: color(0xff375f)),
        FeaturedGenre(name: /* tr */ "R&B", symbol: "mic", startColor: color(0xff453a), endColor: color(0xff9f0a)),
        FeaturedGenre(name: /* tr */ "Indie", symbol: "auto_awesome", startColor: color(0x63e6e2), endColor: color(0x40c8e0)),
        FeaturedGenre(name: /* tr */ "Dance", symbol: "bolt", startColor: color(0x0a84ff), endColor: color(0x5e5ce6)),
        FeaturedGenre(name: /* tr */ "Chill", symbol: "nights_stay", startColor: color(0x40c8e0), endColor: color(0x0a84ff)),
    ]

    private static func color(_ hex: UInt32) -> Color {
        Color(
            red: Double((hex >> 16) & 0xff) / 255.0,
            green: Double((hex >> 8) & 0xff) / 255.0,
            blue: Double(hex & 0xff) / 255.0
        )
    }
}
