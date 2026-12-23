// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Reusable card for receiving the paired PC's YouTube Music sign-in over SA01.
/// Used inside `SignInView` and available to settings views.
struct PCHandoffView: View {
    var onSignedIn: (() -> Void)? = nil

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ShapeIcon("devices", shape: "clover4", size: 36, iconSize: 19)
                VStack(alignment: .leading, spacing: 2) {
                    StyledText(
                        tr("Use the PC's sign-in"),
                        size: Appearance.fontSize.normal,
                        weight: .semibold,
                        lines: nil
                    )
                    HStack(spacing: 6) {
                        Circle()
                            .fill(app.pc.paired ? colors.primary : colors.outline)
                            .frame(width: 7, height: 7)
                        StyledText(
                            app.pc.paired ? app.pc.name : tr("Not paired"),
                            size: Appearance.fontSize.smaller,
                            color: colors.onSurfaceVariant,
                            lines: 1,
                            tabular: true
                        )
                    }
                }
            }

            StyledText(
                tr("Needed for passkeys or security keys. On your PC, open Settings → Playback, press “%1”, then tap below within two minutes.", tr("Share sign-in with the iPad")),
                size: Appearance.fontSize.smaller,
                color: colors.onSurfaceVariant,
                lines: nil
            )

            if !app.pc.problem.isEmpty {
                StyledText(
                    app.pc.problem,
                    size: Appearance.fontSize.smaller,
                    color: colors.error,
                    lines: nil
                )
            }

            FlowLayout(spacing: 8) {
                if app.pc.paired {
                    TextButton(
                        tr("Use the PC's sign-in"),
                        variant: .tonal,
                        symbol: "key",
                        busy: app.pc.receiving
                    ) {
                        Task {
                            if await app.pc.receiveSignIn() {
                                onSignedIn?()
                            }
                        }
                    }
                    .disabled(app.pc.receiving)

                    TextButton(tr("Change PC"), variant: .text, symbol: "qr_code_scanner") {
                        app.pc.clearProblem()
                        ui.pushDialog(.pairPC)
                    }
                    .disabled(app.pc.receiving)
                } else {
                    TextButton(tr("Pair a PC"), variant: .tonal, symbol: "qr_code_scanner") {
                        app.pc.clearProblem()
                        ui.pushDialog(.pairPC)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Appearance.rounding.large, style: .continuous)
                .fill(colors.layer1)
        )
    }
}
