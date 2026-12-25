// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// How good the sound is asked for, and how loud it comes out. What shapes it
/// (the equalizer, tempo and pitch) is in the sound panel, beside the music
/// (qml/settings/SoundPage.qml).
struct SoundPage: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors

    private let youtubeQualities: [AudioQuality] = [.auto, .aac, .low]
    private let replayGainModes: [ReplayGainMode] = [.auto, .album, .track]

    private func dbText(_ value: Double) -> String {
        (value > 0 ? "+" : "") + String(format: "%.1f", value) + tr(" dB")
    }

    var body: some View {
        let settings = app.settings
        SettingsPage {
            ContentSection(title: tr("Audio Quality"), symbol: "high_quality") {
                ConfigSelection(
                    text: tr("YouTube Music"),
                    note: tr("Highest prefers Opus 774 (Premium) when offered, AAC prefers AAC 256/128 kbps, and Data Saver picks the smallest stream. The choice applies from the next song; the format actually streamed shows in the sound panel."),
                    rowKey: "youtubeAudioQuality",
                    currentIndex: youtubeQualities.firstIndex(of: settings.youtubeAudioQuality) ?? 0,
                    segments: [
                        Segment(text: tr("Highest")),
                        Segment(text: tr("AAC")),
                        Segment(text: tr("Data Saver")),
                    ]
                ) { index in
                    if youtubeQualities.indices.contains(index) {
                        settings.youtubeAudioQuality = youtubeQualities[index]
                    }
                }

                StatusRow(
                    text: tr("Now streaming"),
                    available: app.player.hasSong,
                    rowKey: "nowStreamingFormat",
                    value: !app.player.streamFormat.isEmpty
                        ? app.player.streamFormat
                        : tr("Not a YouTube Music stream"),
                    good: !app.player.streamFormat.isEmpty
                )
            }

            ContentSection(title: tr("Loudness"), symbol: "volume_up") {
                ConfigSwitch(
                    text: tr("Normalize volume"),
                    note: tr("Plays every song about as loud as the others."),
                    rowKey: "normalizeVolume",
                    checked: settings.normalizeVolume
                ) { checked in
                    settings.normalizeVolume = checked
                }

                ConfigSelection(
                    text: tr("ReplayGain for music files"),
                    note: tr("Auto uses the album's gain while a whole album plays in order, and each track's otherwise. A pre-amp never raises a file past its peak. Changes apply from the next song."),
                    available: settings.normalizeVolume,
                    rowKey: "replayGainMode",
                    currentIndex: replayGainModes.firstIndex(of: settings.replayGainMode) ?? 0,
                    segments: [
                        Segment(text: tr("Auto")),
                        Segment(text: tr("Album")),
                        Segment(text: tr("Track")),
                    ]
                ) { index in
                    if replayGainModes.indices.contains(index) {
                        settings.replayGainMode = replayGainModes[index]
                    }
                }

                ConfigSlider(
                    text: tr("Pre-amp for tagged files"),
                    available: settings.normalizeVolume,
                    rowKey: "replayGainPreamp",
                    value: settings.replayGainPreampDb,
                    from: -15,
                    to: 15,
                    stepSize: 0.5,
                    valueText: dbText(settings.replayGainPreampDb)
                ) { value in
                    settings.replayGainPreampDb = value
                }

                ConfigSlider(
                    text: tr("Files without tags"),
                    available: settings.normalizeVolume,
                    rowKey: "replayGainUntagged",
                    value: settings.replayGainUntaggedDb,
                    from: -15,
                    to: 15,
                    stepSize: 0.5,
                    valueText: dbText(settings.replayGainUntaggedDb)
                ) { value in
                    settings.replayGainUntaggedDb = value
                }
            }

            ContentSection(title: tr("Equalizer and Effects"), symbol: "equalizer") {
                SettingRow(
                    text: tr("Open the sound panel"),
                    note: tr("The equalizer, tempo and pitch, balance and AutoEq profiles, beside the music as it plays."),
                    keywords: tr("equalizer tempo pitch balance mono crossfeed AutoEq parametric"),
                    interactive: true,
                    rowKey: "openSoundPanel",
                    action: {
                        ui.dialog = nil
                        ui.openImmersive("sound", settings: app.settings)
                    },
                    control: {
                        Symbol("chevron_right", size: 24, color: colors.onSurfaceVariant)
                    }
                )
            }
        }
    }
}
