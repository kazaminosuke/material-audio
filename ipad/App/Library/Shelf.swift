// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A titled horizontal row of cards. It scrolls under the page margins to the
/// window's edges (qml/library/Shelf.qml).
struct Shelf<Data: RandomAccessCollection, ID: Hashable, CardContent: View>: View {
    let title: String
    let symbol: String
    var iconShape: String = "cookie9"
    var pageMargin: CGFloat = Appearance.sizes.pageMargin
    var rowHeight: CGFloat = Appearance.sizes.cardSize + 64
    var seeAll: (() -> Void)? = nil
    let items: Data
    let id: KeyPath<Data.Element, ID>
    @ViewBuilder let card: (Int, Data.Element) -> CardContent

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            SectionHeader(title, symbol: symbol, iconShape: iconShape, seeAll: seeAll)
                .padding(.horizontal, pageMargin)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Appearance.sizes.shelfGap) {
                    ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                        card(index, item)
                            .id(item[keyPath: id])
                    }
                }
                .padding(.horizontal, pageMargin)
                .overscrollStretch(horizontal: true)
            }
            // shadows, wavy edges and a hovered card reach past the row, as on the PC
            .scrollClipDisabled()
            .frame(height: rowHeight)
        }
    }
}

extension Shelf where Data.Element: Identifiable, ID == Data.Element.ID {
    init(
        _ title: String,
        symbol: String,
        iconShape: String = "cookie9",
        pageMargin: CGFloat = Appearance.sizes.pageMargin,
        rowHeight: CGFloat = Appearance.sizes.cardSize + 64,
        seeAll: (() -> Void)? = nil,
        items: Data,
        @ViewBuilder card: @escaping (Int, Data.Element) -> CardContent
    ) {
        self.init(
            title: title,
            symbol: symbol,
            iconShape: iconShape,
            pageMargin: pageMargin,
            rowHeight: rowHeight,
            seeAll: seeAll,
            items: items,
            id: \.id,
            card: card
        )
    }
}
