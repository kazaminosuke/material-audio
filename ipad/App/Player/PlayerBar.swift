// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The floating player bar: transport, what is playing with its seek line,
/// compact meter, and lyrics, queue, sleep timer, sound and volume controls
/// (qml/player/PlayerBar.qml).
struct PlayerBar: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    var externalArtworkFlight: Bool
    var onImmersiveRequested: (() -> Void)?

    @State private var barWidth: CGFloat = 720
    @State private var progressExpanded = false
    @State private var scrubPosition: Double? = nil
    @State private var artHovered = false
    @State private var popScale: CGFloat = 1
    @State private var popTask: Task<Void, Never>?
    @State private var coverFrame: CGRect = .zero

    init(
        externalArtworkFlight: Bool = false,
        onImmersiveRequested: (() -> Void)? = nil
    ) {
        self.externalArtworkFlight = externalArtworkFlight
        self.onImmersiveRequested = onImmersiveRequested
    }

    private var compact: Bool { barWidth < 560 }
    private var tiny: Bool { barWidth < 400 }
    private var narrow: Bool { barWidth < 500 }
    private var buttonSize: CGFloat { tiny ? 26 : (compact ? 28 : 32) }
    private var innerGap: CGFloat { tiny ? 6 : (compact ? 8 : 14) }
    private var barHeight: CGFloat { tiny ? 56 : 64 }
    private var artSize: CGFloat { tiny ? 30 : 40 }
    private var showsMeter: Bool {
        !compact && app.settings.visualizersEnabled && app.settings.playerBarVisualizer && app.player.hasSong
    }
    private var currentPositionMs: Double {
        scrubPosition ?? Double(app.player.positionMs)
    }
    private var durationMs: Double {
        Double(max(app.player.durationMs, app.player.current?.durationMs ?? 0))
    }

    private func openImmersive() {
        guard app.player.hasSong else { return }
        if let onImmersiveRequested {
            onImmersiveRequested()
        } else {
            ui.openImmersive(from: coverFrame.isEmpty ? nil : coverFrame, settings: app.settings)
        }
    }

    var body: some View {
        HStack(spacing: innerGap) {
            transportSection
                .padding(.leading, compact ? 8 : 12)

            nowPlayingSection

            utilitiesSection
                .padding(.trailing, compact ? 8 : 12)
        }
        .frame(height: barHeight)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .circular)
                .fill(colors.surfaceContainerHigh)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .circular)
                        .strokeBorder(colors.outlineVariant.opacity(0.4), lineWidth: 1)
                )
                .softShadow(radius: 20, blur: 18, y: 6, color: Color.black.opacity(0.2))
        )
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { barWidth = geo.size.width }
                    .onChange(of: geo.size.width) { _, w in barWidth = w }
            }
        )
        .onChange(of: app.player.current?.id) { _, _ in
            popTask?.cancel()
            guard !still.performance else {
                popScale = 1
                return
            }
            popScale = 0.7
            popTask = Task { @MainActor in
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(Motion.outBack(0.56, overshoot: 2.4)) {
                    popScale = 1
                }
            }
        }
        .onDisappear {
            popTask?.cancel()
            popTask = nil
        }
    }

    private var transportSection: some View {
        HStack(spacing: tiny ? 0 : 4) {
            if !narrow {
                TransportButton(
                    "shuffle",
                    label: app.player.shuffle ? tr("Disable shuffle") : tr("Enable shuffle"),
                    effect: .bounce,
                    toggledShape: "clover4",
                    size: buttonSize,
                    iconSize: tiny ? 18 : 20,
                    toggled: app.player.shuffle,
                    fillsWhenToggled: false,
                    onSecondaryClick: { app.player.reshuffle() }
                ) {
                    app.player.toggleShuffle()
                }
            }

            TransportButton(
                "skip_previous",
                label: tr("Previous song"),
                effect: .nudgeLeft,
                size: buttonSize,
                iconSize: tiny ? 20 : 24,
                hoverShape: "arrow",
                hoverAngle: -90,
                alwaysFilled: true
            ) {
                app.player.skipBackward()
            }
            .disabled(!app.player.canSkipBackward)

            PlayButton(
                size: tiny ? 36 : (compact ? 40 : 44),
                playing: app.player.playing,
                color: colors.primary,
                hoverColor: colors.primaryHover,
                iconColor: colors.onPrimary
            ) {
                app.player.togglePlayback()
            }
            .disabled(!app.player.hasSong)

            TransportButton(
                "skip_next",
                label: tr("Next song"),
                effect: .nudgeRight,
                size: buttonSize,
                iconSize: tiny ? 20 : 24,
                hoverShape: "arrow",
                hoverAngle: 90,
                alwaysFilled: true
            ) {
                app.player.skipForward()
            }
            .disabled(!app.player.canSkipForward)

            if !narrow {
                let repeatMode = app.player.repeatMode
                TransportButton(
                    repeatMode == .one ? "repeat_one" : "repeat",
                    label: repeatMode == .one ? tr("Repeat song")
                        : (repeatMode == .all ? tr("Repeat queue") : tr("Repeat off")),
                    effect: .bounce,
                    toggledShape: repeatMode == .one ? "cookie4" : "cookie6",
                    size: buttonSize,
                    iconSize: tiny ? 18 : 20,
                    toggled: repeatMode != .off,
                    fillsWhenToggled: false
                ) {
                    app.player.cycleRepeatMode()
                }
                .disabled(!app.player.hasSong)
            }
        }
    }

    private var nowPlayingSection: some View {
        GeometryReader { geo in
            let titleFits = geo.size.width - artSize - 8 >= 48
            let seekLift: CGFloat = progressExpanded ? -5 : 0

            ZStack(alignment: .leading) {
                // Cover artwork
                ZStack {
                    ArtworkImage(
                        app.player.current?.artworkURL,
                        radius: Appearance.sizes.smallArtworkRadius,
                        fallbackKey: app.player.current?.id ?? "",
                        crossfade: true
                    )
                    .frame(width: artSize, height: artSize)
                    .softShadow(
                        radius: Appearance.sizes.smallArtworkRadius,
                        blur: 7,
                        y: 3,
                        color: Color.black.opacity(artHovered ? 0.22 : 0)
                    )

                    RoundedRectangle(cornerRadius: Appearance.sizes.smallArtworkRadius, style: .circular)
                        .fill(Color.black.opacity(artHovered && app.player.hasSong ? 0.25 : 0))
                        .frame(width: artSize, height: artSize)
                        .overlay {
                            Symbol("open_in_full", size: 16, weight: 600, color: .white)
                                .opacity(artHovered && app.player.hasSong ? 1 : 0)
                        }
                        .animation(still.performance ? nil : .easeInOut(duration: 0.16), value: artHovered)
                }
                .scaleEffect((artHovered ? 1.12 : 1.0) * popScale)
                .animation(
                    still.performance ? nil : (artHovered ? Motion.outBack(0.22) : .easeOut(duration: 0.34)),
                    value: artHovered
                )
                .opacity(externalArtworkFlight ? 0 : 1)
                .offset(y: -4)
                .background(
                    GeometryReader { artGeo in
                        Color.clear
                            .onAppear { coverFrame = artGeo.frame(in: UiState.space) }
                            .onChange(of: artGeo.frame(in: UiState.space)) { _, rect in coverFrame = rect }
                    }
                )
                .onHover { artHovered = $0 }
                .onTapGesture { openImmersive() }
                .onMenuRequest {
                    [
                        .item(MenuItem(
                            text: tr("Open Immersive Player"),
                            symbol: "open_in_full",
                            enabled: app.player.hasSong,
                            action: { openImmersive() }
                        ))
                    ]
                }
                .zIndex(2)

                // Song info + like + more
                if titleFits {
                    HStack(spacing: 4) {
                        VStack(alignment: .leading, spacing: 1) {
                            TitleText(
                                app.player.hasSong ? (app.player.current?.title ?? "") : tr("Not Playing"),
                                size: Appearance.fontSize.small,
                                color: colors.onSurface,
                                lines: 1,
                                animateChange: true,
                                changeDistanceX: 6,
                                changeDistanceY: 0
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .overlay(alignment: .bottom) {
                                if app.player.loading {
                                    LoadingTitleGleam(color: colors.primary)
                                        .frame(height: 2)
                                        .offset(y: 3)
                                        .transition(.opacity)
                                }
                            }
                            StyledText(
                                app.player.hasSong ? (app.player.current?.artist ?? "") : tr("Choose something to play"),
                                size: Appearance.fontSize.smaller,
                                color: colors.onSurfaceVariant,
                                lines: 1
                            )
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if !compact, app.library.signedIn, let current = app.player.current, !current.isLocalFile {
                            let liked = app.library.isLiked(current)
                            IconButton(
                                "thumb_up",
                                label: liked ? tr("Remove Like") : tr("Like Song"),
                                size: 28,
                                iconSize: 17,
                                alwaysFilled: liked,
                                color: liked ? colors.primary : colors.onSurfaceVariant
                            ) {
                                app.library.toggleLiked(current)
                            }
                            .padding(.trailing, -2)
                        }

                        if app.player.hasSong && !compact, let current = app.player.current {
                            MenuButton(
                                "more_horiz",
                                label: tr("More"),
                                size: 28,
                                iconSize: 18,
                                color: nil
                            ) {
                                SongMenus.entries(
                                    for: current,
                                    allowsPlaylistRemoval: false,
                                    queueEntryID: nil,
                                    ui: ui,
                                    app: app
                                )
                            }
                        }
                    }
                    .blur(radius: progressExpanded ? 20 : 0)
                    .saturation(progressExpanded ? 0.8 : 1.0)
                    .animation(still.performance ? nil : .easeOut(duration: 0.26), value: progressExpanded)
                    .padding(.leading, artSize + 8)
                    .padding(.trailing, showsMeter ? 30 + 9 : 0)
                    .padding(.top, 7)
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .clipped()
                }

                // Compact 6-bar spectrum meter
                if showsMeter {
                    CompactMeter(active: app.player.playing && !ui.immersiveOpen)
                        .frame(width: 30, height: 34)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                }

                // Floating times above seek bar while hovered / scrubbing
                HStack(spacing: 0) {
                    StyledText(
                        Format.playbackTime(currentPositionMs),
                        size: Appearance.fontSize.smallest,
                        weight: .medium,
                        color: colors.onSurface,
                        lines: 1,
                        tabular: true
                    )
                    Spacer(minLength: 4)
                    StyledText(
                        "−" + Format.playbackTime(max(durationMs - currentPositionMs, 0)),
                        size: Appearance.fontSize.smallest,
                        weight: .medium,
                        color: colors.onSurface,
                        lines: 1,
                        tabular: true
                    )
                }
                .opacity(progressExpanded ? 1 : 0)
                .animation(still.performance ? nil : .easeInOut(duration: 0.16), value: progressExpanded)
                .offset(y: seekLift)
                .animation(still.performance ? nil : Motion.bounce, value: seekLift)
                .padding(.leading, titleFits ? artSize + 8 : 0)
                .padding(.trailing, showsMeter ? 30 + 9 : 0)
                .padding(.bottom, 18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(false)

                // Seek bar at the bottom of nowPlaying
                SeekBar(
                    expanded: $progressExpanded,
                    showsPreview: true,
                    scrubbing: $scrubPosition
                )
                .frame(height: 18)
                .offset(y: seekLift)
                .animation(still.performance ? nil : Motion.bounce, value: seekLift)
                .padding(.leading, titleFits ? artSize + 8 : 0)
                .padding(.trailing, showsMeter ? 30 + 9 : 0)
                .padding(.bottom, 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var utilitiesSection: some View {
        HStack(spacing: tiny ? 0 : 6) {
            IconButton(
                "lyrics",
                label: tr("Lyrics"),
                size: buttonSize,
                iconSize: tiny ? 18 : 20,
                toggled: ui.sidePanel == "lyrics"
            ) {
                ui.toggleSidePanel("lyrics", settings: app.settings)
            }

            IconButton(
                "queue_music",
                label: tr("Queue"),
                size: buttonSize,
                iconSize: tiny ? 18 : 20,
                toggled: ui.sidePanel == "queue"
            ) {
                ui.toggleSidePanel("queue", settings: app.settings)
            }

            if !tiny && (!compact || app.player.sleepTimer.running || ui.sidePanel == "sleep") {
                IconButton(
                    "bedtime",
                    label: tr("Sleep Timer"),
                    size: buttonSize,
                    iconSize: 20,
                    toggled: app.player.sleepTimer.running || ui.sidePanel == "sleep"
                ) {
                    ui.toggleSidePanel("sleep", settings: app.settings)
                }
            }

            if !narrow {
                IconButton(
                    "tune",
                    label: tr("Sound"),
                    size: buttonSize,
                    iconSize: 20,
                    toggled: ui.sidePanel == "sound"
                ) {
                    ui.toggleSidePanel("sound", settings: app.settings)
                }
            }

            VolumeControl()
        }
        .zIndex(3)
    }
}

/// Sweeping gleam line under the song title while loading (shaders/gleam.frag).
private struct LoadingTitleGleam: View {
    @Environment(\.stillness) private var still
    var color: Color

    private let halfWidth: Double = 0.22
    private let edge: Double = 0.18
    private let cycleDuration: Double = 1.3

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: still.reduceMotion)) { timeline in
            let t = still.reduceMotion
                ? 0
                : (timeline.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: cycleDuration) / cycleDuration)
            let position = -halfWidth + (1.0 + 2.0 * halfWidth) * t

            Canvas { context, size in
                guard size.width > 0, size.height > 0 else { return }
                let steps = 32
                let stepW = size.width / CGFloat(steps)
                for i in 0 ..< steps {
                    let x = (Double(i) + 0.5) / Double(steps)
                    let offset = (x - position) / halfWidth
                    var band = min(max(1.0 - offset * offset, 0.0), 1.0)
                    band *= band
                    let endL = smoothstep(0.0, edge, x)
                    let endR = smoothstep(0.0, edge, 1.0 - x)
                    let alpha = band * endL * endR
                    if alpha > 0.005 {
                        let rect = CGRect(x: CGFloat(i) * stepW, y: 0, width: stepW + 0.5, height: size.height)
                        context.fill(Path(rect), with: .color(color.opacity(alpha)))
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(max((x - edge0) / max(0.0001, edge1 - edge0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }
}
