// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Choice selector button opening a `StyledMenu` of its options
/// (`qml/components/ChoiceButton.qml`, `contract.md` §6).
struct ChoiceButton: View {
    @Environment(\.scheme) private var colors
    @Environment(UiState.self) private var ui

    let options: [(value: String, text: String)]
    let value: String
    let chosen: (String) -> Void

    @State private var frameInRoot: CGRect = .zero

    init(options: [(value: String, text: String)], value: String, chosen: @escaping (String) -> Void) {
        self.options = options
        self.value = value
        self.chosen = chosen
    }

    private var currentText: String {
        options.first { $0.value == value }?.text ?? ""
    }

    var body: some View {
        RippleButton(
            radius: Appearance.rounding.verySmall,
            toggled: false,
            background: colors.surfaceContainerHighest,
            hoverBackground: colors.layer1Hover
        ) {
            let entries: [MenuEntry] = options.map { option in
                .item(MenuItem(
                    text: option.text,
                    checked: option.value == value,
                    action: { chosen(option.value) }
                ))
            }
            var anchor = frameInRoot
            anchor.origin.y += 4
            ui.popup(entries, at: anchor)
        } label: {
            HStack(spacing: 8) {
                StyledText(currentText, size: Appearance.fontSize.smallie, color: colors.onSurface, lines: 1)
                Spacer(minLength: 0)
                Symbol("expand_more", size: 18, color: colors.onSurfaceVariant)
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
        }
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { frameInRoot = proxy.frame(in: UiState.space) }
                    .onChange(of: proxy.frame(in: UiState.space)) { _, rect in frameInRoot = rect }
            }
        )
        .accessibilityLabel(currentText)
    }
}
