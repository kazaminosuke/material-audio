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
    /// opened when the row is held
    var menu: (() -> [MenuEntry])? = nil
    let action: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still
    @State private var hovered = false
    @State private var pressed = false
    @State private var pressSeen = false
    @State private var pressBeganAt: Date?
    @State private var pressEndedAt: Date?
    @State private var tapBouncing = false
    @State private var tapBounceTask: Task<Void, Never>?
    @State private var selectionWave = false
    @State private var iconPulse = false
    @State private var waveTask: Task<Void, Never>?
    @State private var pulseTask: Task<Void, Never>?

    private static var tapBounceMs: Int { 150 }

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
        menu: (() -> [MenuEntry])? = nil,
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
        self.menu = menu
        self.action = action
        self.trailing = trailing
    }

    private var effectiveFallbackKey: String {
        fallbackKey.isEmpty ? text : fallbackKey
    }

    private func triggerSelectionMotion() {
        guard !still.performance && !still.reduceMotion else { return }
        waveTask?.cancel()
        pulseTask?.cancel()
        selectionWave = true
        iconPulse = true
        waveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(380))
            if !Task.isCancelled { selectionWave = false }
        }
        pulseTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(320))
            if !Task.isCancelled { iconPulse = false }
        }
    }

    var body: some View {
        let squished = pressed || tapBouncing

        HStack(spacing: 0) {
            Button {
                TouchTracker.shared.press {
                    if !still.performance {
                        let now = Date()
                        let seenForTap = pressed || (pressSeen && pressEndedAt.map { now.timeIntervalSince($0) < 0.25 } ?? false)
                        let heldMs = seenForTap ? max(0, Int((pressBeganAt.map { now.timeIntervalSince($0) } ?? 0) * 1000)) : 0
                        let remainingMs = max(0, Self.tapBounceMs - heldMs)
                        if remainingMs >= 16 {
                            tapBounceTask?.cancel()
                            tapBouncing = true
                            tapBounceTask = Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(remainingMs))
                                if !Task.isCancelled { tapBouncing = false }
                            }
                        }
                    }
                    pressSeen = false
                    pressBeganAt = nil
                    pressEndedAt = nil
                    if selected { triggerSelectionMotion() }
                    action()
                }
            } label: {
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
                    hovered: hovered || squished || iconPulse
                )
            }
            .buttonStyle(PlainPressStyle(pressed: $pressed, menu: menu))
            .accessibilityLabel(text)
            .accessibilityAddTraits(selected ? .isSelected : [])

            if !compact && Trailing.self != EmptyView.self {
                HStack(spacing: 2) {
                    trailing()
                }
                .padding(.leading, 8)
                .padding(.trailing, 8)
            } else if !compact {
                Spacer().frame(width: 16)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background {
            ZStack {
                // Unselected state layer
                Capsule(style: .circular)
                    .fill(
                        !selected && squished
                            ? colors.layer1Active
                            : colors.layer1Hover.opacity(!selected && hovered ? 1 : 0)
                    )
                    .animation(still.performance ? nil : Motion.fast, value: hovered)
                    .animation(still.performance ? nil : Motion.fast, value: squished)

                // Selected pill opening from the middle, going wavy on hover or touch
                GeometryReader { geo in
                    let openness: CGFloat = selected ? 1 : 0
                    let pillWidth = geo.size.width * (0.35 + 0.65 * openness)
                    WavyClip(
                        radius: height / 2,
                        wavy: selected && (hovered || squished || selectionWave),
                        depth: 2,
                        wavelength: 14
                    ) {
                        Capsule(style: .circular)
                            .fill(
                                squished ? colors.secondaryContainerActive
                                    : hovered ? colors.secondaryContainerHover
                                    : colors.secondaryContainer
                            )
                            .animation(still.performance ? nil : Motion.fast, value: hovered)
                            .animation(still.performance ? nil : Motion.fast, value: squished)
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
                Capsule(style: .circular)
                    .strokeBorder(colors.secondary.opacity(0), lineWidth: 2)
            }
            .clipShape(RoundedRectangle(cornerRadius: Appearance.rounding.full, style: .circular))
        }
        .scaleEffect(squished ? 0.975 : 1)
        .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: squished)
        .onHover { hovered = $0 }
        .onChange(of: pressed) { _, down in
            if down {
                pressSeen = true
                pressBeganAt = Date()
                pressEndedAt = nil
                tapBounceTask?.cancel()
                tapBounceTask = nil
                tapBouncing = false
            } else {
                pressEndedAt = Date()
            }
        }
        .onChange(of: selected) { _, isSelected in
            if isSelected { triggerSelectionMotion() }
        }
        .onDisappear {
            pressed = false
            pressSeen = false
            pressBeganAt = nil
            pressEndedAt = nil
            tapBouncing = false
            tapBounceTask?.cancel()
            tapBounceTask = nil
            selectionWave = false
            iconPulse = false
            waveTask?.cancel()
            waveTask = nil
            pulseTask?.cancel()
            pulseTask = nil
        }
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
                        .transition(.pageReveal(still))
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
                        .transition(.pageReveal(still, overshoot: 2.4))
                    }
                }
                .frame(width: 24, height: 24)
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
