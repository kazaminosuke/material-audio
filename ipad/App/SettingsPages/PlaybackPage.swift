// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// How one song leads to the next, and queue behaviour
/// (qml/settings/PlaybackPage.qml).
struct PlaybackPage: View {
    @Environment(AppModel.self) private var app

    private let autoplayModes: [AutoplayMode] = [.radio, .library]
    private let shuffleModes: [ShuffleMode] = [.random, .favourites, .spread]

    static func autoplayModeNote(_ mode: AutoplayMode) -> String {
        switch mode {
        case .radio:
            return tr("Follows related tracks from YouTube Music radio based on what you are playing.")
        case .library:
            return tr("Shuffles suggestions from your library, play history, and YouTube Music picks.")
        }
    }

    static func shuffleNote(_ mode: ShuffleMode) -> String {
        switch mode {
        case .favourites:
            return tr("Songs you have played often, and lately, tend to come sooner. Every song still comes.")
        case .spread:
            return tr("Each artist's songs are spread across the queue instead of coming together.")
        case .random:
            return tr("Every order is as likely as any other.")
        }
    }

    var body: some View {
        let settings = app.settings
        SettingsPage {
            ContentSection(title: tr("Between Songs"), symbol: "animation") {
                ConfigSwitch(
                    text: tr("Crossfade between songs"),
                    rowKey: "crossfadeEnabled",
                    checked: settings.crossfadeEnabled
                ) { checked in
                    settings.crossfadeEnabled = checked
                }

                ConfigSlider(
                    text: tr("Crossfade duration"),
                    available: settings.crossfadeEnabled,
                    rowKey: "crossfadeDuration",
                    value: Double(settings.crossfadeDurationSeconds),
                    from: 1,
                    to: 12,
                    stepSize: 1,
                    valueText: String(settings.crossfadeDurationSeconds) + tr(" s")
                ) { value in
                    settings.crossfadeDurationSeconds = Int(value.rounded())
                }

                ConfigSwitch(
                    text: tr("Automix"),
                    note: tr("When two songs are close in tempo, the next one comes in on the beat, as fast as the one before, and then eases into its own tempo."),
                    available: settings.crossfadeEnabled,
                    rowKey: "automixSwitch",
                    checked: settings.automix
                ) { checked in
                    settings.automix = checked
                }

                ConfigSwitch(
                    text: tr("Crossfade songs of the same album"),
                    available: settings.crossfadeEnabled,
                    rowKey: "crossfadeWithinAlbums",
                    checked: settings.crossfadeWithinAlbums
                ) { checked in
                    settings.crossfadeWithinAlbums = checked
                }

                ConfigSwitch(
                    text: tr("Skip silence"),
                    note: tr("Silences over two seconds, before, inside and after a song, are cut to half a second at either side. Albums and playlists can choose otherwise in their playback profile."),
                    rowKey: "skipSilenceSwitch",
                    checked: settings.skipSilence
                ) { checked in
                    settings.skipSilence = checked
                }
            }

            ContentSection(title: tr("Queue"), symbol: "queue_music") {
                ConfigSwitch(
                    text: tr("Keep the queue playing"),
                    note: tr("Add YouTube Music suggestions after your songs. Paused during repeat and sleep timers."),
                    rowKey: "youtubeAutoplaySwitch",
                    checked: settings.youtubeAutoplay
                ) { checked in
                    settings.youtubeAutoplay = checked
                }

                ConfigSelection(
                    text: tr("Autoplay mode"),
                    note: Self.autoplayModeNote(settings.youtubeAutoplayMode),
                    available: settings.youtubeAutoplay,
                    rowKey: "youtubeAutoplayModeSelection",
                    currentIndex: autoplayModes.firstIndex(of: settings.youtubeAutoplayMode) ?? 0,
                    segments: [
                        Segment(text: tr("Related Radio")),
                        Segment(text: tr("Library & Picks")),
                    ]
                ) { index in
                    if autoplayModes.indices.contains(index) {
                        settings.youtubeAutoplayMode = autoplayModes[index]
                    }
                }

                ConfigSelection(
                    text: tr("Shuffle order"),
                    note: Self.shuffleNote(settings.shuffleMode),
                    rowKey: "shuffleModeSelection",
                    currentIndex: shuffleModes.firstIndex(of: settings.shuffleMode) ?? 0,
                    segments: [
                        Segment(text: tr("Random")),
                        Segment(text: tr("Favourites First")),
                        Segment(text: tr("Spread Artists")),
                    ]
                ) { index in
                    if shuffleModes.indices.contains(index) {
                        settings.shuffleMode = shuffleModes[index]
                    }
                }

                ConfigSwitch(
                    text: tr("Continue long songs where you left off"),
                    note: tr("Songs of 15 minutes or more, such as mixes and live sets, start again where they were left. Previous starts one over."),
                    rowKey: "resumeLongSongsSwitch",
                    checked: settings.resumeLongSongs
                ) { checked in
                    settings.resumeLongSongs = checked
                }
            }
        }
    }
}
