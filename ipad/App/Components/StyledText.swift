// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
#if canImport(UIKit)
import CoreText
import UIKit
#endif

/// Interface text in Google Sans Flex (`qml/components/StyledText.qml`).
struct StyledText: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let text: String
    let size: CGFloat
    let weight: Font.Weight
    let color: Color?
    let lines: Int?
    let tabular: Bool
    let rounded: Bool
    let animateChange: Bool
    let changeDistanceX: CGFloat
    let changeDistanceY: CGFloat

    @State private var shownText: String
    @State private var shiftX: CGFloat = 0
    @State private var shiftY: CGFloat = 0
    @State private var textOpacity: Double = 1
    @State private var changeTask: Task<Void, Never>?

    init(
        _ text: String,
        size: CGFloat = Appearance.fontSize.small,
        weight: Font.Weight = .regular,
        color: Color? = nil,
        lines: Int? = 1,
        tabular: Bool = false,
        rounded: Bool = false,
        animateChange: Bool = false,
        changeDistanceX: CGFloat = 0,
        changeDistanceY: CGFloat = 6
    ) {
        self.text = text
        self.size = size
        self.weight = weight
        self.color = color
        self.lines = lines
        self.tabular = tabular
        self.rounded = rounded
        self.animateChange = animateChange
        self.changeDistanceX = changeDistanceX
        self.changeDistanceY = changeDistanceY
        self._shownText = State(initialValue: text)
    }

    var body: some View {
        let base = Text(animateChange ? shownText : text)
            .styledFont(size: size, weight: weight, rounded: rounded)
            .foregroundStyle(color ?? colors.onSurface)
            .tint(colors.primary)
            .lineLimit(lines)
            .offset(x: shiftX, y: shiftY)
            .opacity(textOpacity)

        Group {
            if tabular {
                base.monospacedDigit()
            } else {
                base
            }
        }
        .onChange(of: text) { _, next in
            changeTask?.cancel()
            changeTask = nil
            guard animateChange, !still.performance else {
                shownText = next
                shiftX = 0
                shiftY = 0
                textOpacity = 1
                return
            }
            withAnimation(.timingCurve(0.47, 0, 0.745, 0.715, duration: 0.150)) {
                shiftX = -changeDistanceX
                shiftY = -changeDistanceY
                textOpacity = 0
            }
            changeTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                shownText = next
                shiftX = changeDistanceX
                shiftY = changeDistanceY
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(.timingCurve(0.39, 0.575, 0.565, 1, duration: 0.150)) {
                    shiftX = 0
                    shiftY = 0
                    textOpacity = 1
                }
            }
        }
        .onDisappear {
            changeTask?.cancel()
            changeTask = nil
        }
    }
}

enum StyledFontFactory {
    #if canImport(UIKit)
    private struct Key: Hashable {
        let sizeTenths: Int
        let weight: Int
        let rounded: Bool
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [Key: UIFont] = [:]

    private static func fourCharCode(_ tag: String) -> NSNumber {
        var value: UInt32 = 0
        for byte in tag.utf8.prefix(4) {
            value = (value << 8) | UInt32(byte)
        }
        return NSNumber(value: value)
    }

    private static let wghtAxis = fourCharCode("wght")
    private static let wdthAxis = fourCharCode("wdth")
    private static let rondAxis = fourCharCode("ROND")

    static func numericWeight(_ weight: Font.Weight) -> Int {
        switch weight {
        case .ultraLight: return 100
        case .thin: return 200
        case .light: return 300
        case .regular: return 400
        case .medium: return 500
        case .semibold: return 600
        case .bold: return 700
        case .heavy: return 800
        case .black: return 900
        default: return 400
        }
    }

    @MainActor
    static func font(size: CGFloat, weight: Font.Weight, rounded: Bool) -> Font {
        Font(uiFont(size: size, weight: weight, rounded: rounded))
    }

    /// How wide `text` is on one line.
    @MainActor
    static func width(of text: String, size: CGFloat, weight: Font.Weight, rounded: Bool) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let font = uiFont(size: size, weight: weight, rounded: rounded)
        return ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width) + 1
    }

    /// From any thread: a `Layout` measures lyrics off the main one, too.
    static func uiFont(size: CGFloat, weight: Font.Weight, rounded: Bool) -> UIFont {
        let w = rounded ? max(numericWeight(weight), 720) : numericWeight(weight)
        let key = Key(sizeTenths: Int((size * 10).rounded()), weight: w, rounded: rounded)
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[key] {
            return hit
        }
        var variations: [NSNumber: NSNumber] = [wghtAxis: NSNumber(value: w)]
        if rounded {
            variations[rondAxis] = NSNumber(value: 100)
            variations[wdthAxis] = NSNumber(value: 110)
        }
        let descriptor = CTFontDescriptorCreateWithAttributes([
            kCTFontFamilyNameAttribute: Appearance.fontFamily,
            kCTFontVariationAttribute: variations,
        ] as CFDictionary)
        let ctFont = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        let uiFont = ctFont as UIFont
        cache[key] = uiFont
        return uiFont
    }
    #else
    static func font(size: CGFloat, weight: Font.Weight, rounded: Bool) -> Font {
        .custom(Appearance.fontFamily, fixedSize: size).weight(weight)
    }
    static func width(of text: String, size: CGFloat, weight: Font.Weight, rounded: Bool) -> CGFloat { 0 }
    #endif
}

extension View {
    /// Google Sans Flex at an exact point size (Dynamic Type not applied),
    /// with optional rounded expressive axes (`ROND=100, wdth=110, wght=720`).
    @MainActor
    func styledFont(size: CGFloat, weight: Font.Weight = .regular, rounded: Bool = false) -> some View {
        font(StyledFontFactory.font(size: size, weight: weight, rounded: rounded))
    }
}
