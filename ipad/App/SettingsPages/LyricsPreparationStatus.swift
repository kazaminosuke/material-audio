// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Shared diagnostics for the lyrics and AI settings. Playback never prompts
/// (qml/settings/LyricsPreparationStatus.qml).
struct LyricsPreparationStatus: View {
    @Environment(AppModel.self) private var app

    private var statuses: [LyricsTools.PreparationStatus] {
        app.lyricsTools.preparationStatus
    }

    private var noteText: String {
        statuses.enumerated().map { index, entry in
            let name = index == 0
                ? tr("Now: %1", entry.track.title)
                : tr("Next %1: %2", index, entry.track.title)
            return "\(name)  ·  \(Self.describe(entry.state))"
        }.joined(separator: "\n")
    }

    var body: some View {
        SettingRow(
            text: tr("Automatic timing status"),
            note: noteText,
            available: app.lyricsTools.available && !statuses.isEmpty,
            rowKey: "lyricsPreparationStatus"
        )
    }

    static func describe(_ state: String) -> String {
        switch state {
        case "waiting": return tr("Waiting")
        case "hidden": return tr("Waiting for lyrics to be visible")
        case "paused": return tr("Waiting for playback")
        case "foreground": return tr("Waiting for another lyrics task")
        case "busy": return tr("Waiting for more memory or less load")
        case "resourceLimit": return tr("Skipped: not enough resources to confirm timing")
        case "lyrics": return tr("Fetching lyrics…")
        case "audio": return tr("Fetching audio…")
        case "inference": return tr("Aligning with AI…")
        case "ready": return tr("Ready for playback")
        case "applied": return tr("Applied automatically for playback")
        case "lookupRetry": return tr("Lyrics unavailable, retrying shortly")
        case "audioRetry": return tr("Audio unavailable, retrying shortly")
        case "aiRetry": return tr("AI interrupted, retrying shortly")
        case "missing": return tr("Skipped: no lyrics found")
        case "line": return tr("Skipped: lines already have timing")
        case "word": return tr("Skipped: words already have timing")
        case "saved": return tr("Skipped: saved lyrics take priority")
        case "manual": return tr("Skipped: manual changes take priority")
        case "offline": return tr("Skipped: online sources are off")
        case "duration": return tr("Skipped: unknown or unsupported duration")
        case "version": return tr("Skipped: lyrics are from another recording")
        case "size": return tr("Skipped: no usable text or lyrics too long")
        case "duet": return tr("Skipped: duet or backing vocals")
        case "model": return tr("Skipped: no suitable model installed")
        case "denied": return tr("Skipped: the PC did not allow it")
        case "weak": return tr("Skipped: low confidence")
        case "disagree": return tr("Skipped: audio timing could not be confirmed")
        case "unsupported": return tr("Skipped: lyrics do not fit the model or recording")
        case "unsafe": return tr("Skipped: timing is incomplete or out of bounds")
        case "unchanged": return tr("Skipped: no significant change")
        case "timeout": return tr("Failed: processing timed out")
        case "lookupFailed": return tr("Failed to fetch lyrics")
        case "audioFailed": return tr("Failed to read audio")
        case "gpu": return tr("Failed: no compatible GPU")
        case "gpuLoad": return tr("The GPU could not start the model. Check the driver and available graphics memory.")
        case "singingUnavailable": return tr("TIFA unavailable. Download its model again or check the runtime.")
        case "aiFailed": return tr("Failed to run the timing model")
        default: return tr("Waiting")
        }
    }
}
