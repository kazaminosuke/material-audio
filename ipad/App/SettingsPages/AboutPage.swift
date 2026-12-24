// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// What this is, and what helps when it misbehaves (qml/settings/AboutPage.qml).
struct AboutPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still
    @Environment(\.settingsModalHost) private var modalHost

    @State private var revealed = false
    @State private var alternateIcon = false

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private var iconPreviewName: String {
        alternateIcon ? "PulsePreview" : "SleevePreview"
    }

    var body: some View {
        let settings = app.settings
        SettingsPage {
            ContentSection(title: tr("About"), symbol: "info") {
                SettingRow(rowKey: "aboutBanner", content: {
                    HStack(spacing: 16) {
                        Image(iconPreviewName)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .circular))

                        VStack(alignment: .leading, spacing: 2) {
                            StyledText(
                                "Material Audio \(appVersion)",
                                size: Appearance.fontSize.larger,
                                weight: .semibold,
                                lines: 1
                            )
                            .onTapGesture {
                                Motion.run(Motion.fast, still: still) {
                                    revealed = true
                                }
                            }

                            StyledText(
                                revealed
                                    ? tr("no secret dev options here...")
                                    : tr("developed by addenator, the best programmer on earth"),
                                size: Appearance.fontSize.smaller,
                                color: revealed ? colors.primary : colors.onSurfaceVariant,
                                lines: nil,
                                animateChange: true
                            )
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 72)
                })
            }

            ContentSection(title: tr("Debugging"), symbol: "bug_report") {
                ConfigSwitch(
                    text: tr("Debugging shortcuts"),
                    note: tr("Adds a seconds dial to the sleep timer, and a song that never finishes loading."),
                    rowKey: "debuggingEnabled",
                    checked: settings.debuggingEnabled
                ) { checked in
                    settings.debuggingEnabled = checked
                }

                SettingRow(
                    text: tr("Play Loading Test"),
                    note: tr("plays a song that never finishes loading, so the visualizers loading animation can be watched"),
                    symbol: "hourglass_empty",
                    available: settings.debuggingEnabled,
                    interactive: true,
                    rowKey: "playLoadingTest",
                    action: { app.player.playLoadingTest() }
                )
            }

            ContentSection(title: tr("Reset"), symbol: "restart_alt") {
                SettingRow(
                    text: tr("Reset all settings"),
                    note: tr("Your account, pairing, library, history, equalizer and edited lyrics stay."),
                    rowKey: "resetSettings",
                    control: {
                        TextButton(tr("Reset…"), variant: .outlined) {
                            modalHost?.confirmReset = true
                        }
                    }
                )
            }
        }
        .task {
            #if canImport(UIKit)
            alternateIcon = UIApplication.shared.alternateIconName == "PulseDark"
            #endif
        }
    }
}
