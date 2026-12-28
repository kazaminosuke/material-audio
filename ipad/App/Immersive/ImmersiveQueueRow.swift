// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A song in the immersive queue: cover, scrolling title, artists, and a
/// speaker icon beside the current song or queue options menu for up-next rows
/// (qml/immersive/ImmersiveQueueRow.qml).
struct ImmersiveQueueRow: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    var track: Track
    var entry: QueueEntry?
    var current: Bool
    var onTap: (() -> Void)?

    @State private var hovered = false
    @State private var pressed = false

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
            .buttonStyle(PlainPressStyle(pressed: $pressed))
            .allowsHitTesting(!current)

            if current {
                Symbol("volume_up", size: 20, fill: 1, color: colors.primary)
                    .padding(.trailing, 4)
            } else {
                MenuButton(
                    "more_horiz",
                    label: tr("Queue options"),
                    size: 36,
                    iconSize: 20,
                    color: Color.white.opacity(0.72),
                    hoverBackground: Color.white.opacity(0.12)
                ) {
                    queueMenuEntries()
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 70)
        .opacity(track.isPlayable ? 1 : 0.38)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .circular)
                .fill(Color.white.opacity(current ? 0.07 : (pressed ? 0.08 : (hovered ? 0.04 : 0))))
                .animation(still.performance ? nil : Motion.fast, value: hovered)
                .animation(still.performance ? nil : Motion.fast, value: pressed)
        )
        .scaleEffect(!current && pressed ? 0.98 : 1)
        .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: pressed)
        .onHover { hovered = $0 }
        .onDisappear { pressed = false }
    }

    private var song: some View {
        HStack(spacing: 0) {
            ArtworkImage(
                track.artworkURL,
                radius: 8,
                fallbackKey: track.id
            )
            .frame(width: 54, height: 54)

            VStack(alignment: .leading, spacing: 3) {
                ScrollingText(
                    text: track.title,
                    color: current ? .white : Color.white.opacity(0.84),
                    size: Appearance.fontSize.small,
                    weight: current ? .bold : .semibold,
                    alignment: .leading,
                    running: current || hovered || pressed
                )
                if !track.artist.isEmpty {
                    StyledText(
                        track.artist,
                        size: Appearance.fontSize.smallie,
                        color: Color.white.opacity(0.6),
                        lines: 1
                    )
                }
            }
            .padding(.leading, 13)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
    }
}
