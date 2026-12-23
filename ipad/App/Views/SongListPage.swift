// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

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
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity, minHeight: 280)
                } else {
                    ForEach(Array(songs.enumerated()), id: \.offset) { index, song in
                        SongRow(
                            index: index,
                            song: song,
                            songs: songs,
                            context: context,
                            allowsPlaylistRemoval: allowsPlaylistRemoval,
                            removalPlaylist: removalPlaylist
                        )
                        .padding(.horizontal, margin)
                        .overlay(alignment: .top) {
                            if reorderable, dropTargetIndex == index {
                                reorderDropMarker
                            }
                        }
                        .overlay(alignment: .bottom) {
                            if reorderable, index == songs.count - 1, dropTargetIndex == songs.count {
                                reorderDropMarker
                                    .offset(y: 2)
                            }
                        }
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

                if loadingMore {
                    HStack(spacing: 12) {
                        LoadingSpinner()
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
            .background {
                // Scroll offset sensor for TopBar EdgeFade; behind the whole
                // list, as the list lets go of rows that scroll away
                GeometryReader { geo in
                    let minY = geo.frame(in: .named("songListScroll")).minY
                    Color.clear
                        .preference(key: PageScrolledKey.self, value: minY < -8)
                }
            }
            .padding(.top, Appearance.sizes.topBarHeight)
            .padding(.bottom, Appearance.sizes.playerBarClearance)
        }
        .scrollDisabled(draggedIndex != nil)
        .coordinateSpace(name: "songListScroll")
        .overscrollStretch()
    }

    private var reorderDropMarker: some View {
        RoundedRectangle(cornerRadius: 1, style: .circular)
            .fill(colors.primary)
            .frame(height: 2)
            .padding(.horizontal, margin)
            .allowsHitTesting(false)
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

    @GestureState private var gestureActive = false
    private let rowHeight: CGFloat = 58

    func body(content: Content) -> some View {
        if enabled {
            content
                .overlay(alignment: .leading) {
                    // Long-press on the leading slot locks scroll and reorders without blocking row taps.
                    Color.clear
                        .frame(width: 44, height: rowHeight)
                        .contentShape(Rectangle())
                        .simultaneousGesture(
                            LongPressGesture(minimumDuration: 0.2)
                                .sequenced(before: DragGesture(minimumDistance: 0))
                                .updating($gestureActive) { value, state, _ in
                                    if case .second(true, _) = value { state = true }
                                }
                                .onChanged { value in
                                    guard case let .second(true, drag) = value else { return }
                                    if draggedIndex == nil {
                                        draggedIndex = index
                                        dropTargetIndex = index
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    }
                                    if let drag {
                                        let deltaRows = Int((drag.translation.height / rowHeight).rounded())
                                        dropTargetIndex = min(max(0, index + deltaRows), totalCount)
                                    }
                                }
                                .onEnded { _ in
                                    commitMove()
                                }
                        )
                }
                .onChange(of: gestureActive) { _, active in
                    if !active && draggedIndex == index {
                        commitMove()
                    }
                }
        } else {
            content
        }
    }

    private func commitMove() {
        defer {
            draggedIndex = nil
            dropTargetIndex = nil
        }
        guard let from = draggedIndex, let slot = dropTargetIndex,
              slot != from && slot != from + 1 else { return }
        // Convert insertion slot (0...count) to destination array index (0..<count).
        let destination = slot > from ? slot - 1 : slot
        onMove?(from, destination)
    }
}
