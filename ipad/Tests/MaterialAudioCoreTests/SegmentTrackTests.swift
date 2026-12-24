// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MaterialAudioCore

final class SegmentTrackTests: XCTestCase {
    private let track = SegmentTrack([
        .init(start: 0, width: 40),
        .init(start: 40, width: 80, enabled: false),
        .init(start: 120, width: 60),
    ])

    func testPillFollowsTheFingerAndTakesTheWidthsOnItsWay() {
        XCTAssertEqual(track.pill(at: 20), .init(middle: 20, width: 40))
        XCTAssertEqual(track.pill(at: 50), .init(middle: 50, width: 60))
        XCTAssertEqual(track.pill(at: 80), .init(middle: 80, width: 80))
        XCTAssertEqual(track.pill(at: 115), .init(middle: 115, width: 70))
        XCTAssertNil(SegmentTrack([]).pill(at: 3))
    }

    func testPillGivesWayPastTheEndsOnlyALittle() throws {
        let left = try XCTUnwrap(track.pill(at: -500))
        XCTAssertEqual(left.width, 40)
        XCTAssertLessThan(left.middle, 20)
        XCTAssertGreaterThan(left.middle, 20 - SegmentTrack.stretch)
        let right = try XCTUnwrap(track.pill(at: 900))
        XCTAssertGreaterThan(right.middle, 150)
        XCTAssertLessThan(right.middle, 150 + SegmentTrack.stretch)
    }

    func testLetGoGoesToTheNearestThatCanBeChosen() {
        XCTAssertEqual(track.nearest(to: -30), 0)
        XCTAssertEqual(track.nearest(to: 80), 0)
        XCTAssertEqual(track.nearest(to: 90), 2)
        XCTAssertEqual(track.nearest(to: 400), 2)
        XCTAssertNil(SegmentTrack([.init(start: 0, width: 10, enabled: false)]).nearest(to: 2))
    }

    func testTapFindsTheSegmentUnderIt() {
        XCTAssertEqual(track.segment(at: -4), 0)
        XCTAssertEqual(track.segment(at: 39.9), 0)
        XCTAssertEqual(track.segment(at: 40), 1)
        XCTAssertEqual(track.segment(at: 190), 2)
        XCTAssertNil(SegmentTrack([]).segment(at: 0))
    }
}
