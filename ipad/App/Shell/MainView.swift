// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

/// The main window: sidebar drawer, content sheet with top bar and page host,
/// floating player bar, immersive player reveal, dialogs, snackbar, toast,
/// bursts and menus (qml/Main.qml). The PC's panel beside the page is not here:
/// lyrics, queue, sleep timer and sound are in the immersive player.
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
    /// The latest live cover rectangle reported by `PlayerBar` in `UiState.space`.
    @State private var latestBarCoverFrame: CGRect = .zero
    /// The cover on its way between the bar (0) and the player (1).
    @State private var coverFlying = false
    @State private var coverProgress: CGFloat = 0
    @State private var coverSpots: [PlayerCoverSpot.Place: PlayerCoverSpot] = [:]
    @State private var waitingForCoverLanding = false
    @State private var flightGeneration = 0

    /// Bumped on open/resize so `ImmersiveSwipeLayer` clears any lingering drag transform.
    @State private var swipeResetToken = 0
    /// Starting visual transform for `BarClipShape` and `PlayerCoverFlight` when a
    /// downward swipe seamlessly hands off into `closeIntoBar()`.
    @State private var closeClipOffsetY: CGFloat = 0
    @State private var closeClipScale: CGFloat = 1
    @State private var closeCoverStart: PlayerCoverSpot? = nil
    @State private var pendingSwipeClose: SwipeCloseSeed? = nil

    // Drag resize anchor & live width (committed to settings once on drag end)
    @State private var sidebarDragStartWidth: CGFloat?
    @State private var draggingSidebarWidth: CGFloat?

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

    private func commitSwipeDismiss(_ seed: SwipeCloseSeed) {
        guard ui.immersiveOpen else { return }
        pendingSwipeClose = seed
        ui.immersiveOpen = false
    }

    private func runImmersiveTransition(opening: Bool) {
        flightGeneration += 1
        immersiveMotionTask?.cancel()
        immersiveMotionTask = nil
        waitingForCoverLanding = false
        let swipeClose = opening ? nil : pendingSwipeClose
        pendingSwipeClose = nil
        if opening {
            swipeResetToken += 1
            closeClipOffsetY = 0
            closeClipScale = 1
            closeCoverStart = nil
        }
        let origin = ui.immersiveOrigin
        ui.immersiveOrigin = nil
        if still.performance {
            barContainer = false
            coverFlying = false
            immersiveFade = 1
            revealReach = opening ? 1 : 0
            immersiveReveal = opening ? 1 : 0
            closeClipOffsetY = 0
            closeClipScale = 1
            closeCoverStart = nil
            if !opening { coverSpots = [:] }
            return
        }
        if opening, !still.reduceMotion, app.player.hasSong, let origin {
            openFromBar(origin)
            return
        }
        if !opening, !still.reduceMotion {
            if !barContainer, swipeClose != nil, !latestBarCoverFrame.isEmpty {
                barContainer = true
                barProgress = 1
                barOrigin = latestBarCoverFrame
            }
            if barContainer {
                closeIntoBar(from: swipeClose)
                return
            }
        }
        barContainer = false
        coverFlying = false
        closeClipOffsetY = 0
        closeClipScale = 1
        closeCoverStart = nil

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
    private var activeCoverTarget: PlayerCoverSpot? { closeCoverStart ?? coverLanding }
    private var coverInFlight: Bool {
        coverFlying && !barOrigin.isEmpty && (activeCoverTarget != nil || waitingForCoverLanding)
    }

    /// `immersiveCover` of Main.qml.
    @ViewBuilder
    private var coverFlight: some View {
        if coverInFlight {
            let fromSpot = PlayerCoverSpot(frame: barOrigin, radius: Appearance.sizes.smallArtworkRadius)
            PlayerCoverFlight(
                from: fromSpot,
                to: activeCoverTarget ?? fromSpot,
                progress: coverProgress
            )
            .ignoresSafeArea()
        }
    }

    /// `barMotion` of Main.qml: the reveal edge runs from the cover to the window.
    private func openFromBar(_ origin: CGRect) {
        flightGeneration += 1
        let gen = flightGeneration
        immersiveMotionTask?.cancel()
        immersiveMotionTask = nil
        closeClipOffsetY = 0
        closeClipScale = 1
        closeCoverStart = nil

        if immersiveReveal <= 0 {
            coverSpots = [:]
            immersiveReveal = 0.01
        }
        if !barContainer {
            barOrigin = origin
            barProgress = 0
        } else if !origin.isEmpty {
            barOrigin = origin
        }
        if !coverFlying { coverProgress = 0 }
        coverFlying = true
        barContainer = true
        immersiveFade = 1
        revealReach = 1

        if coverLanding != nil {
            waitingForCoverLanding = false
            startBarOpenFlight(generation: gen)
        } else {
            // Wait until ImmersivePlayer reports its landing cover spot so the
            // flight never warps mid-air; fall back cleanly if none is reported.
            waitingForCoverLanding = true
            immersiveMotionTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, flightGeneration == gen, waitingForCoverLanding else { return }
                waitingForCoverLanding = false
                if coverLanding == nil { coverFlying = false }
                startBarOpenFlight(generation: gen)
            }
        }
    }

    private func startBarOpenFlight(generation gen: Int) {
        immersiveMotionTask?.cancel()
        immersiveMotionTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled, flightGeneration == gen else { return }
            let finish = {
                guard flightGeneration == gen, ui.immersiveOpen else { return }
                coverFlying = false
                immersiveReveal = 1
            }
            if coverInFlight {
                withAnimation(Motion.emphasized(0.44)) {
                    barProgress = 1
                }
                withAnimation(Motion.expressiveDefaultSpatial(0.44), completionCriteria: .logicallyComplete) {
                    coverProgress = 1
                } completion: {
                    finish()
                }
            } else {
                withAnimation(Motion.emphasized(0.44), completionCriteria: .logicallyComplete) {
                    barProgress = 1
                } completion: {
                    finish()
                }
            }
        }
    }

    private func closeIntoBar(from swipe: SwipeCloseSeed? = nil) {
        flightGeneration += 1
        let gen = flightGeneration
        waitingForCoverLanding = false
        immersiveMotionTask?.cancel()
        immersiveMotionTask = nil
        immersiveReveal = min(immersiveReveal, 0.99)

        // Fly back to the latest live PlayerBar cover frame rather than a stale
        // opening origin (e.g. after sidebar resize, rotation, or Left/Right swap).
        if !latestBarCoverFrame.isEmpty {
            barOrigin = latestBarCoverFrame
        }
        guard !barOrigin.isEmpty else {
            immersiveReveal = 0
            revealReach = 0
            barContainer = false
            coverFlying = false
            coverSpots = [:]
            closeClipOffsetY = 0
            closeClipScale = 1
            closeCoverStart = nil
            return
        }

        closeClipOffsetY = swipe?.offsetY ?? 0
        closeClipScale = swipe?.scale ?? 1
        let startCover = swipe?.coverStart ?? coverLanding
        closeCoverStart = startCover

        let canFlyCover = app.player.hasSong && startCover != nil
        if canFlyCover {
            if !coverFlying { coverProgress = 1 }
            coverFlying = true
        } else {
            coverFlying = false
        }

        immersiveMotionTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled, flightGeneration == gen else { return }
            let finish = {
                guard flightGeneration == gen, !ui.immersiveOpen else { return }
                immersiveReveal = 0
                revealReach = 0
                barContainer = false
                coverFlying = false
                coverSpots = [:]
                closeClipOffsetY = 0
                closeClipScale = 1
                closeCoverStart = nil
            }
            if canFlyCover {
                withAnimation(Motion.emphasized(0.38)) {
                    barProgress = 0
                }
                withAnimation(Motion.expressiveDefaultSpatial(0.38), completionCriteria: .logicallyComplete) {
                    coverProgress = 0
                } completion: {
                    finish()
                }
            } else {
                withAnimation(Motion.emphasized(0.38), completionCriteria: .logicallyComplete) {
                    barProgress = 0
                } completion: {
                    finish()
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
            let maxSidebarWidth = min(270, layoutWidth * 0.28)
            let activeSidebarWidth = draggingSidebarWidth ?? CGFloat(app.settings.sidebarWidth)
            let sidebarIsRail = activeSidebarWidth < 160 || layoutWidth < 924
            let effectiveSidebarWidth: CGFloat = !sidebarIsRail
                ? max(160, min(activeSidebarWidth, maxSidebarWidth))
                : 64
            let sheetWidth = max(0, layoutWidth - effectiveSidebarWidth - 24)
            let playerBarWidth: CGFloat = max(0, min(720, sheetWidth - 36))
            let playerBarHeight: CGFloat = playerBarWidth < 400 ? 56 : 64
            let effectiveTopInset = WindowSafeArea.effectiveTopInset(reportedTopInset: outer.safeAreaInsets.top)
            let unappliedTopInset = WindowSafeArea.unappliedTopInset(in: outer)
            // the status bar and no more than a hair below it
            let shellTopPadding: CGFloat = unappliedTopInset + (effectiveTopInset > 0 ? 3 : 8)
            let resolvedInsets = WindowSafeArea.resolvedInsets(reported: outer.safeAreaInsets)
            let fullHeight = max(1, outer.size.height + outer.safeAreaInsets.top + outer.safeAreaInsets.bottom)
            let shellOpacity: Double = immersiveReveal >= 1 ? 0 : 1

            ZStack {
                colors.layer0.ignoresSafeArea()

                // Main shell (kept mounted so pages retain scroll/state while immersive covers it)
                if !evaluatingStoredLogin {
                    HStack(spacing: 0) {
                        Sidebar(rail: sidebarIsRail)
                            .frame(width: effectiveSidebarWidth)
                            .padding(.top, shellTopPadding)
                            .padding(.leading, 8)

                        // Sidebar resize divider (drag down to rail or up to 270 pt)
                        Color.clear
                            .frame(width: 8)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 2, coordinateSpace: .named("root"))
                                    .onChanged { value in
                                        guard layoutWidth >= 924 else { return }
                                        let start = sidebarDragStartWidth ?? effectiveSidebarWidth
                                        if sidebarDragStartWidth == nil { sidebarDragStartWidth = start }
                                        let wanted = start + value.translation.width
                                        let wasRail = (draggingSidebarWidth ?? CGFloat(app.settings.sidebarWidth)) < 160
                                        let nextIsRail = wasRail ? (wanted <= 148) : (wanted < 120)
                                        let nextWidth: CGFloat = nextIsRail ? 0 : max(160, min(maxSidebarWidth, wanted))
                                        if nextIsRail != wasRail {
                                            #if canImport(UIKit)
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            #endif
                                            withAnimation(Motion.animation(Motion.expressiveFastSpatial(0.26), still: still)) {
                                                draggingSidebarWidth = nextWidth
                                            }
                                        } else {
                                            var tx = Transaction()
                                            tx.disablesAnimations = true
                                            withTransaction(tx) {
                                                draggingSidebarWidth = nextWidth
                                            }
                                        }
                                    }
                                    .onEnded { _ in
                                        if let finalWidth = draggingSidebarWidth {
                                            app.settings.sidebarWidth = finalWidth < 160 ? 0 : Int(finalWidth.rounded())
                                        }
                                        sidebarDragStartWidth = nil
                                        draggingSidebarWidth = nil
                                    }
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
                                        .offset(x: -(effectiveSidebarWidth + 16), y: -shellTopPadding)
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

                            TopBar(searchFocusTrigger: ui.searchFocusTrigger)

                            Snackbar()
                                .padding(.top, Appearance.sizes.topBarHeight + 4)

                            VStack {
                                Spacer()
                                PlayerBar(externalArtworkFlight: coverInFlight)
                                    .frame(width: playerBarWidth)
                                    .padding(.bottom, 12)
                                    .onPreferenceChange(PlayerCoverKey.self) { spots in
                                        if let bar = spots[.bar], !bar.frame.isEmpty {
                                            latestBarCoverFrame = bar.frame
                                        }
                                    }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: Appearance.rounding.large, style: .circular))
                        .padding(.top, shellTopPadding)
                        .padding(.bottom, 8)
                        .padding(.trailing, 8)
                    }
                    .overlay {
                        ZStack {
                            RoundedRectangle(cornerRadius: Appearance.rounding.large, style: .circular)
                                .fill(colors.primaryContainer.opacity(0.88))
                                .overlay(
                                    RoundedRectangle(cornerRadius: Appearance.rounding.large, style: .circular)
                                        .strokeBorder(colors.primary, lineWidth: 2)
                                )
                                .padding(.top, shellTopPadding)
                                .padding(.bottom, 8)
                                .padding(.horizontal, 8)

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
                    .opacity(shellOpacity)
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
                    ImmersiveSwipeLayer(
                        enabled: {
                            ui.immersiveOpen && ui.dialog == nil && ui.menu == nil && immersiveReveal >= 1
                        },
                        height: fullHeight,
                        reduceMotion: still.reduceMotion,
                        performance: still.performance,
                        resetToken: swipeResetToken,
                        onCommitDismiss: { seed in
                            commitSwipeDismiss(seed)
                        }
                    ) {
                        ImmersivePlayer(
                            externalArtworkFlight: coverInFlight,
                            insets: resolvedInsets,
                            onClose: { ui.immersiveOpen = false }
                        )
                        .environment(\.scheme, playerStyle.darkScheme)
                        .opacity(immersiveFade)
                    }
                    .mask {
                        if immersiveReveal >= 1 || (immersiveFades && !barContainer) {
                            Rectangle()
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
                    .onPreferenceChange(PlayerCoverKey.self) { spots in
                        coverSpots = spots
                        if waitingForCoverLanding, (spots[.artwork] != nil || spots[.strip] != nil) {
                            waitingForCoverLanding = false
                            startBarOpenFlight(generation: flightGeneration)
                        }
                    }
                    .onChange(of: app.player.current?.id) { _, _ in coverFlying = false }
                    .onChange(of: outer.size) { _, _ in
                        // Cancel any in-progress flight across a resize; close will
                        // still use `latestBarCoverFrame` once layout settles.
                        if coverFlying {
                            flightGeneration += 1
                            immersiveMotionTask?.cancel()
                            immersiveMotionTask = nil
                            waitingForCoverLanding = false
                            coverFlying = false
                            closeClipOffsetY = 0
                            closeClipScale = 1
                            closeCoverStart = nil
                            swipeResetToken += 1
                            if ui.immersiveOpen {
                                barProgress = 1
                                immersiveReveal = 1
                            } else {
                                barProgress = 0
                                immersiveReveal = 0
                                revealReach = 0
                                barContainer = false
                                coverSpots = [:]
                            }
                        }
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
                    .environment(\.scheme, ui.immersiveOpen ? playerStyle.darkScheme : colors)
                    .zIndex(3)

                // Active dialog modal
                if let dialog = ui.dialog {
                    dialogHost(dialog)
                        .id(dialog)
                        // opened from the immersive player it is in the artwork's colours, too
                        .environment(\.scheme, ui.dialogOverImmersive ? playerStyle.darkScheme : colors)
                        .environment(\.colorScheme, ui.dialogOverImmersive ? .dark : systemScheme)
                        .zIndex(4)
                }

                // Popup menus sit above dialogs and immersive player
                MenuHost()
                    .zIndex(5)
            }
            .coordinateSpace(name: "root")
            .onChange(of: layoutWidth < 924) { _, narrow in
                if narrow {
                    sidebarDragStartWidth = nil
                    draggingSidebarWidth = nil
                }
            }
            .onChange(of: outer.frame(in: .global).origin, initial: true) { _, origin in
                TouchTracker.shared.root = origin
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
            // both live as long as the app
            app.player.onLongSongResumed = { [ui] ms in
                ui.toast(tr("Continuing from %1. Previous starts it over.", Format.playbackTime(ms)))
            }
            app.localFiles.onPlaylistCopyFinished = { [ui] count, error in
                if let error, !error.isEmpty {
                    ui.toast(error)
                } else if count > 0 {
                    ui.toast(tr("Tracks added: %1", count))
                }
            }
        }
        .onChange(of: ui.immersiveOpen) { _, opening in
            runImmersiveTransition(opening: opening)
        }
        .onDisappear {
            immersiveMotionTask?.cancel()
            sidebarDragStartWidth = nil
            draggingSidebarWidth = nil
        }
    }

    /// `barClip` of Main.qml, between the bar's cover and the whole window.
    private func barClip(in geo: GeometryProxy) -> some View {
        let frame = geo.frame(in: UiState.space)
        let from = barOrigin.offsetBy(dx: -frame.minX, dy: -frame.minY)
        return BarClipShape(
            from: from,
            fromRadius: Appearance.sizes.smallArtworkRadius,
            toOffsetY: closeClipOffsetY,
            toScale: closeClipScale,
            progress: CGFloat(barProgress)
        )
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
        case .recognizeSong:
            SongRecognitionSheet()
        case .signIn:
            SignInView()
        case .pairPC:
            PairPCDialog()
        case .speaker:
            SpeakerDialog()
        case let .removeOffline(which):
            RemoveOfflineDialog(which: which)
        }
    }
}

private struct SwipeCloseSeed {
    var offsetY: CGFloat
    var scale: CGFloat
    var coverStart: PlayerCoverSpot?
}

/// Isolates downward swipe-to-minimize tracking from `MainView` so dragging
/// updates only lightweight rubber-band offset/scale transforms on the
/// immersive layer itself (zero `MainView` state updates, zero dynamic corner
/// masking, zero shell redraws) before handing off seamlessly into `closeIntoBar()`.
private struct ImmersiveSwipeLayer<Content: View>: View {
    let enabled: () -> Bool
    let height: CGFloat
    let reduceMotion: Bool
    let performance: Bool
    let resetToken: Int
    let onCommitDismiss: (SwipeCloseSeed) -> Void
    let content: Content

    @State private var pullY: CGFloat = 0
    @State private var pullScale: CGFloat = 1
    @State private var dragging = false
    @State private var dragBaseDy: CGFloat = 0
    @State private var layerCenter: CGPoint = .zero
    @State private var restingSpots: [PlayerCoverSpot.Place: PlayerCoverSpot] = [:]
    @State private var settleTask: Task<Void, Never>?

    private static var maxRubberOffset: CGFloat { 120 }
    private static var rubberReference: CGFloat { 140 }
    private static var maxScaleShrink: CGFloat { 0.045 }

    init(
        enabled: @escaping () -> Bool,
        height: CGFloat,
        reduceMotion: Bool,
        performance: Bool,
        resetToken: Int,
        onCommitDismiss: @escaping (SwipeCloseSeed) -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.enabled = enabled
        self.height = height
        self.reduceMotion = reduceMotion
        self.performance = performance
        self.resetToken = resetToken
        self.onCommitDismiss = onCommitDismiss
        self.content = content()
    }

    private func rubberOffset(for rawDy: CGFloat) -> CGFloat {
        let dy = max(0, rawDy)
        return Self.maxRubberOffset * (1 - 1 / (1 + dy / Self.rubberReference))
    }

    private func inverseRubber(_ offset: CGFloat) -> CGFloat {
        let clamped = min(max(0, offset), Self.maxRubberOffset - 1)
        return Self.rubberReference * clamped / max(1, Self.maxRubberOffset - clamped)
    }

    private func scaleFor(rawDy: CGFloat) -> CGFloat {
        guard !reduceMotion, !performance else { return 1 }
        let progress = min(1, max(0, rawDy) / 260)
        return 1 - Self.maxScaleShrink * progress
    }

    private func transformedCoverSpot(offsetY: CGFloat, scale: CGFloat) -> PlayerCoverSpot? {
        guard let resting = restingSpots[.artwork] ?? restingSpots[.strip] else { return nil }
        guard layerCenter != .zero else { return resting }
        let cx = layerCenter.x
        let cy = layerCenter.y
        let midX = cx + (resting.frame.midX - cx) * scale
        let midY = cy + (resting.frame.midY - cy) * scale + offsetY
        let w = resting.frame.width * scale
        let h = resting.frame.height * scale
        return PlayerCoverSpot(
            frame: CGRect(x: midX - w / 2, y: midY - h / 2, width: w, height: h),
            radius: resting.radius * scale
        )
    }

    private func handleSwipe(_ event: SwipeEvent) {
        switch event {
        case let .moved(by):
            settleTask?.cancel()
            settleTask = nil
            if !dragging {
                dragging = true
                dragBaseDy = pullY > 0.5 ? inverseRubber(pullY) : 0
            }
            let rawDy = max(0, dragBaseDy + by.height)
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                pullY = rubberOffset(for: rawDy)
                pullScale = scaleFor(rawDy: rawDy)
            }
        case let .ended(by, flung):
            let base = dragBaseDy
            let wasDragging = dragging
            dragging = false
            dragBaseDy = 0
            guard wasDragging else { return }
            let totalDy = base + by.height
            let projectedDy = base + flung.height
            let distanceThreshold = min(140, height * 0.16)
            let flickThreshold = min(220, height * 0.24)
            if totalDy > 12, (totalDy > distanceThreshold || projectedDy > flickThreshold) {
                let committedY = pullY
                let committedScale = pullScale
                let coverStart = transformedCoverSpot(offsetY: committedY, scale: committedScale)
                onCommitDismiss(SwipeCloseSeed(offsetY: committedY, scale: committedScale, coverStart: coverStart))
                settleAfterCommit()
            } else {
                springBack()
            }
        case .cancelled:
            dragging = false
            dragBaseDy = 0
            springBack()
        }
    }

    private func springBack() {
        settleTask?.cancel()
        settleTask = nil
        if performance {
            pullY = 0
            pullScale = 1
            return
        }
        let anim: Animation = reduceMotion
            ? .easeOut(duration: 0.22)
            : Motion.expressiveFastSpatial(0.35)
        withAnimation(anim) {
            pullY = 0
            pullScale = 1
        }
    }

    private func settleAfterCommit() {
        settleTask?.cancel()
        if performance {
            pullY = 0
            pullScale = 1
            return
        }
        settleTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            let anim: Animation = reduceMotion
                ? .easeIn(duration: 0.20)
                : Motion.emphasized(0.38)
            withAnimation(anim) {
                pullY = 0
                pullScale = 1
            }
        }
    }

    var body: some View {
        content
            .scaleEffect(pullScale)
            .offset(y: pullY)
            .onPreferenceChange(PlayerCoverKey.self) { spots in
                if !dragging && pullY == 0 && pullScale == 1 {
                    restingSpots = spots
                }
            }
            .background(
                GeometryReader { geo in
                    let frame = geo.frame(in: UiState.space)
                    let center = CGPoint(x: frame.midX, y: frame.midY)
                    Color.clear
                        .onAppear { layerCenter = center }
                        .onChange(of: center) { _, next in
                            if !dragging && pullY == 0 {
                                layerCenter = next
                            }
                        }
                }
            )
            .onSwipe(to: .bottom, enabled: enabled) { event in
                handleSwipe(event)
            }
            .onChange(of: resetToken) { _, _ in
                settleTask?.cancel()
                settleTask = nil
                dragging = false
                dragBaseDy = 0
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    pullY = 0
                    pullScale = 1
                }
            }
            .onDisappear {
                settleTask?.cancel()
                settleTask = nil
                dragging = false
                dragBaseDy = 0
                pullY = 0
                pullScale = 1
            }
    }
}

private struct BarClipShape: Shape {
    var from: CGRect
    var fromRadius: CGFloat
    var toOffsetY: CGFloat = 0
    var toScale: CGFloat = 1
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let t = max(0, min(1, progress))
        let targetW = rect.width * toScale
        let targetH = rect.height * toScale
        let targetMidX = rect.midX
        let targetMidY = rect.midY + toOffsetY
        let width = max(1, from.width + (targetW - from.width) * t)
        let height = max(1, from.height + (targetH - from.height) * t)
        let midX = from.midX + (targetMidX - from.midX) * t
        let midY = from.midY + (targetMidY - from.midY) * t
        let radius = max(0, min(min(width, height) / 2, fromRadius * (1 - t)))
        let box = CGRect(x: midX - width / 2, y: midY - height / 2, width: width, height: height)
        return RoundedRectangle(cornerRadius: radius, style: .circular).path(in: box)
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
