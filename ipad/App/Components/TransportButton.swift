// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// Transport icon button with one-shot nudge/bounce effects and spring-in
/// toggled/hover shapes (`qml/components/TransportButton.qml`, `contract.md` §6).
struct TransportButton: View {
    enum Effect {
        case none
        case nudgeLeft
        case nudgeRight
        case bounce
    }

    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still
    @Environment(\.isEnabled) private var isEnabled

    let symbol: String
    let label: String
    let effect: Effect
    let toggledShape: String?
    let size: CGFloat
    let iconSize: CGFloat
    let toggled: Bool
    let hoverShape: String?
    let hoverAngle: Double
    let alwaysFilled: Bool
    let fillsWhenToggled: Bool
    let color: Color?
    let hoverBackground: Color?
    let onSecondaryClick: (() -> Void)?
    let action: () -> Void

    @State private var hovered = false
    @State private var pressed = false
    @State private var tapShapeShown = false
    @State private var tapShapeTask: Task<Void, Never>?
    @State private var effectTask: Task<Void, Never>?
    @State private var shiftX: CGFloat = 0
    @State private var popScale: CGFloat = 1

    init(
        _ symbol: String,
        label: String,
        effect: Effect = .none,
        toggledShape: String? = nil,
        size: CGFloat = 40,
        iconSize: CGFloat = 24,
        toggled: Bool = false,
        hoverShape: String? = nil,
        hoverAngle: Double = 0,
        alwaysFilled: Bool = false,
        fillsWhenToggled: Bool = true,
        color: Color? = nil,
        hoverBackground: Color? = nil,
        onSecondaryClick: (() -> Void)? = nil,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.label = label
        self.effect = effect
        self.toggledShape = toggledShape
        self.size = size
        self.iconSize = iconSize
        self.toggled = toggled
        self.hoverShape = hoverShape
        self.hoverAngle = hoverAngle
        self.alwaysFilled = alwaysFilled
        self.fillsWhenToggled = fillsWhenToggled
        self.color = color
        self.hoverBackground = hoverBackground
        self.onSecondaryClick = onSecondaryClick
        self.action = action
    }

    private var hasShape: Bool {
        !(toggledShape ?? "").isEmpty || !(hoverShape ?? "").isEmpty
    }

    private var showsShape: Bool {
        (toggled && !(toggledShape ?? "").isEmpty)
            || ((hovered || pressed || tapShapeShown) && isEnabled && hasShape)
    }

    private var backingShape: String {
        if still.noShapes { return "circle" }
        let useHover = !(hoverShape ?? "").isEmpty && !(toggled && !(toggledShape ?? "").isEmpty)
        if useHover, let hoverShape { return hoverShape }
        if let toggledShape, !toggledShape.isEmpty { return toggledShape }
        return "circle"
    }

    private var backingAngle: Double {
        let useHover = !(hoverShape ?? "").isEmpty && !(toggled && !(toggledShape ?? "").isEmpty)
        return (useHover && !still.noShapes) ? hoverAngle : 0
    }

    private var backingColor: Color {
        if toggled {
            if pressed { return colors.secondaryContainerActive }
            return hovered ? colors.secondaryContainerHover : colors.secondaryContainer
        }
        return pressed ? colors.surfaceContainerHighestActive : colors.surfaceContainerHighest
    }

    private var resolvedIconColor: Color {
        if let color { return color }
        return toggled ? colors.primary : colors.onSurfaceVariant
    }

    var body: some View {
        let shapeSize = (size + 8) * 0.9
        let restHover = hoverBackground ?? colors.layer1Hover
        let glyphFill: Double = alwaysFilled || (toggled && fillsWhenToggled) ? 1 : 0
        ZStack {
            if hasShape {
                MaterialShape(backingShape, angle: backingAngle)
                    .fill(backingColor)
                    .frame(width: shapeSize, height: shapeSize)
                    .animation(Motion.animation(Motion.fast, still: still), value: backingColor)
                    .opacity(showsShape ? 1 : 0)
                    .animation(Motion.animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.140), still: still), value: showsShape)
                    .scaleEffect(showsShape ? 1 : 0.35)
                    .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: showsShape)
                    // it is part of the button, and squishes and dims with it
                    .scaleEffect(pressed && isEnabled ? 1 - min(0.1, 5 / max(size, 1)) : 1)
                    .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: pressed)
                    .opacity(isEnabled ? 1 : 0.38)
                    .allowsHitTesting(false)
            }

            RippleButton(
                radius: Appearance.rounding.full,
                toggled: toggled,
                background: .clear,
                toggledBackground: .clear,
                ripple: colors.layer1Active,
                bounce: true,
                hoverBackground: hasShape ? .clear : restHover,
                toggledHoverBackground: hasShape ? .clear : restHover,
                toggledRipple: colors.layer1Active,
                rippleEnabled: !hasShape,
                onPress: { pressed = $0 },
                onHold: onSecondaryClick.map { held in { held(); return true } }
            ) {
                triggerEffect()
                action()
            } label: {
                Symbol(symbol, size: iconSize, fill: glyphFill, color: resolvedIconColor)
                    .frame(width: size, height: size)
            }
        }
        .frame(width: size, height: size)
        .scaleEffect(popScale)
        .offset(x: shiftX)
        .onHover { hovered = $0 }
        .onDisappear {
            pressed = false
            tapShapeShown = false
            tapShapeTask?.cancel()
            tapShapeTask = nil
            effectTask?.cancel()
            effectTask = nil
        }
        .accessibilityLabel(label)
        .help(label)
    }

    private func triggerEffect() {
        guard !still.performance else { return }
        if hasShape && !(toggled && !(toggledShape ?? "").isEmpty) {
            tapShapeTask?.cancel()
            tapShapeShown = true
            tapShapeTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(220))
                if !Task.isCancelled { tapShapeShown = false }
            }
        }
        switch effect {
        case .none:
            break
        case .nudgeLeft, .nudgeRight:
            let delta: CGFloat = effect == .nudgeLeft ? -4 : 4
            effectTask?.cancel()
            withAnimation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.090)) {
                shiftX = delta
            }
            effectTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled else { return }
                withAnimation(Motion.expressiveFastSpatial(0.350)) {
                    shiftX = 0
                }
            }
        case .bounce:
            effectTask?.cancel()
            withAnimation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.110)) {
                popScale = 1.15
            }
            effectTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(110))
                guard !Task.isCancelled else { return }
                withAnimation(Motion.expressiveDefaultSpatial(0.400)) {
                    popScale = 1
                }
            }
        }
    }
}
