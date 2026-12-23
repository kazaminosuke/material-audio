// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Material 3 Expressive's shape library (`qml/design/Shapes.qml`): all 35 of
/// Material's shapes plus Material Audio's `softCookie` and `squircle`.
enum Shapes {
    /// In atlas order: Material's 35, then the app's own.
    static let names: [String] = [
        "circle", "square", "slanted", "arch", "fan", "arrow", "semiCircle", "oval", "pill", "triangle", "diamond",
        "clamShell", "pentagon", "gem", "sunny", "verySunny", "cookie4", "cookie6", "cookie7", "cookie9", "cookie12",
        "ghostish", "clover4", "clover8", "burst", "softBurst", "boom", "softBoom", "flower", "puffy", "puffyDiamond",
        "pixelCircle", "pixelTriangle", "bun", "heart", "softCookie", "squircle",
    ]

    /// Polar parameters `(lobes, depth, sharpness, kind)` matching `qml/design/Shapes.qml`.
    static func params(_ name: String) -> ShapePolarParams {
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
}
