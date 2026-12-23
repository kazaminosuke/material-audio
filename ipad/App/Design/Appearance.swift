// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Motion & decorative-shape preferences threaded through the view tree
/// (`Appearance.reduceMotion`, `Appearance.performanceMode`, `Settings.noShapes`).
struct Stillness: Equatable, Sendable {
    /// Nothing moves of its own accord (spinning shapes, running waves, living
    /// backdrop hold still). Performance mode implies this.
    var reduceMotion: Bool = false
    /// As little drawn as can be: nothing animates, not even fades.
    var performance: Bool = false
    /// Plain outlines in place of decorative shapes.
    var noShapes: Bool = false

    init(reduceMotion: Bool = false, performance: Bool = false, noShapes: Bool = false) {
        self.reduceMotion = reduceMotion || performance
        self.performance = performance
        self.noShapes = noShapes
    }

    static let normal = Stillness()
}

private struct StillnessKey: EnvironmentKey {
    static let defaultValue = Stillness.normal
}

extension EnvironmentValues {
    var stillness: Stillness {
        get { self[StillnessKey.self] }
        set { self[StillnessKey.self] = newValue }
    }
}

/// Design tokens matching `qml/design/Appearance.qml` 1:1.
enum Appearance {
    struct Rounding {
        let unsharpen: CGFloat = 2
        let unsharpenMore: CGFloat = 6
        let verySmall: CGFloat = 8
        let small: CGFloat = 12
        let normal: CGFloat = 17
        let large: CGFloat = 23
        let veryLarge: CGFloat = 30
        let full: CGFloat = 9999
        let window: CGFloat = 18
    }
    static let rounding = Rounding()

    struct FontSizes {
        let smallest: CGFloat = 10
        let smaller: CGFloat = 12
        let smallie: CGFloat = 13
        let small: CGFloat = 15
        let normal: CGFloat = 16
        let large: CGFloat = 17
        let larger: CGFloat = 19
        let huge: CGFloat = 22
        let hugeAss: CGFloat = 23
        let title: CGFloat = 22
        let headline: CGFloat = 30
        let display: CGFloat = 36
    }
    static let fontSize = FontSizes()

    static let fontFamily = "Google Sans Flex"
    static let monoFontFamily = "Menlo"
    static let iconFontFamily = "Material Symbols Rounded"

    /// End4's animation curves: cubic Bezier control points matching `Appearance.qml`.
    struct Curves {
        let expressiveFastSpatial: [Double] = [0.42, 1.67, 0.21, 0.90, 1, 1]
        let expressiveDefaultSpatial: [Double] = [0.38, 1.21, 0.22, 1.00, 1, 1]
        let expressiveSlowSpatial: [Double] = [0.39, 1.29, 0.35, 0.98, 1, 1]
        let expressiveEffects: [Double] = [0.34, 0.80, 0.34, 1.00, 1, 1]
        let emphasized: [Double] = [0.05, 0, 2.0 / 15.0, 0.06, 1.0 / 6.0, 0.4, 5.0 / 24.0, 0.82, 0.25, 1, 1, 1]
        let emphasizedAccel: [Double] = [0.3, 0, 0.8, 0.15, 1, 1]
        let emphasizedDecel: [Double] = [0.05, 0.7, 0.1, 1, 1, 1]
        let standard: [Double] = [0.2, 0, 0, 1, 1, 1]
        let standardAccel: [Double] = [0.3, 0, 1, 1, 1, 1]
        let standardDecel: [Double] = [0, 0, 0, 1, 1, 1]
    }
    static let curves = Curves()

    struct Sizes {
        let elevationMargin: CGFloat = 10
        let pageMargin: CGFloat = 32
        let sectionGap: CGFloat = 32
        let shelfGap: CGFloat = 16
        let cardSize: CGFloat = 176
        let headerArtwork: CGFloat = 232
        let artworkRadius: CGFloat = 12
        let smallArtworkRadius: CGFloat = 7
        let sideSheetWidth: CGFloat = 320
        let topBarHeight: CGFloat = 64
        let playerBarClearance: CGFloat = 120
    }
    static let sizes = Sizes()

    /// Fade or colour duration in seconds; performance mode collapses it to 0.
    static func duration(_ milliseconds: Int, still: Stillness = .normal) -> Double {
        still.performance ? 0 : Double(milliseconds) / 1000.0
    }

    /// Move, growth or turn duration in seconds; performance mode collapses it,
    /// while reduced motion keeps interaction responses.
    static func motion(_ milliseconds: Int, still: Stillness = .normal) -> Double {
        still.performance ? 0 : Double(milliseconds) / 1000.0
    }

    /// A state colour to ease to or from without interpolating through transparent black.
    static func fadeable(_ color: Color, _ other: Color) -> Color {
        #if canImport(UIKit)
        var alpha: CGFloat = 0
        UIColor(color).getRed(nil, green: nil, blue: nil, alpha: &alpha)
        return alpha > 0 ? color : other.opacity(0)
        #else
        return color
        #endif
    }
}
