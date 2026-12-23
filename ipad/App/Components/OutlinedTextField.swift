// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 outlined text field with optional rising label and multi-line growth
/// (`qml/components/OutlinedTextField.qml`, `contract.md` §6).
struct OutlinedTextField: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    @Binding var text: String
    let placeholder: String
    let labelRises: Bool
    let lines: ClosedRange<Int>
    let accepted: () -> Void

    @FocusState private var focused: Bool

    init(
        text: Binding<String>,
        placeholder: String,
        labelRises: Bool = false,
        lines: ClosedRange<Int> = 1 ... 1,
        accepted: @escaping () -> Void = {}
    ) {
        self._text = text
        self.placeholder = placeholder
        self.labelRises = labelRises
        self.lines = lines
        self.accepted = accepted
    }

    private var labelRisen: Bool {
        labelRises && (focused || !text.isEmpty)
    }

    private var minHeight: CGFloat {
        let lineSpacing: CGFloat = 20
        let contentHeight = CGFloat(max(1, lines.lowerBound)) * lineSpacing + 26
        return (labelRises ? 8 : 0) + max(48, contentHeight)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if labelRises || text.isEmpty {
                StyledText(
                    placeholder,
                    size: labelRisen ? Appearance.fontSize.smallest : Appearance.fontSize.small,
                    color: (labelRisen && focused) ? colors.primary : colors.onSurfaceVariant,
                    lines: 1
                )
                .padding(.horizontal, 16)
                .offset(y: labelRisen ? 7 : (labelRises ? 17 : 13))
                .animation(Motion.animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.120), still: still), value: labelRisen)
                .allowsHitTesting(false)
            }

            Group {
                if lines.upperBound > 1 {
                    TextField("", text: $text, axis: .vertical)
                        .lineLimit(lines)
                } else {
                    TextField("", text: $text)
                        .lineLimit(1)
                }
            }
            .styledFont(size: Appearance.fontSize.small)
            .foregroundStyle(colors.onSurface)
            .tint(colors.primary)
            .focused($focused)
            .onSubmit(accepted)
            .padding(.horizontal, 16)
            .padding(.top, labelRises ? 25 : 13)
            .padding(.bottom, labelRises ? 9 : 13)
            .accessibilityLabel(placeholder)
        }
        .frame(minHeight: minHeight, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: Appearance.rounding.verySmall, style: .continuous)
                .fill(Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: Appearance.rounding.verySmall, style: .continuous)
                        .strokeBorder(focused ? colors.primary : colors.outline, lineWidth: focused ? 2 : 1)
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: Appearance.rounding.verySmall, style: .continuous))
        .onTapGesture { focused = true }
    }
}
