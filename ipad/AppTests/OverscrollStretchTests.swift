// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import XCTest
@testable import MaterialAudio

/// A list pulled past its end keeps its place and stretches from that edge.
@MainActor
final class OverscrollStretchTests: XCTestCase {
    /// Where a point of a view 400 high is drawn, once the list has bounced.
    private func drawn(_ y: CGFloat, past: CGFloat, extent: CGFloat = 400) -> CGFloat {
        let transform = OverscrollStretch.transform(past: past, extent: extent, horizontal: false)
        return extent / 2 + transform.m22 * (y - extent / 2) + transform.m42
    }

    func testTheEdgeStaysWhereItIs() {
        // pulled down by 60, the first row is at 60 and is drawn at the top
        XCTAssertEqual(drawn(60, past: -60), 0, accuracy: 0.001)
        XCTAssertEqual(drawn(340, past: 60), 400, accuracy: 0.001)
        XCTAssertGreaterThan(drawn(260, past: -60), 200)
        XCTAssertLessThan(drawn(260, past: -60), 200 * (1 + OverscrollStretch.most))
        XCTAssertEqual(drawn(123, past: 0), 123, accuracy: 0.001)
    }

    func testStretchIsThePCs() {
        XCTAssertEqual(OverscrollStretch.amount(pull: 95), 0.035, accuracy: 0.0001)
        XCTAssertLessThan(OverscrollStretch.amount(pull: 100_000), 0.07)
        // UIScrollView shows (1 - 1 / (0.55 x / d + 1)) d of a pull of x
        let shown = (1 - 1 / (0.55 * 95 / 400 + 1)) * 400
        XCTAssertEqual(OverscrollStretch.pull(shown: shown, extent: 400), 95, accuracy: 0.001)
    }

    func testAListOfTheAppStretches() throws {
        let list = ScrollView {
            Color.red.frame(height: 2000).overscrollStretch()
        }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        window.rootViewController = UIHostingController(rootView: list.ignoresSafeArea())
        window.isHidden = false
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        func find(_ view: UIView) -> UIScrollView? {
            (view as? UIScrollView) ?? view.subviews.lazy.compactMap(find).first
        }
        let scroll = try XCTUnwrap(find(window))
        let top = -scroll.adjustedContentInset.top
        scroll.contentOffset.y = top - 50
        XCTAssertGreaterThan(scroll.layer.sublayerTransform.m22, 1)
        scroll.contentOffset.y = top + 200
        XCTAssertTrue(CATransform3DIsIdentity(scroll.layer.sublayerTransform))
        window.isHidden = true
    }
}
