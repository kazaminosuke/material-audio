// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The playing cover's colours: its palette for the visualisers and the
/// backdrop, and the schemes seeded from it for the player's surfaces
/// (src/theme/PlayerStyle.cpp).
public struct PlayerColors: Hashable, Sendable {
    public var palette: [ColorValue]
    public var weights: [Double]
    /// follows the app's light or dark
    public var roles: ColorRoles
    /// always dark, for the immersive player
    public var darkRoles: ColorRoles

    public init(cover: WeightedPalette, dark: Bool) {
        self.init(palette: cover.colors, weights: cover.weights, dark: dark)
    }

    private init(palette: [ColorValue], weights: [Double], dark: Bool) {
        let seed = Self.schemeSeed(from: palette, weights: weights)
        self.palette = palette
        self.weights = weights
        darkRoles = .cover(seed, dark: true)
        roles = dark ? darkRoles : .cover(seed, dark: false)
    }

    /// Selects and conditions the cover seed colour so Material 3 `SchemeContent`
    /// produces refined surfaces and accents for immersive dialogs and controls
    /// without oversaturating into neon or collapsing into murky tones.
    private static func schemeSeed(from palette: [ColorValue], weights: [Double]) -> ColorValue {
        guard let first = palette.first else { return ColorTheme.accent }
        var chosen = first
        if first.hsl.saturation < 0.08 {
            for index in palette.indices.dropFirst() {
                let weight = weights.indices.contains(index) ? weights[index] : 0
                if weight >= 0.22, palette[index].hsl.saturation >= 0.18 {
                    chosen = palette[index]
                    break
                }
            }
        }
        return clampSeed(chosen)
    }

    private static func clampSeed(_ color: ColorValue) -> ColorValue {
        let (h, s, l) = color.hsl
        if s < 0.06 {
            return ColorValue(hue: h, saturation: min(s, 0.04), lightness: 0.50, alpha: color.alphaUnit)
        }
        let isYellowGreen = h >= 45 && h <= 115
        let maxS = isYellowGreen ? 0.46 : 0.56
        let clampedS: Double
        if s <= 0.34 {
            clampedS = s
        } else {
            clampedS = min(maxS, 0.34 + (s - 0.34) * ((maxS - 0.34) / 0.66))
        }
        let clampedL = min(max(l, 0.44), 0.56)
        return ColorValue(hue: h, saturation: clampedS, lightness: clampedL, alpha: color.alphaUnit)
    }

    /// The selected theme's colours, for a song with no cover, one that will
    /// not load, or nothing playing.
    public init(theme: ColorRoles, dark: Bool) {
        // the always-dark players take the theme's dark colours: the theme
        // itself when it is dark, its accent at dark tones when it is light
        roles = theme
        darkRoles = dark ? theme : .seeded(theme[.primary], dark: true, fidelity: false)
        // the accent most, as a cover's strongest colour would be
        palette = [darkRoles[.primary], darkRoles[.tertiary], darkRoles[.secondary],
                   darkRoles[.primaryContainer], darkRoles[.tertiaryContainer]]
        weights = [0.5, 0.25, 0.15, 0.06, 0.04]
    }

    /// The same cover's colours for a theme that went light or dark.
    public func reseeded(dark: Bool) -> PlayerColors { PlayerColors(palette: palette, weights: weights, dark: dark) }

    /// From one cover's colours to the next one's, `progress` from 0 to 1.
    public static func blended(from: PlayerColors, to: PlayerColors, progress: Double) -> PlayerColors {
        var colors = to
        for index in to.palette.indices {
            let source = from.palette.indices.contains(index) ? from.palette[index] : to.palette[index]
            colors.palette[index] = .mix(to.palette[index], source, progress)
        }
        colors.weights = to.palette.indices.map { index in
            (from.weights.indices.contains(index) ? from.weights[index] : 0) * (1 - progress)
                + (to.weights.indices.contains(index) ? to.weights[index] : 0) * progress
        }
        colors.roles = .blended(from: from.roles, to: to.roles, progress: progress)
        colors.darkRoles = .blended(from: from.darkRoles, to: to.darkRoles, progress: progress)
        return colors
    }
}

/// What the immersive player draws a song's progress in: the cover's colour,
/// and white faintly for what is left.
public struct ProgressColors: Hashable, Sendable {
    public var played: ColorValue
    public var remaining: ColorValue

    static let colouredContrast = 3.0
    static let greyContrast = 7.0

    public init(roles: ColorRoles) {
        let backdrop = roles[.background]
        let accent = roles[.primary]
        func remaining(_ opacity: Double) -> ColorValue { ColorValue.white.withAlpha(opacity) }
        func contrast(_ played: ColorValue, _ opacity: Double) -> Double {
            ColorValue.contrast(played, .mix(.white, backdrop, opacity))
        }
        // Colour tells the two apart as well as lightness does. A grey cover
        // has only the lightness, and needs more of it.
        let wanted = accent.hsl.saturation < 0.18 ? Self.greyContrast : Self.colouredContrast
        guard contrast(accent, 0.24) < wanted else {
            played = accent
            self.remaining = remaining(0.24)
            return
        }
        var lifted = accent
        var share = 0.0
        while share < 0.94, contrast(lifted, 0.14) < wanted + 2 {
            share += 0.1
            lifted = .mix(.white, accent, share)
        }
        played = lifted
        self.remaining = remaining(0.14)
    }
}
