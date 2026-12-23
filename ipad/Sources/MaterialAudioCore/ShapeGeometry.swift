// SPDX-License-Identifier: GPL-3.0-or-later
// Ported from rounded-polygon-qmljs (https://github.com/end-4/rounded-polygon-qmljs,
// commit e31ec4cb4ebf6a46b267f5c42eabf6874916fa16, Apache-2.0; originally from
// AndroidX graphics-shapes, Copyright The Android Open Source Project, Apache-2.0).
// Adapted 2026-12-23 for Swift / MaterialAudioCore.
import Foundation

public struct ShapePoint: Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = ShapePoint(0, 0)

    public var distance: Double { (x * x + y * y).squareRoot() }
    public var distanceSquared: Double { x * x + y * y }

    public func dot(_ other: ShapePoint) -> Double { x * other.x + y * other.y }
    public func clockwise(_ other: ShapePoint) -> Bool { x * other.y - y * other.x > 0 }
    public func rotate90() -> ShapePoint { ShapePoint(-y, x) }

    public func direction() -> ShapePoint {
        let d = distance
        return d > 0 ? ShapePoint(x / d, y / d) : .zero
    }

    public func rotated(degrees: Double, around center: ShapePoint = .zero) -> ShapePoint {
        let rad = degrees * .pi / 180
        let off = self - center
        let c = cos(rad)
        let s = sin(rad)
        return ShapePoint(off.x * c - off.y * s + center.x, off.x * s + off.y * c + center.y)
    }

    public static func + (lhs: ShapePoint, rhs: ShapePoint) -> ShapePoint { ShapePoint(lhs.x + rhs.x, lhs.y + rhs.y) }
    public static func - (lhs: ShapePoint, rhs: ShapePoint) -> ShapePoint { ShapePoint(lhs.x - rhs.x, lhs.y - rhs.y) }
    public static func * (lhs: ShapePoint, rhs: Double) -> ShapePoint { ShapePoint(lhs.x * rhs, lhs.y * rhs) }
    public static func / (lhs: ShapePoint, rhs: Double) -> ShapePoint { ShapePoint(lhs.x / rhs, lhs.y / rhs) }

    public static func interpolate(_ a: ShapePoint, _ b: ShapePoint, _ t: Double) -> ShapePoint {
        ShapePoint(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
    }
}

public struct ShapeCubic: Equatable, Hashable, Sendable {
    public var anchor0: ShapePoint
    public var control0: ShapePoint
    public var control1: ShapePoint
    public var anchor1: ShapePoint

    public init(_ anchor0: ShapePoint, _ control0: ShapePoint, _ control1: ShapePoint, _ anchor1: ShapePoint) {
        self.anchor0 = anchor0
        self.control0 = control0
        self.control1 = control1
        self.anchor1 = anchor1
    }

    static let distanceEpsilon = 1e-4

    public func point(at t: Double) -> ShapePoint {
        let u = 1 - t
        let a = u * u * u
        let b = 3 * t * u * u
        let c = 3 * t * t * u
        let d = t * t * t
        return ShapePoint(
            anchor0.x * a + control0.x * b + control1.x * c + anchor1.x * d,
            anchor0.y * a + control0.y * b + control1.y * c + anchor1.y * d
        )
    }

    public var isZeroLength: Bool {
        abs(anchor0.x - anchor1.x) < Self.distanceEpsilon && abs(anchor0.y - anchor1.y) < Self.distanceEpsilon
    }

    public func reversed() -> ShapeCubic {
        ShapeCubic(anchor1, control1, control0, anchor0)
    }

    public func split(at t: Double) -> (ShapeCubic, ShapeCubic) {
        let u = 1 - t
        let mid = point(at: t)
        let a = ShapeCubic(
            anchor0,
            ShapePoint(anchor0.x * u + control0.x * t, anchor0.y * u + control0.y * t),
            ShapePoint(
                anchor0.x * u * u + control0.x * 2 * u * t + control1.x * t * t,
                anchor0.y * u * u + control0.y * 2 * u * t + control1.y * t * t
            ),
            mid
        )
        let b = ShapeCubic(
            mid,
            ShapePoint(
                control0.x * u * u + control1.x * 2 * u * t + anchor1.x * t * t,
                control0.y * u * u + control1.y * 2 * u * t + anchor1.y * t * t
            ),
            ShapePoint(control1.x * u + anchor1.x * t, control1.y * u + anchor1.y * t),
            anchor1
        )
        return (a, b)
    }

    public func transformed(_ f: (ShapePoint) -> ShapePoint) -> ShapeCubic {
        ShapeCubic(f(anchor0), f(control0), f(control1), f(anchor1))
    }

    public func approximateBounds() -> (minX: Double, minY: Double, maxX: Double, maxY: Double) {
        if isZeroLength {
            return (anchor0.x, anchor0.y, anchor0.x, anchor0.y)
        }
        let minX = min(min(anchor0.x, anchor1.x), min(control0.x, control1.x))
        let minY = min(min(anchor0.y, anchor1.y), min(control0.y, control1.y))
        let maxX = max(max(anchor0.x, anchor1.x), max(control0.x, control1.x))
        let maxY = max(max(anchor0.y, anchor1.y), max(control0.y, control1.y))
        return (minX, minY, maxX, maxY)
    }

    public static func straightLine(from a: ShapePoint, to b: ShapePoint) -> ShapeCubic {
        ShapeCubic(a, .interpolate(a, b, 1.0 / 3.0), .interpolate(a, b, 2.0 / 3.0), b)
    }

    public static func circularArc(center: ShapePoint, from p0: ShapePoint, to p1: ShapePoint) -> ShapeCubic {
        let p0d = (p0 - center).direction()
        let p1d = (p1 - center).direction()
        let rotatedP0 = p0d.rotate90()
        let rotatedP1 = p1d.rotate90()
        let clockwise = rotatedP0.dot(p1 - center) >= 0
        let cosa = p0d.dot(p1d)
        if cosa > 0.999 {
            return straightLine(from: p0, to: p1)
        }
        let k = (p0 - center).distance * (4.0 / 3.0)
            * ((2 * (1 - cosa)).squareRoot() - (max(0, 1 - cosa * cosa)).squareRoot())
            / (1 - cosa) * (clockwise ? 1 : -1)
        return ShapeCubic(p0, p0 + rotatedP0 * k, p1 - rotatedP1 * k, p1)
    }
}

public struct ShapeCornerRounding: Equatable, Hashable, Sendable {
    public var radius: Double
    public var smoothing: Double

    public init(_ radius: Double = 0, _ smoothing: Double = 0) {
        self.radius = radius
        self.smoothing = smoothing
    }

    public static let unrounded = ShapeCornerRounding(0, 0)
}

struct ShapeRoundedCorner {
    let p0: ShapePoint
    let p1: ShapePoint
    let p2: ShapePoint
    let d1: ShapePoint
    let d2: ShapePoint
    let cornerRadius: Double
    let smoothing: Double
    let cosAngle: Double
    let sinAngle: Double
    let expectedRoundCut: Double

    var expectedCut: Double { (1 + smoothing) * expectedRoundCut }

    init(p0: ShapePoint, p1: ShapePoint, p2: ShapePoint, rounding: ShapeCornerRounding) {
        self.p0 = p0
        self.p1 = p1
        self.p2 = p2
        let v01 = p0 - p1
        let v21 = p2 - p1
        let d01 = v01.distance
        let d21 = v21.distance
        if d01 > 0 && d21 > 0 {
            d1 = v01 / d01
            d2 = v21 / d21
            cornerRadius = rounding.radius
            smoothing = rounding.smoothing
            cosAngle = d1.dot(d2)
            sinAngle = max(0, 1 - cosAngle * cosAngle).squareRoot()
            expectedRoundCut = sinAngle > 1e-3 ? cornerRadius * (cosAngle + 1) / sinAngle : 0
        } else {
            d1 = .zero
            d2 = .zero
            cornerRadius = 0
            smoothing = 0
            cosAngle = 0
            sinAngle = 0
            expectedRoundCut = 0
        }
    }

    func cubics(allowedCut0: Double, allowedCut1: Double) -> [ShapeCubic] {
        let allowedCut = min(allowedCut0, allowedCut1)
        let eps = ShapeCubic.distanceEpsilon
        if expectedRoundCut < eps || allowedCut < eps || cornerRadius < eps {
            return [.straightLine(from: p1, to: p1)]
        }
        let actualRoundCut = min(allowedCut, expectedRoundCut)
        let actualSmoothing0 = actualSmoothing(allowedCut: allowedCut0)
        let actualSmoothing1 = actualSmoothing(allowedCut: allowedCut1)
        let actualR = cornerRadius * actualRoundCut / expectedRoundCut
        let centerDistance = (actualR * actualR + actualRoundCut * actualRoundCut).squareRoot()
        let center = p1 + ((d1 + d2) / 2).direction() * centerDistance
        let intersection0 = p1 + d1 * actualRoundCut
        let intersection2 = p1 + d2 * actualRoundCut

        let flanking0 = computeFlankingCurve(
            actualRoundCut: actualRoundCut,
            actualSmoothing: actualSmoothing0,
            corner: p1,
            sideStart: p0,
            circleSegmentIntersection: intersection0,
            otherCircleSegmentIntersection: intersection2,
            circleCenter: center,
            actualR: actualR
        )
        let flanking2 = computeFlankingCurve(
            actualRoundCut: actualRoundCut,
            actualSmoothing: actualSmoothing1,
            corner: p1,
            sideStart: p2,
            circleSegmentIntersection: intersection2,
            otherCircleSegmentIntersection: intersection0,
            circleCenter: center,
            actualR: actualR
        ).reversed()

        return [
            flanking0,
            .circularArc(center: center, from: flanking0.anchor1, to: flanking2.anchor0),
            flanking2,
        ]
    }

    private func actualSmoothing(allowedCut: Double) -> Double {
        if allowedCut > expectedCut {
            return smoothing
        } else if allowedCut > expectedRoundCut {
            return smoothing * (allowedCut - expectedRoundCut) / (expectedCut - expectedRoundCut)
        } else {
            return 0
        }
    }

    private func computeFlankingCurve(
        actualRoundCut: Double,
        actualSmoothing: Double,
        corner: ShapePoint,
        sideStart: ShapePoint,
        circleSegmentIntersection: ShapePoint,
        otherCircleSegmentIntersection: ShapePoint,
        circleCenter: ShapePoint,
        actualR: Double
    ) -> ShapeCubic {
        let sideDirection = (sideStart - corner).direction()
        let curveStart = corner + sideDirection * (actualRoundCut * (1 + actualSmoothing))
        let p = ShapePoint.interpolate(
            circleSegmentIntersection,
            (circleSegmentIntersection + otherCircleSegmentIntersection) / 2,
            actualSmoothing
        )
        let curveEnd = circleCenter + (p - circleCenter).direction() * actualR
        let circleTangent = (curveEnd - circleCenter).rotate90()
        let anchorEnd = lineIntersection(sideStart, sideDirection, curveEnd, circleTangent) ?? circleSegmentIntersection
        let anchorStart = (curveStart + anchorEnd * 2) / 3
        return ShapeCubic(curveStart, anchorStart, anchorEnd, curveEnd)
    }

    private func lineIntersection(_ p0: ShapePoint, _ d0: ShapePoint, _ p1: ShapePoint, _ d1: ShapePoint) -> ShapePoint? {
        let rotatedD1 = d1.rotate90()
        let den = d0.dot(rotatedD1)
        let eps = ShapeCubic.distanceEpsilon
        if abs(den) < eps { return nil }
        let num = (p1 - p0).dot(rotatedD1)
        if abs(den) < eps * abs(num) { return nil }
        return p0 + d0 * (num / den)
    }
}

struct ShapeFeature {
    var cubics: [ShapeCubic]
    func transformed(_ f: (ShapePoint) -> ShapePoint) -> ShapeFeature {
        ShapeFeature(cubics: cubics.map { $0.transformed(f) })
    }
}

struct ShapeRoundedPolygon {
    let features: [ShapeFeature]
    let center: ShapePoint
    let cubics: [ShapeCubic]

    init(features: [ShapeFeature], center: ShapePoint) {
        self.features = features
        self.center = center
        self.cubics = Self.buildCubicList(features: features, center: center)
    }

    func transformed(_ f: (ShapePoint) -> ShapePoint) -> ShapeRoundedPolygon {
        ShapeRoundedPolygon(features: features.map { $0.transformed(f) }, center: f(center))
    }

    func rotated(degrees: Double) -> ShapeRoundedPolygon {
        let r = degrees * .pi / 180
        let c = cos(r)
        let s = sin(r)
        return transformed { ShapePoint($0.x * c - $0.y * s, $0.x * s + $0.y * c) }
    }

    func scaled(x sx: Double, y sy: Double) -> ShapeRoundedPolygon {
        transformed { ShapePoint($0.x * sx, $0.y * sy) }
    }

    func normalized() -> ShapeRoundedPolygon {
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        for cubic in cubics {
            let b = cubic.approximateBounds()
            minX = min(minX, b.minX)
            minY = min(minY, b.minY)
            maxX = max(maxX, b.maxX)
            maxY = max(maxY, b.maxY)
        }
        let width = maxX - minX
        let height = maxY - minY
        let side = max(width, height)
        guard side > 0 else { return self }
        let offsetX = (side - width) / 2 - minX
        let offsetY = (side - height) / 2 - minY
        return transformed { ShapePoint(($0.x + offsetX) / side, ($0.y + offsetY) / side) }
    }

    private static func buildCubicList(features: [ShapeFeature], center: ShapePoint) -> [ShapeCubic] {
        var result: [ShapeCubic] = []
        var firstCubic: ShapeCubic?
        var lastCubic: ShapeCubic?
        var firstSplitStart: [ShapeCubic]?
        var firstSplitEnd: [ShapeCubic]?

        if let first = features.first, first.cubics.count == 3 {
            let (start, end) = first.cubics[1].split(at: 0.5)
            firstSplitStart = [first.cubics[0], start]
            firstSplitEnd = [end, first.cubics[2]]
        }

        for i in 0 ... features.count {
            let featureCubics: [ShapeCubic]
            if i == 0, let end = firstSplitEnd {
                featureCubics = end
            } else if i == features.count {
                if let start = firstSplitStart {
                    featureCubics = start
                } else {
                    break
                }
            } else {
                featureCubics = features[i].cubics
            }

            for cubic in featureCubics {
                if !cubic.isZeroLength {
                    if let last = lastCubic {
                        result.append(last)
                    }
                    lastCubic = cubic
                    if firstCubic == nil {
                        firstCubic = cubic
                    }
                } else if var last = lastCubic {
                    last.anchor1 = cubic.anchor1
                    lastCubic = last
                }
            }
        }

        if let last = lastCubic, let first = firstCubic {
            result.append(ShapeCubic(last.anchor0, last.control0, last.control1, first.anchor0))
        } else {
            result.append(ShapeCubic(center, center, center, center))
        }
        return result
    }

    static func fromVertices(
        _ vertices: [ShapePoint],
        rounding: ShapeCornerRounding = .unrounded,
        perVertexRounding: [ShapeCornerRounding]? = nil,
        center: ShapePoint? = nil
    ) -> ShapeRoundedPolygon {
        let n = vertices.count
        var roundedCorners: [ShapeRoundedCorner] = []
        roundedCorners.reserveCapacity(n)
        for i in 0 ..< n {
            let vtxRounding = perVertexRounding?[i] ?? rounding
            let prev = vertices[(i + n - 1) % n]
            let curr = vertices[i]
            let next = vertices[(i + 1) % n]
            roundedCorners.append(ShapeRoundedCorner(p0: prev, p1: curr, p2: next, rounding: vtxRounding))
        }

        var cutAdjusts: [(Double, Double)] = []
        cutAdjusts.reserveCapacity(n)
        for ix in 0 ..< n {
            let nextIx = (ix + 1) % n
            let expectedRoundCut = roundedCorners[ix].expectedRoundCut + roundedCorners[nextIx].expectedRoundCut
            let expectedCut = roundedCorners[ix].expectedCut + roundedCorners[nextIx].expectedCut
            let sideSize = (vertices[ix] - vertices[nextIx]).distance
            if expectedRoundCut > sideSize {
                cutAdjusts.append((sideSize / expectedRoundCut, 0))
            } else if expectedCut > sideSize {
                cutAdjusts.append((1, (sideSize - expectedRoundCut) / (expectedCut - expectedRoundCut)))
            } else {
                cutAdjusts.append((1, 1))
            }
        }

        var corners: [[ShapeCubic]] = []
        corners.reserveCapacity(n)
        for i in 0 ..< n {
            let adj0 = cutAdjusts[(i + n - 1) % n]
            let adj1 = cutAdjusts[i]
            let cut0 = roundedCorners[i].expectedRoundCut * adj0.0
                + (roundedCorners[i].expectedCut - roundedCorners[i].expectedRoundCut) * adj0.1
            let cut1 = roundedCorners[i].expectedRoundCut * adj1.0
                + (roundedCorners[i].expectedCut - roundedCorners[i].expectedRoundCut) * adj1.1
            corners.append(roundedCorners[i].cubics(allowedCut0: cut0, allowedCut1: cut1))
        }

        var features: [ShapeFeature] = []
        features.reserveCapacity(n * 2)
        for i in 0 ..< n {
            features.append(ShapeFeature(cubics: corners[i]))
            let endPt = corners[i][corners[i].count - 1].anchor1
            let startPt = corners[(i + 1) % n][0].anchor0
            features.append(ShapeFeature(cubics: [.straightLine(from: endPt, to: startPt)]))
        }

        let resolvedCenter: ShapePoint
        if let center {
            resolvedCenter = center
        } else {
            let sum = vertices.reduce(ShapePoint.zero, +)
            resolvedCenter = sum / Double(max(1, n))
        }
        return ShapeRoundedPolygon(features: features, center: resolvedCenter)
    }

    static func fromNumVertices(
        _ numVertices: Int,
        radius: Double = 1,
        center: ShapePoint = .zero,
        rounding: ShapeCornerRounding = .unrounded,
        perVertexRounding: [ShapeCornerRounding]? = nil
    ) -> ShapeRoundedPolygon {
        let vertices = (0 ..< numVertices).map { i -> ShapePoint in
            let angle = .pi / Double(numVertices) * 2 * Double(i)
            return ShapePoint(cos(angle) * radius + center.x, sin(angle) * radius + center.y)
        }
        return fromVertices(vertices, rounding: rounding, perVertexRounding: perVertexRounding, center: center)
    }

    static func circle(numVertices: Int = 8, radius: Double = 1, center: ShapePoint = .zero) -> ShapeRoundedPolygon {
        let theta = .pi / Double(numVertices)
        let polygonRadius = radius / cos(theta)
        return fromNumVertices(numVertices, radius: polygonRadius, center: center, rounding: ShapeCornerRounding(radius))
    }

    static func rectangle(
        width: Double,
        height: Double,
        rounding: ShapeCornerRounding = .unrounded,
        perVertexRounding: [ShapeCornerRounding]? = nil,
        center: ShapePoint = .zero
    ) -> ShapeRoundedPolygon {
        let left = center.x - width / 2
        let top = center.y - height / 2
        let right = center.x + width / 2
        let bottom = center.y + height / 2
        return fromVertices(
            [ShapePoint(right, bottom), ShapePoint(left, bottom), ShapePoint(left, top), ShapePoint(right, top)],
            rounding: rounding,
            perVertexRounding: perVertexRounding,
            center: center
        )
    }

    static func star(
        numVerticesPerRadius: Int,
        radius: Double = 1,
        innerRadius: Double = 0.5,
        rounding: ShapeCornerRounding = .unrounded,
        center: ShapePoint = .zero
    ) -> ShapeRoundedPolygon {
        var vertices: [ShapePoint] = []
        vertices.reserveCapacity(numVerticesPerRadius * 2)
        for i in 0 ..< numVerticesPerRadius {
            let outerAngle = .pi / Double(numVerticesPerRadius) * 2 * Double(i)
            vertices.append(ShapePoint(cos(outerAngle) * radius + center.x, sin(outerAngle) * radius + center.y))
            let innerAngle = .pi / Double(numVerticesPerRadius) * Double(2 * i + 1)
            vertices.append(ShapePoint(cos(innerAngle) * innerRadius + center.x, sin(innerAngle) * innerRadius + center.y))
        }
        return fromVertices(vertices, rounding: rounding, center: center)
    }
}

/// One shape's normalised unit-square (`[0, 1] x [0, 1]`) geometry: exact cubic
/// Bezier segments for resting outlines and 144 uniform arc-length clockwise
/// samples starting from 12 o'clock for smooth morphing (including overshoot)
/// between any two shapes in the library.
public struct ShapeOutline: Equatable, Sendable {
    public static let sampleCount = 144

    public let cubics: [ShapeCubic]
    public let samples: [ShapePoint]

    public init(cubics: [ShapeCubic]) {
        self.cubics = cubics
        var dense: [ShapePoint] = []
        let stepsPerCubic = 16
        dense.reserveCapacity(cubics.count * stepsPerCubic)
        for cubic in cubics {
            for s in 0 ..< stepsPerCubic {
                dense.append(cubic.point(at: Double(s) / Double(stepsPerCubic)))
            }
        }
        self.samples = Self.resampleClockwiseFromTop(dense, count: Self.sampleCount)
    }

    public init(polar points: [ShapePoint]) {
        let aligned = Self.resampleClockwiseFromTop(points, count: Self.sampleCount)
        self.samples = aligned
        var segments: [ShapeCubic] = []
        segments.reserveCapacity(aligned.count)
        for i in 0 ..< aligned.count {
            segments.append(.straightLine(from: aligned[i], to: aligned[(i + 1) % aligned.count]))
        }
        self.cubics = segments
    }

    /// Interpolates every sample point between two outlines; values past 1
    /// exaggerate the destination shape just like `MaterialShapeItem`'s SDF
    /// spring overshoot.
    public static func morphed(from a: ShapeOutline, to b: ShapeOutline, progress: Double) -> [ShapePoint] {
        let count = min(a.samples.count, b.samples.count)
        var out: [ShapePoint] = []
        out.reserveCapacity(count)
        for i in 0 ..< count {
            out.append(.interpolate(a.samples[i], b.samples[i], progress))
        }
        return out
    }

    private static func resampleClockwiseFromTop(_ raw: [ShapePoint], count: Int) -> [ShapePoint] {
        guard raw.count >= 3 else {
            return Array(repeating: ShapePoint(0.5, 0.5), count: count)
        }
        var pts = raw
        // Ensure clockwise winding in y-down screen coordinates (positive signed area).
        var area = 0.0
        for i in 0 ..< pts.count {
            let p = pts[i]
            let q = pts[(i + 1) % pts.count]
            area += p.x * q.y - q.x * p.y
        }
        if area < 0 {
            pts.reverse()
        }

        // Cumulative arc length around the closed loop.
        var cumulative: [Double] = [0]
        cumulative.reserveCapacity(pts.count + 1)
        var total = 0.0
        for i in 0 ..< pts.count {
            total += (pts[(i + 1) % pts.count] - pts[i]).distance
            cumulative.append(total)
        }
        guard total > 0 else {
            return Array(repeating: ShapePoint(0.5, 0.5), count: count)
        }

        var uniform: [ShapePoint] = []
        uniform.reserveCapacity(count)
        var seg = 0
        for i in 0 ..< count {
            let target = total * Double(i) / Double(count)
            while seg + 1 < pts.count && cumulative[seg + 1] < target {
                seg += 1
            }
            let segLen = cumulative[seg + 1] - cumulative[seg]
            let frac = segLen > 0 ? (target - cumulative[seg]) / segLen : 0
            uniform.append(.interpolate(pts[seg], pts[(seg + 1) % pts.count], frac))
        }

        // Start at the sample closest to 12 o'clock (angle -pi/2 from center (0.5, 0.5)).
        var bestIndex = 0
        var bestDiff = Double.greatestFiniteMagnitude
        for i in 0 ..< uniform.count {
            let angle = atan2(uniform[i].y - 0.5, uniform[i].x - 0.5)
            var diff = angle - (-.pi / 2)
            while diff > .pi { diff -= 2 * .pi }
            while diff < -.pi { diff += 2 * .pi }
            let mag = abs(diff)
            if mag < bestDiff {
                bestDiff = mag
                bestIndex = i
            }
        }
        if bestIndex == 0 {
            return uniform
        }
        return Array(uniform[bestIndex...]) + Array(uniform[..<bestIndex])
    }
}
