// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// An `IconButton` that opens a `StyledMenu` anchored at itself (`contract.md` §6).
struct MenuButton: View {
    @Environment(UiState.self) private var ui

    let symbol: String
    let label: String
    let size: CGFloat
    let iconSize: CGFloat
    let color: Color?
    let hoverBackground: Color?
    let entries: () -> [MenuEntry]

    @State private var frameInRoot: CGRect = .zero

    init(
        _ symbol: String = "more_vert",
        label: String,
        size: CGFloat = 40,
        iconSize: CGFloat = 24,
        color: Color? = nil,
        hoverBackground: Color? = nil,
        entries: @escaping () -> [MenuEntry]
    ) {
        self.symbol = symbol
        self.label = label
        self.size = size
        self.iconSize = iconSize
        self.color = color
        self.hoverBackground = hoverBackground
        self.entries = entries
    }

    var body: some View {
        IconButton(symbol, label: label, size: size, iconSize: iconSize, color: color, hoverBackground: hoverBackground) {
            ui.popup(entries(), at: frameInRoot)
        }
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { frameInRoot = proxy.frame(in: UiState.space) }
                    .onChange(of: proxy.frame(in: UiState.space)) { _, rect in frameInRoot = rect }
            }
        )
    }
}
