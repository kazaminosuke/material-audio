// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The head of a playlist, album, artist or favourites page: glowing artwork
/// beside a kind chip, the title, a description and the facts as chips, with
/// the page's buttons underneath (qml/library/CollectionHero.qml).
struct CollectionHero<CustomArtwork: View, Actions: View>: View {
    var artworkURL: String?
    var circular: Bool
    /// Unlocalized PC kind key: "ALBUM", "ARTIST", "HISTORY", "SMART PLAYLIST",
    /// "LOCAL FILES", "LOCAL PLAYLIST", or "PLAYLIST".
    let kind: String
    let title: String
    var fallbackKey: String
    var description: String
    var facts: String
    var titleSize: CGFloat
    @ViewBuilder var artwork: () -> CustomArtwork
    @ViewBuilder var actions: () -> Actions

    init(
        artworkURL: String? = nil,
        circular: Bool = false,
        kind: String,
        title: String,
        fallbackKey: String = "",
        description: String = "",
        facts: String = "",
        titleSize: CGFloat = 34,
        @ViewBuilder artwork: @escaping () -> CustomArtwork,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.artworkURL = artworkURL
        self.circular = circular
        self.kind = kind
        self.title = title
        self.fallbackKey = fallbackKey
        self.description = description
        self.facts = facts
        self.titleSize = titleSize
        self.artwork = artwork
        self.actions = actions
    }

    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still
    @State private var containerWidth: CGFloat = 800

    private var margin: CGFloat { Appearance.sizes.pageMargin }
    private var sideArtworkSpace: CGFloat { containerWidth - 2 * margin - 24 - 220 }
    private var stacked: Bool { sideArtworkSpace < 160 }
    private var artworkSize: CGFloat {
        max(
            64,
            stacked
                ? min(176, (containerWidth - 2 * margin) * 0.5)
                : min(Appearance.sizes.headerArtwork, sideArtworkSpace)
        )
    }

    private var effectiveFallbackKey: String {
        fallbackKey.isEmpty ? title : fallbackKey
    }

    private var kindSymbol: String {
        switch kind {
        case "ALBUM": "album"
        case "ARTIST": "person"
        case "HISTORY": "history"
        case "SMART PLAYLIST": "auto_awesome"
        case "LOCAL FILES": "folder"
        default: "queue_music"
        }
    }

    private var factChips: [String] {
        facts.components(separatedBy: "  •  ").filter { !$0.isEmpty }
    }

    private var detailsWidth: CGFloat {
        let x = stacked ? margin : margin + artworkSize + 24
        return max(0, containerWidth - x - margin)
    }

    private var awaitingFlight: Bool {
        guard let hero = ui.hero, !hero.returning else { return false }
        return hero.artworkURL == artworkURL
    }

    var body: some View {
        Group {
            if stacked {
                VStack(alignment: .leading, spacing: 20) {
                    artworkView
                    detailsView
                }
            } else {
                // the words end where the cover does, and start with it when they are taller
                HStack(alignment: .top, spacing: 24) {
                    artworkView
                    detailsView
                        .frame(minHeight: artworkSize, alignment: .bottom)
                }
            }
        }
        .padding(.horizontal, margin)
        .padding(.vertical, 40)
        .frame(maxWidth: .infinity, alignment: .leading)
        // behind it all and as large; beside it in a stack they would be ten points high
        .background {
            Stickers(
                kind + title,
                count: 5,
                minimumSize: 80,
                maximumSize: 230
            )
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { containerWidth = geo.size.width }
                    .onChange(of: geo.size.width) { _, width in containerWidth = width }
            }
        )
    }

    private var artworkView: some View {
        ZStack {
            if CustomArtwork.self == EmptyView.self {
                ArtworkGlow(
                    source: artworkURL,
                    intensity: 0.24,
                    glowRadius: 30,
                    circular: circular
                )
                .opacity(awaitingFlight ? 0 : 1)
                .animation(still.performance ? nil : .easeOut(duration: 0.32), value: awaitingFlight)

                ArtworkImage(
                    artworkURL,
                    radius: Appearance.sizes.artworkRadius,
                    circular: circular,
                    fallbackKey: effectiveFallbackKey,
                    crop: circular
                )
                .opacity(awaitingFlight ? 0 : 1)
            } else {
                artwork()
                    .opacity(awaitingFlight ? 0 : 1)
            }
        }
        .frame(width: artworkSize, height: artworkSize)
        .heroDestination(radius: circular ? artworkSize / 2 : Appearance.sizes.artworkRadius)
    }

    private var detailsView: some View {
        let actionWidth = detailsWidth
        let compactActions = actionWidth < 130
        let actionSize = max(28, min(48, (actionWidth - 30) / 4))

        return VStack(alignment: .leading, spacing: 9) {
            // Kind chip
            HStack(spacing: 5) {
                Symbol(kindSymbol, size: 15, fill: 1, color: colors.onPrimaryContainer)
                StyledText(
                    tr(kind),
                    size: Appearance.fontSize.smallest,
                    weight: .bold,
                    color: colors.onPrimaryContainer,
                    lines: 1
                )
                .kerning(0.8)
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Capsule(style: .circular).fill(colors.primaryContainer))

            TitleText(title, size: titleSize, lines: 2)
                .fixedSize(horizontal: false, vertical: true)

            if !description.isEmpty {
                StyledText(
                    description,
                    size: Appearance.fontSize.small,
                    color: colors.onSurfaceVariant,
                    lines: 3
                )
                .fixedSize(horizontal: false, vertical: true)
            }

            if !factChips.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(Array(factChips.enumerated()), id: \.offset) { _, chip in
                        StyledText(
                            chip,
                            size: Appearance.fontSize.smaller,
                            color: colors.onSurfaceVariant,
                            lines: 1
                        )
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(Capsule(style: .circular).fill(colors.surfaceContainerHigh))
                    }
                }
            }

            FlowLayout(spacing: 10) {
                actions()
            }
            .environment(\.heroActionsMetrics, HeroActionsMetrics(compactActions: compactActions, actionSize: actionSize))
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension CollectionHero where CustomArtwork == EmptyView {
    init(
        artworkURL: String? = nil,
        circular: Bool = false,
        kind: String,
        title: String,
        fallbackKey: String = "",
        description: String = "",
        facts: String = "",
        titleSize: CGFloat = 34,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.init(
            artworkURL: artworkURL,
            circular: circular,
            kind: kind,
            title: title,
            fallbackKey: fallbackKey,
            description: description,
            facts: facts,
            titleSize: titleSize,
            artwork: { EmptyView() },
            actions: actions
        )
    }
}
