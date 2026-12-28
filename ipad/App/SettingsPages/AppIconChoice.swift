// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One app icon in the settings, shown as the icon itself. The chosen one sits
/// on a tonal plate that tightens its corners, gains a ring, and a tick springs
/// in at its corner (qml/settings/AppIconChoice.qml).
struct AppIconChoice: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let source: String
    var selected: Bool = false
    var caption: String = ""
    var accessibilityName: String = ""
    let action: () -> Void

    @State private var hovered = false
    @State private var pressed = false

    private let plate: CGFloat = 88

    init(
        source: String,
        selected: Bool = false,
        caption: String = "",
        accessibilityName: String = "",
        action: @escaping () -> Void
    ) {
        self.source = source
        self.selected = selected
        self.caption = caption
        self.accessibilityName = accessibilityName
        self.action = action
    }

    var body: some View {
        let engaged = hovered || pressed

        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    RoundedRectangle(
                        cornerRadius: selected ? Appearance.rounding.normal : Appearance.rounding.veryLarge,
                        style: .circular
                    )
                    .fill(
                        selected
                            ? colors.secondaryContainer
                            : pressed ? colors.layer1Active
                            : hovered ? colors.layer1Hover
                            : Color.clear
                    )
                    .overlay(
                        RoundedRectangle(
                            cornerRadius: selected ? Appearance.rounding.normal : Appearance.rounding.veryLarge,
                            style: .circular
                        )
                        .strokeBorder(
                            selected ? colors.primary : colors.outlineVariant,
                            lineWidth: selected ? 3 : 1
                        )
                    )
                    .animation(still.performance ? nil : Motion.elementMove, value: selected)
                    .animation(still.performance ? nil : Motion.fast, value: hovered)
                    .animation(still.performance ? nil : Motion.fast, value: pressed)

                    Image(source)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .circular))
                        .scaleEffect(selected ? 1.06 : (engaged ? 1.02 : 0.96))
                        .animation(still.performance ? nil : Motion.small, value: selected)
                        .animation(still.performance ? nil : Motion.small, value: engaged)
                }
                .frame(width: plate, height: plate)

                ZStack {
                    MaterialShape(still.noShapes ? "circle" : "cookie9")
                        .fill(colors.primary)
                        .rotationEffect(.degrees(selected || still.reduceMotion ? 0 : -90))
                    Symbol("check", size: 16, weight: 700, color: colors.onPrimary)
                }
                .frame(width: 26, height: 26)
                .scaleEffect(selected ? 1 : 0.01)
                .opacity(selected ? 1 : 0)
                .offset(x: 5, y: -5)
                .animation(still.performance ? nil : Motion.small, value: selected)
            }
        }
        .buttonStyle(AppIconPressStyle(pressed: $pressed, still: still, caption: captionLabel))
        .onHover { hovered = $0 }
        .onDisappear { pressed = false }
        .accessibilityLabel(accessibilityName.isEmpty ? caption : accessibilityName)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    @ViewBuilder
    private var captionLabel: some View {
        if !caption.isEmpty {
            StyledText(
                caption,
                size: Appearance.fontSize.smaller,
                weight: selected ? .semibold : .regular,
                color: selected ? colors.primary : colors.onSurfaceVariant,
                lines: 1
            )
            .frame(width: plate, alignment: .center)
        }
    }
}

/// A press dips the tile; its name stays where it is.
private struct AppIconPressStyle<Caption: View>: ButtonStyle {
    @Binding var pressed: Bool
    let still: Stillness
    let caption: Caption

    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 6) {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.94 : 1)
                .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: configuration.isPressed)
            caption
        }
        .contentShape(Rectangle())
        .onChange(of: configuration.isPressed) { _, down in pressed = down }
    }
}
