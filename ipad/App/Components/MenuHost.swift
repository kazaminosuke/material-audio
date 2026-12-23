// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Window-level menu overlay reading `ui.menu` (`contract.md` §6), positioning
/// `StyledMenu` near its anchor and clamping it within the window margins (8 pt).
struct MenuHost: View {
    @Environment(UiState.self) private var ui
    @Environment(PlayerStyle.self) private var playerStyle
    @Environment(\.scheme) private var chromeScheme
    @Environment(\.stillness) private var still

    @State private var menuSize: CGSize = CGSize(width: 240, height: 220)

    private let margin: CGFloat = 8

    var body: some View {
        GeometryReader { proxy in
            if let open = ui.menu {
                let bounds = proxy.size
                let resolvedScheme = open.immersive ? playerStyle.darkScheme : chromeScheme
                let pos = menuPosition(for: open.anchor, menuSize: menuSize, bounds: bounds)

                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .onTapGesture { ui.menu = nil }

                    StyledMenu(entries: open.entries) {
                        ui.menu = nil
                    }
                    .environment(\.scheme, resolvedScheme)
                    .background(
                        GeometryReader { inner in
                            Color.clear
                                .onAppear { menuSize = inner.size }
                                .onChange(of: inner.size) { _, next in menuSize = next }
                        }
                    )
                    .offset(x: pos.x, y: pos.y)
                }
                .onKeyPress(.escape) {
                    ui.menu = nil
                    return .handled
                }
                .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
        }
        .animation(ui.menu == nil ? Motion.animation(.linear(duration: 0.100), still: still) : nil, value: ui.menu == nil)
    }

    /// Right under what it opens beside, or at the point; where there is no
    /// room it moves back inside the margins, over its anchor, as Qt moves it.
    private func menuPosition(for anchor: CGRect, menuSize: CGSize, bounds: CGSize) -> CGPoint {
        let maxX = max(margin, bounds.width - menuSize.width - margin)
        let maxY = max(margin, bounds.height - menuSize.height - margin)
        return CGPoint(x: min(max(margin, anchor.minX), maxX), y: min(max(margin, anchor.maxY), maxY))
    }
}
