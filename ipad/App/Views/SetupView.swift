// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// First-time connection setup view (qml/views/SetupView.qml). On iPad,
/// YouTube Music is the primary service (no Spotify OAuth setup required), so
/// this view guides connecting YouTube Music directly or from a paired PC while
/// preserving the exact PC visual layout, tokens, and step list structure.
struct SetupView: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme

    @State private var clientID = ""
    var redirectURI: String

    init(redirectURI: String = "http://127.0.0.1:8888/callback") {
        self.redirectURI = redirectURI
    }
    var libraryConnected: Bool { app.account.isSignedIn }
    var playbackConnected: Bool { app.account.isSignedIn }

    var body: some View {
        ScrollView {
            ZStack(alignment: .top) {
                Stickers("setup", count: 6)
                    .frame(maxWidth: .infinity, minHeight: 520)

                VStack(spacing: 20) {
                    Symbol("library_music", size: 56, fill: 1, color: colors.primary)
                        .frame(width: 64, height: 64)

                    TitleText(tr("Connect Your Music"), size: Appearance.fontSize.display, lines: 2)
                        .multilineTextAlignment(.center)

                    StyledText(
                        tr("Material Audio needs a Client ID from your own Spotify developer app. You only have to set this up once."),
                        size: Appearance.fontSize.small,
                        color: colors.onSurfaceVariant,
                        lines: nil
                    )
                    .multilineTextAlignment(.center)

                    VStack(alignment: .leading, spacing: 14) {
                        stepRow(
                            number: 1,
                            title: tr("Create a Spotify app"),
                            detail: tr("Open the Spotify Developer Dashboard, choose Create app, and select Web API if Spotify asks.")
                        )

                        TextButton(
                            tr("Open Spotify Developer Dashboard"),
                            variant: .text,
                            symbol: "open_in_new"
                        ) {
                            if let url = URL(string: "https://developer.spotify.com/dashboard") {
                                UIApplication.shared.open(url)
                            }
                        }
                        .padding(.leading, 38)

                        stepRow(
                            number: 2,
                            title: tr("Add Material Audio's redirect URI"),
                            detail: tr("In the app settings, add this exact address under Redirect URIs, then save:")
                        )

                        Text(redirectURI)
                            .font(.system(size: Appearance.fontSize.smallie, design: .monospaced))
                            .foregroundStyle(colors.onSurface)
                            .textSelection(.enabled)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: Appearance.rounding.verySmall, style: .continuous)
                                    .fill(colors.surfaceContainerHigh)
                            )
                            .padding(.leading, 38)

                        stepRow(
                            number: 3,
                            title: tr("Paste your Client ID"),
                            detail: tr("Copy the Client ID from the app settings. You do not need the Client Secret.")
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    OutlinedTextField(
                        text: $clientID,
                        placeholder: tr("Spotify Client ID"),
                        accepted: { ui.dialog = .signIn }
                    )
                    .frame(maxWidth: 460)

                    HStack(spacing: 12) {
                        TextButton(
                            libraryConnected ? tr("Library Connected") : tr("Connect Library"),
                            variant: libraryConnected ? .tonal : .filled,
                            symbol: libraryConnected ? "check" : nil
                        ) {
                            ui.dialog = .signIn
                        }
                        .disabled(libraryConnected || clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        TextButton(
                            playbackConnected ? tr("Playback Connected") : tr("Connect Playback"),
                            variant: libraryConnected && !playbackConnected ? .filled : .tonal,
                            symbol: playbackConnected ? "check" : nil
                        ) {
                            ui.dialog = .signIn
                        }
                        .disabled(playbackConnected)
                    }

                    StyledText(
                        libraryConnected && !playbackConnected
                            ? tr("Your library is connected. Now connect playback so Material Audio can play music.")
                            : playbackConnected && !libraryConnected
                            ? tr("Playback is connected. Now connect your library to see your music.")
                            : tr("Connect Library first, then Connect Playback so Material Audio can play music."),
                        size: Appearance.fontSize.smaller,
                        color: libraryConnected != playbackConnected ? colors.primary : colors.onSurfaceVariant,
                        lines: nil
                    )
                    .multilineTextAlignment(.center)
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, 36)
                .padding(.top, Appearance.sizes.topBarHeight + 36)
                .padding(.bottom, 72)
            }
        }
        .overscrollStretch()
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
