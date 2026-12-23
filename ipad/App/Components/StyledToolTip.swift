// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material plain tooltip bubble (`qml/components/StyledToolTip.qml`):
/// `colors.tooltip` / `colors.onTooltip`, `fontSize.smaller`, radius
/// `Appearance.rounding.verySmall`, padding 6 vertical / 10 horizontal.
struct StyledToolTipBubble: View {
    @Environment(\.scheme) private var colors

    let text: String

    var body: some View {
        StyledText(text, size: Appearance.fontSize.smaller, color: colors.onTooltip, lines: 2)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: Appearance.rounding.verySmall, style: .circular)
                    .fill(colors.tooltip)
            )
    }
}

/// Hover tooltip overlay matching `qml/components/StyledToolTip.qml` timing
/// (600 ms delay, 6000 ms timeout, 150 ms / 380 ms OutBack 2.2 enter,
/// 120 ms exit, 8 pt above control, 6 pt margin).
struct StyledToolTip: View {
    @Environment(\.stillness) private var still

    let text: String
    let visible: Bool

    @State private var shownScale: CGFloat = 0.6
    @State private var shownOpacity: Double = 0

    static let delayMs: Int = 600
    static let timeoutMs: Int = 6000
    static let verticalGap: CGFloat = 8
    static let margins: CGFloat = 6

    init(text: String, visible: Bool) {
        self.text = text
        self.visible = visible
    }

    var body: some View {
        StyledToolTipBubble(text: text)
            .opacity(shownOpacity)
            .scaleEffect(shownScale, anchor: .bottom)
            .allowsHitTesting(false)
            .onAppear {
                if visible {
                    shownOpacity = 1
                    shownScale = 1
                }
            }
            .onChange(of: visible) { _, isVisible in
                if isVisible {
                    shownScale = 0.6
                    Motion.run(Motion.outBack(0.380, overshoot: 2.2), still: still) {
                        shownScale = 1
                    }
                    Motion.run(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.150), still: still) {
                        shownOpacity = 1
                    }
                } else {
                    Motion.run(.timingCurve(0.32, 0, 0.67, 0, duration: 0.120), still: still) {
                        shownScale = 0.8
                        shownOpacity = 0
                    }
                }
            }
    }
}
