// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One figure of the overview: a shape with its icon, the figure, and what it
/// counts (qml/stats/StatTile.qml).
struct StatTile: View {
    let value: String
    let label: String
    let symbol: String
    var iconShape: String
    var accent: Bool

    init(
        value: String,
        label: String,
        symbol: String,
        iconShape: String = "cookie9",
        accent: Bool = false
    ) {
        self.value = value
        self.label = label
        self.symbol = symbol
        self.iconShape = iconShape
        self.accent = accent
    }

    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 14) {
            ShapeIcon(
                symbol,
                shape: iconShape,
                size: 44,
                iconSize: 22,
                color: accent ? colors.primary : colors.secondaryContainer,
                iconColor: accent ? colors.onPrimary : colors.onSecondaryContainer,
                hovered: hovered
            )

            VStack(alignment: .leading, spacing: 2) {
                TitleText(
                    value,
                    size: Appearance.fontSize.huge,
                    color: accent ? colors.onPrimaryContainer : colors.onSurface,
                    lines: 1
                )
                StyledText(
                    label,
                    size: Appearance.fontSize.smaller,
                    color: accent ? colors.onPrimaryContainer : colors.onSurfaceVariant,
                    lines: 1
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .frame(maxWidth: .infinity)
        .frame(height: 96)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(accent ? colors.primaryContainer : colors.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(colors.onSurface.opacity(accent ? 0 : 0.08), lineWidth: 0.75)
        )
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value)")
    }
}
