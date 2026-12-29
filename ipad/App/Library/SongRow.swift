// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One song in a list: number or play glyph, artwork, title and artists, the
/// star and more buttons, and the time. Hovered, the card grows a little on a
/// spring, and it stays grown while its song is the one playing (qml/library/SongRow.qml).
struct SongRow: View {
    let index: Int
    let song: Track
    let songs: [Track]
    var context: PlayContext?
    var showsNumber: Bool
    var fromSearch: Bool
    var allowsPlaylistRemoval: Bool
    var removalPlaylist: Card?
    var artworkWanted: Bool
    var totalCount: Int?

    init(
        index: Int,
        song: Track,
        songs: [Track],
        context: PlayContext? = nil,
        showsNumber: Bool = true,
        fromSearch: Bool = false,
        allowsPlaylistRemoval: Bool = false,
        removalPlaylist: Card? = nil,
        artworkWanted: Bool = true,
        totalCount: Int? = nil
    ) {
        self.index = index
        self.song = song
        self.songs = songs
        self.context = context
        self.showsNumber = showsNumber
        self.fromSearch = fromSearch
        self.allowsPlaylistRemoval = allowsPlaylistRemoval
        self.removalPlaylist = removalPlaylist
        self.artworkWanted = artworkWanted
        self.totalCount = totalCount
    }

    static func numberSlotWidth(for count: Int) -> CGFloat {
        switch count {
        case ..<100: return 24
        case 100 ..< 1000: return 34
        case 1000 ..< 10_000: return 42
        default: return 50
        }
    }

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still
    @State private var hovered = false
    @State private var pressed = false
    @State private var rowWidth: CGFloat = 600
    @State private var starBurstScale: CGFloat = 0.3
    @State private var starBurstAngle: Double = -40
    @State private var starBurstOpacity: Double = 0
    @State private var starPopTask: Task<Void, Never>?

    private var isCurrent: Bool {
        app.player.hasSong && app.player.current?.id == song.id
    }

    private var saved: Bool {
        app.library.isSaved(song)
    }

    private var expanded: Bool {
        hovered || isCurrent
    }

    private var numberSlotWidth: CGFloat {
        Self.numberSlotWidth(for: max(totalCount ?? 0, songs.count, index + 1))
    }

    /// A song without a length among others that have one leaves its place
    /// empty, or its buttons would stand out of their column.
    private var lengthsShown: Bool {
        song.durationMs > 0 || songs.prefix(20).contains { $0.durationMs > 0 }
    }

    private func menuEntries() -> [MenuEntry] {
        SongOptionsMenu.entries(
            for: song,
            allowsPlaylistRemoval: allowsPlaylistRemoval,
            removalPlaylist: removalPlaylist,
            app: app,
            ui: ui
        )
    }

    private func playRow() {
        if fromSearch {
            app.search.played(song)
        }
        app.player.play(songs, at: index, from: context)
    }

    private func triggerStarPop() {
        guard !still.performance else { return }
        starPopTask?.cancel()
        starBurstScale = 0.3
        starBurstAngle = -40
        starBurstOpacity = 0
        starPopTask = Task { @MainActor in
            withAnimation(Motion.outBack(0.42, overshoot: 2)) {
                starBurstScale = 1.15
            }
            withAnimation(.easeOut(duration: 0.52)) {
                starBurstAngle = 40
            }
            withAnimation(.linear(duration: 0.09)) {
                starBurstOpacity = 1
            }
            try? await Task.sleep(for: .milliseconds(90))
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.26)) {
                starBurstOpacity = 0
            }
            // back to its start while it cannot be seen, or the next pop would not move
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            starBurstScale = 0.3
            starBurstAngle = -40
        }
    }

    var body: some View {
        let baseScale = expanded ? 1 + min(0.025, 10 / max(rowWidth, 1)) : 1
        let scale = baseScale - (pressed ? 0.018 : 0)

        HStack(spacing: 0) {
            Button { TouchTracker.shared.press(playRow) } label: {
                HStack(spacing: 0) {
                    if showsNumber {
                        numberSlot
                            .frame(width: numberSlotWidth, height: 58)
                    }

                    // Artwork 44x44 with optional live CompactMeter overlay
                    ZStack {
                        if artworkWanted {
                            ArtworkImage(
                                song.artworkURL,
                                radius: 6,
                                placeholder: "music_note"
                            )
                        } else {
                            RoundedRectangle(cornerRadius: 6, style: .circular)
                                .fill(colors.surfaceContainerHigh)
                        }

                        if isCurrent && app.settings.visualizersEnabled && app.settings.trackListVisualizer {
                            ZStack {
                                RoundedRectangle(cornerRadius: 6, style: .circular)
                                    .fill(Color.black.opacity(0.34))
                                CompactMeter(active: app.player.playing && !ui.immersiveOpen)
                                    .frame(width: 26, height: 22)
                            }
                            .transition(.pageReveal(still))
                        }
                    }
                    .frame(width: 44, height: 44)
                    .opacity(song.isPlayable ? 1 : 0.38)
                    .padding(.leading, showsNumber ? 12 : 0)

                    // Title & subtitle
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            StyledText(
                                song.title,
                                size: Appearance.fontSize.small,
                                weight: isCurrent ? .semibold : .regular,
                                color: isCurrent ? colors.primary : colors.onSurface,
                                lines: 1
                            )

                            if song.isExplicit {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 3, style: .circular)
                                        .fill(colors.surfaceContainerHighest)
                                    StyledText(
                                        "E",
                                        size: 9,
                                        weight: .bold,
                                        color: colors.onSurfaceVariant,
                                        lines: 1
                                    )
                                }
                                .frame(width: 14, height: 14)
                            }
                        }
                        let detail = Format.joined([song.artist, song.album], " — ")
                        // a file without tags has its name in the middle
                        if !detail.isEmpty {
                            StyledText(
                                detail,
                                size: Appearance.fontSize.smaller,
                                color: colors.onSurfaceVariant,
                                lines: 1
                            )
                        }
                    }
                    .opacity(song.isPlayable ? 1 : 0.38)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12)
                    .padding(.trailing, 8)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainPressStyle(pressed: $pressed, menu: menuEntries))
            .accessibilityLabel(Format.joined([song.title, song.artist], ", "))

            // Star + More buttons as sibling controls (no nested Button inside Button)
            HStack(spacing: 2) {
                let offlineState = app.offline.state(of: song)
                if offlineState != .none {
                    OfflineBadge(song: song, state: offlineState)
                }
                if !song.isLocalFile {
                    let starTooltip = song.videoID != nil
                        ? (saved ? tr("Remove from Library") : tr("Save to Library"))
                        : (saved ? tr("Remove from Favourite Songs") : tr("Add to Favourite Songs"))
                    ZStack {
                        MaterialShape(still.noShapes ? "circle" : "sunny")
                            .fill(colors.primaryContainer)
                            .frame(width: 40, height: 40)
                            .scaleEffect(starBurstScale)
                            .rotationEffect(.degrees(starBurstAngle))
                            .opacity(starBurstOpacity)
                            .allowsHitTesting(false)

                        IconButton(
                            "star",
                            label: starTooltip,
                            size: 28,
                            iconSize: 18,
                            toggled: saved,
                            color: saved ? colors.primary : colors.onSurfaceVariant,
                            burst: saved ? nil : "hearts"
                        ) {
                            if !saved {
                                triggerStarPop()
                            }
                            app.library.toggleSaved(song)
                        }
                    }
                    .frame(width: 28, height: 28)
                }

                MenuButton(
                    "more_horiz",
                    label: tr("More"),
                    size: 28,
                    iconSize: 18,
                    entries: menuEntries
                )
            }
            .padding(.trailing, lengthsShown ? 12 : 0)

            if lengthsShown {
                StyledText(
                    song.durationMs > 0 ? Format.playbackTime(song.durationMs) : "",
                    size: Appearance.fontSize.smaller,
                    color: colors.onSurfaceVariant,
                    lines: 1,
                    tabular: true
                )
                .frame(width: 42, alignment: .trailing)
                .contentShape(Rectangle())
                .onTapGesture { TouchTracker.shared.press(playRow) }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 58)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .circular)
                .fill(
                    isCurrent
                        ? colors.primary.opacity(pressed ? 0.12 : 0.07)
                        : pressed ? colors.onSurface.opacity(0.08)
                        : hovered ? colors.onSurface.opacity(0.05)
                        : colors.onSurface.opacity(0)
                )
                .animation(still.performance ? nil : .easeOut(duration: 0.12), value: hovered)
                .animation(still.performance ? nil : .easeOut(duration: 0.12), value: pressed)
                .animation(still.performance ? nil : .easeOut(duration: 0.12), value: isCurrent)
        )
        .scaleEffect(scale)
        .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: scale)
        .zIndex(expanded ? 2 : 1)
        .offeredWidth { rowWidth = $0 }
        .onHover { hovered = $0 }
        .onDisappear {
            pressed = false
            starPopTask?.cancel()
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var numberSlot: some View {
        let showsPlay = hovered || (pressed && !isCurrent)

        ZStack(alignment: .trailing) {
            if isCurrent && !hovered {
                PlayingCookie(active: app.player.playing)
                    // about the middle of the 16 pt mark on it
                    .offset(x: 7)
                    .transition(.pageReveal(still))
            }

            if showsPlay || isCurrent {
                Symbol(
                    showsPlay ? "play_arrow" : "volume_up",
                    size: 16,
                    fill: 1,
                    color: showsPlay ? colors.onSurface : colors.onPrimaryContainer
                )
                .offset(x: 3)
                .transition(.pageReveal(still))
            } else {
                StyledText(
                    "\(index + 1)",
                    size: Appearance.fontSize.smaller,
                    color: colors.onSurfaceVariant,
                    lines: 1,
                    tabular: true
                )
                .allowsTightening(true)
                .minimumScaleFactor(0.75)
                .transition(.pageReveal(still))
            }
        }
        .animation(still.performance ? nil : Motion.fast, value: hovered)
        .animation(still.performance ? nil : Motion.fast, value: pressed)
        .animation(still.performance ? nil : Motion.fast, value: isCurrent)
    }
}

private struct PlayingCookie: View {
    let active: Bool

    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still

    var body: some View {
        if active && !still.reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let angle = (t * 27).truncatingRemainder(dividingBy: 360)
                let pulse = 1 + 0.12 * sin(t * 0.9 * 7)
                MaterialShape(still.noShapes ? "circle" : "cookie6")
                    .fill(colors.primaryContainer)
                    .frame(width: 24, height: 24)
                    .rotationEffect(.degrees(angle))
                    .scaleEffect(pulse)
            }
        } else {
            MaterialShape(still.noShapes ? "circle" : "cookie6")
                .fill(colors.primaryContainer)
                .frame(width: 24, height: 24)
        }
    }
}
