// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 popup menu card (`qml/components/StyledMenu.qml`):
/// `surfaceContainer` card, `1pt` `layer0Border`, `Appearance.rounding.normal`
/// corners, `8pt` padding, width `220...440`, `2pt` spacing between items.
struct StyledMenu: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let entries: [MenuEntry]
    let dismiss: () -> Void

    @State private var submenuStack: [(title: String, entries: [MenuEntry])] = []
    @State private var appeared = false
    @State private var contentHeight: CGFloat = 220

    private var activeEntries: [MenuEntry] {
        submenuStack.last?.entries ?? entries
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 2) {
                if let currentSub = submenuStack.last {
                    StyledMenuItem(
                        item: MenuItem(
                            text: currentSub.title,
                            symbol: "arrow_back",
                            action: { submenuStack.removeLast() }
                        )
                    ) {
                        submenuStack.removeLast()
                    }
                    StyledMenuSeparator()
                }

                ForEach(activeEntries.indices, id: \.self) { index in
                    switch activeEntries[index] {
                    case .separator:
                        StyledMenuSeparator()
                    case let .item(item):
                        StyledMenuItem(item: item) {
                            if !item.submenu.isEmpty {
                                submenuStack.append((title: item.text, entries: item.submenu))
                            } else {
                                dismiss()
                                item.action()
                            }
                        }
                    }
                }
            }
            .padding(8)
            .background(
                GeometryReader { inner in
                    Color.clear
                        .onAppear { contentHeight = inner.size.height }
                        .onChange(of: inner.size.height) { _, h in contentHeight = h }
                }
            )
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(minWidth: 220, maxWidth: 440)
        .frame(height: max(44, contentHeight))
        .background(
            RoundedRectangle(cornerRadius: Appearance.rounding.normal, style: .continuous)
                .fill(colors.surfaceContainer)
                .overlay(
                    RoundedRectangle(cornerRadius: Appearance.rounding.normal, style: .continuous)
                        .strokeBorder(colors.layer0Border, lineWidth: 1)
                )
        )
        .softShadow(radius: Appearance.rounding.normal, blur: 16, y: 4, color: colors.shadowColor)
        .opacity(appeared ? 1 : 0)
        .animation(Motion.animation(.timingCurve(0.22, 1, 0.36, 1, duration: appeared ? 0.150 : 0.100), still: still), value: appeared)
        .onAppear { appeared = true }
    }
}
