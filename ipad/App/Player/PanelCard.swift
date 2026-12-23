// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A card on one of the panels beside the music: an optional title over its
/// contents, faintly lit by whatever the panel is written in
/// (qml/player/PanelCard.qml).
struct PanelCard<Trailing: View, Content: View>: View {
    @Environment(\.scheme) private var colors

    var title: String = ""
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    init(
        title: String = "",
        @ViewBuilder trailing: @escaping () -> Trailing,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !title.isEmpty {
                HStack(spacing: 0) {
                    StyledText(
                        title,
                        size: Appearance.fontSize.small,
                        weight: .semibold,
                        color: colors.onSurface,
                        lines: 1
                    )
                    Spacer(minLength: 8)
                    HStack(spacing: 8) {
                        trailing()
                    }
                }
            }
            content()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .circular)
                .fill(colors.onSurface.opacity(0.07))
        )
    }
}

extension PanelCard where Trailing == EmptyView {
    init(
        title: String = "",
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(title: title, trailing: { EmptyView() }, content: content)
    }
}
