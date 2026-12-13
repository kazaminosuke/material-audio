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

// SPDX-License-Identifier: GPL-3.0-or-later
// Swiftify https://github.com/swiftify-org/swiftify/commit/70e387d5c19d7c252660a2735d48f55fb9e148b6
// Adapted 2026-12-13: one scrolling axis per view, no scroll tracking at rest.

pragma ComponentBehavior: Bound
import QtQuick
import Swiftify

// Material overscroll. Pulling stretches the content around the visible edge,
// not the viewport, scroll bar or pointer target. All our lists are one-axis.
QtObject {
    id: root

    // Installed once as a child of the target and destroyed with it.
    required property Flickable target
    property bool horizontal: false
    readonly property bool active: !Appearance.reduceMotion
    readonly property real maxStretch: 0.07
    property real amount: 0
    property bool endEdge: false
    property bool suppressFlick: false
    property real lastVelocity: 0

    // Do not bind the origin to contentX/Y during normal scrolling: an identity
    // scale has no pivot and must not dirty the scene graph for every pixel.
    readonly property Scale stretchTransform: Scale {
        origin.x: root.amount && root.horizontal && root.target
                  ? root.target.contentX + (root.endEdge ? root.target.width : 0) : 0
        origin.y: root.amount && !root.horizontal && root.target
                  ? root.target.contentY + (root.endEdge ? root.target.height : 0) : 0
        xScale: root.horizontal ? 1 + root.amount : 1
        yScale: root.horizontal ? 1 : 1 + root.amount
    }

    function applyBounds() {
        if (!target) return
        target.boundsBehavior = active ? Flickable.DragOverBounds : Flickable.StopAtBounds
        target.boundsMovement = Flickable.StopAtBounds
        target.rebound = active ? instantRebound : null
        if (!active) {
            impact.stop()
            release.stop()
            amount = 0
            lastVelocity = 0
            suppressFlick = false
        }
    }

    // Let Qt complete its bounds fixup on the next frame, not synchronously
    // while it is still marking the flick as moving.
    readonly property Transition instantRebound: Transition {
        PauseAnimation { duration: 1 }
    }

    readonly property NumberAnimation release: NumberAnimation {
        target: root
        property: "amount"
        to: 0
        easing.type: Easing.OutCubic
    }

    readonly property NumberAnimation impact: NumberAnimation {
        target: root
        property: "amount"
        duration: 75
        easing.type: Easing.OutQuad
        onFinished: root.springBack()
    }

    function springBack() {
        impact.stop()
        if (amount > 0 && !release.running) {
            release.duration = Math.round(160 + 100 * amount / maxStretch)
            release.start()
        }
    }

    function hitEdge(atEnd: bool) {
        const speed = atEnd ? lastVelocity : -lastVelocity
        if (speed <= 120 || target.dragging) return
        lastVelocity = 0
        release.stop()
        impact.stop()
        endEdge = atEnd
        impact.to = Math.max(amount, maxStretch * 0.85 * speed / (speed + 2000))
        impact.start()
    }

    function pull(distance: real) {
        if (!target.dragging) return
        release.stop()
        impact.stop()
        endEdge = distance > 0
        amount = maxStretch * Math.abs(distance) / (Math.abs(distance) + 95)
    }

    function clearVelocity() {
        if (!target || !target.flicking) lastVelocity = 0
    }

    function clearSuppression() {
        suppressFlick = false
    }

    readonly property Connections watcher: Connections {
        target: root.active ? root.target : null

        function onHorizontalOvershootChanged() {
            if (root.horizontal) root.pull(root.target.horizontalOvershoot)
        }
        function onVerticalOvershootChanged() {
            if (!root.horizontal) root.pull(root.target.verticalOvershoot)
        }
        function onDraggingChanged() {
            const distance = root.horizontal ? root.target.horizontalOvershoot : root.target.verticalOvershoot
            if (root.target.dragging) {
                root.lastVelocity = 0
                root.suppressFlick = false
                if (distance !== 0) root.pull(distance)
                else if (root.impact.running) root.springBack()
                return
            }
            if (distance !== 0) {
                // Qt can start a flick in this same release event, even
                // after the rebound has already cleared the overshoot.
                root.suppressFlick = true
                root.target.cancelFlick()
                root.target.returnToBounds()
                Qt.callLater(root.clearSuppression)
            }
            root.springBack()
        }
        function onFlickingChanged() {
            if (!root.target.flicking) {
                // atBeginning/atEnd may change later in the same frame.
                Qt.callLater(root.clearVelocity)
            } else if (root.suppressFlick) {
                root.suppressFlick = false
                root.target.cancelFlick()
                root.target.returnToBounds()
            }
        }
        function onHorizontalVelocityChanged() {
            if (root.horizontal && root.target.flicking && !root.target.dragging && root.target.horizontalVelocity !== 0)
                root.lastVelocity = root.target.horizontalVelocity
        }
        function onVerticalVelocityChanged() {
            if (!root.horizontal && root.target.flicking && !root.target.dragging && root.target.verticalVelocity !== 0)
                root.lastVelocity = root.target.verticalVelocity
        }
        function onAtXBeginningChanged() {
            if (root.horizontal && root.target.atXBeginning) root.hitEdge(false)
        }
        function onAtXEndChanged() {
            if (root.horizontal && root.target.atXEnd) root.hitEdge(true)
        }
        function onAtYBeginningChanged() {
            if (!root.horizontal && root.target.atYBeginning) root.hitEdge(false)
        }
        function onAtYEndChanged() {
            if (!root.horizontal && root.target.atYEnd) root.hitEdge(true)
        }
    }

    onActiveChanged: applyBounds()
    Component.onCompleted: {
        applyBounds()
        target.contentItem.transform.push(stretchTransform)
    }
    Component.onDestruction: {
        if (target && target.rebound === instantRebound) target.rebound = null
    }
}
