// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The filter and the order the library pages share, kept while the app runs
/// (`Library.collectionFilter` and `collectionSort` on the PC).
@Observable
final class LibraryPageTools {
    static let shared = LibraryPageTools()

    var filter = ""
    var sort = 0
}

/// The YouTube Music library's saved albums or subscribed artists: an adaptive
/// grid with a filter and a sort order (qml/views/CollectionGridView.qml).
struct CollectionGridView: View {
    var artists: Bool

    init(artists: Bool = false) {
        self.artists = artists
    }

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui

    @State private var tools = LibraryPageTools.shared
    @State private var containerWidth: CGFloat = 800

    private var filterText: String { tools.filter }
    private var sortIndex: Int { tools.sort }
    private var margin: CGFloat { Appearance.sizes.pageMargin }
    private var available: CGFloat { max(140, containerWidth - 2 * margin + 20) }
    private var columnCount: Int { max(1, Int(floor(available / 200))) }
    private var tileSize: CGFloat { max(100, available / CGFloat(columnCount) - 20) }

    private var rawItems: [Card] {
        artists ? app.library.libraryArtists : app.library.libraryAlbums
    }

    private var loadingItems: Bool {
        artists ? app.library.loadingLibraryArtists : app.library.loadingLibraryAlbums
    }

    private var displayedItems: [Card] {
        let trimmed = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = trimmed.isEmpty
            ? rawItems
            : rawItems.filter { matches(trimmed, [$0.title, $0.detail]) }
        let effectiveSort = artists ? min(sortIndex, 1) : sortIndex
        switch effectiveSort {
        case 1:
            list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case 2:
            list.sort {
                let cmp = $0.detail.localizedStandardCompare($1.detail)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        default:
            break
        }
        return list
    }

    var body: some View {
        let signedIn = app.library.signedIn
        let items = displayedItems
        let columns = Array(repeating: GridItem(.fixed(tileSize), spacing: 20, alignment: .top), count: columnCount)

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Title & Refresh
                HStack {
                    StyledText(
                        artists ? tr("Artists") : tr("Albums"),
                        size: Appearance.fontSize.display,
                        weight: .bold,
                        lines: 1,
                        rounded: true
                    )
                    Spacer()
                    if signedIn {
                        TextButton(
                            tr("Refresh"),
                            variant: .tonal,
                            symbol: "refresh",
                            busy: loadingItems
                        ) {
                            app.library.refreshCollections()
                        }
                        .disabled(loadingItems)
                    }
                }
                .frame(height: 64)

                // Filter + Sort
                if signedIn {
                    FlowLayout(spacing: 12) {
                        OutlinedTextField(
                            text: $tools.filter,
                            placeholder: artists ? tr("Filter artists") : tr("Filter albums")
                        )
                        .frame(width: min(320, available - 20))

                        SegmentedControl(
                            artists
                                ? [
                                    Segment(text: tr("Recently Added"), symbol: "history"),
                                    Segment(text: tr("Name"), symbol: "sort_by_alpha"),
                                ]
                                : [
                                    Segment(text: tr("Recently Added"), symbol: "history"),
                                    Segment(text: tr("Title"), symbol: "sort_by_alpha"),
                                    Segment(text: tr("Artist"), symbol: "person"),
                                ],
                            current: artists ? min(sortIndex, 1) : sortIndex
                        ) { index in
                            tools.sort = index
                        }
                    }
                }

                if !signedIn || (!loadingItems && items.isEmpty) {
                    let trimmed = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
                    EmptyState(
                        symbol: !signedIn ? "account_circle" : (artists ? "person" : "album"),
                        title: !signedIn
                            ? tr("Connect YouTube Music")
                            : !trimmed.isEmpty
                            ? tr("No Results for “%1”", trimmed)
                            : artists ? tr("No Subscribed Artists") : tr("No Saved Albums"),
                        description: !signedIn
                            ? tr("Your saved and liked songs, albums, artists and playlists appear here once your account is connected.")
                            : artists ? tr("Subscribe from an artist's page.") : tr("Save albums from their page."),
                        actionText: signedIn ? "" : tr("Connect Account"),
                        actionSymbol: "login",
                        action: { ui.openSettings("account") }
                    )
                    .frame(maxWidth: .infinity, minHeight: 280)
                } else if loadingItems && items.isEmpty {
                    LoadingSpinner()
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
                        ForEach(items) { card in
                            MediaCard(
                                artworkURL: card.artworkURL,
                                placeholderSymbol: artists ? "person" : "album",
                                title: card.title,
                                    subtitle: artists ? "" : Format.joined([card.detail, card.releaseDate], "  •  "),
                                circular: artists,
                                artworkSize: tileSize,
                                cardID: card.id
                            ) {
                                ui.open(artists ? .artist(card) : .album(card))
                            }
                            .frame(height: tileSize + 86, alignment: .top)
                        }
                    }
                    // 16 under the header rather than the 12 between its parts
                    .padding(.top, 4)
                }
            }
            .background {
                GeometryReader { geo in
                    let minY = geo.frame(in: .named("collectionGridScroll")).minY
                    Color.clear
                        .preference(key: PageScrolledKey.self, value: minY < Appearance.sizes.topBarHeight + 16)
                }
            }
            .padding(.horizontal, margin)
            .padding(.top, Appearance.sizes.topBarHeight + 24)
            .padding(.bottom, Appearance.sizes.playerBarClearance)
            .overscrollStretch()
        }
        .coordinateSpace(name: "collectionGridScroll")
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { containerWidth = geo.size.width }
                    .onChange(of: geo.size.width) { _, w in containerWidth = w }
            }
        )
        .task(id: "\(artists)-\(app.library.signedIn)") {
            if app.library.signedIn && rawItems.isEmpty {
                app.library.refreshCollections()
            }
        }
    }
}
