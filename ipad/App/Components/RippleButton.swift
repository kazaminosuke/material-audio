// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// State-layer button with hover tint, press ripple, corner squaring and
/// spring squish (`qml/components/RippleButton.qml`, `contract.md` §6).
///
/// The press is the `ButtonStyle`'s own, which gives way to a list that scrolls;
/// a gesture on the button beside it would not.
struct RippleButton<Label: View>: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still
    @Environment(\.isEnabled) private var isEnabled

    let radius: CGFloat
    let pressedRadius: CGFloat?
    let toggled: Bool
    let background: Color
    let hoverBackground: Color?
    let toggledBackground: Color?
    let toggledHoverBackground: Color?
    let ripple: Color?
    let toggledRipple: Color?
    let rippleEnabled: Bool
    let bounce: Bool
    let borderWidth: CGFloat
    let borderColor: Color
    let showBackground: Bool
    let onPress: ((Bool) -> Void)?
    let onHold: (() -> Bool)?
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var hovered = false
    @State private var pressed = false
    @State private var pressSeen = false
    @State private var pressBeganAt: Date?
    @State private var pressEndedAt: Date?
    @State private var unseenTaps = 0
    @State private var tapBouncing = false
    @State private var tapBounceTask: Task<Void, Never>?
    @State private var width: CGFloat = 40

    private static var tapBounceMs: Int { 150 }

    init(
        radius: CGFloat = Appearance.rounding.small,
        toggled: Bool = false,
        background: Color = .clear,
        toggledBackground: Color? = nil,
        ripple: Color? = nil,
        bounce: Bool = true,
        pressedRadius: CGFloat? = nil,
        hoverBackground: Color? = nil,
        toggledHoverBackground: Color? = nil,
        toggledRipple: Color? = nil,
        rippleEnabled: Bool = true,
        borderWidth: CGFloat = 0,
        borderColor: Color = .clear,
        showBackground: Bool = true,
        onPress: ((Bool) -> Void)? = nil,
        onHold: (() -> Bool)? = nil,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.radius = radius
        self.pressedRadius = pressedRadius
        self.toggled = toggled
        self.background = background
        self.hoverBackground = hoverBackground
        self.toggledBackground = toggledBackground
        self.toggledHoverBackground = toggledHoverBackground
        self.ripple = ripple
        self.toggledRipple = toggledRipple
        self.rippleEnabled = rippleEnabled
        self.bounce = bounce
        self.borderWidth = borderWidth
        self.borderColor = borderColor
        self.showBackground = showBackground
        self.onPress = onPress
        self.onHold = onHold
        self.action = action
        self.label = label
    }

    private var engagedPress: Bool { pressed || tapBouncing }

    private var effectiveRadius: CGFloat {
        engagedPress ? (pressedRadius ?? radius) : radius
    }

    private var resolvedBackground: Color {
        let rest = toggled ? (toggledBackground ?? colors.primary) : background
        let hover = toggled ? (toggledHoverBackground ?? colors.primaryHover) : (hoverBackground ?? colors.layer1Hover)
        let lit = hovered || engagedPress
        return lit ? Appearance.fadeable(hover, rest) : Appearance.fadeable(rest, hover)
    }

    private var resolvedRipple: Color {
        toggled ? (toggledRipple ?? ripple ?? colors.primaryActive) : (ripple ?? colors.layer1Active)
    }

    private var pressScale: CGFloat {
        guard bounce && engagedPress else { return 1 }
        return 1 - min(0.1, 5 / max(width, 1))
    }

    var body: some View {
        Button {
            TouchTracker.shared.press {
                let now = Date()
                let seenForTap = pressed || (pressSeen && pressEndedAt.map { now.timeIntervalSince($0) < 0.25 } ?? false)
                if !seenForTap {
                    unseenTaps += 1
                }
                if bounce && !still.performance {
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
            label()
                .background(
                    GeometryReader { proxy in
                        Group {
                            if showBackground {
                                let clampedRadius = min(effectiveRadius, min(proxy.size.width, proxy.size.height) / 2)
                                ZStack {
                                    RoundedRectangle(cornerRadius: clampedRadius, style: .circular)
                                        .fill(resolvedBackground)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: clampedRadius, style: .circular)
                                                .strokeBorder(borderColor, lineWidth: borderWidth)
                                        )
                                        .animation(Motion.animation(Motion.fast, still: still), value: engagedPress)
                                    if rippleEnabled {
                                        Ripple(
                                            color: resolvedRipple,
                                            cornerRadius: clampedRadius,
                                            taps: unseenTaps,
                                            pressed: pressed
                                        )
                                    }
                                }
                            } else {
                                Color.clear
                            }
                        }
                        .onAppear { width = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, w in width = w }
                    }
                )
        }
        .buttonStyle(RipplePressStyle(pressed: $pressed))
        .modifier(HoldModifier(pressed: pressed, enabled: onHold != nil) { onHold?() ?? false })
        .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still)) { content in
            content.scaleEffect(pressScale)
        }
        .opacity(isEnabled ? 1 : 0.38)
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
            onPress?(down)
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
        .animation(Motion.animation(Motion.fast, still: still), value: hovered)
        .animation(Motion.animation(Motion.fast, still: still), value: toggled)
    }
}

private struct RipplePressStyle: ButtonStyle {
    @Binding var pressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(TouchRoom())
            .onChange(of: configuration.isPressed) { _, down in
                pressed = down
            }
    }
}

/// A button is drawn as small as on the PC, but a finger finds it in 40 points
/// each way. Beside another button the later one wins what they share.
struct TouchRoom: Shape {
    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: min(0, (rect.width - 40) / 2), dy: min(0, (rect.height - 40) / 2)))
    }
}
