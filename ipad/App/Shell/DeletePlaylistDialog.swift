// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Confirmation dialog for deleting a playlist (qml/shell/DeletePlaylistDialog.qml).
struct DeletePlaylistDialog: View {
    let playlist: Card
    var onDismiss: (() -> Void)?

    init(playlist: Card, onDismiss: (() -> Void)? = nil) {
        self.playlist = playlist
        self.onDismiss = onDismiss
    }

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme

    private func dismiss() {
        if let onDismiss { onDismiss() } else { ui.dialog = nil }
    }

    private var bodyText: String {
        if playlist.isLocal {
            return tr("This deletes the playlist from this computer. Its music files stay where they are.")
        } else if playlist.isSmart {
            return tr("This deletes the playlist and its rules. The songs in it stay where they are.")
        } else {
            return tr("This deletes the playlist from your YouTube Music account.")
        }
    }

    var body: some View {
        StyledDialog(
            tr("Delete “%1”?", playlist.title),
            symbol: "delete",
            iconShape: "ghostish",
            body: bodyText,
            onDismiss: dismiss
        ) {
            EmptyView()
        } buttons: {
            TextButton(
                tr("Delete Playlist"),
                background: colors.error,
                hoverBackground: colors.errorHover,
                labelColor: colors.onError
            ) {
                let target = playlist
                if case let .playlist(current) = ui.page, current.id == target.id {
                    // out of the history, and on to the list it was in
                    ui.goBack()
                    ui.show(target.isLocal ? .localFiles : target.isSmart ? .smartPlaylists : .playlists)
                }
                dismiss()
                Task {
                    await app.library.delete(target)
                }
            }
            TextButton(tr("Cancel"), variant: .text) {
                dismiss()
            }
        }
    }
}
