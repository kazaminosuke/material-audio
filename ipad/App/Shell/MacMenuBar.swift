// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Hardware keyboard menu bar commands for iPadOS (qml/shell/MacMenuBar.qml).
struct MacMenuBar: Commands {
    let app: AppModel
    let ui: UiState
    let onFind: () -> Void
    let onCatalogueSearch: () -> Void

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(tr("About Material Audio")) {
                ui.openSettings("about")
            }
        }

        CommandGroup(replacing: .appSettings) {
            Button(tr("Settings…")) {
                ui.openSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(replacing: .newItem) {
            Button(tr("New Playlist…")) {
                ui.beginCreatePlaylist(signedIn: app.library.signedIn)
            }
            .keyboardShortcut("n", modifiers: .command)
        }

        CommandMenu(tr("Edit")) {
            Button(tr("Find")) {
                onFind()
            }
            .keyboardShortcut("f", modifiers: .command)
        }

        CommandMenu(tr("View")) {
            Button(tr("Home")) { ui.show(.home) }
                .keyboardShortcut("1", modifiers: .command)
            Button(tr("Search")) { ui.show(.search) }
                .keyboardShortcut("2", modifiers: .command)
            Button(tr("Library Songs")) { ui.show(.savedSongs) }
                .keyboardShortcut("3", modifiers: .command)
            Button(tr("Playlists")) { ui.show(.playlists) }
                .keyboardShortcut("4", modifiers: .command)
            Button(tr("Local Files")) { ui.show(.localFiles) }
                .keyboardShortcut("5", modifiers: .command)
            Button(tr("Stats")) { ui.show(.stats) }
                .keyboardShortcut("6", modifiers: .command)

            Divider()

            Button(tr("Back")) { ui.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!ui.canGoBack)

            Divider()

            Button(tr("Lyrics")) {
                ui.toggleSidePanel("lyrics", settings: app.settings)
            }
            .keyboardShortcut("l", modifiers: [.command, .option])
            .disabled(!app.player.hasSong)

            Button(tr("Queue")) {
                ui.toggleSidePanel("queue", settings: app.settings)
            }
            .keyboardShortcut("q", modifiers: [.command, .option])

            Button(tr("Search Catalogue")) {
                onCatalogueSearch()
            }
            .keyboardShortcut("k", modifiers: .command)

            Divider()

            Button(ui.immersiveOpen ? tr("Close Immersive Player") : tr("Immersive Player")) {
                ui.immersiveOpen.toggle()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(!app.player.hasSong && !ui.immersiveOpen)
        }

        CommandMenu(tr("Controls")) {
            Button(app.player.playing ? tr("Pause") : tr("Play")) {
                app.player.togglePlayback()
            }
            .disabled(!app.player.hasSong)

            Button(tr("Next")) { app.player.skipForward() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(!app.player.canSkipForward)

            Button(tr("Previous")) { app.player.skipBackward() }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(!app.player.canSkipBackward)

            Divider()

            Button(tr("Forward 10 Seconds")) { app.player.seekBy(ms: 10_000) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(!app.player.hasSong)

            Button(tr("Back 10 Seconds")) { app.player.seekBy(ms: -10_000) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(!app.player.hasSong)

            Divider()

            Button(tr("Volume Up")) { app.player.adjustVolume(0.05) }
                .keyboardShortcut(.upArrow, modifiers: .command)

            Button(tr("Volume Down")) { app.player.adjustVolume(-0.05) }
                .keyboardShortcut(.downArrow, modifiers: .command)

            Button(app.player.volume <= 0.01 ? tr("Unmute") : tr("Mute")) {
                app.player.toggleMute()
            }
            .keyboardShortcut("m", modifiers: [.command, .option])

            Divider()

            Button(tr("Shuffle")) { app.player.toggleShuffle() }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(!app.player.hasSong)

            Button(repeatLabel) { app.player.cycleRepeatMode() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(!app.player.hasSong)
        }
    }

    private var repeatLabel: String {
        switch app.player.repeatMode {
        case .one: tr("Repeat: Song")
        case .all: tr("Repeat: Queue")
        case .off: tr("Repeat: Off")
        }
    }
}
