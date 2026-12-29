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

// songs kept to be played offline: the format, what is kept by itself and how
// much of it, and what all of it takes.
SettingsPage {
    id: root

    component Confirmation: StyledDialog {
        id: dialog

        required property string action
        signal accepted()

        symbol: "delete"
        iconShape: "ghostish"
        buttons: [
            TextButton {
                text: dialog.action
                colBackground: Appearance.colors.error
                colBackgroundHover: Appearance.colors.errorHover
                labelColor: Appearance.colors.onError
                onClicked: {
                    dialog.accepted()
                    dialog.accept()
                }
            },
            TextButton {
                variant: TextButton.Text
                text: qsTr("Cancel")
                onClicked: dialog.close()
            }
        ]
    }

    ContentSection {
        title: qsTr("Audio Format")
        symbol: "high_quality"

        SettingRow {
            visible: Offline.problem.length > 0
            text: Offline.problem
            symbol: "error"
        }
        ConfigSelection {
            objectName: "offlineFormatSelection"
            text: qsTr("Offline audio format")
            note: {
                switch (Settings.offlineFormat) {
                case 1: return qsTr("Opus at about 130 kbps: hardly any audible difference, in less space.")
                case 2: return qsTr("AAC (M4A), at 256 kbps where your account has it, otherwise 128 kbps.")
                case 3: return qsTr("Opus at about 50 to 70 kbps, for the least space.")
                default: return qsTr("Opus at 256 kbps where your account has it, otherwise about 130 kbps.")
                }
            }
            keywords: "itag codec bitrate download"
            currentIndex: Settings.offlineFormat
            segments: [
                Segment { text: qsTr("Best Opus") },
                Segment { text: qsTr("Balanced Opus") },
                Segment { text: qsTr("AAC") },
                Segment { text: qsTr("Space Saver") }
            ]
            onActivated: (index) => Settings.offlineFormat = index
        }
        ConfigSwitch {
            objectName: "offlinePodcastsSmallSwitch"
            text: qsTr("Save podcasts small")
            note: qsTr("Podcast episodes are saved as low-bitrate Opus whatever the format above.")
            checked: Settings.offlinePodcastsSmall
            onToggledTo: (checked) => Settings.offlinePodcastsSmall = checked
        }
        ConfigSwitch {
            objectName: "offlineWifiOnlySwitch"
            text: qsTr("Download only over Wi-Fi")
            note: qsTr("Downloads and smart saving wait while the connection is metered or cellular. A network cable counts as Wi-Fi.")
            checked: Settings.offlineWifiOnly
            onToggledTo: (checked) => Settings.offlineWifiOnly = checked
        }
    }

    ContentSection {
        title: qsTr("Smart Saving")
        symbol: "offline_bolt"

        ConfigSwitch {
            objectName: "offlineSmartSwitch"
            text: qsTr("Save the songs you play often")
            note: qsTr("Songs played more than once are saved in the background, the most played and latest first. When the space is used up, the least played make room.")
            checked: Settings.offlineSmart
            onToggledTo: (checked) => Settings.offlineSmart = checked
        }
        ConfigSwitch {
            objectName: "offlineSmartLikedSwitch"
            text: qsTr("Include liked songs")
            available: Settings.offlineSmart
            checked: Settings.offlineSmartLiked
            onToggledTo: (checked) => Settings.offlineSmartLiked = checked
        }
        ConfigSelection {
            id: limit
            objectName: "offlineLimitSelection"

            readonly property list<int> presets: [500, 1000, 2000, 5000]
            readonly property int preset: presets.indexOf(Settings.offlineSmartMegabytes)
            /// a size of the person's own is being given
            property bool custom: preset < 0

            text: qsTr("Space for smart saving")
            note: qsTr("Songs you saved yourself do not count and are never removed for space.")
            available: Settings.offlineSmart
            currentIndex: custom || preset < 0 ? presets.length : preset
            segments: [
                Segment { text: "500 MB" },
                Segment { text: "1 GB" },
                Segment { text: "2 GB" },
                Segment { text: "5 GB" },
                Segment { text: qsTr("Custom") }
            ]
            onActivated: (index) => {
                custom = index >= presets.length
                if (!custom) {
                    Settings.offlineSmartMegabytes = presets[index]
                }
            }
        }
        SettingRow {
            id: customLimit
            objectName: "offlineCustomLimitRow"

            property bool gigabytes: Settings.offlineSmartMegabytes >= 1000

            function shown(): string {
                return String(gigabytes ? Settings.offlineSmartMegabytes / 1000 : Settings.offlineSmartMegabytes)
            }
            function take() {
                const value = parseFloat(limitField.text.normalize("NFKC").replace(",", "."))
                if (value > 0) {
                    Settings.offlineSmartMegabytes = Math.min(1000000, Math.round(gigabytes ? value * 1000 : value))
                }
                limitField.text = shown()
            }

            available: limit.available && limit.currentIndex === limit.presets.length
            text: qsTr("Custom size")
            note: qsTr("From 50 MB up to 1,000 GB.")
            onAvailableChanged: if (available) limitField.text = shown()

            control: Row {
                spacing: 8

                OutlinedTextField {
                    id: limitField
                    objectName: "offlineCustomLimitField"
                    width: 120
                    placeholder: qsTr("Size")
                    inputItem.inputMethodHints: Qt.ImhFormattedNumbersOnly
                    onAccepted: customLimit.take()
                    Component.onCompleted: text = customLimit.shown()

                    Connections {
                        target: limitField.inputItem
                        function onActiveFocusChanged() {
                            if (!limitField.inputItem.activeFocus) customLimit.take()
                        }
                    }
                }
                SegmentedControl {
                    objectName: "offlineCustomLimitUnit"
                    anchors.verticalCenter: parent.verticalCenter
                    segmentHeight: 32
                    currentIndex: customLimit.gigabytes ? 1 : 0
                    segments: [
                        Segment { text: "MB" },
                        Segment { text: "GB" }
                    ]
                    onActivated: (index) => {
                        // the number stays, and means the other unit
                        customLimit.gigabytes = index === 1
                        customLimit.take()
                    }
                }
            }
        }
    }

    ContentSection {
        title: qsTr("Storage")
        symbol: "hard_drive"

        SettingRow {
            text: qsTr("Saved by you")
            symbol: "offline_pin"
            control: StyledText {
                objectName: "offlinePinnedUsage"
                text: Format.joined([Format.songCount(Offline.pinnedSongs.count), Format.fileSize(Offline.pinnedBytes)], " · ")
                color: Appearance.colors.onSurfaceVariant
            }
        }
        SettingRow {
            text: qsTr("Saved automatically")
            symbol: "offline_bolt"
            control: StyledText {
                objectName: "offlineSmartUsage"
                text: Format.joined([Format.songCount(Offline.smartSongs.count), Format.fileSize(Offline.smartBytes)], " · ")
                color: Appearance.colors.onSurfaceVariant
            }
        }
        SettingRow {
            text: qsTr("Total")
            symbol: "database"
            control: StyledText {
                objectName: "offlineTotalUsage"
                text: Format.fileSize(Offline.pinnedBytes + Offline.smartBytes)
                font.weight: Font.DemiBold
                color: Appearance.colors.onSurface
            }
        }
        SettingRow {
            objectName: "offlineClearSmart"
            text: qsTr("Clear smart saving")
            symbol: "delete_sweep"
            interactive: true
            enabled: Offline.smartSongs.count > 0
            onClicked: smartConfirmation.open()

            Confirmation {
                id: smartConfirmation
                action: qsTr("Clear")
                headline: qsTr("Clear the automatically saved songs?")
                body: qsTr("Songs you saved yourself stay. The cleared ones are saved again only after you play them again.")
                onAccepted: Offline.clearSmart()
            }
        }
        SettingRow {
            objectName: "offlineClearAll"
            text: qsTr("Delete all offline data")
            symbol: "delete_forever"
            interactive: true
            enabled: Offline.available
            onClicked: allConfirmation.open()

            Confirmation {
                id: allConfirmation
                action: qsTr("Delete All")
                headline: qsTr("Delete all offline data?")
                body: qsTr("Every saved song, cover and lyric is deleted from this computer, including the ones you saved yourself.")
                onAccepted: Offline.clearAll()
            }
        }
    }
}
