// SPDX-License-Identifier: GPL-3.0-or-later
pragma ComponentBehavior: Bound
import QtQuick
import Swiftify

// The cover shared by a player strip and its expanded view. Bind destination
// to the incoming artwork, call start with the departing one and hide both
// faces (not their controls) with opacity while flying. Only the cover moves;
// neither player needs a screenshot or a texture the size of the window.
Item {
    id: root

    required property ArtworkImage destination
    property int duration: 440
    // The window's reveal mask can still cover the landing spot.
    property bool hold: false
    property bool flying: false
    property real progress: 0
    property rect departure
    property rect landing
    property real startRadius: 0
    property real endRadius: 0
    property real thumbnailSize: 0
    property real fullSize: 0

    readonly property real edge: Math.max(1, departure.width + (landing.width - departure.width) * progress)
    readonly property real corner: Math.max(0, Math.min(edge / 2, startRadius + (endRadius - startRadius) * progress))
    readonly property rect currentBox: Qt.rect(departure.x + (landing.x - departure.x) * progress,
                                               departure.y + (landing.y - departure.y) * progress, edge, edge)
    enabled: false
    visible: flying

    function track() {
        const target = destination
        if (target) {
            landing = target.mapToItem(root, 0, 0, target.width, target.height)
            endRadius = target.effectiveRadius * landing.width / Math.max(1, target.width)
        }
    }

    function start(origin: ArtworkImage) {
        if (Appearance.reduceMotion || !Player.hasSong || !origin || !destination
                || origin.width <= 0 || destination.width <= 0) {
            cancel()
            return
        }
        // Reversals continue from the exact frame on screen. Don't restart the
        // image requests, even if the incoming view just changed its layout.
        const box = flying ? currentBox : origin.mapToItem(root, 0, 0, origin.width, origin.height)
        const radius = flying ? corner : origin.effectiveRadius * box.width / origin.width
        if (!flying) {
            thumbnailSize = Math.min(origin.width, destination.width)
            fullSize = Math.max(origin.width, destination.width)
        }
        move.stop()
        departure = box
        startRadius = radius
        progress = 0
        track()
        flying = true
        move.start()
    }

    function cancel() {
        move.stop()
        flying = false
    }

    onDestinationChanged: if (flying && !destination) cancel()
    onHoldChanged: if (flying && !hold && !move.running) cancel()
    Connections {
        target: Appearance
        function onReduceMotionChanged() { if (Appearance.reduceMotion) root.cancel() }
    }
    Connections {
        target: Player
        function onCurrentSongChanged() { root.cancel() }
    }
    FrameAnimation {
        running: root.visible
        onTriggered: root.track()
    }
    NumberAnimation {
        id: move
        target: root
        property: "progress"
        to: 1
        duration: root.duration
        easing.type: Easing.BezierSpline
        easing.bezierCurve: Appearance.curves.expressiveDefaultSpatial
        onFinished: if (!root.hold) root.flying = false
    }

    // Reuse the two endpoint decode sizes. Resizing an ArtworkImage on every
    // frame would ask the image provider for every size along the way.
    Loader {
        active: root.flying
        x: root.currentBox.x
        y: root.currentBox.y
        sourceComponent: Item {
            ArtworkImage {
                width: root.thumbnailSize
                height: width
                transformOrigin: Item.TopLeft
                scale: root.edge / width
                radius: root.corner / scale
                source: Player.currentArtworkUrl
                fades: false
            }
            ArtworkImage {
                width: root.fullSize
                height: width
                transformOrigin: Item.TopLeft
                scale: root.edge / width
                radius: root.corner / scale
                visible: root.fullSize > root.thumbnailSize
                source: Player.currentArtworkUrl
                fades: false
                opacity: ready ? 1 : 0
            }
        }
    }
}
