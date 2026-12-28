// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Top-bar button sitting on a Material shape with hover drift and click effects
/// (`qml/components/ToolbarButton.qml`, `contract.md` §6).
struct ToolbarButton: View {
    enum Effect {
        case pop
        case nudgeLeft
        case nudgeRight
        case spin
    }

    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still
    @Environment(\.isEnabled) private var isEnabled

    let symbol: String
    let label: String
    let shape: String
    let shapeAngle: Double
    let effect: Effect
    let size: CGFloat
    let iconSize: CGFloat
    let toggled: Bool
    let turnsOnHover: Bool
    let shapeColor: Color?
    let shapeHoverColor: Color?
    let shapePressedColor: Color?
    let action: () -> Void

    @State private var hovered = false
    @State private var pressed = false
    @State private var tapDrifting = false
    @State private var tapDriftTask: Task<Void, Never>?
    @State private var effectTask: Task<Void, Never>?
    @State private var shiftX: CGFloat = 0
    @State private var spinDegrees: Double = 0
    @State private var popScale: CGFloat = 1
    @State private var drift = DriftClock(speed: 40, period: 360)

    init(
        _ symbol: String,
        label: String,
        shape: String = "cookie9",
        shapeAngle: Double = 0,
        effect: Effect = .pop,
        size: CGFloat = 46,
        iconSize: CGFloat = 26,
        toggled: Bool = false,
        turnsOnHover: Bool = true,
        shapeColor: Color? = nil,
        shapeHoverColor: Color? = nil,
        shapePressedColor: Color? = nil,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.label = label
        self.shape = shape
        self.shapeAngle = shapeAngle
        self.effect = effect
        self.size = size
        self.iconSize = iconSize
        self.toggled = toggled
        self.turnsOnHover = turnsOnHover
        self.shapeColor = shapeColor
        self.shapeHoverColor = shapeHoverColor
        self.shapePressedColor = shapePressedColor
        self.action = action
    }

    private var backingColor: Color {
        let rest = shapeColor ?? colors.surfaceContainerHigh
        let hover = shapeHoverColor ?? colors.secondaryContainer
        let down = shapePressedColor ?? colors.secondaryContainerActive
        if pressed { return down }
        if hovered && isEnabled { return hover }
        return rest
    }

    var body: some View {
        let engaged = (hovered || pressed) && isEnabled
        let driftActive = turnsOnHover && (hovered || pressed || tapDrifting) && isEnabled && !still.noShapes
        let drifting = driftActive && !still.reduceMotion && !still.performance
        Button {
            TouchTracker.shared.press {
                triggerEffect()
                action()
            }
        } label: {
            ZStack {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !drifting && !drift.isMoving)) { timeline in
                    let delta = drift.step(at: timeline.date, active: driftActive, reduceMotion: still.reduceMotion)
                    let resolvedShape = still.noShapes ? "circle" : shape
                    MaterialShape(resolvedShape, angle: still.noShapes ? 0 : shapeAngle + delta)
                        .fill(backingColor)
                        .frame(width: size, height: size)
                        .animation(Motion.animation(Motion.fast, still: still), value: backingColor)
                        .animation(Motion.animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.140), still: still)) { view in
                            view.opacity(isEnabled ? 1 : 0.38)
                        }
                        .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still)) { view in
                            view.scaleEffect(engaged ? 1 : 0.9)
                        }
                }

                Symbol(
                    symbol,
                    size: iconSize,
                    fill: toggled ? 1 : 0,
                    color: toggled ? colors.primary : colors.onSurfaceVariant
                )
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(ToolbarPressStyle(pressed: $pressed))
        .scaleEffect(pressed ? 0.86 : (hovered && isEnabled ? 1.08 : 1))
        .scaleEffect(popScale)
        .rotationEffect(.degrees(spinDegrees))
        .offset(x: shiftX)
        .opacity(isEnabled ? 1 : 0.38)
        .onHover { hovered = $0 }
        .onDisappear {
            pressed = false
            tapDrifting = false
            tapDriftTask?.cancel()
            tapDriftTask = nil
            effectTask?.cancel()
            effectTask = nil
        }
        .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: pressed)
        .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: hovered)
        .accessibilityLabel(label)
        .help(label)
    }

    private func triggerEffect() {
        guard !still.performance else { return }
        if turnsOnHover && effect != .spin && !still.reduceMotion && !still.noShapes {
            tapDriftTask?.cancel()
            tapDrifting = true
            tapDriftTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(320))
                if !Task.isCancelled { tapDrifting = false }
            }
        }
        switch effect {
        case .nudgeLeft, .nudgeRight:
            let delta: CGFloat = effect == .nudgeLeft ? -6 : 6
            effectTask?.cancel()
            withAnimation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.090)) {
                shiftX = delta
            }
            effectTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled else { return }
                withAnimation(Motion.outBack(0.420, overshoot: 2.4)) {
                    shiftX = 0
                }
            }
        case .spin:
            withAnimation(Motion.outBack(0.520, overshoot: 1.6)) {
                spinDegrees += 180
            }
        case .pop:
            effectTask?.cancel()
            withAnimation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.100)) {
                popScale = 1.22
            }
            effectTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                withAnimation(Motion.outBack(0.420, overshoot: 2.6)) {
                    popScale = 1
                }
            }
        }
    }
}

private struct ToolbarPressStyle: ButtonStyle {
    @Binding var pressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Circle())
            .onChange(of: configuration.isPressed) { _, down in pressed = down }
    }
}
