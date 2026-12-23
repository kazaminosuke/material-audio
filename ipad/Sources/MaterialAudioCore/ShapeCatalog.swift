// SPDX-License-Identifier: GPL-3.0-or-later
// Ported from rounded-polygon-qmljs/material-shapes.js (https://github.com/end-4/rounded-polygon-qmljs,
// commit e31ec4cb4ebf6a46b267f5c42eabf6874916fa16, Apache-2.0) and Swiftify's
// tools/shape_atlas/ShapeAtlasLayout.h + qml/design/Shapes.qml.
// Adapted 2026-12-23 for Swift / MaterialAudioCore.
import Foundation

/// Polar shape parameters matching `qml/design/Shapes.qml`'s `params(name)`
/// `(lobes, depth, sharpness, kind)`: kind 1 is a superellipse.
public struct ShapePolarParams: Equatable, Hashable, Sendable {
    public let lobes: Double
    public let depth: Double
    public let sharpness: Double
    public let kind: Double

    public init(_ lobes: Double, _ depth: Double, _ sharpness: Double, _ kind: Double) {
        self.lobes = lobes
        self.depth = depth
        self.sharpness = sharpness
        self.kind = kind
    }

    public var isSuperellipse: Bool { kind >= 0.5 }
}

/// Material 3 Expressive's 35 shapes plus Material Audio's 2 polar shapes
/// (`softCookie`, `squircle`), in the exact atlas order of `qml/design/Shapes.qml`.
public enum ShapeCatalog {
    public static let names: [String] = [
        "circle", "square", "slanted", "arch", "fan", "arrow", "semiCircle", "oval", "pill", "triangle", "diamond",
        "clamShell", "pentagon", "gem", "sunny", "verySunny", "cookie4", "cookie6", "cookie7", "cookie9", "cookie12",
        "ghostish", "clover4", "clover8", "burst", "softBurst", "boom", "softBoom", "flower", "puffy", "puffyDiamond",
        "pixelCircle", "pixelTriangle", "bun", "heart", "softCookie", "squircle",
    ]

    public static func params(for name: String) -> ShapePolarParams {
        switch name {
        case "cookie4": return ShapePolarParams(4, 0.12, 1, 0)
        case "cookie6": return ShapePolarParams(6, 0.1, 1, 0)
        case "cookie7": return ShapePolarParams(7, 0.1, 1, 0)
        case "cookie9": return ShapePolarParams(9, 0.09, 1, 0)
        case "cookie12": return ShapePolarParams(12, 0.07, 1, 0)
        case "softCookie": return ShapePolarParams(5, 0.06, 1.15, 0)
        case "clover4": return ShapePolarParams(4, 0.42, 0.55, 0)
        case "clover8": return ShapePolarParams(8, 0.28, 0.6, 0)
        case "sunny": return ShapePolarParams(8, 0.14, 2.2, 0)
        case "verySunny": return ShapePolarParams(8, 0.26, 2.6, 0)
        case "softBurst": return ShapePolarParams(10, 0.16, 1.5, 0)
        case "burst": return ShapePolarParams(12, 0.24, 2.8, 0)
        case "flower": return ShapePolarParams(8, 0.32, 0.45, 0)
        case "puffy": return ShapePolarParams(6, 0.18, 0.5, 0)
        case "pentagon": return ShapePolarParams(5, 0.12, 3, 0)
        case "gem": return ShapePolarParams(6, 0.08, 4, 0)
        case "squircle": return ShapePolarParams(0, 0, 4, 1)
        default: return ShapePolarParams(0, 0, 1, 0)
        }
    }

    private static let cache: [String: ShapeOutline] = {
        var map: [String: ShapeOutline] = [:]
        map.reserveCapacity(names.count)
        for name in names {
            map[name] = build(name)
        }
        return map
    }()

    /// Returns the outline for `name`; an unknown name falls back to `circle`,
    /// matching `MaterialShapeItem::cellOf`.
    public static func outline(named name: String) -> ShapeOutline {
        cache[name] ?? cache["circle"]!
    }

    // MARK: - Shape builders (material-shapes.js + polar shapes)

    private struct PointNRound {
        let point: ShapePoint
        let rounding: ShapeCornerRounding
        init(_ x: Double, _ y: Double, _ rounding: ShapeCornerRounding = .unrounded) {
            self.point = ShapePoint(x, y)
            self.rounding = rounding
        }
    }

    private static let r15 = ShapeCornerRounding(0.15)
    private static let r20 = ShapeCornerRounding(0.2)
    private static let r30 = ShapeCornerRounding(0.3)
    private static let r50 = ShapeCornerRounding(0.5)
    private static let r100 = ShapeCornerRounding(1.0)

    private static func customPolygon(
        _ points: [PointNRound],
        reps: Int = 1,
        center: ShapePoint = ShapePoint(0.5, 0.5)
    ) -> ShapeRoundedPolygon {
        let np = points.count
        var vertices: [ShapePoint] = []
        var roundings: [ShapeCornerRounding] = []
        vertices.reserveCapacity(np * reps)
        roundings.reserveCapacity(np * reps)
        for i in 0 ..< (np * reps) {
            let item = points[i % np]
            let angle = Double(i / np) * 360.0 / Double(reps)
            vertices.append(item.point.rotated(degrees: angle, around: center))
            roundings.append(item.rounding)
        }
        return ShapeRoundedPolygon.fromVertices(vertices, rounding: .unrounded, perVertexRounding: roundings, center: center)
    }

    private static func polarOutline(_ p: ShapePolarParams, steps: Int = 360) -> ShapeOutline {
        var points: [ShapePoint] = []
        points.reserveCapacity(steps)
        for step in 0 ..< steps {
            let theta = 2 * .pi * Double(step) / Double(steps)
            let edge: Double
            if p.isSuperellipse {
                let c = pow(abs(cos(theta)), p.sharpness)
                let s = pow(abs(sin(theta)), p.sharpness)
                edge = 1.0 / pow(c + s, 1.0 / p.sharpness)
            } else {
                let lobe = pow(0.5 + 0.5 * cos(p.lobes * theta), p.sharpness)
                edge = 1 - p.depth + p.depth * lobe
            }
            let r = 0.5 * edge
            points.append(ShapePoint(0.5 + r * cos(theta), 0.5 + r * sin(theta)))
        }
        return ShapeOutline(polar: points)
    }

    private static func build(_ name: String) -> ShapeOutline {
        switch name {
        case "circle":
            return ShapeOutline(cubics: ShapeRoundedPolygon.circle(numVertices: 10).rotated(degrees: 45).normalized().cubics)
        case "square":
            return ShapeOutline(cubics: ShapeRoundedPolygon.rectangle(width: 1, height: 1, rounding: r30).normalized().cubics)
        case "slanted":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.926, 0.970, ShapeCornerRounding(0.189, 0.811)),
                PointNRound(-0.021, 0.967, ShapeCornerRounding(0.187, 0.057)),
            ], reps: 2).normalized().cubics)
        case "arch":
            return ShapeOutline(cubics: ShapeRoundedPolygon.rectangle(
                width: 1, height: 1, rounding: .unrounded, perVertexRounding: [r20, r20, r100, r100]
            ).normalized().cubics)
        case "fan":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(1.004, 1.000, ShapeCornerRounding(0.148, 0.417)),
                PointNRound(0.000, 1.000, ShapeCornerRounding(0.151)),
                PointNRound(0.000, -0.003, ShapeCornerRounding(0.148)),
                PointNRound(0.978, 0.020, ShapeCornerRounding(0.803)),
            ]).normalized().cubics)
        case "arrow":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(1.225, 1.060, ShapeCornerRounding(0.211)),
                PointNRound(0.500, 0.892, ShapeCornerRounding(0.313)),
                PointNRound(-0.216, 1.050, ShapeCornerRounding(0.207)),
                PointNRound(0.499, -0.160, ShapeCornerRounding(0.215, 1.000)),
            ]).normalized().cubics)
        case "semiCircle":
            return ShapeOutline(cubics: ShapeRoundedPolygon.rectangle(
                width: 1.6, height: 1, rounding: .unrounded, perVertexRounding: [r20, r20, r100, r100]
            ).normalized().cubics)
        case "oval":
            return ShapeOutline(cubics: ShapeRoundedPolygon.circle()
                .rotated(degrees: -90)
                .scaled(x: 1, y: 0.64)
                .rotated(degrees: 135)
                .normalized().cubics)
        case "pill":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.428, -0.001, ShapeCornerRounding(0.426)),
                PointNRound(0.961, 0.039, ShapeCornerRounding(0.426)),
                PointNRound(1.001, 0.428),
                PointNRound(1.000, 0.609, ShapeCornerRounding(1.000)),
            ], reps: 2).rotated(degrees: 180).normalized().cubics)
        case "triangle":
            return ShapeOutline(cubics: ShapeRoundedPolygon.fromNumVertices(
                3, radius: 1, center: ShapePoint(0.5, 0.5), rounding: r20
            ).rotated(degrees: 30).normalized().cubics)
        case "diamond":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.500, 1.096, ShapeCornerRounding(0.151, 0.524)),
                PointNRound(0.040, 0.500, ShapeCornerRounding(0.159)),
            ], reps: 2).normalized().cubics)
        case "clamShell":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.829, 0.841, ShapeCornerRounding(0.159)),
                PointNRound(0.171, 0.841, ShapeCornerRounding(0.159)),
                PointNRound(-0.020, 0.500, ShapeCornerRounding(0.140)),
            ], reps: 2).normalized().cubics)
        case "pentagon":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.828, 0.970, ShapeCornerRounding(0.169)),
                PointNRound(0.172, 0.970, ShapeCornerRounding(0.169)),
                PointNRound(-0.030, 0.365, ShapeCornerRounding(0.164)),
                PointNRound(0.500, -0.009, ShapeCornerRounding(0.172)),
                PointNRound(1.030, 0.365, ShapeCornerRounding(0.164)),
            ]).normalized().cubics)
        case "gem":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(1.005, 0.792, ShapeCornerRounding(0.208)),
                PointNRound(0.5, 1.023, ShapeCornerRounding(0.241, 0.778)),
                PointNRound(-0.005, 0.792, ShapeCornerRounding(0.208)),
                PointNRound(0.073, 0.258, ShapeCornerRounding(0.228)),
                PointNRound(0.5, 0.000, ShapeCornerRounding(0.241, 0.778)),
                PointNRound(0.927, 0.258, ShapeCornerRounding(0.228)),
            ]).normalized().cubics)
        case "sunny":
            return ShapeOutline(cubics: ShapeRoundedPolygon.star(
                numVerticesPerRadius: 8, radius: 1, innerRadius: 0.8, rounding: r15
            ).rotated(degrees: 45).normalized().cubics)
        case "verySunny":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.500, 1.080, ShapeCornerRounding(0.085)),
                PointNRound(0.358, 0.843, ShapeCornerRounding(0.085)),
            ], reps: 8).rotated(degrees: -45).normalized().cubics)
        case "cookie4":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(1.237, 1.236, ShapeCornerRounding(0.258)),
                PointNRound(0.500, 0.918, ShapeCornerRounding(0.233)),
            ], reps: 4).normalized().cubics)
        case "cookie6":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.723, 0.884, ShapeCornerRounding(0.394)),
                PointNRound(0.500, 1.099, ShapeCornerRounding(0.398)),
            ], reps: 6).normalized().cubics)
        case "cookie7":
            let step = 360.0 / 28.0
            return ShapeOutline(cubics: ShapeRoundedPolygon.star(
                numVerticesPerRadius: 7, radius: 1, innerRadius: 0.75, rounding: r50
            ).normalized()
                .rotated(degrees: step)
                .rotated(degrees: step)
                .rotated(degrees: step)
                .rotated(degrees: step)
                .rotated(degrees: step)
                .normalized().cubics)
        case "cookie9":
            return ShapeOutline(cubics: ShapeRoundedPolygon.star(
                numVerticesPerRadius: 9, radius: 1, innerRadius: 0.8, rounding: r50
            ).rotated(degrees: 30).normalized().cubics)
        case "cookie12":
            return ShapeOutline(cubics: ShapeRoundedPolygon.star(
                numVerticesPerRadius: 12, radius: 1, innerRadius: 0.8, rounding: r50
            ).rotated(degrees: 30).normalized().cubics)
        case "ghostish":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(1.000, 1.140, ShapeCornerRounding(0.254, 0.106)),
                PointNRound(0.575, 0.906, ShapeCornerRounding(0.253)),
                PointNRound(0.425, 0.906, ShapeCornerRounding(0.253)),
                PointNRound(0.000, 1.140, ShapeCornerRounding(0.254, 0.106)),
                PointNRound(0.000, 0.000, ShapeCornerRounding(1.0)),
                PointNRound(0.500, 0.000, ShapeCornerRounding(1.0)),
                PointNRound(1.000, 0.000, ShapeCornerRounding(1.0)),
            ]).normalized().cubics)
        case "clover4":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(1.099, 0.725, ShapeCornerRounding(0.476)),
                PointNRound(0.725, 1.099, ShapeCornerRounding(0.476)),
                PointNRound(0.500, 0.926),
            ], reps: 4).normalized().cubics)
        case "clover8":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.758, 1.101, ShapeCornerRounding(0.209)),
                PointNRound(0.500, 0.964),
            ], reps: 8).normalized().cubics)
        case "burst":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.592, 0.842, ShapeCornerRounding(0.006)),
                PointNRound(0.500, 1.006, ShapeCornerRounding(0.006)),
            ], reps: 12).rotated(degrees: -30).rotated(degrees: -30).normalized().cubics)
        case "softBurst":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.193, 0.277, ShapeCornerRounding(0.053)),
                PointNRound(0.176, 0.055, ShapeCornerRounding(0.053)),
            ], reps: 10).rotated(degrees: 180).normalized().cubics)
        case "boom":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.457, 0.296, ShapeCornerRounding(0.007)),
                PointNRound(0.500, -0.051, ShapeCornerRounding(0.007)),
            ], reps: 15).rotated(degrees: 120).normalized().cubics)
        case "softBoom":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.733, 0.454),
                PointNRound(0.839, 0.437, ShapeCornerRounding(0.532)),
                PointNRound(0.949, 0.449, ShapeCornerRounding(0.439, 1.000)),
                PointNRound(0.998, 0.478, ShapeCornerRounding(0.174)),
                PointNRound(0.998, 0.522, ShapeCornerRounding(0.174)),
                PointNRound(0.949, 0.551, ShapeCornerRounding(0.439, 1.000)),
                PointNRound(0.839, 0.563, ShapeCornerRounding(0.532)),
                PointNRound(0.733, 0.546),
            ], reps: 16).rotated(degrees: 45).rotated(degrees: -360.0 / 16.0).normalized().cubics)
        case "flower":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.370, 0.187),
                PointNRound(0.416, 0.049, ShapeCornerRounding(0.381)),
                PointNRound(0.479, 0.001, ShapeCornerRounding(0.095)),
                PointNRound(0.521, 0.001, ShapeCornerRounding(0.095)),
                PointNRound(0.584, 0.049, ShapeCornerRounding(0.381)),
                PointNRound(0.630, 0.187),
            ], reps: 8).rotated(degrees: 135).normalized().cubics)
        case "puffy":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(1.003, 0.563, ShapeCornerRounding(0.255)),
                PointNRound(0.940, 0.656, ShapeCornerRounding(0.126)),
                PointNRound(0.881, 0.654),
                PointNRound(0.926, 0.711, ShapeCornerRounding(0.660)),
                PointNRound(0.914, 0.851, ShapeCornerRounding(0.660)),
                PointNRound(0.777, 0.998, ShapeCornerRounding(0.360)),
                PointNRound(0.722, 0.872),
                PointNRound(0.717, 0.934, ShapeCornerRounding(0.574)),
                PointNRound(0.670, 1.035, ShapeCornerRounding(0.426)),
                PointNRound(0.545, 1.040, ShapeCornerRounding(0.405)),
                PointNRound(0.500, 0.947),
                PointNRound(0.500, 1 - 0.053),
                PointNRound(1 - 0.545, 1 + 0.040, ShapeCornerRounding(0.405)),
                PointNRound(1 - 0.670, 1 + 0.035, ShapeCornerRounding(0.426)),
                PointNRound(1 - 0.717, 1 - 0.066, ShapeCornerRounding(0.574)),
                PointNRound(1 - 0.722, 1 - 0.128),
                PointNRound(1 - 0.777, 1 - 0.002, ShapeCornerRounding(0.360)),
                PointNRound(1 - 0.914, 1 - 0.149, ShapeCornerRounding(0.660)),
                PointNRound(1 - 0.926, 1 - 0.289, ShapeCornerRounding(0.660)),
                PointNRound(1 - 0.881, 1 - 0.346),
                PointNRound(1 - 0.940, 1 - 0.344, ShapeCornerRounding(0.126)),
                PointNRound(1 - 1.003, 1 - 0.437, ShapeCornerRounding(0.255)),
            ], reps: 2).scaled(x: 1, y: 0.742).normalized().cubics)
        case "puffyDiamond":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.870, 0.130, ShapeCornerRounding(0.146)),
                PointNRound(0.818, 0.357),
                PointNRound(1.000, 0.332, ShapeCornerRounding(0.853)),
                PointNRound(1.000, 1 - 0.332, ShapeCornerRounding(0.853)),
                PointNRound(0.818, 1 - 0.357),
            ], reps: 4).rotated(degrees: 90).normalized().cubics)
        case "pixelCircle":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(1.000, 0.704),
                PointNRound(0.926, 0.704),
                PointNRound(0.926, 0.852),
                PointNRound(0.843, 0.852),
                PointNRound(0.843, 0.935),
                PointNRound(0.704, 0.935),
                PointNRound(0.704, 1.000),
                PointNRound(0.500, 1.000),
                PointNRound(1 - 0.704, 1.000),
                PointNRound(1 - 0.704, 0.935),
                PointNRound(1 - 0.843, 0.935),
                PointNRound(1 - 0.843, 0.852),
                PointNRound(1 - 0.926, 0.852),
                PointNRound(1 - 0.926, 0.704),
                PointNRound(1 - 1.000, 0.704),
            ], reps: 2).normalized().cubics)
        case "pixelTriangle":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.888, 1 - 0.439),
                PointNRound(0.789, 1 - 0.439),
                PointNRound(0.789, 1 - 0.344),
                PointNRound(0.675, 1 - 0.344),
                PointNRound(0.674, 1 - 0.265),
                PointNRound(0.560, 1 - 0.265),
                PointNRound(0.560, 1 - 0.170),
                PointNRound(0.421, 1 - 0.170),
                PointNRound(0.421, 1 - 0.087),
                PointNRound(0.287, 1 - 0.087),
                PointNRound(0.287, 1.000),
                PointNRound(0.113, 1.000),
                PointNRound(0.110, 0.500),
                PointNRound(0.113, 0.000),
                PointNRound(0.287, 0.000),
                PointNRound(0.287, 0.087),
                PointNRound(0.421, 0.087),
                PointNRound(0.421, 0.170),
                PointNRound(0.560, 0.170),
                PointNRound(0.560, 0.265),
                PointNRound(0.674, 0.265),
                PointNRound(0.675, 0.344),
                PointNRound(0.789, 0.344),
                PointNRound(0.789, 0.439),
                PointNRound(0.888, 0.439),
            ]).normalized().cubics)
        case "bun":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.796, 0.500),
                PointNRound(0.853, 0.518, r100),
                PointNRound(0.992, 0.631, r100),
                PointNRound(0.968, 1.000, r100),
                PointNRound(0.032, 1.000, r100),
                PointNRound(0.008, 1 - 0.369, r100),
                PointNRound(0.147, 1 - 0.482, r100),
                PointNRound(0.204, 1 - 0.500),
            ], reps: 2).normalized().cubics)
        case "heart":
            return ShapeOutline(cubics: customPolygon([
                PointNRound(0.782, 0.611),
                PointNRound(0.499, 0.946, ShapeCornerRounding(0.000)),
                PointNRound(0.2175, 0.611),
                PointNRound(-0.064, 0.276, ShapeCornerRounding(1.000)),
                PointNRound(0.208, -0.066, ShapeCornerRounding(0.958)),
                PointNRound(0.500, 0.268, ShapeCornerRounding(0.016)),
                PointNRound(0.792, -0.066, ShapeCornerRounding(0.958)),
                PointNRound(1.064, 0.276, ShapeCornerRounding(1.000)),
            ]).normalized().cubics)
        case "softCookie":
            return polarOutline(params(for: "softCookie"))
        case "squircle":
            return polarOutline(params(for: "squircle"))
        default:
            return build("circle")
        }
    }
}
