// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 Expressive shape with smooth morphing (including overshoot past 1)
/// and rotation (`src/render/MaterialShapeItem.cpp`, `contract.md` §6).
struct MaterialShape: Shape {
    var name: String
    var morphTo: String?
    var morph: Double
    var angle: Double

    init(_ name: String, morphTo: String? = nil, morph: Double = 0, angle: Double = 0) {
        self.name = name
        self.morphTo = morphTo
        self.morph = morph
        self.angle = angle
    }

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(morph, angle) }
        set {
            morph = newValue.first
            angle = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        // MaterialShapeItem keeps this much back for its soft edge
        let side = min(rect.width, rect.height) - 1.5
        guard side > 0 else { return Path() }
        let originX = rect.midX - side / 2
        let originY = rect.midY - side / 2
        let radians = angle * .pi / 180.0
        let cosA = cos(radians)
        let sinA = sin(radians)
        let hasRotation = abs(angle.truncatingRemainder(dividingBy: 360)) > 1e-4

        @inline(__always)
        func map(_ pt: ShapePoint) -> CGPoint {
            let lx = (pt.x - 0.5) * Double(side)
            let ly = (pt.y - 0.5) * Double(side)
            if hasRotation {
                return CGPoint(
                    x: Double(rect.midX) + lx * cosA - ly * sinA,
                    y: Double(rect.midY) + lx * sinA + ly * cosA
                )
            }
            return CGPoint(x: Double(originX) + pt.x * Double(side), y: Double(originY) + pt.y * Double(side))
        }

        let targetName = morphTo ?? name
        let fromOutline = ShapeCatalog.outline(named: name)
        var path = Path()

        if targetName == name || abs(morph) < 1e-4 {
            appendCubics(fromOutline.cubics, map: map, to: &path)
        } else if abs(morph - 1) < 1e-4 {
            appendCubics(ShapeCatalog.outline(named: targetName).cubics, map: map, to: &path)
        } else {
            let toOutline = ShapeCatalog.outline(named: targetName)
            let points = ShapeOutline.morphed(from: fromOutline, to: toOutline, progress: morph)
            if let first = points.first {
                path.move(to: map(first))
                for pt in points.dropFirst() {
                    path.addLine(to: map(pt))
                }
                path.closeSubpath()
            }
        }
        return path
    }

    private func appendCubics(_ cubics: [ShapeCubic], map: (ShapePoint) -> CGPoint, to path: inout Path) {
        guard let first = cubics.first else { return }
        path.move(to: map(first.anchor0))
        for cubic in cubics {
            path.addCurve(to: map(cubic.anchor1), control1: map(cubic.control0), control2: map(cubic.control1))
        }
        path.closeSubpath()
    }
}
