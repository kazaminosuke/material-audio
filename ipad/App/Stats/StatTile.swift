// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One figure of the overview: a shape with its icon, the figure, and what it
/// counts (qml/stats/StatTile.qml).
struct StatTile: View {
    let value: String
    let label: String
    let symbol: String
    var iconShape: String
    var accent: Bool
    var trigger: AnyHashable?
    var animationIndex: Int

    init(
        value: String,
        label: String,
        symbol: String,
        iconShape: String = "cookie9",
        accent: Bool = false,
        trigger: AnyHashable? = nil,
        animationIndex: Int = 0
    ) {
        self.value = value
        self.label = label
        self.symbol = symbol
        self.iconShape = iconShape
        self.accent = accent
        self.trigger = trigger
        self.animationIndex = animationIndex
    }

    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still
    @State private var hovered = false
    @State private var pressed = false
    @State private var pressSeen = false
    @State private var unseenTaps = 0
    @State private var appeared = false
    @State private var iconPulse = false
    @State private var iconScale: CGFloat = 1
    @State private var motionTask: Task<Void, Never>?

    private var reduced: Bool {
        still.performance || still.reduceMotion
    }

    private var effectiveAppeared: Bool {
        appeared || reduced
    }

    private var tileScale: CGFloat {
        (pressed && !reduced) ? 0.96 : 1
    }

    private var iconActive: Bool {
        hovered || pressed || iconPulse
    }

    private func playAppearAnimation() {
        motionTask?.cancel()
        motionTask = nil
        if reduced {
            appeared = true
            iconScale = 1
            iconPulse = false
            return
        }
        appeared = false
        let delayMs = min(220, max(0, animationIndex) * 40)
        motionTask = Task { @MainActor in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            } else {
                await Task.yield()
            }
            guard !Task.isCancelled else { return }
            withAnimation(Motion.outBack(0.56, overshoot: 1.8)) {
                appeared = true
            }
        }
    }

    private func playPulse(staggered: Bool) {
        guard !reduced else { return }
        motionTask?.cancel()
        let delayMs = staggered ? min(200, max(0, animationIndex) * 35) : 0
        motionTask = Task { @MainActor in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled else { return }
            }
            withAnimation(Motion.bounce(reduced: still.reduceMotion)) {
                appeared = true
                iconPulse = true
                iconScale = 1.09
            }
            try? await Task.sleep(for: .milliseconds(210))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.bounce(reduced: still.reduceMotion)) {
                iconPulse = false
                iconScale = 1
            }
        }
    }

    var body: some View {
        Button {
            TouchTracker.shared.press {
                if !pressSeen { unseenTaps += 1 }
                pressSeen = false
                playPulse(staggered: false)
            }
        } label: {
            HStack(spacing: 14) {
                ShapeIcon(
                    symbol,
                    shape: iconShape,
                    size: 44,
                    iconSize: 22,
                    color: accent ? colors.primary : colors.secondaryContainer,
                    iconColor: accent ? colors.onPrimary : colors.onSecondaryContainer,
                    hovered: iconActive
                )
                .scaleEffect(effectiveAppeared ? iconScale : 0.72)
                .rotationEffect(.degrees(effectiveAppeared ? 0 : -22))

                VStack(alignment: .leading, spacing: 2) {
                    TitleText(
                        value,
                        size: Appearance.fontSize.huge,
                        color: accent ? colors.onPrimaryContainer : colors.onSurface,
                        lines: 1
                    )
                    StyledText(
                        label,
                        size: Appearance.fontSize.smaller,
                        color: accent ? colors.onPrimaryContainer : colors.onSurfaceVariant,
                        lines: 1
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 16)
            .padding(.trailing, 14)
            .frame(maxWidth: .infinity)
            .frame(height: 96)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 20, style: .circular)
                        .fill(accent ? colors.primaryContainer : colors.surfaceContainer)
                    RoundedRectangle(cornerRadius: 20, style: .circular)
                        .fill(colors.onSurface.opacity(pressed ? 0.06 : (hovered ? 0.03 : 0)))
                        .animation(still.performance ? nil : .easeOut(duration: 0.12), value: pressed)
                        .animation(still.performance ? nil : .easeOut(duration: 0.12), value: hovered)
                    Ripple(
                        color: (accent ? colors.primary : colors.onSurface).opacity(0.10),
                        cornerRadius: 20,
                        taps: unseenTaps,
                        pressed: pressed
                    )
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .circular)
                    .strokeBorder(colors.onSurface.opacity(accent ? 0 : 0.08), lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .circular))
        }
        .buttonStyle(PlainPressStyle(pressed: $pressed))
        .scaleEffect(tileScale)
        .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: pressed)
        .onHover { hovered = $0 }
        .onChange(of: pressed) { _, down in
            if down { pressSeen = true }
        }
        .onAppear {
            playAppearAnimation()
        }
        .onDisappear {
            motionTask?.cancel()
            motionTask = nil
            appeared = false
            iconPulse = false
            iconScale = 1
        }
        .onChange(of: trigger) { _, _ in
            playPulse(staggered: true)
        }
        .onChange(of: reduced) { _, isReduced in
            if isReduced {
                motionTask?.cancel()
                motionTask = nil
                appeared = true
                iconPulse = false
                iconScale = 1
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(value)")
    }
}
