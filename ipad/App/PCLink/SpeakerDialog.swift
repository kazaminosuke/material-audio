// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// PC Speaker Receiver modal (`UiState.Dialog.speaker`).
/// Hosts the existing `receiver/` `ReceiverStatusView` and `PairingView` inside
/// Material Audio's Material 3 dialog chrome and keeps `PCLink` in sync with
/// pairing changes.
struct SpeakerDialog: View {
    var onDismiss: (() -> Void)? = nil

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(SpeakerHost.self) private var speaker
    @Environment(\.scheme) private var colors: MaterialScheme

    private func dismissDialog() {
        if let onDismiss {
            onDismiss()
        } else {
            ui.dismissDialog()
        }
    }

    var body: some View {
        StyledDialog(
            tr("iPad speaker (experimental)"),
            symbol: "speaker_group",
            iconShape: "cookie9",
            body: tr("Play your PC’s sound through this iPad over your private Wi-Fi network."),
            width: 540,
            onDismiss: dismissDialog
        ) {
            ScrollView {
                VStack(spacing: 14) {
                    ReceiverStatusView(receiver: speaker.receiver)
                        .frame(maxWidth: .infinity)
                        .padding(16)
                        .background(
                            RoundedRectangle(cornerRadius: Appearance.rounding.normal, style: .continuous)
                                .fill(colors.layer1)
                        )

                    PairingView(
                        store: speaker.receiver.pairing,
                        active: speaker.active,
                        connect: speaker.receiver.connect,
                        disconnect: speaker.receiver.stop
                    )
                    .frame(maxWidth: .infinity)
                    .padding(16)
                    .background(
                        RoundedRectangle(cornerRadius: Appearance.rounding.normal, style: .continuous)
                            .fill(colors.layer1)
                    )
                }
                .multilineTextAlignment(.center)
                .tint(colors.primary)
            }
            .frame(maxHeight: 500)
        } buttons: {
            TextButton(tr("Close"), variant: .tonal) {
                dismissDialog()
            }
        }
        .onChange(of: speaker.savedAddress) { _, _ in
            Task { await app.pc.refresh() }
        }
        .task {
            speaker.refreshSavedPairing()
            await app.pc.refresh()
        }
    }
}
