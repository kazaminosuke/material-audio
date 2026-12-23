// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Window-shared song context menu router matching `qml/design/SongMenus.qml`.
/// `SongOptionsMenu` registers `builder` to supply the full list of entries for
/// a track or queued song.
@MainActor
enum SongMenus {
    typealias Builder = @MainActor (
        _ track: Track,
        _ allowsPlaylistRemoval: Bool,
        _ queueEntryID: Int?,
        _ ui: UiState,
        _ app: AppModel
    ) -> [MenuEntry]

    /// Registered by `SongOptionsMenu` / `MainView` to construct the full
    /// song & queue options menu.
    static var builder: Builder?

    static func entries(
        for track: Track,
        allowsPlaylistRemoval: Bool = false,
        queueEntryID: Int? = nil,
        ui: UiState,
        app: AppModel
    ) -> [MenuEntry] {
        if let builder {
            return builder(track, allowsPlaylistRemoval, queueEntryID, ui, app)
        }
        return []
    }

    static func open(
        _ track: Track,
        allowsPlaylistRemoval: Bool = false,
        at anchor: CGRect = .zero,
        ui: UiState,
        app: AppModel
    ) {
        let items = entries(for: track, allowsPlaylistRemoval: allowsPlaylistRemoval, queueEntryID: nil, ui: ui, app: app)
        ui.popup(items, at: anchor)
    }

    static func openAt(
        _ track: Track,
        allowsPlaylistRemoval: Bool = false,
        anchor: CGRect,
        ui: UiState,
        app: AppModel
    ) {
        open(track, allowsPlaylistRemoval: allowsPlaylistRemoval, at: anchor, ui: ui, app: app)
    }

    static func openQueue(
        _ entry: QueueEntry,
        anchor: CGRect = .zero,
        ui: UiState,
        app: AppModel
    ) {
        let items = entries(for: entry.track, allowsPlaylistRemoval: false, queueEntryID: entry.id, ui: ui, app: app)
        ui.popup(items, at: anchor)
    }
}
