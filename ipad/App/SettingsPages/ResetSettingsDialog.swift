// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Asks before every setting goes back to what it is in a new app.
struct ResetSettingsDialog: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors

    let onDismiss: () -> Void

    var body: some View {
        StyledDialog(
            tr("Reset all settings?"),
            symbol: "restart_alt",
            iconShape: "cookie9",
            body: tr("Every setting goes back to what it was when the app was new, the language and the lyrics sources among them. Your account, pairing, library, history, equalizer and edited lyrics stay."),
            onDismiss: onDismiss
        ) {
            EmptyView()
        } buttons: {
            TextButton(
                tr("Reset"),
                background: colors.error,
                hoverBackground: colors.errorHover,
                labelColor: colors.onError
            ) {
                onDismiss()
                app.settings.reset()
                ui.toast(tr("The settings were reset"))
            }
            TextButton(tr("Cancel"), variant: .text) {
                onDismiss()
            }
        }
    }
}
