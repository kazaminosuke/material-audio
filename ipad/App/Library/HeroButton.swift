// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Layout hints passed from `CollectionHero`'s action row to its `HeroButton`s.
struct HeroActionsMetrics: Equatable {
    var compactActions: Bool = false
    var actionSize: CGFloat = 48
}

private struct HeroActionsMetricsKey: EnvironmentKey {
    static let defaultValue = HeroActionsMetrics()
}

extension EnvironmentValues {
    var heroActionsMetrics: HeroActionsMetrics {
        get { self[HeroActionsMetricsKey.self] }
        set { self[HeroActionsMetricsKey.self] = newValue }
    }
}

/// Words a hero button is made wide enough for, and what it is wider by.
struct HeroButtonWords {
    let text: String
    var extra: CGFloat = 0
}

/// One of a collection hero's actions, at the size its row of them has room
/// for: its symbol alone in a narrow one (qml/library/HeroButton.qml).
struct HeroButton: View {
    let text: String
    var variant: TextButton.Variant
    var symbol: String?
    var busy: Bool
    var wavy: Bool
    var burst: String?
    /// As wide as the widest of these would be: play and shuffle go as a pair.
    var asWideAs: [HeroButtonWords]
    var background: Color?
    var hoverBackground: Color?
    var rippleColor: Color?
    var labelColor: Color?
    let action: () -> Void

    init(
        text: String,
        variant: TextButton.Variant = .filled,
        symbol: String? = nil,
        busy: Bool = false,
        wavy: Bool = false,
        burst: String? = nil,
        asWideAs: [HeroButtonWords] = [],
        background: Color? = nil,
        hoverBackground: Color? = nil,
        rippleColor: Color? = nil,
        labelColor: Color? = nil,
        action: @escaping () -> Void
    ) {
        self.text = text
        self.variant = variant
        self.symbol = symbol
        self.busy = busy
        self.wavy = wavy
        self.burst = burst
        self.asWideAs = asWideAs
        self.background = background
        self.hoverBackground = hoverBackground
        self.rippleColor = rippleColor
        self.labelColor = labelColor
        self.action = action
    }

    @Environment(\.heroActionsMetrics) private var metrics

    private var iconOnly: Bool { metrics.compactActions }
    private var compactSize: CGFloat { metrics.actionSize }

    var body: some View {
        if iconOnly || asWideAs.isEmpty {
            button
        } else {
            ZStack {
                ForEach(asWideAs.indices, id: \.self) { index in
                    // 16 + 18 + 8 before the words, 24 after them (TextButton)
                    StyledText(asWideAs[index].text, weight: .semibold)
                        .padding(.horizontal, (66 + asWideAs[index].extra) / 2)
                        .hidden()
                }
                button
            }
        }
    }

    private var button: some View {
        TextButton(
            text,
            variant: variant,
            symbol: symbol,
            busy: busy,
            wavy: wavy,
            iconOnly: iconOnly,
            burst: burst,
            compactSize: compactSize,
            height: iconOnly ? compactSize : 48,
            background: background,
            hoverBackground: hoverBackground,
            rippleColor: rippleColor,
            labelColor: labelColor,
            action: action
        )
    }
}
