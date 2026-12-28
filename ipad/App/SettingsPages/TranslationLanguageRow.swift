// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The language lyrics are translated into (qml/settings/TranslationLanguageRow.qml).
struct TranslationLanguageRow: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui

    var available: Bool = true
    var rowKey: String? = nil
    var languages: [(code: String, name: String)]? = nil
    var selectedCode: String? = nil
    var onSelect: ((String) -> Void)? = nil

    @State private var buttonFrame: CGRect = .zero

    init(
        available: Bool = true,
        rowKey: String? = nil,
        languages: [(code: String, name: String)]? = nil,
        selectedCode: String? = nil,
        onSelect: ((String) -> Void)? = nil
    ) {
        self.available = available
        self.rowKey = rowKey
        self.languages = languages
        self.selectedCode = selectedCode
        self.onSelect = onSelect
    }

    private var activeLanguages: [(code: String, name: String)] {
        languages ?? LyricsTools.languages.map { ($0.code, $0.name) }
    }

    private var activeCode: String {
        selectedCode ?? app.lyricsTools.translationLanguage
    }

    private var selectedName: String {
        activeLanguages.first(where: { $0.code == activeCode })?.name ?? ""
    }

    var body: some View {
        SettingRow(
            text: tr("Translate into"),
            available: available,
            rowKey: rowKey,
            control: {
                TextButton(selectedName, variant: .tonal) {
                    let anchor = CGRect(
                        x: buttonFrame.minX,
                        y: buttonFrame.maxY + 4,
                        width: buttonFrame.width,
                        height: 0
                    )
                    let chosenCode = activeCode
                    let handler = onSelect ?? { app.lyricsTools.translationLanguage = $0 }
                    let entries: [MenuEntry] = activeLanguages.map { language in
                        .item(MenuItem(
                            text: language.name,
                            checked: language.code == chosenCode,
                            action: { handler(language.code) }
                        ))
                    }
                    ui.popup(entries, at: anchor)
                }
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { buttonFrame = proxy.frame(in: UiState.space) }
                            .onChange(of: proxy.frame(in: UiState.space)) { _, rect in buttonFrame = rect }
                    }
                )
                .accessibilityLabel(tr("Translate into") + ", " + selectedName)
            }
        )
    }
}
