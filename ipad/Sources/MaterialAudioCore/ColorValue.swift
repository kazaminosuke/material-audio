// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A colour as the PC app's QColor holds it: sRGB with 16 bits a channel.
/// Mixing rounds where it does there, so both apps arrive at the same numbers
/// (src/theme/ColorMath.h).
public struct ColorValue: Hashable, Sendable {
    public var red: UInt16
    public var green: UInt16
    public var blue: UInt16
    public var alpha: UInt16

    public static let black = ColorValue(0xff00_0000)
    public static let white = ColorValue(0xffff_ffff)

    /// 0xAARRGGBB
    public init(_ argb: UInt32) {
        func channel(_ shift: UInt32) -> UInt16 { UInt16(argb >> shift & 0xff) * 0x101 }
        red = channel(16)
        green = channel(8)
        blue = channel(0)
        alpha = channel(24)
    }

    /// Each channel from 0 to 1.
    public init(red: Float, green: Float, blue: Float, alpha: Float = 1) {
        self.red = Self.channel(red)
        self.green = Self.channel(green)
        self.blue = Self.channel(blue)
        self.alpha = Self.channel(alpha)
    }

    private static func channel(_ value: Float) -> UInt16 { UInt16(min(max(value, 0), 1) * 65535 + 0.5) }
    private static func unit(_ channel: UInt16) -> Double { Double(Float(channel) / 65535) }

    /// 0xAARRGGBB, as the screen gets it
    public var argb: UInt32 {
        UInt32(alpha >> 8) << 24 | UInt32(red >> 8) << 16 | UInt32(green >> 8) << 8 | UInt32(blue >> 8)
    }

    /// `amount` of `a` and the rest of `b`, alpha included.
    public static func mix(_ a: ColorValue, _ b: ColorValue, _ amount: Double) -> ColorValue {
        let t = min(max(amount, 0), 1)
        func blend(_ one: UInt16, _ other: UInt16) -> Float { Float(unit(one) * t + unit(other) * (1 - t)) }
        return ColorValue(red: blend(a.red, b.red), green: blend(a.green, b.green),
                          blue: blend(a.blue, b.blue), alpha: blend(a.alpha, b.alpha))
    }

    public func withAlpha(_ alpha: Double) -> ColorValue {
        var color = self
        color.alpha = Self.channel(Float(min(max(alpha, 0), 1)))
        return color
    }

    /// Relative luminance, Rec. 709 weights on the gamma-encoded channels.
    public var luminance709: Double {
        0.2126 * Self.unit(red) + 0.7152 * Self.unit(green) + 0.0722 * Self.unit(blue)
    }

    /// Alpha in 0...1.
    public var alphaUnit: Double { Self.unit(alpha) }

    /// Converts sRGB to HSL (`hue` in 0..<360, `saturation` and `lightness` in 0...1).
    public var hsl: (hue: Double, saturation: Double, lightness: Double) {
        let r = Self.unit(red)
        let g = Self.unit(green)
        let b = Self.unit(blue)
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC
        let l = (maxC + minC) * 0.5
        guard delta > 1e-6 else {
            return (0, 0, l)
        }
        let denom = 1.0 - abs(2.0 * l - 1.0)
        let s = denom > 1e-6 ? min(1.0, max(0.0, delta / denom)) : 0.0
        var h: Double
        if maxC == r {
            h = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
        } else if maxC == g {
            h = (b - r) / delta + 2.0
        } else {
            h = (r - g) / delta + 4.0
        }
        h *= 60.0
        if h < 0 { h += 360.0 }
        return (h, s, l)
    }

    /// Creates an sRGB colour from HSL (`hue` in degrees, `saturation` and `lightness` in 0...1).
    public init(hue: Double, saturation: Double, lightness: Double, alpha: Double = 1.0) {
        let h = ((hue.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let s = min(max(saturation, 0.0), 1.0)
        let l = min(max(lightness, 0.0), 1.0)
        let c = (1.0 - abs(2.0 * l - 1.0)) * s
        let x = c * (1.0 - abs((h / 60.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = l - c * 0.5
        let (r1, g1, b1): (Double, Double, Double)
        switch h {
        case 0 ..< 60: (r1, g1, b1) = (c, x, 0)
        case 60 ..< 120: (r1, g1, b1) = (x, c, 0)
        case 120 ..< 180: (r1, g1, b1) = (0, c, x)
        case 180 ..< 240: (r1, g1, b1) = (0, x, c)
        case 240 ..< 300: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        self.init(
            red: Float(r1 + m),
            green: Float(g1 + m),
            blue: Float(b1 + m),
            alpha: Float(min(max(alpha, 0.0), 1.0))
        )
    }

    /// WCAG's contrast ratio between two colours.
    public static func contrast(_ a: ColorValue, _ b: ColorValue) -> Double {
        let one = a.relativeLuminance, two = b.relativeLuminance
        return (max(one, two) + 0.05) / (min(one, two) + 0.05)
    }

    private var relativeLuminance: Double {
        func linear(_ channel: UInt16) -> Double {
            let value = Self.unit(channel)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}
