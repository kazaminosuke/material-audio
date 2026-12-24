// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The PC this iPad is paired with, and what the two do together: the iPad as
/// its speaker, lyrics timed by its models, and the sign-in handed over. On the
/// PC the same is under Playback (qml/settings/TabletOutput.qml).
struct PCLinkPage: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors

    private var statusValue: String {
        if app.pc.speakerActive { return tr("Connected") }
        return app.pc.paired ? app.pc.name : tr("Not paired")
    }

    private var statusNote: String {
        if app.pc.speakerActive {
            return tr("Receiving encrypted audio from your PC.")
        }
        if app.pc.paired {
            return tr("Paired with %1. It can use this iPad as its speaker, time lyrics and hand over its sign-in.", app.pc.name)
        }
        return tr("Scan the pairing QR code shown in Material Audio on your PC to use this iPad as a speaker, hand over sign-in, or time lyrics on your PC.")
    }

    var body: some View {
        SettingsPage {
            sections
        }
        .task {
            await app.pc.refresh()
        }
    }

    @ViewBuilder
    private var sections: some View {
        ContentSection(title: tr("Paired PC"), symbol: "computer") {
            StatusRow(
                text: tr("Paired PC"),
                note: statusNote,
                keywords: "\(tr("Speaker output")) \(tr("Saved pairing"))",
                rowKey: "tabletConnectionStatus",
                value: statusValue,
                good: app.pc.paired || app.pc.speakerActive
            ) {
                FlowLayout(spacing: 8) {
                    TextButton(
                        app.pc.paired ? tr("Pair again") : tr("Pair with PC"),
                        variant: .tonal,
                        symbol: "qr_code_scanner"
                    ) {
                        ui.pushDialog(.pairPC)
                    }

                    if app.pc.paired {
                        TextButton(
                            tr("Stop and forget"),
                            variant: .outlined
                        ) {
                            _ = app.pc.forget()
                        }
                    }
                }
                .padding(.top, 4)

                if !app.pc.problem.isEmpty {
                    StyledText(
                        app.pc.problem,
                        size: Appearance.fontSize.smaller,
                        color: colors.error,
                        lines: nil
                    )
                }
            }
        }

        ContentSection(title: tr("Used together"), symbol: "devices") {
            SettingRow(
                text: tr("iPad speaker (experimental)"),
                note: tr("Plays your PC’s audio through this iPad."),
                symbol: "speaker_group",
                interactive: true,
                rowKey: "pcSpeaker",
                action: { ui.pushDialog(.speaker) },
                control: { Symbol("chevron_right", size: 24, color: colors.onSurfaceVariant) }
            )

            SettingRow(
                text: tr("Lyrics timed by the PC"),
                note: tr("The paired PC’s models can time lyrics in any language. The PC asks before it starts. Where lyrics are timed is chosen under AI."),
                symbol: "timer",
                interactive: true,
                rowKey: "tabletLyricTiming",
                action: { ui.settingsPage = "ai" },
                control: { Symbol("chevron_right", size: 24, color: colors.onSurfaceVariant) }
            )

            SettingRow(
                text: tr("Receive from PC"),
                note: tr("Pair this iPad with your PC on the same network to hand over your YouTube Music sign-in over an encrypted connection."),
                symbol: "account_circle",
                interactive: true,
                rowKey: "pcSignIn",
                action: { ui.settingsPage = "account" },
                control: { Symbol("chevron_right", size: 24, color: colors.onSurfaceVariant) }
            )
        }
    }
}
