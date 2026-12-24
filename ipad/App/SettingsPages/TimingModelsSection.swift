// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Lyrics timing placement, the on-device models, the way to the paired PC,
/// last inference diagnostics, and preparation queue
/// (qml/settings/TimingModelsSection.qml).
struct TimingModelsSection: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors

    var available: Bool = true

    private let places: [LyricsTimingPlace] = [.automatic, .device, .pc]

    init(available: Bool = true) {
        self.available = available
    }

    private var placeIndex: Int {
        places.firstIndex(of: app.settings.lyricsTimingPlace) ?? 0
    }

    private var placeNote: String {
        if !app.lyricsTools.placeProblem.isEmpty {
            return app.lyricsTools.placeProblem
        }
        switch app.settings.lyricsTimingPlace {
        case .automatic:
            return tr("Uses this iPad’s model when installed for Japanese lyrics, and the paired PC otherwise. Never downloads a model on its own.")
        case .device:
            return tr("Runs the on-device model on this iPad without sending audio anywhere.")
        case .pc:
            return tr("Sends only the song and lyrics over your network to the paired PC.")
        }
    }

    private var lastBackendNote: String {
        guard let run = app.lyricsTools.timingBackend else { return "" }
        let mode: String
        switch run.mode {
        case "ahead": mode = tr("Lookahead")
        case "current": mode = tr("Current song")
        default: mode = tr("Manual")
        }
        let whereRun = run.place == .pc ? tr("Paired PC") : tr("On this iPad")
        return Format.joined([mode, run.model, run.backend.isEmpty ? whereRun : "\(whereRun) (\(run.backend))"], " · ")
    }

    var body: some View {
        ContentSection(
            title: tr("Lyrics Timing"),
            symbol: "timer",
            available: available
        ) {
            ConfigSelection(
                text: tr("Where lyrics are timed"),
                note: placeNote,
                keywords: "\(tr("Automatic")) \(tr("On this iPad")) \(tr("Paired PC"))",
                rowKey: "timingPlace",
                currentIndex: placeIndex,
                segments: [
                    Segment(text: tr("Automatic")),
                    Segment(text: tr("On this iPad")),
                    Segment(text: tr("Paired PC")),
                ]
            ) { index in
                if places.indices.contains(index) {
                    app.settings.lyricsTimingPlace = places[index]
                }
            }

            ModelRow(
                model: app.timingModel,
                about: app.timingModel.about.isEmpty
                    ? tr("Compact model for Japanese phonemes. Runs on the CPU.")
                    : app.timingModel.about,
                rowKey: "modelTimingJapanese"
            )

            SettingRow(
                text: tr("Paired PC"),
                note: app.pc.paired ? app.pc.name : tr("Pair this iPad with the PC first."),
                interactive: true,
                rowKey: "pairedPCTiming",
                action: { ui.settingsPage = "pclink" },
                control: { Symbol("chevron_right", size: 24, color: colors.onSurfaceVariant) }
            )

            SettingRow(
                text: tr("Last completed timing inference"),
                note: lastBackendNote,
                available: app.lyricsTools.timingBackend != nil,
                rowKey: "lastTimingBackend"
            )

            LyricsPreparationStatus()
        }
        .task {
            await app.pc.refresh()
        }
    }
}
