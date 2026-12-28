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
import QtQuick.Controls.Basic
import Swiftify

// YouTube Music Podcasts hub: saved shows, popular shows, and featured episodes.
Flickable {
    id: root

    topMargin: Appearance.sizes.topBarHeight
    bottomMargin: Appearance.sizes.playerBarClearance

    readonly property real margin: Appearance.sizes.pageMargin
    readonly property real gridGap: Appearance.sizes.shelfGap
    readonly property real gridAvailable: Math.max(140, width - 2 * margin + gridGap)
    readonly property int gridColumns: Math.max(1, Math.floor(gridAvailable / 200))
    readonly property real gridTile: Math.max(110, gridAvailable / gridColumns - gridGap)
    readonly property bool hasContent: Library.libraryPodcasts.count > 0
        || Library.podcastShows.count > 0 || Library.podcastEpisodes.count > 0

    contentHeight: content.implicitHeight + 36
    OverscrollStretch { target: root }
    ScrollBar.vertical: StyledScrollBar { topPadding: 3 + Appearance.sizes.topBarHeight }

    Column {
        id: content
        y: 24
        width: root.width
        spacing: 24

        Item {
            x: root.margin
            width: Math.max(0, root.width - 2 * root.margin)
            height: 64

            Stickers {
                anchors.fill: parent
                anchors.topMargin: -24
                anchors.bottomMargin: -24
                key: "podcasts"
                count: 4
                maximumSize: 150
            }

            TitleText {
                anchors.verticalCenter: parent.verticalCenter
                text: qsTr("Podcasts")
                font.pixelSize: Appearance.fontSize.display
                font.weight: Font.Bold
            }

            IconButton {
                objectName: "refreshPodcastsButton"
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                symbol: "refresh"
                tooltip: qsTr("Refresh")
                enabled: !Library.loadingPodcasts
                onClicked: Library.refreshPodcasts()
            }
        }

        Item {
            width: root.width
            height: 240
            visible: Library.loadingPodcasts && !root.hasContent

            Column {
                anchors.centerIn: parent
                spacing: 12
                LoadingSpinner { anchors.horizontalCenter: parent.horizontalCenter }
                StyledText {
                    text: qsTr("Loading podcasts…")
                    color: Appearance.colors.onSurfaceVariant
                }
            }
        }

        Item {
            width: root.width
            height: 280
            visible: !Library.loadingPodcasts && !root.hasContent

            EmptyState {
                anchors.centerIn: parent
                width: Math.min(420, parent.width - 2 * root.margin)
                symbol: "podcasts"
                title: qsTr("No Podcasts")
                description: qsTr("Browse podcasts from YouTube Music or search for shows and episodes.")
                actionText: qsTr("Refresh")
                actionSymbol: "refresh"
                onActionTriggered: Library.refreshPodcasts()
            }
        }

        // Signed-in saved shows
        Column {
            width: root.width
            spacing: 14
            visible: Library.youtubeSignedIn && Library.libraryPodcasts.count > 0

            SectionHeader {
                x: root.margin
                width: Math.max(0, root.width - 2 * root.margin)
                title: qsTr("Your Podcasts")
                symbol: "podcasts"
                iconShape: "sunny"
            }

            Flow {
                x: root.margin
                width: Math.max(0, root.width - 2 * root.margin)
                spacing: root.gridGap

                Repeater {
                    model: Library.libraryPodcasts

                    MediaCard {
                        required property playlist playlist
                        artworkSize: root.gridTile
                        artworkUrl: playlist.artworkUrl
                        fallbackKey: playlist.id.length > 0 ? playlist.id : playlist.name
                        placeholderSymbol: "podcasts"
                        title: playlist.name
                        subtitle: playlist.ownerName
                        onClicked: Library.selectPodcast(playlist)
                    }
                }
            }
        }

        // Discover podcast shows
        Column {
            width: root.width
            spacing: 14
            visible: Library.podcastShows.count > 0

            SectionHeader {
                x: root.margin
                width: Math.max(0, root.width - 2 * root.margin)
                title: qsTr("Popular Podcasts")
                symbol: "podcasts"
                iconShape: "bun"
            }

            Flow {
                x: root.margin
                width: Math.max(0, root.width - 2 * root.margin)
                spacing: root.gridGap

                Repeater {
                    model: Library.podcastShows

                    MediaCard {
                        required property playlist playlist
                        artworkSize: root.gridTile
                        artworkUrl: playlist.artworkUrl
                        fallbackKey: playlist.id.length > 0 ? playlist.id : playlist.name
                        placeholderSymbol: "podcasts"
                        title: playlist.name
                        subtitle: playlist.ownerName
                        onClicked: Library.selectPodcast(playlist)
                    }
                }
            }
        }

        // Featured episodes
        Column {
            width: root.width
            spacing: 8
            visible: Library.podcastEpisodes.count > 0

            SectionHeader {
                x: root.margin
                width: Math.max(0, root.width - 2 * root.margin)
                title: qsTr("Episodes")
                symbol: "podcasts"
                iconShape: "pill"
            }

            Repeater {
                model: Library.podcastEpisodes

                SongRow {
                    x: root.margin
                    width: Math.max(0, root.width - 2 * root.margin)
                    songs: Library.podcastEpisodes
                    showsNumber: false
                }
            }
        }

        TextButton {
            x: root.margin
            visible: Library.podcastsHasMore
            variant: TextButton.Tonal
            text: qsTr("Load More")
            busy: Library.loadingMorePodcasts
            enabled: !Library.loadingPodcasts && !busy
            onClicked: Library.loadMorePodcasts()
        }
    }
}
