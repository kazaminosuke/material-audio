// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Browser login waiting dialog (qml/shell/LoginDialog.qml). On iPad, YouTube
/// Music sign-in uses `SignInView` or encrypted PC handoff (`PCLink`), while
/// this view preserves the PC browser-wait dialog structure if ever presented.
struct LoginDialog: View {
    var forLibrary: Bool
    var authorizationURL: String
    var onReopen: () -> Void
    var onCancel: () -> Void

    init(
        forLibrary: Bool = true,
        authorizationURL: String = "",
        onReopen: @escaping () -> Void = {},
        onCancel: @escaping () -> Void = {}
    ) {
        self.forLibrary = forLibrary
        self.authorizationURL = authorizationURL
        self.onReopen = onReopen
        self.onCancel = onCancel
    }

    @Environment(UiState.self) private var ui

    var body: some View {
        StyledDialog(
            tr("Waiting for your browser…"),
            symbol: "key",
            iconShape: "clover4",
            body: forLibrary
                ? tr("Sign in to Spotify in the browser window that just opened to connect your library.")
                : tr("Sign in to Spotify in the browser window that just opened to connect playback."),
            onDismiss: onCancel
        ) {
            EmptyView()
        } buttons: {
            TextButton(tr("Open Again"), variant: .tonal) {
                onReopen()
            }
            TextButton(tr("Copy Link"), variant: .text) {
                UIPasteboard.general.string = authorizationURL
                ui.toast(tr("Login link copied"))
            }
            TextButton(tr("Cancel"), variant: .text) {
                onCancel()
            }
        }
    }
}
