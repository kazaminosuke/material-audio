// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Lyrics timing placement, the on-device models' download (Japanese HuBERT v4,
/// and MMS 300M when asked for), paired PC SA01 status, last inference diagnostics, and preparation queue
/// (qml/settings/TimingModelsSection.qml).
struct TimingModelsSection: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui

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

            ModelRow(model: app.latinTimingModel, rowKey: "modelTimingLatin")

            ConfigSwitch(
                text: tr("Use %1 for lyrics in Latin letters", app.latinTimingModel.name),
                note: tr("Never chosen on its own. It only corrects lyrics that already have line times; the paired PC times the others."),
                available: app.latinTimingModel.isReady,
                rowKey: "useLatinTimingModel",
                checked: app.settings.latinTimingModel
            ) { on in
                app.settings.latinTimingModel = on
            }

            StatusRow(
                text: tr("Paired PC"),
                note: app.pc.paired
                    ? tr("The paired PC’s models can time lyrics in any language. Press Start under “Lyric timing for the iPad” on it first.")
                    : tr("Pair this iPad with the PC first."),
                rowKey: "pairedPCTiming",
                value: app.pc.paired ? app.pc.name : tr("Not paired"),
                good: app.pc.paired
            ) {
                FlowLayout(spacing: 8) {
                    TextButton(
                        app.pc.paired ? tr("Open PC speaker") : tr("Pair with PC"),
                        variant: .tonal,
                        symbol: app.pc.paired ? "speaker_group" : "qr_code_scanner"
                    ) {
                        ui.pushDialog(app.pc.paired ? .speaker : .pairPC)
                    }
                    if app.pc.paired {
                        TextButton(
                            tr("Pair again"),
                            variant: .text,
                            symbol: "qr_code_scanner"
                        ) {
                            ui.pushDialog(.pairPC)
                        }
                        TextButton(
                            tr("Stop and forget"),
                            variant: .outlined
                        ) {
                            _ = app.pc.forget()
                        }
                    }
                }
                .padding(.top, 4)
            }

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
