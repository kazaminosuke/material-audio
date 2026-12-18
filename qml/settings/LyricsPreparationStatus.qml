/*
 * Swiftify, a spotify player for desktop
 * Copyright (C) 2026  shred0s
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

pragma ComponentBehavior: Bound
import QtQuick
import Swiftify

// Shared diagnostics for the lyrics and AI settings. Playback never prompts.
SettingRow {
    readonly property var statuses: LyricsTools.preparationStatus
    available: LyricsTools.available && statuses.length > 0
    text: qsTr("Automatic timing status")
    searchableNote: "" // Song names are display-only, never settings search terms.
    note: statuses.map((entry, index) => {
        const name = index === 0 ? qsTr("Now: %1").arg(entry.song)
                                 : qsTr("Next %1: %2").arg(index).arg(entry.song)
        return name + "  ·  " + describe(entry.state)
    }).join("\n")

    function describe(state: string): string {
        switch (state) {
            case "waiting": return qsTr("Waiting")
            case "hidden": return qsTr("Waiting for lyrics to be visible")
            case "paused": return qsTr("Waiting for playback")
            case "foreground": return qsTr("Waiting for another lyrics task")
            case "busy": return qsTr("Waiting for more memory or less load")
            case "resourceLimit": return qsTr("Skipped: not enough resources to confirm timing")
            case "lyrics": return qsTr("Fetching lyrics…")
            case "audio": return qsTr("Fetching audio…")
            case "inference": return qsTr("Aligning with AI…")
            case "ready": return qsTr("Ready for playback")
            case "applied": return qsTr("Applied automatically for playback")
            case "lookupRetry": return qsTr("Lyrics unavailable, retrying shortly")
            case "audioRetry": return qsTr("Audio unavailable, retrying shortly")
            case "aiRetry": return qsTr("AI interrupted, retrying shortly")
            case "missing": return qsTr("Skipped: no lyrics found")
            case "line": return qsTr("Skipped: lines already have timing")
            case "word": return qsTr("Skipped: words already have timing")
            case "saved": return qsTr("Skipped: saved lyrics take priority")
            case "manual": return qsTr("Skipped: manual changes take priority")
            case "offline": return qsTr("Skipped: online sources are off")
            case "duration": return qsTr("Skipped: unknown or unsupported duration")
            case "version": return qsTr("Skipped: lyrics are from another recording")
            case "size": return qsTr("Skipped: no usable text or lyrics too long")
            case "duet": return qsTr("Skipped: duet or backing vocals")
            case "model": return qsTr("Skipped: no suitable model installed")
            case "weak": return qsTr("Skipped: low confidence")
            case "disagree": return qsTr("Skipped: audio timing could not be confirmed")
            case "unsupported": return qsTr("Skipped: lyrics do not fit the model or recording")
            case "unsafe": return qsTr("Skipped: timing is incomplete or out of bounds")
            case "unchanged": return qsTr("Skipped: no significant change")
            case "timeout": return qsTr("Failed: processing timed out")
            case "lookupFailed": return qsTr("Failed to fetch lyrics")
            case "audioFailed": return qsTr("Failed to read audio")
            case "gpu": return qsTr("Failed: no compatible GPU")
            case "gpuLoad": return qsTr("The GPU could not start the model. Check the driver and available graphics memory.")
            case "singingUnavailable": return qsTr("TIFA unavailable. Download its model again or check the runtime.")
            case "aiFailed": return qsTr("Failed to run the timing model")
            default: return qsTr("Waiting")
        }
    }
}
