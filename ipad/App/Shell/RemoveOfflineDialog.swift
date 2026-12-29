// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Asks before songs kept offline are deleted.
struct RemoveOfflineDialog: View {
    let which: UiState.OfflineSongs

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme

    private var headline: String {
        switch which {
        case .pinned: tr("Remove these songs from offline?")
        case .smart: tr("Clear the automatically saved songs?")
        case .all: tr("Delete all offline data?")
        }
    }

    private var bodyText: String {
        switch which {
        case .pinned: tr("Their files are deleted from this iPad. They still play from YouTube Music.")
        case .smart: tr("Songs you saved yourself stay. The cleared ones are saved again only after you play them again.")
        case .all: tr("Every saved song, cover and lyric is deleted from this iPad, including the ones you saved yourself.")
        }
    }

    private var action: String {
        switch which {
        case .pinned: tr("Remove")
        case .smart: tr("Clear")
        case .all: tr("Delete All")
        }
    }

    var body: some View {
        StyledDialog(
            headline,
            symbol: "delete",
            iconShape: "ghostish",
            body: bodyText,
            onDismiss: { ui.dismissDialog() }
        ) {
            EmptyView()
        } buttons: {
            TextButton(
                action,
                background: colors.error,
                hoverBackground: colors.errorHover,
                labelColor: colors.onError
            ) {
                switch which {
                case .pinned: app.offline.remove(app.offline.pinned)
                case .smart: app.offline.clearSmart()
                case .all: app.offline.clearAll()
                }
                ui.dismissDialog()
            }
            TextButton(tr("Cancel"), variant: .text) { ui.dismissDialog() }
        }
    }
}
