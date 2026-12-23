// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Window-level host rendering active `ShapeBurst`s from `ui.bursts` (`contract.md` §6).
struct BurstHost: View {
    @Environment(UiState.self) private var ui

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(ui.bursts) { burst in
                ShapeBurst(kind: burst.kind) {
                    ui.burstEnded(burst.id)
                }
                .position(burst.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}
