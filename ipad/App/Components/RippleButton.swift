// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// State-layer button with hover tint, press ripple, corner squaring and
/// spring squish (`qml/components/RippleButton.qml`, `contract.md` §6).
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
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var hovered = false
    @State private var pressed = false
    @State private var pressLocation: CGPoint?
    @State private var pressSerial = 0
    @State private var width: CGFloat = 40
    @GestureState private var gestureDown = false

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
        self.action = action
        self.label = label
    }

    private var effectiveRadius: CGFloat {
        pressed ? (pressedRadius ?? radius) : radius
    }

    private var resolvedBackground: Color {
        let rest = toggled ? (toggledBackground ?? colors.primary) : background
        let hover = toggled ? (toggledHoverBackground ?? colors.primaryHover) : (hoverBackground ?? colors.layer1Hover)
        return hovered ? Appearance.fadeable(hover, rest) : Appearance.fadeable(rest, hover)
    }

    private var resolvedRipple: Color {
        toggled ? (toggledRipple ?? ripple ?? colors.primaryActive) : (ripple ?? colors.layer1Active)
    }

    private var pressScale: CGFloat {
        guard bounce && pressed else { return 1 }
        return 1 - min(0.1, 5 / max(width, 1))
    }

    var body: some View {
        Button(action: action) {
            label()
                .background(
                    Group {
                        if showBackground {
                            GeometryReader { proxy in
                                let clampedRadius = min(effectiveRadius, min(proxy.size.width, proxy.size.height) / 2)
                                ZStack {
                                    RoundedRectangle(cornerRadius: clampedRadius, style: .continuous)
                                        .fill(resolvedBackground)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: clampedRadius, style: .continuous)
                                                .strokeBorder(borderColor, lineWidth: borderWidth)
                                        )
                                        .animation(Motion.animation(Motion.fast, still: still), value: pressed)
                                    if rippleEnabled {
                                        Ripple(
                                            color: resolvedRipple,
                                            cornerRadius: clampedRadius,
                                            triggerPoint: pressLocation,
                                            triggerSerial: pressSerial,
                                            pressed: pressed
                                        )
                                    }
                                }
                                .onAppear { width = proxy.size.width }
                                .onChange(of: proxy.size.width) { _, w in width = w }
                            }
                        }
                    }
                )
        }
        .buttonStyle(RipplePressStyle(pressed: $pressed))
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .updating($gestureDown) { _, state, _ in state = true }
                .onChanged { value in
                    if pressLocation == nil {
                        pressLocation = value.startLocation
                        pressSerial += 1
                    }
                }
                .onEnded { _ in
                    pressLocation = nil
                }
        )
        .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still)) { content in
            content.scaleEffect(pressScale)
        }
        .opacity(isEnabled ? 1 : 0.38)
        .onHover { hovered = $0 }
        .onChange(of: pressed) { _, down in
            if !down { pressLocation = nil }
        }
        .onChange(of: gestureDown) { _, down in
            if !down {
                pressLocation = nil
                pressed = false
            }
        }
        .animation(Motion.animation(Motion.fast, still: still), value: hovered)
        .animation(Motion.animation(Motion.fast, still: still), value: toggled)
    }
}

private struct RipplePressStyle: ButtonStyle {
    @Binding var pressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .onChange(of: configuration.isPressed) { _, down in
                pressed = down
            }
    }
}
