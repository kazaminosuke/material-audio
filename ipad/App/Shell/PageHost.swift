// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Whether the page showing is scrolled by 8 pt or more, driving `MainView`'s
/// top `EdgeFade`. The PC waits until the margin under the top bar has gone as
/// well (`contentY > originY + 8`), and its pages show through the bar until then.
struct PageScrolledKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

extension AnyTransition {
    /// `Reveal.shown` of the PC's pages (src/motion/Reveal.h): springs in from a
    /// little smaller while it fades up, and shrinks away fading.
    static func pageReveal(_ still: Stillness, overshoot: Double = 2.2) -> AnyTransition {
        guard !still.performance else { return .identity }
        let small = AnyTransition.scale(scale: 0.85)
        let shown = AnyTransition.opacity.animation(.easeOut(duration: 0.2))
            .combined(with: small.animation(Motion.outBack(0.44, overshoot: overshoot)))
        let gone = AnyTransition.opacity.animation(.easeIn(duration: 0.15))
            .combined(with: small.animation(.easeIn(duration: 0.17)))
        return .asymmetric(insertion: shown, removal: gone)
    }

    /// The same for what a list takes the place of: it makes room at once.
    static func listReveal(_ still: Stillness) -> AnyTransition {
        .asymmetric(insertion: .pageReveal(still), removal: .identity)
    }
}

/// The pages, one for each step of the back history (`UiState.places`). Keeps
/// the top page and one page behind it built so going back restores scroll
/// position immediately, with Material shared-axis / fade-through entrance
/// motion (qml/shell/PageHost.qml).
struct PageHost: View {
    @Binding var scrolled: Bool
    var heroDestination: HeroDestination?

    init(scrolled: Binding<Bool>, heroDestination: HeroDestination? = nil) {
        self._scrolled = scrolled
        self.heroDestination = heroDestination
    }

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.stillness) private var still

    /// Pages kept built behind the one showing.
    private let keptPages = 1

    @State private var entranceOpacity: Double = 1
    @State private var entranceOffsetX: CGFloat = 0
    @State private var entranceOffsetY: CGFloat = 0
    @State private var entranceTask: Task<Void, Never>?
    @State private var lastTopPage: Page?
    @State private var lastHeroDestination: HeroDestination?

    private var topID: Int {
        ui.places.last?.id ?? 0
    }

    private func triggerReturningHeroIfNeeded(from previous: Page?) {
        guard ui.move == .back,
              !still.reduceMotion,
              !still.performance,
              let previous,
              let dest = lastHeroDestination,
              !dest.rect.isEmpty
        else { return }

        let card: Card?
        let circular: Bool
        switch previous {
        case let .album(c):
            card = c
            circular = false
        case let .artist(c):
            card = c
            circular = true
        case let .playlist(c):
            card = c
            circular = false
        case let .podcast(c):
            card = c
            circular = false
        default:
            card = nil
            circular = false
        }
        guard let card, let url = card.artworkURL, !url.isEmpty, !card.id.isEmpty else { return }
        ui.hero = UiState.Hero(
            artworkURL: url,
            circular: circular,
            from: dest.rect,
            fromRadius: dest.radius,
            card: card.id,
            returning: true
        )
    }

    private func animateEntrance() {
        entranceTask?.cancel()
        entranceTask = nil
        guard !still.performance else {
            entranceOpacity = 1
            entranceOffsetX = 0
            entranceOffsetY = 0
            return
        }
        let step: CGFloat = switch ui.move {
        case .forward: 1
        case .back: -1
        // on the PC a sidebar page is a step of the history too (LibraryStore::navigate)
        case .jump: ui.canGoBack ? 1 : 0
        }
        entranceOpacity = 0
        entranceOffsetX = still.reduceMotion ? 0 : step * 24
        entranceOffsetY = (still.reduceMotion || step != 0) ? 0 : 14

        entranceTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.21)) {
                entranceOpacity = 1
            }
            withAnimation(Motion.emphasizedDecel(0.35)) {
                entranceOffsetX = 0
            }
            withAnimation(Motion.emphasizedDecel(0.4)) {
                entranceOffsetY = 0
            }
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
                .transformPreference(PageScrolledKey.self) { value in
                    if !isTop { value = false }
                }
                .opacity(isTop ? entranceOpacity : 0)
                .offset(x: isTop ? entranceOffsetX : 0, y: isTop ? entranceOffsetY : 0)
                .allowsHitTesting(isTop)
                .accessibilityHidden(!isTop)
                .zIndex(isTop ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            lastTopPage = ui.page
        }
        .onPreferenceChange(PageScrolledKey.self) { value in
            scrolled = value
        }
        .onChange(of: heroDestination) { _, dest in
            if let dest { lastHeroDestination = dest }
        }
        .onChange(of: topID) { _, _ in
            let previous = lastTopPage
            lastTopPage = ui.page
            triggerReturningHeroIfNeeded(from: previous)
            lastHeroDestination = nil
            animateEntrance()
        }
        .onDisappear {
            entranceTask?.cancel()
            entranceTask = nil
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
        case .podcasts:
            PodcastsView()
        case .offline:
            OfflineView()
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
        case let .podcast(card):
            PodcastView(podcast: card)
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
