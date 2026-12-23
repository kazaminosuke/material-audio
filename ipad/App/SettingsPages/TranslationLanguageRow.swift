// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The language lyrics are translated into (qml/settings/TranslationLanguageRow.qml).
/// On iPad, translation models are not bundled, so this row defaults to unavailable.
struct TranslationLanguageRow: View {
    var available: Bool = false
    var languages: [(code: String, name: String)] = []
    var selectedCode: String = ""
    var onSelect: (String) -> Void = { _ in }

    @Environment(UiState.self) private var ui

    init(
        available: Bool = false,
        languages: [(code: String, name: String)] = [],
        selectedCode: String = "",
        onSelect: @escaping (String) -> Void = { _ in }
    ) {
        self.available = available
        self.languages = languages
        self.selectedCode = selectedCode
        self.onSelect = onSelect
    }

    private var selectedName: String {
        languages.first(where: { $0.code == selectedCode })?.name ?? ""
    }

    var body: some View {
        SettingRow(
            text: tr("Translate into"),
            available: available,
            control: {
                GeometryReader { proxy in
                    TextButton(selectedName, variant: .tonal) {
                        let rect = proxy.frame(in: UiState.space)
                        let anchor = CGRect(x: rect.minX, y: rect.maxY + 4, width: rect.width, height: 0)
                        let entries: [MenuEntry] = languages.map { language in
                            .item(MenuItem(
                                text: language.name,
                                checked: language.code == selectedCode,
                                action: { onSelect(language.code) }
                            ))
                        }
                        ui.popup(entries, at: anchor)
                    }
                    .accessibilityLabel(tr("Translate into") + ", " + selectedName)
                }
                .frame(height: 40)
            }
        )
    }
}
