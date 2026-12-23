// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// Song options menu: save, like/dislike, go to album or artist, queue, and add
/// to or remove from a playlist (qml/library/SongOptionsMenu.qml).
@MainActor
enum SongOptionsMenu {
    static func entries(
        for song: Track,
        allowsPlaylistRemoval: Bool = false,
        removalPlaylist: Card? = nil,
        queueEntryID: Int? = nil,
        app: AppModel,
        ui: UiState
    ) -> [MenuEntry] {
        var items: [MenuEntry] = []
        let local = song.isLocalFile
        let isYouTube = song.videoID != nil
        let saved = app.library.isSaved(song)
        let queueActions = queueEntryID != nil

        let burstAtMenu: (String) -> Void = { kind in
            if ui.lastMenuCenter != .zero {
                ui.burst(kind, at: ui.lastMenuCenter)
            }
        }

        // Save / remove from library
        if !local && (!isYouTube || app.library.signedIn) {
            let text = isYouTube
                ? (saved ? tr("Remove from Library") : tr("Save to Library"))
                : (saved ? tr("Remove from Songs") : tr("Save to Songs"))
            items.append(.item(MenuItem(
                text: text,
                symbol: "star",
                action: {
                    if !saved { burstAtMenu("hearts") }
                    app.library.toggleSaved(song)
                }
            )))
        }

        // Like & Dislike (YouTube Music signed in)
        if isYouTube && app.library.signedIn {
            let liked = app.library.isLiked(song)
            items.append(.item(MenuItem(
                text: liked ? tr("Remove Like") : tr("Like Song"),
                symbol: "thumb_up",
                action: {
                    if !liked { burstAtMenu("hearts") }
                    app.library.toggleLiked(song)
                }
            )))

            let disliked = app.library.isDisliked(song)
            items.append(.item(MenuItem(
                text: disliked ? tr("Remove Dislike") : tr("Dislike Song"),
                symbol: "thumb_down",
                action: { app.library.toggleDisliked(song) }
            )))
        }

        // Local file actions
        if local {
            items.append(.item(MenuItem(
                text: tr("Edit Info…"),
                symbol: "edit_note",
                action: { ui.dialog = .editTrack(song) }
            )))
        }

        // Navigation, link, history, radio, lyrics tools
        if !local {
            if !items.isEmpty { items.append(.separator) }

            if !song.album.isEmpty && !song.albumID.isEmpty {
                items.append(.item(MenuItem(
                    text: tr("Go to Album"),
                    symbol: "album",
                    action: { ui.goToAlbum(of: song) }
                )))
            }

            if !song.artist.isEmpty && !song.artistID.isEmpty {
                items.append(.item(MenuItem(
                    text: tr("Go to Artist"),
                    symbol: "person",
                    action: { ui.goToArtist(of: song) }
                )))
            }

            if let shareURL = app.library.shareLink(for: song) {
                items.append(.item(MenuItem(
                    text: tr("Copy Link"),
                    symbol: "link",
                    action: {
                        UIPasteboard.general.string = shareURL.absoluteString
                        ui.toast(tr("Song link copied"))
                    }
                )))
            }

            if ui.page == .history {
                let historyCollection = app.library.collection(.history)
                if historyCollection.canRemoveFromHistory(song) {
                    items.append(.item(MenuItem(
                        text: tr("Remove from History"),
                        symbol: "history_toggle_off",
                        action: { historyCollection.removeFromHistory(song) }
                    )))
                }
            }

            if isYouTube {
                items.append(.item(MenuItem(
                    text: tr("Start Radio"),
                    symbol: "radio",
                    action: { app.library.startRadio(song) }
                )))
            }
        }

        if app.player.hasSong,
           app.player.current?.id == song.id,
           app.lyrics.has || app.lyrics.canAttach {
            items.append(.item(MenuItem(
                text: tr("Lyrics Tools…"),
                symbol: "lyrics",
                action: { ui.dialog = .lyricsTools }
            )))
        }

        if !items.isEmpty { items.append(.separator) }

        // Queue operations
        if let entryID = queueEntryID {
            items.append(.item(MenuItem(
                text: tr("Move Up"),
                symbol: "arrow_upward",
                enabled: app.player.canMoveQueued(entryID, by: -1),
                action: { app.player.moveQueued(entryID, by: -1) }
            )))
            items.append(.item(MenuItem(
                text: tr("Move Down"),
                symbol: "arrow_downward",
                enabled: app.player.canMoveQueued(entryID, by: 1),
                action: { app.player.moveQueued(entryID, by: 1) }
            )))
            items.append(.item(MenuItem(
                text: tr("Remove from Queue"),
                symbol: "remove",
                action: { app.player.removeQueued(entryID) }
            )))
        } else if !queueActions {
            items.append(.item(MenuItem(
                text: tr("Play Next"),
                symbol: "queue_play_next",
                action: { app.player.playNext(song) }
            )))
            items.append(.item(MenuItem(
                text: tr("Add to Queue"),
                symbol: "queue_music",
                action: { app.player.addToQueue(song) }
            )))
            items.append(.item(MenuItem(
                text: tr("Play Last"),
                symbol: "playlist_add",
                action: { app.player.playLast(song) }
            )))
        }

        // Add to Playlist submenu
        let editablePlaylists = local ? app.localFiles.playlists : app.library.editablePlaylists
        var submenu: [MenuEntry] = editablePlaylists.map { playlist in
            .item(MenuItem(
                text: playlist.title,
                action: {
                    burstAtMenu("playlist")
                    app.library.add(song, to: playlist)
                }
            ))
        }
        if local {
            if !submenu.isEmpty { submenu.append(.separator) }
            submenu.append(.item(MenuItem(
                text: tr("New Playlist…"),
                symbol: "add",
                action: { ui.dialog = .newLocalPlaylist(first: song) }
            )))
        } else if app.library.signedIn {
            if !submenu.isEmpty { submenu.append(.separator) }
            submenu.append(.item(MenuItem(
                text: tr("New Playlist…"),
                symbol: "add",
                action: { ui.dialog = .newPlaylist(first: song) }
            )))
        }
        if !submenu.isEmpty {
            items.append(.item(MenuItem(
                text: tr("Add to Playlist"),
                symbol: "playlist_add",
                submenu: submenu
            )))
        }

        // Remove from Playlist
        let targetPlaylist = removalPlaylist ?? ui.page.card
        let canRemove = allowsPlaylistRemoval
            && targetPlaylist != nil
            && targetPlaylist.map { app.library.canEdit($0) } == true
        if canRemove, let playlist = targetPlaylist {
            items.append(.separator)
            items.append(.item(MenuItem(
                text: tr("Remove from Playlist"),
                symbol: "delete",
                destructive: true,
                action: { app.library.remove(song, from: playlist) }
            )))
        }

        return items
    }
}
