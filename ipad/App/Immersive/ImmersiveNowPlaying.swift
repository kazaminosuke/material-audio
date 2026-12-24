// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The immersive player's left side: glowing cover (or ring visualizer), title
/// & artist/album metadata, waveform + seek bar, transport controls around a
/// white PlayButton, and volume slider (qml/immersive/ImmersiveNowPlaying.qml).
struct ImmersiveNowPlaying: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(PlayerStyle.self) private var playerStyle
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    var layout: ImmersiveLayout
    var metadataWidth: CGFloat
    var playingWidth: CGFloat
    var coverInFlight: Bool
    var controlsOpacity: Double

    @State private var shownSong: Track? = nil
    @State private var metadataOpacity: Double = 1
    @State private var metadataFadeTask: Task<Void, Never>?
    @State private var popScale: CGFloat = 1
    @State private var popTask: Task<Void, Never>?
    @State private var artistHovered = false
    @State private var scrubPosition: Double? = nil

    init(
        layout: ImmersiveLayout,
        metadataWidth: CGFloat = 300,
        playingWidth: CGFloat = 500,
        coverInFlight: Bool = false,
        controlsOpacity: Double = 1
    ) {
        self.layout = layout
        self.metadataWidth = metadataWidth
        self.playingWidth = playingWidth
        self.coverInFlight = coverInFlight
        self.controlsOpacity = controlsOpacity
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
    private var controlsShift: CGFloat {
        compactHorizontal ? 0 : CGFloat(((compactHorizontal ? 52 : 60) + 30 + layout.contentSpacing * 2) / 2)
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
        .offset(y: (1.0 - controlsOpacity) * controlsShift)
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
        }
    }

    private func handleSongChanged() {
        let nextSong = app.player.current
        metadataFadeTask?.cancel()
        popTask?.cancel()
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
        }
        .frame(width: artworkSize, height: artworkSize)
        .scaleEffect(popScale)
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
            volumeBlock
        }
        .frame(width: detailsWidth)
    }

    private var metadataBlock: some View {
        let maxMetaW = min(metadataWidth, detailsWidth)
        return VStack(spacing: compactHorizontal ? 2 : 5) {
            ScrollingText(
                text: displaySong?.title ?? "",
                color: .white,
                size: compactHorizontal ? 24 : CGFloat(layout.titleFontSize),
                weight: .bold,
                alignment: .center,
                rounded: true,
                animateChange: metadataOpacity == 1
            )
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

    private func artistRow(maxWidth: CGFloat) -> some View {
        let canGoArtist = app.player.hasSong
            && !(displaySong?.artist.isEmpty ?? true)
            && !(displaySong?.isLocalFile ?? true)
        let showMore = app.player.current != nil
        let showLike = app.library.signedIn && app.player.hasSong && !(displaySong?.isLocalFile ?? true)
        let buttonsWidth: CGFloat = (showMore ? 28 : 0) + (showLike ? (showMore ? 30 : 28) : 0)
        let sideMargin: CGFloat = buttonsWidth > 0 ? buttonsWidth + 4 : 0
        let maxTextWidth = max(40, maxWidth - (buttonsWidth + 6) * 2)

        return HStack(spacing: 0) {
            if sideMargin > 0 {
                Color.clear
                    .frame(width: sideMargin, height: 1)
            }

            ScrollingText(
                text: displaySong?.artist ?? "",
                color: artistHovered && canGoArtist ? Color.white.opacity(0.88) : Color.white.opacity(0.62),
                size: Appearance.fontSize.larger,
                weight: .medium,
                alignment: .center,
                animateChange: metadataOpacity == 1,
                shrinkToFit: true
            )
            .frame(maxWidth: maxTextWidth)
            .animation(still.performance ? nil : Motion.fast, value: artistHovered)
            .onHover { artistHovered = $0 }
            .onTapGesture {
                if canGoArtist, let song = displaySong {
                    ui.goToArtist(of: song)
                }
            }

            if buttonsWidth > 0 {
                HStack(spacing: 2) {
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
                        .opacity(controlsOpacity)
                        .disabled(controlsOpacity <= 0)
                    }

                    if showLike, let song = displaySong {
                        let liked = app.library.isLiked(song)
                        IconButton(
                            "thumb_up",
                            label: liked ? tr("Remove Like") : tr("Like Song"),
                            size: 28,
                            iconSize: 18,
                            alwaysFilled: liked,
                            color: liked ? colors.primary : Color.white.opacity(0.62),
                            hoverBackground: Color.white.opacity(0.1)
                        ) {
                            app.library.toggleLiked(song)
                        }
                        .opacity(controlsOpacity)
                        .disabled(controlsOpacity <= 0)
                    }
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
                            color: Color.white.opacity(0.22)
                        )
                        .frame(width: seekW, height: 32)

                        WaveformView(
                            peaks: app.analysis.peaks,
                            bucketMs: app.analysis.bucketMs,
                            durationMs: durationMs,
                            color: playerStyle.primary
                        )
                        .frame(width: seekW, height: 32)
                        .mask(alignment: .leading) {
                            Rectangle()
                                .frame(width: (seekW * CGFloat(progressFraction)).rounded())
                        }
                    }
                    .frame(width: seekW, height: 32)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onEnded { value in
                                let fraction = min(max(Double(value.location.x / seekW), 0), 1)
                                app.player.seek(ms: Int((fraction * durationMs).rounded()))
                            }
                    )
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
                    activeColor: playerStyle.primary,
                    trackColor: Color.white.opacity(0.2),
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
            TransportButton(
                "shuffle",
                label: tr("Shuffle"),
                effect: .bounce,
                toggledShape: "clover4",
                size: btnSize,
                iconSize: 24,
                toggled: app.player.shuffle,
                fillsWhenToggled: false,
                color: app.player.shuffle ? colors.primary : .white,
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

            TransportButton(
                repeatMode == .one ? "repeat_one" : "repeat",
                label: repeatMode == .one ? tr("Repeat song")
                    : (repeatMode == .all ? tr("Repeat queue") : tr("Repeat off")),
                effect: .bounce,
                toggledShape: repeatMode == .one ? "cookie4" : "cookie6",
                size: btnSize,
                iconSize: 24,
                toggled: repeatMode != .off,
                fillsWhenToggled: false,
                color: repeatMode != .off ? colors.primary : .white
            ) {
                app.player.cycleRepeatMode()
            }
            .disabled(!app.player.hasSong)
        }
        .opacity(controlsOpacity)
        .disabled(controlsOpacity <= 0)
    }

    private var volumeBlock: some View {
        let sliderWidth = max(0, min(max(0, progressWidth - 40), 300) - 30)
        let vol = app.player.volume
        let volSymbol = vol <= 0.01 ? "volume_off" : (vol <= 0.5 ? "volume_down" : "volume_up")

        return HStack(spacing: 10) {
            IconButton(
                volSymbol,
                label: vol <= 0.01 ? tr("Unmute") : tr("Mute"),
                size: 30,
                iconSize: 20,
                color: Color.white.opacity(0.78),
                hoverBackground: Color.white.opacity(0.1)
            ) {
                app.player.toggleMute()
            }

            StyledSlider(
                value: vol,
                in: 0 ... 1,
                step: 0,
                trackThickness: 8,
                activeColor: .white,
                inactiveColor: Color.white.opacity(0.2),
                handleLength: 20,
                stopIndicator: false,
                showsValueTip: true,
                valueText: { "\(Int(($0 * 100).rounded()))%" },
                label: tr("Volume")
            ) { next in
                app.player.setVolume(next)
            }
            .frame(width: sliderWidth)
            .disabled(app.player.sleepTimer.managesVolume)
        }
        .offset(x: -15)
        .opacity(controlsOpacity)
        .disabled(controlsOpacity <= 0)
    }
}
