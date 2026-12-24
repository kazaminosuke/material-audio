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

import QtQuick
import Swiftify

// a field for something that is not to be read over a shoulder: what is typed
// or pasted shows as dots.
Rectangle {
    id: root

    property alias text: input.text
    property alias inputItem: input
    property string placeholder
    signal accepted()

    implicitWidth: 280
    implicitHeight: 48
    radius: Appearance.rounding.verySmall
    color: "transparent"
    border.width: input.activeFocus ? 2 : 1
    border.color: input.activeFocus ? Appearance.colors.primary : Appearance.colors.outline

    TextInput {
        id: input
        anchors.fill: parent
        anchors.leftMargin: 16
        anchors.rightMargin: 16
        verticalAlignment: TextInput.AlignVCenter
        echoMode: TextInput.Password
        clip: true
        selectByMouse: true
        activeFocusOnTab: true
        color: Appearance.colors.onSurface
        selectionColor: Appearance.colors.primary
        selectedTextColor: Appearance.colors.onPrimary
        font.family: Appearance.fontFamily
        font.pixelSize: Appearance.fontSize.small
        Accessible.name: root.placeholder
        onAccepted: root.accepted()

        StyledText {
            anchors.fill: parent
            verticalAlignment: Text.AlignVCenter
            visible: input.length === 0 && input.preeditText.length === 0
            text: root.placeholder
            elide: Text.ElideRight
            color: Appearance.colors.onSurfaceVariant
        }
    }
}
