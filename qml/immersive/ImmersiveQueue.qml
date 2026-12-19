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

// Playing Next in the immersive player (FullscreenQueue): the playing song,
// then the rest. when the queue steps on, the rows follow one after another
// (StaggeredListMotion): each starts a little later than the one above, up to
// the twelfth, so the column arrives as a wave rather than a block.
Item {
    id: root

    property MaterialScheme scheme: PlayerStyle.darkScheme

    // StaggeredListMotion's numbers
    readonly property int settleMs: 420
    readonly property int stepMs: 30
    readonly property int depth: 12

    EmptyState {
        anchors.horizontalCenter: parent.horizontalCenter
        y: 80
        Reveal.shown: !Player.hasSong && Player.upNext.count === 0
        scheme: root.scheme
        symbol: "queue_music"
        title: qsTr("Queue Empty")
        description: UiState.catchphrase
    }

    ListView {
        id: list
        objectName: "immersiveQueueList"
        anchors.fill: parent
        Reveal.shown: Player.hasSong || Player.upNext.count > 0
        model: Player.upNext
        spacing: 10
        topMargin: 30
        bottomMargin: 30
        leftMargin: 8
        rightMargin: 8
        // the fade hides lines scrolled past the edge, the clip keeps them
        // from taking clicks meant for the top bar
        clip: true

        OverscrollStretch { target: list }

        layer.enabled: visible && width > 0 && height > 0
        layer.textureSize: Qt.size(Math.ceil(width * (Settings.zoom > 0 ? Settings.zoom : 1) * (Screen.devicePixelRatio > 0 ? Screen.devicePixelRatio : 1)),
                                   Math.ceil(height * (Settings.zoom > 0 ? Settings.zoom : 1) * (Screen.devicePixelRatio > 0 ? Screen.devicePixelRatio : 1)))
        layer.smooth: true
        layer.effect: ShaderEffect {
            property variant source
            property point edges: Qt.point(0.08, 0.08)
            fragmentShader: "qrc:/shaders/edge_fade.frag.qsb"
        }

        header: Column {
            width: list.width - list.leftMargin - list.rightMargin
            bottomPadding: Player.hasSong ? list.spacing : 0

            ImmersiveQueueRow {
                id: current
                width: parent.width
                Reveal.shown: Player.hasSong
                entry: ({song: Player.currentSong})
                current: true
                scheme: root.scheme
            }
            ManualQueueBar {
                width: parent.width
                scheme: root.scheme
            }
        }

        delegate: ImmersiveQueueRow {
            id: row
            required property int index
            objectName: "immersiveQueueRow_" + index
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
            objectName: "immersiveQueueDropMarker"
            view: list
            color: root.scheme.primary
        }

        displaced: Transition {
            enabled: !Appearance.performanceMode
            SequentialAnimation {
                PauseAnimation { duration: Math.min(Math.max(ViewTransition.index, 0), root.depth) * root.stepMs }
                NumberAnimation {
                    property: "y"
                    duration: root.settleMs
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: Appearance.curves.expressiveDefaultSpatial
                }
            }
        }
        add: Transition {
            enabled: !Appearance.performanceMode
            SequentialAnimation {
                PauseAnimation { duration: Math.min(Math.max(ViewTransition.index, 0), root.depth) * root.stepMs }
                NumberAnimation { property: "opacity"; from: 0; to: 1; duration: root.settleMs; easing.type: Easing.OutCubic }
            }
        }
        remove: Transition {
            enabled: !Appearance.performanceMode
            NumberAnimation { property: "opacity"; to: 0; duration: 180; easing.type: Easing.OutCubic }
        }
    }
}
