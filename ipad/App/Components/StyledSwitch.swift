// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 switch (`qml/components/StyledSwitch.qml`, `contract.md` §6):
/// 52 x 32 pill, thumb grows from 16 to 24 when on and squeezes to 28 while held.
/// A finger that slides along it takes the thumb with it.
struct StyledSwitch: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still
    @Environment(\.isEnabled) private var isEnabled

    let isOn: Bool
    let label: String
    let toggled: (Bool) -> Void

    @State private var pressed = false
    /// how far along the thumb is while a finger has it, 0 off and 1 on
    @State private var held: CGFloat?
    @State private var grip: CGFloat = 0

    init(isOn: Bool, label: String, toggled: @escaping (Bool) -> Void) {
        self.isOn = isOn
        self.label = label
        self.toggled = toggled
    }

    private var thumbSize: CGFloat {
        if pressed { return 28 }
        return shownOn ? 24 : 16
    }

    private var thumbX: CGFloat {
        let off = (32 - thumbSize) / 2
        return off + 20 * (held ?? (isOn ? 1 : 0))
    }
    /// What it would be if it were let go now.
    private var shownOn: Bool { held.map { $0 >= 0.5 } ?? isOn }

    private func along(_ x: CGFloat) -> CGFloat { min(1, max(0, (x + grip - 16) / 20)) }

    private func touched(_ event: TouchPadEvent) {
        switch event {
        case let .pressed(down, _):
            pressed = down
        case .tapped:
            toggled(!isOn)
        case let .began(point):
            let middle: CGFloat = isOn ? 36 : 16
            grip = abs(point.x - middle) <= 16 ? middle - point.x : 0
            held = along(point.x)
        case let .moved(point):
            held = along(point.x)
        case let .ended(point):
            let on = along(point.x) >= 0.5
            held = nil
            if on != isOn { toggled(on) }
        case .cancelled:
            held = nil
        }
    }

    var body: some View {
        Button {
            toggled(!isOn)
        } label: {
            ZStack(alignment: .leading) {
                Capsule(style: .circular)
                    .fill(shownOn ? colors.primary : colors.surfaceContainerHighest)
                    .overlay(
                        Capsule(style: .circular)
                            .strokeBorder(colors.outline, lineWidth: shownOn ? 0 : 2)
                    )
                    .animation(Motion.animation(Motion.fast, still: still), value: shownOn)

                Circle()
                    .fill(shownOn ? colors.onPrimary : colors.outline)
                    .frame(width: thumbSize, height: thumbSize)
                    .animation(Motion.animation(Motion.fast, still: still), value: shownOn)
                    .animation(Motion.animation(Motion.fast, still: still), value: thumbSize)
                    .offset(x: thumbX)
                    .animation(Motion.animation(held == nil ? Motion.small : .linear(duration: 0.04), still: still), value: thumbX)
            }
            .frame(width: 52, height: 32)
        }
        .buttonStyle(PlainPressStyle(pressed: $pressed))
        .overlay {
            TouchPad(onEvent: touched)
                .padding(.vertical, -6)
        }
        .opacity(isEnabled ? 1 : 0.38)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? tr("On") : tr("Off"))
        .accessibilityAddTraits(.isButton)
    }
}
