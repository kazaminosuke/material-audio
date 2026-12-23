// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 popup menu card (`qml/components/StyledMenu.qml`):
/// `surfaceContainer` card, `1pt` `layer0Border`, `Appearance.rounding.normal`
/// corners, `8pt` padding, as wide as its widest entry, `2pt` spacing between items.
struct StyledMenu: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let entries: [MenuEntry]
    let dismiss: () -> Void

    @State private var submenuStack: [(title: String, entries: [MenuEntry])] = []
    @State private var appeared = false

    private var activeEntries: [MenuEntry] {
        submenuStack.last?.entries ?? entries
    }

    var body: some View {
        MenuCardLayout {
            // unseen, for the size the entries would like
            rows
                .hidden()
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            ScrollView(.vertical) {
                rows
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(
            RoundedRectangle(cornerRadius: Appearance.rounding.normal, style: .circular)
                .fill(colors.surfaceContainer)
                .overlay(
                    RoundedRectangle(cornerRadius: Appearance.rounding.normal, style: .circular)
                        .strokeBorder(colors.layer0Border, lineWidth: 1)
                )
        )
        .opacity(appeared ? 1 : 0)
        .animation(Motion.animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.150), still: still), value: appeared)
        .onAppear { appeared = true }
    }

    private var rows: some View {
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
    }
}

/// The menu's size (StyledMenu.qml): as wide as its widest entry, from 220 to
/// 440 and the padding, and no taller than the window less the margins, past
/// which it scrolls. The first subview is measured, the second one shown.
private struct MenuCardLayout: Layout {
    private func size(_ proposal: ProposedViewSize, _ subviews: Subviews) -> CGSize {
        guard let entries = subviews.first else { return .zero }
        let width = min(456, max(220, entries.sizeThatFits(.unspecified).width))
        let height = entries.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        let room = max(120, (proposal.height ?? .infinity) - 16)
        return CGSize(width: width, height: min(height, room))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        size(proposal, subviews)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        }
    }
}
