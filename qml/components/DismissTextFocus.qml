// SPDX-License-Identifier: GPL-3.0-or-later
pragma ComponentBehavior: Bound
import QtQuick

// Observe an outside press without taking it away from buttons, flickables
// or another input. Put the passive handler above the current window content.
Item {
    id: root
    required property Item field
    required property Item editor
    parent: field && field.Window.window ? field.Window.window.contentItem : null
    anchors.fill: parent
    z: 10000
    visible: editor && editor.activeFocus && parent !== null

    PointHandler {
        target: null
        acceptedButtons: Qt.LeftButton
        onActiveChanged: {
            if (!active || !root.editor.activeFocus) return
            const local = root.field.mapFromItem(null, point.scenePosition.x, point.scenePosition.y)
            // Let the pressed control receive the event before the search shrinks.
            if (!root.field.contains(local)) Qt.callLater(() => {
                if (root.editor.activeFocus) root.editor.focus = false
            })
        }
    }
}
