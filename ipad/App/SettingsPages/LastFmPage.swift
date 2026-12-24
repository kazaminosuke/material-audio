// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The person's own Last.fm account, a part of the account page: the API
/// account they made for it, signing in through the browser, and whether what
/// plays here is sent there (qml/settings/LastFmSettings.qml).
struct LastFmPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors
    @Environment(\.openURL) private var openURL

    @State private var apiKey = ""
    @State private var secret = ""

    private var statusValue: String {
        if app.lastFm.connecting { return tr("Waiting for your browser…") }
        return app.lastFm.connected ? app.lastFm.userName : tr("Not connected")
    }

    private var statusNote: String {
        let lastFm = app.lastFm
        if lastFm.connecting {
            return tr("Allow Material Audio on the page that opened in your browser, then come back here.")
        }
        if lastFm.needsReconnect { return "" }
        if lastFm.pending > 0 {
            return lastFm.pending == 1
                ? tr("%n play is waiting to be sent.", n: lastFm.pending)
                : tr("%n plays are waiting to be sent.", n: lastFm.pending)
        }
        if lastFm.connected { return tr("Plays from this iPad and your PC come together in this account.") }
        return lastFm.configured
            ? tr("Connect to send what you play here to your Last.fm profile.")
            : tr("Enter an API key and shared secret below first.")
    }

    private var canSave: Bool {
        ![apiKey, secret].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { openURL(url) }
    }

    private func save() {
        guard canSave else { return }
        let entered = (apiKey, secret)
        apiKey = ""
        secret = ""
        Task { await app.lastFm.saveKeys(apiKey: entered.0, secret: entered.1) }
    }

    var body: some View {
        ContentSection(title: "Last.fm", symbol: "graphic_eq", available: app.lastFm.available) {
            StatusRow(
                text: tr("Account"),
                note: statusNote,
                keywords: "Last.fm scrobble",
                rowKey: "lastFmAccount",
                value: statusValue,
                good: app.lastFm.connected && !app.lastFm.needsReconnect
            ) {
                if !app.lastFm.problem.isEmpty {
                    StyledText(app.lastFm.problem, size: Appearance.fontSize.smaller, color: colors.error, lines: nil)
                }
                accountButtons
                    .padding(.top, 4)
            }

            ConfigSwitch(
                text: tr("Scrobble what I play"),
                note: tr("YouTube Music and local files, once half a song or four minutes of it were heard. Not while history is paused, or while this iPad plays for your PC."),
                available: app.lastFm.connected,
                rowKey: "lastFmScrobbling",
                checked: app.settings.lastFmScrobbling
            ) { app.settings.lastFmScrobbling = $0 }

            SettingRow(
                text: tr("Last.fm API account"),
                note: app.lastFm.configured
                    ? tr("A key is saved in this iPad's Keychain. Saving another one disconnects the account.")
                    : tr("Create a free API account on Last.fm and paste its API key and shared secret here. No callback URL is needed. They are kept in this iPad's Keychain."),
                keywords: "API key shared secret",
                rowKey: "lastFmKeys",
                content: {
                    OutlinedTextField(text: $apiKey, placeholder: tr("API key"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(maxWidth: 460)
                    LastFmSecretField(text: $secret, placeholder: tr("Shared secret"), accepted: save)
                        .frame(maxWidth: 460)
                    FlowLayout(spacing: 8) {
                        TextButton(tr("Save"), variant: .tonal) { save() }
                            .disabled(!canSave)
                        TextButton(tr("Create an API Account"), variant: .text, symbol: "open_in_new") {
                            open("https://www.last.fm/api/account/create")
                        }
                        if app.lastFm.configured {
                            TextButton(tr("Forget the Key"), variant: .text, symbol: "delete") {
                                Task { await app.lastFm.disconnect(keys: true) }
                            }
                        }
                    }
                }
            )
        }
    }

    private var accountButtons: some View {
        FlowLayout(spacing: 8) {
            if app.lastFm.connecting {
                TextButton(tr("Cancel"), variant: .tonal) { app.lastFm.cancelConnect() }
            } else if !app.lastFm.connected || app.lastFm.needsReconnect {
                TextButton(app.lastFm.needsReconnect ? tr("Connect Again") : tr("Connect Last.fm"), symbol: "login") {
                    app.lastFm.connect { openURL($0) }
                }
                .disabled(!app.lastFm.configured)
            }
            if app.lastFm.connected {
                if app.lastFm.pending > 0 && !app.lastFm.needsReconnect {
                    TextButton(tr("Send Now"), variant: .tonal, symbol: "sync") {
                        Task { await app.lastFm.sendPending() }
                    }
                }
                TextButton(tr("Disconnect"), variant: .text, symbol: "logout") {
                    Task { await app.lastFm.disconnect() }
                }
            }
        }
    }
}

/// A field for something that is not to be read over a shoulder
/// (qml/components/SecretField.qml).
private struct LastFmSecretField: View {
    @Environment(\.scheme) private var colors
    @FocusState private var focused: Bool

    @Binding var text: String
    let placeholder: String
    let accepted: () -> Void

    var body: some View {
        ZStack(alignment: .leading) {
            if text.isEmpty {
                StyledText(placeholder, size: Appearance.fontSize.small, color: colors.onSurfaceVariant, lines: 1)
                    .allowsHitTesting(false)
            }
            SecureField("", text: $text)
                .styledFont(size: Appearance.fontSize.small)
                .foregroundStyle(colors.onSurface)
                .tint(colors.primary)
                .focused($focused)
                .onSubmit(accepted)
                .accessibilityLabel(placeholder)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .overlay(
            RoundedRectangle(cornerRadius: Appearance.rounding.verySmall, style: .circular)
                .strokeBorder(focused ? colors.primary : colors.outline, lineWidth: focused ? 2 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }
}
