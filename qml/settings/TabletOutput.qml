// SPDX-License-Identifier: GPL-3.0-or-later
pragma ComponentBehavior: Bound
import QtQuick
import Swiftify

ContentSection {
    id: section
    available: TabletSpeaker.available
    title: qsTr("iPad speaker (experimental)")
    symbol: "speaker_group"

    SettingRow {
        available: TabletSpeaker.status <= 0
        enabled: !TabletSpeaker.pairingBusy
        text: qsTr("TCP port for new pairings")
        note: !portField.valid ? qsTr("Enter a port number from 1024 to 65535.")
            : qsTr("Resuming a saved pairing uses its original port. For a different port, save the new number and pair again.")
        Flow {
            width: parent.width
            spacing: 8
            OutlinedTextField {
                id: portField
                objectName: "tabletPort"
                width: Math.min(116, parent.width)
                placeholder: qsTr("TCP port")
                text: String(TabletSpeaker.port)
                inputItem.inputMethodHints: Qt.ImhDigitsOnly
                readonly property bool valid: /^[1-9][0-9]{3,4}$/.test(text)
                    && Number(text) >= 1024 && Number(text) <= 65535
                readonly property bool pending: text !== String(TabletSpeaker.port)
                onAccepted: if (valid) TabletSpeaker.setPort(Number(text))
            }
            TextButton {
                objectName: "tabletSavePort"
                variant: TextButton.Tonal
                text: qsTr("Save port")
                enabled: portField.valid && portField.pending
                onClicked: TabletSpeaker.setPort(Number(portField.text))
            }
        }
    }
    SettingRow {
        available: TabletSpeaker.status <= 0
        text: qsTr("Pair on a private network")
        note: TabletSpeaker.busyPort > 0 ? qsTr("TCP port %1 is in use. Free it or choose another port and pair again.").arg(TabletSpeaker.busyPort)
            : TabletSpeaker.status === -2 ? qsTr("No private IPv4 address found.")
            : TabletSpeaker.status === -1 ? qsTr("Connection closed. Pair again or switch to PC.")
            : qsTr("Choose the PC’s Wi-Fi address to start encrypted audio. Requires the Material Audio Receiver on iPad.")
        TextButton {
            id: choose
            enabled: !TabletSpeaker.pairingBusy && !portField.pending
            symbol: "wifi"
            text: qsTr("Choose address")
            onClicked: {
                TabletSpeaker.refresh()
                if (TabletSpeaker.addresses.length > 0)
                    addresses.popup(choose, 0, choose.height)
            }
        }
        StyledMenu {
            id: addresses
            Instantiator {
                model: TabletSpeaker.addresses
                delegate: StyledMenuItem {
                    required property string modelData
                    text: modelData
                    enabled: !TabletSpeaker.pairingBusy && !portField.pending
                    onTriggered: TabletSpeaker.start(modelData)
                }
                onObjectAdded: (index, object) => addresses.insertItem(index, object as StyledMenuItem)
                onObjectRemoved: (index, object) => addresses.removeItem(object as StyledMenuItem)
            }
        }
    }

    SettingRow {
        id: link
        // A second or newly-created settings view must not inherit a reveal.
        property bool showingCode: false
        readonly property bool codeAvailable: TabletSpeaker.invitation.length > 0
        function conceal(): void {
            if (!showingCode) return
            showingCode = false
            TabletSpeaker.reveal(false)
        }
        onCodeAvailableChanged: if (!codeAvailable) showingCode = false
        onVisibleChanged: if (!visible) conceal()
        Window.onActiveChanged: if (!link.Window.active) link.conceal()
        Component.onDestruction: conceal()
        objectName: "tabletConnectionStatus"
        available: TabletSpeaker.status > 0
        text: TabletSpeaker.status === 2 ? qsTr("Connected to iPad")
            : TabletSpeaker.awaitingReconnect ? qsTr("Waiting for iPad to reconnect")
            : qsTr("Waiting for iPad")
        note: showingCode
            ? qsTr("Scan in Material Audio Receiver or enter the code below. Keep both private. They disappear after one minute.")
            : "TCP " + TabletSpeaker.activePort + " · " + qsTr("Switch to PC to stop sharing audio.")
        control: TextButton {
            objectName: "tabletRevealCode"
            text: link.showingCode ? qsTr("Hide code") : qsTr("Show QR code")
            enabled: !TabletSpeaker.pairingBusy || link.showingCode
            onClicked: {
                if (link.showingCode) {
                    link.conceal()
                } else {
                    TabletSpeaker.reveal(true)
                    link.showingCode = link.codeAvailable
                }
            }
        }
        // The QR and the manual code share one reveal timer. Destroy both
        // on hide, successful authentication, session end or navigation.
        Loader {
            width: parent.width
            active: link.visible && link.showingCode
            visible: active
            sourceComponent: Column {
                spacing: 8
                TabletPairingQr {
                    objectName: "tabletPairingQr"
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: Math.min(270, parent.width)
                    height: width
                    invitation: TabletSpeaker.invitation
                    Accessible.role: Accessible.Graphic
                    Accessible.name: qsTr("iPad pairing QR code")
                }
                StyledText {
                    width: parent.width
                    wrapMode: Text.WrapAnywhere
                    textFormat: Text.PlainText
                    horizontalAlignment: Text.AlignHCenter
                    text: TabletSpeaker.invitation
                    color: Appearance.colors.primary
                }
            }
        }
    }
    SettingRow {
        objectName: "tabletSavedPairing"
        available: TabletSpeaker.canSavePairing
        text: qsTr("Saved pairing")
        note: {
            if (TabletSpeaker.pairingBusy) return qsTr("Accessing the system keyring…")
            switch (TabletSpeaker.pairingResult) {
            case 1: return qsTr("Pairing saved. To connect again, choose Resume pairing.")
            case 2: return qsTr("Using the saved pairing. Switching to PC stops sharing but keeps the saved code.")
            case 3: return qsTr("Pairing removed from this PC.")
            case -1: return qsTr("Could not access the system keyring. Unlock it and try again.")
            case -2: return qsTr("No saved pairing. Choose an address to pair.")
            case -3: return qsTr("Cannot reuse this address or code. Choose an address to pair again.")
            case -4: return qsTr("Sharing stopped, but the code may still be saved. Unlock the keyring and try again.")
            default: return qsTr("After connecting, save the code in the system keyring to reuse it. Switching to PC does not delete saved codes.")
            }
        }
        Flow {
            width: parent.width
            spacing: 8
            enabled: !TabletSpeaker.pairingBusy
            TextButton {
                objectName: "tabletSavePairing"
                visible: TabletSpeaker.status === 2
                variant: TextButton.Tonal
                text: qsTr("Save pairing")
                onClicked: TabletSpeaker.savePairing()
            }
            TextButton {
                objectName: "tabletResumePairing"
                visible: TabletSpeaker.status <= 0
                variant: TextButton.Tonal
                text: qsTr("Resume pairing")
                onClicked: TabletSpeaker.resumePairing()
            }
            TextButton {
                objectName: "tabletForgetPairing"
                variant: TextButton.Outlined
                text: qsTr("Stop and forget")
                onClicked: TabletSpeaker.forgetPairing()
            }
        }
    }
    SettingRow {
        objectName: "tabletLyricTiming"
        available: TabletSpeaker.lyricTimingAvailable
        text: qsTr("Lyric timing for the iPad")
        note: {
            if (TabletSpeaker.lyricTiming === 2) return qsTr("Timing lyrics for the iPad…")
            if (TabletSpeaker.lyricTiming === 1) return qsTr("Waiting for requests on %1. The iPad plays by itself. Only its song and lyrics come here.").arg(TabletSpeaker.lyricTimingAddress)
            switch (TabletSpeaker.lyricTimingResult) {
            case -1: return qsTr("Could not access the system keyring. Unlock it and try again.")
            case -2: return qsTr("Pair the iPad and save the pairing first.")
            case -3: return qsTr("The saved address is not this computer’s now. Pair again.")
            case -4: return qsTr("The port after the pairing port is in use.")
            default: return qsTr("The iPad can ask this computer’s models when lyrics are sung. Uses the saved pairing.")
            }
        }
        TextButton {
            objectName: "tabletLyricTimingToggle"
            variant: TextButton.Tonal
            enabled: !TabletSpeaker.pairingBusy
            text: TabletSpeaker.lyricTiming > 0 ? qsTr("Stop") : qsTr("Start")
            onClicked: TabletSpeaker.setLyricTiming(TabletSpeaker.lyricTiming === 0)
        }
    }
    SettingRow {
        objectName: "tabletShareSignIn"
        available: TabletSpeaker.canSavePairing
        text: qsTr("YouTube Music sign-in for the iPad")
        note: {
            switch (TabletSpeaker.signInShare) {
            case 1: return qsTr("On the iPad, choose “Use the PC's sign-in” within two minutes.")
            case 2: return qsTr("Handed to the iPad.")
            case -1: return qsTr("Sign in to YouTube Music on this computer first.")
            default: return qsTr("Hands this computer’s sign-in to the paired iPad, once, over your network. Only do this with your own iPad.")
            }
        }
        TextButton {
            objectName: "tabletShareSignInButton"
            variant: TextButton.Tonal
            enabled: !TabletSpeaker.pairingBusy && TabletSpeaker.signInShare !== 1
            text: qsTr("Share sign-in with the iPad")
            onClicked: TabletSpeaker.shareSignIn()
        }
    }
    ConfigSelection {
        objectName: "tabletSpeakerMode"
        available: TabletSpeaker.mode > 0
        text: qsTr("Speaker output")
        note: qsTr("In iPad mode, this PC stays silent even when the receiver disconnects.")
        currentIndex: TabletSpeaker.mode
        segments: [
            Segment { text: qsTr("PC") },
            Segment { text: qsTr("iPad") },
            Segment { text: qsTr("Both") }
        ]
        onActivated: index => TabletSpeaker.setMode(index)
    }
    ConfigSlider {
        available: TabletSpeaker.status > 0 && TabletSpeaker.mode === 2
        text: qsTr("PC volume")
        to: 100
        stepSize: 1
        value: TabletSpeaker.pcVolume
        valueText: value + "%"
        onMoved: v => TabletSpeaker.adjust(v, TabletSpeaker.tabletVolume, TabletSpeaker.offset)
    }
    ConfigSlider {
        available: TabletSpeaker.status > 0
        text: qsTr("iPad volume")
        to: 100
        stepSize: 1
        value: TabletSpeaker.tabletVolume
        valueText: value + "%"
        onMoved: v => TabletSpeaker.adjust(TabletSpeaker.pcVolume, v, TabletSpeaker.offset)
    }
    ConfigSlider {
        available: TabletSpeaker.status > 0
        text: qsTr("iPad timing adjustment")
        note: qsTr("Use a negative value if the iPad sounds late.")
        from: -80
        to: 80
        stepSize: 5
        value: TabletSpeaker.offset
        valueText: value + " ms"
        onMoved: v => TabletSpeaker.adjust(TabletSpeaker.pcVolume, TabletSpeaker.tabletVolume, v)
    }
}
