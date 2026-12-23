// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One colour theme in the settings: a little window in its colours, with a
/// page, two lines of text and its three accents, and its name beneath. The
/// chosen one wears a ring and a tick that springs in (qml/settings/ThemeSwatch.qml).
struct ThemeSwatch: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let option: ThemeOption
    var selected: Bool = false
    let action: () -> Void

    @State private var hovered = false
    @GestureState private var pressed = false

    init(option: ThemeOption, selected: Bool = false, action: @escaping () -> Void) {
        self.option = option
        self.selected = selected
        self.action = action
    }

    private var matugen: Bool { option.id == "system" }

    var body: some View {
        RippleButton(
            radius: Appearance.rounding.normal,
            background: .clear,
            bounce: false,
            action: action
        ) {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    ZStack(alignment: .topLeading) {
                        if matugen && !still.performance {
                            ZStack {
                                RoundedRectangle(cornerRadius: 16, style: .circular)
                                    .fill(Color.clear)
                                    .softShadow(radius: 16, blur: 14, x: -3, y: 0, color: option.primary)
                                RoundedRectangle(cornerRadius: 16, style: .circular)
                                    .fill(Color.clear)
                                    .softShadow(radius: 16, blur: 12, x: 3, y: 0, color: option.tertiary.opacity(0.6))
                            }
                            .opacity(selected ? 0.65 : (hovered ? 0.55 : 0.35))
                            .animation(still.reduceMotion ? nil : Motion.fast, value: selected)
                            .animation(still.reduceMotion ? nil : Motion.fast, value: hovered)
                        }

                        RoundedRectangle(cornerRadius: 16, style: .circular)
                            .fill(option.window)
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .circular)
                                    .strokeBorder(
                                        selected
                                            ? colors.primary
                                            : matugen
                                                ? option.primary.opacity(0.65)
                                                : option.text.opacity(0.14),
                                        lineWidth: selected ? 3 : 1
                                    )
                                    .animation(still.performance ? nil : Motion.fast, value: selected)
                            )

                        // The sidebar's entries
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(0 ..< 3, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 2, style: .circular)
                                    .fill(option.text.opacity(0.35))
                                    .frame(width: 10, height: 4)
                            }
                        }
                        .offset(x: 9, y: 12)

                        // The page preview inside the mini window
                        let pageWidth: CGFloat = 124 - 34
                        let pageHeight: CGFloat = 76 - 16
                        ZStack(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: 9, style: .circular)
                                .fill(option.page)

                            RoundedRectangle(cornerRadius: 2.5, style: .circular)
                                .fill(option.text.opacity(0.85))
                                .frame(width: pageWidth * 0.62, height: 5)
                                .offset(x: 8, y: 9)

                            RoundedRectangle(cornerRadius: 2.5, style: .circular)
                                .fill(option.text.opacity(0.45))
                                .frame(width: pageWidth * 0.4, height: 5)
                                .offset(x: 8, y: 19)

                            VStack {
                                Spacer(minLength: 0)
                                HStack(spacing: 4) {
                                    MaterialShape(still.noShapes ? "circle" : "heart")
                                        .fill(option.primary)
                                        .frame(width: 13, height: 13)
                                    MaterialShape(still.noShapes ? "circle" : "clover4")
                                        .fill(option.secondary)
                                        .frame(width: 13, height: 13)
                                    MaterialShape(still.noShapes ? "circle" : "cookie9")
                                        .fill(option.tertiary)
                                        .frame(width: 13, height: 13)
                                }
                                .padding(.leading, 8)
                                .padding(.bottom, 8)
                            }
                        }
                        .frame(width: pageWidth, height: pageHeight)
                        .offset(x: 26, y: 8)
                    }
                    .frame(width: 124, height: 76)

                    ZStack {
                        MaterialShape(still.noShapes ? "circle" : "cookie9")
                            .fill(colors.primary)
                            .rotationEffect(.degrees(selected ? 0 : -90))
                            .animation(nil, value: selected)
                        Symbol("check", size: 16, weight: 700, color: colors.onPrimary)
                    }
                    .frame(width: 26, height: 26)
                    .scaleEffect(selected ? 1 : 0.005)
                    .opacity(selected ? 1 : 0.01 > 0.01 ? 1 : 0)
                    .offset(x: 6, y: -6)
                    .animation(still.performance ? nil : Motion.bounce, value: selected)
                }

                StyledText(
                    tr(option.name),
                    size: Appearance.fontSize.smaller,
                    weight: selected ? .semibold : .regular,
                    color: selected ? colors.primary : colors.onSurface,
                    lines: 1
                )
                .frame(width: 124, alignment: .center)
            }
            .frame(width: 124, height: 104, alignment: .top)
        }
        .scaleEffect(pressed ? 0.94 : (hovered ? 1.04 : 1))
        .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: pressed)
        .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: hovered)
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .updating($pressed) { _, state, _ in state = true }
        )
        .onHover { hovered = $0 }
        .accessibilityLabel(tr(option.name))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
