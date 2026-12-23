// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Preference key reporting whether the active page has scrolled past 8 pt,
/// driving `MainView`'s top `EdgeFade`.
struct PageScrolledKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// The pages, one for each step of the back history (`UiState.places`). Keeps
/// the top page and one page behind it built so going back restores scroll
/// position immediately, with Material shared-axis / fade-through entrance
/// motion (qml/shell/PageHost.qml).
struct PageHost: View {
    @Binding var scrolled: Bool

    init(scrolled: Binding<Bool>) {
        self._scrolled = scrolled
    }

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.stillness) private var still

    /// Pages kept built behind the one showing.
    private let keptPages = 1

    @State private var entranceOpacity: Double = 1
    @State private var entranceOffsetX: CGFloat = 0
    @State private var entranceOffsetY: CGFloat = 0

    private var topID: Int {
        ui.places.last?.id ?? 0
    }

    private func animateEntrance() {
        guard !still.performance else {
            entranceOpacity = 1
            entranceOffsetX = 0
            entranceOffsetY = 0
            return
        }
        let step: CGFloat = switch ui.move {
        case .forward: 1
        case .back: -1
        case .jump: 0
        }
        entranceOpacity = 0
        entranceOffsetX = still.reduceMotion ? 0 : step * 24
        entranceOffsetY = (still.reduceMotion || step != 0) ? 0 : 14

        withAnimation(.easeOut(duration: 0.21)) {
            entranceOpacity = 1
        }
        withAnimation(Motion.emphasizedDecel(0.35)) {
            entranceOffsetX = 0
        }
        withAnimation(Motion.emphasizedDecel(0.4)) {
            entranceOffsetY = 0
        }
    }

    var body: some View {
        let places = ui.places
        let cutoff = max(0, places.count - keptPages - 1)

        ZStack {
            ForEach(Array(places.enumerated()), id: \.element.id) { index, place in
                let isTop = index == places.count - 1
                let built = index >= cutoff
                PageSlot(place: place, built: built) {
                    pageView(for: place.page)
                }
                .opacity(isTop ? entranceOpacity : 0)
                .offset(x: isTop ? entranceOffsetX : 0, y: isTop ? entranceOffsetY : 0)
                .allowsHitTesting(isTop)
                .accessibilityHidden(!isTop)
                .zIndex(isTop ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onPreferenceChange(PageScrolledKey.self) { value in
            scrolled = value
        }
        .onChange(of: topID) { _, _ in
            scrolled = false
            animateEntrance()
        }
    }

    @ViewBuilder
    private func pageView(for page: Page) -> some View {
        switch page {
        case .home:
            HomeView()
        case .search:
            SearchView()
        case .savedSongs:
            SavedSongsView(liked: false)
        case .likedSongs:
            SavedSongsView(liked: true)
        case .albums:
            CollectionGridView(artists: false)
        case .artists:
            CollectionGridView(artists: true)
        case .history:
            HistoryView()
        case .localFiles:
            LocalFilesView()
        case .localTracks:
            LocalTracksView()
        case .stats:
            StatsView()
        case .smartPlaylists:
            PlaylistsView(smart: true)
        case .pinnedPlaylists:
            PlaylistsView(pinnedOnly: true)
        case .playlists:
            PlaylistsView()
        case let .playlist(card):
            PlaylistView(playlist: card)
        case let .album(card):
            AlbumView(album: card)
        case let .artist(card):
            ArtistView(artist: card)
        case let .artistSongs(card):
            ArtistCollectionSongsView(page: .artistSongs(card), artist: card, title: tr("Top Songs"))
        case let .artistVideos(card):
            ArtistCollectionSongsView(page: .artistVideos(card), artist: card, title: tr("Videos"))
        }
    }
}

private struct ArtistCollectionSongsView: View {
    let page: Page
    let artist: Card
    let title: String

    @Environment(AppModel.self) private var app

    var body: some View {
        let model = app.library.collection(page)
        SongListPage(
            songs: model.displayed,
            context: PlayContext(id: "artist:\(artist.id)", name: artist.title),
            loading: model.loading && model.songs.isEmpty,
            loadingText: tr("Loading songs…"),
            showsEmpty: !model.loading && model.displayed.isEmpty,
            emptySymbol: "music_note",
            emptyTitle: tr("No Songs")
        ) {
            CollectionHero(
                artworkURL: artist.artworkURL,
                circular: true,
                kind: "ARTIST",
                title: artist.title,
                description: title,
                facts: Format.joined([Format.songCount(model.songs.count)], "  •  ")
            ) {
                HeroButton(
                    text: tr("Play"),
                    symbol: "play_arrow",
                    wavy: true,
                    burst: "play"
                ) {
                    app.player.play(
                        model.displayed,
                        at: 0,
                        from: PlayContext(id: "artist:\(artist.id)", name: artist.title)
                    )
                }
                .disabled(model.displayed.isEmpty)
            }
        }
        .task(id: page) {
            model.load()
        }
    }
}
