// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// First-time connection setup view (qml/views/SetupView.qml). On iPad,
/// YouTube Music is the primary service (no Spotify OAuth setup required), so
/// this view guides connecting YouTube Music directly or from a paired PC while
/// preserving the PC visual layout, tokens, and step list structure.
struct SetupView: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme

    init() {}

    var connected: Bool { app.account.isSignedIn }

    var body: some View {
        ScrollView {
            ZStack(alignment: .top) {
                Stickers("setup", count: 6)
                    .frame(maxWidth: .infinity, minHeight: 520)

                VStack(spacing: 20) {
                    Symbol("library_music", size: 56, fill: 1, color: colors.primary)
                        .frame(width: 64, height: 64)

                    TitleText(tr("Connect YouTube Music"), size: Appearance.fontSize.display, lines: 2)
                        .multilineTextAlignment(.center)

                    StyledText(
                        tr("Sign in on this iPad with your password, or receive your paired PC’s sign-in when using a passkey or security key. Only the session cookies are kept in this iPad’s Keychain."),
                        size: Appearance.fontSize.small,
                        color: colors.onSurfaceVariant,
                        lines: nil
                    )
                    .multilineTextAlignment(.center)

                    VStack(alignment: .leading, spacing: 14) {
                        stepRow(
                            number: 1,
                            title: tr("Sign in on this iPad"),
                            detail: tr("Opens Google’s sign-in page inside Material Audio. Best for password and two-step verification.")
                        )

                        stepRow(
                            number: 2,
                            title: tr("Use the PC's sign-in"),
                            detail: tr("Pair this iPad with your PC on the same network to hand over your YouTube Music sign-in over an encrypted connection.")
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 12) {
                        TextButton(
                            tr("Sign in on this iPad"),
                            variant: connected ? .tonal : .filled,
                            symbol: connected ? "check" : "login"
                        ) {
                            ui.dialog = .signIn
                        }
                        .disabled(connected)

                        TextButton(
                            tr("Pair with PC"),
                            variant: .tonal,
                            symbol: "qr_code_scanner"
                        ) {
                            ui.dialog = .pairPC
                        }
                    }
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, 36)
                .padding(.top, Appearance.sizes.topBarHeight + 36)
                .padding(.bottom, 72)
            }
            .overscrollStretch()
        }
    }

    private func stepRow(number: Int, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(colors.primary)
                    .frame(width: 26, height: 26)
                StyledText(
                    "\(number)",
                    size: Appearance.fontSize.smallie,
                    weight: .bold,
                    color: colors.onPrimary,
                    lines: 1
                )
            }

            VStack(alignment: .leading, spacing: 2) {
                StyledText(title, size: Appearance.fontSize.normal, weight: .semibold, lines: nil)
                StyledText(detail, size: Appearance.fontSize.smallie, color: colors.onSurfaceVariant, lines: nil)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
