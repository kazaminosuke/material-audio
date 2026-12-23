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

    private var page: Page { .artist(artist) }
    private var margin: CGFloat { Appearance.sizes.pageMargin }

    var body: some View {
        let model = app.library.collection(page)
        let card = model.card ?? artist
        let topSongs = model.topSongs
        let videos = model.videos
        let releases = model.releases
        let hasVideos = !videos.isEmpty
        let showAlbums = !releases.isEmpty || !hasVideos || model.hasMoreReleases
        let artistName = model.title.isEmpty ? card.title : model.title
        let context = PlayContext(id: "artist:\(card.id)", name: artistName)

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                GeometryReader { geo in
                    let minY = geo.frame(in: .named("artistScroll")).minY
                    Color.clear
                        .preference(key: PageScrolledKey.self, value: minY < Appearance.sizes.topBarHeight - 8)
                }
                .frame(height: 0)

                CollectionHero(
                    artworkURL: model.artworkURL ?? card.artworkURL,
                    circular: true,
                    kind: "ARTIST",
                    title: artistName,
                    facts: model.subscribers,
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
                    .disabled(topSongs.isEmpty && !hasVideos)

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

                if model.loading && topSongs.isEmpty && releases.isEmpty && videos.isEmpty {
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
                if hasVideos {
                    sectionHeading(
                        title: tr("Videos"),
                        symbol: "smart_display",
                        iconShape: "clamShell",
                        seeAll: model.hasAllVideos ? { ui.open(.artistVideos(card)) } : nil
                    )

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
                            .padding(.vertical, 24)
                    } else {
                        let gridCols = [GridItem(.adaptive(minimum: Appearance.sizes.cardSize), spacing: Appearance.sizes.shelfGap, alignment: .top)]
                        LazyVGrid(columns: gridCols, alignment: .leading, spacing: Appearance.sizes.shelfGap) {
                            ForEach(releases) { album in
                                MediaCard(
                                    artworkURL: album.artworkURL,
                                    placeholderSymbol: "album",
                                    title: album.title,
                                    fallbackKey: album.id.isEmpty ? album.title : album.id,
                                    subtitle: String(album.releaseDate.prefix(4)),
                                    cardID: album.id
                                ) {
                                    ui.open(.album(album))
                                }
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
                ArtistAbout(artist: card, margin: margin)
            }
            .padding(.top, Appearance.sizes.topBarHeight)
            .padding(.bottom, Appearance.sizes.playerBarClearance)
        }
        .coordinateSpace(name: "artistScroll")
        .overscrollStretch()
        .task(id: artist.id) {
            model.load()
        }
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
    }
}
