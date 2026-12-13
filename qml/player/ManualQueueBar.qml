// SPDX-License-Identifier: GPL-3.0-or-later

pragma ComponentBehavior: Bound
import QtQuick
import Swiftify

// Always reachable by touch or Tab. The same accent marks each request,
// including requests dragged between ordinary playlist tracks.
Item {
    id: root
    required property MaterialScheme scheme

    visible: Player.manualQueueCount > 0
    implicitHeight: visible ? Math.max(label.implicitHeight, clearButton.implicitHeight) : 0

    StyledText {
        id: label
        anchors.left: parent.left
        anchors.leftMargin: 6
        anchors.right: clearButton.left
        anchors.rightMargin: 6
        anchors.verticalCenter: parent.verticalCenter
        text: Format.joined([qsTr("Added by you"), Format.songCount(Player.manualQueueCount)], "  ·  ")
        color: root.scheme.primary
        font.pixelSize: Appearance.fontSize.smaller
        font.weight: Font.DemiBold
        elide: Text.ElideRight
    }

    RippleButton {
        id: clearButton
        objectName: "clearManualQueue"
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        scheme: root.scheme
        text: qsTr("Clear")
        tooltip: qsTr("Clear manually added songs")
        Accessible.name: tooltip
        buttonRadius: Appearance.rounding.full
        leftPadding: 12
        rightPadding: 12
        Keys.onShortcutOverride: (event) => event.accepted = event.key === Qt.Key_Space
        onClicked: Player.clearManualQueue()
        contentItem: StyledText {
            text: clearButton.text
            color: root.scheme.primary
            font.pixelSize: Appearance.fontSize.smaller
            font.weight: Font.DemiBold
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
    }
}
