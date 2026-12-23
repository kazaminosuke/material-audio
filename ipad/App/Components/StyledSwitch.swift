// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 switch (`qml/components/StyledSwitch.qml`, `contract.md` §6):
/// 52 x 32 pill, thumb grows from 16 to 24 when on and squeezes to 28 while held.
struct StyledSwitch: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still
    @Environment(\.isEnabled) private var isEnabled

    let isOn: Bool
    let label: String
    let toggled: (Bool) -> Void

    @State private var pressed = false

    init(isOn: Bool, label: String, toggled: @escaping (Bool) -> Void) {
        self.isOn = isOn
        self.label = label
        self.toggled = toggled
    }

    private var thumbSize: CGFloat {
        if pressed { return 28 }
        return isOn ? 24 : 16
    }

    private var thumbX: CGFloat {
        isOn ? 52 - thumbSize - (32 - thumbSize) / 2 : (32 - thumbSize) / 2
    }

    var body: some View {
        Button {
            toggled(!isOn)
        } label: {
            ZStack(alignment: .leading) {
                Capsule(style: .circular)
                    .fill(isOn ? colors.primary : colors.surfaceContainerHighest)
                    .overlay(
                        Capsule(style: .circular)
                            .strokeBorder(colors.outline, lineWidth: isOn ? 0 : 2)
                    )
                    .animation(Motion.animation(Motion.fast, still: still), value: isOn)

                Circle()
                    .fill(isOn ? colors.onPrimary : colors.outline)
                    .frame(width: thumbSize, height: thumbSize)
                    .animation(Motion.animation(Motion.fast, still: still), value: isOn)
                    .animation(Motion.animation(Motion.fast, still: still), value: thumbSize)
                    .offset(x: thumbX)
                    .animation(Motion.animation(Motion.small, still: still), value: thumbX)
            }
            .frame(width: 52, height: 32)
        }
        .buttonStyle(SwitchPressStyle(pressed: $pressed))
        .opacity(isEnabled ? 1 : 0.38)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? tr("On") : tr("Off"))
        .accessibilityAddTraits(.isButton)
    }
}

private struct SwitchPressStyle: ButtonStyle {
    @Binding var pressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Capsule(style: .circular))
            .onChange(of: configuration.isPressed) { _, down in pressed = down }
    }
}
