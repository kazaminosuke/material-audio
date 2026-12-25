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

    var externalArtworkFlight: Bool
    /// What the window's safe area leaves out: this view fills all of it, and
    /// would find none itself.
    var insets: EdgeInsets
    var onClose: (() -> Void)?

    private let panels = ["", "lyrics", "queue", "sleep", "audio"]

    @State private var panel = ""
    /// the cover on its way between the artwork (0) and the strip under a panel (1)
    @State private var coverFlying = false
    @State private var coverProgress: CGFloat = 0
    @State private var coverSpots: [PlayerCoverSpot.Place: PlayerCoverSpot] = [:]
    @State private var coverTask: Task<Void, Never>?
    @State private var narrow = false

    init(externalArtworkFlight: Bool = false, insets: EdgeInsets = EdgeInsets(), onClose: (() -> Void)? = nil) {
        self.externalArtworkFlight = externalArtworkFlight
        self.insets = insets
        self.onClose = onClose
    }

    private var lyricsAvailable: Bool {
        app.lyrics.loading || (app.lyrics.has && !app.lyrics.lines.isEmpty)
    }
    private var showsSpectrumSetting: Bool {
        app.settings.visualizersEnabled && app.settings.immersiveVisualizer && !app.settings.circularVisualizer
    }
    private var usesPanelLayout: Bool { !panel.isEmpty }
    private func closeImmersive() {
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
        if narrow, !externalArtworkFlight, panel.isEmpty != next.isEmpty,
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

    var body: some View {
        GeometryReader { geo in
            // the bar and the spectrum have some room of their own, and a keyboard
            // moves nothing here
            let safeTop = max(0, insets.top - 10)
            let safeBottom = min(24, max(0, insets.bottom - 10))
            let safeLeading = insets.leading
            let safeTrailing = insets.trailing
            let width = max(1, geo.size.width - safeLeading - safeTrailing)
            let height = max(1, geo.size.height - safeTop - safeBottom)

            let scaleUp = min(max(min(Double(width) / 1440.0, Double(height) / 900.0), 1.0), 1.6)
            let horizontalPadding = max(28.0, min(64.0, Double(width) * 0.05))
            let rowSpace = max(0.0, min(1250.0 * scaleUp, Double(width) - 2.0 * horizontalPadding))
            let gap = max(32.0, min(72.0, Double(width) * 0.055))
            let roomForSplit = rowSpace >= 820
            let sideBySide = usesPanelLayout && roomForSplit
            let panelOnly = usesPanelLayout && !sideBySide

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
                    topBar
                        .padding(.top, 18)
                        .frame(height: topBarHeight, alignment: .top)

                    ZStack {
                        if standalonePanelWithoutSong {
                            panelView(width: panelWidth, roomForSplit: roomForSplit)
                                .id(panel)
                                .transition(.opacity)
                                .frame(width: panelWidth, height: panelHeight)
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

                                Spacer(minLength: 0)

                                ImmersiveMiniPlayer(
                                    coverInFlight: coverInFlight,
                                    onArtworkRequested: { swapPanel("", remembers: true) }
                                )
                                .frame(width: CGFloat(min(rowSpace, 680)))
                                .padding(.top, 12)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            HStack(spacing: sideBySide ? CGFloat(gap) : 0) {
                                ImmersiveNowPlaying(
                                    layout: layout,
                                    metadataWidth: min(metadataWidth, nowPlayingWidth),
                                    playingWidth: nowPlayingWidth,
                                    coverInFlight: coverInFlight
                                )

                                if sideBySide {
                                    panelView(width: panelWidth, roomForSplit: true)
                                        .id(panel)
                                        .transition(.opacity)
                                        .frame(width: panelWidth, height: panelHeight)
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
        }
        .ignoresSafeArea()
        .environment(\.scheme, playerStyle.darkScheme)
        .focusable()
        .focusEffectDisabled()
        .onAppear {
            panel = resolvedPanel(app.settings.immersivePlayerPanel)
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
        }
        .onKeyPress(.space) {
            app.player.togglePlayback()
            return .handled
        }
        .onKeyPress(.escape) {
            closeImmersive()
            return .handled
        }
        .onKeyPress(.leftArrow) {
            app.player.seekBy(ms: -10000)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            app.player.seekBy(ms: 10000)
            return .handled
        }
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
