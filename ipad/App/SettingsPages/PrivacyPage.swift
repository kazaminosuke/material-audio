// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// What is remembered about listening and searching, and where
/// (qml/settings/PrivacyPage.qml).
struct PrivacyPage: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui

    @State private var exportedURL: URL?

    private var pauseNote: String {
        if !app.historyPause.paused {
            return tr("While history is paused, what you play isn't counted in your stats or added to your YouTube Music history, and searches aren't remembered.")
        }
        if let until = app.historyPause.until, until.timeIntervalSince1970 > 0 {
            let formatter = DateFormatter()
            formatter.locale = Strings.locale
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            return tr("History is paused until %1.", formatter.string(from: until))
        }
        return tr("History is paused until you resume it.")
    }

    var body: some View {
        let settings = app.settings
        SettingsPage {
            ContentSection(title: tr("Pause History"), symbol: "history_toggle_off") {
                SettingRow(
                    text: app.historyPause.paused ? tr("History is paused") : tr("History is on"),
                    note: pauseNote,
                    rowKey: "historyPauseState",
                    content: {
                        FlowLayout(spacing: 8) {
                            if !app.historyPause.paused {
                                TextButton(
                                    tr("Pause for an Hour"),
                                    variant: .tonal,
                                    symbol: "timer"
                                ) {
                                    app.historyPause.pauseFor(minutes: 60)
                                }
                                TextButton(
                                    tr("Pause Until I Resume"),
                                    variant: .tonal,
                                    symbol: "pause"
                                ) {
                                    app.historyPause.pauseFor(minutes: 0)
                                }
                            } else {
                                TextButton(
                                    tr("Resume History"),
                                    symbol: "play_arrow"
                                ) {
                                    app.historyPause.resume()
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                )
            }

            ContentSection(title: tr("What Is Remembered"), symbol: "history") {
                ConfigSwitch(
                    text: tr("Keep track of what I listen to"),
                    note: tr("Songs count after 30 seconds (%1 so far) and stay on this computer.", app.stats.historyCount),
                    rowKey: "statsTrackingSwitch",
                    checked: app.stats.tracking
                ) { checked in
                    app.stats.tracking = checked
                }

                ConfigSwitch(
                    text: tr("Add songs I play to my YouTube Music history"),
                    rowKey: "youtubeHistorySwitch",
                    checked: settings.youtubeHistory
                ) { checked in
                    settings.youtubeHistory = checked
                }

                ConfigSwitch(
                    text: tr("Remember searches"),
                    note: tr("Searches you confirm with Enter, or play a result from, are kept on this computer only. Turning this off forgets them."),
                    rowKey: "rememberSearches",
                    checked: settings.saveSearchHistory
                ) { checked in
                    settings.saveSearchHistory = checked
                }

                SettingRow(
                    text: tr("Export History"),
                    symbol: "download",
                    interactive: true,
                    enabled: app.stats.historyCount > 0,
                    rowKey: "exportHistory",
                    action: {
                        if let url = app.stats.exportHistory() {
                            exportedURL = url
                            ui.toast(tr("Saved to %1", url.lastPathComponent))
                        } else {
                            ui.toast(tr("Could not export the history"))
                        }
                    }
                )
            }
        }
        #if canImport(UIKit)
        .sheet(
            isPresented: Binding(
                get: { exportedURL != nil },
                set: { if !$0 { exportedURL = nil } }
            )
        ) {
            if let url = exportedURL {
                HistoryExportSheet(url: url)
            }
        }
        #endif
    }
}

#if canImport(UIKit)
private struct HistoryExportSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
