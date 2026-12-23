// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// An album detail page (qml/views/AlbumView.qml).
struct AlbumView: View {
    let album: Card

    init(album: Card) {
        self.album = album
    }

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui

    private var page: Page { .album(album) }

    var body: some View {
        let model = app.library.collection(page)
        let songs = model.songs
        let totalMs = songs.reduce(0) { $0 + max(0, $1.durationMs) }
        let context = PlayContext(id: "album:\(album.id)", name: model.title.isEmpty ? album.title : model.title)
        let releaseFact = !model.facts.isEmpty ? model.facts : album.releaseDate

        SongListPage(
            songs: songs,
            context: context,
            loading: model.loading && songs.isEmpty,
            loadingText: tr("Loading album…"),
            showsEmpty: !model.loading && songs.isEmpty,
            emptySymbol: "album",
            emptyTitle: tr("No Songs"),
            loadingMore: model.loadingMore,
            onLoadMore: model.hasMore ? { model.loadMore() } : nil
        ) {
            CollectionHero(
                artworkURL: model.artworkURL ?? album.artworkURL,
                kind: "ALBUM",
                title: model.title.isEmpty ? album.title : model.title,
                description: model.description.isEmpty ? album.detail : model.description,
                facts: Format.joined(
                    [releaseFact, Format.songCount(songs.count), Format.totalDuration(totalMs)],
                    "  •  "
                )
            ) {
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
                    text: tr("Shuffle"),
                    variant: .tonal,
                    symbol: "shuffle"
                ) {
                    app.player.shufflePlay(songs, from: context)
                }
                .disabled(songs.isEmpty)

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

                if !album.id.isEmpty {
                    AlbumProfileButton(albumID: album.id, albumName: model.title.isEmpty ? album.title : album.title)
                }
            }
        }
        .task(id: album.id) {
            model.load()
        }
    }
}

private struct AlbumProfileButton: View {
    let albumID: String
    let albumName: String

    @Environment(UiState.self) private var ui
    @Environment(\.heroActionsMetrics) private var metrics

    var body: some View {
        let size: CGFloat = metrics.compactActions ? metrics.actionSize : 48
        TextButton(
            tr("Playback Profile"),
            variant: .tonal,
            symbol: "tune",
            iconOnly: true,
            compactSize: size,
            height: size
        ) {
            ui.dialog = .playbackProfile(id: "album:\(albumID)", name: albumName)
        }
    }
}
