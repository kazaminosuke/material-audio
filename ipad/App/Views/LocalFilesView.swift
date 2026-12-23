// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Local Files: the playlists made on this device from music files of the
/// person's own, with a tile to start a new one and a card opening every file
/// (`LocalTracksView`) (qml/views/LocalFilesView.qml).
struct LocalFilesView: View {
    var body: some View {
        PlaylistsView(local: true)
    }
}
