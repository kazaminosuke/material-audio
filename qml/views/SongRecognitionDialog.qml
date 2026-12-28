/*
 * Swiftify, a spotify player for desktop
 * Copyright (C) 2026  Swiftify contributors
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

// Microphone song recognition modal: pauses active playback, animates a live
// RMS-reactive halo (respecting reduced motion / performance mode), shows the
// matched track card, and hands off to YouTube Music / catalogue search.
StyledDialog {
    id: root

    readonly property bool isActive: SongRecognizer.state === "listening" || SongRecognizer.state === "matching"
    readonly property bool isMatching: SongRecognizer.state === "matching"
    readonly property bool isMatched: SongRecognizer.state === "matched"
    readonly property bool isDenied: SongRecognizer.state === "permissionDenied"
    readonly property bool isError: SongRecognizer.state === "error"
    readonly property bool isNoMatch: SongRecognizer.state === "noMatch"
    readonly property bool isFailure: isNoMatch || isDenied || isError
    readonly property bool stillUi: Appearance.reduceMotion || Appearance.performanceMode

    headline: qsTr("Recognize Song")
    symbol: "mic"
    iconShape: "sunny"
    preferredWidth: 440

    onOpened: SongRecognizer.start()
    onClosed: SongRecognizer.cancel()

    // Active listening / matching state
    Column {
        width: parent.width
        spacing: 14
        visible: root.isActive

        Item {
            anchors.horizontalCenter: parent.horizontalCenter
            width: 136
            height: 136

            Rectangle {
                anchors.centerIn: parent
                width: 84
                height: 84
                radius: width / 2
                color: Appearance.colors.primary
                scale: root.stillUi ? 1.18 : 1.0 + SongRecognizer.level * 0.55
                opacity: root.stillUi ? 0.14 : 0.12 + SongRecognizer.level * 0.24

                Behavior on scale {
                    enabled: !root.stillUi
                    NumberAnimation { duration: 110; easing.type: Easing.OutCubic }
                }
                Behavior on opacity {
                    enabled: !root.stillUi
                    NumberAnimation { duration: 110; easing.type: Easing.OutCubic }
                }
            }

            Rectangle {
                anchors.centerIn: parent
                width: 80
                height: 80
                radius: width / 2
                color: Appearance.colors.primaryContainer
                scale: root.stillUi ? 1.08 : 1.0 + SongRecognizer.level * 0.28
                opacity: root.stillUi ? 0.24 : 0.24 + SongRecognizer.level * 0.30

                Behavior on scale {
                    enabled: !root.stillUi
                    NumberAnimation { duration: 90; easing.type: Easing.OutCubic }
                }
            }

            ShapeIcon {
                anchors.centerIn: parent
                symbol: root.isMatching ? "graphic_eq" : "mic"
                shape: "sunny"
                size: 76
                iconSize: 34
                color: Appearance.colors.primaryContainer
                iconColor: Appearance.colors.onPrimaryContainer
            }
        }

        TitleText {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: SongRecognizer.state === "matching" ? qsTr("Matching…") : qsTr("Listening…")
            font.pixelSize: Appearance.fontSize.large
        }

        StyledText {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            color: Appearance.colors.onSurfaceVariant
            text: qsTr("Hold your device near the music playing nearby.")
        }

        Rectangle {
            width: parent.width
            height: 6
            radius: 3
            color: Appearance.colors.surfaceContainerHighest

            Rectangle {
                height: parent.height
                radius: 3
                width: parent.width * Math.min(1, Math.max(0, SongRecognizer.elapsedSeconds / 12.0))
                color: Appearance.colors.primary

                Behavior on width {
                    enabled: !root.stillUi
                    NumberAnimation { duration: 120; easing.type: Easing.OutQuad }
                }
            }
        }
    }

    // Matched track preview card
    Rectangle {
        width: parent.width
        visible: root.isMatched
        radius: 18
        color: Appearance.colors.surfaceContainerHighest
        implicitHeight: matchRow.implicitHeight + 24

        Row {
            id: matchRow
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.margins: 12
            spacing: 14

            ArtworkImage {
                id: matchArt
                width: 72
                height: 72
                radius: Appearance.sizes.artworkRadius
                source: SongRecognizer.coverUrl
                placeholderSymbol: "music_note"
            }

            Column {
                anchors.verticalCenter: parent.verticalCenter
                width: matchRow.width - matchArt.width - matchRow.spacing
                spacing: 4

                TitleText {
                    width: parent.width
                    text: SongRecognizer.title
                    font.pixelSize: Appearance.fontSize.large
                    elide: Text.ElideRight
                    maximumLineCount: 2
                    wrapMode: Text.Wrap
                }

                StyledText {
                    width: parent.width
                    visible: SongRecognizer.artist.length > 0
                    text: SongRecognizer.artist
                    color: Appearance.colors.onSurfaceVariant
                    elide: Text.ElideRight
                    maximumLineCount: 2
                    wrapMode: Text.Wrap
                }
            }
        }
    }

    // No match / permission denied / error state
    Column {
        width: parent.width
        spacing: 12
        visible: root.isFailure

        ShapeIcon {
            anchors.horizontalCenter: parent.horizontalCenter
            symbol: root.isDenied ? "mic_off" : (root.isError ? "error" : "music_note")
            shape: "puffy"
            size: 64
            iconSize: 30
            color: root.isNoMatch
                ? Appearance.colors.secondaryContainer
                : Appearance.colors.errorContainer
            iconColor: root.isNoMatch
                ? Appearance.colors.onSecondaryContainer
                : Appearance.colors.onErrorContainer
        }

        TitleText {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            font.pixelSize: Appearance.fontSize.large
            text: SongRecognizer.state === "permissionDenied"
                ? qsTr("Microphone permission denied")
                : (SongRecognizer.state === "error" ? qsTr("Recognition failed") : qsTr("No match found"))
        }

        StyledText {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            color: Appearance.colors.onSurfaceVariant
            text: SongRecognizer.state === "permissionDenied"
                ? qsTr("Allow microphone access in your system settings to recognize songs.")
                : (SongRecognizer.state === "error"
                    ? SongRecognizer.errorMessage
                    : qsTr("Move closer to the audio source and try again."))
        }
    }

    buttons: [
        TextButton {
            visible: root.isMatched
            variant: TextButton.Filled
            symbol: "search"
            text: Library.youtubeMusic ? qsTr("Search on YouTube Music") : qsTr("Search")
            onClicked: {
                SongRecognizer.openInSearch()
                root.accept()
            }
        },
        TextButton {
            visible: root.isMatched || root.isFailure
            variant: root.isMatched ? TextButton.Tonal : TextButton.Filled
            symbol: "refresh"
            text: qsTr("Try Again")
            onClicked: SongRecognizer.start()
        },
        TextButton {
            variant: TextButton.Text
            text: root.isActive ? qsTr("Cancel") : qsTr("Close")
            onClicked: {
                SongRecognizer.cancel()
                root.close()
            }
        }
    ]
}
