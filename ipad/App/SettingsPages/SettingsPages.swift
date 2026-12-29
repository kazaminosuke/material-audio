// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Descriptor of one page in the settings sheet (qml/settings/SettingsPages.qml).
struct SettingsPageDescriptor: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let title: String
    let shape: String
    let symbol: String
}

/// One search match across all settings pages.
struct SettingsSearchResult: Identifiable, Hashable {
    let id: String
    let page: String
    let title: String
    let symbol: String
    let place: String
    let rowKey: String
    let rank: Int
}

/// The settings themselves, one page at a time; every change applies at once
/// (qml/settings/SettingsPages.qml).
struct SettingsPages: View {
    @Environment(\.stillness) private var still

    let page: String

    @State private var arrivalOpacity: Double = 1
    @State private var arrivalOffset: CGFloat = 0

    init(page: String) {
        self.page = page
    }

    /// The pages there are, in order.
    static var allPages: [SettingsPageDescriptor] {
        [
            SettingsPageDescriptor(name: "account", title: tr("Account"), shape: "cookie12", symbol: "account_circle"),
            SettingsPageDescriptor(name: "playback", title: tr("Playback"), shape: "cookie9", symbol: "play_circle"),
            SettingsPageDescriptor(name: "sound", title: tr("Sound"), shape: "sunny", symbol: "equalizer"),
            SettingsPageDescriptor(name: "lyrics", title: tr("Lyrics"), shape: "clover4", symbol: "lyrics"),
            SettingsPageDescriptor(name: "ai", title: tr("AI"), shape: "burst", symbol: "auto_awesome"),
            SettingsPageDescriptor(name: "pclink", title: tr("PC Link"), shape: "pentagon", symbol: "devices"),
            SettingsPageDescriptor(name: "player", title: tr("Player Screen"), shape: "flower", symbol: "graphic_eq"),
            SettingsPageDescriptor(name: "appearance", title: tr("Appearance"), shape: "softBoom", symbol: "palette"),
            SettingsPageDescriptor(name: "library", title: tr("Library"), shape: "gem", symbol: "folder"),
            SettingsPageDescriptor(name: "offline", title: tr("Offline"), shape: "cookie6", symbol: "offline_pin"),
            SettingsPageDescriptor(name: "privacy", title: tr("History and Privacy"), shape: "puffy", symbol: "shield_person"),
            SettingsPageDescriptor(name: "about", title: tr("About"), shape: "heart", symbol: "info"),
        ]
    }

    static func descriptor(for name: String) -> SettingsPageDescriptor {
        let pages = allPages
        return pages.first(where: { $0.name == name }) ?? pages[0]
    }

    /// A name as it is looked up: no case, no width, katakana as hiragana.
    static func folded(_ text: String) -> String {
        let normalized = text.precomposedStringWithCompatibilityMapping.lowercased()
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(normalized.unicodeScalars.count)
        for scalar in normalized.unicodeScalars {
            if scalar.value >= 0x30A1 && scalar.value <= 0x30F6,
               let hiragana = Unicode.Scalar(scalar.value - 0x60) {
                scalars.append(hiragana)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// Every setting that has all of the query's words, with where it is.
    @MainActor
    static func find(_ query: String, app: AppModel) -> [SettingsSearchResult] {
        let words = folded(query)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }

        let pagesByName = Dictionary(uniqueKeysWithValues: allPages.map { ($0.name, $0) })
        var catalog = searchIndex(app: app)
        // the rows that lists make, where their pages have them
        if let place = catalog.firstIndex(where: { $0.rowKey == "resetProviderOrder" }) {
            catalog.insert(contentsOf: lyricsProviderEntries(app: app), at: place)
        }
        if let place = catalog.firstIndex(where: { $0.rowKey == "addYourMusic" }) {
            catalog.insert(contentsOf: localSourceEntries(app: app), at: place)
        }
        var results: [SettingsSearchResult] = []
        results.reserveCapacity(16)

        for entry in catalog where entry.available && !entry.title.isEmpty {
            guard let page = pagesByName[entry.page] else { continue }
            let haystack = folded([page.title, entry.section, entry.title, entry.note, entry.keywords].joined(separator: " "))
            guard words.allSatisfy({ haystack.contains($0) }) else { continue }
            let titleFolded = folded(entry.title)
            let rank = words.allSatisfy({ titleFolded.contains($0) }) ? 0 : 1
            let place = !entry.section.isEmpty && entry.section != page.title
                ? "\(page.title)  ›  \(entry.section)"
                : page.title
            results.append(SettingsSearchResult(
                id: "\(page.name)::\(entry.rowKey)",
                page: page.name,
                title: entry.title,
                symbol: page.symbol,
                place: place,
                rowKey: entry.rowKey,
                rank: rank
            ))
        }

        return results.sorted { lhs, rhs in
            lhs.rank < rhs.rank
        }
    }

    var body: some View {
        Group {
            switch page {
            case "account": AccountPage()
            case "playback": PlaybackPage()
            case "sound": SoundPage()
            case "lyrics": LyricsPage()
            case "ai": AiPage()
            case "pclink": PCLinkPage()
            case "player": PlayerPage()
            case "appearance": AppearancePage()
            case "library": LibraryPage()
            case "offline": OfflinePage()
            case "privacy": PrivacyPage()
            case "about": AboutPage()
            default: PlaybackPage()
            }
        }
        .environment(\.settingsPageID, page)
        .opacity(arrivalOpacity)
        .offset(y: arrivalOffset)
        .onChange(of: page) { _, _ in
            guard !still.performance else { return }
            arrivalOpacity = 0
            arrivalOffset = 16
            withAnimation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.22)) {
                arrivalOpacity = 1
            }
            withAnimation(Motion.emphasizedDecel(0.38)) {
                arrivalOffset = 0
            }
        }
    }

    private struct SearchEntry {
        let page: String
        let section: String
        let title: String
        let note: String
        let keywords: String
        let rowKey: String
        let available: Bool

        init(
            page: String,
            section: String,
            title: String,
            note: String = "",
            keywords: String = "",
            rowKey: String,
            available: Bool = true
        ) {
            self.page = page
            self.section = section
            self.title = title
            self.note = note
            self.keywords = keywords
            self.rowKey = rowKey
            self.available = available
        }
    }

    @MainActor
    private static func lyricsProviderEntries(app: AppModel) -> [SearchEntry] {
        app.settings.externalLyricsOrder.enumerated().map { index, id in
            let row = LyricsPage.providerRow(id, at: index)
            return SearchEntry(
                page: "lyrics", section: tr("Sources"),
                title: row.text,
                note: row.note,
                rowKey: "lyricsProviderRow_\(id)",
                available: app.settings.externalLyricsEnabled
            )
        }
    }

    @MainActor
    private static func localSourceEntries(app: AppModel) -> [SearchEntry] {
        app.localFiles.sources.map { source in
            SearchEntry(
                page: "library", section: tr("Local Files"),
                title: source.name,
                note: source.detail,
                rowKey: "localSource_\(source.id)"
            )
        }
    }

    @MainActor
    private static func searchIndex(app: AppModel) -> [SearchEntry] {
        let s = app.settings
        let aiAvailable = app.lyricsTools.available
        return [
            // Account
            SearchEntry(
                page: "account", section: tr("YouTube Music"),
                title: tr("Account"),
                note: tr("Connect your account for Premium playback and your YouTube Music library."),
                rowKey: "youtubeAccountStatus"
            ),
            SearchEntry(
                page: "account", section: tr("YouTube Music"),
                title: tr("Receive from PC"),
                note: tr("Pair this iPad with your PC on the same network to hand over your YouTube Music sign-in over an encrypted connection."),
                keywords: "\(tr("YouTube Music")) \(tr("Paired PC"))",
                rowKey: "receiveFromPC"
            ),
            SearchEntry(
                page: "account", section: "Last.fm", title: tr("Account"),
                keywords: "Last.fm scrobble", rowKey: "lastFmAccount", available: app.lastFm.available
            ),
            SearchEntry(
                page: "account", section: "Last.fm", title: tr("Scrobble what I play"),
                rowKey: "lastFmScrobbling", available: app.lastFm.connected
            ),
            SearchEntry(
                page: "account", section: "Last.fm", title: tr("Last.fm API account"),
                keywords: "API key shared secret", rowKey: "lastFmKeys", available: app.lastFm.available
            ),

            // Playback
            SearchEntry(
                page: "playback", section: tr("Between Songs"),
                title: tr("Crossfade between songs"),
                rowKey: "crossfadeEnabled"
            ),
            SearchEntry(
                page: "playback", section: tr("Between Songs"),
                title: tr("Crossfade duration"),
                rowKey: "crossfadeDuration",
                available: s.crossfadeEnabled
            ),
            SearchEntry(
                page: "playback", section: tr("Between Songs"),
                title: tr("Automix"),
                note: tr("When two songs are close in tempo, the next one comes in on the beat, as fast as the one before, and then eases into its own tempo."),
                rowKey: "automixSwitch",
                available: s.crossfadeEnabled
            ),
            SearchEntry(
                page: "playback", section: tr("Between Songs"),
                title: tr("Crossfade songs of the same album"),
                rowKey: "crossfadeWithinAlbums",
                available: s.crossfadeEnabled
            ),
            SearchEntry(
                page: "playback", section: tr("Between Songs"),
                title: tr("Skip silence"),
                note: tr("Silences over two seconds, before, inside and after a song, are cut to half a second at either side. Albums and playlists can choose otherwise in their playback profile."),
                rowKey: "skipSilenceSwitch"
            ),
            SearchEntry(
                page: "playback", section: tr("Queue"),
                title: tr("Keep the queue playing"),
                note: tr("Add YouTube Music suggestions after your songs. Paused during repeat and sleep timers."),
                rowKey: "youtubeAutoplaySwitch"
            ),
            SearchEntry(
                page: "playback", section: tr("Queue"),
                title: tr("Autoplay mode"),
                note: PlaybackPage.autoplayModeNote(s.youtubeAutoplayMode),
                keywords: "\(tr("Related Radio")) \(tr("Library & Picks"))",
                rowKey: "youtubeAutoplayModeSelection",
                available: s.youtubeAutoplay
            ),
            SearchEntry(
                page: "playback", section: tr("Queue"),
                title: tr("Shuffle order"),
                note: PlaybackPage.shuffleNote(s.shuffleMode),
                rowKey: "shuffleModeSelection"
            ),
            SearchEntry(
                page: "playback", section: tr("Queue"),
                title: tr("Continue long songs where you left off"),
                note: tr("Songs of 15 minutes or more, such as mixes and live sets, start again where they were left. Previous starts one over."),
                rowKey: "resumeLongSongsSwitch"
            ),

            // Sound
            SearchEntry(
                page: "sound", section: tr("Audio Quality"),
                title: tr("YouTube Music"),
                note: tr("Highest prefers Opus 774 (Premium) when offered, AAC prefers AAC 256/128 kbps, and Data Saver picks the smallest stream. The choice applies from the next song; the format actually streamed shows in the sound panel."),
                rowKey: "youtubeAudioQuality"
            ),
            SearchEntry(
                page: "sound", section: tr("Audio Quality"),
                title: tr("Now streaming"),
                rowKey: "nowStreamingFormat",
                available: app.player.hasSong
            ),
            SearchEntry(
                page: "sound", section: tr("Loudness"),
                title: tr("Normalize volume"),
                note: tr("Plays every song about as loud as the others."),
                rowKey: "normalizeVolume"
            ),
            SearchEntry(
                page: "sound", section: tr("Loudness"),
                title: tr("ReplayGain for music files"),
                note: tr("Auto uses the album's gain while a whole album plays in order, and each track's otherwise. A pre-amp never raises a file past its peak. Changes apply from the next song."),
                rowKey: "replayGainMode",
                available: s.normalizeVolume
            ),
            SearchEntry(
                page: "sound", section: tr("Loudness"),
                title: tr("Pre-amp for tagged files"),
                rowKey: "replayGainPreamp",
                available: s.normalizeVolume
            ),
            SearchEntry(
                page: "sound", section: tr("Loudness"),
                title: tr("Files without tags"),
                rowKey: "replayGainUntagged",
                available: s.normalizeVolume
            ),
            SearchEntry(
                page: "sound", section: tr("Equalizer and Effects"),
                title: tr("Open the sound panel"),
                note: tr("The equalizer, tempo and pitch, balance and AutoEq profiles, beside the music as it plays."),
                keywords: tr("equalizer tempo pitch balance mono crossfeed AutoEq parametric"),
                rowKey: "openSoundPanel"
            ),

            // Lyrics
            SearchEntry(
                page: "lyrics", section: tr("Display"),
                title: tr("Highlighting"),
                rowKey: "lyricsDisplayMode"
            ),
            SearchEntry(
                page: "lyrics", section: tr("Display"),
                title: tr("Instrumental passages"),
                note: tr("What stands for an intro, interlude or outro in timed lyrics."),
                rowKey: "lyricsRestMark"
            ),
            SearchEntry(
                page: "lyrics", section: tr("Display"),
                title: tr("Text size"),
                rowKey: "lyricsTextSize"
            ),
            SearchEntry(
                page: "lyrics", section: tr("Display"),
                title: tr("Readings of Japanese lyrics"),
                rowKey: "lyricsReading",
                available: aiAvailable
            ),
            SearchEntry(
                page: "lyrics", section: tr("Display"),
                title: tr("Show a translation"),
                note: tr("Translates lyrics online when shown."),
                rowKey: "lyricsTranslationSwitch"
            ),
            SearchEntry(
                page: "lyrics", section: tr("Display"),
                title: tr("Translate into"),
                rowKey: "lyricsTranslationLanguage",
                available: s.lyricsTranslation
            ),
            SearchEntry(
                page: "lyrics", section: tr("Display"),
                title: tr("Timing for every song"),
                note: tr("Later values make up for audio that reaches you late, such as over Bluetooth. Each song's own timing is under Lyrics Tools, beside its lyrics."),
                rowKey: "lyricsGlobalOffset"
            ),
            SearchEntry(
                page: "lyrics", section: tr("Prepare lyrics"),
                title: tr("Automatic timing"),
                note: tr("An installed model reads the audio again, including from YouTube Music. Reliable results apply automatically during playback. Saved edits and word timings stay intact."),
                rowKey: "automaticLyricsTiming",
                available: aiAvailable
            ),
            SearchEntry(
                page: "lyrics", section: tr("Prepare lyrics"),
                title: tr("Lyrics to time"),
                rowKey: "lyricsTimingScope",
                available: aiAvailable && s.lyricsTimingMode != .off
            ),
            SearchEntry(
                page: "lyrics", section: tr("Prepare lyrics"),
                title: tr("Songs to prepare ahead"),
                note: tr("The current song comes first. At zero, only its lyrics are requested. External sources follow the settings below."),
                rowKey: "lyricsLookahead",
                available: s.lyricsTimingMode != .off || s.externalLyricsEnabled
            ),
            SearchEntry(
                page: "lyrics", section: tr("Prepare lyrics"),
                title: tr("Automatic timing status"),
                rowKey: "lyricsPreparationStatus",
                available: aiAvailable && !app.lyricsTools.preparationStatus.isEmpty
            ),
            SearchEntry(
                page: "lyrics", section: tr("Sources"),
                title: tr("Use external lyrics sources"),
                note: tr("Sources turned on below can receive the song's title, artist, album, duration and YouTube address when YouTube Music has no lyrics that keep time with it. Material Audio asks several at a time, and checks that what they have is of the same recording."),
                rowKey: "externalLyricsMasterSwitch"
            ),
            SearchEntry(
                page: "lyrics", section: tr("Sources"),
                title: tr("Look for lyrics timed word by word"),
                note: tr("Also asks when YouTube Music's lyrics are timed by the line, and shows those of another source when the words are the same and timed more finely."),
                rowKey: "wordLyricsSwitch",
                available: s.externalLyricsEnabled
            ),
            SearchEntry(
                page: "lyrics", section: tr("Sources"),
                title: tr("For local files too"),
                note: tr("Asks for lyrics of music files that have none beside them, by the title and artist in their tags."),
                rowKey: "externalLyricsForFilesSwitch",
                available: s.externalLyricsEnabled
            ),
            SearchEntry(
                page: "lyrics", section: tr("Sources"),
                title: tr("Reset provider order"),
                rowKey: "resetProviderOrder",
                available: s.externalLyricsEnabled
            ),

            // AI
            SearchEntry(
                page: "ai", section: tr("Lyrics Timing"),
                title: tr("Where lyrics are timed"),
                keywords: "\(tr("Automatic")) \(tr("On this iPad")) \(tr("Paired PC"))",
                rowKey: "timingPlace",
                available: aiAvailable
            ),
            SearchEntry(
                page: "ai", section: tr("Lyrics Timing"),
                title: app.timingModel.name,
                note: app.timingModel.about,
                rowKey: "modelTimingJapanese",
                available: aiAvailable
            ),
            SearchEntry(
                page: "ai", section: tr("Lyrics Timing"),
                title: app.latinTimingModel.name,
                note: app.latinTimingModel.about,
                rowKey: "modelTimingLatin",
                available: aiAvailable
            ),
            SearchEntry(
                page: "ai", section: tr("Lyrics Timing"),
                title: tr("Paired PC"),
                rowKey: "pairedPCTiming",
                available: aiAvailable
            ),
            SearchEntry(
                page: "ai", section: tr("Lyrics Timing"),
                title: tr("Last completed timing inference"),
                rowKey: "lastTimingBackend",
                available: aiAvailable && app.lyricsTools.timingBackend != nil
            ),

            // PC Link
            SearchEntry(
                page: "pclink", section: tr("Paired PC"),
                title: tr("Paired PC"),
                keywords: "\(tr("Speaker output")) \(tr("Saved pairing"))",
                rowKey: "tabletConnectionStatus"
            ),
            SearchEntry(
                page: "pclink", section: tr("Used together"),
                title: tr("iPad speaker (experimental)"),
                note: tr("Plays your PC’s audio through this iPad."),
                keywords: tr("Speaker output"),
                rowKey: "pcSpeaker"
            ),
            SearchEntry(
                page: "pclink", section: tr("Used together"),
                title: tr("Lyrics timed by the PC"),
                note: tr("The paired PC’s models can time lyrics in any language. The PC asks before it starts. Where lyrics are timed is chosen under AI."),
                rowKey: "tabletLyricTiming"
            ),

            // Player Screen
            SearchEntry(
                page: "player", section: tr("Background"),
                title: tr("Live background"),
                note: tr("Moves with the music. Turning it off saves processor and graphics time."),
                rowKey: "livingBackdrop"
            ),
            SearchEntry(
                page: "player", section: tr("Background"),
                title: tr("Reactivity"),
                rowKey: "backdropReactivity",
                available: s.livingBackdrop
            ),
            SearchEntry(
                page: "player", section: tr("Background"),
                title: tr("Blur"),
                rowKey: "backdropBlur"
            ),
            SearchEntry(
                page: "player", section: tr("Visualizer"),
                title: tr("Show audio visualizers"),
                note: tr("Turning them off saves processor and graphics time."),
                rowKey: "visualizersEnabled"
            ),
            SearchEntry(
                page: "player", section: tr("Visualizer"),
                title: tr("Player bar visualizer"),
                rowKey: "playerBarVisualizer",
                available: s.visualizersEnabled
            ),
            SearchEntry(
                page: "player", section: tr("Visualizer"),
                title: tr("Track list visualizer"),
                rowKey: "trackListVisualizer",
                available: s.visualizersEnabled
            ),
            SearchEntry(
                page: "player", section: tr("Visualizer"),
                title: tr("Full-screen player visualizer"),
                rowKey: "immersiveVisualizerSwitch",
                available: s.visualizersEnabled
            ),
            SearchEntry(
                page: "player", section: tr("Visualizer"),
                title: tr("Style"),
                rowKey: "visualizerStyle",
                available: s.visualizersEnabled && s.immersiveVisualizer
            ),
            SearchEntry(
                page: "player", section: tr("Visualizer"),
                title: tr("Layout"),
                rowKey: "visualizerLayout",
                available: s.visualizersEnabled && s.immersiveVisualizer && !s.circularVisualizer
            ),
            SearchEntry(
                page: "player", section: tr("Visualizer"),
                title: tr("Shape"),
                rowKey: "visualizerShape",
                available: s.visualizersEnabled && s.immersiveVisualizer
            ),
            SearchEntry(
                page: "player", section: tr("Visualizer"),
                title: tr("Sensitivity"),
                rowKey: "visualizerSensitivity",
                available: s.anyVisualizerEnabled
            ),
            SearchEntry(
                page: "player", section: tr("Now Playing"),
                title: tr("Round artwork"),
                rowKey: "roundArtwork"
            ),
            SearchEntry(
                page: "player", section: tr("Now Playing"),
                title: tr("Waveform over the progress line"),
                note: tr("In the immersive player. Files show theirs at once; YouTube Music songs fill in as they play, and show whole once heard to the end."),
                rowKey: "waveformSwitch"
            ),
            SearchEntry(
                page: "player", section: tr("Now Playing"),
                title: tr("Work out the tempo (BPM)"),
                note: tr("Shown in the sound panel."),
                keywords: tr("beats per minute"),
                rowKey: "tempoSwitch"
            ),
            SearchEntry(
                page: "player", section: tr("Player Bar"),
                title: tr("Controls"),
                note: tr("Which side of the player bar holds the playback buttons."),
                keywords: "\(tr("Left")) \(tr("Right"))",
                rowKey: "playerBarControlsSide"
            ),

            // Appearance
            SearchEntry(
                page: "appearance", section: tr("Language"),
                title: tr("Interface language"),
                rowKey: "languageSelection"
            ),
            SearchEntry(
                page: "appearance", section: tr("App icon"),
                title: tr("Icon design"),
                keywords: tr("app icon launcher"),
                rowKey: "appIconSelection"
            ),
            SearchEntry(
                page: "appearance", section: tr("Colours"),
                title: tr("Light or dark"),
                rowKey: "themeMode"
            ),
            SearchEntry(
                page: "appearance", section: tr("Colours"),
                title: tr("Colour theme"),
                rowKey: "themeSource"
            ),
            SearchEntry(
                page: "appearance", section: tr("Motion"),
                title: tr("Reduce motion"),
                note: tr("Nothing moves on its own; what you touch still does."),
                rowKey: "reduceMotion"
            ),
            SearchEntry(
                page: "appearance", section: tr("Motion"),
                title: tr("Performance mode"),
                note: tr("Nothing animates at all, for the least work on the graphics."),
                rowKey: "performanceMode"
            ),
            SearchEntry(
                page: "appearance", section: tr("Motion"),
                title: tr("No shapes"),
                note: tr("Plain outlines in place of the decorative shapes."),
                rowKey: "noShapes"
            ),

            // Library
            SearchEntry(
                page: "library", section: tr("Local Files"),
                title: tr("Add your music"),
                note: tr("each songs title, artists, album and cover come from its own tags, and a .lrc file ")
                    + tr("beside a song gives its lyrics. files and folders can also be dragged in from another app"),
                rowKey: "addYourMusic"
            ),
            SearchEntry(
                page: "library", section: tr("Artist Information"),
                title: tr("Biography, logo and signature from Wikipedia"),
                note: tr("The artist's name and YouTube channel are sent to Wikidata, Wikipedia and Wikimedia Commons. What they return is kept on this iPad for up to 30 days."),
                rowKey: "artistInfoSwitch"
            ),
            SearchEntry(
                page: "library", section: tr("Artist Information"),
                title: tr("Forget artist information"),
                rowKey: "forgetArtistInfo"
            ),

            // Offline
            SearchEntry(
                page: "offline", section: tr("Audio Format"),
                title: tr("Offline audio format"),
                keywords: "itag codec bitrate download",
                rowKey: "offlineFormat"
            ),
            SearchEntry(
                page: "offline", section: tr("Audio Format"),
                title: tr("Save podcasts small"),
                note: tr("Podcast episodes are saved as low-bitrate Opus whatever the format above."),
                rowKey: "offlinePodcastsSmall"
            ),
            SearchEntry(
                page: "offline", section: tr("Audio Format"),
                title: tr("Download only over Wi-Fi"),
                note: tr("Downloads and smart saving wait while the connection is metered or cellular. A network cable counts as Wi-Fi."),
                rowKey: "offlineWifiOnly"
            ),
            SearchEntry(
                page: "offline", section: tr("Smart Saving"),
                title: tr("Save the songs you play often"),
                note: tr("Songs played more than once are saved in the background, the most played and latest first. When the space is used up, the least played make room."),
                rowKey: "offlineSmart"
            ),
            SearchEntry(
                page: "offline", section: tr("Smart Saving"),
                title: tr("Include liked songs"),
                rowKey: "offlineSmartLiked",
                available: s.offlineSmart
            ),
            SearchEntry(
                page: "offline", section: tr("Smart Saving"),
                title: tr("Space for smart saving"),
                note: tr("Songs you saved yourself do not count and are never removed for space."),
                rowKey: "offlineLimit",
                available: s.offlineSmart
            ),
            SearchEntry(
                page: "offline", section: tr("Storage"),
                title: tr("Saved by you"),
                rowKey: "offlinePinnedUsage"
            ),
            SearchEntry(
                page: "offline", section: tr("Storage"),
                title: tr("Saved automatically"),
                rowKey: "offlineSmartUsage"
            ),
            SearchEntry(
                page: "offline", section: tr("Storage"),
                title: tr("Clear smart saving"),
                rowKey: "offlineClearSmart"
            ),
            SearchEntry(
                page: "offline", section: tr("Storage"),
                title: tr("Delete all offline data"),
                rowKey: "offlineClearAll"
            ),

            // Privacy
            SearchEntry(
                page: "privacy", section: tr("Pause History"),
                title: app.historyPause.paused ? tr("History is paused") : tr("History is on"),
                note: tr("While history is paused, what you play isn't counted in your stats or added to your YouTube Music history, and searches aren't remembered."),
                rowKey: "historyPauseState"
            ),
            SearchEntry(
                page: "privacy", section: tr("What Is Remembered"),
                title: tr("Keep track of what I listen to"),
                note: tr("Songs count after 30 seconds (%1 so far) and stay on this iPad.", app.stats.historyCount),
                rowKey: "statsTrackingSwitch"
            ),
            SearchEntry(
                page: "privacy", section: tr("What Is Remembered"),
                title: tr("Add songs I play to my YouTube Music history"),
                rowKey: "youtubeHistorySwitch"
            ),
            SearchEntry(
                page: "privacy", section: tr("What Is Remembered"),
                title: tr("Remember searches"),
                note: tr("Searches you confirm, or play a result from, are kept on this iPad only. Turning this off forgets them."),
                rowKey: "rememberSearches"
            ),
            SearchEntry(
                page: "privacy", section: tr("What Is Remembered"),
                title: tr("Export History"),
                rowKey: "exportHistory"
            ),

            // About
            SearchEntry(
                page: "about", section: tr("Debugging"),
                title: tr("Debugging shortcuts"),
                note: tr("Adds a seconds dial to the sleep timer, and a song that never finishes loading."),
                rowKey: "debuggingEnabled"
            ),
            SearchEntry(
                page: "about", section: tr("Debugging"),
                title: tr("Play Loading Test"),
                note: tr("plays a song that never finishes loading, so the visualizers loading animation can be watched"),
                rowKey: "playLoadingTest",
                available: s.debuggingEnabled
            ),
            SearchEntry(
                page: "about", section: tr("Reset"),
                title: tr("Reset all settings"),
                note: tr("Your account, pairing, library, history, equalizer and edited lyrics stay."),
                rowKey: "resetSettings"
            ),
        ]
    }
}
