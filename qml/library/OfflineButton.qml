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
import Swiftify

// keeps all of an album, a playlist or a podcast offline: how far that has
// come while it goes on, and a menu to pause it, stop it or take it all away.
HeroButton {
    id: root

    required property SongListModel songs
    /// which list it is: `songs` may be filled with another one
    property string collection
    /// more of the list is still to be loaded: it is, once it is wanted
    property bool hasMore: false
    property bool loadingMore: false
    signal loadMore()

    readonly property var summary: Offline.revision >= 0 && songs.count >= 0 ? Offline.summary(songs) : null
    readonly property int total: summary?.total ?? 0
    readonly property int kept: summary?.kept ?? 0
    readonly property int waiting: summary?.waiting ?? 0
    readonly property int paused: summary?.paused ?? 0
    readonly property int failed: summary?.failed ?? 0
    readonly property bool complete: total > 0 && kept === total && !hasMore
    /// the rest of the list is kept too as it comes in
    property bool following: false
    /// how much there was when more was asked for
    property int followedCount: -1

    onCollectionChanged: following = false

    function save() {
        following = hasMore
        followedCount = -1
        Offline.saveAll(songs)
        if (following && !loadingMore) {
            Qt.callLater(follow)
        }
    }
    function follow() {
        if (!following) {
            return
        }
        Offline.saveAll(songs)
        // a page that brought nothing, as with no connection, is the last
        if (!hasMore || (!loadingMore && songs.count === followedCount)) {
            following = false
        } else if (!loadingMore) {
            followedCount = songs.count
            loadMore()
        }
    }

    objectName: "offlineButton"
    visible: Offline.available && total > 0
    variant: complete ? TextButton.Filled : TextButton.Tonal
    symbol: complete ? "offline_pin" : waiting > 0 ? "downloading" : paused > 0 ? "pause" : failed > 0 ? "error" : "download"
    text: complete ? qsTr("Saved Offline")
        : waiting > 0 ? qsTr("%1 of %2").arg(kept).arg(total)
        : paused > 0 ? qsTr("Paused at %1 of %2").arg(kept).arg(total)
        : failed > 0 ? qsTr("%1 not saved").arg(failed)
        : qsTr("Save Offline")
    onClicked: {
        if (complete || waiting > 0 || paused > 0 || failed > 0) {
            menu.popupAt(root, 0, root.height + 6)
        } else {
            save()
        }
    }
    onLoadingMoreChanged: if (!loadingMore) Qt.callLater(follow)

    // how much of the list is here, along the button's foot
    Rectangle {
        objectName: "offlineProgress"
        x: root.height / 2
        y: root.height - height - 5
        visible: root.waiting + root.paused > 0
        width: Math.max(0, root.width - root.height) * (root.progressNow)
        height: 3
        radius: height / 2
        color: root.scheme.primary

        Behavior on width {
            NumberAnimation { duration: Appearance.duration(300); easing.type: Easing.OutCubic }
        }
    }
    readonly property real progressNow: waiting + paused > 0 && Offline.progressRevision >= 0
        ? (Offline.summary(songs).progress ?? 0) : 0

    MenuLoader {
        id: menu
        sourceComponent: StyledMenu {
            objectName: "offlineMenu"

            StyledMenuItem {
                visible: root.kept + root.waiting + root.paused + root.failed < root.total || root.hasMore
                height: visible ? implicitHeight : 0
                text: qsTr("Save the Rest Offline")
                symbol: "download"
                onTriggered: root.save()
            }
            StyledMenuItem {
                visible: root.waiting > 0
                height: visible ? implicitHeight : 0
                text: qsTr("Pause Downloads")
                symbol: "pause"
                onTriggered: {
                    root.following = false
                    Offline.pause(root.songs)
                }
            }
            StyledMenuItem {
                visible: root.paused + root.failed > 0
                height: visible ? implicitHeight : 0
                text: root.paused > 0 ? qsTr("Resume Downloads") : qsTr("Try Again")
                symbol: root.paused > 0 ? "play_arrow" : "refresh"
                onTriggered: Offline.resume(root.songs)
            }
            StyledMenuItem {
                visible: root.waiting + root.paused + root.failed > 0
                height: visible ? implicitHeight : 0
                text: qsTr("Cancel Downloads")
                symbol: "close"
                onTriggered: {
                    root.following = false
                    Offline.cancel(root.songs)
                }
            }
            StyledMenuItem {
                visible: root.kept > 0
                height: visible ? implicitHeight : 0
                text: qsTr("Remove All from Offline")
                symbol: "delete"
                destructive: true
                onTriggered: {
                    root.following = false
                    Offline.removeAll(root.songs)
                }
            }
        }
    }
}
