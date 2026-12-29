// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// How a song stands offline, small in its row: here by hand, here by itself,
/// or on its way. Tapped, it offers to keep it or to take it away
/// (qml/library/OfflineBadge.qml).
struct OfflineBadge: View {
    let song: Track
    let state: Offline.State

    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors: MaterialScheme

    private var symbol: String {
        switch state {
        case .pinned: "offline_pin"
        case .smart: "offline_bolt"
        case .downloading: "downloading"
        case .paused: "pause_circle"
        case .failed: "error"
        case .waiting, .none: "schedule"
        }
    }

    private var label: String {
        let name = switch state {
        case .pinned: tr("Saved offline")
        case .smart: tr("Saved automatically")
        default: ""
        }
        return Format.joined([name, app.offline.details(of: song)])
    }

    var body: some View {
        MenuButton(
            symbol,
            label: label,
            size: 28,
            iconSize: 16,
            color: state == .pinned ? colors.primary : state == .failed ? colors.error : colors.onSurfaceVariant
        ) {
            Self.entries(for: song, offline: app.offline)
        }
    }

    /// What can be done about it: in its own menu, and in the song's.
    static func entries(for song: Track, offline: Offline) -> [MenuEntry] {
        guard offline.canKeep(song) else { return [] }
        let state = offline.state(of: song)
        var items: [MenuEntry] = []
        if state == .none || state == .smart || state == .failed {
            items.append(.item(MenuItem(
                text: state == .smart ? tr("Always Keep Offline") : state == .failed ? tr("Try Again") : tr("Save Offline"),
                symbol: state == .smart ? "push_pin" : state == .failed ? "refresh" : "download",
                action: { offline.save(song) }
            )))
        }
        if state != .none {
            items.append(.item(MenuItem(
                text: state.isHere ? tr("Remove from Offline") : tr("Cancel Download"),
                symbol: state.isHere ? "delete" : "close",
                destructive: state.isHere,
                action: { offline.remove(song) }
            )))
        }
        return items
    }
}
