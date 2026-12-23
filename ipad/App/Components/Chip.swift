// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 suggestion/filter chip (`qml/components/Chip.qml`, `contract.md` §6).
struct Chip: View {
    @Environment(\.scheme) private var colors

    let text: String
    let symbol: String?
    let maximumWidth: CGFloat
    let toggled: Bool
    let action: () -> Void

    init(
        _ text: String,
        symbol: String? = nil,
        maximumWidth: CGFloat = 320,
        toggled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.text = text
        self.symbol = symbol
        self.maximumWidth = maximumWidth
        self.toggled = toggled
        self.action = action
    }

    var body: some View {
        let hasSymbol = !(symbol ?? "").isEmpty
        RippleButton(
            radius: Appearance.rounding.full,
            toggled: toggled,
            background: .clear,
            toggledBackground: colors.secondaryContainer,
            hoverBackground: colors.layer1Hover,
            toggledHoverBackground: colors.secondaryContainerHover,
            borderWidth: toggled ? 0 : 1,
            borderColor: colors.outlineVariant,
            action: action
        ) {
            CappedWidth(maximum: maximumWidth) {
                HStack(spacing: 8) {
                    if let symbol, !symbol.isEmpty {
                        Symbol(symbol, size: 18, color: toggled ? colors.onSecondaryContainer : colors.onSurfaceVariant)
                    }
                    StyledText(
                        text,
                        size: Appearance.fontSize.smallie,
                        weight: .medium,
                        color: toggled ? colors.onSecondaryContainer : colors.onSurface,
                        lines: 1
                    )
                }
                .padding(.leading, hasSymbol ? 12 : 16)
                .padding(.trailing, hasSymbol ? 18 : 16)
                .frame(height: 32)
            }
        }
        .accessibilityLabel(text)
    }
}
