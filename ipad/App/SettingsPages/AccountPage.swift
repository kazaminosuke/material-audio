// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Who is signed in: connecting, switching, receiving an encrypted handoff from
/// a paired PC, and disconnecting the YouTube Music account
/// (qml/settings/AccountPage.qml).
struct AccountPage: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors
    @Environment(\.settingsModalHost) private var modalHost

    private var statusValue: String {
        switch app.account.state {
        case .signedIn: return tr("Connected")
        case .checking: return tr("Checking the sign-in…")
        case .unreachable: return tr("Not connected")
        case .expired: return tr("Expired")
        case .signedOut, .failed: return tr("Not signed in")
        }
    }

    private var canDisconnect: Bool {
        switch app.account.state {
        case .signedIn, .unreachable, .expired: return true
        case .signedOut, .checking, .failed: return false
        }
    }

    private var busy: Bool {
        app.account.state == .checking || app.pc.receiving
    }

    private var errorText: String {
        if !app.pc.problem.isEmpty { return app.pc.problem }
        return app.account.problem
    }

    var body: some View {
        SettingsPage {
            ContentSection(title: tr("YouTube Music"), symbol: "account_circle") {
                if let info = app.account.info, !info.name.isEmpty {
                    PersonRow(
                        picture: info.artworkURL,
                        name: info.name,
                        detail: info.handle
                    )
                }

                StatusRow(
                    text: tr("Account"),
                    note: tr("Connect your account for Premium playback and your YouTube Music library."),
                    rowKey: "youtubeAccountStatus",
                    value: statusValue,
                    good: app.account.isSignedIn
                ) {
                    FlowLayout(spacing: 8) {
                        TextButton(
                            app.account.isSignedIn ? tr("Switch account") : tr("Sign in"),
                            variant: app.account.isSignedIn ? .tonal : .filled,
                            symbol: app.account.isSignedIn ? "switch_account" : "login",
                            busy: app.account.state == .checking
                        ) {
                            app.pc.clearProblem()
                            ui.pushDialog(.signIn)
                        }
                        .disabled(busy)

                        TextButton(
                            tr("Receive from PC"),
                            variant: .tonal,
                            symbol: "devices",
                            busy: app.pc.receiving
                        ) {
                            triggerPCHandoff()
                        }
                        .disabled(busy)

                        if app.account.state == .unreachable {
                            TextButton(
                                tr("Try again"),
                                variant: .tonal,
                                symbol: "refresh"
                            ) {
                                Task { await app.account.retry() }
                            }
                            .disabled(busy)
                        }

                        if canDisconnect {
                            TextButton(
                                tr("Disconnect"),
                                variant: .text,
                                symbol: "logout"
                            ) {
                                modalHost?.confirmSignOut = true
                            }
                            .disabled(busy)
                        }
                    }
                    .padding(.top, 4)

                    if !errorText.isEmpty {
                        StyledText(
                            errorText,
                            size: Appearance.fontSize.smaller,
                            color: colors.error,
                            lines: nil
                        )
                    }
                }

                SettingRow(
                    text: tr("Receive from PC"),
                    note: app.pc.paired
                        ? tr("Your PC asks you there before it hands over its sign-in. Material Audio has to be running on it.")
                        : tr("Pair this iPad with your PC on the same network to hand over your YouTube Music sign-in over an encrypted connection."),
                    symbol: "devices",
                    keywords: "\(tr("YouTube Music")) \(tr("Paired PC"))",
                    rowKey: "receiveFromPC",
                    content: {
                        PCApprovalWait()
                        FlowLayout(spacing: 8) {
                            if app.pc.paired {
                                TextButton(
                                    tr("Receive from PC"),
                                    variant: .tonal,
                                    symbol: "download",
                                    busy: app.pc.receiving
                                ) {
                                    triggerPCHandoff()
                                }
                                .disabled(busy)

                                TextButton(
                                    tr("Pair again"),
                                    variant: .text,
                                    symbol: "qr_code_scanner"
                                ) {
                                    ui.pushDialog(.pairPC)
                                }
                                .disabled(busy)
                            } else {
                                TextButton(
                                    tr("Pair with PC"),
                                    variant: .tonal,
                                    symbol: "qr_code_scanner"
                                ) {
                                    ui.pushDialog(.pairPC)
                                }
                                .disabled(busy)
                            }
                        }
                        .padding(.top, 4)
                    }
                )
            }

            LastFmPage()
        }
        .task {
            await app.pc.refresh()
        }
    }

    private func triggerPCHandoff() {
        if !app.pc.paired {
            ui.pushDialog(.pairPC)
            return
        }
        Task {
            let ok = await app.pc.receiveSignIn()
            if ok {
                ui.toast(tr("Connected"))
            }
        }
    }
}

/// A signed-in person's picture, name and handle (AccountPage.qml `component Person`).
private struct PersonRow: View {
    @Environment(\.scheme) private var colors

    let picture: String?
    let name: String
    let detail: String

    var body: some View {
        SettingRow(rowKey: "accountPerson", content: {
            HStack(spacing: 16) {
                ArtworkImage(
                    picture,
                    circular: true,
                    placeholder: "person"
                )
                .frame(width: 48, height: 48)

                VStack(alignment: .leading, spacing: 2) {
                    StyledText(
                        name,
                        size: Appearance.fontSize.larger,
                        weight: .semibold,
                        lines: 1
                    )
                    if !detail.isEmpty {
                        StyledText(
                            detail,
                            color: colors.onSurfaceVariant,
                            lines: 1
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 52)
        })
    }
}

/// Confirmation dialog hosted over `SettingsDialog` when disconnecting YouTube Music
/// (AccountPage.qml `logOutDialog`).
struct AccountSignOutDialog: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors

    let onDismiss: () -> Void

    init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
    }

    var body: some View {
        StyledDialog(
            tr("Sign out of YouTube Music?"),
            symbol: "logout",
            iconShape: "ghostish",
            body: tr("This iPad forgets your YouTube Music sign-in. Local files stay on this iPad, and you can sign in again any time."),
            onDismiss: onDismiss
        ) {
            EmptyView()
        } buttons: {
            TextButton(
                tr("Log Out"),
                background: colors.error,
                hoverBackground: colors.errorHover,
                labelColor: colors.onError
            ) {
                onDismiss()
                Task { await app.account.signOut() }
            }
            TextButton(
                tr("Cancel"),
                variant: .text
            ) {
                onDismiss()
            }
        }
    }
}
