// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// How lyrics are shown and timed, and where they are looked for
/// (qml/settings/LyricsPage.qml).
struct LyricsPage: View {
    @Environment(AppModel.self) private var app

    private enum PlainKind { case vocadb, mytyping, genius, utaten, utanet, jlyric }

    private struct ProviderMeta {
        let label: String
        let wordSync: Bool
        var plain: PlainKind? = nil
    }

    private static let providerMeta: [String: ProviderMeta] = [
        "petitlyrics": ProviderMeta(label: "PetitLyrics", wordSync: true),
        "lyricsplus": ProviderMeta(label: "LyricsPlus", wordSync: true),
        "lrclib": ProviderMeta(label: "LRCLIB", wordSync: false),
        "netease": ProviderMeta(label: "NetEase", wordSync: true),
        "qqmusic": ProviderMeta(label: "QQ Music", wordSync: false),
        "kugou": ProviderMeta(label: "Kugou", wordSync: true),
        "paxsenix": ProviderMeta(label: "PaxSenix", wordSync: true),
        "binilyrics": ProviderMeta(label: "BiniLyrics", wordSync: true),
        "lrcred": ProviderMeta(label: "lrc.red", wordSync: true),
        "betterlyrics": ProviderMeta(label: "BetterLyrics", wordSync: true),
        "portato": ProviderMeta(label: "Portato", wordSync: true),
        "unison": ProviderMeta(label: "Unison", wordSync: true),
        "followlyrics": ProviderMeta(label: "FollowLyrics", wordSync: false),
        "amll": ProviderMeta(label: "AMLL TTML Database", wordSync: true),
        "vocadb": ProviderMeta(label: "VocaDB", wordSync: false, plain: .vocadb),
        "mytyping": ProviderMeta(label: "myTyping", wordSync: false, plain: .mytyping),
        "genius": ProviderMeta(label: "Genius", wordSync: false, plain: .genius),
        "utaten": ProviderMeta(label: "UtaTen", wordSync: false, plain: .utaten),
        "utanet": ProviderMeta(label: "Uta-Net", wordSync: false, plain: .utanet),
        "jlyric": ProviderMeta(label: "J-Lyric", wordSync: false, plain: .jlyric),
    ]

    /// A source's row: its place and name, and how finely it times the words.
    static func providerRow(_ id: String, at index: Int) -> (text: String, note: String) {
        let meta = providerMeta[id] ?? ProviderMeta(label: id, wordSync: false)
        let note: String
        switch meta.plain {
        case .vocadb:
            note = tr("Words only: vocal synthesizer songs")
        case .mytyping:
            note = tr("Words only: Japanese, Vocaloid & anime songs")
        case .genius:
            note = tr("Words only: optional web source (international & Japanese songs)")
        case .utaten:
            note = tr("Words only: optional web source (Japanese songs)")
        case .utanet, .jlyric:
            note = tr("Words only: optional web source (Japanese catalog)")
        case nil:
            note = meta.wordSync ? tr("Word & line sync") : tr("Line sync")
        }
        return ("\(index + 1).  \(tr(meta.label))", note)
    }

    private let textSizes: [Double] = [0.85, 1, 1.2, 1.4]
    private let readings: [LyricsReading] = [.off, .furigana, .romaji]
    private let timingModes: [LyricsTimingMode] = [.off, .visible, .always]
    private let timingScopes: [LyricsTimingScope] = [.untimedOnly, .includeLineTiming]

    private var textSizeIndex: Int {
        let scale = app.settings.lyricsTextScale
        return textSizes.indices.min { abs(textSizes[$0] - scale) < abs(textSizes[$1] - scale) } ?? 1
    }

    private var offsetValueText: String {
        let ms = app.settings.lyricsGlobalOffsetMs
        let sign = ms > 0 ? "+" : ""
        return sign + String(format: "%.2f", Double(ms) / 1000.0) + tr(" s")
    }

    var body: some View {
        let settings = app.settings
        SettingsPage {
            ContentSection(title: tr("Display"), symbol: "lyrics") {
                ConfigSelection(
                    text: tr("Highlighting"),
                    rowKey: "lyricsDisplayMode",
                    currentIndex: settings.smoothLyrics ? 0 : 1,
                    segments: [
                        Segment(text: tr("Karaoke")),
                        Segment(text: tr("Whole line")),
                    ]
                ) { index in
                    settings.smoothLyrics = index == 0
                }

                ConfigSelection(
                    text: tr("Instrumental passages"),
                    note: tr("What stands for an intro, interlude or outro in timed lyrics."),
                    rowKey: "lyricsRestMark",
                    currentIndex: settings.lyricsRestDots ? 1 : 0,
                    segments: [
                        Segment(text: "♪"),
                        Segment(text: "•••"),
                    ]
                ) { index in
                    settings.lyricsRestDots = index == 1
                }

                ConfigSelection(
                    text: tr("Text size"),
                    rowKey: "lyricsTextSize",
                    currentIndex: textSizeIndex,
                    segments: [
                        Segment(text: tr("Small")),
                        Segment(text: tr("Normal")),
                        Segment(text: tr("Large")),
                        Segment(text: tr("Larger")),
                    ]
                ) { index in
                    if textSizes.indices.contains(index) {
                        settings.lyricsTextScale = textSizes[index]
                    }
                }

                ConfigSelection(
                    text: tr("Readings of Japanese lyrics"),
                    available: app.lyricsTools.available,
                    rowKey: "lyricsReading",
                    currentIndex: readings.firstIndex(of: settings.lyricsReading) ?? 0,
                    segments: [
                        Segment(text: tr("Off")),
                        Segment(text: tr("Furigana")),
                        Segment(text: tr("Romaji")),
                    ]
                ) { index in
                    if readings.indices.contains(index) {
                        app.lyricsTools.reading = readings[index]
                    }
                }

                ConfigSwitch(
                    text: tr("Show a translation"),
                    note: tr("Translates lyrics online when shown."),
                    rowKey: "lyricsTranslationSwitch",
                    checked: app.lyricsTools.showsTranslation
                ) { checked in
                    app.lyricsTools.showsTranslation = checked
                }

                TranslationLanguageRow(
                    available: app.lyricsTools.showsTranslation,
                    rowKey: "lyricsTranslationLanguage"
                )

                ConfigSlider(
                    text: tr("Timing for every song"),
                    note: tr("Later values make up for audio that reaches you late, such as over Bluetooth. Each song's own timing is under Lyrics Tools, beside its lyrics."),
                    rowKey: "lyricsGlobalOffset",
                    value: Double(settings.lyricsGlobalOffsetMs),
                    from: -2000,
                    to: 2000,
                    stepSize: 50,
                    valueText: offsetValueText
                ) { value in
                    settings.lyricsGlobalOffsetMs = Int(value.rounded())
                }
            }

            ContentSection(
                title: tr("Prepare lyrics"),
                symbol: "schedule",
                available: app.lyricsTools.available || settings.externalLyricsEnabled
            ) {
                ConfigSelection(
                    text: tr("Automatic timing"),
                    note: tr("An installed model reads the audio again, including from YouTube Music. Reliable results apply automatically during playback. Saved edits and word timings stay intact."),
                    available: app.lyricsTools.available,
                    rowKey: "automaticLyricsTiming",
                    currentIndex: timingModes.firstIndex(of: settings.lyricsTimingMode) ?? 0,
                    segments: [
                        Segment(text: tr("Off")),
                        Segment(text: tr("While visible")),
                        Segment(text: tr("Always")),
                    ]
                ) { index in
                    if timingModes.indices.contains(index) {
                        settings.lyricsTimingMode = timingModes[index]
                    }
                }

                ConfigSelection(
                    text: tr("Lyrics to time"),
                    available: app.lyricsTools.available && settings.lyricsTimingMode != .off,
                    rowKey: "lyricsTimingScope",
                    currentIndex: timingScopes.firstIndex(of: settings.lyricsTimingScope) ?? 0,
                    segments: [
                        Segment(text: tr("Untimed only")),
                        Segment(text: tr("Also line timings")),
                    ]
                ) { index in
                    if timingScopes.indices.contains(index) {
                        settings.lyricsTimingScope = timingScopes[index]
                    }
                }

                ConfigSlider(
                    text: tr("Songs to prepare ahead"),
                    note: tr("The current song comes first. At zero, only its lyrics are requested. External sources follow the settings below."),
                    available: settings.lyricsTimingMode != .off || settings.externalLyricsEnabled,
                    rowKey: "lyricsLookahead",
                    value: Double(settings.lyricsLookahead),
                    from: 0,
                    to: 3,
                    stepSize: 1,
                    valueText: String(settings.lyricsLookahead)
                ) { value in
                    settings.lyricsLookahead = Int(value.rounded())
                }

                LyricsPreparationStatus()
            }

            ContentSection(title: tr("Sources"), symbol: "travel_explore") {
                ConfigSwitch(
                    text: tr("Use external lyrics sources"),
                    note: tr("Sources turned on below can receive the song's title, artist, album, duration and YouTube address when YouTube Music has no lyrics that keep time with it. Material Audio asks several at a time, and checks that what they have is of the same recording."),
                    rowKey: "externalLyricsMasterSwitch",
                    checked: settings.externalLyricsEnabled
                ) { checked in
                    settings.externalLyricsEnabled = checked
                }

                ConfigSwitch(
                    text: tr("Look for lyrics timed word by word"),
                    note: tr("Also asks when YouTube Music's lyrics are timed by the line, and shows those of another source when the words are the same and timed more finely."),
                    available: settings.externalLyricsEnabled,
                    rowKey: "wordLyricsSwitch",
                    checked: settings.wordLyrics
                ) { checked in
                    settings.wordLyrics = checked
                }

                ConfigSwitch(
                    text: tr("For local files too"),
                    note: tr("Asks for lyrics of music files that have none beside them, by the title and artist in their tags."),
                    available: settings.externalLyricsEnabled,
                    rowKey: "externalLyricsForFilesSwitch",
                    checked: settings.externalLyricsForFiles
                ) { checked in
                    settings.externalLyricsForFiles = checked
                }

                ForEach(Array(settings.externalLyricsOrder.enumerated()), id: \.element) { index, providerID in
                    let meta = Self.providerMeta[providerID] ?? ProviderMeta(label: providerID, wordSync: false)
                    let row = Self.providerRow(providerID, at: index)

                    SettingRow(
                        text: row.text,
                        note: row.note,
                        available: settings.externalLyricsEnabled,
                        rowKey: "lyricsProviderRow_\(providerID)",
                        control: {
                            IconButton(
                                "arrow_upward",
                                label: tr("Move up"),
                                size: 32,
                                iconSize: 18
                            ) {
                                settings.moveExternalLyricsProvider(providerID, by: -1)
                            }
                            .disabled(index == 0)

                            IconButton(
                                "arrow_downward",
                                label: tr("Move down"),
                                size: 32,
                                iconSize: 18
                            ) {
                                settings.moveExternalLyricsProvider(providerID, by: 1)
                            }
                            .disabled(index >= settings.externalLyricsOrder.count - 1)

                            StyledSwitch(
                                isOn: settings.isExternalLyricsProviderEnabled(providerID),
                                label: meta.label
                            ) { enabled in
                                settings.setExternalLyricsProvider(providerID, enabled: enabled)
                            }
                        }
                    )
                }

                SettingRow(
                    text: tr("Reset provider order"),
                    symbol: "restart_alt",
                    available: settings.externalLyricsEnabled,
                    interactive: true,
                    rowKey: "resetProviderOrder",
                    action: {
                        settings.resetExternalLyricsProviders()
                    }
                )
            }

            NoteText(
                tr("Optional web sources (Genius, UtaTen, Uta-Net, J-Lyric) are off by default because they depend on external website layouts and fail silently if a site changes."),
                available: settings.externalLyricsEnabled
            )
        }
    }
}
