// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The floating player bar: transport, and what is playing with its seek line
/// and compact meter (qml/player/PlayerBar.qml). The PC's buttons for the
/// lyrics, queue, sleep timer and sound are in the top bar's menu and in the
/// immersive player here, so that the song's name has their room. A swipe up
/// opens that player, one to the side changes the song.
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
    @State private var artPressed = false
    @State private var infoHovered = false
    @State private var infoPressed = false
    @State private var popScale: CGFloat = 1
    @State private var popTask: Task<Void, Never>?
    @State private var coverFrame: CGRect = .zero
    /// up from its place while a finger pulls it towards the immersive player
    @State private var lift: CGFloat = 0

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

    private var controlsOnRight: Bool {
        app.settings.playerBarControlsSide == .right
    }

    private func settle() {
        withAnimation(Motion.animation(Motion.expressiveFastSpatial(0.35), still: still)) { lift = 0 }
    }

    private func openImmersive(tactile: Bool = false) {
        guard app.player.hasSong else { return }
        #if canImport(UIKit)
        if tactile {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        #endif
        if let onImmersiveRequested {
            onImmersiveRequested()
        } else {
            ui.openImmersive(from: coverFrame.isEmpty ? nil : coverFrame, settings: app.settings)
        }
    }

    var body: some View {
        HStack(spacing: innerGap) {
            if controlsOnRight {
                nowPlayingSection
                    .padding(.leading, compact ? 12 : 16)

                transportSection
                    .padding(.trailing, compact ? 8 : 12)
            } else {
                transportSection
                    .padding(.leading, compact ? 8 : 12)

                nowPlayingSection
                    .padding(.trailing, compact ? 12 : 16)
            }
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
        .offeredWidth { barWidth = $0 }
        .contentShape(Rectangle())
        .offset(y: lift)
        .onSwipe(to: .top, enabled: { app.player.hasSong && !ui.immersiveOpen && ui.dialog == nil && ui.menu == nil }) { event in
            switch event {
            case let .moved(by):
                // it gives less the further it is pulled
                let up = max(0, -by.height)
                lift = -28 * (1 - 1 / (1 + up / 60))
            case let .ended(_, flung):
                if -flung.height > 50 { openImmersive() }
                settle()
            case .cancelled:
                settle()
            }
        }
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

    private var coverScale: CGFloat {
        let interactive = app.player.hasSong
        if artPressed && interactive {
            return artHovered ? 1.02 : 0.90
        }
        if infoPressed && interactive && !progressExpanded {
            return 0.95
        }
        if artHovered {
            return 1.12
        }
        if infoHovered && interactive && !progressExpanded {
            return 1.05
        }
        return 1.0
    }

    private var cover: some View {
        let artActive = (artHovered || artPressed) && app.player.hasSong
        let artDown = artPressed && app.player.hasSong
        return ZStack {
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
                color: Color.black.opacity(artActive ? 0.22 : 0)
            )

            RoundedRectangle(cornerRadius: Appearance.sizes.smallArtworkRadius, style: .circular)
                .fill(Color.black.opacity(artDown ? 0.22 : (artHovered && app.player.hasSong ? 0.25 : 0)))
                .frame(width: artSize, height: artSize)
                .overlay {
                    Symbol("open_in_full", size: 16, weight: 600, color: .white)
                        .opacity(artActive ? 1 : 0)
                        .scaleEffect(artDown ? 0.92 : 1.0)
                }
                .animation(still.performance ? nil : .easeInOut(duration: 0.16), value: artHovered)
                .animation(still.performance ? nil : Motion.fast, value: artPressed)
        }
        .scaleEffect(coverScale * popScale)
        .animation(
            still.performance ? nil : (artHovered ? Motion.outBack(0.22) : .easeOut(duration: 0.34)),
            value: artHovered
        )
        .animation(
            still.performance ? nil : Motion.bounce(reduced: still.reduceMotion),
            value: artPressed
        )
        .animation(
            still.performance ? nil : Motion.bounce(reduced: still.reduceMotion),
            value: infoPressed
        )
        .animation(
            still.performance ? nil : Motion.fast,
            value: infoHovered
        )
        .opacity(externalArtworkFlight ? 0 : 1)
        .contentShape(Rectangle())
    }

    private var nowPlayingSection: some View {
        GeometryReader { geo in
            let titleFits = geo.size.width - artSize - 8 >= 48
            let seekLift: CGFloat = progressExpanded ? -5 : 0
            let infoInteractive = app.player.hasSong && !progressExpanded
            let infoDown = infoPressed && infoInteractive
            let infoHover = infoHovered && infoInteractive

            ZStack(alignment: .leading) {
                // Cover artwork (8pt bottom padding raises the layout frame by 4pt so
                // hit-testing and coverFrame match the rendered artwork exactly)
                Button {
                    TouchTracker.shared.press { openImmersive(tactile: true) }
                } label: {
                    cover
                }
                .buttonStyle(PlainPressStyle(pressed: $artPressed, menu: {
                    [
                        .item(MenuItem(
                            text: tr("Open Immersive Player"),
                            symbol: "open_in_full",
                            enabled: app.player.hasSong,
                            action: { openImmersive() }
                        ))
                    ]
                }))
                .accessibilityLabel(tr("Open Immersive Player"))
                .onHover { artHovered = $0 }
                .background(
                    GeometryReader { artGeo in
                        let resting = artGeo.frame(in: UiState.space).offsetBy(dx: 0, dy: -lift)
                        Color.clear
                            .onChange(of: resting, initial: true) { _, rect in
                                if !rect.isEmpty { coverFrame = rect }
                            }
                    }
                )
                .preference(
                    key: PlayerCoverKey.self,
                    value: coverFrame.isEmpty
                        ? [:]
                        : [.bar: PlayerCoverSpot(frame: coverFrame, radius: Appearance.sizes.smallArtworkRadius)]
                )
                .padding(.bottom, 8)
                .zIndex(2)

                // Song info tap/swipe region (excludes the seek bar below)
                if titleFits {
                    let currentTrack = app.player.hasSong ? app.player.current : nil
                    let navigableArtists = currentTrack?.navigableArtists ?? []
                    let canTapArtist = infoInteractive && !navigableArtists.isEmpty
                    let hasMultipleArtists = navigableArtists.count > 1

                    ZStack(alignment: .leading) {
                        Button {
                            TouchTracker.shared.press {
                                guard !progressExpanded else { return }
                                openImmersive(tactile: true)
                            }
                        } label: {
                            Color.clear
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainPressStyle(pressed: $infoPressed, menu: {
                            guard let current = app.player.current else { return [] }
                            return SongMenus.entries(
                                for: current,
                                allowsPlaylistRemoval: false,
                                queueEntryID: nil,
                                ui: ui,
                                app: app
                            )
                        }))
                        .accessibilityLabel(tr("Open Immersive Player"))

                        VStack(alignment: .leading, spacing: 1) {
                            // one that is too long goes by rather than end in dots
                            ScrollingText(
                                text: app.player.hasSong ? (app.player.current?.title ?? "") : tr("Not Playing"),
                                color: colors.onSurface,
                                size: Appearance.fontSize.small,
                                weight: .bold,
                                alignment: .leading,
                                running: !ui.immersiveOpen,
                                rounded: true,
                                animateChange: true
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
                            .allowsHitTesting(false)

                            if canTapArtist {
                                ArtistLinkButton(
                                    track: currentTrack,
                                    enabled: infoInteractive,
                                    pressScale: 0.97
                                ) { hovered, pressed in
                                    let lit = hovered || pressed
                                    HStack(spacing: 2) {
                                        ScrollingText(
                                            text: currentTrack?.artist ?? "",
                                            color: lit ? colors.primary : colors.onSurfaceVariant,
                                            size: Appearance.fontSize.smaller,
                                            alignment: .leading,
                                            running: !ui.immersiveOpen,
                                            shrinkToFit: true
                                        )
                                        if hasMultipleArtists {
                                            Symbol(
                                                "expand_more",
                                                size: 13,
                                                color: lit ? colors.primary : colors.onSurfaceVariant.opacity(0.8)
                                            )
                                        }
                                    }
                                    .animation(still.performance ? nil : Motion.fast, value: lit)
                                }
                            } else {
                                ScrollingText(
                                    text: app.player.hasSong ? (app.player.current?.artist ?? "") : tr("Choose something to play"),
                                    color: colors.onSurfaceVariant,
                                    size: Appearance.fontSize.smaller,
                                    alignment: .leading,
                                    running: !ui.immersiveOpen
                                )
                                .allowsHitTesting(false)
                            }
                        }
                        .padding(.leading, 8)
                        .padding(.trailing, 4)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .songSwipe(travel: 120)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .circular)
                            .fill(
                                infoDown
                                    ? colors.layer1Active
                                    : (infoHover ? colors.layer1Hover.opacity(0.6) : Color.clear)
                            )
                            .animation(still.performance ? nil : Motion.fast, value: infoDown)
                            .animation(still.performance ? nil : Motion.fast, value: infoHover)
                    )
                    .scaleEffect(infoDown ? 0.97 : 1.0, anchor: .leading)
                    .animation(
                        still.performance ? nil : Motion.bounce(reduced: still.reduceMotion),
                        value: infoDown
                    )
                    .onHover { infoHovered = $0 }
                    .blur(radius: progressExpanded ? 20 : 0)
                    .saturation(progressExpanded ? 0.8 : 1.0)
                    .animation(still.performance ? nil : .easeOut(duration: 0.26), value: progressExpanded)
                    .padding(.leading, artSize)
                    .padding(.trailing, showsMeter ? 30 + 9 : 0)
                    .padding(.top, tiny ? 1 : 4)
                    .padding(.bottom, tiny ? 18 : 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .clipped()
                }

                // Compact 6-bar spectrum meter
                if showsMeter {
                    CompactMeter(active: app.player.playing && !ui.immersiveOpen)
                        .frame(width: 30, height: 34)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .allowsHitTesting(false)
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
