// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

/// The main window: sidebar drawer, content sheet with top bar and page host,
/// side inspector beside it, floating player bar, immersive player reveal,
/// dialogs, snackbar, toast, bursts and menus (qml/Main.qml).
struct MainView: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(Theme.self) private var theme
    @Environment(PlayerStyle.self) private var playerStyle
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still

    @State private var pageScrolled = false
    @State private var heroDestination: HeroDestination?
    @State private var heroCardOrigins: [String: CGRect] = [:]
    @State private var dropTargeted = false
    @State private var crowdedPanel = ""

    // Immersive reveal state (exact PC two-stage shape reveal)
    @State private var immersiveReveal: Double = 0
    @State private var revealReach: Double = 0
    @State private var revealSpin: Double = 0
    @State private var revealSpinStart: Double = 0
    @State private var immersiveFade: Double = 1
    @State private var revealShape = "cookie9"
    @State private var immersiveMotionTask: Task<Void, Never>?

    // Drag resize anchors
    @State private var sidebarDragStartWidth: CGFloat?
    @State private var inspectorDragStartWidth: Int?

    init() {}

    private static let revealShapes = [
        "cookie9", "cookie6", "clover4", "clover8", "sunny", "verySunny",
        "softBurst", "burst", "flower", "puffy", "pentagon", "gem",
    ]

    private var immersiveFades: Bool {
        still.reduceMotion && !still.performance
    }

    private var evaluatingStoredLogin: Bool {
        if case .checking = app.account.state { return true }
        return false
    }

    private func runImmersiveTransition(opening: Bool) {
        immersiveMotionTask?.cancel()
        if still.performance {
            immersiveFade = 1
            revealReach = opening ? 1 : 0
            immersiveReveal = opening ? 1 : 0
            return
        }

        revealSpinStart = revealSpin.truncatingRemainder(dividingBy: 2 * .pi)
        revealSpin = revealSpinStart

        if opening {
            revealShape = still.noShapes ? "circle" : (Self.revealShapes.randomElement() ?? "cookie9")
            immersiveMotionTask = Task { @MainActor in
                if immersiveFades {
                    immersiveFade = 0
                    revealReach = 1
                    immersiveReveal = 0.01
                    withAnimation(.easeOut(duration: 0.24)) {
                        immersiveFade = 1
                    }
                    try? await Task.sleep(for: .milliseconds(240))
                    guard !Task.isCancelled else { return }
                    immersiveReveal = 1
                } else {
                    immersiveFade = 1
                    immersiveReveal = 0.01
                    revealReach = 0
                    withAnimation(.linear(duration: 0.6)) {
                        revealSpin = revealSpinStart + 1.6 * .pi
                    }
                    withAnimation(Motion.outBack(0.26, overshoot: 2.4)) {
                        revealReach = 0.2
                    }
                    try? await Task.sleep(for: .milliseconds(320))
                    guard !Task.isCancelled else { return }
                    withAnimation(Motion.inBack(0.28, overshoot: 1.2)) {
                        revealReach = 1
                    }
                    try? await Task.sleep(for: .milliseconds(280))
                    guard !Task.isCancelled else { return }
                    immersiveReveal = 1
                }
            }
        } else {
            immersiveMotionTask = Task { @MainActor in
                immersiveReveal = min(immersiveReveal, 0.99)
                if immersiveFades {
                    withAnimation(.easeIn(duration: 0.2)) {
                        immersiveFade = 0
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled else { return }
                    immersiveReveal = 0
                    revealReach = 0
                    immersiveFade = 1
                } else {
                    withAnimation(.easeOut(duration: 0.52)) {
                        revealReach = 0
                        revealSpin = revealSpinStart + 1.4
                    }
                    try? await Task.sleep(for: .milliseconds(520))
                    guard !Task.isCancelled else { return }
                    immersiveReveal = 0
                    immersiveFade = 1
                }
            }
        }
    }

    private func handleDroppedURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if case let .playlist(card) = ui.page, card.isLocal {
            app.localFiles.addFiles(urls, to: card)
            ui.toast(tr("Adding to “%1”…", card.title))
            return
        }
        var folders: [URL] = []
        var audioFiles: [URL] = []
        for url in urls where url.isFileURL {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                folders.append(url)
            } else if LocalFiles.isMusicFile(url) {
                audioFiles.append(url)
            }
        }
        var accepted = 0
        if !folders.isEmpty {
            accepted += app.localFiles.addSources(folders)
        }
        if !audioFiles.isEmpty {
            app.localFiles.addFiles(audioFiles)
            accepted += audioFiles.count
        }
        if accepted > 0 {
            ui.open(.localTracks)
            ui.toast(tr("Looking for music…"))
        } else {
            ui.toast(tr("No new music there"))
        }
    }

    var body: some View {
        GeometryReader { outer in
            let layoutWidth = max(1, outer.size.width)
            let sidebarIsRail = app.settings.sidebarWidth < 160 || layoutWidth < 924
            let effectiveSidebarWidth: CGFloat = !sidebarIsRail
                ? min(CGFloat(app.settings.sidebarWidth), layoutWidth * 0.28)
                : 64
            let availableInspectorWidth = max(0, Int(floor(layoutWidth - effectiveSidebarWidth - 32 - 404)))
            let sidePanelFits = availableInspectorWidth >= Settings.minimumLyricsPanelWidth
            let effectiveLyricsPanelWidth = min(app.settings.lyricsPanelWidth, availableInspectorWidth)
            let inspectorRequested = !ui.sidePanel.isEmpty
            let inspectorShown = !ui.immersiveOpen && inspectorRequested && sidePanelFits
            let inspectorWidth: CGFloat = inspectorShown ? CGFloat(effectiveLyricsPanelWidth) : 0
            let sheetWidth = max(
                0,
                layoutWidth - effectiveSidebarWidth - 24 - (inspectorShown ? inspectorWidth + 8 : 0)
            )

            ZStack {
                colors.layer0.ignoresSafeArea()

                // Main shell (kept mounted so pages retain scroll/state while immersive covers it)
                if !evaluatingStoredLogin {
                    HStack(spacing: 0) {
                        Sidebar(rail: sidebarIsRail)
                            .frame(width: effectiveSidebarWidth)
                            .padding(.top, 8)
                            .padding(.leading, 8)

                        // Sidebar resize divider (drag down to rail or up to 270 pt)
                        Color.clear
                            .frame(width: 8)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 2)
                                    .onChanged { value in
                                        guard layoutWidth >= 924 else { return }
                                        let start = sidebarDragStartWidth ?? effectiveSidebarWidth
                                        if sidebarDragStartWidth == nil { sidebarDragStartWidth = start }
                                        let wanted = start + value.translation.width
                                        app.settings.sidebarWidth = wanted < 130 ? 0 : Int(max(160, min(270, wanted)))
                                    }
                                    .onEnded { _ in sidebarDragStartWidth = nil }
                            )

                        // Content sheet
                        ZStack(alignment: .top) {
                            colors.layer1

                            PageHost(scrolled: $pageScrolled, heroDestination: heroDestination)
                                .onPreferenceChange(HeroDestinationKey.self) { heroDestination = $0 }
                                .onPreferenceChange(HeroCardOriginsKey.self) { heroCardOrigins = $0 }

                            EdgeFade(atBottom: false, ground: colors.layer1)
                                .frame(height: Appearance.sizes.topBarHeight + 8)
                                .opacity(pageScrolled ? 1 : 0)
                                .animation(still.performance ? nil : .easeOut(duration: 0.16), value: pageScrolled)
                                .allowsHitTesting(false)

                            VStack {
                                Spacer()
                                EdgeFade(atBottom: true, ground: colors.layer1)
                                    .frame(height: 108)
                                    .allowsHitTesting(false)
                            }

                            CornerCaps(radius: Appearance.rounding.large, color: colors.layer0)
                                .allowsHitTesting(false)

                            TopBar(
                                windowControlsOnRight: false,
                                inspectorShown: inspectorShown,
                                searchFocusTrigger: ui.searchFocusTrigger
                            )

                            VStack {
                                Spacer()
                                PlayerBar(externalArtworkFlight: false)
                                    .frame(width: max(0, min(720, sheetWidth - 36)))
                                    .padding(.bottom, 12)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: Appearance.rounding.large, style: .continuous))
                        .padding(.vertical, 8)
                        .padding(.trailing, inspectorShown ? 0 : 8)

                        // Side panel resize divider + SidePanel inspector
                        if inspectorShown {
                            Color.clear
                                .frame(width: 8)
                                .contentShape(Rectangle())
                                .accessibilityLabel(tr("Side panel width"))
                                .gesture(
                                    DragGesture(minimumDistance: 2)
                                        .onChanged { value in
                                            let start = inspectorDragStartWidth ?? effectiveLyricsPanelWidth
                                            if inspectorDragStartWidth == nil { inspectorDragStartWidth = start }
                                            let maxW = max(
                                                Settings.minimumLyricsPanelWidth,
                                                min(Settings.maximumLyricsPanelWidth, availableInspectorWidth)
                                            )
                                            let proposed = start - Int(value.translation.width.rounded())
                                            app.settings.lyricsPanelWidth = max(
                                                Settings.minimumLyricsPanelWidth,
                                                min(maxW, proposed)
                                            )
                                        }
                                        .onEnded { _ in inspectorDragStartWidth = nil }
                                )

                            SidePanel()
                                .frame(width: inspectorWidth)
                                .padding(.vertical, 8)
                                .padding(.trailing, 8)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .animation(still.performance ? nil : Motion.defaultSpatial, value: inspectorShown)
                    .overlay {
                        if dropTargeted {
                            ZStack {
                                RoundedRectangle(cornerRadius: Appearance.rounding.large, style: .continuous)
                                    .fill(colors.primaryContainer.opacity(0.88))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: Appearance.rounding.large, style: .continuous)
                                            .strokeBorder(colors.primary, lineWidth: 2)
                                    )
                                    .padding(8)

                                VStack(spacing: 14) {
                                    ShapeIcon(
                                        "folder_open",
                                        shape: "clamShell",
                                        size: 72,
                                        iconSize: 36,
                                        color: colors.primary,
                                        iconColor: colors.onPrimary,
                                        hovered: dropTargeted
                                    )
                                    TitleText(
                                        tr("Add to Local Files"),
                                        size: Appearance.fontSize.headline,
                                        color: colors.onPrimaryContainer,
                                        lines: 1
                                    )
                                }
                            }
                            .allowsHitTesting(false)
                        }
                    }
                    .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                        let collector = DropCollector()
                        let group = DispatchGroup()
                        for provider in providers {
                            group.enter()
                            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                                if let url { collector.append(url) }
                                group.leave()
                            }
                        }
                        group.notify(queue: .main) {
                            handleDroppedURLs(collector.snapshot())
                        }
                        return true
                    }
                    .opacity(immersiveReveal >= 1 ? 0 : 1)
                    .allowsHitTesting(immersiveReveal < 1)
                    .accessibilityHidden(immersiveReveal >= 1)
                }

                HeroFlight(destination: heroDestination, cardOrigins: heroCardOrigins)
                    .allowsHitTesting(false)
                    .zIndex(1.5)

                // Startup overlay while restoring saved login
                if evaluatingStoredLogin {
                    StartupView()
                        .transition(.opacity)
                        .zIndex(1)
                }

                // Immersive player overlay with two-stage Material shape reveal
                if immersiveReveal > 0 {
                    let diag = hypot(outer.size.width, outer.size.height)
                    ImmersivePlayer(
                        externalArtworkFlight: false,
                        onClose: { ui.immersiveOpen = false }
                    )
                    .environment(\.scheme, playerStyle.darkScheme)
                    .opacity(immersiveFade)
                    .mask {
                        if immersiveReveal >= 1 || immersiveFades {
                            Rectangle()
                        } else {
                            let reach = max(0.001, revealReach) * diag * 1.25
                            MaterialShape(revealShape)
                                .rotation(.radians(revealSpin))
                                .frame(width: reach, height: reach)
                        }
                    }
                    .ignoresSafeArea()
                    .zIndex(2)
                }

                // Decorative overlays & global hosts
                VStack {
                    Snackbar()
                        .padding(.top, Appearance.sizes.topBarHeight + 12)
                    Spacer(minLength: 0)
                }
                .zIndex(3)

                ToastHost()
                    .zIndex(3)

                CornerCameo()
                    .zIndex(3)

                BurstHost()
                    .zIndex(3)

                // Active dialog modal
                if let dialog = ui.dialog {
                    dialogHost(dialog)
                        .id(dialog)
                        .zIndex(4)
                }

                // Popup menus sit above dialogs and immersive player
                MenuHost()
                    .zIndex(5)
            }
            .coordinateSpace(name: "root")
            .onChange(of: sidePanelFits, initial: true) { _, fits in
                ui.panelFits = fits
                if !fits {
                    if !ui.sidePanel.isEmpty {
                        crowdedPanel = ui.sidePanel
                        ui.sidePanel = ""
                    }
                } else if !crowdedPanel.isEmpty {
                    let restore = crowdedPanel
                    crowdedPanel = ""
                    if ui.sidePanel.isEmpty {
                        ui.sidePanel = restore
                    }
                }
            }
        }
        .onAppear {
            SongMenus.builder = { track, allowsRemoval, queueEntryID, uiState, model in
                SongOptionsMenu.entries(
                    for: track,
                    allowsPlaylistRemoval: allowsRemoval,
                    queueEntryID: queueEntryID,
                    app: model,
                    ui: uiState
                )
            }
            app.player.onLongSongResumed = { [weak ui] ms in
                ui?.toast(tr("Continuing from %1. Previous starts it over.", Format.playbackTime(ms)))
            }
            app.localFiles.onPlaylistCopyFinished = { [weak ui] count, error in
                if let error, !error.isEmpty {
                    ui?.toast(error)
                } else if count > 0 {
                    ui?.toast(tr("Tracks added: %1", count))
                }
            }
        }
        .onChange(of: ui.immersiveOpen) { _, opening in
            runImmersiveTransition(opening: opening)
        }
        .onDisappear { immersiveMotionTask?.cancel() }
    }

    @ViewBuilder
    private func dialogHost(_ dialog: UiState.Dialog) -> some View {
        switch dialog {
        case .settings:
            SettingsDialog()
        case .lyricsTools:
            LyricsToolsDialog()
        case .lyricsFinder:
            LyricsFinderDialog()
        case let .lyricsEditor(line):
            LyricsEditorDialog(line: line)
        case let .playbackProfile(id, name):
            PlaybackProfileDialog(collection: id, name: name)
        case let .newPlaylist(first):
            PlaylistEditor(creating: true, local: false, first: first)
        case let .newLocalPlaylist(first):
            PlaylistEditor(creating: true, local: true, first: first)
        case let .editPlaylist(card):
            PlaylistEditor(editing: card)
        case let .deletePlaylist(card):
            DeletePlaylistDialog(playlist: card)
        case let .smartPlaylist(id, template):
            SmartPlaylistEditor(playlistID: id, template: template)
        case let .editTrack(track):
            LocalTrackEditor(track: track)
        case .saveEqPreset:
            SaveEqPresetDialog()
        case .signIn:
            SignInView()
        case .pairPC:
            PairPCDialog()
        case .speaker:
            SpeakerDialog()
        }
    }
}

private final class DropCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func append(_ url: URL) {
        lock.withLock { urls.append(url) }
    }

    func snapshot() -> [URL] {
        lock.withLock { urls }
    }
}
