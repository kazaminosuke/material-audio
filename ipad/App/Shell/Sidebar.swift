// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The navigation drawer: destinations, the two playlist groups and Settings at
/// the foot (qml/shell/Sidebar.qml).
struct Sidebar: View {
    var rail: Bool

    init(rail: Bool = false) {
        self.rail = rail
    }

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still

    @State private var collapsingAll = false
    @State private var collapseTask: Task<Void, Never>?
    /// When the rows of every playlist were last put in: only those cascade in,
    /// not the ones scrolled to later.
    @State private var allExpandedAt = Date()

    private var signedIn: Bool { app.library.signedIn }

    private func playlistEditable(_ playlist: Card) -> Bool {
        playlist.isLocal || playlist.isSmart || (signedIn && app.library.canEdit(playlist))
    }

    private func toggleAllPlaylists() {
        if !app.settings.allPlaylistsExpanded {
            allExpandedAt = Date()
            app.settings.allPlaylistsExpanded = true
            return
        }
        if still.performance {
            app.settings.allPlaylistsExpanded = false
            return
        }
        collapsingAll = true
        collapseTask?.cancel()
        collapseTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            app.settings.allPlaylistsExpanded = false
            collapsingAll = false
        }
    }

    private func menuEntries(for playlist: Card) -> [MenuEntry] {
        let pinned = app.library.isPinned(playlist.id)
        var entries: [MenuEntry] = [
            .item(MenuItem(
                text: pinned ? tr("Unpin Playlist") : tr("Pin Playlist"),
                symbol: pinned ? "keep_off" : "keep",
                action: {
                    if !pinned, ui.lastMenuCenter != .zero {
                        ui.burst("pin", at: ui.lastMenuCenter)
                    }
                    app.library.togglePinned(playlist)
                }
            )),
        ]
        if !playlist.id.isEmpty {
            entries.append(.item(MenuItem(
                text: tr("Playback Profile"),
                symbol: "tune",
                action: {
                    ui.dialog = .playbackProfile(id: "playlist:\(playlist.id)", name: playlist.title)
                }
            )))
        }
        if playlistEditable(playlist) {
            entries.append(.separator)
            entries.append(.item(MenuItem(
                text: tr("Delete Playlist"),
                symbol: "delete",
                destructive: true,
                action: { ui.dialog = .deletePlaylist(playlist) }
            )))
        }
        return entries
    }

    private var pinnedOpen: Bool {
        app.settings.pinnedPlaylistsExpanded && !(rail && app.library.pinnedPlaylists.isEmpty)
    }

    private var localSelected: Bool {
        if ui.page == .localFiles || ui.page == .localTracks { return true }
        if case let .playlist(card) = ui.page { return card.isLocal }
        return false
    }

    private var smartSelected: Bool {
        if ui.page == .smartPlaylists { return true }
        if case let .playlist(card) = ui.page { return card.isSmart }
        return false
    }

    private var podcastsSelected: Bool {
        if ui.page == .podcasts { return true }
        if case .podcast = ui.page { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    Spacer().frame(height: 8)

                    NavigationItem(
                        tr("Home"),
                        symbol: "home",
                        selected: ui.page == .home,
                        iconShape: "cookie9",
                        compact: rail
                    ) { ui.show(.home) }

                    NavigationItem(
                        tr("Search"),
                        symbol: "search",
                        selected: ui.page == .search,
                        iconShape: "clover4",
                        compact: rail
                    ) { ui.show(.search) }

                    SectionLabel(tr("Library"), compact: rail)

                    NavigationItem(
                        tr("Songs"),
                        symbol: "music_note",
                        selected: ui.page == .savedSongs,
                        iconShape: "heart",
                        keepsShape: true,
                        compact: rail
                    ) { ui.show(.savedSongs) }

                    if signedIn {
                        NavigationItem(
                            tr("Liked Songs"),
                            symbol: "thumb_up",
                            selected: ui.page == .likedSongs,
                            iconShape: "heart",
                            compact: rail
                        ) { ui.show(.likedSongs) }

                        NavigationItem(
                            tr("Albums"),
                            symbol: "album",
                            selected: ui.page == .albums,
                            iconShape: "cookie6",
                            compact: rail
                        ) { ui.show(.albums) }

                        NavigationItem(
                            tr("Artists"),
                            symbol: "person",
                            selected: ui.page == .artists,
                            iconShape: "puffy",
                            compact: rail
                        ) { ui.show(.artists) }

                        NavigationItem(
                            tr("History"),
                            symbol: "history",
                            selected: ui.page == .history,
                            iconShape: "ghostish",
                            compact: rail
                        ) { ui.show(.history) }
                    }

                    NavigationItem(
                        tr("Podcasts"),
                        symbol: "podcasts",
                        selected: podcastsSelected,
                        iconShape: "bun",
                        compact: rail
                    ) { ui.show(.podcasts) }

                    NavigationItem(
                        tr("Offline"),
                        symbol: "offline_pin",
                        selected: ui.page == .offline,
                        iconShape: "cookie9",
                        compact: rail
                    ) { ui.show(.offline) }

                    NavigationItem(
                        tr("Local Files"),
                        symbol: "folder_open",
                        selected: localSelected,
                        iconShape: "clamShell",
                        compact: rail
                    ) { ui.show(.localFiles) }

                    NavigationItem(
                        tr("Stats"),
                        symbol: "insights",
                        selected: ui.page == .stats,
                        iconShape: "softBurst",
                        compact: rail
                    ) { ui.show(.stats) }

                    SectionLabel(tr("Playlists"), compact: rail) {
                        IconButton(
                            "add",
                            label: tr("New playlist"),
                            size: 32,
                            iconSize: 20,
                            color: colors.primary
                        ) {
                            ui.beginCreatePlaylist(signedIn: signedIn)
                        }
                    }

                    NavigationItem(
                        tr("Smart Playlists"),
                        symbol: "auto_awesome",
                        selected: smartSelected,
                        iconShape: "sunny",
                        compact: rail
                    ) { ui.show(.smartPlaylists) }

                    NavigationItem(
                        tr("Pinned Playlists"),
                        symbol: "push_pin",
                        selected: ui.page == .pinnedPlaylists,
                        iconShape: "flower",
                        compact: rail,
                        action: { ui.show(.pinnedPlaylists) }
                    ) {
                        IconButton(
                            "expand_more",
                            label: tr("Pinned Playlists"),
                            size: 28,
                            iconSize: 20
                        ) {
                            Motion.run(Motion.defaultSpatial, still: still) {
                                app.settings.pinnedPlaylistsExpanded.toggle()
                            }
                        }
                        .rotationEffect(.degrees(app.settings.pinnedPlaylistsExpanded ? 0 : -90))
                        .animation(still.performance ? nil : Motion.small, value: app.settings.pinnedPlaylistsExpanded)
                    }

                    // The pinned group opens and shuts on a spring, cut to its height
                    VStack(alignment: .leading, spacing: 2) {
                        if app.library.pinnedPlaylists.isEmpty && !rail {
                            StyledText(
                                tr("No playlists"),
                                size: Appearance.fontSize.smaller,
                                color: colors.onSurfaceVariant,
                                lines: 1
                            )
                            .padding(.leading, 28)
                            .frame(height: 28, alignment: .leading)
                        } else {
                            ForEach(app.library.pinnedPlaylists) { playlist in
                                playlistRow(playlist)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(pinnedOpen ? 1 : 0)
                    .animation(still.performance ? nil : .easeOut(duration: 0.22), value: pinnedOpen)
                    .frame(height: pinnedOpen ? nil : 0, alignment: .top)
                    .clipped()
                    // shut, it takes no gap either
                    .padding(.bottom, pinnedOpen ? 0 : -2)
                    .allowsHitTesting(pinnedOpen)
                    .accessibilityHidden(!pinnedOpen)

                    NavigationItem(
                        tr("All Playlists"),
                        symbol: "grid_view",
                        selected: ui.page == .playlists,
                        iconShape: "bun",
                        compact: rail,
                        action: { ui.show(.playlists) }
                    ) {
                        IconButton(
                            "expand_more",
                            label: tr("All Playlists"),
                            size: 28,
                            iconSize: 20
                        ) {
                            toggleAllPlaylists()
                        }
                        .rotationEffect(.degrees(app.settings.allPlaylistsExpanded && !collapsingAll ? 0 : -90))
                        .animation(still.performance ? nil : Motion.small, value: app.settings.allPlaylistsExpanded)
                        .animation(still.performance ? nil : Motion.small, value: collapsingAll)
                    }

                    if app.settings.allPlaylistsExpanded && app.library.playlists.isEmpty && !rail {
                        StyledText(
                            tr("No playlists"),
                            size: Appearance.fontSize.smaller,
                            color: colors.onSurfaceVariant,
                            lines: 1
                        )
                        .padding(.leading, 28)
                        .frame(height: 28, alignment: .leading)
                    }

                    if app.settings.allPlaylistsExpanded {
                        ForEach(Array(app.library.playlists.enumerated()), id: \.element.id) { index, playlist in
                            CascadingPlaylistNavRow(
                                index: index,
                                collapsing: collapsingAll,
                                cascades: Date().timeIntervalSince(allExpandedAt) < 0.5
                            ) {
                                playlistRow(playlist)
                            }
                        }
                    }
                }
                .padding(.bottom, 2)
                .overscrollStretch()
            }

            // Settings at the sidebar's foot, the account among them
            NavigationItem(
                tr("Settings"),
                symbol: "settings",
                iconShape: "cookie12",
                compact: rail
            ) {
                ui.openSettings()
            }
            .padding(8)
        }
        .onDisappear { collapseTask?.cancel() }
    }

    private func playlistRow(_ playlist: Card) -> some View {
        let isSelected: Bool = {
            if case let .playlist(current) = ui.page { return current.id == playlist.id }
            return false
        }()
        let pinned = app.library.isPinned(playlist.id)
        return NavigationItem(
            playlist.title,
            artworkURL: playlist.artworkURL,
            fallbackKey: playlist.id.isEmpty ? playlist.title : playlist.id,
            selected: isSelected,
            showArtwork: true,
            indent: 12,
            compact: rail,
            menu: { menuEntries(for: playlist) },
            action: { ui.open(.playlist(playlist)) }
        ) {
            if pinned {
                Symbol("push_pin", size: 14, fill: 1, color: colors.primary)
                    .transition(.pageReveal(still))
            }
        }
    }
}

private struct CascadingPlaylistNavRow<Content: View>: View {
    let index: Int
    let collapsing: Bool
    let content: () -> Content

    @Environment(\.stillness) private var still
    @State private var appeared: Bool

    init(index: Int, collapsing: Bool, cascades: Bool, @ViewBuilder content: @escaping () -> Content) {
        self.index = index
        self.collapsing = collapsing
        self.content = content
        self._appeared = State(initialValue: !cascades)
    }

    var body: some View {
        let clamped = min(max(index, 0), 12)
        let anim: Animation? = still.performance
            ? nil
            : collapsing
            ? .easeIn(duration: 0.15).delay(Double(clamped) * 0.012)
            : Motion.outBack(0.52, overshoot: 2.2).delay(Double(clamped) * 0.024)
        content()
            .opacity(collapsing ? 0 : (appeared ? 1 : 0))
            .scaleEffect(collapsing ? 0.75 : (appeared ? 1 : 0.7))
            .animation(anim, value: collapsing)
            .animation(anim, value: appeared)
            .onAppear {
                if still.performance {
                    appeared = true
                } else {
                    Task { @MainActor in
                        await Task.yield()
                        appeared = true
                    }
                }
            }
    }
}
