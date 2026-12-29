/*
 * Swiftify, a spotify player for desktop
 * Copyright (C) 2026  shred0s
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Templates as T
import Swiftify

// SongOptionsContent: save, go to album or artist, queue, and add to
// or remove from a playlist. one instance per window, opened by a button or right-click.
// a file of the person's own is nothing spotify knows: it queues, shows
// where it is kept, and goes in playlists made on this computer.
StyledMenu {
    id: root

    property song song
    property song emptySong
    property bool allowsPlaylistRemoval: false
    property string removalPlaylistId: ""
    property bool queueActions: false
    property bool canMoveQueueUp: false
    property bool canMoveQueueDown: false
    readonly property bool saved: Library.savedRevision >= 0 && Library.isSaved(song.uri)
    property var editablePlaylists: []
    readonly property int offlineState: Offline.revision >= 0 ? Offline.state(song.uri) : Offline.None
    readonly property bool local: song.isLocalFile
    readonly property var artistItems: song.artistItems
    readonly property bool multipleArtists: !local && artistItems.length > 1
    readonly property bool canRemove: allowsPlaylistRemoval && removalPlaylistId.length > 0
                                     && Library.selectedPlaylistId === removalPlaylistId && Library.selectedPlaylistEditable
                                     && (!song.youtubeMusic || song.playlistOccurrenceKnown)

    readonly property StyledMenu artistsMenu: StyledMenu {
        id: artistsSubMenu
        objectName: "songArtistsSubMenu"
        title: qsTr("Go to Artist")

        Instantiator {
            model: root.artistItems

            StyledMenuItem {
                id: artistItem
                required property var modelData
                text: modelData.name
                symbol: "person"
                onTriggered: UiState.selectArtist(artistItem.modelData)
            }

            onObjectAdded: (index, object) => artistsSubMenu.insertItem(index, object as StyledMenuItem)
            onObjectRemoved: (index, object) => artistsSubMenu.removeItem(object as StyledMenuItem)
        }
    }

    function syncArtistsMenu() {
        let existing = -1
        for (let i = 0; i < count; ++i) {
            if (menuAt(i) === artistsMenu) {
                existing = i
                break
            }
        }
        if (multipleArtists && existing < 0) {
            let at = count
            for (let i = 0; i < count; ++i) {
                if (itemAt(i) === singleArtistItem) {
                    at = i + 1
                    break
                }
            }
            insertMenu(at, artistsMenu)
            const entry = itemAt(at) as StyledMenuItem
            if (entry) {
                entry.objectName = "goToArtistSubMenuItem"
                entry.symbol = "person"
            }
        } else if (!multipleArtists && existing >= 0) {
            if (artistsMenu.visible) {
                artistsMenu.close()
            }
            const stale = itemAt(existing)
            if (stale) {
                stale.objectName = ""
            }
            takeMenu(existing)
        }
    }

    onMultipleArtistsChanged: syncArtistsMenu()
    Component.onCompleted: syncArtistsMenu()

    Connections {
        target: Library
        enabled: root.allowsPlaylistRemoval
        function onDestinationChanged() {
            if (Library.selectedPlaylistId !== root.removalPlaylistId) {
                root.allowsPlaylistRemoval = false
            }
        }
        function onSelectedPlaylistChanged() {
            if (!Library.selectedPlaylistEditable) {
                root.allowsPlaylistRemoval = false
            }
        }
    }

    property Item currentAnchor
    readonly property Item popupAnchor: Item {}
    onClosed: currentAnchor = null

    function openFor(target: song, allowsRemoval: bool, fromQueue: bool, anchor: Item) {
        if (anchor && visible && currentAnchor === anchor && song.instanceId === target.instanceId) {
            close()
            return
        }
        // Song equality only considers the occurrence ID. A repeated open
        // must still refresh tags and YouTube Music playlist permissions.
        if (song.instanceId === target.instanceId) {
            song = emptySong
        }
        song = target
        removalPlaylistId = allowsRemoval ? Library.selectedPlaylistId : ""
        allowsPlaylistRemoval = allowsRemoval
        queueActions = fromQueue
        canMoveQueueUp = fromQueue && Player.canMoveQueuedSong(target, -1)
        canMoveQueueDown = fromQueue && Player.canMoveQueuedSong(target, 1)
        editablePlaylists = target.isLocalFile ? LocalFiles.playlistChoices() : Library.editablePlaylists()
        currentAnchor = anchor
        const list = contentItem as ListView
        if (list) {
            list.forceLayout()
        }
        if (!anchor || !anchor.parent) {
            // A previous button opening changed the menu's parent.
            if (popupAnchor.parent) {
                parent = popupAnchor.parent
            }
            closePolicy = T.Popup.CloseOnEscape | T.Popup.CloseOnPressOutside
            popup()
            return
        }

        // Snapshot the full button rect, including viewport zoom but not the
        // button's own spring. Its second tap toggles the menu rather than
        // triggering outside-dismiss followed by another open.
        const host = anchor.Window.window ? anchor.Window.window.contentItem : anchor.parent
        const rect = anchor.parent.mapToItem(host, anchor.x, anchor.y, anchor.width, anchor.height)
        popupAnchor.parent = host
        popupAnchor.x = rect.x
        popupAnchor.y = rect.y
        popupAnchor.width = rect.width
        popupAnchor.height = rect.height
        closePolicy = T.Popup.CloseOnEscape | T.Popup.CloseOnPressOutsideParent
        popup(popupAnchor, 0, rect.height)
    }

    StyledMenuItem {
        id: saveItem
        visible: !root.local && (!root.song.youtubeMusic || Library.youtubeSignedIn)
        height: visible ? implicitHeight : 0
        text: root.song.youtubeMusic
            ? (root.saved ? qsTr("Remove from Library") : qsTr("Save to Library"))
            : (root.saved ? qsTr("Remove from Songs") : qsTr("Save to Songs"))
        symbol: root.saved ? "star" : "star"
        onTriggered: {
            if (!root.saved) {
                UiState.burst(saveItem, "hearts")
            }
            Library.toggleSaved(root.song)
        }
    }
    StyledMenuItem {
        readonly property bool liked: Library.savedRevision >= 0 && Library.isLiked(root.song.uri)
        visible: root.song.youtubeMusic && Library.youtubeSignedIn
        height: visible ? implicitHeight : 0
        text: liked ? qsTr("Remove Like") : qsTr("Like Song")
        symbol: "thumb_up"
        onTriggered: Library.toggleLiked(root.song)
    }
    StyledMenuItem {
        readonly property bool disliked: Library.savedRevision >= 0 && Library.isDisliked(root.song.uri)
        visible: root.song.youtubeMusic && Library.youtubeSignedIn
        height: visible ? implicitHeight : 0
        text: disliked ? qsTr("Remove Dislike") : qsTr("Dislike Song")
        symbol: "thumb_down"
        onTriggered: Library.toggleDisliked(root.song)
    }
    StyledMenuItem {
        objectName: "offlineSaveItem"
        visible: Offline.available && Offline.canKeep(root.song) && root.offlineState !== Offline.Pinned
                 && (root.offlineState === Offline.None || root.offlineState === Offline.Smart || root.offlineState === Offline.Failed)
        height: visible ? implicitHeight : 0
        text: root.offlineState === Offline.Smart ? qsTr("Always Keep Offline") : qsTr("Save Offline")
        symbol: root.offlineState === Offline.Smart ? "push_pin" : "download"
        onTriggered: Offline.save(root.song)
    }
    StyledMenuItem {
        objectName: "offlineRemoveItem"
        readonly property bool here: root.offlineState === Offline.Pinned || root.offlineState === Offline.Smart
        visible: Offline.available && root.offlineState !== Offline.None
        height: visible ? implicitHeight : 0
        text: here ? qsTr("Remove from Offline") : qsTr("Cancel Download")
        symbol: here ? "delete" : "close"
        onTriggered: Offline.remove(root.song)
    }
    StyledMenuItem {
        visible: root.local
        height: visible ? implicitHeight : 0
        text: qsTr("Edit Info…")
        symbol: "edit_note"
        onTriggered: UiState.editLocalTrackRequested(root.song)
    }
    StyledMenuItem {
        visible: root.local
        height: visible ? implicitHeight : 0
        text: App.macOS ? qsTr("Show in Finder") : qsTr("Show in Folder")
        symbol: "folder_open"
        onTriggered: App.openUrl(root.song.uri.substring(0, root.song.uri.lastIndexOf("/")))
    }
    StyledMenuSeparator {
        visible: !root.local
        height: visible ? implicitHeight : 0
    }
    StyledMenuItem {
        visible: !root.local && root.song.albumName.length > 0
        height: visible ? implicitHeight : 0
        text: qsTr("Go to Album")
        symbol: "album"
        onTriggered: UiState.goToAlbum(root.song)
    }
    StyledMenuItem {
        id: singleArtistItem
        objectName: "goToArtistItem"
        visible: !root.local && !root.multipleArtists && (root.song.artists.length > 0 || root.artistItems.length > 0)
        height: visible ? implicitHeight : 0
        text: qsTr("Go to Artist")
        symbol: "person"
        onTriggered: {
            if (root.artistItems.length === 1) {
                UiState.selectArtist(root.artistItems[0])
            } else {
                UiState.goToArtist(root.song)
            }
        }
    }
    StyledMenuItem {
        visible: !root.local && root.song.shareUrl.length > 0
        height: visible ? implicitHeight : 0
        text: qsTr("Copy Link")
        symbol: "link"
        onTriggered: {
            App.copyToClipboard(root.song.shareUrl)
            UiState.toastRequested(qsTr("Song link copied"))
        }
    }
    StyledMenuItem {
        visible: Library.page === Library.Page.History && Library.collectionBusy >= 0
                 && Library.canRemoveFromPlayHistory(root.song)
        height: visible ? implicitHeight : 0
        text: qsTr("Remove from History")
        symbol: "history_toggle_off"
        onTriggered: Library.removeFromPlayHistory(root.song)
    }
    StyledMenuItem {
        visible: root.song.youtubeMusic
        height: visible ? implicitHeight : 0
        text: qsTr("Start Radio")
        symbol: "radio"
        onTriggered: Library.startRadio(root.song)
    }
    StyledMenuItem {
        objectName: "lyricsToolsItem"
        visible: Player.hasSong && root.song.uri === Player.currentSong.uri && (Player.hasLyrics || Player.canAttachLyrics)
        height: visible ? implicitHeight : 0
        text: qsTr("Lyrics Tools…")
        symbol: "lyrics"
        onTriggered: UiState.lyricsToolsRequested()
    }
    StyledMenuSeparator {}
    StyledMenuItem {
        visible: !root.queueActions
        height: visible ? implicitHeight : 0
        text: qsTr("Play Next")
        symbol: "queue_play_next"
        onTriggered: Player.playNext(root.song)
    }
    StyledMenuItem {
        visible: !root.queueActions
        height: visible ? implicitHeight : 0
        text: qsTr("Add to Queue")
        symbol: "queue_music"
        onTriggered: Player.addToQueue(root.song)
    }
    StyledMenuItem {
        visible: !root.queueActions
        height: visible ? implicitHeight : 0
        text: qsTr("Play Last")
        symbol: "playlist_add"
        onTriggered: Player.playLast(root.song)
    }
    StyledMenuItem {
        visible: root.queueActions
        height: visible ? implicitHeight : 0
        enabled: root.canMoveQueueUp
        text: qsTr("Move Up")
        symbol: "arrow_upward"
        onTriggered: Player.moveQueuedSong(root.song, -1)
    }
    StyledMenuItem {
        visible: root.queueActions
        height: visible ? implicitHeight : 0
        enabled: root.canMoveQueueDown
        text: qsTr("Move Down")
        symbol: "arrow_downward"
        onTriggered: Player.moveQueuedSong(root.song, 1)
    }
    StyledMenuItem {
        visible: root.queueActions
        height: visible ? implicitHeight : 0
        text: qsTr("Remove from Queue")
        symbol: "remove"
        onTriggered: Player.removeQueuedSong(root.song)
    }

    StyledMenu {
        id: addMenu
        title: qsTr("Add to Playlist")

        Instantiator {
            model: root.editablePlaylists

            StyledMenuItem {
                id: playlistItem
                required property var modelData
                text: modelData.name
                onTriggered: {
                    UiState.burst(playlistItem, "playlist")
                    Library.addToPlaylist(root.song, playlistItem.modelData)
                }
            }

            onObjectAdded: (index, object) => addMenu.insertItem(index, object as StyledMenuItem)
            onObjectRemoved: (index, object) => addMenu.removeItem(object as StyledMenuItem)
        }

        // spotify's playlists hold spotify's songs, and a file starts a
        // playlist of files
        StyledMenuSeparator {
            visible: root.local && root.editablePlaylists.length > 0
            height: visible ? implicitHeight : 0
        }
        StyledMenuItem {
            visible: root.local
            height: visible ? implicitHeight : 0
            text: qsTr("New Playlist…")
            symbol: "add"
            onTriggered: UiState.createLocalPlaylistRequested(root.song)
        }
    }

    StyledMenuSeparator {
        visible: root.canRemove
        height: visible ? implicitHeight : 0
    }
    StyledMenuItem {
        objectName: "removeFromPlaylistItem"
        visible: root.canRemove
        enabled: root.canRemove
        height: visible ? implicitHeight : 0
        text: qsTr("Remove from Playlist")
        symbol: "delete"
        destructive: true
        onTriggered: if (root.canRemove) Library.removeFromSelectedPlaylist(root.song)
    }
}
