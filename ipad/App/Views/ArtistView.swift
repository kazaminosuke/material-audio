// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Artist and channel page (qml/views/ArtistView.qml).
struct ArtistView: View {
    let artist: Card

    init(artist: Card) {
        self.artist = artist
    }

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still
    @State private var heroShowsLogo = false

    private var page: Page { .artist(artist) }
    private var margin: CGFloat { Appearance.sizes.pageMargin }

    var body: some View {
        let model = app.library.collection(page)
        let card = model.card ?? artist
        let topSongs = model.topSongs
        let videos = model.videos
        let releases = model.releases
        // the videos are mostly the songs again: only a channel without songs,
        // as of covers, is shown by them
        let showsVideos = topSongs.isEmpty && !videos.isEmpty
        let showAlbums = !releases.isEmpty || videos.isEmpty || model.hasMoreReleases
        let artistName = model.title.isEmpty ? card.title : model.title
        let context = PlayContext(id: "artist:\(card.id)", name: artistName)
        let heroLogoURL: URL? = (app.settings.artistInfo && app.settings.artistLogos
            && app.artistInfo.artistId == card.id) ? app.artistInfo.logoUrl : nil

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                CollectionHero(
                    artworkURL: model.artworkURL ?? card.artworkURL,
                    circular: true,
                    kind: "ARTIST",
                    title: artistName,
                    logoURL: heroLogoURL,
                    onLogoDisplayed: { heroShowsLogo = $0 },
                    titleSize: 38
                ) {
                    HeroButton(
                        text: tr("Play"),
                        symbol: "play_arrow",
                        wavy: true,
                        burst: "play"
                    ) {
                        let source = topSongs.isEmpty ? videos : topSongs
                        app.player.play(source, at: 0, from: context)
                    }
                    .disabled(topSongs.isEmpty && videos.isEmpty)

                    if app.library.signedIn, let subscribed = model.subscribed {
                        HeroButton(
                            text: subscribed ? tr("Subscribed") : tr("Subscribe"),
                            variant: subscribed ? .outlined : .tonal,
                            symbol: subscribed ? "how_to_reg" : "person_add",
                            busy: model.busy
                        ) {
                            model.toggleSubscribed()
                        }
                        .disabled(model.busy)
                    }
                }

                if model.loading {
                    VStack(spacing: 12) {
                        LoadingSpinner()
                        StyledText(
                            tr("Loading albums…"),
                            size: Appearance.fontSize.small,
                            color: colors.onSurfaceVariant,
                            lines: 1
                        )
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 240)
                    .transition(.pageReveal(still))
                }

                // Top Songs
                if !topSongs.isEmpty {
                    sectionHeading(
                        title: tr("Top Songs"),
                        symbol: "music_note",
                        iconShape: "pill",
                        seeAll: model.hasAllSongs ? { ui.open(.artistSongs(card)) } : nil
                    )

                    ForEach(Array(topSongs.enumerated()), id: \.offset) { index, song in
                        SongRow(
                            index: index,
                            song: song,
                            songs: topSongs,
                            context: context
                        )
                        .padding(.horizontal, margin)
                    }
                }

                // Videos
                if !model.loading && showsVideos {
                    sectionHeading(
                        title: tr("Videos"),
                        symbol: "smart_display",
                        iconShape: "clamShell",
                        seeAll: model.hasAllVideos ? { ui.open(.artistVideos(card)) } : nil
                    )

                    // in a stack of its own: rows of one lazy stack with the numbers
                    // the songs above have are not drawn
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(videos.enumerated()), id: \.offset) { index, video in
                            SongRow(
                                index: index,
                                song: video,
                                songs: videos,
                                context: context
                            )
                            .padding(.horizontal, margin)
                        }
                    }
                }

                // Albums & Singles
                if !model.loading && showAlbums {
                    sectionHeading(
                        title: tr("Albums & Singles"),
                        symbol: "album",
                        iconShape: "sunny"
                    )

                    if releases.isEmpty {
                        EmptyState(symbol: "album", title: tr("No Albums Found"))
                            .frame(maxWidth: .infinity)
                            .transition(.pageReveal(still))
                    } else {
                        // as many of one width as fit, from the left (Flow)
                        let cardSize = Appearance.sizes.cardSize
                        let gridCols = [GridItem(.adaptive(minimum: cardSize, maximum: cardSize), spacing: Appearance.sizes.shelfGap, alignment: .top)]
                        LazyVGrid(columns: gridCols, alignment: .leading, spacing: Appearance.sizes.shelfGap) {
                            ForEach(releases) { album in
                                MediaCard(
                                    artworkURL: album.artworkURL,
                                    title: album.title,
                                    subtitle: String(album.releaseDate.prefix(4)),
                                    cardID: album.id
                                ) {
                                    ui.open(.album(album))
                                }
                                .frame(height: cardSize + 64, alignment: .top)
                            }
                        }
                        .padding(.horizontal, margin)
                    }
                }

                if model.hasMoreReleases || model.loadingReleases {
                    HStack {
                        Spacer()
                        TextButton(
                            tr("Show All Releases"),
                            variant: .tonal,
                            symbol: "unfold_more",
                            busy: model.loadingReleases
                        ) {
                            model.loadAllReleases()
                        }
                        .disabled(model.loadingReleases)
                        Spacer()
                    }
                    .frame(height: 64)
                }

                // Wikipedia, Wikidata and Commons
                ArtistAbout(artist: card, margin: margin, hideLogo: heroShowsLogo)
            }
            .background {
                GeometryReader { geo in
                    let minY = geo.frame(in: .named("artistScroll")).minY
                    Color.clear
                        .preference(key: PageScrolledKey.self, value: minY < Appearance.sizes.topBarHeight - 8)
                }
            }
            .padding(.top, Appearance.sizes.topBarHeight)
            .padding(.bottom, Appearance.sizes.playerBarClearance)
            .overscrollStretch()
        }
        .coordinateSpace(name: "artistScroll")
        .task(id: artist.id) {
            heroShowsLogo = false
            model.load()
            app.artistInfo.lookUp(artist)
            tellSongs(of: model)
        }
        .onChange(of: model.loading) { tellSongs(of: model) }
    }

    /// What tells the artist from others of the name, for the logo.
    private func tellSongs(of model: CollectionModel) {
        guard !model.loading else { return }
        app.artistInfo.knowSongs((model.topSongs + model.videos).map(\.title) + model.releases.map(\.title), of: artist.id)
    }

    private func sectionHeading(
        title: String,
        symbol: String,
        iconShape: String,
        seeAll: (() -> Void)? = nil
    ) -> some View {
        SectionHeader(title, symbol: symbol, iconShape: iconShape, seeAll: seeAll)
            .padding(.horizontal, margin)
            .padding(.top, 24)
            .padding(.bottom, 10)
            .transition(.pageReveal(still))
    }
}
