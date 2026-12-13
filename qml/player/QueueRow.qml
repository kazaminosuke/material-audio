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

T.AbstractButton {
    id: root

    property song song
    // Song equality compares occurrence IDs. Read metadata from the live
    // model role, not a typed snapshot that ignores a later tag/cover edit.
    property var entry: ({song: root.song})
    property bool current: false
    property MaterialScheme scheme: Appearance.colors

    implicitHeight: 54
    hoverEnabled: true
    // click focus would let other mouse buttons grab and press it
    focusPolicy: Qt.TabFocus
    padding: 6
    leftPadding: 10
    rightPadding: 10
    enabled: !current

    background: Rectangle {
        radius: 10
        color: root.hovered ? root.scheme.layer1Hover : "transparent"
    }

    contentItem: Item {
        opacity: root.entry.song.isPlayable ? 1 : 0.38

        ArtworkImage {
            id: art
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            width: 42
            height: 42
            radius: 6
            source: root.entry.song.artworkUrl
        }

        Column {
            anchors.left: art.right
            anchors.leftMargin: 10
            anchors.right: options.visible ? options.left : parent.right
            anchors.rightMargin: 4
            anchors.verticalCenter: parent.verticalCenter
            spacing: 2

            StyledText {
                width: parent.width
                objectName: "queueRowTitle"
                text: root.entry.song.name
                elide: Text.ElideRight
                font.pixelSize: Appearance.fontSize.smallie
                font.weight: root.current ? Font.DemiBold : Font.Normal
                color: root.current ? root.scheme.primary : root.scheme.onSurface
            }
            StyledText {
                width: parent.width
                text: root.entry.song.artists
                elide: Text.ElideRight
                font.pixelSize: Appearance.fontSize.smaller
                color: root.scheme.onSurfaceVariant
            }
        }

        IconButton {
            id: options
            objectName: "queueMoreButton"
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            visible: !root.current
            size: 30
            iconSize: 18
            symbol: "more_horiz"
            scheme: root.scheme
            Accessible.name: qsTr("Queue options")
            Keys.onShortcutOverride: (event) => event.accepted = event.key === Qt.Key_Space
            onClicked: SongMenus.openQueue(root.entry.song, options)
        }
    }

    TapHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        acceptedButtons: Qt.RightButton
        enabled: !root.current
        onTapped: SongMenus.openQueue(root.entry.song, null)
    }

    HoverHandler {
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
    }
}
