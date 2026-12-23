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
