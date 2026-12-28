// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

/// My Playlists, Pinned Playlists, Local Files, or Smart Playlists: an adaptive
/// grid of 180-240 px tiles (qml/views/PlaylistsView.qml).
struct PlaylistsView: View {
    var pinnedOnly: Bool
    var local: Bool
    var smart: Bool

    init(pinnedOnly: Bool = false, local: Bool = false, smart: Bool = false) {
        self.pinnedOnly = pinnedOnly
        self.local = local
        self.smart = smart
    }

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still

    /// Shared with the albums and the artists.
    @State private var tools = LibraryPageTools.shared
    @State private var containerWidth: CGFloat = 800
    @State private var folderPickerPresented = false
    @State private var filePickerPresented = false
    @State private var m3uImporterPresented = false
    @State private var exportedM3uURL: URL?

    private static var m3uTypes: [UTType] {
        var types: [UTType] = [.m3uPlaylist]
        for ext in ["m3u8", "m3u"] {
            if let type = UTType(filenameExtension: ext), !types.contains(type) {
                types.append(type)
            }
        }
        if !types.contains(.plainText) {
            types.append(.plainText)
        }
        return types
    }

    private var margin: CGFloat { Appearance.sizes.pageMargin }
    private var available: CGFloat { max(140, containerWidth - 2 * margin + 20) }
    private var columnCount: Int { max(1, Int(floor(available / 200))) }
    private var tileSize: CGFloat { max(100, available / CGFloat(columnCount) - 20) }

    private var showsTools: Bool { !local && !smart && !pinnedOnly && app.library.signedIn }

    private var rawSource: [Card] {
        if local { return app.localFiles.playlists }
        if smart { return app.smartPlaylists.playlists }
        if pinnedOnly { return app.library.pinnedPlaylists }
        return app.library.playlists
    }

    private var displayedPlaylists: [Card] {
        guard showsTools else { return rawSource }
        let trimmed = tools.filter.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = trimmed.isEmpty
            ? rawSource
            : rawSource.filter { matches(trimmed, [$0.title, $0.ownerDisplayName]) }
        switch tools.sort {
        case 1:
            list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case 2:
            list.sort {
                let cmp = $0.ownerDisplayName.localizedStandardCompare($1.ownerDisplayName)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        default:
            break
        }
        return list
    }

    private var stickersKey: String {
        if local { return "local" }
        if smart { return "smart" }
        if pinnedOnly { return "pinned" }
        return "playlists"
    }

    private var headingTitle: String {
        if local { return tr("Local Files") }
        if smart { return tr("Smart Playlists") }
        if pinnedOnly { return tr("Pinned Playlists") }
        return tr("My Playlists")
    }

    private func canDelete(_ playlist: Card) -> Bool {
        local || smart || playlist.isSmart || (app.library.signedIn && app.library.canEdit(playlist))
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
        if playlist.isSmart {
            entries.append(.item(MenuItem(
                text: tr("Edit Rules"),
                symbol: "edit",
                action: { ui.dialog = .smartPlaylist(id: playlist.id, template: nil) }
            )))
        }
        if playlist.isLocal || playlist.isSmart {
            entries.append(.item(MenuItem(
                text: tr("Export M3U8"),
                symbol: "file_save",
                action: {
                    if let url = app.library.exportM3u8(for: playlist) {
                        ui.toast(tr("Saved to %1", url.lastPathComponent))
                        exportedM3uURL = url
                    } else {
                        ui.toast(tr("Could not export the playlist."))
                    }
                }
            )))
        }
        if canDelete(playlist) {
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

    var body: some View {
        let playlists = displayedPlaylists
        let asksForFolder = local && app.localFiles.sources.isEmpty
        let asksForAccount = !local && !smart && !pinnedOnly && !app.library.signedIn && rawSource.isEmpty
        let columns = Array(repeating: GridItem(.fixed(tileSize), spacing: 20, alignment: .top), count: columnCount)

        ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    GeometryReader { geo in
                        let minY = geo.frame(in: .named("playlistsScroll")).minY
                        Color.clear
                            .preference(key: PageScrolledKey.self, value: minY < Appearance.sizes.topBarHeight + 16)
                    }
                    .frame(height: 0)

                    // Header with stickers behind: 64 high, 120 with its tools at 72
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            StyledText(headingTitle, size: Appearance.fontSize.display, weight: .bold, lines: 1, rounded: true)
                            Spacer()
                            if !smart && !pinnedOnly {
                                HStack(spacing: 6) {
                                    if local && !app.localFiles.sources.isEmpty {
                                        IconButton(
                                            "refresh",
                                            label: app.localFiles.scanning ? tr("Looking…") : tr("Look Again")
                                        ) {
                                            app.localFiles.rescan()
                                        }
                                        .disabled(app.localFiles.scanning)
                                    }

                                    TextButton(
                                        tr("Import M3U"),
                                        variant: .tonal,
                                        symbol: "upload_file"
                                    ) {
                                        m3uImporterPresented = true
                                    }

                                    if local && !app.localFiles.sources.isEmpty {
                                        TextButton(
                                            tr("Add Folder"),
                                            variant: .tonal,
                                            symbol: "create_new_folder"
                                        ) {
                                            folderPickerPresented = true
                                        }
                                    }
                                }
                            }
                        }
                        .frame(height: 64)

                        if showsTools {
                            FlowLayout(spacing: 12) {
                                OutlinedTextField(
                                    text: $tools.filter,
                                    placeholder: tr("Filter playlists")
                                )
                                .frame(width: min(320, available - 20))

                                SegmentedControl(
                                    [
                                        Segment(text: tr("Recently Added"), symbol: "history"),
                                        Segment(text: tr("Title"), symbol: "sort_by_alpha"),
                                        Segment(text: tr("Owner"), symbol: "person"),
                                    ],
                                    current: tools.sort
                                ) { index in
                                    tools.sort = index
                                }
                            }
                        }
                    }
                    .frame(minHeight: showsTools ? 120 : 64, alignment: .top)
                    .background {
                        Stickers(stickersKey, count: 4, maximumSize: 150)
                            .padding(.horizontal, -10)
                            .padding(.vertical, -24)
                    }
                    .padding(.bottom, showsTools ? 16 : 0)

                    // Adaptive tile grid
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
                        if !pinnedOnly {
                            newPlaylistTile
                                .frame(height: tileSize + 86, alignment: .top)
                        }

                        if local {
                            MediaCard(
                                artworkURL: nil,
                                placeholderSymbol: "folder_open",
                                title: tr("Local Tracks"),
                                subtitle: Format.songCount(app.localFiles.songs.count),
                                artworkSize: tileSize
                            ) {
                                ui.open(.localTracks)
                            }
                            .frame(height: tileSize + 86, alignment: .top)
                        }

                        ForEach(playlists) { playlist in
                            let pinned = app.library.isPinned(playlist.id)
                            MediaCard(
                                artworkURL: playlist.artworkURL,
                                placeholderSymbol: "queue_music",
                                title: playlist.title,
                                fallbackKey: playlist.id.isEmpty ? playlist.title : playlist.id,
                                subtitle: Format.songCount(playlist.songCount),
                                artworkSize: tileSize,
                                cardID: playlist.id,
                                menuEntries: { menuEntries(for: playlist) },
                                action: { ui.open(.playlist(playlist)) }
                            ) {
                                if pinned {
                                    ZStack {
                                        Circle().fill(Color.black.opacity(0.55))
                                        Symbol("push_pin", size: 15, fill: 1, color: .white)
                                    }
                                    .frame(width: 28, height: 28)
                                    .padding(8)
                                    .allowsHitTesting(false)
                                    .transition(.pageReveal(still))
                                }
                            }
                            .frame(height: tileSize + 86, alignment: .top)
                        }
                    }

                    // Smart playlist templates footer
                    if smart {
                        VStack(alignment: .leading, spacing: 16) {
                            SectionHeader(tr("Make One"), symbol: "auto_awesome", iconShape: "sunny")
                            SmartTemplates()
                        }
                        .padding(.top, 12)
                        .padding(.bottom, 36)
                    }

                    // Folder or account prompt footer
                    if asksForFolder || asksForAccount {
                        EmptyState(
                            symbol: local ? "folder_open" : "account_circle",
                            title: local ? tr("Add your music") : tr("Connect YouTube Music"),
                            description: local
                                ? tr("Songs in the folders you add appear here. You can also drag them in from another app.")
                                : tr("Your saved and liked songs, albums, artists and playlists appear here once your account is connected."),
                            actionText: local ? tr("Add Folder") : tr("Connect Account"),
                            actionSymbol: local ? "create_new_folder" : "login"
                        ) {
                            if local {
                                folderPickerPresented = true
                            } else {
                                ui.openSettings("account")
                            }
                        }
                        .frame(maxWidth: 420)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    }
                }
                .padding(.horizontal, margin)
                .padding(.top, Appearance.sizes.topBarHeight + 24)
                .padding(.bottom, Appearance.sizes.playerBarClearance)
                .overscrollStretch()
            }
            .coordinateSpace(name: "playlistsScroll")

            if pinnedOnly && app.library.pinnedPlaylists.isEmpty {
                EmptyState(
                    symbol: "push_pin",
                    title: tr("No Pinned Playlists"),
                    description: tr("Touch and hold a playlist to pin it here.")
                )
                .transition(.pageReveal(still))
            }
        }
        .offeredWidth { containerWidth = $0 }
        .musicPicker(
            folderPresented: $folderPickerPresented,
            filesPresented: $filePickerPresented,
            playlistID: nil
        )
        .fileImporter(
            isPresented: $m3uImporterPresented,
            allowedContentTypes: Self.m3uTypes,
            allowsMultipleSelection: false
        ) { result in
            guard case let .success(urls) = result, let url = urls.first else { return }
            Task { @MainActor in
                let outcome = await app.library.importM3uPlaylist(from: url, localOnly: local)
                if let error = outcome.error {
                    ui.toast(error)
                } else if let created = outcome.playlist {
                    if outcome.unmatchedCount > 0 {
                        ui.toast(tr("Imported %1 songs into “%2” (%3 unmatched)",
                                    outcome.importedCount, created.title, outcome.unmatchedCount))
                    } else {
                        ui.toast(tr("Imported %1 songs into “%2”", outcome.importedCount, created.title))
                    }
                    ui.open(.playlist(created))
                } else {
                    ui.toast(tr("Could not import the playlist."))
                }
            }
        }
        #if canImport(UIKit)
        .sheet(
            isPresented: Binding(
                get: { exportedM3uURL != nil },
                set: { if !$0 { exportedM3uURL = nil } }
            )
        ) {
            if let url = exportedM3uURL {
                PlaylistsM3uExportSheet(url: url)
            }
        }
        #endif
        .onAppear {
            if smart {
                app.smartPlaylists.refresh()
            }
        }
    }

    private var newPlaylistTile: some View {
        VStack(alignment: .leading, spacing: 8) {
            RippleButton(
                radius: Appearance.sizes.artworkRadius,
                background: colors.surfaceContainerHigh,
                hoverBackground: colors.surfaceContainerHighest
            ) {
                if local {
                    ui.dialog = .newLocalPlaylist(first: nil)
                } else if smart {
                    ui.dialog = .smartPlaylist(id: nil, template: nil)
                } else {
                    ui.beginCreatePlaylist(signedIn: app.library.signedIn)
                }
            } label: {
                // the circle in the middle of the tile, the words 10 below it
                ZStack {
                    Circle()
                        .fill(colors.primaryContainer)
                        .frame(width: 44, height: 44)
                    Symbol("add", size: 26, color: colors.onPrimaryContainer)
                }
                .frame(width: tileSize, height: tileSize)
                .overlay(alignment: .top) {
                    StyledText(
                        smart ? tr("New Smart Playlist") : tr("New Playlist"),
                        weight: .semibold,
                        lines: nil
                    )
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: tileSize - 16)
                    .padding(.top, tileSize / 2 + 32)
                }
            }
            .frame(width: tileSize, height: tileSize)
        }
        .frame(width: tileSize)
    }
}

#if canImport(UIKit)
private struct PlaylistsM3uExportSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
