// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The small print under a group of settings (qml/settings/NoteText.qml).
struct NoteText: View {
    @Environment(\.scheme) private var colors

    let text: String
    var available: Bool = true

    init(_ text: String, available: Bool = true) {
        self.text = text
        self.available = available
    }

    var body: some View {
        if available && !text.isEmpty {
            StyledText(
                text,
                size: Appearance.fontSize.smaller,
                color: colors.onSurfaceVariant,
                lines: nil
            )
            .lineSpacing(Appearance.fontSize.smaller * (1.15 - 1))
            .padding(.leading, 16)
            .padding(.trailing, 16)
            .padding(.top, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
