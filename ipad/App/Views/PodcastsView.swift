// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// YouTube Music Podcasts hub: saved shows, popular shows, and featured episodes
/// (qml/views/PodcastsView.qml).
struct PodcastsView: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still

    @State private var containerWidth: CGFloat = 900

    init() {}

    private var margin: CGFloat { Appearance.sizes.pageMargin }
    private var gridGap: CGFloat { Appearance.sizes.shelfGap }
    private var gridAvailable: CGFloat { max(140, containerWidth - 2 * margin + gridGap) }
    private var gridColumns: Int { max(1, Int(floor(gridAvailable / 200))) }
    private var gridTile: CGFloat { max(110, gridAvailable / CGFloat(gridColumns) - gridGap) }

    private var hasContent: Bool {
        !app.library.libraryPodcasts.isEmpty
            || !app.library.podcastShows.isEmpty
            || !app.library.podcastEpisodes.isEmpty
    }

    var body: some View {
        let library = app.library
        let cardGridColumns = Array(
            repeating: GridItem(.fixed(gridTile), spacing: gridGap, alignment: .top),
            count: gridColumns
        )
        let episodeContext = PlayContext(id: "podcast:hub", name: tr("Podcasts"))

        ScrollView {
            ZStack(alignment: .topLeading) {
                Stickers("podcasts", count: 4)
                    .frame(maxWidth: .infinity)
                    .frame(height: 220)
                    .padding(.top, Appearance.sizes.topBarHeight)

                VStack(alignment: .leading, spacing: 24) {
                    GeometryReader { geo in
                        let minY = geo.frame(in: .named("podcastsScroll")).minY
                        Color.clear
                            .preference(key: PageScrolledKey.self, value: minY < Appearance.sizes.topBarHeight + 16)
                    }
                    .frame(height: 0)

                    HStack {
                        StyledText(
                            tr("Podcasts"),
                            size: Appearance.fontSize.display,
                            weight: .bold,
                            lines: 1,
                            rounded: true
                        )
                        Spacer()
                        IconButton(
                            "refresh",
                            label: tr("Refresh")
                        ) {
                            library.refreshPodcasts()
                        }
                        .disabled(library.loadingPodcasts)
                    }
                    .padding(.horizontal, margin)

                    if library.loadingPodcasts && !hasContent {
                        VStack(spacing: 12) {
                            LoadingSpinner()
                            StyledText(
                                tr("Loading podcasts…"),
                                size: Appearance.fontSize.small,
                                color: colors.onSurfaceVariant,
                                lines: 1
                            )
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 240)
                        .transition(.pageReveal(still))
                    } else if !library.loadingPodcasts && !hasContent {
                        EmptyState(
                            symbol: "podcasts",
                            title: tr("No Podcasts"),
                            description: tr("Browse podcasts from YouTube Music or search for shows and episodes."),
                            actionText: tr("Refresh"),
                            actionSymbol: "refresh"
                        ) {
                            library.refreshPodcasts()
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 280)
                        .transition(.pageReveal(still))
                    }

                    // Signed-in saved shows
                    if library.signedIn && !library.libraryPodcasts.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            SectionHeader(tr("Your Podcasts"), symbol: "podcasts", iconShape: "sunny")
                            LazyVGrid(columns: cardGridColumns, alignment: .leading, spacing: gridGap) {
                                ForEach(library.libraryPodcasts) { show in
                                    MediaCard(
                                        artworkURL: show.artworkURL,
                                        placeholderSymbol: "podcasts",
                                        title: show.title,
                                        fallbackKey: show.id.isEmpty ? show.title : show.id,
                                        subtitle: show.detail,
                                        artworkSize: gridTile,
                                        cardID: show.id
                                    ) {
                                        ui.open(.podcast(show))
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, margin)
                        .transition(.pageReveal(still))
                    }

                    // Discover podcast shows
                    if !library.podcastShows.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            SectionHeader(tr("Popular Podcasts"), symbol: "podcasts", iconShape: "bun")
                            LazyVGrid(columns: cardGridColumns, alignment: .leading, spacing: gridGap) {
                                ForEach(library.podcastShows) { show in
                                    MediaCard(
                                        artworkURL: show.artworkURL,
                                        placeholderSymbol: "podcasts",
                                        title: show.title,
                                        fallbackKey: show.id.isEmpty ? show.title : show.id,
                                        subtitle: show.detail,
                                        artworkSize: gridTile,
                                        cardID: show.id
                                    ) {
                                        ui.open(.podcast(show))
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, margin)
                        .transition(.pageReveal(still))
                    }

                    // Featured episodes
                    if !library.podcastEpisodes.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionHeader(tr("Episodes"), symbol: "podcasts", iconShape: "pill")
                                .padding(.horizontal, margin)

                            ForEach(Array(library.podcastEpisodes.enumerated()), id: \.offset) { index, episode in
                                SongRow(
                                    index: index,
                                    song: episode,
                                    songs: library.podcastEpisodes,
                                    context: episodeContext,
                                    showsNumber: false
                                )
                                .padding(.horizontal, margin)
                            }
                        }
                        .transition(.pageReveal(still))
                    }

                    if library.podcastsHasMore {
                        TextButton(
                            tr("Load More"),
                            variant: .tonal,
                            busy: library.loadingMorePodcasts
                        ) {
                            library.loadMorePodcasts()
                        }
                        .disabled(library.loadingPodcasts || library.loadingMorePodcasts)
                        .padding(.horizontal, margin)
                        .transition(.pageReveal(still))
                    }
                }
                .padding(.top, Appearance.sizes.topBarHeight + 24)
                .padding(.bottom, Appearance.sizes.playerBarClearance)
            }
            .overscrollStretch()
        }
        .coordinateSpace(name: "podcastsScroll")
        .offeredWidth { containerWidth = $0 }
        .task {
            app.library.loadPodcastsIfNeeded()
        }
    }
}
