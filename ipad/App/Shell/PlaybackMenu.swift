// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// What can be done with playback that has no button of its own in the player
/// bar, behind the top bar's overflow button (qml/shell/PlaybackMenu.qml).
enum PlaybackMenu {
    @MainActor
    static func entries(app: AppModel, ui: UiState) -> [MenuEntry] {
        let player = app.player
        let historyPause = app.historyPause
        return [
            .item(MenuItem(
                text: tr("Open Immersive Player"),
                symbol: "open_in_full",
                enabled: player.hasSong,
                action: { ui.immersiveOpen = true }
            )),
            .item(MenuItem(
                text: tr("Lyrics"),
                symbol: "lyrics",
                action: { ui.toggleSidePanel("lyrics", settings: app.settings) }
            )),
            .item(MenuItem(
                text: tr("Queue"),
                symbol: "queue_music",
                action: { ui.toggleSidePanel("queue", settings: app.settings) }
            )),
            .item(MenuItem(
                text: tr("Equalizer and Tempo"),
                symbol: "tune",
                action: { ui.openPanel("sound", settings: app.settings) }
            )),
            .item(MenuItem(
                text: player.sleepTimer.running ? tr("Sleep Timer Running…") : tr("Sleep Timer…"),
                symbol: "bedtime",
                action: { ui.openPanel("sleep", settings: app.settings) }
            )),
            .separator,
            .item(MenuItem(
                text: tr("Skip Back 10 Seconds"),
                symbol: "replay_10",
                enabled: player.hasSong,
                action: { player.seekBy(ms: -10_000) }
            )),
            .item(MenuItem(
                text: tr("Skip Forward 10 Seconds"),
                symbol: "forward_10",
                enabled: player.hasSong,
                action: { player.seekBy(ms: 10_000) }
            )),
            .item(MenuItem(
                text: player.loopActive
                    ? tr("Clear A-B Repeat")
                    : (player.loopStartMs >= 0 ? tr("Set A-B Repeat End") : tr("Set A-B Repeat Start")),
                symbol: player.loopActive ? "repeat_on" : "laps",
                enabled: player.hasSong && player.durationMs > 0,
                action: { player.markLoopPoint() }
            )),
            .separator,
            .item(MenuItem(
                text: historyPause.paused ? tr("Resume History") : tr("Pause History for an Hour"),
                symbol: historyPause.paused ? "history" : "history_toggle_off",
                action: {
                    if historyPause.paused {
                        historyPause.resume()
                    } else {
                        historyPause.pauseFor(minutes: 60)
                    }
                }
            )),
            .item(MenuItem(
                text: tr("Settings…"),
                symbol: "settings",
                action: { ui.openSettings() }
            )),
        ]
    }
}
