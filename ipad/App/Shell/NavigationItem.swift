// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A navigation drawer row: Material 3's pill indicator behind the selected one,
/// opening from the middle and going wavy under the pointer, its icon popping
/// onto a shape of its own; a state layer on hover, and room for a trailing
/// control (qml/shell/NavigationItem.qml).
struct NavigationItem<Trailing: View>: View {
    let text: String
    var symbol: String = ""
    var artworkURL: String? = nil
    var fallbackKey: String = ""
    var selected: Bool = false
    var showArtwork: Bool = false
    var iconShape: String = "cookie9"
    var keepsShape: Bool = false
    var indent: CGFloat = 0
    var compact: Bool = false
    var height: CGFloat = 40
    let action: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still
    @State private var hovered = false
    @State private var pressed = false

    init(
        _ text: String,
        symbol: String = "",
        artworkURL: String? = nil,
        fallbackKey: String = "",
        selected: Bool = false,
        showArtwork: Bool = false,
        iconShape: String = "cookie9",
        keepsShape: Bool = false,
        indent: CGFloat = 0,
        compact: Bool = false,
        height: CGFloat = 40,
        action: @escaping () -> Void,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.text = text
        self.symbol = symbol
        self.artworkURL = artworkURL
        self.fallbackKey = fallbackKey
        self.selected = selected
        self.showArtwork = showArtwork
        self.iconShape = iconShape
        self.keepsShape = keepsShape
        self.indent = indent
        self.compact = compact
        self.height = height
        self.action = action
        self.trailing = trailing
    }

    private var effectiveFallbackKey: String {
        fallbackKey.isEmpty ? text : fallbackKey
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                NavigationItemContent(
                    text: text,
                    symbol: symbol,
                    artworkURL: artworkURL,
                    fallbackKey: effectiveFallbackKey,
                    selected: selected,
                    showArtwork: showArtwork,
                    iconShape: iconShape,
                    keepsShape: keepsShape,
                    indent: indent,
                    compact: compact,
                    height: height,
                    hovered: hovered
                )
            }
            .buttonStyle(NavigationItemPressStyle(pressed: $pressed))
            .accessibilityLabel(text)
            .accessibilityAddTraits(selected ? .isSelected : [])

            if !compact && Trailing.self != EmptyView.self {
                HStack(spacing: 2) {
                    trailing()
                }
                .padding(.leading, 4)
                .padding(.trailing, 8)
            } else if !compact {
                Spacer().frame(width: 8)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background {
            ZStack {
                // Unselected state layer
                Capsule()
                    .fill(
                        !selected && pressed
                            ? colors.layer1Active
                            : colors.layer1Hover.opacity(!selected && hovered ? 1 : 0)
                    )
                    .animation(still.performance ? nil : Motion.fast, value: hovered)
                    .animation(still.performance ? nil : Motion.fast, value: pressed)

                // Selected pill opening from the middle, going wavy on hover
                GeometryReader { geo in
                    let openness: CGFloat = selected ? 1 : 0
                    let pillWidth = geo.size.width * (0.35 + 0.65 * openness)
                    WavyClip(radius: height / 2, wavy: selected && hovered, depth: 2, wavelength: 14) {
                        Capsule()
                            .fill(
                                pressed ? colors.secondaryContainerActive
                                    : hovered ? colors.secondaryContainerHover
                                    : colors.secondaryContainer
                            )
                            .animation(still.performance ? nil : Motion.fast, value: hovered)
                            .animation(still.performance ? nil : Motion.fast, value: pressed)
                    }
                    .animation(still.performance ? nil : Motion.elementMove) { view in
                        view.frame(width: pillWidth, height: height)
                    }
                    .animation(still.performance ? nil : .easeOut(duration: 0.16)) { view in
                        view.opacity(selected ? 1 : 0)
                    }
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }

                // Focus ring role preserved for visual parity
                Capsule()
                    .strokeBorder(colors.secondary.opacity(0), lineWidth: 2)
            }
            .clipShape(RoundedRectangle(cornerRadius: Appearance.rounding.full, style: .continuous))
        }
        .onHover { hovered = $0 }
        .help(compact ? text : "")
    }
}

extension NavigationItem where Trailing == EmptyView {
    init(
        _ text: String,
        symbol: String = "",
        artworkURL: String? = nil,
        fallbackKey: String = "",
        selected: Bool = false,
        showArtwork: Bool = false,
        iconShape: String = "cookie9",
        keepsShape: Bool = false,
        indent: CGFloat = 0,
        compact: Bool = false,
        height: CGFloat = 40,
        action: @escaping () -> Void
    ) {
        self.init(
            text,
            symbol: symbol,
            artworkURL: artworkURL,
            fallbackKey: fallbackKey,
            selected: selected,
            showArtwork: showArtwork,
            iconShape: iconShape,
            keepsShape: keepsShape,
            indent: indent,
            compact: compact,
            height: height,
            action: action
        ) {
            EmptyView()
        }
    }
}

private struct NavigationItemContent: View {
    let text: String
    let symbol: String
    let artworkURL: String?
    let fallbackKey: String
    let selected: Bool
    let showArtwork: Bool
    let iconShape: String
    let keepsShape: Bool
    let indent: CGFloat
    let compact: Bool
    let height: CGFloat
    let hovered: Bool

    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still

    var body: some View {
        HStack(spacing: 12) {
            if showArtwork {
                ArtworkImage(
                    artworkURL,
                    radius: 5,
                    circular: false,
                    placeholder: "queue_music",
                    fallbackKey: fallbackKey
                )
                .frame(width: 24, height: 24)
            } else {
                ZStack {
                    if !selected {
                        Symbol(
                            symbol,
                            size: 22,
                            fill: 0,
                            weight: hovered ? 600 : 400,
                            color: colors.onSurfaceVariant
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.7)))
                    }
                    if selected {
                        ShapeIcon(
                            symbol,
                            shape: iconShape,
                            size: 30,
                            iconSize: 17,
                            fill: 1,
                            color: colors.primary,
                            iconColor: colors.onPrimary,
                            keepsShape: keepsShape,
                            hovered: hovered
                        )
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                    }
                }
                .frame(width: 24, height: 24)
                .animation(still.performance ? nil : Motion.outBack(0.32, overshoot: 2.4), value: selected)
            }

            if !compact {
                StyledText(
                    text,
                    size: Appearance.fontSize.small,
                    weight: selected ? .semibold : .medium,
                    color: selected ? colors.onSecondaryContainer : colors.onSurface,
                    lines: 1
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.leading, compact ? 0 : 16 + indent)
        .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
        .frame(height: height)
        .contentShape(Rectangle())
    }
}

private struct NavigationItemPressStyle: ButtonStyle {
    @Binding var pressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, down in
                pressed = down
            }
    }
}
