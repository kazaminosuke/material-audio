// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Says that the paired PC is asked for its sign-in and what to do there, and
/// takes the request back. Nothing while none is under way.
struct PCApprovalWait: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors

    var body: some View {
        if app.pc.receiving {
            HStack(spacing: 12) {
                StyledText(
                    app.pc.awaitingApproval
                        ? tr("Choose “Allow” in Material Audio on your PC. It waits a minute and a half.")
                        : tr("Connecting to the PC…"),
                    size: Appearance.fontSize.smaller,
                    color: colors.primary,
                    lines: nil
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                TextButton(tr("Cancel"), variant: .text) {
                    app.pc.cancelSignIn()
                }
            }
        }
    }
}
