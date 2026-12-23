// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The signed-in account's YouTube Music watch history, newest first
/// (qml/views/HistoryView.qml).
struct HistoryView: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme

    init() {}

    var body: some View {
        let model = app.library.collection(.history)
        let songs = model.songs
        let signedIn = app.library.signedIn
        let context = PlayContext(id: "history", name: tr("History"))

        SongListPage(
            songs: songs,
            context: context,
            loading: model.loading && songs.isEmpty,
            loadingText: tr("Loading history…"),
            showsEmpty: songs.isEmpty,
            emptySymbol: "history",
            emptyTitle: signedIn ? tr("No History") : tr("Connect YouTube Music"),
            emptyDescription: signedIn
                ? tr("Songs you play on YouTube Music appear here.")
                : tr("Your saved and liked songs, albums, artists and playlists appear here once your account is connected."),
            emptyAction: signedIn ? "" : tr("Connect Account"),
            emptyActionSymbol: "login",
            onEmptyAction: { ui.openSettings("account") },
            loadingMore: model.loadingMore,
            onLoadMore: model.hasMore ? { model.loadMore() } : nil
        ) {
            CollectionHero(
                kind: "HISTORY",
                title: tr("History"),
                description: tr("From your YouTube Music account. Remove a song with its More menu."),
                facts: Format.joined([Format.songCount(songs.count)], "  •  ")
            ) {
                ZStack {
                    RoundedRectangle(cornerRadius: Appearance.sizes.artworkRadius, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [colors.secondary, colors.tertiary],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    Symbol("history", size: 96, fill: 1, color: colors.onSecondary)
                }
            } actions: {
                HeroButton(
                    text: tr("Play"),
                    symbol: "play_arrow",
                    wavy: true,
                    burst: "play"
                ) {
                    app.player.play(songs, at: 0, from: context)
                }
                .disabled(songs.isEmpty)

                HeroButton(
                    text: tr("Refresh"),
                    variant: .tonal,
                    symbol: "refresh",
                    busy: model.loading
                ) {
                    model.reload()
                }
                .disabled(!signedIn || model.loading)
            }
        }
        .task(id: app.library.signedIn) {
            if signedIn {
                model.load()
            }
        }
    }
}
