// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// What stands beside the pages: lyrics, the queue, the sleep timer or sound
/// (qml/player/SidePanel.qml).
struct SidePanel: View {
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    @State private var shown = "lyrics"

    init() {}

    var body: some View {
        ZStack {
            switch shown {
            case "lyrics":
                LyricsPanel(suspended: ui.immersiveOpen)
                    .transition(.pageReveal(still))
            case "queue":
                QueuePanel()
                    .transition(.pageReveal(still))
            case "sleep":
                ScrollView(.vertical) {
                    SleepTimerPanel()
                        .padding(12)
                    .overscrollStretch()
                }
                .transition(.pageReveal(still))
            case "sound":
                ScrollView(.vertical) {
                    SoundPanel(immersive: false)
                        .padding(12)
                    .overscrollStretch()
                }
                .transition(.pageReveal(still))
            default:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: Appearance.rounding.large, style: .circular)
                .fill(colors.layer1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Appearance.rounding.large, style: .circular))
        .animation(still.performance ? nil : Motion.fast, value: shown)
        .onAppear {
            if !ui.sidePanel.isEmpty {
                shown = ui.sidePanel
            }
        }
        .onChange(of: ui.sidePanel) { _, next in
            if !next.isEmpty {
                shown = next
            }
        }
    }
}
