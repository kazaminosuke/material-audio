// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Shelf section heading: `ShapeIcon`, rounded `TitleText`, `WavyLine`, and
/// optional tonal `"See All"` button (`qml/components/SectionHeader.qml`, `contract.md` §6).
struct SectionHeader: View {
    @Environment(\.scheme) private var colors

    let title: String
    let symbol: String
    let iconShape: String
    let seeAll: (() -> Void)?

    @State private var hovered = false
    @State private var availableWidth: CGFloat = 600

    init(
        _ title: String,
        symbol: String,
        iconShape: String = "cookie9",
        seeAll: (() -> Void)? = nil
    ) {
        self.title = title
        self.symbol = symbol
        self.iconShape = iconShape
        self.seeAll = seeAll
    }

    var body: some View {
        let compact = availableWidth < 320
        let veryNarrow = availableWidth < 280
        HStack(spacing: 0) {
            if !symbol.isEmpty {
                ShapeIcon(symbol, shape: iconShape, size: 34, iconSize: 18, hovered: hovered)
                    .padding(.trailing, 12)
            }

            TitleText(
                title,
                size: compact ? Appearance.fontSize.larger : Appearance.fontSize.title,
                color: colors.onSurface,
                lines: 1
            )
            .layoutPriority(1)

            WavyLine(color: colors.outlineVariant)
                .frame(minWidth: 24, maxWidth: .infinity)
                .padding(.leading, 16)
                .padding(.trailing, 14)

            if let seeAll {
                TextButton(
                    tr("See All"),
                    variant: .tonal,
                    symbol: "arrow_forward",
                    iconOnly: compact,
                    compactSize: veryNarrow ? 32 : 40,
                    action: seeAll
                )
            }
        }
        .frame(height: 40)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { availableWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, w in availableWidth = w }
            }
        )
        .onHover { hovered = $0 }
    }
}
