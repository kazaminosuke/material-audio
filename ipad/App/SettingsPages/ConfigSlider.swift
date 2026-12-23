// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A setting with a range: its name and value, and the slider under them
/// (qml/settings/ConfigSlider.qml).
struct ConfigSlider: View {
    @Environment(\.scheme) private var colors

    let text: String
    var note: String = ""
    var symbol: String = ""
    var keywords: String = ""
    var available: Bool = true
    var enabled: Bool = true
    var rowKey: String? = nil
    let value: Double
    var from: Double = 0
    var to: Double = 1
    var stepSize: Double = 0
    var valueText: String? = nil
    let moved: (Double) -> Void

    init(
        text: String,
        note: String = "",
        symbol: String = "",
        keywords: String = "",
        available: Bool = true,
        enabled: Bool = true,
        rowKey: String? = nil,
        value: Double,
        from: Double = 0,
        to: Double = 1,
        stepSize: Double = 0,
        valueText: String? = nil,
        moved: @escaping (Double) -> Void
    ) {
        self.text = text
        self.note = note
        self.symbol = symbol
        self.keywords = keywords
        self.available = available
        self.enabled = enabled
        self.rowKey = rowKey
        self.value = value
        self.from = from
        self.to = to
        self.stepSize = stepSize
        self.valueText = valueText
        self.moved = moved
    }

    private var displayValue: String {
        valueText ?? String(Int(value.rounded()))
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
                StyledText(
                    displayValue,
                    size: Appearance.fontSize.smallie,
                    weight: .medium,
                    color: colors.primary,
                    tabular: true
                )
            },
            content: {
                StyledSlider(
                    value: value,
                    in: from ... to,
                    step: stepSize,
                    trackThickness: 12,
                    label: text,
                    moved: moved
                )
                .disabled(!enabled)
            }
        )
    }
}
