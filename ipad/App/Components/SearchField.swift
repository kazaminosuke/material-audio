// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 pill search bar (`qml/components/SearchField.qml`, `contract.md` §6).
struct SearchField: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    @Binding var text: String
    let placeholder: String
    @Binding var editing: Bool
    let accepted: () -> Void

    @FocusState private var focused: Bool
    @State private var width: CGFloat = 260

    init(
        text: Binding<String>,
        placeholder: String = tr("Search"),
        editing: Binding<Bool>,
        accepted: @escaping () -> Void = {}
    ) {
        self._text = text
        self.placeholder = placeholder
        self._editing = editing
        self.accepted = accepted
    }

    var body: some View {
        let active = focused || editing
        HStack(spacing: 0) {
            Symbol("search", size: 20, color: colors.onSurfaceVariant)
                .padding(.leading, 12)

            ZStack(alignment: .leading) {
                if text.isEmpty {
                    StyledText(placeholder, size: Appearance.fontSize.small, color: colors.onSurfaceVariant, lines: 1)
                        .allowsHitTesting(false)
                }
                TextField("", text: $text)
                    .styledFont(size: Appearance.fontSize.small)
                    .foregroundStyle(colors.onSurface)
                    .tint(colors.primary)
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit(accepted)
                    .accessibilityLabel(placeholder)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 10)
            .padding(.trailing, 12)

            if !text.isEmpty && width >= 100 {
                IconButton("close", label: tr("Clear"), size: 32, iconSize: 18) {
                    text = ""
                    focused = true
                }
                .padding(.trailing, 4)
            }
        }
        .frame(height: 40)
        .background(
            Capsule(style: .circular)
                .fill(active ? colors.surfaceContainerHighest.opacity(0.5) : colors.surfaceContainerHigh)
                .overlay(
                    Capsule(style: .circular)
                        .strokeBorder(colors.primary, lineWidth: active ? 2 : 0)
                )
        )
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { width = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, w in width = w }
            }
        )
        .contentShape(Capsule(style: .circular))
        .onTapGesture {
            if !focused { focused = true }
        }
        .onChange(of: focused) { _, isFocused in
            if editing != isFocused { editing = isFocused }
        }
        .onChange(of: editing) { _, wantEdit in
            if focused != wantEdit { focused = wantEdit }
        }
        .animation(Motion.animation(Motion.fast, still: still), value: active)
    }
}
