// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Speaker receiver and PC pairing controls on iPad (qml/settings/TabletOutput.qml).
struct TabletOutput: View {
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
            return tr("Paired with %1. Open the speaker receiver to play your PC’s audio through this iPad, or share sign-in and lyric timing.", app.pc.name)
        }
        return tr("Scan the pairing QR code shown in Material Audio on your PC to use this iPad as a speaker, hand over sign-in, or time lyrics on your PC.")
    }

    var body: some View {
        ContentSection(
            title: tr("iPad speaker (experimental)"),
            symbol: "speaker_group"
        ) {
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
                        tr("Open PC speaker"),
                        variant: app.pc.speakerActive ? .filled : .tonal,
                        symbol: "speaker_group"
                    ) {
                        ui.dialog = .speaker
                    }

                    TextButton(
                        app.pc.paired ? tr("Pair again") : tr("Pair with PC"),
                        variant: .tonal,
                        symbol: "qr_code_scanner"
                    ) {
                        ui.dialog = .pairPC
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

            SettingRow(
                text: tr("Lyric timing for the iPad"),
                note: app.pc.paired
                    ? tr("The iPad can ask this computer’s models when lyrics are sung. Uses the saved pairing.")
                    : tr("Pair the iPad and save the pairing first."),
                interactive: true,
                rowKey: "tabletLyricTiming",
                action: {
                    ui.openSettings("ai")
                },
                control: {
                    Symbol("chevron_right", size: 24, color: colors.onSurfaceVariant)
                }
            )
        }
        .task {
            await app.pc.refresh()
        }
    }
}
