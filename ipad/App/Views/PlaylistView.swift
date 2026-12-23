// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A playlist detail page (qml/views/PlaylistView.qml).
struct PlaylistView: View {
    let playlist: Card

    init(playlist: Card) {
        self.playlist = playlist
    }

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme
    @State private var folderPickerPresented = false
    @State private var filePickerPresented = false

    private var page: Page { .playlist(playlist) }

    var body: some View {
        let model = app.library.collection(page)
        let card = model.card ?? playlist
        let allSongs = model.songs
        let shownSongs = model.displayed
        let totalMs = allSongs.reduce(0) { $0 + max(0, $1.durationMs) }
        let query = model.filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = card.isLocal ? "LOCAL PLAYLIST" : card.isSmart ? "SMART PLAYLIST" : "PLAYLIST"
        let title = model.title.isEmpty ? card.title : model.title
        let description = model.description.isEmpty ? card.description : model.description
        let songCount = card.isSmart
            ? allSongs.count
            : (card.songCount >= 0 ? card.songCount : allSongs.count)
        let context = PlayContext(id: "playlist:\(card.id)", name: title)

        Group {
            if card.id.isEmpty {
                EmptyState(symbol: "queue_music", title: tr("Playlist Unavailable"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                SongListPage(
                    songs: shownSongs,
                    context: context,
                    loading: model.loading && allSongs.isEmpty,
                    showsEmpty: allSongs.isEmpty || shownSongs.isEmpty,
                    emptySymbol: allSongs.isEmpty ? "music_note" : "search_off",
                    emptyTitle: allSongs.isEmpty ? tr("No Songs") : tr("No Results for “%1”", query),
                    emptyDescription: !allSongs.isEmpty
                        ? tr("Check the spelling or try a new search.")
                        : card.isLocal
                        ? tr("Add tracks from anywhere on your computer, or drop them here.")
                        : card.isSmart
                        ? tr("No songs meet its rules yet. Songs you play here are added as you listen.")
                        : tr("Add songs from Search using the More menu."),
                    allowsPlaylistRemoval: model.editable,
                    removalPlaylist: card,
                    reorderable: model.canReorder,
                    onMove: { from, to in model.move(from: from, to: to) },
                    loadingMore: model.loadingMore,
                    onLoadMore: model.hasMore ? { model.loadMore() } : nil
                ) {
                    CollectionHero(
                        artworkURL: model.artworkURL ?? card.artworkURL,
                        kind: kind,
                        title: title,
                        fallbackKey: card.id.isEmpty ? title : card.id,
                        description: description,
                        facts: Format.joined(
                            [
                                card.isSmart ? "" : card.ownerDisplayName,
                                Format.songCount(songCount),
                                Format.totalDuration(totalMs),
                            ],
                            "  •  "
                        )
                    ) {
                        HeroButton(
                            text: tr("Play"),
                            symbol: "play_arrow",
                            wavy: true,
                            burst: "play",
                            asWideAs: [HeroButtonWords(text: tr("Play"), extra: 28), HeroButtonWords(text: tr("Shuffle"))]
                        ) {
                            app.player.playInOrder(shownSongs, from: context)
                        }
                        .disabled(shownSongs.isEmpty)

                        // Play's twin in the primary's softer tone
                        HeroButton(
                            text: tr("Shuffle"),
                            symbol: "shuffle",
                            wavy: true,
                            burst: "play",
                            asWideAs: [HeroButtonWords(text: tr("Play"), extra: 28), HeroButtonWords(text: tr("Shuffle"))],
                            background: colors.primaryContainer,
                            hoverBackground: colors.primaryContainerHover,
                            rippleColor: colors.primaryContainerActive,
                            labelColor: colors.onPrimaryContainer
                        ) {
                            app.player.shufflePlay(shownSongs, from: context)
                        }
                        .disabled(shownSongs.isEmpty)

                        if !card.isLocal && !card.isSmart && !model.editable,
                           app.library.signedIn,
                           let isSaved = model.saved {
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

                        if card.isLocal {
                            HeroButton(
                                text: tr("Add Tracks"),
                                variant: .tonal,
                                symbol: "add",
                                busy: app.localFiles.copying
                            ) {
                                filePickerPresented = true
                            }
                        }

                        if card.isSmart {
                            HeroButton(
                                text: tr("Edit Rules"),
                                variant: .tonal,
                                symbol: "edit"
                            ) {
                                ui.dialog = .smartPlaylist(id: card.id, template: nil)
                            }
                        }

                        if !card.id.isEmpty {
                            PlaylistProfileButton(playlistID: card.id, playlistName: title)
                        }
                    }
                }
                .musicPicker(
                    folderPresented: $folderPickerPresented,
                    filesPresented: $filePickerPresented,
                    playlistID: card.isLocal ? card.id : nil
                )
            }
        }
        .task(id: playlist.id) {
            model.load()
        }
    }
}

private struct PlaylistProfileButton: View {
    let playlistID: String
    let playlistName: String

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
            ui.dialog = .playbackProfile(id: "playlist:\(playlistID)", name: playlistName)
        }
    }
}
