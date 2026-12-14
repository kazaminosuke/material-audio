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
import QtQuick.Controls.Basic
import Swiftify

// Playing Next (QueuePanel): the current song, then what follows. clicking a
// row jumps to it.
Item {
    id: root

    property MaterialScheme scheme: Appearance.colors
    /// what is left of the current song, then everything after it, to the minute
    readonly property real remainingMs: Player.upNext.totalDurationMs
        + (Player.hasSong ? Math.max(0, (Player.durationMs > 0 ? Player.durationMs : Player.currentSong.durationMs) - Player.positionMs) : 0)
    readonly property int remainingMinutes: Math.ceil(remainingMs / 60000)
    readonly property string queueSummary: {
        if (Player.upNext.count === 0) return ""
        const parts = [Format.songCount(Player.upNext.count), Format.totalDuration(remainingMinutes * 60000)]
        // a paused queue has no end to name
        if (Player.playing && remainingMinutes > 0) {
            const end = new Date(Date.now() + remainingMinutes * 60000)
            parts.push(qsTr("ends at %1").arg(end.toLocaleTimeString(Format.locale, Locale.ShortFormat)))
        }
        return Format.joined(parts, "  ·  ")
    }

    StyledText {
        id: queueHeading
        x: 18
        y: 16
        text: qsTr("Queue")
        font.pixelSize: Appearance.fontSize.normal
        font.weight: Font.DemiBold
        color: root.scheme.onSurfaceVariant
    }

    ListView {
        id: list
        objectName: "queueList"
        anchors.fill: parent
        anchors.topMargin: queueHeading.y + queueHeading.height + 10
        leftMargin: 12
        rightMargin: 12
        bottomMargin: 20
        clip: true
        model: Player.upNext
        spacing: 2
        reuseItems: true
        ScrollBar.vertical: StyledScrollBar {}

        OverscrollStretch { target: list }

        header: Column {
            width: list.width - list.leftMargin - list.rightMargin
            spacing: 8

            StyledText {
                Reveal.shown: Player.hasSong
                leftPadding: 6
                text: qsTr("Now Playing")
                font.pixelSize: Appearance.fontSize.smaller
                font.weight: Font.Bold
                color: root.scheme.onSurfaceVariant
            }
            QueueRow {
                width: parent.width
                Reveal.shown: Player.hasSong
                entry: ({song: Player.currentSong})
                current: true
                scheme: root.scheme
            }
            Item {
                width: parent.width
                implicitHeight: upNextLabel.implicitHeight
                Reveal.shown: Player.upNext.count > 0

                StyledText {
                    id: upNextLabel
                    leftPadding: 6
                    topPadding: 8
                    bottomPadding: 2
                    text: qsTr("Up Next")
                    font.pixelSize: Appearance.fontSize.smaller
                    font.weight: Font.Bold
                    color: root.scheme.onSurfaceVariant
                }
                // how long the queue runs, and when it ends while playing
                // (RiMusic's queue total time)
                StyledText {
                    objectName: "queueSummary"
                    anchors.left: upNextLabel.right
                    anchors.leftMargin: 12
                    anchors.right: parent.right
                    anchors.rightMargin: 6
                    anchors.baseline: upNextLabel.baseline
                    horizontalAlignment: Text.AlignRight
                    elide: Text.ElideRight
                    text: root.queueSummary
                    font.pixelSize: Appearance.fontSize.smaller
                    color: root.scheme.onSurfaceVariant
                }
            }
            ManualQueueBar {
                width: parent.width
                scheme: root.scheme
            }
        }

        delegate: QueueRow {
            id: row
            required property int index
            objectName: "queueRow_" + index
            width: list.width - list.leftMargin - list.rightMargin
            required property var model
            entry: model
            readonly property bool manual: Player.isManuallyQueued(model.song)
            Accessible.description: manual ? qsTr("Added by you") : ""
            scheme: root.scheme
            opacity: dropMarker.from === index ? 0.55 : 1.0
            onClicked: Player.playFromQueue(model.song)

            Rectangle {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                width: 3
                height: row.height * 0.56
                radius: 1.5
                color: root.scheme.primary
                visible: row.manual
            }

            DragHandler {
                acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                grabPermissions: PointerHandler.CanTakeOverFromItems
                enabled: Player.upNext.count > 1
                target: null
                yAxis.enabled: true
                xAxis.enabled: false
                dragThreshold: 6
                onActiveChanged: {
                    if (active) dropMarker.startDrag(row, row.index, row.model.song)
                    else dropMarker.finishDrag()
                }
                onCentroidChanged: if (active) dropMarker.updateDrag(row, centroid.position)
            }
        }

        QueueDropMarker {
            id: dropMarker
            objectName: "queueDropMarker"
            view: list
            color: root.scheme.primary
        }

        // the rows slide to their new places when the queue steps on, a song
        // is added or a row is dragged elsewhere. only the rows in sight take
        // part, and they only move: nothing fades, since a row given back for
        // reuse halfway through a fade would keep its opacity. reduced motion
        // puts rows straight in their places
        displaced: Transition {
            enabled: !Appearance.reduceMotion
            NumberAnimation {
                property: "y"
                duration: Appearance.motion(300)
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Appearance.curves.expressiveDefaultSpatial
            }
        }
        move: Transition {
            enabled: !Appearance.reduceMotion
            NumberAnimation {
                property: "y"
                duration: Appearance.motion(300)
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Appearance.curves.expressiveDefaultSpatial
            }
        }
    }

    EmptyState {
        anchors.centerIn: parent
        anchors.verticalCenterOffset: 40
        width: parent.width - 32
        Reveal.shown: Player.upNext.count === 0
        symbol: "queue_music"
        title: qsTr("Queue Empty")
        description: UiState.catchphrase
    }
}
