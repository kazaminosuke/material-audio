// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One row of a `StyledMenu` (`qml/components/StyledMenuItem.qml`).
struct StyledMenuItem: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let item: MenuItem
    let onTap: () -> Void

    @State private var hovered = false
    @State private var pressed = false

    private var hasLeading: Bool {
        !item.symbol.isEmpty || item.checked != nil
    }

    private var leadingSymbol: String {
        if let checked = item.checked {
            return checked ? "check" : ""
        }
        return item.symbol
    }

    private var hasTrailing: Bool {
        !item.submenu.isEmpty || !item.trailingSymbol.isEmpty
    }

    private var trailingGlyph: String {
        !item.submenu.isEmpty ? "chevron_right" : item.trailingSymbol
    }

    private var foreground: Color {
        item.destructive ? colors.error : colors.onSurface
    }

    private var backgroundFill: Color {
        if pressed { return colors.layer2Active }
        return colors.layer2Hover.opacity(hovered ? 1 : 0)
    }

    var body: some View {
        Button {
            guard item.enabled else { return }
            onTap()
        } label: {
            HStack(spacing: 12) {
                if hasLeading {
                    if leadingSymbol.isEmpty {
                        Color.clear.frame(width: 20, height: 20)
                    } else {
                        Symbol(
                            leadingSymbol,
                            size: 20,
                            color: item.destructive ? foreground : colors.onSurfaceVariant
                        )
                    }
                }

                StyledText(item.text, size: Appearance.fontSize.small, color: foreground, lines: 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 12)
            .padding(.trailing, hasTrailing ? 36 : 16)
            .frame(minWidth: 200, minHeight: 40, maxHeight: 40)
            .overlay(alignment: .trailing) {
                if hasTrailing {
                    Symbol(trailingGlyph, size: 20, color: colors.onSurfaceVariant)
                        .padding(.trailing, 10)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: Appearance.rounding.small, style: .circular)
                    .fill(backgroundFill)
                    .animation(Motion.animation(Motion.fast, still: still), value: hovered)
                    .animation(Motion.animation(Motion.fast, still: still), value: pressed)
            )
            .contentShape(RoundedRectangle(cornerRadius: Appearance.rounding.small, style: .circular))
        }
        .buttonStyle(MenuItemPressStyle(pressed: $pressed))
        .scaleEffect(pressed ? 0.98 : 1)
        .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: pressed)
        .disabled(!item.enabled)
        .opacity(item.enabled ? 1 : 0.38)
        .onHover { hovered = $0 }
        .onDisappear { pressed = false }
    }
}

private struct MenuItemPressStyle: ButtonStyle {
    @Binding var pressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, down in pressed = down }
    }
}
