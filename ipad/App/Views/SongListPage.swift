// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A collection page: a header, then its songs as list rows, with room for a
/// loading or empty state in between (qml/views/SongListPage.qml).
struct SongListPage<Hero: View>: View {
    let songs: [Track]
    var context: PlayContext?
    var loading: Bool
    var loadingText: String
    var showsEmpty: Bool
    var emptySymbol: String
    var emptyTitle: String
    var emptyDescription: String
    var emptyAction: String
    var emptyActionSymbol: String
    var onEmptyAction: () -> Void
    var allowsPlaylistRemoval: Bool
    var removalPlaylist: Card?
    var reorderable: Bool
    var onMove: ((Int, Int) -> Void)?
    var loadingMore: Bool
    var loadingMoreText: String
    var onLoadMore: (() -> Void)?
    @ViewBuilder let hero: () -> Hero

    init(
        songs: [Track],
        context: PlayContext? = nil,
        loading: Bool = false,
        loadingText: String = tr("Loading songs…"),
        showsEmpty: Bool = false,
        emptySymbol: String = "music_note",
        emptyTitle: String = "",
        emptyDescription: String = "",
        emptyAction: String = "",
        emptyActionSymbol: String = "",
        onEmptyAction: @escaping () -> Void = {},
        allowsPlaylistRemoval: Bool = false,
        removalPlaylist: Card? = nil,
        reorderable: Bool = false,
        onMove: ((Int, Int) -> Void)? = nil,
        loadingMore: Bool = false,
        loadingMoreText: String = tr("Loading more songs…"),
        onLoadMore: (() -> Void)? = nil,
        @ViewBuilder hero: @escaping () -> Hero
    ) {
        self.songs = songs
        self.context = context
        self.loading = loading
        self.loadingText = loadingText
        self.showsEmpty = showsEmpty
        self.emptySymbol = emptySymbol
        self.emptyTitle = emptyTitle
        self.emptyDescription = emptyDescription
        self.emptyAction = emptyAction
        self.emptyActionSymbol = emptyActionSymbol
        self.onEmptyAction = onEmptyAction
        self.allowsPlaylistRemoval = allowsPlaylistRemoval
        self.removalPlaylist = removalPlaylist
        self.reorderable = reorderable
        self.onMove = onMove
        self.loadingMore = loadingMore
        self.loadingMoreText = loadingMoreText
        self.onLoadMore = onLoadMore
        self.hero = hero
    }

    @Environment(\.scheme) private var colors: MaterialScheme
    @State private var draggedIndex: Int?
    @State private var dropTargetIndex: Int?

    private var margin: CGFloat { Appearance.sizes.pageMargin }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                // Scroll offset sensor for TopBar EdgeFade
                GeometryReader { geo in
                    let minY = geo.frame(in: .named("songListScroll")).minY
                    Color.clear
                        .preference(key: PageScrolledKey.self, value: minY < Appearance.sizes.topBarHeight - 8)
                }
                .frame(height: 0)

                // Hero + divider
                VStack(alignment: .leading, spacing: 0) {
                    hero()

                    Rectangle()
                        .fill(colors.outlineVariant)
                        .frame(height: 1)
                        .padding(.horizontal, margin)

                    Spacer().frame(height: 12)
                }
                .zIndex(0.5)

                if loading {
                    VStack(spacing: 12) {
                        LoadingSpinner()
                        StyledText(
                            loadingText,
                            size: Appearance.fontSize.small,
                            color: colors.onSurfaceVariant,
                            lines: 1
                        )
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 240)
                } else if showsEmpty {
                    EmptyState(
                        symbol: emptySymbol,
                        title: emptyTitle,
                        description: emptyDescription,
                        actionText: emptyAction,
                        actionSymbol: emptyActionSymbol,
                        action: onEmptyAction
                    )
                    .frame(maxWidth: 420)
                    .padding(.horizontal, margin)
                    .frame(maxWidth: .infinity, minHeight: 280)
                } else {
                    ForEach(Array(songs.enumerated()), id: \.offset) { index, song in
                        VStack(spacing: 0) {
                            if reorderable, dropTargetIndex == index {
                                reorderDropMarker
                            }

                            SongRow(
                                index: index,
                                song: song,
                                songs: songs,
                                context: context,
                                allowsPlaylistRemoval: allowsPlaylistRemoval,
                                removalPlaylist: removalPlaylist
                            )
                            .padding(.horizontal, margin)
                            .opacity(draggedIndex == index ? 0.55 : 1)
                            .modifier(ReorderDragModifier(
                                enabled: reorderable,
                                index: index,
                                totalCount: songs.count,
                                draggedIndex: $draggedIndex,
                                dropTargetIndex: $dropTargetIndex,
                                onMove: onMove
                            ))
                            .onAppear {
                                if let onLoadMore, index >= max(0, songs.count - 12) {
                                    onLoadMore()
                                }
                            }
                        }
                    }

                    if reorderable, dropTargetIndex == songs.count {
                        reorderDropMarker
                    }
                }

                if loadingMore {
                    HStack(spacing: 12) {
                        LoadingSpinner(size: 32)
                        StyledText(
                            loadingMoreText,
                            size: Appearance.fontSize.small,
                            color: colors.onSurfaceVariant,
                            lines: 1
                        )
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 72)
                }
            }
            .padding(.top, Appearance.sizes.topBarHeight)
            .padding(.bottom, Appearance.sizes.playerBarClearance)
        }
        .coordinateSpace(name: "songListScroll")
        .overscrollStretch()
    }

    private var reorderDropMarker: some View {
        RoundedRectangle(cornerRadius: 1, style: .continuous)
            .fill(colors.primary)
            .frame(height: 2)
            .padding(.horizontal, margin)
            .zIndex(2)
    }
}

private struct ReorderDragModifier: ViewModifier {
    let enabled: Bool
    let index: Int
    let totalCount: Int
    @Binding var draggedIndex: Int?
    @Binding var dropTargetIndex: Int?
    let onMove: ((Int, Int) -> Void)?

    private let rowHeight: CGFloat = 58

    func body(content: Content) -> some View {
        if enabled {
            content.overlay(alignment: .leading) {
                // Keep vertical touch scrolling smooth across the row body;
                // dragging from the leading number slot reorders the playlist.
                Color.clear
                    .frame(width: 44, height: rowHeight)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 6)
                            .onChanged { value in
                                draggedIndex = index
                                let deltaRows = Int((value.translation.height / rowHeight).rounded())
                                let proposed = min(max(0, index + deltaRows), totalCount)
                                dropTargetIndex = proposed
                            }
                            .onEnded { _ in
                                if let from = draggedIndex, let to = dropTargetIndex,
                                   to != from && to != from + 1 {
                                    onMove?(from, to)
                                }
                                draggedIndex = nil
                                dropTargetIndex = nil
                            }
                    )
            }
        } else {
            content
        }
    }
}
