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

// the person's own Last.fm account: the API account they made for it, signing
// in through the browser, and whether what plays here is sent there.
ContentSection {
    id: root

    title: "Last.fm"
    symbol: "graphic_eq"

    StatusRow {
        objectName: "lastFmAccount"
        text: qsTr("Account")
        keywords: "Last.fm scrobble"
        note: LastFm.connecting ? qsTr("Allow Material Audio on the page that opened in your browser. This notices by itself.")
            : LastFm.needsReconnect ? ""
            : LastFm.pending > 0 ? (LastFm.pending === 1 ? qsTr("%n play is waiting to be sent.", "", LastFm.pending)
                                                         : qsTr("%n plays are waiting to be sent.", "", LastFm.pending))
            : LastFm.connected ? qsTr("Plays from this PC and your iPad come together in this account.")
            : LastFm.configured ? qsTr("Connect to send what you play here to your Last.fm profile.")
                                : qsTr("Enter an API key and shared secret below first.")
        value: LastFm.connecting ? qsTr("Waiting for your browser…")
             : LastFm.connected ? LastFm.userName : qsTr("Not connected")
        good: LastFm.connected && !LastFm.needsReconnect

        StyledText {
            objectName: "lastFmProblem"
            width: parent.width
            visible: LastFm.problem.length > 0
            text: LastFm.problem
            wrapMode: Text.Wrap
            font.pixelSize: Appearance.fontSize.smaller
            color: Appearance.colors.error
        }
        Flow {
            width: parent.width
            spacing: 8
            topPadding: 4

            TextButton {
                objectName: "lastFmConnect"
                visible: !LastFm.connecting && (!LastFm.connected || LastFm.needsReconnect)
                enabled: LastFm.configured && !LastFm.busy
                symbol: "login"
                text: LastFm.needsReconnect ? qsTr("Connect Again") : qsTr("Connect Last.fm")
                onClicked: LastFm.connectAccount()
            }
            TextButton {
                visible: LastFm.connecting
                variant: TextButton.Tonal
                text: qsTr("Cancel")
                onClicked: LastFm.cancelConnect()
            }
            TextButton {
                visible: LastFm.connected && LastFm.pending > 0 && !LastFm.needsReconnect
                variant: TextButton.Tonal
                symbol: "sync"
                text: qsTr("Send Now")
                onClicked: LastFm.sendPending()
            }
            TextButton {
                objectName: "lastFmDisconnect"
                visible: LastFm.connected
                variant: TextButton.Text
                symbol: "logout"
                text: qsTr("Disconnect")
                onClicked: LastFm.disconnectAccount()
            }
        }
    }
    ConfigSwitch {
        objectName: "lastFmScrobbling"
        available: LastFm.connected
        text: qsTr("Scrobble what I play")
        note: qsTr("YouTube Music and local files, once half a song or four minutes of it were heard. Not while history is paused.")
        checked: LastFm.scrobbling
        onToggledTo: (checked) => LastFm.scrobbling = checked
    }
    SettingRow {
        objectName: "lastFmKeys"
        text: qsTr("Last.fm API account")
        keywords: "API key shared secret"
        note: LastFm.configured
            ? qsTr("A key is saved in the system keyring. Saving another one disconnects the account.")
            : qsTr("Create a free API account on Last.fm and paste its API key and shared secret here. No callback URL is needed. They are kept in the system keyring.")

        OutlinedTextField {
            id: apiKey
            objectName: "lastFmApiKey"
            width: Math.min(460, parent.width)
            placeholder: qsTr("API key")
        }
        SecretField {
            id: secret
            objectName: "lastFmSecret"
            width: Math.min(460, parent.width)
            placeholder: qsTr("Shared secret")
            onAccepted: save.clicked()
        }
        Flow {
            width: parent.width
            spacing: 8

            TextButton {
                id: save
                objectName: "lastFmSaveKeys"
                variant: TextButton.Tonal
                text: qsTr("Save")
                enabled: !LastFm.busy && apiKey.text.trim().length > 0 && secret.text.trim().length > 0
                onClicked: {
                    if (!enabled) return
                    LastFm.saveKeys(apiKey.text, secret.text)
                    apiKey.text = ""
                    secret.text = ""
                }
            }
            TextButton {
                variant: TextButton.Text
                symbol: "open_in_new"
                text: qsTr("Create an API Account")
                onClicked: Qt.openUrlExternally("https://www.last.fm/api/account/create")
            }
            TextButton {
                visible: LastFm.configured
                variant: TextButton.Text
                symbol: "delete"
                text: qsTr("Forget the Key")
                onClicked: LastFm.disconnectAccount(true)
            }
        }
    }
}
