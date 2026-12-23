// SPDX-License-Identifier: GPL-3.0-or-later
//! Material 3 Expressive values the views share: the six motion springs and a
//! small tonal palette built from one seed colour.
import Foundation

/// M3 Expressive's motion scheme. Spatial springs move things and may
/// overshoot; effects springs fade and recolour and never do.
public enum MotionSpring: CaseIterable, Sendable {
    case fastSpatial, defaultSpatial, slowSpatial, fastEffects, defaultEffects, slowEffects

    public var stiffness: Double {
        switch self {
        case .fastSpatial: return 800
        case .defaultSpatial: return 380
        case .slowSpatial: return 200
        case .fastEffects: return 3800
        case .defaultEffects: return 1600
        case .slowEffects: return 800
        }
    }

    public var isSpatial: Bool { self == .fastSpatial || self == .defaultSpatial || self == .slowSpatial }

    /// With reduced motion nothing springs past where it is going.
    public func dampingRatio(reduced: Bool) -> Double {
        if reduced || !isSpatial { return 1 }
        return self == .fastSpatial ? 0.6 : 0.8
    }

    public func damping(reduced: Bool) -> Double { 2 * dampingRatio(reduced: reduced) * stiffness.squareRoot() }
}

public struct RGB: Equatable, Sendable {
    public var r, g, b: Double
    public init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    private static func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    private static func encoded(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }

    public var luminance: Double {
        0.2126 * Self.linear(r) + 0.7152 * Self.linear(g) + 0.0722 * Self.linear(b)
    }

    public func contrast(with other: RGB) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// OKLab hue in radians, and how colourful the colour is.
    public var hueAndChroma: (hue: Double, chroma: Double) {
        let (r, g, b) = (Self.linear(self.r), Self.linear(self.g), Self.linear(self.b))
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let y = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        return (atan2(y, a), (a * a + y * y).squareRoot())
    }

    /// The colour of a hue at a Material tone (CIE L*, 0 to 100), with as
    /// much of `chroma` as sRGB can show there.
    public static func tone(_ tone: Double, hue: Double, chroma: Double) -> RGB {
        let y = tone > 8 ? pow((tone + 16) / 116, 3) : tone / 903.3
        let L = cbrt(y)
        var c = chroma
        while true {
            let a = c * cos(hue), bb = c * sin(hue)
            let l = pow(L + 0.3963377774 * a + 0.2158037573 * bb, 3)
            let m = pow(L - 0.1055613458 * a - 0.0638541728 * bb, 3)
            let s = pow(L - 0.0894841775 * a - 1.2914855480 * bb, 3)
            let r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
            let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
            let b = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
            if c <= 0.001 || [r, g, b].allSatisfy({ $0 >= -0.001 && $0 <= 1.001 }) {
                func out(_ v: Double) -> Double { max(0, min(1, encoded(max(0, v)))) }
                return RGB(out(r), out(g), out(b))
            }
            c -= 0.004
        }
    }
}

/// The roles the views use, as Material's tonal spot assigns them.
public struct Palette: Equatable, Sendable {
    public let primary, onPrimary, primaryContainer, onPrimaryContainer: RGB
    public let secondaryContainer, onSecondaryContainer: RGB
    public let surface, surfaceContainerLow, surfaceContainer, surfaceContainerHigh, surfaceContainerHighest: RGB
    public let onSurface, onSurfaceVariant, outline, outlineVariant, error: RGB

    public init(seed: RGB, dark: Bool) {
        let (hue, seedChroma) = seed.hueAndChroma
        let accent = max(0.08, min(0.16, seedChroma))
        func a(_ t: Double) -> RGB { .tone(t, hue: hue, chroma: accent) }
        func s(_ t: Double) -> RGB { .tone(t, hue: hue, chroma: 0.04) }
        func n(_ t: Double) -> RGB { .tone(t, hue: hue, chroma: 0.008) }
        func v(_ t: Double) -> RGB { .tone(t, hue: hue, chroma: 0.02) }
        primary = a(dark ? 80 : 40)
        onPrimary = a(dark ? 20 : 100)
        primaryContainer = a(dark ? 30 : 90)
        onPrimaryContainer = a(dark ? 90 : 10)
        secondaryContainer = s(dark ? 30 : 90)
        onSecondaryContainer = s(dark ? 90 : 10)
        surface = n(dark ? 6 : 98)
        surfaceContainerLow = n(dark ? 10 : 96)
        surfaceContainer = n(dark ? 12 : 94)
        surfaceContainerHigh = n(dark ? 17 : 92)
        surfaceContainerHighest = n(dark ? 22 : 90)
        onSurface = n(dark ? 90 : 10)
        onSurfaceVariant = v(dark ? 80 : 30)
        outline = v(dark ? 60 : 50)
        outlineVariant = v(dark ? 30 : 80)
        error = .tone(dark ? 80 : 40, hue: 0.45, chroma: 0.16)
    }

    /// A seed for songs without a picture.
    public static func seed(for artwork: UInt64) -> RGB {
        .tone(55, hue: Double(artwork % 360) * .pi / 180, chroma: 0.13)
    }
}
