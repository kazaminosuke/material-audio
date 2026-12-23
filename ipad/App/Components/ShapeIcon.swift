// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A symbol on a Material shape (`qml/components/ShapeIcon.qml`).
/// A new shape morphs in with a springy overshoot (460 ms OutBack overshoot 2.2);
/// hovered, the shape turns 24° and the symbol leans -10° with Bounce.
struct ShapeIcon: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let symbol: String
    let shape: String
    let size: CGFloat
    let iconSize: CGFloat
    let fill: Double
    let color: Color?
    let iconColor: Color?
    let keepsShape: Bool
    let hoverShape: String?
    let hovered: Bool

    @State private var fromShape: String
    @State private var toShape: String
    @State private var progress: Double = 1
    @State private var settled = false

    init(
        _ symbol: String,
        shape: String = "cookie9",
        size: CGFloat = 40,
        iconSize: CGFloat? = nil,
        fill: Double = 1,
        color: Color? = nil,
        iconColor: Color? = nil,
        keepsShape: Bool = false,
        hoverShape: String? = nil,
        hovered: Bool = false
    ) {
        self.symbol = symbol
        self.shape = shape
        self.size = size
        self.iconSize = iconSize ?? (size * 0.5).rounded()
        self.fill = fill
        self.color = color
        self.iconColor = iconColor
        self.keepsShape = keepsShape
        self.hoverShape = hoverShape
        self.hovered = hovered
        let initial = (hovered && !(hoverShape ?? "").isEmpty) ? (hoverShape ?? shape) : shape
        self._fromShape = State(initialValue: initial)
        self._toShape = State(initialValue: initial)
    }

    private var targetShape: String {
        if hovered, let hoverShape, !hoverShape.isEmpty {
            return hoverShape
        }
        return shape
    }

    var body: some View {
        let plain = !keepsShape && still.noShapes
        let resolvedFrom = plain ? "circle" : fromShape
        let resolvedTo = plain ? "circle" : toShape
        let resolvedMorph = plain ? 0.0 : progress
        let resolvedAngle: Double = plain ? 0 : (hovered ? 24 : 0)

        ZStack {
            MaterialShape(resolvedFrom, morphTo: resolvedTo, morph: resolvedMorph, angle: resolvedAngle)
                .fill(color ?? colors.secondaryContainer)
                .frame(width: size * 0.92, height: size * 0.92)
                .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: hovered)
                .animation(Motion.animation(Motion.fast, still: still), value: color)

            Symbol(symbol, size: iconSize, fill: fill, color: iconColor ?? colors.onSecondaryContainer)
                .rotationEffect(.degrees(hovered ? -10 : 0))
                .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: hovered)
        }
        .frame(width: size, height: size)
        .onAppear { settled = true }
        .onChange(of: targetShape) { _, next in
            if !settled || still.performance {
                fromShape = next
                toShape = next
                progress = 1
                return
            }
            fromShape = progress >= 0.5 ? toShape : fromShape
            toShape = next
            progress = 0
            Motion.run(Motion.outBack(0.460, overshoot: 2.2), still: still) {
                progress = 1
            }
        }
    }
}
