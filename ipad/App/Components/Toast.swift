// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Catchphrase / feedback pill (`qml/components/Toast.qml`): inverse-surface
/// capsule with `softBurst` sparkle icon and semibold message, fading over
/// 250 ms OutCubic and scaling from 0.9 with `ElementMoveSmall`.
struct Toast: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let text: String
    let shown: Bool

    static let displayDurationMs: Int = 2200

    init(text: String, shown: Bool) {
        self.text = text
        self.shown = shown
    }

    var body: some View {
        HStack(spacing: 10) {
            ShapeIcon(
                "auto_awesome",
                shape: "softBurst",
                size: 30,
                iconSize: 17,
                color: colors.inversePrimary,
                iconColor: colors.inverseSurface
            )

            StyledText(
                text,
                size: Appearance.fontSize.normal,
                weight: .semibold,
                color: colors.inverseOnSurface,
                lines: 1
            )
        }
        .padding(.horizontal, 18)
        .frame(height: 48)
        .background(Capsule(style: .circular).fill(colors.inverseSurface))
        .animation(Motion.animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.250), still: still)) { view in
            view.opacity(shown ? 1 : 0)
        }
        .animation(Motion.animation(Motion.small, still: still)) { view in
            view.scaleEffect(shown ? 1 : 0.9)
        }
        .allowsHitTesting(false)
    }
}
