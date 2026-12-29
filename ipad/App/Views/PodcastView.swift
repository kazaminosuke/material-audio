// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A YouTube Music podcast show page and its episodes, reusing `SongListPage`
/// and per-show Playback Profiles (`"podcast:<showId>"`) (qml/views/PodcastView.qml).
struct PodcastView: View {
    let podcast: Card

    init(podcast: Card) {
        self.podcast = podcast
    }

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui

    private var page: Page { .podcast(podcast) }

    var body: some View {
        let model = app.library.collection(page)
        let card = model.card ?? podcast
        let allEpisodes = model.songs
        let shownEpisodes = model.displayed
        let totalMs = allEpisodes.reduce(0) { $0 + max(0, $1.durationMs) }
        let title = model.title.isEmpty ? card.title : model.title
        let description = model.description.isEmpty ? card.description : model.description
        let context = PlayContext(id: "podcast:\(card.id)", name: title)

        SongListPage(
            songs: shownEpisodes,
            context: context,
            loading: model.loading && allEpisodes.isEmpty,
            loadingText: tr("Loading episodes…"),
            showsEmpty: !model.loading && shownEpisodes.isEmpty,
            emptySymbol: "podcasts",
            emptyTitle: tr("No Episodes"),
            emptyDescription: tr("Episodes for this podcast could not be found."),
            loadingMore: model.loadingMore,
            loadingMoreText: tr("Loading more episodes…"),
            onLoadMore: model.hasMore ? { model.loadMore() } : nil,
            totalCount: shownEpisodes.count
        ) {
            CollectionHero(
                artworkURL: model.artworkURL ?? card.artworkURL,
                kind: "PODCAST",
                title: title,
                fallbackKey: card.id.isEmpty ? title : card.id,
                description: description,
                facts: Format.joined(
                    [
                        card.detail,
                        allEpisodes.isEmpty ? "" : tr("%1 episodes", allEpisodes.count),
                        Format.totalDuration(totalMs),
                    ],
                    "  •  "
                )
            ) {
                HeroButton(
                    text: tr("Play"),
                    symbol: "play_arrow",
                    wavy: true,
                    burst: "play"
                ) {
                    app.player.playInOrder(shownEpisodes, from: context)
                }
                .disabled(shownEpisodes.isEmpty)

                if app.library.signedIn, let isSaved = model.saved {
                    HeroButton(
                        text: isSaved ? tr("Saved to Library") : tr("Save to Library"),
                        variant: .tonal,
                        symbol: isSaved ? "library_add_check" : "library_add",
                        busy: model.busy
                    ) {
                        model.toggleSaved()
                    }
                    .disabled(model.busy)
                }

                OfflineButton(
                    songs: allEpisodes,
                    hasMore: model.hasMore,
                    loadingMore: model.loadingMore
                ) { model.loadMore() }

                if model.hasMore {
                    HeroButton(
                        text: tr("Load More"),
                        variant: .tonal,
                        symbol: "refresh",
                        busy: model.loadingMore
                    ) {
                        model.loadMore()
                    }
                    .disabled(model.loadingMore)
                }

                if !card.id.isEmpty {
                    PodcastProfileButton(podcastID: card.id, podcastName: title)
                }
            }
        }
        .task(id: podcast.id) {
            model.load()
        }
    }
}

private struct PodcastProfileButton: View {
    let podcastID: String
    let podcastName: String

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.heroActionsMetrics) private var metrics

    var body: some View {
        let collection = "podcast:\(podcastID)"
        let hasProfile = app.profiles.hasProfile(collection)
        let summary = hasProfile ? app.profiles.summary(collection) : ""
        let label = summary.isEmpty ? tr("Playback Profile") : "\(tr("Playback Profile")) — \(summary)"
        let size: CGFloat = metrics.compactActions ? metrics.actionSize : 48
        TextButton(
            label,
            variant: hasProfile ? .filled : .tonal,
            symbol: "tune",
            iconOnly: true,
            compactSize: size,
            height: size
        ) {
            ui.dialog = .playbackProfile(id: collection, name: podcastName)
        }
        .help(label)
    }
}
