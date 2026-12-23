// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MaterialAudioCore

/// The PC's own test of the same layout (tests/tst_spectrum.cpp), and the sizes
/// it gives at an iPad Air's window.
final class ImmersiveLayoutTests: XCTestCase {
    func testTheBudgetHoldsAtEverySize() {
        for height in [560.0, 600, 680, 720, 900, 1440] {
            for width in [1000.0, 1280, 1920] {
                for spectrum in [false, true] {
                    let normal = ImmersiveLayout(windowWidth: width, windowHeight: height, showsSpectrum: spectrum)
                    var panel = normal
                    panel.showsPanel = true
                    XCTAssertEqual(normal.contentHeight, panel.contentHeight)
                    XCTAssertEqual(normal.spectrumHeight, panel.spectrumHeight)
                    for layout in [normal, panel] {
                        let used = ImmersiveLayout.topBarHeight + layout.contentHeight + layout.spectrumSpacing
                            + layout.spectrumHeight + ImmersiveLayout.bottomPadding
                        XCTAssertEqual(used, height, accuracy: 0.01)
                        XCTAssertLessThanOrEqual(layout.artworkSize + layout.chromeHeight, layout.contentHeight)
                        XCTAssertGreaterThanOrEqual(layout.artworkSize, 80, "the artwork stays usable in a small window")
                    }
                }
            }
        }
    }

    func testAnIPadAirLyingDown() {
        var layout = ImmersiveLayout(windowWidth: 1180, windowHeight: 820)
        XCTAssertEqual(layout.spectrumHeight, 139.4, accuracy: 0.001)
        XCTAssertEqual(layout.contentHeight, 576.6, accuracy: 0.001)
        XCTAssertFalse(layout.compactSpacing)
        XCTAssertEqual(layout.scale, 1)
        XCTAssertEqual(layout.titleHeight, 72)
        XCTAssertEqual(layout.titleFontSize, 30)
        XCTAssertEqual(layout.artworkSize, 258.6, accuracy: 0.001)
        layout.showsPanel = true
        XCTAssertEqual(layout.artworkSize, 258.6, accuracy: 0.001)
        layout.showsSpectrum = false
        layout.circular = true
        XCTAssertEqual(layout.contentHeight, 732)
        XCTAssertEqual(layout.artworkSize, 820 * 0.42, accuracy: 0.001)
    }

    func testAShortWindowTightensUp() {
        let layout = ImmersiveLayout(windowWidth: 900, windowHeight: 500)
        XCTAssertTrue(layout.compactSpacing)
        XCTAssertEqual(layout.contentSpacing, 12)
        XCTAssertEqual(layout.titleHeight, 64)
        XCTAssertEqual(layout.titleFontSize, 26)
        XCTAssertEqual(layout.chromeHeight, 274)
    }

    func testALargeWindowDrawsEverythingLarger() {
        let layout = ImmersiveLayout(windowWidth: 2560, windowHeight: 1440)
        XCTAssertEqual(layout.scale, 1.6)
        XCTAssertEqual(layout.titleFontSize, 48)
        XCTAssertEqual(layout.artworkSize, 608, accuracy: 0.001)
    }
}
