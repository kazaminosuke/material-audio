// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A library shortcut on Home (qml/library/HomeShortcut.qml).
struct HomeShortcut: View {
    let title: String
    let subtitle: String
    let symbol: String
    var iconShape: String
    var keepsShape: Bool
    let action: () -> Void

    init(
        title: String,
        subtitle: String,
        symbol: String,
        iconShape: String = "cookie9",
        keepsShape: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.iconShape = iconShape
        self.keepsShape = keepsShape
        self.action = action
    }

    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still
    @State private var hovered = false

    var body: some View {
        Button { TouchTracker.shared.press(action) } label: {
            WavyClip(radius: 16, wavy: hovered, depth: 2.5, wavelength: 18) {
                HStack(spacing: 12) {
                    ShapeIcon(
                        symbol,
                        shape: iconShape,
                        size: 44,
                        iconSize: 21,
                        color: colors.primaryContainer,
                        iconColor: colors.onPrimaryContainer,
                        keepsShape: keepsShape,
                        hovered: hovered
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        StyledText(
                            title,
                            size: Appearance.fontSize.small,
                            weight: .semibold,
                            lines: 1
                        )
                        StyledText(
                            subtitle,
                            size: Appearance.fontSize.smaller,
                            color: colors.onSurfaceVariant,
                            lines: 1
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // the words run up to the chevron
                    .padding(.trailing, -12)

                    Symbol("chevron_right", size: 18, color: colors.outline)
                }
                .padding(.leading, 10)
                .padding(.trailing, 12)
                .frame(maxWidth: .infinity)
                .frame(height: 64)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .circular)
                        .fill(hovered ? colors.surfaceContainerHighest : colors.surfaceContainerHigh)
                        .animation(still.performance ? nil : Motion.fast, value: hovered)
                )
            }
        }
        .buttonStyle(HomeShortcutButtonStyle(hovered: hovered, still: still))
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Format.joined([title, subtitle], ", "))
    }
}

private struct HomeShortcutButtonStyle: ButtonStyle {
    let hovered: Bool
    let still: Stillness

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : (hovered ? 1.02 : 1))
            .animation(still.performance ? nil : Motion.bounce, value: configuration.isPressed)
            .animation(still.performance ? nil : Motion.bounce, value: hovered)
    }
}
