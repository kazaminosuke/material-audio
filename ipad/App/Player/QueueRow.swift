// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One row in the side panel's queue (qml/player/QueueRow.qml).
struct QueueRow: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors

    var track: Track
    var entry: QueueEntry?
    var current: Bool
    var onTap: (() -> Void)?

    @State private var hovered = false

    init(
        track: Track,
        entry: QueueEntry? = nil,
        current: Bool = false,
        onTap: (() -> Void)? = nil
    ) {
        self.track = track
        self.entry = entry
        self.current = current
        self.onTap = onTap
    }

    private func queueMenuEntries() -> [MenuEntry] {
        guard !current else { return [] }
        return SongMenus.entries(
            for: track,
            allowsPlaylistRemoval: false,
            queueEntryID: entry?.id,
            ui: ui,
            app: app
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                TouchTracker.shared.press { if !current { onTap?() } }
            } label: {
                song
            }
            .buttonStyle(PlainPressStyle())
            .allowsHitTesting(!current)

            if !current {
                MenuButton(
                    "more_horiz",
                    label: tr("Queue options"),
                    size: 30,
                    iconSize: 18,
                    color: nil
                ) {
                    queueMenuEntries()
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 54)
        .opacity(track.isPlayable ? 1 : 0.38)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .circular)
                .fill(hovered && !current ? colors.layer1Hover : .clear)
        )
        .onHover { hovered = $0 }
    }

    private var song: some View {
        HStack(spacing: 0) {
            ArtworkImage(
                track.artworkURL,
                radius: 6,
                fallbackKey: track.id
            )
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                StyledText(
                    track.title,
                    size: Appearance.fontSize.smallie,
                    weight: current ? .semibold : .regular,
                    color: current ? colors.primary : colors.onSurface,
                    lines: 1
                )
                if !track.artist.isEmpty {
                    StyledText(
                        track.artist,
                        size: Appearance.fontSize.smaller,
                        color: colors.onSurfaceVariant,
                        lines: 1
                    )
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
    }
}
