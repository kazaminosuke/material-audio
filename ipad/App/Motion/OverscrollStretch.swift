// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material overscroll stretch parameters and modifier (`qml/motion/OverscrollStretch.qml`).
enum OverscrollStretch {
    static let maxStretch: CGFloat = 0.07
    static let pullDenominator: CGFloat = 95
    static let impactDurationMs: Int = 75
    static let impactSpeedThreshold: CGFloat = 120
    static let impactScale: CGFloat = 0.85
    static let impactDenominator: CGFloat = 2000
    static let approachWindow: CGFloat = 0.12
    static let releaseBaseMs: Double = 160
    static let releaseExtraMs: Double = 100

    static func stretchAmount(forPull distance: CGFloat) -> CGFloat {
        let magnitude = abs(distance)
        return maxStretch * magnitude / (magnitude + pullDenominator)
    }

    static func impactStretch(forSpeed speed: CGFloat) -> CGFloat {
        guard speed > impactSpeedThreshold else { return 0 }
        return maxStretch * impactScale * speed / (speed + impactDenominator)
    }

    static func releaseDurationSeconds(for amount: CGFloat) -> Double {
        (releaseBaseMs + releaseExtraMs * Double(amount / max(0.0001, maxStretch))) / 1000.0
    }
}

private struct OverscrollStretchModifier: ViewModifier {
    @Environment(\.stillness) private var still
    let horizontal: Bool

    @State private var amount: CGFloat = 0
    @State private var endEdge = false

    func body(content: Content) -> some View {
        let active = !still.reduceMotion && !still.performance
        content
            .scaleEffect(
                x: active && horizontal ? 1 + amount : 1,
                y: active && !horizontal ? 1 + amount : 1,
                anchor: horizontal
                    ? (endEdge ? .trailing : .leading)
                    : (endEdge ? .bottom : .top)
            )
            .onChange(of: active) { _, isActive in
                if !isActive { amount = 0 }
            }
    }
}

extension View {
    /// Material 3 overscroll stretch feedback (`qml/motion/OverscrollStretch.qml`).
    func overscrollStretch(horizontal: Bool = false) -> some View {
        modifier(OverscrollStretchModifier(horizontal: horizontal))
    }
}
