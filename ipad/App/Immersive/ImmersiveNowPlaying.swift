// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The immersive player's left side: glowing cover (or ring visualizer), title
/// & artist/album metadata, waveform + seek bar, transport controls around a
/// white PlayButton (qml/immersive/ImmersiveNowPlaying.qml). The volume is the
/// iPad's own, and has no slider here.
struct ImmersiveNowPlaying: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(PlayerStyle.self) private var playerStyle
    @Environment(\.stillness) private var still

    var layout: ImmersiveLayout
    var metadataWidth: CGFloat
    var playingWidth: CGFloat
    var coverInFlight: Bool

    @State private var shownSong: Track? = nil
    @State private var metadataOpacity: Double = 1
    @State private var metadataFadeTask: Task<Void, Never>?
    @State private var popScale: CGFloat = 1
    @State private var popTask: Task<Void, Never>?
    @State private var scrubPosition: Double? = nil
    @State private var artworkCenterInRoot: CGPoint = .zero
    @State private var likeBurstVisible = false
    @State private var likeBurstLiked = true
    @State private var likePulseScale: CGFloat = 1
    @State private var likeBurstTask: Task<Void, Never>?

    init(
        layout: ImmersiveLayout,
        metadataWidth: CGFloat = 300,
        playingWidth: CGFloat = 500,
        coverInFlight: Bool = false
    ) {
        self.layout = layout
        self.metadataWidth = metadataWidth
        self.playingWidth = playingWidth
        self.coverInFlight = coverInFlight
    }

    private var showsRing: Bool {
        app.settings.visualizersEnabled && app.settings.immersiveVisualizer && app.settings.circularVisualizer
    }
    private var roundCover: Bool {
        showsRing || ((!app.settings.visualizersEnabled || !app.settings.immersiveVisualizer) && app.settings.roundArtwork)
    }
    private var compactHorizontal: Bool { layout.contentHeight < 460 }
    private var artworkSize: CGFloat {
        if compactHorizontal {
            return CGFloat(min(240, max(0, layout.contentHeight - 16), Double(playingWidth) * 0.36))
        }
        return CGFloat(layout.artworkSize)
    }
    private var innerSize: CGFloat {
        showsRing ? artworkSize * CGFloat(SpectrumStyle.innerRadiusRatio) : artworkSize
    }
    private var artworkRadius: CGFloat { max(18, innerSize * 0.055) }
    private var displaySong: Track? { shownSong ?? app.player.current }
    private var durationMs: Double {
        Double(max(app.player.durationMs, app.player.current?.durationMs ?? 0))
    }
    private var displayPositionMs: Double {
        scrubPosition ?? Double(app.player.positionMs)
    }
    private var progressFraction: Double {
        durationMs > 0 ? min(1, max(0, displayPositionMs / durationMs)) : 0
    }
    private var showsWaveform: Bool {
        app.analysis.available && app.player.hasSong && durationMs > 0 && app.settings.waveform
    }
    private var detailsWidth: CGFloat {
        compactHorizontal ? max(0, playingWidth - artworkSize - 24) : playingWidth
    }
    private var progressWidth: CGFloat {
        min(detailsWidth, compactHorizontal ? detailsWidth : max(320, artworkSize + 80))
    }

    var body: some View {
        Group {
            if compactHorizontal {
                HStack(alignment: .center, spacing: 24) {
                    artworkBlock
                    detailsBlock
                }
            } else {
                VStack(alignment: .center, spacing: CGFloat(layout.contentSpacing)) {
                    artworkBlock
                    detailsBlock
                }
            }
        }
        .frame(width: playingWidth)
        .onAppear {
            shownSong = app.player.current
        }
        .onChange(of: app.player.current) { oldSong, newSong in
            if oldSong?.id == newSong?.id {
                shownSong = newSong
            } else {
                handleSongChanged()
            }
        }
        .onDisappear {
            metadataFadeTask?.cancel()
            popTask?.cancel()
            likeBurstTask?.cancel()
            likeBurstTask = nil
            likeBurstVisible = false
            likePulseScale = 1
        }
    }

    private var canLikeCurrentSong: Bool {
        guard app.library.signedIn,
              let song = app.player.current,
              song.isYouTubeMusic,
              song.videoID != nil
        else { return false }
        return true
    }

    private func handleArtworkDoubleTap() {
        guard !coverInFlight,
              !TouchTracker.shared.consumed,
              canLikeCurrentSong,
              let song = app.player.current
        else { return }
        let willLike = !app.library.isLiked(song)
        app.library.toggleLiked(song)
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
        if willLike, !still.performance, artworkCenterInRoot != .zero {
            ui.burst("hearts", at: artworkCenterInRoot)
        }
        showTransientLikeFeedback(liked: willLike)
    }

    private func showTransientLikeFeedback(liked: Bool) {
        likeBurstTask?.cancel()
        likeBurstLiked = liked
        if still.performance {
            likeBurstVisible = true
            likePulseScale = 1
            likeBurstTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                likeBurstVisible = false
            }
            return
        }
        if !still.reduceMotion {
            withAnimation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.11)) {
                likePulseScale = 0.96
            }
        }
        withAnimation(still.reduceMotion ? .easeOut(duration: 0.14) : Motion.expressiveFastSpatial(0.28)) {
            likeBurstVisible = true
        }
        likeBurstTask = Task { @MainActor in
            if !still.reduceMotion {
                try? await Task.sleep(for: .milliseconds(110))
                guard !Task.isCancelled else { return }
                withAnimation(Motion.expressiveDefaultSpatial(0.36)) {
                    likePulseScale = 1
                }
            }
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                likeBurstVisible = false
            }
        }
    }

    private func handleSongChanged() {
        let nextSong = app.player.current
        metadataFadeTask?.cancel()
        popTask?.cancel()
        likeBurstTask?.cancel()
        likeBurstTask = nil
        likeBurstVisible = false
        likePulseScale = 1
        if app.player.crossfadeMs > 0 && !still.reduceMotion {
            let half = Double(app.player.crossfadeMs) / 2000.0
            withAnimation(.easeIn(duration: half)) {
                metadataOpacity = 0
            }
            metadataFadeTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(app.player.crossfadeMs / 2))
                guard !Task.isCancelled else { return }
                shownSong = nextSong
                withAnimation(.easeOut(duration: half)) {
                    metadataOpacity = 1
                }
            }
        } else {
            metadataOpacity = 1
            shownSong = nextSong
            if !still.performance && app.player.crossfadeMs == 0 {
                popScale = 0.9
                popTask = Task { @MainActor in
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    withAnimation(Motion.outBack(0.64, overshoot: 2.0)) {
                        popScale = 1
                    }
                }
            }
        }
    }

    private var artworkBlock: some View {
        ZStack {
            ArtworkGlow(
                source: nil,
                intensity: 0.42,
                glowRadius: 44,
                cornerRadius: artworkRadius,
                circular: roundCover,
                primary: playerStyle.primary,
                secondary: playerStyle.secondary
            )
            .frame(width: innerSize, height: innerSize)

            if showsRing {
                let showsSquiggle = roundCover && !still.noShapes && innerSize >= 40
                let squiggleThickness = max(2, innerSize * 0.02)
                let squiggleAmplitude = max(1.4, squiggleThickness * 0.7)
                let squiggleMiddle = innerSize / 2 - squiggleAmplitude - squiggleThickness / 2 - 0.75
                let squiggleWaves = showsSquiggle
                    ? Int(max(8.0, (2 * .pi * Double(squiggleMiddle) / Double(8 * squiggleThickness)).rounded()))
                    : 0
                SpectrumView(
                    kind: .ring,
                    wave: app.settings.visualizerShape == .wave,
                    sensitivity: app.settings.visualizerSensitivity,
                    active: app.player.playing && showsRing,
                    cutWaves: squiggleWaves,
                    cutRadius: showsSquiggle ? squiggleMiddle : 0,
                    cutAmplitude: showsSquiggle ? squiggleAmplitude : 0,
                    cutFollowsPlayback: showsSquiggle
                )
                .frame(width: artworkSize, height: artworkSize)
            }

            ArtworkImage(
                app.player.current?.artworkURL,
                radius: artworkRadius,
                circular: roundCover,
                fallbackKey: app.player.current?.id ?? "",
                squiggle: true,
                squiggleTurning: app.player.playing,
                squiggleColor: playerStyle.primary,
                squiggleFollowsPlayback: true,
                crossfade: true
            )
            .frame(width: innerSize, height: innerSize)
            .opacity(coverInFlight ? 0 : 1)
            .overlay {
                if likeBurstVisible {
                    ZStack {
                        Circle()
                            .fill(Color.black.opacity(0.42))
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
                            )
                        Symbol(
                            "thumb_up",
                            size: min(34, innerSize * 0.14),
                            fill: likeBurstLiked ? 1 : 0,
                            color: .white
                        )
                    }
                    .frame(width: min(68, innerSize * 0.26), height: min(68, innerSize * 0.26))
                    .transition(
                        still.reduceMotion || still.performance
                            ? .opacity
                            : .scale(scale: 0.65).combined(with: .opacity)
                    )
                    .allowsHitTesting(false)
                }
            }
            .background(
                GeometryReader { geo in
                    let rect = geo.frame(in: UiState.space)
                    let center = CGPoint(x: rect.midX, y: rect.midY)
                    Color.clear
                        .onAppear { artworkCenterInRoot = center }
                        .onChange(of: center) { _, next in artworkCenterInRoot = next }
                }
            )
        }
        .frame(width: artworkSize, height: artworkSize)
        .contentShape(Rectangle())
        .scaleEffect(popScale * likePulseScale)
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                handleArtworkDoubleTap()
            }
        )
        .songSwipe(travel: artworkSize)
        .background(
            Color.clear
                .frame(width: innerSize, height: innerSize)
                .playerCoverSpot(.artwork, radius: roundCover ? innerSize / 2 : artworkRadius)
        )
    }

    private var detailsBlock: some View {
        VStack(spacing: compactHorizontal ? 8 : CGFloat(layout.contentSpacing)) {
            metadataBlock
            progressBlock
            transportBlock
        }
        .frame(width: detailsWidth)
    }

    private var metadataBlock: some View {
        let maxMetaW = min(metadataWidth, detailsWidth)
        return VStack(spacing: compactHorizontal ? 2 : 5) {
            songTitle(width: maxMetaW)
                .frame(width: maxMetaW, height: compactHorizontal ? 52 : CGFloat(layout.titleHeight))

            artistRow(maxWidth: maxMetaW)

            if let album = displaySong?.album, !album.isEmpty {
                ScrollingText(
                    text: album,
                    color: Color.white.opacity(0.4),
                    size: Appearance.fontSize.smallie,
                    alignment: .center,
                    animateChange: metadataOpacity == 1
                )
                .frame(width: maxMetaW)
            }
        }
        .opacity(metadataOpacity)
        .shadow(
            color: still.performance ? .clear : playerStyle.primary.opacity(0.12),
            radius: 9,
            x: 0,
            y: 0
        )
    }

    /// The title has the height of two lines (`titleHeight`): one that is longer
    /// than a line takes both, and only one longer than that scrolls.
    @ViewBuilder
    private func songTitle(width: CGFloat) -> some View {
        let title = displaySong?.title ?? ""
        let size = compactHorizontal ? 24 : CGFloat(layout.titleFontSize)
        let line = StyledFontFactory.width(of: title, size: size, weight: .bold, rounded: true)
        if line > width, line * 0.8 < width * 1.8 {
            StyledText(title, size: size, weight: .bold, color: .white, lines: 2, rounded: true,
                       animateChange: metadataOpacity == 1)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.7)
        } else {
            ScrollingText(
                text: title,
                color: .white,
                size: size,
                weight: .bold,
                alignment: .center,
                rounded: true,
                animateChange: metadataOpacity == 1
            )
        }
    }

    private func artistRow(maxWidth: CGFloat) -> some View {
        let activeSong = app.player.hasSong ? displaySong : nil
        let navigableArtists = activeSong?.navigableArtists ?? []
        let hasMultipleArtists = navigableArtists.count > 1
        let showMore = app.player.current != nil
        let buttonsWidth: CGFloat = showMore ? 28 : 0
        let sideMargin: CGFloat = buttonsWidth > 0 ? buttonsWidth + 4 : 0
        let maxTextWidth = max(40, maxWidth - (buttonsWidth + 6) * 2)

        return HStack(spacing: 0) {
            if sideMargin > 0 {
                Color.clear
                    .frame(width: sideMargin, height: 1)
            }

            ArtistLinkButton(track: activeSong) { hovered, pressed in
                let artistLit = hovered || pressed
                HStack(spacing: 2) {
                    ScrollingText(
                        text: displaySong?.artist ?? "",
                        color: artistLit ? Color.white.opacity(0.92) : Color.white.opacity(0.64),
                        size: Appearance.fontSize.larger,
                        weight: .medium,
                        alignment: .center,
                        animateChange: metadataOpacity == 1,
                        shrinkToFit: true
                    )
                    if hasMultipleArtists {
                        Symbol(
                            "expand_more",
                            size: 16,
                            color: artistLit ? Color.white.opacity(0.88) : Color.white.opacity(0.54)
                        )
                    }
                }
                .frame(maxWidth: maxTextWidth)
                .animation(still.performance ? nil : Motion.fast, value: artistLit)
            }

            if let current = app.player.current {
                MenuButton(
                    "more_horiz",
                    label: tr("More"),
                    size: 28,
                    iconSize: 20,
                    color: Color.white.opacity(0.62),
                    hoverBackground: Color.white.opacity(0.1)
                ) {
                    SongMenus.entries(
                        for: current,
                        allowsPlaylistRemoval: false,
                        queueEntryID: nil,
                        ui: ui,
                        app: app
                    )
                }
                .padding(.leading, 4)
            }
        }
        .frame(width: maxWidth, height: 28)
    }

    private var progressBlock: some View {
        VStack(spacing: 0) {
            if showsWaveform {
                GeometryReader { geo in
                    let seekW = max(1, geo.size.width - 42 - 12 - 12 - 48)
                    ZStack(alignment: .leading) {
                        WaveformView(
                            peaks: app.analysis.peaks,
                            bucketMs: app.analysis.bucketMs,
                            durationMs: durationMs,
                            color: Color(playerStyle.progress.remaining)
                        )
                        .frame(width: seekW, height: 32)

                        WaveformView(
                            peaks: app.analysis.peaks,
                            bucketMs: app.analysis.bucketMs,
                            durationMs: durationMs,
                            color: Color(playerStyle.progress.played)
                        )
                        .frame(width: seekW, height: 32)
                        .mask(alignment: .leading) {
                            Rectangle()
                                .frame(width: (seekW * CGFloat(progressFraction)).rounded())
                        }
                    }
                    .frame(width: seekW, height: 32)
                    .overlay {
                        TouchPad { event in
                            switch event {
                            case let .tapped(point), let .ended(point):
                                let fraction = min(max(Double(point.x / seekW), 0), 1)
                                app.player.seek(ms: Int((fraction * durationMs).rounded()))
                            default:
                                break
                            }
                        }
                    }
                    .padding(.top, 4)
                    .padding(.leading, 54)
                }
                .frame(height: 44)
                .transition(.opacity)
            }

            HStack(spacing: 12) {
                timeLabel(Format.playbackTime(displayPositionMs))
                    .frame(width: 42, alignment: .trailing)

                SeekBar(
                    activeColor: Color(playerStyle.progress.played),
                    trackColor: Color(playerStyle.progress.remaining),
                    showsPreview: true,
                    scrubbing: $scrubPosition,
                    followsCrossfade: true
                )
                .frame(height: 18)

                timeLabel("−" + Format.playbackTime(max(durationMs - displayPositionMs, 0)))
                    .frame(width: 48, alignment: .leading)
            }
            .frame(height: 18)
        }
        .frame(width: progressWidth)
        .animation(still.reduceMotion ? nil : Motion.fast, value: showsWaveform)
    }

    private func timeLabel(_ text: String) -> some View {
        StyledText(
            text,
            size: Appearance.fontSize.smallest + 1,
            weight: .medium,
            color: Color.white.opacity(0.78),
            lines: 1,
            tabular: true
        )
        .shadow(color: Color.black.opacity(0.45), radius: 0, x: 0, y: 1)
    }

    private var transportBlock: some View {
        let btnSize: CGFloat = compactHorizontal ? 36 : 40
        let playSize: CGFloat = compactHorizontal ? 52 : 60
        let transportSpacing: CGFloat = compactHorizontal
            ? max(8, min(28, (detailsWidth - 196) / 4))
            : 28
        let repeatMode = app.player.repeatMode

        return HStack(spacing: transportSpacing) {
            ImmersiveToggleButton(
                "shuffle",
                label: tr("Shuffle"),
                toggledShape: "clover4",
                size: btnSize,
                iconSize: 24,
                toggled: app.player.shuffle,
                onSecondaryClick: { app.player.reshuffle() }
            ) {
                app.player.toggleShuffle()
            }
            .disabled(!app.player.hasSong)

            TransportButton(
                "skip_previous",
                label: tr("Previous song"),
                effect: .nudgeLeft,
                size: btnSize,
                iconSize: 30,
                hoverShape: "arrow",
                hoverAngle: -90,
                alwaysFilled: true,
                color: .white
            ) {
                app.player.skipBackward()
            }
            .disabled(!app.player.canSkipBackward)

            PlayButton(
                size: playSize,
                playing: app.player.playing,
                color: .white,
                hoverColor: Color(white: 0.925),
                iconColor: .black,
                iconSize: 32
            ) {
                app.player.togglePlayback()
            }
            .softShadow(
                radius: playSize / 2,
                blur: 15,
                color: playerStyle.primary.opacity(0.34)
            )
            .disabled(!app.player.hasSong)

            TransportButton(
                "skip_next",
                label: tr("Next song"),
                effect: .nudgeRight,
                size: btnSize,
                iconSize: 30,
                hoverShape: "arrow",
                hoverAngle: 90,
                alwaysFilled: true,
                color: .white
            ) {
                app.player.skipForward()
            }
            .disabled(!app.player.canSkipForward)

            ImmersiveToggleButton(
                repeatMode == .one ? "repeat_one" : "repeat",
                label: repeatMode == .one ? tr("Repeat song")
                    : (repeatMode == .all ? tr("Repeat queue") : tr("Repeat off")),
                toggledShape: repeatMode == .one ? "cookie4" : "cookie6",
                size: btnSize,
                iconSize: 24,
                toggled: repeatMode != .off
            ) {
                app.player.cycleRepeatMode()
            }
            .disabled(!app.player.hasSong)
        }
    }
}

/// High-contrast white-based translucent glass toggle button for Shuffle and
/// Repeat over the immersive liquid backdrop so ON states stay unmistakable on
/// green, red, gray, or dark covers.
private struct ImmersiveToggleButton: View {
    @Environment(\.stillness) private var still
    @Environment(\.isEnabled) private var isEnabled

    let symbol: String
    let label: String
    let toggledShape: String
    let size: CGFloat
    let iconSize: CGFloat
    let toggled: Bool
    let onSecondaryClick: (() -> Void)?
    let action: () -> Void

    @State private var hovered = false
    @State private var pressed = false
    @State private var popScale: CGFloat = 1
    @State private var effectTask: Task<Void, Never>?

    init(
        _ symbol: String,
        label: String,
        toggledShape: String,
        size: CGFloat = 40,
        iconSize: CGFloat = 24,
        toggled: Bool = false,
        onSecondaryClick: (() -> Void)? = nil,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.label = label
        self.toggledShape = toggledShape
        self.size = size
        self.iconSize = iconSize
        self.toggled = toggled
        self.onSecondaryClick = onSecondaryClick
        self.action = action
    }

    private var shapeName: String {
        still.noShapes ? "circle" : toggledShape
    }

    private var showsGlassBacking: Bool {
        toggled || ((hovered || pressed) && isEnabled)
    }

    private var glassFill: Color {
        if toggled {
            if pressed { return Color.white.opacity(0.32) }
            return Color.white.opacity(hovered ? 0.28 : 0.22)
        }
        return Color.white.opacity(pressed ? 0.18 : 0.12)
    }

    private var glassBorder: Color {
        toggled ? Color.white.opacity(0.34) : Color.white.opacity(hovered || pressed ? 0.18 : 0)
    }

    var body: some View {
        let shapeSize = (size + 8) * 0.92
        ZStack {
            MaterialShape(shapeName)
                .fill(glassFill)
                .overlay(
                    MaterialShape(shapeName)
                        .stroke(glassBorder, lineWidth: 1)
                )
                .frame(width: shapeSize, height: shapeSize)
                .animation(Motion.animation(Motion.fast, still: still), value: glassFill)
                .animation(Motion.animation(Motion.fast, still: still), value: glassBorder)
                .opacity(showsGlassBacking ? 1 : 0)
                .animation(Motion.animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.140), still: still), value: showsGlassBacking)
                .scaleEffect(showsGlassBacking ? 1 : 0.35)
                .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: showsGlassBacking)
                .scaleEffect(pressed && isEnabled ? 1 - min(0.1, 5 / max(size, 1)) : 1)
                .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: pressed)
                .opacity(isEnabled ? 1 : 0.38)
                .allowsHitTesting(false)

            RippleButton(
                radius: Appearance.rounding.full,
                toggled: toggled,
                background: .clear,
                toggledBackground: .clear,
                ripple: Color.white.opacity(0.24),
                bounce: true,
                hoverBackground: .clear,
                toggledHoverBackground: .clear,
                toggledRipple: Color.white.opacity(0.24),
                rippleEnabled: false,
                onPress: { pressed = $0 },
                onHold: onSecondaryClick.map { held in { held(); return true } }
            ) {
                triggerBounce()
                action()
            } label: {
                Symbol(
                    symbol,
                    size: iconSize,
                    fill: 0,
                    weight: toggled ? 600 : 400,
                    color: toggled ? .white : Color.white.opacity(0.72)
                )
                .frame(width: size, height: size)
                .animation(Motion.animation(Motion.fast, still: still), value: toggled)
            }
        }
        .frame(width: size, height: size)
        .scaleEffect(popScale)
        .onHover { hovered = $0 }
        .onDisappear {
            pressed = false
            effectTask?.cancel()
            effectTask = nil
        }
        .accessibilityLabel(label)
        .help(label)
    }

    private func triggerBounce() {
        guard !still.performance else { return }
        effectTask?.cancel()
        withAnimation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.110)) {
            popScale = 1.15
        }
        effectTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(110))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.expressiveDefaultSpatial(0.400)) {
                popScale = 1
            }
        }
    }
}
