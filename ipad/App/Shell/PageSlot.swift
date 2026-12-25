// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One step of the `PageHost`'s stack: the page for a destination, kept built
/// while it is in the cache window (qml/shell/PageSlot.qml).
struct PageSlot<Content: View>: View {
    let place: UiState.Place
    let built: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        if built {
            content()
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
