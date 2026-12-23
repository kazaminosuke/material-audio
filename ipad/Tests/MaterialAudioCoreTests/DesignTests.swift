// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MaterialAudioCore

final class DesignTests: XCTestCase {
    func testSixSpringsAndReducedMotion() {
        XCTAssertEqual(MotionSpring.allCases.count, 6)
        for motion in MotionSpring.allCases {
            XCTAssertEqual(motion.dampingRatio(reduced: true), 1)
            XCTAssertEqual(motion.dampingRatio(reduced: false) < 1, motion.isSpatial)
            XCTAssertGreaterThan(motion.damping(reduced: false), 0)
        }
    }

    func testTextStaysReadableForEveryHue() {
        for step in 0 ..< 36 {
            for dark in [false, true] {
                let p = Palette(seed: Palette.seed(for: UInt64(step * 10)), dark: dark)
                XCTAssertGreaterThan(p.onSurface.contrast(with: p.surface), 7)
                XCTAssertGreaterThan(p.onSurface.contrast(with: p.surfaceContainerHighest), 7)
                XCTAssertGreaterThan(p.onSurfaceVariant.contrast(with: p.surfaceContainerHigh), 4.5)
                XCTAssertGreaterThan(p.onPrimary.contrast(with: p.primary), 4.5)
                XCTAssertGreaterThan(p.onPrimaryContainer.contrast(with: p.primaryContainer), 4.5)
                XCTAssertGreaterThan(p.onSecondaryContainer.contrast(with: p.secondaryContainer), 4.5)
                XCTAssertGreaterThan(p.primary.contrast(with: p.surface), 3)
            }
        }
        XCTAssertLessThan(Palette(seed: RGB(1, 0, 0), dark: true).surface.luminance, 0.02)
    }
}
