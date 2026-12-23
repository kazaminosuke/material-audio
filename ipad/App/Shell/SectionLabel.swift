// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A group's heading in the drawer: its name, and a squiggle running on to
/// whatever sits at the end of the row (qml/shell/SectionLabel.qml).
struct SectionLabel<Trailing: View>: View {
    let text: String
    var compact: Bool = false
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.scheme) private var colors: MaterialScheme

    init(_ text: String, compact: Bool = false, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.text = text
        self.compact = compact
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 0) {
            if !compact {
                StyledText(
                    text,
                    size: Appearance.fontSize.smaller,
                    weight: .semibold,
                    color: colors.onSurfaceVariant,
                    lines: 1
                )
                .padding(.leading, 16)
            }

            WavyLine(color: colors.outlineVariant)
                .frame(maxWidth: .infinity)
                .padding(.leading, compact ? 14 : 10)
                .padding(.trailing, compact ? 14 : (Trailing.self == EmptyView.self ? 12 : 6))

            if !compact && Trailing.self != EmptyView.self {
                HStack(spacing: 0) {
                    trailing()
                }
                .padding(.trailing, 4)
            }
        }
        .frame(height: compact ? 24 : 36)
    }
}

extension SectionLabel where Trailing == EmptyView {
    init(_ text: String, compact: Bool = false) {
        self.init(text, compact: compact) { EmptyView() }
    }
}
