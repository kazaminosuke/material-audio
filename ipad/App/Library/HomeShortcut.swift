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
    @State private var pressed = false
    @State private var pressSeen = false
    @State private var pressBeganAt: Date?
    @State private var pressEndedAt: Date?
    @State private var tapBouncing = false
    @State private var tapBounceTask: Task<Void, Never>?

    private static let tapBounceMs = 150

    var body: some View {
        let squished = pressed || tapBouncing
        let engaged = hovered || squished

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
                action()
            }
        } label: {
            WavyClip(radius: 16, wavy: engaged, depth: 2.5, wavelength: 18) {
                HStack(spacing: 12) {
                    ShapeIcon(
                        symbol,
                        shape: iconShape,
                        size: 44,
                        iconSize: 21,
                        color: colors.primaryContainer,
                        iconColor: colors.onPrimaryContainer,
                        keepsShape: keepsShape,
                        hovered: engaged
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
                        .offset(x: engaged ? 2 : 0)
                        .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: engaged)
                }
                .padding(.leading, 10)
                .padding(.trailing, 12)
                .frame(maxWidth: .infinity)
                .frame(height: 64)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .circular)
                        .fill(engaged ? colors.surfaceContainerHighest : colors.surfaceContainerHigh)
                        .animation(still.performance ? nil : Motion.fast, value: engaged)
                )
            }
        }
        .buttonStyle(HomeShortcutButtonStyle(hovered: hovered, tapBouncing: tapBouncing, pressed: $pressed, still: still))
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
        .onDisappear {
            pressed = false
            pressSeen = false
            pressBeganAt = nil
            pressEndedAt = nil
            tapBouncing = false
            tapBounceTask?.cancel()
            tapBounceTask = nil
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Format.joined([title, subtitle], ", "))
    }
}

private struct HomeShortcutButtonStyle: ButtonStyle {
    let hovered: Bool
    let tapBouncing: Bool
    @Binding var pressed: Bool
    let still: Stillness

    func makeBody(configuration: Configuration) -> some View {
        let squished = configuration.isPressed || tapBouncing
        return configuration.label
            .scaleEffect(squished ? 0.95 : (hovered ? 1.02 : 1))
            .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: squished)
            .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: hovered)
            .onChange(of: configuration.isPressed) { _, down in pressed = down }
    }
}
