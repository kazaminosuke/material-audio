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

// how a song stands offline, small in its row: here by hand, here by itself,
// or on its way. clicked, it offers to keep it or to take it away.
IconButton {
    id: root

    required property song song
    required property int offlineState

    readonly property bool here: offlineState === Offline.Pinned || offlineState === Offline.Smart

    objectName: "offlineBadge"
    size: 28
    iconSize: 16
    alwaysFilled: here
    iconColor: offlineState === Offline.Pinned ? Appearance.colors.primary
        : offlineState === Offline.Failed ? Appearance.colors.error : Appearance.colors.onSurfaceVariant
    symbol: {
        switch (offlineState) {
        case Offline.Pinned: return "offline_pin"
        case Offline.Smart: return "offline_bolt"
        case Offline.Downloading: return "downloading"
        case Offline.Paused: return "pause_circle"
        case Offline.Failed: return "error"
        default: return "schedule"
        }
    }
    tooltip: {
        const details = Offline.revision >= 0 ? Offline.details(song.uri) : ""
        const name = offlineState === Offline.Pinned ? qsTr("Saved offline")
            : offlineState === Offline.Smart ? qsTr("Saved automatically") : ""
        return Format.joined([name, details], " · ")
    }
    onClicked: menu.popupAt(root, 0, root.height + 4)

    MenuLoader {
        id: menu
        sourceComponent: StyledMenu {
            StyledMenuItem {
                visible: root.offlineState === Offline.Smart
                height: visible ? implicitHeight : 0
                text: qsTr("Always Keep Offline")
                symbol: "push_pin"
                onTriggered: Offline.save(root.song)
            }
            StyledMenuItem {
                visible: root.offlineState === Offline.Failed
                height: visible ? implicitHeight : 0
                text: qsTr("Try Again")
                symbol: "refresh"
                onTriggered: Offline.save(root.song)
            }
            StyledMenuItem {
                visible: root.offlineState !== Offline.None
                height: visible ? implicitHeight : 0
                text: root.here ? qsTr("Remove from Offline") : qsTr("Cancel Download")
                symbol: root.here ? "delete" : "close"
                destructive: root.here
                onTriggered: Offline.remove(root.song)
            }
        }
    }
}
