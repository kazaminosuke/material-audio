// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Window-level host rendering active `ShapeBurst`s from `ui.bursts` (`contract.md` §6).
/// Always in the window, it also turns the shared spin with the music, as
/// Main.qml sets `UiState.spinning`.
struct BurstHost: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.stillness) private var still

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
        .onChange(of: app.player.playing && !still.reduceMotion && !still.performance, initial: true) { _, spinning in
            SpinClock.shared.setSpinning(spinning)
        }
    }
}
