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

// the songs kept on this computer to be played offline: those kept by hand,
// those heard again and again, and what is on its way.
SongListPage {
    id: root

    enum Section { Manual, Automatic, Downloads }

    property int section: OfflineView.Manual
    readonly property bool downloads: section === OfflineView.Downloads

    songs: section === OfflineView.Manual ? Offline.pinnedSongs
         : section === OfflineView.Automatic ? Offline.smartSongs : Offline.queuedSongs
    deferOffscreenArtwork: true
    showsEmpty: songs.count === 0
    emptySymbol: "download"
    emptyTitle: Offline.problem.length > 0 ? qsTr("Offline Songs Are Unavailable")
        : downloads ? qsTr("No Downloads") : qsTr("No Offline Songs")
    emptyDescription: Offline.problem.length > 0 ? Offline.problem
        : section === OfflineView.Manual ? qsTr("Choose Save Offline in the menu of a song, or on an album, playlist or podcast page.")
        : section === OfflineView.Automatic
            ? (Settings.offlineSmart ? qsTr("Songs you play again and again are saved here by themselves.") : qsTr("Smart saving is off. Turn it on in Settings."))
            : qsTr("Songs on their way to this computer appear here.")

    StyledDialog {
        id: confirmation
        objectName: "offlineRemoveDialog"
        headline: qsTr("Remove these songs from offline?")
        symbol: "delete"
        iconShape: "ghostish"
        body: qsTr("Their files are deleted from this computer. They still play from YouTube Music.")
        buttons: [
            TextButton {
                text: qsTr("Remove")
                colBackground: Appearance.colors.error
                colBackgroundHover: Appearance.colors.errorHover
                labelColor: Appearance.colors.onError
                onClicked: {
                    if (root.section === OfflineView.Automatic) {
                        Offline.clearSmart()
                    } else {
                        Offline.removeAll(root.songs)
                    }
                    confirmation.accept()
                }
            },
            TextButton {
                variant: TextButton.Text
                text: qsTr("Cancel")
                onClicked: confirmation.close()
            }
        ]
    }

    hero: Column {
        CollectionHero {
            width: parent.width
            kind: "OFFLINE"
            title: qsTr("Offline")
            facts: Format.joined([Format.songCount(root.songs.count),
                                  root.downloads ? "" : Format.fileSize(root.section === OfflineView.Manual ? Offline.pinnedBytes : Offline.smartBytes)], "  •  ")
            description: root.downloads && Offline.waitingFor.length > 0 ? Offline.waitingFor
                : qsTr("Saved on this computer with their covers and lyrics. They play without a connection.")
            artwork: Rectangle {
                anchors.fill: parent
                radius: Appearance.sizes.artworkRadius
                gradient: Gradient {
                    GradientStop { position: 0; color: Appearance.colors.primary }
                    GradientStop { position: 1; color: Appearance.colors.tertiary }
                }
                MaterialSymbol {
                    anchors.centerIn: parent
                    text: "offline_pin"
                    iconSize: 96
                    fill: 1
                    color: Appearance.colors.onPrimary
                }
            }
            actions: [
                HeroButton {
                    visible: !root.downloads
                    wavy: true
                    symbol: "play_arrow"
                    burst: "play"
                    text: qsTr("Play")
                    enabled: root.songs.count > 0
                    onClicked: Player.playInOrder(root.songs)
                },
                HeroButton {
                    visible: !root.downloads
                    variant: TextButton.Tonal
                    symbol: "shuffle"
                    text: qsTr("Shuffle")
                    enabled: root.songs.count > 0
                    onClicked: Player.shufflePlay(root.songs)
                },
                HeroButton {
                    visible: !root.downloads
                    variant: TextButton.Tonal
                    symbol: "delete"
                    text: qsTr("Remove All")
                    enabled: root.songs.count > 0
                    onClicked: confirmation.open()
                },
                OfflineButton {
                    visible: root.downloads && root.songs.count > 0
                    songs: Offline.queuedSongs
                }
            ]
        }

        SegmentedControl {
            objectName: "offlineSections"
            x: root.margin
            currentIndex: root.section
            segments: [
                Segment { text: qsTr("Saved by You"); symbol: "offline_pin" },
                Segment { text: qsTr("Automatic"); symbol: "offline_bolt" },
                Segment { text: qsTr("Downloads"); symbol: "download" }
            ]
            onActivated: (index) => root.section = index
        }

        Item { width: 1; height: 16 }
    }
}
