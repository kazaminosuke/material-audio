// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MaterialAudioCore

final class ColorTests: XCTestCase {
    func testSeededRolesAndDerivedCount() {
        for dark in [false, true] {
            let roles = ColorRoles.seeded(ColorTheme.accent, dark: dark, fidelity: true)
            let derived = roles.derived()
            XCTAssertEqual(derived.count, DerivedColor.allCases.count)
            XCTAssertEqual(dark, roles[.background].luminance709 < 0.5)
            XCTAssertGreaterThan(ColorValue.contrast(roles[.onSurface], roles[.surface]), 7)
        }
    }

    func testAllThemeFamiliesBuildReadableSchemes() {
        XCTAssertEqual(ColorTheme.families.count, 16)
        for family in ColorTheme.families {
            for dark in [false, true] {
                let roles = family.roles(dark: dark)
                XCTAssertEqual(roles.derived().count, DerivedColor.allCases.count)
                // Match PC tests/tst_theme.cpp:435-444 exact readability thresholds.
                XCTAssertGreaterThanOrEqual(ColorValue.contrast(roles[.onSurface], roles[.surfaceContainerLow]), 4.5, "\(family.id) dark=\(dark)")
                XCTAssertGreaterThanOrEqual(ColorValue.contrast(roles[.onSurface], roles[.background]), 4.5, "\(family.id) dark=\(dark)")
                XCTAssertGreaterThanOrEqual(ColorValue.contrast(roles[.onSurfaceVariant], roles[.surfaceContainerLow]), 3.0, "\(family.id) dark=\(dark)")
                XCTAssertGreaterThanOrEqual(ColorValue.contrast(roles[.onPrimary], roles[.primary]), 3.0, "\(family.id) dark=\(dark)")
                XCTAssertGreaterThanOrEqual(ColorValue.contrast(roles[.onPrimaryContainer], roles[.primaryContainer]), 3.0, "\(family.id) dark=\(dark)")
                XCTAssertGreaterThanOrEqual(ColorValue.contrast(roles[.onSecondaryContainer], roles[.secondaryContainer]), 3.0, "\(family.id) dark=\(dark)")
                XCTAssertGreaterThanOrEqual(ColorValue.contrast(roles[.onTertiaryContainer], roles[.tertiaryContainer]), 3.0, "\(family.id) dark=\(dark)")
                XCTAssertGreaterThanOrEqual(ColorValue.contrast(roles[.onError], roles[.error]), 3.0, "\(family.id) dark=\(dark)")
                XCTAssertEqual(
                    ColorValue.contrast(roles[.surfaceContainerLow], .black) < ColorValue.contrast(roles[.surfaceContainerLow], .white),
                    dark,
                    "\(family.id) dark=\(dark)"
                )
            }
        }
    }

    func testPlayerColorsFallbackAndBlend() {
        let themeRoles = ColorTheme.named("spotify")!.roles(dark: true)
        let fallback = PlayerColors(theme: themeRoles, dark: true)
        XCTAssertEqual(fallback.palette.count, ArtworkPalette.count)
        XCTAssertEqual(fallback.weights.count, ArtworkPalette.count)
        XCTAssertEqual(fallback.weights.reduce(0, +), 1.0, accuracy: 1e-6)

        let lightFallback = PlayerColors(theme: ColorTheme.named("spotify")!.roles(dark: false), dark: false)
        let mid = PlayerColors.blended(from: fallback, to: lightFallback, progress: 0.5)
        XCTAssertEqual(mid.palette.count, ArtworkPalette.count)
    }

    func testAThemeKeepsItsTintAndTheStepsBetweenSurfaces() {
        let surfaces: [ColorRole] = [.surfaceContainerLowest, .surfaceContainerLow, .surfaceContainer,
                                     .surfaceContainerHigh, .surfaceContainerHighest]
        let roles = ColorRoles.seeded(ColorTheme.accent, dark: true, fidelity: true)
        // Material's own tones: not all greyed down to one saturation
        XCTAssertGreaterThan(roles[.surfaceContainerLow].hsl.saturation, 0.17)
        for (lower, higher) in zip(surfaces, surfaces.dropFirst()) {
            XCTAssertLessThan(roles[lower].luminance709, roles[higher].luminance709)
        }
    }

    func testProgressIsTheCoversColourAndTellsWhatIsLeft() {
        func colours(_ cover: [UInt32]) -> (roles: ColorRoles, progress: ProgressColors) {
            let colors = PlayerColors(cover: WeightedPalette(colors: cover.map(ColorValue.init),
                                                             weights: cover.map { _ in 1 / Double(cover.count) }), dark: true)
            return (colors.darkRoles, ProgressColors(roles: colors.darkRoles))
        }
        func contrast(_ made: (roles: ColorRoles, progress: ProgressColors)) -> Double {
            let left = made.progress.remaining
            let shown = ColorValue.mix(left.withAlpha(1), made.roles[.background], left.alphaUnit)
            return ColorValue.contrast(made.progress.played, shown)
        }
        for cover: UInt32 in [0xffd0_3050, 0xff20_60c0, 0xff30_a060, 0xffe0_b020] {
            let made = colours([cover])
            XCTAssertEqual(made.progress.played, made.roles[.primary], "\(String(cover, radix: 16))")
            XCTAssertGreaterThanOrEqual(contrast(made), 3)
        }
        for cover: UInt32 in [0xff80_8080, 0xff10_1010, 0xfff4_f4f4, 0xff70_7476] {
            let made = colours([cover])
            XCTAssertGreaterThanOrEqual(contrast(made), 7, "\(String(cover, radix: 16))")
            XCTAssertLessThanOrEqual(made.progress.remaining.alphaUnit, 0.241)
        }
        // a grey accent of middling lightness: what is played goes lighter, what is left fainter
        var dull = ColorRoles()
        dull[.background] = ColorValue(0xff14_1414)
        dull[.primary] = ColorValue(0xff8a_8a8a)
        let lifted = ProgressColors(roles: dull)
        XCTAssertGreaterThan(lifted.played.luminance709, dull[.primary].luminance709)
        XCTAssertLessThan(lifted.remaining.alphaUnit, 0.2)
        XCTAssertGreaterThanOrEqual(contrast((dull, lifted)), 7)
    }

    func testArtworkPaletteExtraction() {
        let side = 32
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0 ..< side {
            for x in 0 ..< side {
                let i = (y * side + x) * 4
                if x < side / 2 {
                    rgba[i] = 220; rgba[i + 1] = 40; rgba[i + 2] = 90; rgba[i + 3] = 255
                } else {
                    rgba[i] = 40; rgba[i + 1] = 160; rgba[i + 2] = 230; rgba[i + 3] = 255
                }
            }
        }
        let extracted = ArtworkPalette.extract(rgba: rgba, width: side, height: side)
        XCTAssertNotNil(extracted)
        XCTAssertEqual(extracted?.colors.count, ArtworkPalette.count)
        XCTAssertEqual(extracted?.weights.count, ArtworkPalette.count)
        XCTAssertEqual(extracted?.weights.reduce(0, +) ?? 0, 1.0, accuracy: 1e-6)
    }
}
