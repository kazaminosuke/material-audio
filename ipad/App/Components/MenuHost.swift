// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Window-level menu overlay reading `ui.menu` (`contract.md` §6), positioning
/// `StyledMenu` near its anchor and clamping it within the window margins (8 pt).
struct MenuHost: View {
    @Environment(UiState.self) private var ui
    @Environment(PlayerStyle.self) private var playerStyle
    @Environment(\.scheme) private var chromeScheme

    @State private var menuSize: CGSize = CGSize(width: 240, height: 220)

    private let margin: CGFloat = 8
    private let overlap: CGFloat = 4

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
                    .frame(maxHeight: max(120, bounds.height - margin * 2))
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
            }
        }
    }

    private func menuPosition(for anchor: CGRect, menuSize: CGSize, bounds: CGSize) -> CGPoint {
        let maxX = max(margin, bounds.width - menuSize.width - margin)
        let maxY = max(margin, bounds.height - menuSize.height - margin)
        let rawX = anchor.width > 0 ? anchor.minX : anchor.minX
        let belowY = anchor.height > 0 ? anchor.maxY + overlap : anchor.minY
        let y: CGFloat
        if belowY + menuSize.height + margin <= bounds.height {
            y = belowY
        } else if anchor.minY - menuSize.height - overlap >= margin {
            y = anchor.minY - menuSize.height - overlap
        } else {
            y = min(max(margin, belowY), maxY)
        }
        return CGPoint(x: min(max(margin, rawX), maxX), y: min(max(margin, y), maxY))
    }
}
