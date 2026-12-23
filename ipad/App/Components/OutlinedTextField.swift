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
    let compact: Bool
    let lines: ClosedRange<Int>
    /// follows the field's focus, and sets it: QML's `inputItem.forceActiveFocus()`
    let focus: Binding<Bool>?
    let accepted: () -> Void

    @FocusState private var focused: Bool

    init(
        text: Binding<String>,
        placeholder: String,
        labelRises: Bool = false,
        compact: Bool = false,
        lines: ClosedRange<Int> = 1 ... 1,
        focus: Binding<Bool>? = nil,
        accepted: @escaping () -> Void = {}
    ) {
        self._text = text
        self.placeholder = placeholder
        self.labelRises = labelRises
        self.compact = compact
        self.lines = lines
        self.focus = focus
        self.accepted = accepted
    }

    private var labelRisen: Bool {
        labelRises && (focused || !text.isEmpty)
    }

    private var minHeight: CGFloat {
        if compact && !labelRises && lines.lowerBound <= 1 {
            return 40
        }
        let lineSpacing: CGFloat = 19
        let contentHeight = CGFloat(max(1, lines.lowerBound)) * lineSpacing + 26
        return (labelRises ? 8 : 0) + max(48, contentHeight)
    }

    var body: some View {
        let verticalPad: CGFloat = compact && !labelRises ? 8 : 13
        ZStack(alignment: .topLeading) {
            if labelRises || text.isEmpty {
                StyledText(
                    placeholder,
                    size: labelRisen ? Appearance.fontSize.smallest : Appearance.fontSize.small,
                    color: (labelRisen && focused) ? colors.primary : colors.onSurfaceVariant,
                    lines: 1
                )
                .padding(.horizontal, compact ? 12 : 16)
                .offset(y: labelRisen ? 7 : (labelRises ? 17 : (compact ? 10 : 13)))
                .animation(Motion.animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.120), still: still), value: labelRisen)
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
            .padding(.horizontal, compact ? 12 : 16)
            .padding(.top, labelRises ? 25 : verticalPad)
            .padding(.bottom, labelRises ? 9 : verticalPad)
            .accessibilityLabel(placeholder)
        }
        .frame(minHeight: minHeight, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: Appearance.rounding.verySmall, style: .circular)
                .fill(Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: Appearance.rounding.verySmall, style: .circular)
                        .strokeBorder(focused ? colors.primary : colors.outline, lineWidth: focused ? 2 : 1)
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: Appearance.rounding.verySmall, style: .circular))
        .onTapGesture { focused = true }
        .onAppear {
            if focus?.wrappedValue == true { focused = true }
        }
        .onChange(of: focus?.wrappedValue ?? false) { _, wanted in
            if focus != nil && focused != wanted { focused = wanted }
        }
        .onChange(of: focused) { _, now in
            if let focus, focus.wrappedValue != now { focus.wrappedValue = now }
        }
    }
}
