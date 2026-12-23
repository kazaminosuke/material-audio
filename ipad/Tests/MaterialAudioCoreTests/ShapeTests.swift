// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MaterialAudioCore

final class ShapeTests: XCTestCase {
    func testAll37ShapesBuildValidNormalizedOutlines() {
        XCTAssertEqual(ShapeCatalog.names.count, 37)
        for name in ShapeCatalog.names {
            let outline = ShapeCatalog.outline(named: name)
            XCTAssertFalse(outline.cubics.isEmpty, "empty cubics for \(name)")
            XCTAssertEqual(outline.samples.count, ShapeOutline.sampleCount, "sample count for \(name)")
            var area = 0.0
            for i in 0 ..< outline.samples.count {
                let p = outline.samples[i]
                let q = outline.samples[(i + 1) % outline.samples.count]
                XCTAssertTrue(p.x.isFinite && p.y.isFinite, "non-finite sample in \(name)")
                XCTAssertGreaterThanOrEqual(p.x, -0.05, "x out of bounds in \(name)")
                XCTAssertLessThanOrEqual(p.x, 1.05, "x out of bounds in \(name)")
                XCTAssertGreaterThanOrEqual(p.y, -0.05, "y out of bounds in \(name)")
                XCTAssertLessThanOrEqual(p.y, 1.05, "y out of bounds in \(name)")
                area += p.x * q.y - q.x * p.y
            }
            XCTAssertGreaterThan(area, 0, "expected clockwise winding in \(name)")
        }
    }

    func testUnknownShapeFallsBackToCircle() {
        XCTAssertEqual(ShapeCatalog.outline(named: "nonexistent"), ShapeCatalog.outline(named: "circle"))
    }

    func testMorphEndpointsAndOvershoot() {
        let a = ShapeCatalog.outline(named: "softCookie")
        let b = ShapeCatalog.outline(named: "cookie9")
        let at0 = ShapeOutline.morphed(from: a, to: b, progress: 0)
        let at1 = ShapeOutline.morphed(from: a, to: b, progress: 1)
        let over = ShapeOutline.morphed(from: a, to: b, progress: 1.15)
        XCTAssertEqual(at0.count, ShapeOutline.sampleCount)
        XCTAssertEqual(at1.count, ShapeOutline.sampleCount)
        XCTAssertEqual(over.count, ShapeOutline.sampleCount)
        for i in 0 ..< ShapeOutline.sampleCount {
            XCTAssertEqual(at0[i].x, a.samples[i].x, accuracy: 1e-9)
            XCTAssertEqual(at1[i].y, b.samples[i].y, accuracy: 1e-9)
        }
    }

    func testPolarParamsMatchPCShapes() {
        XCTAssertEqual(ShapeCatalog.params(for: "softCookie"), ShapePolarParams(5, 0.06, 1.15, 0))
        XCTAssertEqual(ShapeCatalog.params(for: "squircle"), ShapePolarParams(0, 0, 4, 1))
        XCTAssertTrue(ShapeCatalog.params(for: "squircle").isSuperellipse)
        XCTAssertEqual(ShapeCatalog.params(for: "cookie9"), ShapePolarParams(9, 0.09, 1, 0))
    }
}
