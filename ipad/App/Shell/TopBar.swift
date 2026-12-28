// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// The Material top app bar: back, the open playlist's actions, a search field,
/// and the playback menu. It has no background: the pages scroll up under it,
/// and each button sits on a shape of its own (qml/shell/TopBar.qml).
struct TopBar: View {
    var searchFocusTrigger = 0

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still

    @State private var editingSearch = false
    @State private var overflowFrame: CGRect = .zero
    @State private var moreFrame: CGRect = .zero
    @State private var sortFrame: CGRect = .zero
    @State private var folderPickerPresented = false
    @State private var filePickerPresented = false

    private var selectedPlaylist: Card? {
        if case let .playlist(card) = ui.page { return card }
        return nil
    }

    private var onPlaylist: Bool { selectedPlaylist != nil }
    private var onSavedSongs: Bool { ui.page == .savedSongs || ui.page == .likedSongs }
    private var searching: Bool { ui.page == .search }
    private var showsSearch: Bool { searching || onPlaylist || onSavedSongs }

    private var currentCollection: CollectionModel? {
        guard onPlaylist || onSavedSongs else { return nil }
        return app.library.collection(ui.page)
    }

    private var playlistEditable: Bool {
        guard let card = selectedPlaylist else { return false }
        return app.library.canEdit(card)
    }

    private var playlistLink: URL? {
        guard let card = selectedPlaylist else { return nil }
        return app.library.shareLink(for: card)
    }

    private var searchPlaceholder: String {
        if searching { return tr("Search YouTube Music") }
        if onSavedSongs { return tr("Find in Songs") }
        return tr("Find in Playlist")
    }

    private var searchBinding: Binding<String> {
        Binding(
            get: {
                if searching { return app.search.query }
                return currentCollection?.filterQuery ?? ""
            },
            set: { newValue in
                if searching {
                    app.search.query = newValue
                } else {
                    currentCollection?.filterQuery = newValue
                }
            }
        )
    }

    private func newPlaylist() {
        guard let card = selectedPlaylist else {
            ui.beginCreatePlaylist(signedIn: app.library.signedIn)
            return
        }
        if card.isLocal {
            ui.dialog = .newLocalPlaylist(first: nil)
        } else if card.isSmart {
            ui.dialog = .smartPlaylist(id: nil, template: nil)
        } else {
            ui.beginCreatePlaylist(signedIn: app.library.signedIn)
        }
    }

    private func editPlaylist() {
        guard let card = selectedPlaylist else { return }
        if card.isSmart {
            ui.dialog = .smartPlaylist(id: card.id, template: nil)
        } else {
            ui.dialog = .editPlaylist(card)
        }
    }

    private func moreMenuEntries() -> [MenuEntry] {
        guard let card = selectedPlaylist else { return [] }
        var entries: [MenuEntry] = [
            .item(MenuItem(
                text: tr("New Playlist"),
                symbol: "add",
                action: { newPlaylist() }
            )),
        ]
        if playlistEditable || card.isSmart {
            entries.append(.item(MenuItem(
                text: tr("Edit Playlist"),
                symbol: "edit",
                action: { editPlaylist() }
            )))
        }
        if card.isLocal {
            entries.append(.item(MenuItem(
                text: tr("Add Tracks…"),
                symbol: "playlist_add",
                action: { filePickerPresented = true }
            )))
            entries.append(.item(MenuItem(
                text: tr("Add a Folder…"),
                symbol: "create_new_folder",
                action: { folderPickerPresented = true }
            )))
        }
        if let link = playlistLink {
            entries.append(.item(MenuItem(
                text: tr("Copy Link"),
                symbol: "link",
                action: {
                    UIPasteboard.general.string = link.absoluteString
                    ui.toast(tr("Playlist link copied"))
                }
            )))
        }
        entries.append(.item(MenuItem(
            text: tr("Playback Profile"),
            symbol: "tune",
            action: {
                ui.dialog = .playbackProfile(id: "playlist:\(card.id)", name: card.title)
            }
        )))
        if playlistEditable || card.isSmart {
            entries.append(.separator)
            entries.append(.item(MenuItem(
                text: tr("Delete Playlist"),
                symbol: "delete",
                destructive: true,
                action: { ui.dialog = .deletePlaylist(card) }
            )))
        }
        return entries
    }

    private func sortMenuEntries() -> [MenuEntry] {
        guard let collection = currentCollection else { return [] }
        let choices: [(label: String, order: CollectionModel.SortOrder)] = [
            (tr("Playlist Order"), .playlist),
            (tr("Title"), .title),
            (tr("Artist"), .artist),
            (tr("Album"), .album),
            (tr("Time"), .duration),
        ]
        return choices.map { choice in
            let isCurrent = collection.sortOrder == choice.order
            return .item(MenuItem(
                text: choice.label,
                trailingSymbol: isCurrent ? (collection.sortReversed ? "arrow_downward" : "arrow_upward") : "",
                checked: isCurrent,
                action: { collection.toggleSort(choice.order) }
            ))
        }
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let compact = width < 600
            let buttonSize: CGFloat = width < 420 ? 26 : (compact ? 34 : 46)
            let rightInset: CGFloat = 12
            let rightSpacing: CGFloat = 4
            let rightControlsWidth = buttonSize * 2 + rightSpacing
            let searchLeftEdge = 12 + buttonSize + 8
            let searchRightEdge = width - rightInset - rightControlsWidth - 8
            let actionCount: CGFloat = {
                guard onPlaylist, let card = selectedPlaylist else { return 0 }
                var count: CGFloat = 3 // new, more, sort
                if playlistEditable || card.isSmart { count += 1 }
                if playlistLink != nil { count += 1 }
                return count
            }()
            let actionsWidth = onPlaylist
                ? actionCount * buttonSize + max(0, actionCount - 1) * (compact ? 0 : 2)
                : 0
            let reservedSearchWidth = max(
                40,
                min(340, searchRightEdge - searchLeftEdge - (onPlaylist ? actionsWidth + 8 : 0))
            )
            let expandedSearchWidth = max(40, min(340, searchRightEdge - searchLeftEdge))
            let searchWidth = showsSearch ? (editingSearch ? expandedSearchWidth : reservedSearchWidth) : 0

            ZStack(alignment: .leading) {
                // Back button
                ToolbarButton(
                    "arrow_back",
                    label: tr("Back"),
                    shape: "arrow",
                    shapeAngle: -90,
                    effect: .nudgeLeft,
                    size: buttonSize,
                    iconSize: compact ? 20 : 26,
                    turnsOnHover: false
                ) {
                    ui.goBack()
                }
                .disabled(!ui.canGoBack)
                .position(x: 12 + buttonSize / 2, y: geo.size.height / 2)

                // Playlist action buttons
                if onPlaylist, let card = selectedPlaylist {
                    HStack(spacing: compact ? 0 : 2) {
                        ToolbarButton(
                            "add",
                            label: tr("New Playlist"),
                            shape: "clover4",
                            effect: .spin,
                            size: buttonSize,
                            iconSize: compact ? 19 : 26
                        ) {
                            newPlaylist()
                        }

                        if playlistEditable || card.isSmart {
                            ToolbarButton(
                                "edit",
                                label: tr("Edit Playlist"),
                                shape: "puffy",
                                effect: .pop,
                                size: buttonSize,
                                iconSize: compact ? 19 : 26
                            ) {
                                editPlaylist()
                            }
                        }

                        if let link = playlistLink {
                            ToolbarButton(
                                "share",
                                label: tr("Copy Link"),
                                shape: "cookie6",
                                effect: .pop,
                                size: buttonSize,
                                iconSize: compact ? 19 : 26
                            ) {
                                UIPasteboard.general.string = link.absoluteString
                                ui.toast(tr("Playlist link copied"))
                            }
                        }

                        ToolbarButton(
                            "more_horiz",
                            label: tr("More"),
                            shape: "sunny",
                            effect: .pop,
                            size: buttonSize,
                            iconSize: compact ? 19 : 26
                        ) {
                            ui.popup(moreMenuEntries(), at: moreFrame)
                        }
                        .background(frameReader($moreFrame))

                        ToolbarButton(
                            "sort",
                            label: tr("Sort Options"),
                            shape: "flower",
                            effect: .pop,
                            size: buttonSize,
                            iconSize: compact ? 19 : 26
                        ) {
                            ui.popup(sortMenuEntries(), at: sortFrame)
                        }
                        .background(frameReader($sortFrame))
                    }
                    .position(
                        x: max(searchLeftEdge, searchRightEdge - reservedSearchWidth - 8 - actionsWidth) + actionsWidth / 2,
                        y: geo.size.height / 2
                    )
                    .zIndex(1)
                }

                // Search / Filter field with frosted pill backdrop while focused
                if showsSearch {
                    ZStack {
                        if editingSearch {
                            Capsule(style: .circular)
                                .fill(colors.layer1)
                                .overlay(Capsule(style: .circular).fill(.ultraThinMaterial))
                                .overlay(Capsule(style: .circular).fill(colors.surfaceContainerHighest.opacity(0.18)))
                                .frame(height: 40)
                        }

                        SearchField(
                            text: searchBinding,
                            placeholder: searchPlaceholder,
                            editing: $editingSearch,
                            accepted: {
                                if searching && app.search.isLink, let destination = app.search.link {
                                    ui.open(destination)
                                } else if searching {
                                    app.search.commit()
                                }
                            }
                        )
                    }
                    .frame(width: searchWidth, height: 40)
                    .position(x: searchRightEdge - searchWidth / 2, y: geo.size.height / 2)
                    .zIndex(editingSearch ? 9 : 2)
                    .animation(still.performance ? nil : Motion.small, value: editingSearch)
                }

                // Right controls: song recognition & overflow playback menu
                HStack(spacing: rightSpacing) {
                    ToolbarButton(
                        "mic",
                        label: tr("Recognize Song"),
                        shape: "sunny",
                        effect: .pop,
                        size: buttonSize,
                        iconSize: compact ? 20 : 26
                    ) {
                        ui.dialog = .recognizeSong
                    }

                    ToolbarButton(
                        "more_vert",
                        label: tr("Playback"),
                        shape: "cookie9",
                        effect: .spin,
                        size: buttonSize,
                        iconSize: compact ? 20 : 26
                    ) {
                        ui.popup(PlaybackMenu.entries(app: app, ui: ui), at: overflowFrame)
                    }
                    .background(frameReader($overflowFrame))
                }
                .position(x: width - rightInset - rightControlsWidth / 2, y: geo.size.height / 2)
                .zIndex(3)
            }
        }
        .frame(height: Appearance.sizes.topBarHeight)
        .musicPicker(
            folderPresented: $folderPickerPresented,
            filesPresented: $filePickerPresented,
            playlistID: selectedPlaylist?.isLocal == true ? selectedPlaylist?.id : nil
        )
        .onChange(of: searchFocusTrigger) { _, _ in
            if showsSearch {
                editingSearch = true
            }
        }
    }

    private func frameReader(_ target: Binding<CGRect>) -> some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { target.wrappedValue = geo.frame(in: UiState.space) }
                .onChange(of: geo.frame(in: UiState.space)) { _, rect in
                    target.wrappedValue = rect
                }
        }
    }
}
