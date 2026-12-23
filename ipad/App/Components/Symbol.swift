// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
#if canImport(UIKit)
import CoreText
import UIKit
#endif

/// Material Symbols Rounded ligature glyph matching `src/render/MaterialSymbolItem.cpp`.
struct Symbol: View {
    @Environment(\.scheme) private var colors

    let name: String
    let size: CGFloat
    let fill: Double
    let weight: Double
    let color: Color?

    init(_ name: String, size: CGFloat = 24, fill: Double = 0, weight: Double = 400, color: Color? = nil) {
        self.name = name
        self.size = size
        self.fill = fill
        self.weight = weight
        self.color = color
    }

    var body: some View {
        Text(name)
            .font(Self.symbolFont(size: size, fill: fill, weight: weight))
            .foregroundStyle(color ?? colors.onSurface)
            .frame(width: size, height: size, alignment: .center)
            .fixedSize()
            .accessibilityHidden(true)
    }

    private static func opticalSize(for iconSize: CGFloat) -> Double {
        if iconSize < 22 { return 20 }
        if iconSize < 32 { return 24 }
        if iconSize < 44 { return 40 }
        return 48
    }

    #if canImport(UIKit)
    private struct CacheKey: Hashable {
        let pixels: Int
        let filled: Int
        let weight: Int
        let opsz: Int
    }

    @MainActor private static var fontCache: [CacheKey: UIFont] = [:]

    private static func fourCharCode(_ tag: String) -> NSNumber {
        var value: UInt32 = 0
        for byte in tag.utf8.prefix(4) {
            value = (value << 8) | UInt32(byte)
        }
        return NSNumber(value: value)
    }

    private static let fillAxis = fourCharCode("FILL")
    private static let weightAxis = fourCharCode("wght")
    private static let opszAxis = fourCharCode("opsz")
    private static let gradAxis = fourCharCode("GRAD")

    @MainActor
    private static func symbolFont(size: CGFloat, fill: Double, weight: Double) -> Font {
        let pixels = max(1, Int(size.rounded()))
        let filled = fill >= 0.5 ? 1 : 0
        let w = Int(min(max(weight, 100), 700).rounded())
        let opsz = Int(opticalSize(for: size))
        let key = CacheKey(pixels: pixels, filled: filled, weight: w, opsz: opsz)
        if let cached = fontCache[key] {
            return Font(cached)
        }
        let variations: [NSNumber: NSNumber] = [
            fillAxis: NSNumber(value: filled),
            weightAxis: NSNumber(value: w),
            opszAxis: NSNumber(value: opsz),
            gradAxis: NSNumber(value: 0),
        ]
        let base = CTFontDescriptorCreateWithAttributes([
            kCTFontFamilyNameAttribute: Appearance.iconFontFamily,
            kCTFontVariationAttribute: variations,
        ] as CFDictionary)
        let ctFont = CTFontCreateWithFontDescriptor(base, CGFloat(pixels), nil)
        let uiFont = ctFont as UIFont
        fontCache[key] = uiFont
        return Font(uiFont)
    }
    #else
    private static func symbolFont(size: CGFloat, fill: Double, weight: Double) -> Font {
        .custom(Appearance.iconFontFamily, fixedSize: size)
    }
    #endif
}
