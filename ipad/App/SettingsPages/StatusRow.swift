// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// How something stands: its name, and the state beside a dot that says
/// whether all is well (qml/settings/StatusRow.qml).
struct StatusRow<Below: View>: View {
    @Environment(\.scheme) private var colors

    let text: String
    let note: String
    let symbol: String
    let keywords: String
    let available: Bool
    let enabled: Bool
    let rowKey: String?
    let value: String
    let good: Bool
    private let below: Below

    init(
        text: String,
        note: String = "",
        symbol: String = "",
        keywords: String = "",
        available: Bool = true,
        enabled: Bool = true,
        rowKey: String? = nil,
        value: String,
        good: Bool = false,
        @ViewBuilder content: () -> Below
    ) {
        self.text = text
        self.note = note
        self.symbol = symbol
        self.keywords = keywords
        self.available = available
        self.enabled = enabled
        self.rowKey = rowKey
        self.value = value
        self.good = good
        self.below = content()
    }

    var body: some View {
        SettingRow(
            text: text,
            note: note,
            symbol: symbol,
            keywords: keywords,
            available: available,
            enabled: enabled,
            rowKey: rowKey,
            control: {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(good ? colors.primary : colors.error)
                        .frame(width: 8, height: 8)
                    StyledText(
                        value,
                        size: Appearance.fontSize.smallie,
                        color: colors.onSurfaceVariant
                    )
                }
            },
            content: {
                below
            }
        )
    }
}

extension StatusRow where Below == EmptyView {
    init(
        text: String,
        note: String = "",
        symbol: String = "",
        keywords: String = "",
        available: Bool = true,
        enabled: Bool = true,
        rowKey: String? = nil,
        value: String,
        good: Bool = false
    ) {
        self.init(
            text: text,
            note: note,
            symbol: symbol,
            keywords: keywords,
            available: available,
            enabled: enabled,
            rowKey: rowKey,
            value: value,
            good: good,
            content: { EmptyView() }
        )
    }
}
