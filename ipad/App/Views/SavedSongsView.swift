// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Library Songs or Liked Songs (qml/views/SavedSongsView.qml).
struct SavedSongsView: View {
    var liked: Bool

    init(liked: Bool = false) {
        self.liked = liked
    }

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme

    private var page: Page { liked ? .likedSongs : .savedSongs }

    var body: some View {
        let model = app.library.collection(page)
        let signedOut = !app.library.signedIn
        let allSongs = model.songs
        let shownSongs = model.displayed
        let totalMs = allSongs.reduce(0) { $0 + max(0, $1.durationMs) }
        let query = model.filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = liked ? tr("Liked Songs") : tr("Library Songs")
        let context = PlayContext(id: liked ? "liked" : "saved", name: title)

        SongListPage(
            songs: shownSongs,
            context: context,
            loading: model.loading && allSongs.isEmpty,
            showsEmpty: shownSongs.isEmpty,
            emptySymbol: signedOut ? "account_circle" : (allSongs.isEmpty ? "star" : "search_off"),
            emptyTitle: signedOut
                ? tr("Connect YouTube Music")
                : allSongs.isEmpty
                ? tr("No Saved Songs")
                : tr("No Results for “%1”", query),
            emptyDescription: signedOut
                ? tr("Your saved and liked songs, albums, artists and playlists appear here once your account is connected.")
                : allSongs.isEmpty
                ? tr("Save tracks from Search or a playlist.")
                : tr("Check the spelling or try a new search."),
            emptyAction: signedOut ? tr("Connect Account") : "",
            emptyActionSymbol: "login",
            onEmptyAction: { ui.openSettings("account") },
            loadingMore: model.loadingMore,
            onLoadMore: model.hasMore ? { model.loadMore() } : nil,
            totalCount: query.isEmpty && !liked ? max(app.library.savedSongTotal, shownSongs.count) : shownSongs.count
        ) {
            CollectionHero(
                kind: "PLAYLIST",
                title: title,
                facts: signedOut
                    ? ""
                    : Format.joined([Format.songCount(allSongs.count), Format.totalDuration(totalMs)], "  •  ")
            ) {
                ZStack {
                    RoundedRectangle(cornerRadius: Appearance.sizes.artworkRadius, style: .circular)
                        .fill(
                            LinearGradient(
                                colors: [colors.primary, colors.tertiary],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    Symbol("favorite", size: 96, fill: 1, color: colors.onPrimary)
                }
            } actions: {
                if !signedOut {
                    HeroButton(
                        text: tr("Play"),
                        symbol: "play_arrow",
                        wavy: true,
                        burst: "play"
                    ) {
                        app.player.play(shownSongs, at: 0, from: context)
                    }
                    .disabled(shownSongs.isEmpty)

                    HeroButton(
                        text: tr("Refresh Library"),
                        symbol: "refresh"
                    ) {
                        model.reload()
                    }
                    .disabled(model.loading)
                }
            }
        }
        .task(id: "\(page)-\(app.library.signedIn)") {
            if !signedOut {
                model.load()
            }
        }
    }
}
