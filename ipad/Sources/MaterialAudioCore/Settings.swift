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
public enum ReplayGainMode: String, Codable, Sendable, CaseIterable { case auto, album, track }
public enum SleepTimerFade: String, Codable, Sendable, CaseIterable { case none, finalSeconds, entire }
public enum LyricsReading: String, Codable, Sendable, CaseIterable { case off, furigana, romaji }
public enum LyricsTimingMode: String, Codable, Sendable, CaseIterable { case off, visible, always }
public enum LyricsTimingScope: String, Codable, Sendable, CaseIterable { case untimedOnly, includeLineTiming }
public enum LyricsTimingPlace: String, Codable, Sendable, CaseIterable { case automatic, device, pc }

/// What the person has chosen, under the names the PC app gives the same
/// choices (src/app/Settings.h). A change is saved at once; a value that is
/// missing or makes no sense is read as the default.
@MainActor
@Observable
public final class Settings {
    public static let minimumLyricsPanelWidth = 256
    public static let maximumLyricsPanelWidth = 640
    /// in the order the PC asks them
    public static let lyricsProviders = [
        "lyricsplus", "amll", "petitlyrics", "kugou", "netease", "lrclib", "qqmusic", "vocadb", "paxsenix",
        "binilyrics", "lrcred", "betterlyrics", "unison", "youtube_captions", "followlyrics",
    ]
    public static let usualLyricsProviders = Array(lyricsProviders.prefix(8))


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
    public var lyricsPanelWidth: Int = 320 {
        didSet { keep("lyricsPanelWidth", lyricsPanelWidth, in: Settings.minimumLyricsPanelWidth ... Settings.maximumLyricsPanelWidth) { lyricsPanelWidth = $0 } }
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
    public var waveform: Bool = true { didSet { keep("waveform", waveform) } }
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

    // MARK: Playback and sound
    public var volume: Double = 1 {
        didSet { keep("volume", volume, in: 0 ... 1) { volume = $0 } }
    }
    public var youtubeAudioQuality: AudioQuality = .auto { didSet { keep("youtubeAudioQuality", youtubeAudioQuality) } }
    /// The PC starts with this off; the iPad app always kept the queue going.
    public var youtubeAutoplay: Bool = true { didSet { keep("youtubeAutoplay", youtubeAutoplay) } }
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
    public var sleepTimerFade: SleepTimerFade = .finalSeconds { didSet { keep("sleepTimerFade", sleepTimerFade) } }
    public var debuggingEnabled: Bool = false { didSet { keep("debuggingEnabled", debuggingEnabled) } }

    // MARK: Lyrics
    public var wordLyrics: Bool = true { didSet { keep("wordLyrics", wordLyrics) } }
    public var smoothLyrics: Bool = true { didSet { keep("smoothLyrics", smoothLyrics) } }
    public var lyricsTextScale: Double = 1 {
        didSet { keep("lyricsTextScale", lyricsTextScale, in: 0.7 ... 2) { lyricsTextScale = $0 } }
    }
    public var lyricsGlobalOffsetMs: Int = 0 {
        didSet { keep("lyricsGlobalOffsetMs", lyricsGlobalOffsetMs, in: -2000 ... 2000) { lyricsGlobalOffsetMs = $0 } }
    }
    public var lyricsReading: LyricsReading = .off { didSet { keep("lyricsReading", lyricsReading) } }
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
    public var trackListening: Bool = true { didSet { keep("trackListening", trackListening) } }
    /// Seconds since 1970; 0 when history is kept, -1 until it is resumed.
    public var historyPausedUntil: Double = 0 { didSet { keep("historyPausedUntil", historyPausedUntil) } }
    public var artistInfo: Bool = false { didSet { keep("artistInfo", artistInfo) } }
    public var artistInfoAsked: Bool = false { didSet { keep("artistInfoAsked", artistInfoAsked) } }

    @ObservationIgnored private var stored: [String: Any]
    @ObservationIgnored private let url: URL
    @ObservationIgnored private var loading = true

    public init(directory: URL) {
        url = directory.appendingPathComponent("settings.json")
        stored = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        adoptOldNames()
        language = read("language") ?? language
        themeMode = read("themeMode") ?? themeMode
        themeSource = read("themeSource") ?? themeSource
        reduceMotion = read("reduceMotion") ?? reduceMotion
        performanceMode = read("performanceMode") ?? performanceMode
        noShapes = read("noShapes") ?? noShapes
        sidebarWidth = clamped(read("sidebarWidth") ?? sidebarWidth, to: 0 ... 270)
        lyricsPanelWidth = clamped(read("lyricsPanelWidth") ?? lyricsPanelWidth, to: Settings.minimumLyricsPanelWidth ... Settings.maximumLyricsPanelWidth)
        pinnedPlaylistsExpanded = read("pinnedPlaylistsExpanded") ?? pinnedPlaylistsExpanded
        allPlaylistsExpanded = read("allPlaylistsExpanded") ?? allPlaylistsExpanded
        visualizersEnabled = read("visualizersEnabled") ?? visualizersEnabled
        playerBarVisualizer = read("playerBarVisualizer") ?? playerBarVisualizer
        trackListVisualizer = read("trackListVisualizer") ?? trackListVisualizer
        immersiveVisualizer = read("immersiveVisualizer") ?? immersiveVisualizer
        circularVisualizer = read("circularVisualizer") ?? circularVisualizer
        continuousVisualizer = read("continuousVisualizer") ?? continuousVisualizer
        visualizerShape = read("visualizerShape") ?? visualizerShape
        visualizerSensitivity = clamped(read("visualizerSensitivity") ?? visualizerSensitivity, to: 0.6 ... 1.8)
        roundArtwork = read("roundArtwork") ?? roundArtwork
        waveform = read("waveform") ?? waveform
        tempoAnalysis = read("tempoAnalysis") ?? tempoAnalysis
        livingBackdrop = read("livingBackdrop") ?? livingBackdrop
        backdropBlur = clamped(read("backdropBlur") ?? backdropBlur, to: 0 ... 60)
        backdropReactivity = clamped(read("backdropReactivity") ?? backdropReactivity, to: 0 ... 3)
        immersivePlayerPanel = read("immersivePlayerPanel") ?? immersivePlayerPanel
        volume = clamped(read("volume") ?? volume, to: 0 ... 1)
        youtubeAudioQuality = read("youtubeAudioQuality") ?? youtubeAudioQuality
        youtubeAutoplay = read("youtubeAutoplay") ?? youtubeAutoplay
        shuffleMode = read("shuffleMode") ?? shuffleMode
        resumeLongSongs = read("resumeLongSongs") ?? resumeLongSongs
        skipSilence = read("skipSilence") ?? skipSilence
        crossfadeEnabled = read("crossfadeEnabled") ?? crossfadeEnabled
        crossfadeDurationSeconds = clamped(read("crossfadeDurationSeconds") ?? crossfadeDurationSeconds, to: 1 ... 12)
        crossfadeWithinAlbums = read("crossfadeWithinAlbums") ?? crossfadeWithinAlbums
        automix = read("automix") ?? automix
        normalizeVolume = read("normalizeVolume") ?? normalizeVolume
        replayGainMode = read("replayGainMode") ?? replayGainMode
        replayGainPreampDb = clamped(read("replayGainPreampDb") ?? replayGainPreampDb, to: -15 ... 15)
        replayGainUntaggedDb = clamped(read("replayGainUntaggedDb") ?? replayGainUntaggedDb, to: -15 ... 15)
        songCacheMegabytes = clamped(read("songCacheMegabytes") ?? songCacheMegabytes, to: 500 ... 2000)
        sleepTimerFade = read("sleepTimerFade") ?? sleepTimerFade
        debuggingEnabled = read("debuggingEnabled") ?? debuggingEnabled
        wordLyrics = read("wordLyrics") ?? wordLyrics
        smoothLyrics = read("smoothLyrics") ?? smoothLyrics
        lyricsTextScale = clamped(read("lyricsTextScale") ?? lyricsTextScale, to: 0.7 ... 2)
        lyricsGlobalOffsetMs = clamped(read("lyricsGlobalOffsetMs") ?? lyricsGlobalOffsetMs, to: -2000 ... 2000)
        lyricsReading = read("lyricsReading") ?? lyricsReading
        externalLyricsEnabled = read("externalLyricsEnabled") ?? externalLyricsEnabled
        externalLyricsForFiles = read("externalLyricsForFiles") ?? externalLyricsForFiles
        externalLyricsOrder = read("externalLyricsOrder") ?? externalLyricsOrder
        externalLyricsEnabledProviders = read("externalLyricsEnabledProviders") ?? externalLyricsEnabledProviders
        lyricsLookahead = clamped(read("lyricsLookahead") ?? lyricsLookahead, to: 0 ... 3)
        lyricsTimingMode = read("lyricsTimingMode") ?? lyricsTimingMode
        lyricsTimingScope = read("lyricsTimingScope") ?? lyricsTimingScope
        lyricsTimingPlace = read("lyricsTimingPlace") ?? lyricsTimingPlace
        latinTimingModel = read("latinTimingModel") ?? latinTimingModel
        saveSearchHistory = read("saveSearchHistory") ?? saveSearchHistory
        youtubeHistory = read("youtubeHistory") ?? youtubeHistory
        trackListening = read("trackListening") ?? trackListening
        historyPausedUntil = read("historyPausedUntil") ?? historyPausedUntil
        artistInfo = read("artistInfo") ?? artistInfo
        artistInfoAsked = read("artistInfoAsked") ?? artistInfoAsked
        externalLyricsOrder = Self.completed(externalLyricsOrder)
        loading = false
    }

    /// Every provider once, unknown names dropped and new ones at the end.
    static func completed(_ order: [String]) -> [String] {
        var seen = Set<String>()
        return (order + lyricsProviders).filter { lyricsProviders.contains($0) && seen.insert($0).inserted }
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

    private func keep<Value>(_ name: String, _ value: Value) {
        guard !loading else { return }
        stored[name] = (value as? any RawRepresentable<String>)?.rawValue ?? value
        guard JSONSerialization.isValidJSONObject(stored),
              let data = try? JSONSerialization.data(withJSONObject: stored, options: [.sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// A value out of range is put back into it, which comes here once more.
    private func keep<Value: Comparable>(_ name: String, _ value: Value, in range: ClosedRange<Value>,
                                         correct: (Value) -> Void) {
        if range.contains(value) { keep(name, value) } else { correct(clamped(value, to: range)) }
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
