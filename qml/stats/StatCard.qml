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

// a part of the page in a card of its own, a heading over what it holds
Rectangle {
    id: card

    property string title
    property string symbol
    property string iconShape: "cookie9"
    property string note
    default property alias content: body.data

    width: parent ? parent.width : 0
    implicitHeight: body.y + body.implicitHeight + 20
    radius: 24
    color: Appearance.colors.surfaceContainer
    border.width: 0.75
    border.color: Qt.alpha(Appearance.colors.onSurface, 0.08)

    Row {
        id: heading
        x: 20
        y: 18
        spacing: 12

        ShapeIcon {
            anchors.verticalCenter: parent.verticalCenter
            size: 32
            iconSize: 18
            shape: card.iconShape
            symbol: card.symbol
        }
        StyledText {
            anchors.verticalCenter: parent.verticalCenter
            text: card.title
            font.pixelSize: Appearance.fontSize.larger
            font.weight: Font.Bold
        }
    }
    StyledText {
        anchors.right: parent.right
        anchors.rightMargin: 20
        anchors.verticalCenter: heading.verticalCenter
        width: Math.min(implicitWidth, card.width - heading.width - 60)
        text: card.note
        elide: Text.ElideRight
        horizontalAlignment: Text.AlignRight
        font.pixelSize: Appearance.fontSize.smaller
        color: Appearance.colors.onSurfaceVariant
    }
    Column {
        id: body
        x: 20
        y: heading.y + heading.height + 16
        width: card.width - 40
        spacing: 4
    }
}
