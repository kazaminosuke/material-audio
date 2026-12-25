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
    @Environment(\.colorScheme) private var systemScheme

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
    /// Opened from the player bar's cover, the player grows out of that cover's
    /// rectangle instead, and shrinks back into it.
    @State private var barContainer = false
    @State private var barProgress: Double = 0
    @State private var barOrigin: CGRect = .zero
    /// The cover on its way between the bar (0) and the player (1).
    @State private var coverFlying = false
    @State private var coverProgress: CGFloat = 0
    @State private var coverSong: String?
    @State private var coverSpots: [PlayerCoverSpot.Place: PlayerCoverSpot] = [:]

    /// How far down a finger has the open player, and whether it has it.
    @State private var immersivePull: CGFloat = 0
    @State private var immersivePulled = false
    /// Let go low enough, it goes the rest of the way by itself.
    @State private var immersiveGoing = false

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

    /// The open player follows a finger down, and goes when it is let go low
    /// enough or flung; the window behind it is there from the start.
    private func pullImmersive(_ event: SwipeEvent, height: CGFloat) {
        switch event {
        case let .moved(by):
            if !immersivePulled {
                immersiveMotionTask?.cancel()
                coverFlying = false
                immersivePulled = true
                immersiveReveal = 0.99
            }
            immersivePull = max(0, by.height)
        case let .ended(by, flung):
            guard immersivePulled else { return }
            if by.height > 0, flung.height > min(260, height * 0.28) {
                immersiveGoing = true
                let left = max(0, height - immersivePull)
                let seconds = still.reduceMotion || still.performance ? 0 : min(0.32, max(0.16, Double(left) / 2600))
                immersiveMotionTask = Task { @MainActor in
                    if seconds > 0 {
                        withAnimation(.easeOut(duration: seconds)) { immersivePull = height }
                        try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
                    }
                    ui.immersiveOpen = false
                }
            } else {
                returnImmersive()
            }
        case .cancelled:
            returnImmersive()
        }
    }

    private func returnImmersive() {
        guard immersivePulled, !immersiveGoing else { return }
        withAnimation(Motion.animation(Motion.expressiveFastSpatial(0.35), still: still)) { immersivePull = 0 }
        immersiveMotionTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(still.performance ? 0 : 350))
            guard !Task.isCancelled else { return }
            immersivePulled = false
            immersiveReveal = 1
        }
    }

    private func runImmersiveTransition(opening: Bool) {
        immersiveMotionTask?.cancel()
        let slidOut = immersiveGoing
        immersiveGoing = false
        immersivePulled = false
        immersivePull = 0
        if slidOut, !opening {
            ui.immersiveOrigin = nil
            immersiveReveal = 0
            revealReach = 0
            immersiveFade = 1
            barContainer = false
            coverFlying = false
            coverSpots = [:]
            return
        }
        let origin = ui.immersiveOrigin
        ui.immersiveOrigin = nil
        if still.performance {
            barContainer = false
            immersiveFade = 1
            revealReach = opening ? 1 : 0
            immersiveReveal = opening ? 1 : 0
            return
        }
        if opening, !still.reduceMotion, app.player.hasSong, let origin {
            openFromBar(origin)
            return
        }
        if !opening, barContainer, !still.reduceMotion {
            closeIntoBar()
            return
        }
        barContainer = false

        revealSpinStart = revealSpin.truncatingRemainder(dividingBy: 2 * .pi)
        revealSpin = revealSpinStart

        if opening {
            revealShape = still.noShapes ? "circle" : (Self.revealShapes.randomElement() ?? "cookie9")
            immersiveMotionTask = Task { @MainActor in
                if immersiveFades {
                    immersiveFade = 0
                    revealReach = 1
                    immersiveReveal = 0.01
                    // in the window before it moves, or it would start at the end
                    try? await Task.sleep(for: .milliseconds(16))
                    guard !Task.isCancelled else { return }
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
                    try? await Task.sleep(for: .milliseconds(16))
                    guard !Task.isCancelled else { return }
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
                    withAnimation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.52)) {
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

    /// Where the open player shows its cover, large or in its strip.
    private var coverLanding: PlayerCoverSpot? { coverSpots[.artwork] ?? coverSpots[.strip] }
    private var coverInFlight: Bool { coverFlying && coverLanding != nil }

    /// `immersiveCover` of Main.qml.
    @ViewBuilder
    private var coverFlight: some View {
        if coverFlying, let landing = coverLanding {
            PlayerCoverFlight(
                from: PlayerCoverSpot(frame: barOrigin, radius: Appearance.sizes.smallArtworkRadius),
                to: landing,
                progress: coverProgress
            )
        }
    }

    /// `barMotion` of Main.qml: the reveal edge runs from the cover to the window.
    private func openFromBar(_ origin: CGRect) {
        if !barContainer {
            barOrigin = origin
            barProgress = 0
        }
        if !coverFlying { coverProgress = 0 }
        coverSong = app.player.current?.id
        coverFlying = true
        barContainer = true
        immersiveFade = 1
        revealReach = 1
        if immersiveReveal <= 0 { immersiveReveal = 0.01 }
        immersiveMotionTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.emphasized(0.44)) {
                barProgress = 1
            }
            withAnimation(Motion.expressiveDefaultSpatial(0.44)) {
                coverProgress = 1
            }
            try? await Task.sleep(for: .milliseconds(440))
            guard !Task.isCancelled else { return }
            coverFlying = false
            immersiveReveal = 1
        }
    }

    private func closeIntoBar() {
        immersiveReveal = min(immersiveReveal, 0.99)
        if app.player.hasSong, app.player.current?.id == coverSong {
            if !coverFlying { coverProgress = 1 }
            coverFlying = true
        } else {
            coverFlying = false
        }
        immersiveMotionTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.expressiveDefaultSpatial(0.38)) {
                coverProgress = 0
            }
            withAnimation(Motion.emphasized(0.38)) {
                barProgress = 0
            }
            try? await Task.sleep(for: .milliseconds(380))
            guard !Task.isCancelled else { return }
            immersiveReveal = 0
            revealReach = 0
            barContainer = false
            coverFlying = false
            coverSpots = [:]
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
            let playerBarWidth: CGFloat = max(0, min(720, sheetWidth - 36))
            let playerBarHeight: CGFloat = playerBarWidth < 400 ? 56 : 64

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

                            // A cover on its way between a card and a page's hero, over the
                            // pages but under the top bar and the player; it is placed in
                            // the window's coordinates
                            Color.clear
                                .overlay(alignment: .topLeading) {
                                    HeroFlight(destination: heroDestination, cardOrigins: heroCardOrigins)
                                        .frame(width: outer.size.width, height: outer.size.height)
                                        .offset(x: -(effectiveSidebarWidth + 16), y: -8)
                                }
                                .allowsHitTesting(false)

                            // solid behind the top bar, which has no ground of its
                            // own, and gone a little under it: what scrolls by must
                            // not show between the bar's buttons
                            VStack(spacing: 0) {
                                colors.layer1
                                    .frame(height: Appearance.sizes.topBarHeight - 4)
                                EdgeFade(atBottom: false, ground: colors.layer1)
                                    .frame(height: 24)
                            }
                                .opacity(pageScrolled ? 1 : 0)
                                .animation(still.performance ? nil : .easeOut(duration: 0.16), value: pageScrolled)
                                .allowsHitTesting(false)

                            VStack {
                                Spacer()
                                EdgeFade(atBottom: true, ground: colors.layer1)
                                    .frame(height: playerBarHeight + 44)
                                    .allowsHitTesting(false)
                            }

                            CornerCaps(radius: Appearance.rounding.large, color: colors.layer0)
                                .allowsHitTesting(false)

                            TopBar(
                                windowControlsOnRight: false,
                                inspectorShown: inspectorShown,
                                searchFocusTrigger: ui.searchFocusTrigger
                            )

                            Snackbar()
                                .padding(.top, Appearance.sizes.topBarHeight + 4)

                            VStack {
                                Spacer()
                                PlayerBar(externalArtworkFlight: coverInFlight)
                                    .frame(width: playerBarWidth)
                                    .padding(.bottom, 12)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: Appearance.rounding.large, style: .circular))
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
                        ZStack {
                            RoundedRectangle(cornerRadius: Appearance.rounding.large, style: .circular)
                                .fill(colors.primaryContainer.opacity(0.88))
                                .overlay(
                                    RoundedRectangle(cornerRadius: Appearance.rounding.large, style: .circular)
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
                        .opacity(dropTargeted ? 1 : 0)
                        .animation(still.performance ? nil : .easeOut(duration: 0.16), value: dropTargeted)
                        .accessibilityHidden(!dropTargeted)
                        .allowsHitTesting(false)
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
                    // the keyboard comes over the pages and the player's bar, as
                    // over any list, and goes when the list is scrolled
                    .scrollDismissesKeyboard(.immediately)
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    .opacity(immersiveReveal >= 1 ? 0 : 1)
                    .allowsHitTesting(immersiveReveal < 1)
                    .accessibilityHidden(immersiveReveal >= 1)
                }

                // Startup overlay while restoring saved login
                if evaluatingStoredLogin {
                    StartupView()
                        .transition(.asymmetric(insertion: .identity, removal: .pageReveal(still)))
                        .zIndex(1)
                }

                // Immersive player overlay with two-stage Material shape reveal
                if immersiveReveal > 0 {
                    let diag = hypot(outer.size.width, outer.size.height)
                    let immersiveCorner = min(36, max(0, immersivePull) / 4)
                    ImmersivePlayer(
                        externalArtworkFlight: coverInFlight,
                        insets: outer.safeAreaInsets,
                        onClose: { ui.immersiveOpen = false }
                    )
                    .environment(\.scheme, playerStyle.darkScheme)
                    .opacity(immersiveFade)
                    .mask {
                        if immersiveReveal >= 1 || immersivePulled || (immersiveFades && !barContainer) {
                            RoundedRectangle(cornerRadius: immersiveCorner, style: .circular)
                        } else if barContainer {
                            GeometryReader { geo in
                                barClip(in: geo)
                            }
                        } else {
                            // far enough that even its valleys clear the corners
                            let valley = 1 - Shapes.params(revealShape).depth
                            let grown = CGFloat(max(0.001, revealReach) * max(1.25, 1 / valley))
                            let reach: CGFloat = grown * diag
                            MaterialShape(revealShape)
                                .rotation(.radians(revealSpin))
                                .frame(width: reach, height: reach)
                        }
                    }
                    .ignoresSafeArea()
                    .offset(y: max(0, immersivePull))
                    .onSwipe(to: .bottom, enabled: {
                        ui.immersiveOpen && !immersiveGoing && ui.dialog == nil && ui.menu == nil && immersiveReveal >= 1
                    }) { event in
                        pullImmersive(event, height: outer.size.height + outer.safeAreaInsets.top + outer.safeAreaInsets.bottom)
                    }
                    .onPreferenceChange(PlayerCoverKey.self) { coverSpots = $0 }
                    .onChange(of: app.player.current?.id) { _, _ in coverFlying = false }
                    .onChange(of: outer.size) { _, _ in
                        // the bar's cover is somewhere else now: close the ordinary way
                        coverFlying = false
                        barContainer = false
                    }
                    .transition(.identity)
                    .zIndex(2)
                }

                coverFlight
                    .zIndex(2.5)

                // Decorative overlays & global hosts
                ToastHost()
                    .environment(\.scheme, ui.immersiveOpen ? playerStyle.darkScheme : colors)
                    .zIndex(3)

                CornerCameo()
                    .zIndex(3)

                BurstHost()
                    .zIndex(3)

                // Active dialog modal
                if let dialog = ui.dialog {
                    dialogHost(dialog)
                        .id(dialog)
                        // over the immersive player it is in the artwork's colours, too
                        .environment(\.scheme, ui.immersiveOpen ? playerStyle.darkScheme : colors)
                        .environment(\.colorScheme, ui.immersiveOpen ? .dark : systemScheme)
                        .zIndex(4)
                }

                // Popup menus sit above dialogs and immersive player
                MenuHost()
                    .zIndex(5)
            }
            .coordinateSpace(name: "root")
            .onChange(of: outer.frame(in: .global).origin, initial: true) { _, origin in
                TouchTracker.shared.root = origin
            }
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
        .tracksTouches()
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

    /// `barClip` of Main.qml, between the bar's cover and the whole window.
    private func barClip(in geo: GeometryProxy) -> some View {
        let frame = geo.frame(in: UiState.space)
        let from = barOrigin.offsetBy(dx: -frame.minX, dy: -frame.minY)
        let grown = CGFloat(barProgress)
        let width: CGFloat = from.width + (geo.size.width - from.width) * grown
        let height: CGFloat = from.height + (geo.size.height - from.height) * grown
        let x: CGFloat = from.midX + (geo.size.width / 2 - from.midX) * grown
        let y: CGFloat = from.midY + (geo.size.height / 2 - from.midY) * grown
        return Rectangle()
            .frame(width: width, height: height)
            .position(x: x, y: y)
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
