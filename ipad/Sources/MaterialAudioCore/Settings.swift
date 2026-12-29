// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

public enum ThemeMode: String, Codable, Sendable, CaseIterable { case system, light, dark }
public enum VisualizerShape: String, Codable, Sendable, CaseIterable { case bars, wave }
public enum AudioQuality: String, Codable, Sendable, CaseIterable {
    case auto, aac, low
    /// as swiftify_core_youtube_play takes it
    public var code: UInt32 { switch self { case .auto: 0; case .aac: 1; case .low: 2 } }
}
public enum ShuffleMode: String, Codable, Sendable, CaseIterable { case random, favourites, spread }
public enum AutoplayMode: String, Codable, Sendable, CaseIterable { case radio, library }
public enum ReplayGainMode: String, Codable, Sendable, CaseIterable { case auto, album, track }
public enum SleepTimerFade: String, Codable, Sendable, CaseIterable { case none, finalSeconds, entire }
public enum LyricsReading: String, Codable, Sendable, CaseIterable { case off, furigana, romaji }
public enum LyricsTimingMode: String, Codable, Sendable, CaseIterable { case off, visible, always }
public enum LyricsTimingScope: String, Codable, Sendable, CaseIterable { case untimedOnly, includeLineTiming }
public enum LyricsTimingPlace: String, Codable, Sendable, CaseIterable { case automatic, device, pc }
public enum PlayerBarControlsSide: String, Codable, Sendable, CaseIterable { case left, right }

/// What the person has chosen, under the names the PC app gives the same
/// choices (src/app/Settings.h). A change is saved at once; a value that is
/// missing or makes no sense is read as the default.
@MainActor
@Observable
public final class Settings {
    /// High-accuracy word/line-synced sources first, plain/auxiliary sources last,
    /// in the same order the PC asks them. All 16 core alternative providers are enabled
    /// by default; optional web scrapers sit at the tail and remain off by default.
    public static let usualLyricsProviders = [
        "lyricsplus", "amll", "betterlyrics", "portato", "paxsenix", "petitlyrics", "qqmusic", "netease",
        "kugou", "lrclib", "lrcred", "binilyrics", "unison", "vocadb", "mytyping", "followlyrics",
    ]
    public static let lyricsProviders = usualLyricsProviders + [
        "genius", "utaten", "utanet", "jlyric",
    ]
    private static let lyricsSourcesVersion = 4


    // MARK: Appearance
    /// "" follows the iPad; otherwise "en" or "ja".
    public var language: String = "" { didSet { keep("language", language) } }
    public var themeMode: ThemeMode = .system { didSet { keep("themeMode", themeMode) } }
    /// A family of the PC's Themes.cpp.
    public var themeSource: String = "spotify" { didSet { keep("themeSource", themeSource) } }
    public var reduceMotion: Bool = false { didSet { keep("reduceMotion", reduceMotion) } }
    public var performanceMode: Bool = false { didSet { keep("performanceMode", performanceMode) } }
    public var noShapes: Bool = false { didSet { keep("noShapes", noShapes) } }
    public var sidebarWidth: Int = 232 {
        didSet { keep("sidebarWidth", sidebarWidth, in: 0 ... 270) { sidebarWidth = $0 } }
    }
    public var pinnedPlaylistsExpanded: Bool = false { didSet { keep("pinnedPlaylistsExpanded", pinnedPlaylistsExpanded) } }
    public var allPlaylistsExpanded: Bool = false { didSet { keep("allPlaylistsExpanded", allPlaylistsExpanded) } }

    // MARK: The player's screen
    public var visualizersEnabled: Bool = true { didSet { keep("visualizersEnabled", visualizersEnabled) } }
    public var playerBarVisualizer: Bool = true { didSet { keep("playerBarVisualizer", playerBarVisualizer) } }
    public var trackListVisualizer: Bool = true { didSet { keep("trackListVisualizer", trackListVisualizer) } }
    public var immersiveVisualizer: Bool = true { didSet { keep("immersiveVisualizer", immersiveVisualizer) } }
    public var circularVisualizer: Bool = false { didSet { keep("circularVisualizer", circularVisualizer) } }
    public var continuousVisualizer: Bool = false { didSet { keep("continuousVisualizer", continuousVisualizer) } }
    public var visualizerShape: VisualizerShape = .bars { didSet { keep("visualizerShape", visualizerShape) } }
    public var visualizerSensitivity: Double = 1 {
        didSet { keep("visualizerSensitivity", visualizerSensitivity, in: 0.6 ... 1.8) { visualizerSensitivity = $0 } }
    }
    public var roundArtwork: Bool = false { didSet { keep("roundArtwork", roundArtwork) } }
    /// The PC starts with this on.
    public var waveform: Bool = false { didSet { keep("waveform", waveform) } }
    public var tempoAnalysis: Bool = true { didSet { keep("tempoAnalysis", tempoAnalysis) } }
    public var livingBackdrop: Bool = true { didSet { keep("livingBackdrop", livingBackdrop) } }
    public var backdropBlur: Double = 16 {
        didSet { keep("backdropBlur", backdropBlur, in: 0 ... 60) { backdropBlur = $0 } }
    }
    public var backdropReactivity: Double = 0.3 {
        didSet { keep("backdropReactivity", backdropReactivity, in: 0 ... 3) { backdropReactivity = $0 } }
    }
    /// "artwork", "lyrics", "queue", "sleep" or "audio".
    public var immersivePlayerPanel: String = "lyrics" { didSet { keep("immersivePlayerPanel", immersivePlayerPanel) } }
    public var playerBarControlsSide: PlayerBarControlsSide = .left { didSet { keep("playerBarControlsSide", playerBarControlsSide) } }

    // MARK: Playback and sound
    public var volume: Double = 1 {
        didSet { keep("volume", volume, in: 0 ... 1) { volume = $0 } }
    }
    public var youtubeAudioQuality: AudioQuality = .auto { didSet { keep("youtubeAudioQuality", youtubeAudioQuality) } }
    /// The PC starts with this off; the iPad app always kept the queue going.
    public var youtubeAutoplay: Bool = true { didSet { keep("youtubeAutoplay", youtubeAutoplay) } }
    public var youtubeAutoplayMode: AutoplayMode = .radio { didSet { keep("youtubeAutoplayMode", youtubeAutoplayMode) } }
    public var shuffleMode: ShuffleMode = .random { didSet { keep("shuffleMode", shuffleMode) } }
    public var resumeLongSongs: Bool = true { didSet { keep("resumeLongSongs", resumeLongSongs) } }
    public var skipSilence: Bool = false { didSet { keep("skipSilence", skipSilence) } }
    public var crossfadeEnabled: Bool = false { didSet { keep("crossfadeEnabled", crossfadeEnabled) } }
    public var crossfadeDurationSeconds: Int = 5 {
        didSet { keep("crossfadeDurationSeconds", crossfadeDurationSeconds, in: 1 ... 12) { crossfadeDurationSeconds = $0 } }
    }
    public var crossfadeWithinAlbums: Bool = false { didSet { keep("crossfadeWithinAlbums", crossfadeWithinAlbums) } }
    public var automix: Bool = false { didSet { keep("automix", automix) } }
    public var normalizeVolume: Bool = false { didSet { keep("normalizeVolume", normalizeVolume) } }
    public var replayGainMode: ReplayGainMode = .auto { didSet { keep("replayGainMode", replayGainMode) } }
    public var replayGainPreampDb: Double = 0 {
        didSet { keep("replayGainPreampDb", replayGainPreampDb, in: -15 ... 15) { replayGainPreampDb = $0 } }
    }
    public var replayGainUntaggedDb: Double = 0 {
        didSet { keep("replayGainUntaggedDb", replayGainUntaggedDb, in: -15 ... 15) { replayGainUntaggedDb = $0 } }
    }
    public var songCacheMegabytes: Int = 1000 {
        didSet { keep("songCacheMegabytes", songCacheMegabytes, in: 500 ... 2000) { songCacheMegabytes = $0 } }
    }
    // MARK: Songs kept offline
    public var offlineFormat: OfflineFormat = .opusBest { didSet { keep("offlineFormat", offlineFormat) } }
    /// Podcast episodes are kept in the smallest whatever the format is.
    public var offlinePodcastsSmall: Bool = false { didSet { keep("offlinePodcastsSmall", offlinePodcastsSmall) } }
    /// Songs heard again and again are kept without being asked for.
    public var offlineSmart: Bool = true { didSet { keep("offlineSmart", offlineSmart) } }
    public var offlineSmartLiked: Bool = false { didSet { keep("offlineSmartLiked", offlineSmartLiked) } }
    /// How much those may take.
    public var offlineSmartMegabytes: Int = 1000 {
        didSet {
            keep("offlineSmartMegabytes", offlineSmartMegabytes,
                 in: Offline.minimumSmartMegabytes ... Offline.maximumSmartMegabytes) { offlineSmartMegabytes = $0 }
        }
    }
    /// The PC starts with this off: an iPad may be on a mobile connection.
    public var offlineWifiOnly: Bool = true { didSet { keep("offlineWifiOnly", offlineWifiOnly) } }

    public var sleepTimerFade: SleepTimerFade = .finalSeconds { didSet { keep("sleepTimerFade", sleepTimerFade) } }
    public var debuggingEnabled: Bool = false { didSet { keep("debuggingEnabled", debuggingEnabled) } }

    // MARK: Lyrics
    public var wordLyrics: Bool = true { didSet { keep("wordLyrics", wordLyrics) } }
    /// An instrumental passage of the lyrics as three dots that fill, not a ♪.
    public var lyricsRestDots: Bool = false { didSet { keep("lyricsRestDots", lyricsRestDots) } }
    public var smoothLyrics: Bool = true { didSet { keep("smoothLyrics", smoothLyrics) } }
    public var lyricsTextScale: Double = 1 {
        didSet { keep("lyricsTextScale", lyricsTextScale, in: 0.7 ... 2) { lyricsTextScale = $0 } }
    }
    public var lyricsGlobalOffsetMs: Int = 0 {
        didSet { keep("lyricsGlobalOffsetMs", lyricsGlobalOffsetMs, in: -2000 ... 2000) { lyricsGlobalOffsetMs = $0 } }
    }
    public var lyricsReading: LyricsReading = .off { didSet { keep("lyricsReading", lyricsReading) } }
    public var lyricsTranslation: Bool = false { didSet { keep("lyricsTranslation", lyricsTranslation) } }
    /// "" follows the app/iPad language; otherwise one of LyricsTools.languages codes.
    public var lyricsTranslationLanguage: String = "" { didSet { keep("lyricsTranslationLanguage", lyricsTranslationLanguage) } }
    /// The PC starts with this off; the iPad app always looked further.
    public var externalLyricsEnabled: Bool = true { didSet { keep("externalLyricsEnabled", externalLyricsEnabled) } }
    public var externalLyricsForFiles: Bool = false { didSet { keep("externalLyricsForFiles", externalLyricsForFiles) } }
    public var externalLyricsOrder: [String] = Settings.lyricsProviders { didSet { keep("externalLyricsOrder", externalLyricsOrder) } }
    public var externalLyricsEnabledProviders: [String] = Settings.usualLyricsProviders { didSet { keep("externalLyricsEnabledProviders", externalLyricsEnabledProviders) } }
    public var lyricsLookahead: Int = 1 {
        didSet { keep("lyricsLookahead", lyricsLookahead, in: 0 ... 3) { lyricsLookahead = $0 } }
    }
    /// When songs are timed without being asked.
    public var lyricsTimingMode: LyricsTimingMode = .off { didSet { keep("lyricsTimingMode", lyricsTimingMode) } }
    /// Which lyrics that is done to.
    public var lyricsTimingScope: LyricsTimingScope = .untimedOnly { didSet { keep("lyricsTimingScope", lyricsTimingScope) } }
    /// What does the timing: this iPad or the paired PC.
    public var lyricsTimingPlace: LyricsTimingPlace = .automatic { didSet { keep("lyricsTimingPlace", lyricsTimingPlace) } }
    /// Whether this iPad's MMS model may correct lyrics in Latin letters. As on
    /// the PC it is never chosen without being asked for.
    public var latinTimingModel: Bool = false { didSet { keep("latinTimingModel", latinTimingModel) } }

    // MARK: Privacy
    public var saveSearchHistory: Bool = true { didSet { keep("saveSearchHistory", saveSearchHistory) } }
    public var youtubeHistory: Bool = true { didSet { keep("youtubeHistory", youtubeHistory) } }
    /// What plays goes to the person's Last.fm account, once there is one.
    public var lastFmScrobbling: Bool = true { didSet { keep("lastFmScrobbling", lastFmScrobbling) } }
    public var trackListening: Bool = true { didSet { keep("trackListening", trackListening) } }
    /// Seconds since 1970; 0 when history is kept, -1 until it is resumed.
    public var historyPausedUntil: Double = 0 { didSet { keep("historyPausedUntil", historyPausedUntil) } }
    public var artistInfo: Bool = false { didSet { keep("artistInfo", artistInfo) } }
    public var artistInfoAsked: Bool = false { didSet { keep("artistInfoAsked", artistInfoAsked) } }
    public var artistLogos: Bool = true { didSet { keep("artistLogos", artistLogos) } }
    public var fanartTvApiKey: String = "" {
        didSet {
            let cleaned = String(fanartTvApiKey.trimmingCharacters(in: .whitespacesAndNewlines).prefix(256))
            if cleaned != fanartTvApiKey {
                fanartTvApiKey = cleaned
                return
            }
            keep("fanartTvApiKey", fanartTvApiKey)
        }
    }

    @ObservationIgnored private var stored: [String: Any]
    @ObservationIgnored private let url: URL
    @ObservationIgnored private var loading = true

    public init(directory: URL) {
        url = directory.appendingPathComponent("settings.json")
        let existed = FileManager.default.fileExists(atPath: url.path)
        stored = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        adoptOldNames()
        let migratedSources = adoptNewLyricsSources()
        for choice in Self.choices { choice.read(self) }
        externalLyricsOrder = Self.completed(externalLyricsOrder)
        externalLyricsEnabledProviders = Self.sanitizedProviders(externalLyricsEnabledProviders)
        if existed && migratedSources { persistStored() }
        loading = false
    }

    /// Every provider once, unknown names dropped and new ones at the end.
    static func completed(_ order: [String]) -> [String] {
        var seen = Set<String>()
        return (order + lyricsProviders).filter { lyricsProviders.contains($0) && seen.insert($0).inserted }
    }

    /// Known providers once, preserving order and dropping unknown IDs.
    static func sanitizedProviders(_ providers: [String]) -> [String] {
        var seen = Set<String>()
        return providers.filter { lyricsProviders.contains($0) && seen.insert($0).inserted }
    }

    public var anyVisualizerEnabled: Bool {
        visualizersEnabled && (playerBarVisualizer || trackListVisualizer || immersiveVisualizer)
    }

    public var activeExternalLyricsProviders: [String] {
        externalLyricsOrder.filter { externalLyricsEnabledProviders.contains($0) }
    }

    public func isExternalLyricsProviderEnabled(_ id: String) -> Bool {
        externalLyricsEnabledProviders.contains(id)
    }

    public func setExternalLyricsProvider(_ id: String, enabled: Bool) {
        externalLyricsEnabledProviders = Self.lyricsProviders.filter {
            $0 == id ? enabled : externalLyricsEnabledProviders.contains($0)
        }
    }

    public func moveExternalLyricsProvider(_ id: String, by direction: Int) {
        var order = externalLyricsOrder
        guard let from = order.firstIndex(of: id), order.indices.contains(from + direction) else { return }
        order.swapAt(from, from + direction)
        externalLyricsOrder = order
    }

    public func resetExternalLyricsProviders() {
        externalLyricsOrder = Self.lyricsProviders
        externalLyricsEnabledProviders = Self.usualLyricsProviders
    }

    // MARK: Storage

    /// One of the properties above, under its own name. A number out of its
    /// range is put back into it by the property itself.
    private struct Choice {
        let read: (Settings) -> Void
        let copy: (Settings, Settings) -> Void
        /// not chosen in the settings: a state that a reset leaves alone
        let isState: Bool
    }

    private static func choice<Value>(_ name: String, _ path: ReferenceWritableKeyPath<Settings, Value>,
                                      isState: Bool = false) -> Choice {
        Choice(
            read: { settings in
                if let value: Value = settings.read(name) { settings[keyPath: path] = value }
            },
            copy: { $0[keyPath: path] = $1[keyPath: path] },
            isState: isState
        )
    }

    private static let choices: [Choice] = [
        choice("language", \.language),
        choice("themeMode", \.themeMode),
        choice("themeSource", \.themeSource),
        choice("reduceMotion", \.reduceMotion),
        choice("performanceMode", \.performanceMode),
        choice("noShapes", \.noShapes),
        choice("sidebarWidth", \.sidebarWidth),
        choice("pinnedPlaylistsExpanded", \.pinnedPlaylistsExpanded),
        choice("allPlaylistsExpanded", \.allPlaylistsExpanded),
        choice("visualizersEnabled", \.visualizersEnabled),
        choice("playerBarVisualizer", \.playerBarVisualizer),
        choice("trackListVisualizer", \.trackListVisualizer),
        choice("immersiveVisualizer", \.immersiveVisualizer),
        choice("circularVisualizer", \.circularVisualizer),
        choice("continuousVisualizer", \.continuousVisualizer),
        choice("visualizerShape", \.visualizerShape),
        choice("visualizerSensitivity", \.visualizerSensitivity),
        choice("roundArtwork", \.roundArtwork),
        choice("waveform", \.waveform),
        choice("tempoAnalysis", \.tempoAnalysis),
        choice("livingBackdrop", \.livingBackdrop),
        choice("backdropBlur", \.backdropBlur),
        choice("backdropReactivity", \.backdropReactivity),
        choice("immersivePlayerPanel", \.immersivePlayerPanel),
        choice("playerBarControlsSide", \.playerBarControlsSide),
        choice("volume", \.volume),
        choice("youtubeAudioQuality", \.youtubeAudioQuality),
        choice("youtubeAutoplay", \.youtubeAutoplay),
        choice("youtubeAutoplayMode", \.youtubeAutoplayMode),
        choice("shuffleMode", \.shuffleMode),
        choice("resumeLongSongs", \.resumeLongSongs),
        choice("skipSilence", \.skipSilence),
        choice("crossfadeEnabled", \.crossfadeEnabled),
        choice("crossfadeDurationSeconds", \.crossfadeDurationSeconds),
        choice("crossfadeWithinAlbums", \.crossfadeWithinAlbums),
        choice("automix", \.automix),
        choice("normalizeVolume", \.normalizeVolume),
        choice("replayGainMode", \.replayGainMode),
        choice("replayGainPreampDb", \.replayGainPreampDb),
        choice("replayGainUntaggedDb", \.replayGainUntaggedDb),
        choice("songCacheMegabytes", \.songCacheMegabytes),
        choice("offlineFormat", \.offlineFormat),
        choice("offlinePodcastsSmall", \.offlinePodcastsSmall),
        choice("offlineSmart", \.offlineSmart),
        choice("offlineSmartLiked", \.offlineSmartLiked),
        choice("offlineSmartMegabytes", \.offlineSmartMegabytes),
        choice("offlineWifiOnly", \.offlineWifiOnly),
        choice("sleepTimerFade", \.sleepTimerFade),
        choice("debuggingEnabled", \.debuggingEnabled),
        choice("wordLyrics", \.wordLyrics),
        choice("lyricsRestDots", \.lyricsRestDots),
        choice("smoothLyrics", \.smoothLyrics),
        choice("lyricsTextScale", \.lyricsTextScale),
        choice("lyricsGlobalOffsetMs", \.lyricsGlobalOffsetMs),
        choice("lyricsReading", \.lyricsReading),
        choice("lyricsTranslation", \.lyricsTranslation),
        choice("lyricsTranslationLanguage", \.lyricsTranslationLanguage),
        choice("externalLyricsEnabled", \.externalLyricsEnabled),
        choice("externalLyricsForFiles", \.externalLyricsForFiles),
        choice("externalLyricsOrder", \.externalLyricsOrder),
        choice("externalLyricsEnabledProviders", \.externalLyricsEnabledProviders),
        choice("lyricsLookahead", \.lyricsLookahead),
        choice("lyricsTimingMode", \.lyricsTimingMode),
        choice("lyricsTimingScope", \.lyricsTimingScope),
        choice("lyricsTimingPlace", \.lyricsTimingPlace),
        choice("latinTimingModel", \.latinTimingModel),
        choice("saveSearchHistory", \.saveSearchHistory),
        choice("youtubeHistory", \.youtubeHistory),
        choice("trackListening", \.trackListening),
        choice("lastFmScrobbling", \.lastFmScrobbling),
        choice("historyPausedUntil", \.historyPausedUntil, isState: true),
        choice("artistInfo", \.artistInfo),
        choice("artistInfoAsked", \.artistInfoAsked, isState: true),
        choice("artistLogos", \.artistLogos),
        choice("fanartTvApiKey", \.fanartTvApiKey),
    ]

    /// Everything as in a new app. What is no choice of its own, such as the
    /// sign-in, the pairing, the library and the history, is kept elsewhere.
    public func reset() {
        let usual = Settings(directory: url.deletingLastPathComponent().appendingPathComponent("usual-settings", isDirectory: true))
        for choice in Self.choices where !choice.isState { choice.copy(self, usual) }
    }

    private func read<Value>(_ name: String) -> Value? {
        if let type = Value.self as? any RawRepresentable<String>.Type {
            return (stored[name] as? String).flatMap { type.init(rawValue: $0) } as? Value
        }
        if Value.self == Int.self { return (stored[name] as? NSNumber)?.intValue as? Value }
        if Value.self == Double.self { return (stored[name] as? NSNumber)?.doubleValue as? Value }
        if Value.self == Bool.self { return (stored[name] as? NSNumber)?.boolValue as? Value }
        return stored[name] as? Value
    }

    private func clamped<Value: Comparable>(_ value: Value, to range: ClosedRange<Value>) -> Value {
        min(max(value, range.lowerBound), range.upperBound)
    }

    private func persistStored() {
        guard JSONSerialization.isValidJSONObject(stored),
              let data = try? JSONSerialization.data(withJSONObject: stored, options: [.sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private func keep<Value>(_ name: String, _ value: Value) {
        guard !loading else { return }
        stored[name] = (value as? any RawRepresentable<String>)?.rawValue ?? value
        if name == "externalLyricsOrder" || name == "externalLyricsEnabledProviders" {
            stored["externalLyricsSources"] = Self.lyricsSourcesVersion
        }
        persistStored()
    }

    /// A value out of range is put back into it, which comes here once more.
    private func keep<Value: Comparable>(_ name: String, _ value: Value, in range: ClosedRange<Value>,
                                         correct: (Value) -> Void) {
        if range.contains(value) { keep(name, value) } else { correct(clamped(value, to: range)) }
    }

    /// Migrates saved default provider lists from earlier releases to the current
    /// all-enabled priority order once, while preserving custom order and opt-outs.
    private func adoptNewLyricsSources() -> Bool {
        let currentVersion = (stored["externalLyricsSources"] as? NSNumber)?.intValue ?? 0
        guard currentVersion < Self.lyricsSourcesVersion else { return false }
        let hasOrder = stored["externalLyricsOrder"] is [String]
        let hasEnabled = stored["externalLyricsEnabledProviders"] is [String]
        guard hasOrder || hasEnabled else { return false }

        if currentVersion < 3 {
            let v1 = ["petitlyrics", "lyricsplus", "lrclib", "netease", "qqmusic", "kugou"]
            let v2 = ["lyricsplus", "amll", "petitlyrics", "kugou", "netease", "lrclib", "qqmusic", "vocadb"]
            let now = Self.usualLyricsProviders

            if var order = stored["externalLyricsOrder"] as? [String],
               (order.count >= v1.count && Array(order.prefix(v1.count)) == v1)
                || (order.count >= v2.count && Array(order.prefix(v2.count)) == v2) {
                order.removeAll { now.contains($0) }
                stored["externalLyricsOrder"] = now + order
            }
            if var enabled = stored["externalLyricsEnabledProviders"] as? [String],
               v1.allSatisfy({ enabled.contains($0) }) || v2.allSatisfy({ enabled.contains($0) }) {
                for id in now where !enabled.contains(id) {
                    enabled.append(id)
                }
                stored["externalLyricsEnabledProviders"] = enabled
            }
        }
        stored["externalLyricsSources"] = Self.lyricsSourcesVersion
        return true
    }

    /// The names of the app before it followed the PC's.
    private func adoptOldNames() {
        if stored["themeMode"] == nil, let old = stored["appearance"] { stored["themeMode"] = old }
        if stored["youtubeAutoplay"] == nil, let old = stored["autoplay"] { stored["youtubeAutoplay"] = old }
        if stored["externalLyricsEnabled"] == nil, let old = stored["externalLyrics"] { stored["externalLyricsEnabled"] = old }
        if stored["externalLyricsForFiles"] == nil, let old = stored["searchLocalLyrics"] { stored["externalLyricsForFiles"] = old }
        if stored["youtubeAudioQuality"] == nil, let old = stored["quality"] as? NSNumber {
            stored["youtubeAudioQuality"] = AudioQuality.allCases.first { $0.code == old.uint32Value }?.rawValue
        }
        if stored["wordLyrics"] == nil, let old = stored["lyricsMode"] as? String { stored["wordLyrics"] = old == "words" }
        if stored["lyricsTimingMode"] == nil, (stored["automaticPCTiming"] as? NSNumber)?.boolValue == true {
            stored["lyricsTimingMode"] = LyricsTimingMode.always.rawValue
        }
    }
}
