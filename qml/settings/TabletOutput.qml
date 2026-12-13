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
        text: qsTr("Pair on a private network")
        note: TabletSpeaker.status === -2 ? qsTr("No private IPv4 address found.")
            : TabletSpeaker.status === -1 ? qsTr("Connection closed. Pair again or switch to PC.")
            : qsTr("Choose the PC’s Wi-Fi address to start encrypted audio. Requires the Swiftify receiver on iPad.")
        TextButton {
            id: choose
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
                    onTriggered: TabletSpeaker.start(modelData)
                }
                onObjectAdded: (index, object) => addresses.insertItem(index, object as StyledMenuItem)
                onObjectRemoved: (index, object) => addresses.removeItem(object as StyledMenuItem)
            }
        }
    }

    SettingRow {
        available: TabletSpeaker.status > 0
        text: TabletSpeaker.status === 2 ? qsTr("Paired with iPad") : qsTr("Waiting for iPad")
        note: qsTr("Keep the pairing code private. Switch to PC to revoke it.")
        control: TextButton {
            text: TabletSpeaker.invitation.length ? qsTr("Hide code") : qsTr("Show code")
            onClicked: TabletSpeaker.reveal(!TabletSpeaker.invitation.length)
        }
        StyledText {
            width: parent.width
            wrapMode: Text.WrapAnywhere
            textFormat: Text.PlainText
            text: TabletSpeaker.invitation
            visible: text.length > 0
            color: Appearance.colors.primary
        }
        onVisibleChanged: if (!visible) TabletSpeaker.reveal(false)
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
