// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Search page: recent searches, search history, and categories when empty;
/// filter chips, suggestions, lyrics matches, and categorised results after
/// (qml/views/SearchView.qml).
struct SearchView: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still

    @State private var containerWidth: CGFloat = 900
    @State private var lyricsAsked = false

    init() {}

    private var margin: CGFloat { Appearance.sizes.pageMargin }
    private var gridGap: CGFloat { Appearance.sizes.shelfGap }
    private var gridAvailable: CGFloat { max(140, containerWidth - 2 * margin + gridGap) }
    private var gridColumns: Int { max(1, Int(floor(gridAvailable / 200))) }
    private var gridTile: CGFloat { max(110, gridAvailable / CGFloat(gridColumns) - gridGap) }

    private var trimmedQuery: String {
        app.search.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var empty: Bool { trimmedQuery.isEmpty }
    private var youtubeQuery: Bool { !empty && !app.search.isCatchphrase && !app.search.isLink }
    private var findsLyrics: Bool { !empty && app.lyricsSearch.count > 0 }
    private var lyricsFirst: Bool { app.lyricsSearch.phrase || lyricsAsked }

    var body: some View {
        let search = app.search
        let innerWidth = max(0, containerWidth - 2 * margin)

        ScrollView {
            ZStack(alignment: .topLeading) {
                Stickers("search", count: 4)
                    .frame(maxWidth: .infinity)
                    .frame(height: 220)
                    .padding(.top, Appearance.sizes.topBarHeight)

                VStack(alignment: .leading, spacing: 0) {
                    GeometryReader { geo in
                        let minY = geo.frame(in: .named("searchScroll")).minY
                        Color.clear
                            .preference(key: PageScrolledKey.self, value: minY < Appearance.sizes.topBarHeight + 16)
                    }
                    .frame(height: 0)

                    // Empty state: recent searches, played from search, categories
                    if empty {
                        VStack(alignment: .leading, spacing: 0) {
                            emptyContent(innerWidth: innerWidth)
                        }
                        .transition(.pageReveal(still))
                    }

                    // Catchphrase easter egg
                    if !empty && search.isCatchphrase {
                        VStack(spacing: 16) {
                            Symbol("auto_awesome", size: 42, fill: 1, color: colors.primary)
                                .frame(width: 48, height: 48)
                            TitleText(UiState.catchphrase, size: Appearance.fontSize.headline, lines: 2)
                            StyledText(tr("You found it."), size: Appearance.fontSize.small, color: colors.onSurfaceVariant, lines: 1)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 360)
                        .transition(.pageReveal(still))
                    }

                    // Filter chips & suggestions
                    if youtubeQuery {
                        VStack(alignment: .leading, spacing: 10) {
                            FlowLayout(spacing: 8) {
                                let filters: [(title: String, filter: Search.Filter)] = [
                                    (tr("All Results"), .all),
                                    (tr("Songs"), .songs),
                                    (tr("Albums"), .albums),
                                    (tr("Artists"), .artists),
                                    (tr("Playlists"), .playlists),
                                    (tr("Podcasts"), .podcasts),
                                    (tr("Episodes"), .episodes),
                                ]
                                ForEach(filters, id: \.filter) { item in
                                    let active = search.filter == item.filter
                                    TextButton(
                                        item.title,
                                        variant: active ? .tonal : .outlined
                                    ) {
                                        search.filter = item.filter
                                    }
                                }

                                if findsLyrics && !app.lyricsSearch.phrase {
                                    TextButton(
                                        tr("In the Lyrics") + "  \(app.lyricsSearch.count)",
                                        variant: lyricsAsked ? .tonal : .outlined,
                                        symbol: "lyrics"
                                    ) {
                                        lyricsAsked.toggle()
                                    }
                                }
                            }

                            let suggestions = search.suggestions.filter {
                                $0.lowercased() != trimmedQuery.lowercased()
                            }
                            if !suggestions.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        ForEach(suggestions, id: \.self) { suggestion in
                                            Chip(
                                                suggestion,
                                                symbol: "search",
                                                maximumWidth: min(320, innerWidth)
                                            ) {
                                                search.useSuggestion(suggestion)
                                            }
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                                .frame(height: 36)
                                .accessibilityLabel(tr("Search suggestions"))
                                .transition(.pageReveal(still))
                            }
                        }
                        .padding(.horizontal, margin)
                        .transition(.pageReveal(still))
                    }

                    // Link hint
                    if search.isLink && !search.hasResults && !search.searching {
                        StyledText(
                            tr("Press Search on the keyboard to open a YouTube Music link."),
                            size: Appearance.fontSize.small,
                            color: colors.onSurfaceVariant,
                            lines: nil
                        )
                        .padding(.horizontal, margin)
                        .padding(.top, 12)
                        .transition(.pageReveal(still))
                    }

                    // Searching spinner
                    if !empty && !search.isCatchphrase && search.searching {
                        VStack(spacing: 12) {
                            LoadingSpinner()
                            StyledText(
                                tr("Searching YouTube Music…"),
                                size: Appearance.fontSize.small,
                                color: colors.onSurfaceVariant,
                                lines: 1
                            )
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 280)
                        .transition(.pageReveal(still))
                    }

                    // No results
                    if !empty && !search.isCatchphrase && !search.searching && !search.hasResults
                        && !search.isLink && !search.failed && !search.canLoadMore
                        && app.lyricsSearch.count == 0 {
                        EmptyState(
                            symbol: "search_off",
                            title: tr("No Results for “%1”", trimmedQuery),
                            description: tr("Check the spelling or try a new search.")
                        )
                        .frame(maxWidth: .infinity)
                        .frame(height: 360)
                        .transition(.pageReveal(still))
                    }

                    // Search failure
                    if youtubeQuery && search.failed {
                        VStack(alignment: .leading, spacing: 10) {
                            StyledText(
                                tr("Could not load search results."),
                                size: Appearance.fontSize.small,
                                lines: nil
                            )
                            TextButton(tr("Retry Search"), symbol: "refresh") {
                                search.retry()
                            }
                        }
                        .padding(.horizontal, margin)
                        .transition(.pageReveal(still))
                    }

                    // Lyrics matches first when phrase or requested
                    if findsLyrics && lyricsFirst {
                        LyricMatches(margin: margin)
                            .transition(.pageReveal(still))
                    }

                    // Main results
                    if !empty && !search.isCatchphrase && !search.searching && search.hasResults {
                        resultsSections
                            .transition(.pageReveal(still))
                    }

                    // Lyrics matches below results otherwise
                    if findsLyrics && !lyricsFirst {
                        LyricMatches(margin: margin)
                            .transition(.pageReveal(still))
                    }

                    // Load More Results
                    if youtubeQuery && search.canLoadMore {
                        TextButton(
                            tr("Load More Results"),
                            variant: .tonal,
                            busy: search.loadingMore
                        ) {
                            search.loadMore()
                        }
                        .disabled(search.searching || search.loadingMore)
                        .padding(.horizontal, margin)
                        .transition(.pageReveal(still))
                    }
                }
                .padding(.top, Appearance.sizes.topBarHeight + 24)
                .padding(.bottom, Appearance.sizes.playerBarClearance)
            }
            .overscrollStretch()
        }
        .coordinateSpace(name: "searchScroll")
        .offeredWidth { containerWidth = $0 }
        .onChange(of: app.search.query) { _, newValue in
            app.lyricsSearch.query = (app.search.isCatchphrase || app.search.isLink) ? "" : newValue
            lyricsAsked = false
        }
        .onAppear {
            app.lyricsSearch.query = (app.search.isCatchphrase || app.search.isLink) ? "" : app.search.query
        }
    }

    @ViewBuilder
    private func emptyContent(innerWidth: CGFloat) -> some View {
        let search = app.search

        TextButton(tr("Recognize Song"), variant: .tonal, symbol: "mic") {
            ui.dialog = .recognizeSong
        }
        .padding(.horizontal, margin)
        .padding(.bottom, 14)

        if !search.recent.isEmpty {
            HStack {
                TitleText(tr("Recent Searches"), size: Appearance.fontSize.title, lines: 1)
                Spacer()
                TextButton(tr("Clear"), variant: .text) {
                    search.clearRecent()
                }
            }
            .frame(height: 48)
            .padding(.horizontal, margin)

            FlowLayout(spacing: 8) {
                ForEach(search.recent, id: \.self) { query in
                    RecentSearchChip(
                        text: query,
                        onSelect: { search.useRecent(query) },
                        onRemove: { search.removeRecent(query) }
                    )
                }
            }
            .padding(.horizontal, margin)
            .padding(.bottom, 18)
        }

        if !search.history.isEmpty {
            HStack {
                TitleText(tr("Played from Search"), size: Appearance.fontSize.title, lines: 1)
                Spacer()
                TextButton(tr("Clear"), variant: .text) {
                    search.clearHistory()
                }
            }
            .frame(height: 48)
            .padding(.horizontal, margin)

            ForEach(Array(search.historyPreview.enumerated()), id: \.offset) { index, song in
                SongRow(
                    index: index,
                    song: song,
                    songs: search.historyPreview,
                    showsNumber: false,
                    fromSearch: true
                )
                .padding(.horizontal, margin)
            }
        }

        StyledText(
            tr("Browse Categories"),
            size: 32,
            weight: .bold,
            lines: 1
        )
        .padding(.horizontal, margin)
        .padding(.top, search.history.isEmpty ? 0 : 26)
        .padding(.bottom, 18)

        let genreSpacing: CGFloat = 16
        let genreCols = max(2, Int(floor((innerWidth + genreSpacing) / (Appearance.sizes.cardSize + genreSpacing))))
        let genreWidth = floor((innerWidth - CGFloat(genreCols - 1) * genreSpacing) / CGFloat(genreCols))
        let genreGridColumns = Array(repeating: GridItem(.fixed(max(100, genreWidth)), spacing: genreSpacing), count: genreCols)

        LazyVGrid(columns: genreGridColumns, alignment: .leading, spacing: genreSpacing) {
            ForEach(Genres.featured) { genre in
                GenreCard(
                    name: genre.name,
                    symbol: genre.symbol,
                    startColor: genre.startColor,
                    endColor: genre.endColor,
                    width: max(100, genreWidth)
                ) {
                    app.search.query = genre.name
                }
            }
        }
        .padding(.horizontal, margin)
    }

    @ViewBuilder
    private var resultsSections: some View {
        let search = app.search
        let cardGridColumns = Array(repeating: GridItem(.fixed(gridTile), spacing: gridGap, alignment: .top), count: gridColumns)

        VStack(alignment: .leading, spacing: 0) {
            if !search.songs.isEmpty {
                let showingEpisodes = search.filter == .episodes
                let episodeContext = showingEpisodes
                    ? PlayContext(id: "podcast:search", name: tr("Episodes"))
                    : nil
                SectionHeader(
                    showingEpisodes ? tr("Episodes") : tr("Songs"),
                    symbol: showingEpisodes ? "podcasts" : "music_note",
                    iconShape: "pill"
                )
                    .padding(.horizontal, margin)
                Spacer().frame(height: 10)

                ForEach(Array(search.songs.enumerated()), id: \.offset) { index, song in
                    SongRow(
                        index: index,
                        song: song,
                        songs: search.songs,
                        context: episodeContext,
                        showsNumber: false,
                        fromSearch: true
                    )
                    .padding(.horizontal, margin)
                }
            }

            if !search.albums.isEmpty {
                VStack(alignment: .leading, spacing: 13) {
                    SectionHeader(tr("Albums"), symbol: "album", iconShape: "sunny")
                    LazyVGrid(columns: cardGridColumns, alignment: .leading, spacing: gridGap) {
                        ForEach(search.albums) { album in
                            MediaCard(
                                artworkURL: album.artworkURL,
                                title: album.title,
                                subtitle: album.detail,
                                artworkSize: gridTile,
                                cardID: album.id
                            ) {
                                ui.open(.album(album))
                            }
                        }
                    }
                }
                .padding(.horizontal, margin)
                .padding(.top, search.songs.isEmpty ? 0 : 28)
            }

            if !search.artists.isEmpty {
                VStack(alignment: .leading, spacing: 13) {
                    SectionHeader(tr("Artists"), symbol: "person", iconShape: "cookie12")
                    LazyVGrid(columns: cardGridColumns, alignment: .leading, spacing: gridGap) {
                        ForEach(search.artists) { artist in
                            MediaCard(
                                artworkURL: artist.artworkURL,
                                title: artist.title,
                                circular: true,
                                badgeSymbol: "chevron_right",
                                artworkSize: gridTile,
                                titleLines: 1,
                                cardID: artist.id
                            ) {
                                ui.open(.artist(artist))
                            }
                        }
                    }
                }
                .padding(.horizontal, margin)
                .padding(.top, (search.songs.isEmpty && search.albums.isEmpty) ? 0 : 28)
            }

            if !search.playlists.isEmpty {
                VStack(alignment: .leading, spacing: 13) {
                    SectionHeader(tr("Playlists"), symbol: "queue_music", iconShape: "bun")
                    LazyVGrid(columns: cardGridColumns, alignment: .leading, spacing: gridGap) {
                        ForEach(search.playlists) { playlist in
                            MediaCard(
                                artworkURL: playlist.artworkURL,
                                title: playlist.title,
                                fallbackKey: playlist.id.isEmpty ? playlist.title : playlist.id,
                                subtitle: playlist.ownerDisplayName,
                                artworkSize: gridTile,
                                cardID: playlist.id
                            ) {
                                ui.open(.playlist(playlist))
                            }
                        }
                    }
                }
                .padding(.horizontal, margin)
                .padding(.top, (search.songs.isEmpty && search.albums.isEmpty && search.artists.isEmpty) ? 0 : 28)
            }

            if !search.podcasts.isEmpty {
                VStack(alignment: .leading, spacing: 13) {
                    SectionHeader(tr("Podcasts"), symbol: "podcasts", iconShape: "bun")
                    LazyVGrid(columns: cardGridColumns, alignment: .leading, spacing: gridGap) {
                        ForEach(search.podcasts) { podcast in
                            MediaCard(
                                artworkURL: podcast.artworkURL,
                                placeholderSymbol: "podcasts",
                                title: podcast.title,
                                fallbackKey: podcast.id.isEmpty ? podcast.title : podcast.id,
                                subtitle: podcast.detail,
                                artworkSize: gridTile,
                                cardID: podcast.id
                            ) {
                                ui.open(.podcast(podcast))
                            }
                        }
                    }
                }
                .padding(.horizontal, margin)
                .padding(.top, (search.songs.isEmpty && search.albums.isEmpty && search.artists.isEmpty && search.playlists.isEmpty) ? 0 : 28)
            }
        }
        .padding(.top, 18)
    }
}

private struct RecentSearchChip: View {
    let text: String
    let onSelect: () -> Void
    let onRemove: () -> Void

    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still
    @State private var hovered = false
    @State private var pressed = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Button {
                TouchTracker.shared.press(onSelect)
            } label: {
                HStack(spacing: 6) {
                    Symbol("history", size: 18, color: colors.onSurfaceVariant)
                    StyledText(text, size: Appearance.fontSize.small, lines: 1)
                        .frame(maxWidth: 260, alignment: .leading)
                }
                .padding(.leading, 10)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainPressStyle(pressed: $pressed))
            .focused($focused)

            IconButton(
                "close",
                label: tr("Remove from recent searches"),
                size: 28,
                iconSize: 16,
                action: onRemove
            )
            .padding(.trailing, 4)
        }
        .frame(height: 36)
        .background(
            Capsule(style: .circular)
                .fill(
                    pressed ? colors.surfaceContainerHighest
                        : hovered ? colors.surfaceContainerHigh
                        : colors.surfaceContainer
                )
                .animation(still.performance ? nil : Motion.fast, value: hovered)
                .animation(still.performance ? nil : Motion.fast, value: pressed)
        )
        .overlay(
            Capsule(style: .circular)
                .strokeBorder(focused ? colors.secondary : colors.outlineVariant, lineWidth: focused ? 2 : 1)
        )
        .scaleEffect(pressed ? 0.96 : 1)
        .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: pressed)
        .onHover { hovered = $0 }
        .onDisappear { pressed = false }
    }
}
