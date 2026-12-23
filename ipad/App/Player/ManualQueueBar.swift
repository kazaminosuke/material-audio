// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Summary bar and clear action for manually queued songs
/// (qml/player/ManualQueueBar.qml).
struct ManualQueueBar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors

    init() {}

    var body: some View {
        if app.player.manualQueueCount > 0 {
            HStack(spacing: 6) {
                StyledText(
                    Format.joined(
                        [tr("Added by you"), Format.songCount(app.player.manualQueueCount)],
                        "  ·  "
                    ),
                    size: Appearance.fontSize.smaller,
                    weight: .semibold,
                    color: colors.primary,
                    lines: 1
                )
                .padding(.leading, 6)

                Spacer(minLength: 6)

                RippleButton(radius: Appearance.rounding.full) {
                    app.player.clearManualQueue()
                } label: {
                    StyledText(
                        tr("Clear"),
                        size: Appearance.fontSize.smaller,
                        weight: .semibold,
                        color: colors.primary,
                        lines: 1
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                .accessibilityLabel(tr("Clear manually added songs"))
                .help(tr("Clear manually added songs"))
            }
        }
    }
}
