// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Listen Now home page (qml/views/HomeView.qml).
struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still

    @State private var containerWidth: CGFloat = 900
    @State private var greetingHovered = false
    @State private var greetingPressed = false
    @State private var greetingPulsed = false
    @State private var greetingPulseTask: Task<Void, Never>?

    init() {}

    private var margin: CGFloat { Appearance.sizes.pageMargin }

    private var hasSpotlight: Bool {
        app.player.hasSong || !app.library.recentlyPlayed.isEmpty
    }

    private var initialLoading: Bool {
        app.library.loadingHome
            && app.library.recentlyPlayed.isEmpty
            && !app.player.hasSong
            && app.library.recommendedSongs.isEmpty
            && app.library.recommendedPlaylists.isEmpty
            && app.library.recommendedAlbums.isEmpty
            && app.library.recommendedArtists.isEmpty
    }

    private var spotlightSong: Track? {
        app.player.current ?? app.library.recentlyPlayed.first
    }

    private var spotlightIsCurrent: Bool {
        guard let current = app.player.current, let spot = spotlightSong else { return false }
        return current.id == spot.id
    }

    private var greetingPart: Int {
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 5 { return 3 }
        if hour < 12 { return 0 }
        if hour < 17 { return 1 }
        if hour < 21 { return 2 }
        return 3
    }

    private var greetingShape: String {
        ["sunny", "softBurst", "flower", "ghostish"][greetingPart]
    }

    private var greetingSymbol: String {
        ["wb_sunny", "light_mode", "wb_twilight", "dark_mode"][greetingPart]
    }

    private var greetingText: String {
        switch greetingPart {
        case 0: tr("Good morning")
        case 1: tr("Good afternoon")
        case 2: tr("Good evening")
        default: tr("Up late...")
        }
    }

    private func openGenre(_ name: String) {
        app.search.query = name
        ui.show(.search)
    }

    private func playSpotlight(_ song: Track) {
        if spotlightIsCurrent {
            app.player.togglePlayback()
        } else if let idx = app.library.recentlyPlayed.firstIndex(where: { $0.id == song.id }) {
            app.player.play(app.library.recentlyPlayed, at: idx)
        } else {
            app.player.playSong(song)
        }
    }

    var body: some View {
        ScrollView {
            ZStack(alignment: .topLeading) {
                Stickers("home", count: 5)
                    .frame(maxWidth: .infinity)
                    .frame(height: 260)
                    .padding(.top, Appearance.sizes.topBarHeight)

                VStack(alignment: .leading, spacing: Appearance.sizes.sectionGap) {
                    // Heading + time-of-day greeting
                    VStack(alignment: .leading, spacing: 6) {
                        // a TitleText with its own spacing, which TitleText would override
                        StyledText("Material Audio", size: Appearance.fontSize.display, weight: .bold, rounded: true)
                            .tracking(-0.8)

                        Button {
                            TouchTracker.shared.press {
                                guard !still.performance && !still.reduceMotion else { return }
                                greetingPulseTask?.cancel()
                                greetingPulsed = true
                                greetingPulseTask = Task { @MainActor in
                                    try? await Task.sleep(for: .milliseconds(340))
                                    if !Task.isCancelled { greetingPulsed = false }
                                }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                ShapeIcon(
                                    greetingSymbol,
                                    shape: greetingShape,
                                    size: 30,
                                    iconSize: 17,
                                    color: colors.tertiaryContainer,
                                    iconColor: colors.onTertiaryContainer,
                                    hovered: greetingHovered || greetingPressed || greetingPulsed
                                )
                                .scaleEffect(greetingPressed ? 0.9 : 1)
                                .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: greetingPressed)
                                StyledText(
                                    greetingText,
                                    size: Appearance.fontSize.small,
                                    color: colors.onSurfaceVariant,
                                    lines: 1
                                )
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainPressStyle(pressed: $greetingPressed))
                        .accessibilityElement(children: .combine)
                        .accessibilityRemoveTraits(.isButton)
                        .onHover { greetingHovered = $0 }
                    }
                    .padding(.horizontal, margin)

                    // Initial loading spinner
                    if initialLoading {
                        VStack(spacing: 12) {
                            LoadingSpinner()
                            StyledText(
                                tr("Loading your music…"),
                                size: Appearance.fontSize.small,
                                color: colors.onSurfaceVariant,
                                lines: 1
                            )
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 220)
                        .transition(.pageReveal(still))
                    }

                    // Spotlight card: what is playing, or what played last
                    if !initialLoading, let song = spotlightSong {
                        spotlightCard(song)
                            .padding(.horizontal, margin)
                            .transition(.pageReveal(still))
                    }

                    // Two library shortcuts
                    if !initialLoading {
                        let signedOut = !app.library.signedIn
                        let innerWidth = max(0, containerWidth - 2 * margin)
                        let sideBySide = innerWidth >= 520

                        Group {
                            if sideBySide {
                                HStack(spacing: 12) {
                                    firstShortcut(signedOut: signedOut)
                                    secondShortcut(signedOut: signedOut)
                                }
                            } else {
                                VStack(spacing: 12) {
                                    firstShortcut(signedOut: signedOut)
                                    secondShortcut(signedOut: signedOut)
                                }
                            }
                        }
                        .padding(.horizontal, margin)
                        .transition(.pageReveal(still))
                    }

                    // Recommended Songs
                    if !app.library.recommendedSongs.isEmpty {
                        Shelf(
                            tr("Recommended Songs"),
                            symbol: "music_note",
                            iconShape: "clamShell",
                            items: app.library.recommendedSongs
                        ) { index, song in
                            MediaCard(
                                artworkURL: song.artworkURL,
                                title: song.title,
                                fallbackKey: song.uri,
                                subtitle: song.artist,
                                cardID: song.id,
                                launchesHero: false
                            ) {
                                app.player.play(app.library.recommendedSongs, at: index)
                            }
                        }
                        .transition(.pageReveal(still))
                    }

                    // Recommended Playlists
                    if !app.library.recommendedPlaylists.isEmpty {
                        Shelf(
                            tr("Recommended Playlists"),
                            symbol: "queue_music",
                            iconShape: "bun",
                            items: app.library.recommendedPlaylists
                        ) { _, playlist in
                            MediaCard(
                                artworkURL: playlist.artworkURL,
                                title: playlist.title,
                                fallbackKey: playlist.id,
                                subtitle: playlist.ownerDisplayName,
                                cardID: playlist.id
                            ) {
                                ui.open(.playlist(playlist))
                            }
                        }
                        .transition(.pageReveal(still))
                    }

                    // Refresh / Load more recommendations
                    HStack(spacing: 8) {
                        TextButton(
                            tr("Refresh Home"),
                            symbol: "refresh"
                        ) {
                            app.library.refreshHome()
                        }
                        .disabled(app.library.loadingHome)

                        if app.library.homeHasMore {
                            TextButton(tr("Load more recommendations")) {
                                app.library.loadMoreHome()
                            }
                            .disabled(app.library.loadingHome || app.library.loadingMoreHome)
                        }
                    }
                    .padding(.horizontal, margin)

                    // Pinned Playlists
                    if !app.library.pinnedPlaylists.isEmpty {
                        let shown = Array(app.library.pinnedPlaylists.prefix(8))
                        Shelf(
                            tr("Pinned Playlists"),
                            symbol: "push_pin",
                            iconShape: "flower",
                            seeAll: { ui.show(.pinnedPlaylists) },
                            items: shown
                        ) { _, playlist in
                            MediaCard(
                                artworkURL: playlist.artworkURL,
                                title: playlist.title,
                                fallbackKey: playlist.id.isEmpty ? playlist.title : playlist.id,
                                subtitle: playlist.isSmart
                                    ? tr("Smart Playlists")
                                    : playlist.isLocal ? tr("Local Files") : playlist.ownerDisplayName,
                                cardID: playlist.id
                            ) {
                                ui.open(.playlist(playlist))
                            }
                        }
                        .transition(.pageReveal(still))
                    }

                    // Your Playlists
                    if !app.library.playlists.isEmpty {
                        let shown = Array(app.library.playlists.prefix(8))
                        Shelf(
                            tr("Your Playlists"),
                            symbol: "queue_music",
                            iconShape: "bun",
                            seeAll: { ui.show(.playlists) },
                            items: shown
                        ) { _, playlist in
                            MediaCard(
                                artworkURL: playlist.artworkURL,
                                title: playlist.title,
                                fallbackKey: playlist.id.isEmpty ? playlist.title : playlist.id,
                                subtitle: playlist.ownerDisplayName,
                                cardID: playlist.id
                            ) {
                                ui.open(.playlist(playlist))
                            }
                        }
                        .transition(.pageReveal(still))
                    }

                    // Recently Played
                    if !app.library.recentlyPlayed.isEmpty {
                        Shelf(
                            tr("Recently Played"),
                            symbol: "history",
                            iconShape: "clamShell",
                            items: app.library.recentlyPlayed
                        ) { index, song in
                            let current = app.player.hasSong && app.player.current?.id == song.id
                            MediaCard(
                                artworkURL: song.artworkURL,
                                title: song.title,
                                subtitle: song.artist,
                                current: current,
                                badgeSymbol: current && app.player.playing ? "graphic_eq" : "play_arrow",
                                cardID: song.id,
                                launchesHero: false,
                                menuEntries: { SongOptionsMenu.entries(for: song, app: app, ui: ui) }
                            ) {
                                app.player.play(app.library.recentlyPlayed, at: index)
                            }
                        }
                        .transition(.pageReveal(still))
                    }

                    // Artists in Your Rotation
                    if !app.library.recommendedArtists.isEmpty {
                        Shelf(
                            tr("Artists in Your Rotation"),
                            symbol: "person",
                            iconShape: "cookie12",
                            items: app.library.recommendedArtists
                        ) { _, artist in
                            MediaCard(
                                artworkURL: artist.artworkURL,
                                title: artist.title,
                                circular: true,
                                badgeSymbol: "chevron_right",
                                titleLines: 1,
                                cardID: artist.id
                            ) {
                                ui.open(.artist(artist))
                            }
                        }
                        .transition(.pageReveal(still))
                    }

                    // Albums From Your Listening
                    if !app.library.recommendedAlbums.isEmpty {
                        Shelf(
                            tr("Albums From Your Listening"),
                            symbol: "album",
                            iconShape: "sunny",
                            items: app.library.recommendedAlbums
                        ) { _, album in
                            MediaCard(
                                artworkURL: album.artworkURL,
                                title: album.title,
                                subtitle: album.detail,
                                cardID: album.id
                            ) {
                                ui.open(.album(album))
                            }
                        }
                        .transition(.pageReveal(still))
                    }

                    // Explore Genres
                    Shelf(
                        tr("Explore Genres"),
                        symbol: "explore",
                        iconShape: "clover8",
                        rowHeight: 120,
                        items: Genres.featured
                    ) { _, genre in
                        GenreCard(
                            name: genre.name,
                            symbol: genre.symbol,
                            startColor: genre.startColor,
                            endColor: genre.endColor
                        ) {
                            openGenre(genre.name)
                        }
                    }
                }
                .padding(.top, Appearance.sizes.topBarHeight + 24)
                .padding(.bottom, Appearance.sizes.playerBarClearance)
            }
            .background {
                GeometryReader { geo in
                    let minY = geo.frame(in: .named("homeScroll")).minY
                    Color.clear
                        .preference(key: PageScrolledKey.self, value: minY < -8)
                }
            }
            .overscrollStretch()
        }
        .coordinateSpace(name: "homeScroll")
        .offeredWidth { containerWidth = $0 }
        .onDisappear {
            greetingPressed = false
            greetingPulsed = false
            greetingPulseTask?.cancel()
            greetingPulseTask = nil
        }
    }

    private func firstShortcut(signedOut: Bool) -> some View {
        let subtitle: String = if signedOut {
            tr("Your library, playlists and mixes")
        } else if app.library.savedSongTotal >= 0 {
            tr("Saved: %1", app.library.savedSongTotal)
        } else {
            tr("Saved to your library")
        }
        return HomeShortcut(
            title: signedOut ? tr("Connect YouTube Music") : tr("Library Songs"),
            subtitle: subtitle,
            symbol: signedOut ? "login" : "star",
            iconShape: "heart",
            keepsShape: true
        ) {
            if signedOut {
                ui.openSettings("account")
            } else {
                ui.show(.savedSongs)
            }
        }
    }

    private func secondShortcut(signedOut: Bool) -> some View {
        HomeShortcut(
            title: signedOut ? tr("Local Files") : tr("Your Playlists"),
            subtitle: signedOut
                ? tr("Music on this iPad")
                : tr("Collections to explore: %1", app.library.playlists.count),
            symbol: signedOut ? "folder_open" : "library_music",
            iconShape: "bun"
        ) {
            if signedOut {
                ui.show(.localFiles)
            } else {
                ui.show(.playlists)
            }
        }
    }

    private func spotlightCard(_ song: Track) -> some View {
        let cardWidth = max(0, containerWidth - 2 * margin)
        let stacked = cardWidth < 460
        let inset: CGFloat = stacked ? 20 : 26
        let artSize: CGFloat = stacked ? min(144, cardWidth * 0.4) : 176
        let detailsWidth = max(0, stacked ? cardWidth - 2 * inset : cardWidth - 2 * inset - artSize - 24)
        let resumeLabelText = spotlightIsCurrent
            ? (app.player.playing ? tr("Pause") : tr("Resume"))
            : tr("Play")

        return ZStack(alignment: .bottomLeading) {
            // Wave along the bottom, flowing while playing
            WavyLine(
                color: colors.primary.opacity(0.45),
                moving: spotlightIsCurrent && app.player.playing
            )
            .frame(height: 10)
            .padding(.leading, stacked ? inset : inset + artSize + 24)
            .padding(.trailing, 26)
            .padding(.bottom, 12)
            .allowsHitTesting(false)

            // Main content
            Group {
                if stacked {
                    VStack(alignment: .leading, spacing: inset) {
                        spotlightArtView(song: song, size: artSize)
                        spotlightDetailsView(song: song, resumeLabelText: resumeLabelText, detailsWidth: detailsWidth)
                    }
                } else {
                    HStack(alignment: .center, spacing: 24) {
                        spotlightArtView(song: song, size: artSize)
                        spotlightDetailsView(song: song, resumeLabelText: resumeLabelText, detailsWidth: detailsWidth)
                    }
                }
            }
            .padding(inset)
        }
        // Blurred artwork wash behind the card, as large as the card
        .background(SpotlightBlurBackdrop(url: song.artworkURL, dark: colors.dark))
        .background(
            RoundedRectangle(cornerRadius: 22, style: .circular)
                .fill(colors.surfaceContainerLow)
        )
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .circular))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .circular)
                .strokeBorder(colors.onSurface.opacity(0.09), lineWidth: 0.75)
        )
        .menuOnHold(ui) { SongOptionsMenu.entries(for: song, app: app, ui: ui) }
    }

    private func spotlightArtView(song: Track, size: CGFloat) -> some View {
        ZStack {
            ArtworkGlow(source: song.artworkURL, intensity: 0.22, glowRadius: 24)
            ArtworkImage(
                song.artworkURL,
                radius: Appearance.sizes.artworkRadius,
                fallbackKey: song.id,
                crossfade: true
            )
        }
        .frame(width: size, height: size)
    }

    private func spotlightDetailsView(song: Track, resumeLabelText: String, detailsWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            StyledText(
                spotlightIsCurrent && app.player.playing ? tr("NOW PLAYING") : tr("CONTINUE LISTENING"),
                size: detailsWidth < 180 ? Appearance.fontSize.smallest : Appearance.fontSize.smaller,
                weight: .bold,
                color: colors.primary,
                lines: 1
            )
            .kerning(0.7)

            StyledText(song.title, size: Appearance.fontSize.headline, weight: .bold, rounded: true)
                .tracking(-0.5)

            StyledText(
                song.artist,
                size: Appearance.fontSize.larger,
                weight: .medium,
                color: colors.onSurfaceVariant,
                lines: 1
            )

            if !song.album.isEmpty {
                StyledText(
                    song.album,
                    size: Appearance.fontSize.small,
                    color: colors.outline,
                    lines: 1
                )
            }

            HStack(spacing: 12) {
                PlayButton(
                    size: detailsWidth < 160 ? 36 : 52,
                    playing: spotlightIsCurrent && app.player.playing
                ) {
                    playSpotlight(song)
                }

                if detailsWidth >= 176 {
                    Button {
                        playSpotlight(song)
                    } label: {
                        // as wide as its longest word, so the button beside it stays put
                        ZStack(alignment: .leading) {
                            ForEach([tr("Pause"), tr("Resume"), tr("Play")], id: \.self) { word in
                                StyledText(word, size: Appearance.fontSize.normal, weight: .semibold)
                                    .hidden()
                            }
                            StyledText(
                                resumeLabelText,
                                size: Appearance.fontSize.normal,
                                weight: .semibold,
                                lines: 1,
                                animateChange: true
                            )
                        }
                    }
                    .buttonStyle(.plain)
                }

                MenuButton(
                    "more_horiz",
                    label: tr("More"),
                    size: detailsWidth < 160 ? 28 : 36,
                    iconSize: 24
                ) {
                    SongOptionsMenu.entries(for: song, app: app, ui: ui)
                }
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SpotlightBlurBackdrop: View {
    let url: String?
    let dark: Bool

    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .saturation(1.2)
                    .blur(radius: 32)
                    .opacity(dark ? 0.42 : 0.3)
                    .clipped()
            }
        }
        .allowsHitTesting(false)
        .task(id: url) {
            guard let url, !url.isEmpty else {
                image = nil
                return
            }
            image = await ArtworkLoader.shared.image(url, pixels: 64)
        }
    }
}
