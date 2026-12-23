// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The full-screen immersive player: cover-seeded liquid backdrop, now-playing
/// art & controls, split/solo lyrics, queue, sleep timer or sound panel, and
/// bottom mirrored spectrum (qml/immersive/ImmersivePlayer.qml).
struct ImmersivePlayer: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(PlayerStyle.self) private var playerStyle
    @Environment(\.stillness) private var still
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var externalArtworkFlight: Bool
    var onClose: (() -> Void)?

    private let panels = ["", "lyrics", "queue", "sleep", "audio"]

    @State private var panel = ""
    @State private var distractionFree = false
    @State private var controlsHidden = false
    @State private var inactivityTask: Task<Void, Never>?
    @State private var pointerRests = false
    @State private var restTask: Task<Void, Never>?
    @State private var topBarHovered = false
    @State private var lastPointer: CGPoint?
    /// the cover on its way between the artwork (0) and the strip under a panel (1)
    @State private var coverFlying = false
    @State private var coverProgress: CGFloat = 0
    @State private var coverSpots: [PlayerCoverSpot.Place: PlayerCoverSpot] = [:]
    @State private var coverTask: Task<Void, Never>?
    @State private var narrow = false

    init(externalArtworkFlight: Bool = false, onClose: (() -> Void)? = nil) {
        self.externalArtworkFlight = externalArtworkFlight
        self.onClose = onClose
    }

    private var lyricsAvailable: Bool {
        app.lyrics.loading || (app.lyrics.has && !app.lyrics.lines.isEmpty)
    }
    private var showsSpectrumSetting: Bool {
        app.settings.visualizersEnabled && app.settings.immersiveVisualizer && !app.settings.circularVisualizer
    }
    private var panelRetainedInDistractionFree: Bool {
        panel == "lyrics" || panel == "queue"
    }
    private var controlsOpacity: Double {
        distractionFree && controlsHidden ? 0 : 1
    }
    /// The controls at the top leave a song being followed to itself once
    /// nothing was touched for a while; a tap brings them back.
    private var topBarShown: Bool {
        distractionFree || !pointerRests || !app.player.playing || topBarHovered || voiceOver
    }
    private var panelDistractionFreeOpacity: Double {
        panelRetainedInDistractionFree ? 1 : controlsOpacity
    }
    private var usesPanelLayout: Bool { !panel.isEmpty }
    private var effectiveUsesPanelLayout: Bool {
        distractionFree && controlsHidden ? panelRetainedInDistractionFree : usesPanelLayout
    }

    private func closeImmersive() {
        distractionFree = false
        controlsHidden = false
        inactivityTask?.cancel()
        if let onClose {
            onClose()
        } else {
            ui.immersiveOpen = false
        }
    }

    private func resolvedPanel(_ preference: String) -> String {
        let normalized = preference == "sound" ? "audio" : preference
        if normalized == "artwork" || !panels.contains(normalized) {
            return ""
        }
        if normalized == "lyrics" && !lyricsAvailable {
            return ""
        }
        return normalized
    }

    private var coverInFlight: Bool { externalArtworkFlight || coverFlying }

    private func landCover() {
        coverTask?.cancel()
        coverTask = nil
        coverFlying = false
    }

    /// Without room for both, the cover flies between the artwork and the strip.
    private func flyCover(toStrip: Bool) {
        coverTask?.cancel()
        if !coverFlying { coverProgress = toStrip ? 0 : 1 }
        coverFlying = true
        coverTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.expressiveDefaultSpatial(0.44)) {
                coverProgress = toStrip ? 1 : 0
            }
            try? await Task.sleep(for: .milliseconds(440))
            guard !Task.isCancelled else { return }
            coverFlying = false
        }
    }

    private func swapPanel(_ next: String, remembers: Bool) {
        if narrow, !externalArtworkFlight, !controlsHidden, panel.isEmpty != next.isEmpty,
           app.player.hasSong, !still.reduceMotion, !still.performance {
            flyCover(toStrip: !next.isEmpty)
        }
        if remembers {
            app.settings.immersivePlayerPanel = next.isEmpty ? "artwork" : next
        }
        let anim: Animation? = still.performance ? nil : Motion.expressiveDefaultSpatial(0.5)
        withAnimation(anim) {
            panel = next
        }
    }

    private func scheduleRest() {
        restTask?.cancel()
        restTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(4000))
            guard !Task.isCancelled else { return }
            pointerRests = true
        }
    }

    private func pointerMoved(to point: CGPoint) {
        guard let last = lastPointer else {
            lastPointer = point
            return
        }
        guard abs(point.x - last.x) > 2 || abs(point.y - last.y) > 2 else { return }
        lastPointer = point
        registerActivity()
    }

    private func registerActivity() {
        if pointerRests { pointerRests = false }
        scheduleRest()
        guard distractionFree else { return }
        withAnimation(still.performance ? nil : .easeOut(duration: 0.2)) {
            controlsHidden = false
        }
        scheduleInactivityHide()
    }

    private func scheduleInactivityHide() {
        inactivityTask?.cancel()
        guard distractionFree else { return }
        inactivityTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(5000))
            guard !Task.isCancelled && distractionFree else { return }
            withAnimation(still.performance ? nil : .easeOut(duration: 0.4)) {
                controlsHidden = true
            }
        }
    }

    private func toggleDistractionFree() {
        distractionFree.toggle()
        if distractionFree {
            controlsHidden = false
            scheduleInactivityHide()
        } else {
            inactivityTask?.cancel()
            withAnimation(still.performance ? nil : .easeOut(duration: 0.2)) {
                controlsHidden = false
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let safeTop = geo.safeAreaInsets.top
            let safeBottom = geo.safeAreaInsets.bottom
            let safeLeading = geo.safeAreaInsets.leading
            let safeTrailing = geo.safeAreaInsets.trailing
            let width = max(1, geo.size.width - safeLeading - safeTrailing)
            let height = max(1, geo.size.height - safeTop - safeBottom)

            let scaleUp = min(max(min(Double(width) / 1440.0, Double(height) / 900.0), 1.0), 1.6)
            let horizontalPadding = max(28.0, min(64.0, Double(width) * 0.05))
            let rowSpace = max(0.0, min(1250.0 * scaleUp, Double(width) - 2.0 * horizontalPadding))
            let gap = max(32.0, min(72.0, Double(width) * 0.055))
            let roomForSplit = rowSpace >= 820
            let sideBySide = effectiveUsesPanelLayout && roomForSplit
            let panelOnly = effectiveUsesPanelLayout && !sideBySide

            let layout = ImmersiveLayout(
                windowWidth: Double(width),
                windowHeight: Double(height),
                showsSpectrum: showsSpectrumSetting && !(panelOnly && Double(height) < 600),
                showsPanel: sideBySide,
                circular: app.settings.visualizersEnabled && app.settings.immersiveVisualizer && app.settings.circularVisualizer
            )

            let metadataWidth = CGFloat(max(300.0, min(400.0 * scaleUp, Double(width) * 0.32)))
            let splitPanelWidth = max(0.0, min(540.0 * scaleUp, (rowSpace - gap) / 2.0))
            let splitPlayingWidth = max(0.0, min(500.0 * scaleUp, rowSpace - gap - splitPanelWidth))
            let panelWidth = CGFloat(roomForSplit ? splitPanelWidth : rowSpace)
            let soloPlayingWidth = min(620.0 * scaleUp, rowSpace)
            let nowPlayingWidth = CGFloat(sideBySide ? splitPlayingWidth : soloPlayingWidth)
            let miniSpace: Double = panelOnly ? 92 : 0
            let panelHeight = CGFloat(max(0.0, min(620.0 * scaleUp, layout.contentHeight - miniSpace)))
            let panelSlide = CGFloat(min(140.0, Double(panelWidth) * 0.3))
            let spectrumWidth = max(0, width - 84)
            let topBarHeight = CGFloat(ImmersiveLayout.topBarHeight)
            let standalonePanelWithoutSong = !app.player.hasSong && (panel == "sleep" || panel == "audio")

            ZStack {
                LiquidBackdrop(shown: true)
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    restingTopBar(height: topBarHeight)
                        .opacity(controlsOpacity)
                        .allowsHitTesting(controlsOpacity > 0 && topBarShown)

                    ZStack {
                        if standalonePanelWithoutSong {
                            panelView(width: panelWidth, roomForSplit: roomForSplit)
                                .id(panel)
                                .transition(.opacity)
                                .frame(width: panelWidth, height: panelHeight)
                                .opacity(panelDistractionFreeOpacity)
                        } else if !app.player.hasSong {
                            EmptyState(
                                symbol: "music_note",
                                title: tr("Nothing Playing"),
                                description: tr("Choose a song to open the immersive player.")
                            )
                        } else if panelOnly {
                            // the mini player stands at the bottom, the panel in the
                            // middle of what is left above it
                            VStack(spacing: 0) {
                                Spacer(minLength: 0)

                                panelView(width: panelWidth, roomForSplit: false)
                                    .id(panel)
                                    .transition(.opacity)
                                    .frame(width: panelWidth, height: panelHeight)
                                    .opacity(panelDistractionFreeOpacity)

                                Spacer(minLength: 0)

                                ImmersiveMiniPlayer(
                                    coverInFlight: coverInFlight,
                                    onArtworkRequested: { swapPanel("", remembers: true) }
                                )
                                .frame(width: CGFloat(min(rowSpace, 680)))
                                .opacity(controlsOpacity)
                                .disabled(controlsOpacity <= 0)
                                .padding(.top, 12)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            HStack(spacing: sideBySide ? CGFloat(gap) : 0) {
                                ImmersiveNowPlaying(
                                    layout: layout,
                                    metadataWidth: min(metadataWidth, nowPlayingWidth),
                                    playingWidth: nowPlayingWidth,
                                    coverInFlight: coverInFlight,
                                    controlsOpacity: controlsOpacity
                                )

                                if sideBySide {
                                    panelView(width: panelWidth, roomForSplit: true)
                                        .id(panel)
                                        .transition(.opacity)
                                        .frame(width: panelWidth, height: panelHeight)
                                        .opacity(panelDistractionFreeOpacity)
                                        .transition(
                                            still.performance
                                                ? .identity
                                                : .asymmetric(
                                                    insertion: .offset(x: panelSlide).combined(with: .opacity.animation(.easeOut(duration: 0.32))),
                                                    removal: .offset(x: panelSlide).combined(with: .opacity.animation(.easeOut(duration: 0.26)))
                                                )
                                        )
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(height: CGFloat(layout.contentHeight))

                    if layout.showsSpectrum {
                        SpectrumView(
                            kind: .immersive,
                            wave: app.settings.visualizerShape == .wave,
                            continuous: app.settings.continuousVisualizer,
                            sensitivity: app.settings.visualizerSensitivity,
                            active: app.player.playing && layout.showsSpectrum
                        )
                        .frame(width: spectrumWidth, height: CGFloat(layout.spectrumHeight))
                        .padding(.top, CGFloat(layout.spectrumSpacing))
                        .opacity(usesPanelLayout ? 0.74 : 1.0)
                        .animation(still.performance ? nil : .easeOut(duration: 0.24), value: usesPanelLayout)
                        .transition(.opacity.animation(still.performance ? nil : .easeOut(duration: 0.24)))
                    }

                    Spacer(minLength: CGFloat(ImmersiveLayout.bottomPadding))
                }
                .padding(.top, safeTop)
                .padding(.bottom, safeBottom)
                .padding(.leading, safeLeading)
                .padding(.trailing, safeTrailing)
            }
            .overlay {
                if coverFlying, let artwork = coverSpots[.artwork], let strip = coverSpots[.strip] {
                    PlayerCoverFlight(from: artwork, to: strip, progress: coverProgress)
                }
            }
            .onPreferenceChange(PlayerCoverKey.self) { spots in
                // the one that has just gone is still where the cover comes from
                coverSpots.merge(spots) { _, new in new }
            }
            .onChange(of: roomForSplit, initial: true) { _, room in
                narrow = !room
                if room { landCover() }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(
                TapGesture().onEnded { registerActivity() }
            )
            .onContinuousHover { phase in
                if case let .active(point) = phase { pointerMoved(to: point) }
            }
        }
        .ignoresSafeArea()
        .environment(\.scheme, playerStyle.darkScheme)
        .focusable()
        .focusEffectDisabled()
        .onAppear {
            panel = resolvedPanel(app.settings.immersivePlayerPanel)
            scheduleRest()
        }
        .onChange(of: lyricsAvailable) { _, available in
            if !available && panel == "lyrics" {
                swapPanel("", remembers: false)
            } else if available && panel.isEmpty && app.settings.immersivePlayerPanel == "lyrics" {
                swapPanel("lyrics", remembers: false)
            }
        }
        .onChange(of: app.settings.immersivePlayerPanel) { _, pref in
            let next = resolvedPanel(pref)
            if next != panel {
                swapPanel(next, remembers: false)
            }
        }
        .onChange(of: externalArtworkFlight) { _, flying in
            if flying { landCover() }
        }
        .onChange(of: app.player.current?.id) { _, _ in landCover() }
        .onDisappear {
            landCover()
            inactivityTask?.cancel()
            inactivityTask = nil
            restTask?.cancel()
            restTask = nil
        }
        .onKeyPress(.space) {
            registerActivity()
            app.player.togglePlayback()
            return .handled
        }
        .onKeyPress(.escape) {
            if distractionFree {
                toggleDistractionFree()
            } else {
                closeImmersive()
            }
            return .handled
        }
        .onKeyPress(.leftArrow) {
            registerActivity()
            app.player.seekBy(ms: -10000)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            registerActivity()
            app.player.seekBy(ms: 10000)
            return .handled
        }
        .onKeyPress(.upArrow) {
            registerActivity()
            app.player.setVolume(min(app.player.volume + 0.05, 1))
            return .handled
        }
        .onKeyPress(.downArrow) {
            registerActivity()
            app.player.setVolume(max(app.player.volume - 0.05, 0))
            return .handled
        }
    }

    private var topBarFade: Animation? {
        guard !still.performance else { return nil }
        let seconds: Double = topBarShown ? 0.16 : 0.5
        return .easeOut(duration: seconds)
    }

    private func restingTopBar(height: CGFloat) -> some View {
        topBar
            .padding(.top, 18)
            .frame(height: height, alignment: .top)
            .contentShape(Rectangle())
            .onHover { topBarHovered = $0 }
            .opacity(topBarShown ? 1 : 0)
            .animation(topBarFade, value: topBarShown)
    }

    private var topBar: some View {
        HStack(alignment: .top, spacing: 8) {
            IconButton(
                "keyboard_arrow_down",
                label: tr("Close Immersive Player"),
                size: 34,
                iconSize: 22,
                color: .white,
                background: Color.white.opacity(0.12),
                border: Color.white.opacity(0.14),
                hoverBackground: Color.white.opacity(0.2),
                rippleColor: Color.white.opacity(0.24)
            ) {
                closeImmersive()
            }

            IconButton(
                distractionFree ? "fullscreen_exit" : "fullscreen",
                label: distractionFree ? tr("Exit Fullscreen") : tr("Fullscreen"),
                size: 34,
                iconSize: 18,
                color: .white,
                background: Color.white.opacity(distractionFree ? 0.24 : 0.12),
                border: Color.white.opacity(0.14),
                hoverBackground: Color.white.opacity(0.2),
                rippleColor: Color.white.opacity(0.24)
            ) {
                toggleDistractionFree()
            }

            Spacer(minLength: 12)

            SegmentedControl(
                [
                    Segment(symbol: "image", label: tr("Artwork")),
                    Segment(symbol: "lyrics", label: tr("Lyrics"), enabled: lyricsAvailable),
                    Segment(symbol: "queue_music", label: tr("Queue")),
                    Segment(symbol: "bedtime", label: tr("Sleep Timer")),
                    Segment(symbol: "tune", label: tr("Sound"))
                ],
                current: panels.firstIndex(of: panel) ?? 0,
                trackColor: Color.white.opacity(0.12),
                indicatorColor: Color.white.opacity(0.92),
                contentColor: Color.white.opacity(0.86),
                selectedContentColor: Color(red: 0x14 / 255.0, green: 0x14 / 255.0, blue: 0x14 / 255.0),
                segmentHeight: 30,
                horizontalPadding: 12,
                iconSize: 19
            ) { index in
                registerActivity()
                let next = panels[index]
                if next != "lyrics" || lyricsAvailable {
                    swapPanel(next, remembers: true)
                }
            }
            .overlay(alignment: .top) {
                if app.lyrics.loading {
                    LoadingSpinner(
                        size: 12,
                        color: .white,
                        trackColor: Color.white.opacity(0.16)
                    )
                    .offset(y: -14)
                    .allowsHitTesting(false)
                }
            }
        }
        .padding(.horizontal, 24)
    }

    @ViewBuilder
    private func panelView(width: CGFloat, roomForSplit: Bool) -> some View {
        switch panel {
        case "lyrics":
            let textScale = max(0.85, min(1.5, Double(width) / 540.0, roomForSplit ? 1.5 : 1.1))
            ImmersiveLyrics(textScale: textScale)
        case "queue":
            ImmersiveQueue()
        case "sleep":
            FadingFlickable {
                SleepTimerPanel()
                    .padding(.top, 4)
                    .padding(.bottom, 20)
            }
        case "audio":
            FadingFlickable {
                SoundPanel(immersive: true)
                    .padding(.top, 12)
                    .padding(.bottom, 12)
            }
        default:
            EmptyView()
        }
    }
}
