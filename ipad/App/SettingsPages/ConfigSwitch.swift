// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A setting that is on or off: the whole row toggles it (qml/settings/ConfigSwitch.qml).
struct ConfigSwitch: View {
    let text: String
    var note: String = ""
    var symbol: String = ""
    var keywords: String = ""
    var available: Bool = true
    var enabled: Bool = true
    var rowKey: String? = nil
    let checked: Bool
    let toggledTo: (Bool) -> Void

    var body: some View {
        SettingRow(
            text: text,
            note: note,
            symbol: symbol,
            keywords: keywords,
            available: available,
            interactive: true,
            enabled: enabled,
            rowKey: rowKey,
            action: { toggledTo(!checked) },
            control: {
                StyledSwitch(isOn: checked, label: text) { next in
                    toggledTo(next)
                }
                // the row fades as one
                .environment(\.isEnabled, true)
                .allowsHitTesting(enabled)
                .accessibilityHidden(true)
            }
        )
        .accessibilityAddTraits(checked ? [.isSelected] : [])
    }
}
