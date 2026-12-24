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

// the paired iPad asks this computer for something. nothing is given before
// one of these buttons says so, and closing this any other way refuses it.
StyledDialog {
    id: root

    /// kept while the dialog closes, when nothing is pending any more
    property int request: 0
    readonly property bool signIn: request === 1
    /// a dialog that comes up under a click or a key must not take it
    property bool ready: false

    function ask() {
        request = TabletSpeaker.pendingRequest
        ready = false
        open()
        settle.restart()
    }
    function answer(allow: bool, always: bool) {
        accept()
        TabletSpeaker.answerRequest(allow, always)
    }

    headline: signIn ? qsTr("Give the iPad your YouTube Music sign-in?") : qsTr("Time lyrics for the iPad?")
    symbol: signIn ? "key" : "lyrics"
    iconShape: "cookie9"
    body: signIn
        ? qsTr("The iPad paired with this PC asks for the YouTube Music sign-in saved here. It can then use your account until you sign out on it. Allow this only if you just chose it on your own iPad.")
        : qsTr("The iPad paired with this PC asks when the lyrics of a song are sung. This PC’s AI models work on it for a while. Only the song and its lyrics come here.")
    onRejected: TabletSpeaker.answerRequest(false)

    Timer {
        id: settle
        interval: 700
        onTriggered: root.ready = true
    }
    Connections {
        target: TabletSpeaker
        // the iPad took it back, or nobody answered in time
        function onRequestChanged() {
            if (TabletSpeaker.pendingRequest === 0) root.accept()
        }
    }
    StyledText {
        width: parent.width
        text: qsTr("Without an answer it is refused after a minute and a half.")
        wrapMode: Text.Wrap
        color: Appearance.colors.onSurfaceVariant
        font.pixelSize: Appearance.fontSize.smaller
    }

    buttons: [
        TextButton {
            objectName: "tabletRequestAllow"
            enabled: root.ready
            text: root.signIn ? qsTr("Allow") : qsTr("Allow Once")
            onClicked: root.answer(true, false)
        },
        TextButton {
            objectName: "tabletRequestAlways"
            visible: !root.signIn
            enabled: root.ready
            variant: TextButton.Tonal
            text: qsTr("Always Allow")
            onClicked: root.answer(true, true)
        },
        TextButton {
            objectName: "tabletRequestDeny"
            variant: TextButton.Text
            text: qsTr("Don’t Allow")
            onClicked: root.answer(false, false)
        }
    ]
}
