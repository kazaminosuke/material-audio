// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A titled group of settings: its name in the accent colour over its rows
/// (qml/settings/ContentSection.qml).
struct ContentSection<Content: View>: View {
    @Environment(\.scheme) private var colors

    let title: String
    let symbol: String
    let available: Bool
    @ViewBuilder let content: () -> Content

    init(
        _ title: String = "",
        symbol: String = "",
        available: Bool = true,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.symbol = symbol
        self.available = available
        self.content = content
    }

    init(
        title: String,
        symbol: String = "",
        available: Bool = true,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.symbol = symbol
        self.available = available
        self.content = content
    }

    var body: some View {
        if available {
            VStack(alignment: .leading, spacing: 10) {
                if !title.isEmpty {
                    HStack(spacing: 8) {
                        if !symbol.isEmpty {
                            Symbol(symbol, size: 18, fill: 1, color: colors.primary)
                        }
                        StyledText(
                            title,
                            size: Appearance.fontSize.smallie,
                            weight: .semibold,
                            color: colors.primary,
                            lines: nil
                        )
                    }
                    .padding(.leading, 4)
                }

                SettingsGroup {
                    content()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
