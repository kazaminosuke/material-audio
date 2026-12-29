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

// A YouTube Music podcast show and its episodes, reusing SongListPage and
// per-show Playback Profiles ("podcast:<showId>").
SongListPage {
    id: root

    property playlist podcast

    Binding {
        target: root
        property: "podcast"
        value: Library.currentPodcast
        when: root.visible
        restoreMode: Binding.RestoreNone
    }

    songs: Library.currentPodcastEpisodes
    loading: Library.loadingPodcast && Library.currentPodcastEpisodes.count === 0
    loadingMore: Library.loadingMorePodcastEpisodes
    loadingText: qsTr("Loading episodes…")
    loadingMoreText: qsTr("Loading more episodes…")
    deferOffscreenArtwork: true
    showsEmpty: !Library.loadingPodcast && Library.currentPodcastEpisodes.count === 0
    emptySymbol: "podcasts"
    emptyTitle: qsTr("No Episodes")
    emptyDescription: qsTr("Episodes for this podcast could not be found.")

    onContentYChanged: {
        if (Library.currentPodcastHasMore && !Library.loadingPodcast && !Library.loadingMorePodcastEpisodes
            && contentHeight > 0 && contentY + height > contentHeight - 400) {
            Library.loadMorePodcastEpisodes()
        }
    }

    hero: CollectionHero {
        artworkUrl: root.podcast.artworkUrl
        fallbackKey: root.podcast.id.length > 0 ? root.podcast.id : root.podcast.name
        kind: "PODCAST"
        title: root.podcast.name
        description: root.podcast.description
        facts: Format.joined([
            root.podcast.ownerName,
            Library.currentPodcastEpisodes.count > 0 ? qsTr("%1 episodes").arg(Library.currentPodcastEpisodes.count) : "",
            Format.totalDuration(Library.currentPodcastEpisodes.totalDurationMs)
        ], "  •  ")

        actions: [
            HeroButton {
                id: playButton
                objectName: "podcastPlayButton"
                wavy: true
                symbol: "play_arrow"
                burst: "play"
                text: qsTr("Play")
                enabled: Library.currentPodcastEpisodes.count > 0
                onClicked: Player.playInOrder(Library.currentPodcastEpisodes)
            },
            HeroButton {
                objectName: "podcastSaveButton"
                visible: Library.currentPodcastSaveKnown
                variant: TextButton.Tonal
                symbol: Library.currentPodcastSaved ? "library_add_check" : "library_add"
                text: Library.currentPodcastSaved ? qsTr("Saved to Library") : qsTr("Save to Library")
                busy: Library.collectionBusy
                enabled: !Library.collectionBusy
                onClicked: Library.toggleCurrentPodcastSaved()
            },
            HeroButton {
                objectName: "podcastLoadMoreButton"
                visible: Library.currentPodcastHasMore
                variant: TextButton.Tonal
                symbol: "refresh"
                text: qsTr("Load More")
                busy: Library.loadingMorePodcastEpisodes
                enabled: !Library.loadingMorePodcastEpisodes
                onClicked: Library.loadMorePodcastEpisodes()
            },
            OfflineButton {
                songs: Library.currentPodcastEpisodes
                collection: Library.currentPodcast.id
                hasMore: Library.currentPodcastHasMore
                loadingMore: Library.loadingMorePodcastEpisodes
                onLoadMore: Library.loadMorePodcastEpisodes()
            },
            TextButton {
                objectName: "podcastProfileButton"
                readonly property string collection: "podcast:" + root.podcast.id
                readonly property bool hasProfile: Profiles.revision >= 0 && Profiles.hasProfile(collection)
                readonly property string profileSummary: hasProfile ? Profiles.summary(collection) : ""
                visible: root.podcast.id.length > 0
                iconOnly: true
                compactSize: playButton.iconOnly ? playButton.compactSize : 48
                implicitHeight: compactSize
                variant: hasProfile ? TextButton.Filled : TextButton.Tonal
                symbol: "tune"
                text: qsTr("Playback Profile")
                tooltip: profileSummary.length > 0 ? text + " — " + profileSummary : text
                onClicked: UiState.playbackProfileRequested(collection, root.podcast.name)
            }
        ]
    }
}
