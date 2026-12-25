// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// Why a song is not sounding.
public enum PlaybackProblem: Error, Equatable, Sendable {
    /// A newer request took over; nothing to report.
    case superseded
    /// This song cannot be had.
    case unavailable
    /// The service refused to send it.
    case refused
    /// Only a signed-in account is given the rest.
    case signInRequired
    case offline
    case failed
}

public struct EngineStatus: Equatable, Sendable {
    public var positionMs: Int
    /// 0 when not known.
    public var durationMs: Int
    public var ended: Bool
    /// What stopped the sound, if something did.
    public var problem: PlaybackProblem?

    public init(positionMs: Int, durationMs: Int = 0, ended: Bool = false, problem: PlaybackProblem? = nil) {
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.ended = ended
        self.problem = problem
    }
}

/// Format metadata returned when a stream opens.
public struct LoadedStreamInfo: Equatable, Sendable {
    public var format: String
    public var artworkURL: String?

    public init(format: String = "", artworkURL: String? = nil) {
        self.format = format
        self.artworkURL = artworkURL
    }
}

/// Collection identity the queue was started from ("album:<id>", "playlist:<id>", "local", ...).
public struct PlayContext: Hashable, Codable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// One row of `Player.upNext`.
public struct QueueEntry: Identifiable, Hashable, Sendable {
    public let id: Int
    public var track: Track
    public var manual: Bool

    public init(id: Int, track: Track, manual: Bool) {
        self.id = id
        self.track = track
        self.manual = manual
    }
}

/// One continuous listening stretch of one song occurrence (for Stats / PlayHistory).
public struct Listen: Codable, Equatable, Hashable, Sendable {
    public var track: Track
    public var startedAt: Date
    public var listenedMs: Int
    public var context: String?

    public init(track: Track, startedAt: Date, listenedMs: Int, context: String? = nil) {
        self.track = track
        self.startedAt = startedAt
        self.listenedMs = listenedMs
        self.context = context
    }
}

/// One audio output.
@MainActor
public protocol PlaybackEngine: AnyObject {
    /// Read the song and start sounding from `startMs`, optionally crossfading over `crossfadeMs`.
    /// Throws a `PlaybackProblem`. A pause, stop or load made meanwhile supersedes it.
    func load(_ track: Track, startMs: Int, crossfadeMs: Int) async throws -> LoadedStreamInfo
    func pause()
    func resume() throws
    func seek(ms: Int)
    func stop()
    /// Asked many times a second while a song is loaded.
    func status() -> EngineStatus
    /// Engine clock now, for per-frame drawing without polling side effects.
    func clockPositionMs() -> Double?
    /// Warm the song that plays next; nil cancels.
    func preload(_ track: Track?)
    func qualityChanged(_ quality: AudioQuality)
    func setVolume(_ volume: Float)
    func setSkipSilence(_ enabled: Bool)
    func setAutomix(_ wanted: Bool)
    func setVolumeNormalization(_ enabled: Bool)
    func setReplayGain(preferAlbum: Bool, preampDb: Float, untaggedDb: Float)
    func lastSoundMs() -> Int
    func setSpectrumEnabled(_ enabled: Bool)
    func spectrumLevels() -> [Float]
}

public extension PlaybackEngine {
    func load(_ track: Track, startMs: Int) async throws -> LoadedStreamInfo {
        try await load(track, startMs: startMs, crossfadeMs: 0)
    }
    func clockPositionMs() -> Double? { nil }
    func setVolume(_ volume: Float) {}
    func setSkipSilence(_ enabled: Bool) {}
    func setAutomix(_ wanted: Bool) {}
    func setVolumeNormalization(_ enabled: Bool) {}
    func setReplayGain(preferAlbum: Bool, preampDb: Float, untaggedDb: Float) {}
    func lastSoundMs() -> Int { 0 }
    func setSpectrumEnabled(_ enabled: Bool) {}
    func spectrumLevels() -> [Float] { [Float](repeating: 0, count: 48) }
}

/// Backward-compatible alias for the earlier name.
public typealias PlayerModel = Player

/// The playback state machine: queue, transport, loop A-B, crossfade, volume,
/// sleep timer, spectrum and listening telemetry, kept agreeing with the audio engine.
@MainActor
@Observable
public final class Player {
    public enum State: Equatable, Sendable { case idle, loading, playing, paused, failed }

    public private(set) var state = State.idle {
        didSet {
            isActivelyPlaying = (state == .playing)
            if state != oldValue {
                updateListenPlaying(state == .playing)
                notifyPlayingObservers()
            }
        }
    }
    public private(set) var problem: PlaybackProblem?
    public private(set) var current: Track?
    public private(set) var positionMs = 0 {
        didSet { cachedPositionMs = positionMs }
    }
    public private(set) var durationMs = 0 {
        didSet { cachedDurationMs = durationMs }
    }
    public private(set) var queue: PlayQueue
    public private(set) var streamFormat = ""
    public private(set) var reconnecting = false
    public private(set) var volume = 1.0
    public private(set) var playingCollection: String?
    public private(set) var playingCollectionName = ""
    public private(set) var loopStartMs = -1
    public private(set) var loopEndMs = -1
    public private(set) var crossfadeMs = 0
    /// Incremented on explicit seeks so lyrics lists can exit manual browsing.
    public private(set) var seekSerial = 0
    /// Go on with similar songs when everything chosen has played.
    public var autoplay = true {
        didSet {
            guard autoplay != oldValue else { return }
            if !autoplay { queue.discardAutoplay() }
            changed()
        }
    }
    public let sleepTimer: SleepTimer

    /// Seconds waited before each new try at a song the network cut off.
    static let retryDelays = [2, 4, 8, 16]
    private static let restartThresholdMs = 3_000
    private static let minLoopMs = 350
    private static let loopEndMarginMs = 200
    private static let crossfadeStreamLeadMs = 1_500
    private static let longSongMs = 15 * 60 * 1000
    private static let longSongResumeMinMs = 30_000
    private static let longSongEndMarginMs = 10_000
    private static let maxLongSongEntries = 100
    /// kMostSkippedInARow in src/playback/PlaybackController.cpp
    private static let mostSkippedInARow = 20

    private var crossfadeOverride: Int?
    private var metadataVersion = 0
    @ObservationIgnored private var skipSilenceOverride: Bool?

    @ObservationIgnored private let engine: PlaybackEngine
    @ObservationIgnored private let radioProvider: @Sendable (Track, Set<String>) async throws -> [Track]
    @ObservationIgnored private let settings: Settings?
    @ObservationIgnored private let longSongsURL: URL?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let sleep: @Sendable (Int) async throws -> Void
    /// Every song the queue may name.
    @ObservationIgnored private var known: [String: Track] = [:]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private(set) var playSerial = 0
    @ObservationIgnored private var loaded = false
    /// Played to its end while paused: the next one is due.
    @ObservationIgnored private var finished = false
    @ObservationIgnored private var failures = 0
    /// The current song was reached by going back: so is the one before it,
    /// should it not be playable.
    @ObservationIgnored private var steppingBack = false
    @ObservationIgnored private var retries = 0
    @ObservationIgnored private var soundingSince: Date?
    @ObservationIgnored private var loadingTask: Task<Void, Never>?
    @ObservationIgnored private var fillingTask: Task<Void, Never>?
    @ObservationIgnored private var crossfadeClearTask: Task<Void, Never>?
    @ObservationIgnored private var crossfadeStarted = false
    @ObservationIgnored private var lastSoundSerial = -1
    @ObservationIgnored private var lastSoundPositionMs = 0
    @ObservationIgnored private var volumeBeforeMute = 0.75
    @ObservationIgnored private var isSleepFading = false
    @ObservationIgnored private var playbackTempo = 1.0
    /// Unobserved mirrors for frame-rate `exactPositionMs()` without invalidating SwiftUI views.
    @ObservationIgnored private var isActivelyPlaying = false
    @ObservationIgnored private var cachedPositionMs = 0
    @ObservationIgnored private var cachedDurationMs = 0
    @ObservationIgnored private var clockAnchorMs: Double = 0
    @ObservationIgnored private var clockAnchorAt: Date
    @ObservationIgnored private var longSongPositions: [String: LongSongEntry] = [:]
    @ObservationIgnored private var activeListen: ActiveListen?
    @ObservationIgnored private var trackObservers: [() -> Void] = []
    @ObservationIgnored private var playingObservers: [() -> Void] = []
    @ObservationIgnored private var collectionObservers: [() -> Void] = []

    @ObservationIgnored public var willStartAudio: () -> Void = {}
    @ObservationIgnored public var didChangeTrack: () -> Void = {}
    @ObservationIgnored public var isSignedIn: () -> Bool = { false }
    @ObservationIgnored public var onListen: ((Listen) -> Void)?
    @ObservationIgnored public var playStatsProvider: (() -> [String: TrackPlayStats])?
    @ObservationIgnored public var onLongSongResumed: ((Int) -> Void)?

    private struct LongSongEntry: Codable {
        var positionMs: Int
        var updatedAt: TimeInterval
    }

    private struct ActiveListen {
        var queueItemID: Int
        var track: Track
        var startedAt: Date
        var context: String?
        var accumulatedMs: Int
        var playingSince: Date?
        /// of the same play, reported already
        var reportedMs = 0
        var firstStartedAt: Date?
    }

    public init(
        engine: PlaybackEngine,
        radio: @escaping @Sendable (Track, Set<String>) async throws -> [Track] = { _, _ in [] },
        settings: Settings? = nil,
        directory: URL? = nil,
        queue: PlayQueue = PlayQueue(),
        now: @escaping () -> Date = { Date() },
        autoTickSleepTimer: Bool = true,
        sleep: @escaping @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.engine = engine
        self.radioProvider = radio
        self.settings = settings
        self.longSongsURL = directory?.appendingPathComponent("long-songs.json")
        self.queue = queue
        self.now = now
        self.sleep = sleep
        self.clockAnchorAt = now()
        self.sleepTimer = SleepTimer(now: now, autoTick: autoTickSleepTimer)
        if let settings {
            let initial = settings.volume.isFinite ? min(max(settings.volume, 0), 1) : 1.0
            self.volume = initial
            self.volumeBeforeMute = initial > 0.01 ? initial : 0.75
            self.autoplay = settings.youtubeAutoplay
        }
        loadLongSongPositions()
        wireSleepTimer()
        engine.setVolume(Float(volume))
        syncSettings()
        observeSettings()
    }

    public convenience init(
        engine: PlaybackEngine,
        catalog: CatalogService,
        settings: Settings? = nil,
        directory: URL? = nil,
        queue: PlayQueue = PlayQueue(),
        now: @escaping () -> Date = { Date() },
        autoTickSleepTimer: Bool = true,
        sleep: @escaping @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.init(
            engine: engine,
            radio: { track, excluding in try await catalog.radio(after: track, excluding: excluding) },
            settings: settings,
            directory: directory,
            queue: queue,
            now: now,
            autoTickSleepTimer: autoTickSleepTimer,
            sleep: sleep
        )
    }

    deinit {
        loadingTask?.cancel()
        fillingTask?.cancel()
        crossfadeClearTask?.cancel()
    }

    private func wireSleepTimer() {
        sleepTimer.getVolume = { [weak self] in self?.volume ?? 1.0 }
        sleepTimer.setFadeVolume = { [weak self] level in self?.applySleepFadeVolume(level) }
        sleepTimer.restoreVolume = { [weak self] level in self?.restoreAfterSleepFade(level) }
        sleepTimer.pausePlayback = { [weak self] in self?.pause() }
        sleepTimer.trackSnapshot = { [weak self] in
            guard let self else { return SleepTimer.TrackSnapshot() }
            let duration = self.durationMs > 0 ? self.durationMs : (self.current?.durationMs ?? 0)
            return SleepTimer.TrackSnapshot(
                hasSong: self.current != nil,
                playing: self.state == .playing,
                loading: self.state == .loading,
                positionMs: self.positionMs,
                durationMs: duration
            )
        }
        sleepTimer.songsAheadMs = { [weak self] count in self?.songsAheadDurationMs(count) ?? 0 }
    }

    // MARK: Computed properties (contract.md §4)

    public var hasSong: Bool { current != nil }
    /// True while playing or loading the next song.
    public var playing: Bool { state == .playing || state == .loading }
    public var isPlaying: Bool { playing }
    public var loading: Bool { state == .loading }
    public var shuffle: Bool { queue.shuffled }
    public var repeatMode: RepeatMode { queue.repeatMode }
    public var loopActive: Bool { loopStartMs >= 0 && loopEndMs > loopStartMs }
    public var canSkipBackward: Bool { hasSong && (positionMs > Self.restartThresholdMs || !queue.history.isEmpty) }
    public var canSkipForward: Bool { hasSong && (repeatMode == .all || !queue.upNext.isEmpty) }

    public var upNext: [QueueEntry] {
        _ = metadataVersion
        return queue.upNext.compactMap { item in
            guard let track = known[item.trackID] else { return nil }
            return QueueEntry(id: item.id, track: track, manual: item.isManual)
        }
    }

    public var previouslyPlayed: [QueueEntry] {
        _ = metadataVersion
        return queue.history.compactMap { item in
            guard let track = known[item.trackID] else { return nil }
            return QueueEntry(id: item.id, track: track, manual: item.isManual)
        }
    }

    public var manualQueueCount: Int { queue.manualCount }

    public var crossfadeEnabled: Bool {
        if let crossfadeOverride { return crossfadeOverride > 0 }
        return settings?.crossfadeEnabled ?? false
    }

    public var crossfadeSeconds: Int {
        if let crossfadeOverride, crossfadeOverride > 0 { return crossfadeOverride }
        return settings?.crossfadeDurationSeconds ?? 5
    }

    public func track(_ id: String) -> Track? { known[id] }
    public func isManuallyQueued(_ id: Int) -> Bool { queue.isManuallyQueued(id) }

    /// Engine clock right now, extrapolated at the active playback tempo.
    /// Reads no `@Observable` state so per-frame drawing never invalidates views.
    public func exactPositionMs() -> Double {
        guard isActivelyPlaying && loaded else { return Double(cachedPositionMs) }
        let currentTime = now()
        if let enginePos = engine.clockPositionMs(), enginePos.isFinite {
            if abs(enginePos - clockAnchorMs) >= 0.5 {
                clockAnchorMs = enginePos
                clockAnchorAt = currentTime
                return clampPosition(enginePos)
            }
        }
        let elapsed = max(0, min(currentTime.timeIntervalSince(clockAnchorAt), 6.0))
        return clampPosition(clockAnchorMs + elapsed * 1000.0 * playbackTempo)
    }

    private func clampPosition(_ value: Double) -> Double {
        let low = max(0.0, value)
        return cachedDurationMs > 0 ? min(low, Double(cachedDurationMs)) : low
    }

    private func anchorClock(at ms: Double) {
        clockAnchorMs = max(0, ms)
        clockAnchorAt = now()
    }

    // MARK: Observers & integrations

    public func onTrackChange(_ handler: @escaping () -> Void) { trackObservers.append(handler) }
    public func onPlayingChange(_ handler: @escaping () -> Void) { playingObservers.append(handler) }
    public func onCollectionChange(_ handler: @escaping () -> Void) { collectionObservers.append(handler) }

    private func notifyTrackObservers() {
        didChangeTrack()
        for observer in trackObservers { observer() }
    }

    private func notifyPlayingObservers() {
        for observer in playingObservers { observer() }
    }

    private func notifyCollectionObservers() {
        for observer in collectionObservers { observer() }
    }

    /// Updates playback tempo used to extrapolate `exactPositionMs()` between engine ticks.
    public func setPlaybackTempo(_ tempo: Double) {
        guard tempo.isFinite else { return }
        let clamped = min(max(tempo, Sound.minimumTempo), Sound.maximumTempo)
        if isActivelyPlaying && loaded {
            anchorClock(at: exactPositionMs())
        }
        playbackTempo = clamped
    }

    /// Applies a collection playback profile's crossfade override (`nil` = settings, `0` = off, `1...12` = seconds).
    public func setCrossfadeOverride(_ seconds: Int?) {
        let cleaned = seconds.map { min(max($0, 0), 12) }
        guard cleaned != crossfadeOverride else { return }
        crossfadeOverride = cleaned
        if loaded { preloadNext() }
    }

    public func setSkipSilence(_ enabled: Bool) {
        engine.setSkipSilence(enabled)
    }

    public func setSkipSilenceOverride(_ enabled: Bool?) {
        skipSilenceOverride = enabled
        engine.setSkipSilence(enabled ?? settings?.skipSilence ?? false)
    }

    public func setSpectrumEnabled(_ enabled: Bool) {
        engine.setSpectrumEnabled(enabled)
    }

    public func spectrumLevels() -> [Float] {
        let levels = engine.spectrumLevels()
        if levels.count == 48 { return levels }
        var padded = [Float](repeating: 0, count: 48)
        for i in 0 ..< min(levels.count, 48) {
            let v = levels[i]
            padded[i] = v.isFinite ? min(max(v, 0), 1) : 0
        }
        return padded
    }

    /// Pushes current `Settings` playback options to the engine and queue.
    public func syncSettings() {
        guard let settings else { return }
        if autoplay != settings.youtubeAutoplay { autoplay = settings.youtubeAutoplay }
        engine.qualityChanged(settings.youtubeAudioQuality)
        engine.setVolumeNormalization(settings.normalizeVolume)
        engine.setAutomix(settings.automix)
        engine.setSkipSilence(skipSilenceOverride ?? settings.skipSilence)
        if let current { applyReplayGainIfNeeded(for: current) }
        if loaded { preloadNext() }
    }

    private func observeSettings() {
        guard let settings else { return }
        withObservationTracking {
            _ = settings.youtubeAutoplay
            _ = settings.youtubeAudioQuality
            _ = settings.normalizeVolume
            _ = settings.automix
            _ = settings.crossfadeEnabled
            _ = settings.crossfadeDurationSeconds
            _ = settings.skipSilence
            _ = settings.replayGainMode
            _ = settings.replayGainPreampDb
            _ = settings.replayGainUntaggedDb
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncSettings()
                self.observeSettings()
            }
        }
    }

    // MARK: Starting playback

    private func remember(_ tracks: [Track]) {
        for track in tracks { known[track.id] = track }
    }

    private func currentShuffleMode() -> ShuffleMode { settings?.shuffleMode ?? .random }

    private func shuffleTrackInfo() -> [String: ShuffleTrackInfo] {
        var info: [String: ShuffleTrackInfo] = [:]
        info.reserveCapacity(known.count)
        for (id, track) in known {
            info[id] = ShuffleTrackInfo(trackID: id, artist: track.artist, album: track.album)
        }
        return info
    }

    private func currentPlayStats() -> [String: TrackPlayStats] {
        currentShuffleMode() == .favourites ? (playStatsProvider?() ?? [:]) : [:]
    }

    public func play(_ tracks: [Track], at index: Int = 0, shuffle: Bool? = nil, from context: PlayContext? = nil) {
        guard !tracks.isEmpty else { return }
        remember(tracks)
        failures = 0
        setPlayingCollection(context)
        queue.start(
            tracks.map(\.id),
            at: index,
            shuffle: shuffle,
            mode: currentShuffleMode(),
            trackInfo: shuffleTrackInfo(),
            playStats: currentPlayStats(),
            now: now()
        )
        loadCurrent(autoplaying: true)
    }

    public func shufflePlay(_ tracks: [Track], from context: PlayContext? = nil) {
        guard !tracks.isEmpty else { return }
        let start = Int.random(in: tracks.indices)
        play(tracks, at: start, shuffle: true, from: context)
    }

    public func playInOrder(_ tracks: [Track], from context: PlayContext? = nil) {
        guard !tracks.isEmpty else { return }
        play(tracks, at: 0, shuffle: false, from: context)
    }

    public func playSong(_ track: Track) {
        play([track], at: 0, shuffle: nil, from: nil)
    }

    public func playRadio(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        play(tracks, at: 0, shuffle: nil, from: nil)
    }

    /// Plays `track` starting from `positionMs`, or seeks immediately if it is already loaded.
    public func playFrom(_ track: Track, positionMs targetMs: Int) {
        let clamped = max(0, targetMs)
        if current?.id == track.id && loaded && state != .loading {
            seek(ms: clamped)
            if !playing { resume() }
            return
        }
        remember([track])
        failures = 0
        setPlayingCollection(nil)
        queue.start([track.id], at: 0, shuffle: nil, mode: currentShuffleMode(),
                    trackInfo: shuffleTrackInfo(), playStats: currentPlayStats(), now: now())
        loadCurrent(autoplaying: true, initialPositionMs: clamped)
    }

    /// Refreshes metadata for edited local tracks across current, queue and history.
    public func refreshTracks(_ fresh: [Track]) {
        guard !fresh.isEmpty else { return }
        var updatedAny = false
        for track in fresh where known[track.id] != nil {
            known[track.id] = track
            if current?.id == track.id { current = track }
            updatedAny = true
        }
        if updatedAny { metadataVersion += 1 }
    }

    /// Developer mode helper: enters an indefinite loading state so visualizer
    /// loading animations can be inspected (`AboutPage.qml`).
    public func playLoadingTest() {
        finishListenStretch()
        abandon(stopEngine: true)
        clearLoop()
        problem = nil
        reconnecting = false
        streamFormat = ""
        let sample = Track(
            id: "loading-test",
            title: tr("Loading Test"),
            artist: "Material Audio",
            durationMs: 180_000,
            source: .file(name: "loading-test")
        )
        current = sample
        positionMs = 0
        durationMs = sample.durationMs
        anchorClock(at: 0)
        state = .loading
        notifyTrackObservers()
    }

    private func setPlayingCollection(_ context: PlayContext?) {
        let nextID = context.flatMap { $0.id.isEmpty ? nil : $0.id }
        let nextName = nextID == nil ? "" : (context?.name ?? "")
        guard nextID != playingCollection || nextName != playingCollectionName else { return }
        playingCollection = nextID
        playingCollectionName = nextName
        notifyCollectionObservers()
    }

    // MARK: Core track loading

    /// Makes the queue's current item the player's song.
    private func loadCurrent(autoplaying: Bool, initialPositionMs: Int = 0, crossfadeDurationMs: Int = 0,
                             steppingBack: Bool = false) {
        self.steppingBack = steppingBack
        if let previous = current {
            rememberLongSongPosition(previous, positionMs: positionMs, durationMs: durationMs)
        }
        finishListenStretch()
        let previousTrackID = current?.id
        abandon(stopEngine: crossfadeDurationMs == 0)
        clearLoop()
        retries = 0
        reconnecting = false
        problem = nil
        streamFormat = ""
        playSerial += 1
        crossfadeStarted = crossfadeDurationMs > 0
        crossfadeMs = crossfadeDurationMs
        crossfadeClearTask?.cancel()
        crossfadeClearTask = nil

        guard let item = queue.current, let track = known[item.trackID] else {
            current = nil
            positionMs = 0
            durationMs = 0
            anchorClock(at: 0)
            state = .idle
            notifyTrackObservers()
            return
        }

        var startPosition = max(0, initialPositionMs)
        var resumedLongSong = false
        if startPosition == 0 && crossfadeDurationMs == 0 && track.id != previousTrackID {
            let saved = longSongResumePosition(track)
            if saved > 0 {
                startPosition = saved
                resumedLongSong = true
            }
        }

        current = track
        positionMs = startPosition
        durationMs = track.durationMs
        anchorClock(at: Double(startPosition))
        activeListen = ActiveListen(
            queueItemID: item.id,
            track: track,
            startedAt: now(),
            context: playingCollection,
            accumulatedMs: 0,
            playingSince: nil
        )
        notifyTrackObservers()
        if resumedLongSong { onLongSongResumed?(startPosition) }

        if crossfadeDurationMs > 0 {
            let serial = playSerial
            crossfadeClearTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(crossfadeDurationMs + 100))
                guard let self, self.playSerial == serial else { return }
                self.crossfadeStarted = false
                self.crossfadeMs = 0
            }
        }

        if autoplaying {
            start(crossfadeDurationMs: crossfadeDurationMs)
        } else {
            state = .paused
        }
        refill()
        sleepTimer.updateSongsAhead()
    }

    /// Withdraws whatever is loading or sounding.
    private func abandon(stopEngine: Bool = true) {
        generation += 1
        loadingTask?.cancel()
        loadingTask = nil
        loaded = false
        finished = false
        reconnecting = false
        soundingSince = nil
        if stopEngine { engine.stop() }
    }

    /// Loads the current song and lets it sound from `positionMs`.
    private func start(after delay: Int = 0, crossfadeDurationMs: Int = 0) {
        guard let track = current else { return }
        generation += 1
        let ticket = generation
        loadingTask?.cancel()
        loaded = false
        problem = nil
        reconnecting = delay > 0
        state = .loading
        loadingTask = Task { [weak self, engine, sleep] in
            do {
                if delay > 0 { try await sleep(delay) }
                guard let self, self.generation == ticket else { return }
                self.reconnecting = false
                self.willStartAudio()
                self.applyReplayGainIfNeeded(for: track)
                let from = self.positionMs
                let info = try await engine.load(track, startMs: from, crossfadeMs: crossfadeDurationMs)
                guard self.generation == ticket else { return }
                self.loaded = true
                self.failures = 0
                self.soundingSince = self.now()
                self.streamFormat = track.videoID != nil ? info.format : ""
                if let hiRes = info.artworkURL, !hiRes.isEmpty, var updated = self.current, updated.id == track.id,
                   updated.artworkURL != hiRes {
                    updated.artworkURL = hiRes
                    self.known[updated.id] = updated
                    self.current = updated
                }
                self.anchorClock(at: Double(self.positionMs))
                self.state = .playing
                // A seek made while loading.
                if self.positionMs != from {
                    engine.seek(ms: self.positionMs)
                    self.anchorClock(at: Double(self.positionMs))
                }
                self.preloadNext()
            } catch {
                guard let self, self.generation == ticket, !(error is CancellationError) else { return }
                self.reconnecting = false
                self.stopped(by: error as? PlaybackProblem ?? .failed, crossfadeDurationMs: crossfadeDurationMs)
            }
        }
    }

    private func stopped(by found: PlaybackProblem, crossfadeDurationMs: Int = 0) {
        switch found {
        case .superseded where retries < Self.retryDelays.count, .signInRequired where retries == 0:
            // Another account or output replaced the one the song came through.
            retries += 1
            start()
            return
        case .superseded:
            problem = .failed
        case .offline where retries < Self.retryDelays.count:
            retries += 1
            engine.stop()
            start(after: Self.retryDelays[retries - 1])
            return
        case .unavailable:
            failures += 1
            if skipUnavailable(crossfadeDurationMs: crossfadeDurationMs) { return }
            problem = found
        case .refused:
            // Without an account the service stops early. That is its rule.
            problem = isSignedIn() ? .refused : .signInRequired
        default:
            problem = found
        }
        generation += 1
        loaded = false
        reconnecting = false
        engine.pause()
        state = .failed
    }

    /// Skips past a song that cannot be had, but never round and round. It is
    /// left out of the history, as it never played.
    private func skipUnavailable(crossfadeDurationMs: Int) -> Bool {
        let most = queue.repeatMode == .all ? min(queue.lapCount, Self.mostSkippedInARow) : Self.mostSkippedInARow
        guard failures < most else { return false }
        if steppingBack && queue.back(heard: false) != nil {
            loadCurrent(autoplaying: true, steppingBack: true)
            return true
        }
        guard queue.advance(natural: false, heard: false, mode: currentShuffleMode(), trackInfo: shuffleTrackInfo(),
                            playStats: currentPlayStats(), now: now()) != nil else { return false }
        // What it was to fade out of still plays, and fades into the next.
        loadCurrent(autoplaying: true, crossfadeDurationMs: crossfadeDurationMs)
        return true
    }

    private func preloadNext() {
        let next = queue.upNext.first
        engine.preload(queue.repeatMode == .one ? nil : next.flatMap { known[$0.trackID] })
    }

    private func ended() {
        if let current { forgetLongSongPosition(current) }

        if loopActive && !sleepTimer.atSongEnd {
            // Section end landed right at track end: reload from loop start.
            let target = loopStartMs
            positionMs = target
            anchorClock(at: Double(target))
            start()
            return
        }

        switch sleepTimer.consumeSongEnd() {
        case .continueCounting:
            let advanced: QueueItem?
            if queue.repeatMode == .one {
                advanced = queue.current
            } else {
                advanced = queue.advance(natural: true, mode: currentShuffleMode(),
                                         trackInfo: shuffleTrackInfo(), playStats: currentPlayStats(), now: now())
            }
            if advanced != nil {
                loadCurrent(autoplaying: true)
                return
            }
            sleepTimer.finish(pausePlayback: false)
            abandon()
            positionMs = 0
            anchorClock(at: 0)
            state = .paused
            return
        case .stopNow:
            let next: QueueItem? = queue.repeatMode == .one ? nil : queue.advance(
                natural: true, mode: currentShuffleMode(), trackInfo: shuffleTrackInfo(),
                playStats: currentPlayStats(), now: now()
            )
            sleepTimer.finish(pausePlayback: false)
            if next != nil {
                loadCurrent(autoplaying: false)
            } else {
                abandon()
                positionMs = 0
                anchorClock(at: 0)
                state = .paused
            }
            return
        case .notWaiting:
            break
        }

        if queue.advance(natural: true, mode: currentShuffleMode(), trackInfo: shuffleTrackInfo(),
                         playStats: currentPlayStats(), now: now()) != nil {
            loadCurrent(autoplaying: true)
        } else {
            abandon()
            positionMs = 0
            anchorClock(at: 0)
            waitForMore()
        }
    }

    /// Everything has played: go on with similar songs once they are known.
    private func waitForMore() {
        state = .paused
        refill()
        guard fillingTask != nil else { return }
        state = .loading
        let ticket = generation
        loadingTask = Task { [weak self] in
            while let self, self.generation == ticket, let filling = self.fillingTask { await filling.value }
            guard let self, self.generation == ticket else { return }
            if self.queue.advance(natural: true, mode: self.currentShuffleMode(),
                                  trackInfo: self.shuffleTrackInfo(), playStats: self.currentPlayStats(),
                                  now: self.now()) != nil {
                self.loadCurrent(autoplaying: true)
            } else {
                self.state = .paused
            }
        }
    }

    // MARK: Transport

    public func togglePlayback() {
        switch state {
        case .playing, .loading: pause()
        case .paused, .failed: resume()
        case .idle: break
        }
    }

    public func toggle() { togglePlayback() }

    public func retry() {
        guard current != nil else { return }
        retries = 0
        failures = 0
        start()
    }

    public func pause() {
        // This may find that the song just ended, or broke, and load again.
        if state == .playing { tick() }
        switch state {
        case .playing:
            engine.pause()
            anchorClock(at: Double(positionMs))
            state = .paused
            if let current { rememberLongSongPosition(current, positionMs: positionMs, durationMs: durationMs) }
        case .loading:
            abandon()
            state = .paused
        default:
            break
        }
    }

    /// Play, or try again after a failure.
    public func resume() {
        if state == .failed { return retry() }
        guard state == .paused else { return }
        if finished { return ended() }
        guard loaded else { return start() }
        willStartAudio()
        do {
            try engine.resume()
            anchorClock(at: Double(positionMs))
            state = .playing
            soundingSince = now()
        } catch {
            start()
        }
    }

    public func seek(ms: Int) {
        guard current != nil, state != .failed else { return }
        positionMs = max(0, durationMs > 0 ? min(ms, durationMs) : ms)
        anchorClock(at: Double(positionMs))
        finished = false
        seekSerial += 1
        if loaded { engine.seek(ms: positionMs) }
        if sleepTimer.atSongEnd { sleepTimer.tick() }
    }

    public func seekBy(ms offsetMs: Int) {
        guard current != nil, durationMs > 0, state != .failed else { return }
        seek(ms: positionMs + offsetMs)
    }

    public func skipForward() {
        failures = 0
        if queue.advance(natural: false, mode: currentShuffleMode(), trackInfo: shuffleTrackInfo(),
                         playStats: currentPlayStats(), now: now()) != nil {
            loadCurrent(autoplaying: true)
        }
    }

    public func next() { skipForward() }

    /// Back to the start of the song, or, near its start, to the one before.
    public func skipBackward() {
        failures = 0
        tick()
        if positionMs > Self.restartThresholdMs || queue.history.isEmpty {
            if let current { forgetLongSongPosition(current) }
            seek(ms: 0)
        } else if queue.back() != nil {
            loadCurrent(autoplaying: state != .paused, steppingBack: true)
        }
    }

    public func previous() { skipBackward() }

    // MARK: Volume

    public func setVolume(_ requested: Double) {
        guard requested.isFinite else { return }
        let clamped = min(max(requested, 0.0), 1.0)
        guard clamped != volume else { return }
        volume = clamped
        engine.setVolume(Float(clamped))
        if !isSleepFading {
            settings?.volume = clamped
            if clamped > 0.01 { volumeBeforeMute = clamped }
        }
    }

    public func adjustVolume(_ delta: Double) {
        guard delta.isFinite else { return }
        setVolume(volume + delta)
    }

    public func toggleMute() {
        setVolume(volume > 0.01 ? 0.0 : volumeBeforeMute)
    }

    private func applySleepFadeVolume(_ level: Double) {
        isSleepFading = true
        defer { isSleepFading = false }
        let clamped = level.isFinite ? min(max(level, 0.0), 1.0) : volume
        if clamped != volume {
            volume = clamped
            engine.setVolume(Float(clamped))
        }
    }

    private func restoreAfterSleepFade(_ level: Double) {
        isSleepFading = false
        let clamped = level.isFinite ? min(max(level, 0.0), 1.0) : volume
        volume = clamped
        engine.setVolume(Float(clamped))
        settings?.volume = clamped
    }

    // MARK: Shuffle & Repeat

    public func setShuffle(_ on: Bool) {
        queue.setShuffle(on, mode: currentShuffleMode(), trackInfo: shuffleTrackInfo(),
                         playStats: currentPlayStats(), now: now())
        changed()
    }

    public func toggleShuffle() {
        setShuffle(!queue.shuffled)
    }

    public func reshuffle() {
        queue.reshuffle(mode: currentShuffleMode(), trackInfo: shuffleTrackInfo(),
                        playStats: currentPlayStats(), now: now())
        changed()
    }

    public func cycleRepeatMode() {
        let modes = RepeatMode.allCases
        queue.repeatMode = modes[(modes.firstIndex(of: queue.repeatMode)! + 1) % modes.count]
        changed()
    }

    public func cycleRepeat() { cycleRepeatMode() }

    // MARK: Queue manipulation (contract.md §4)

    public func playNext(_ track: Track) { enqueue(track) { $0.playNext(track.id) } }
    public func addToQueue(_ track: Track) { enqueue(track) { $0.addToQueue(track.id) } }
    public func playLast(_ track: Track) { enqueue(track) { $0.playLast(track.id) } }

    private func enqueue(_ track: Track, _ change: (inout PlayQueue) -> Void) {
        remember([track])
        change(&queue)
        // Nothing playing: what was asked for is shown, paused until pressed.
        if current == nil && queue.advance(natural: false, mode: currentShuffleMode(),
                                           trackInfo: shuffleTrackInfo(), playStats: currentPlayStats(),
                                           now: now()) != nil {
            loadCurrent(autoplaying: false)
        } else {
            changed()
        }
    }

    public func playFromQueue(_ id: Int) {
        if queue.jump(to: id) != nil {
            failures = 0
            loadCurrent(autoplaying: true)
        }
    }

    public func jump(to id: Int) { playFromQueue(id) }

    public func removeQueued(_ id: Int) {
        queue.remove(id)
        changed()
    }

    public func remove(_ id: Int) { removeQueued(id) }

    public func canMoveQueued(_ id: Int, by delta: Int) -> Bool {
        queue.canMove(id, by: delta)
    }

    public func moveQueued(_ id: Int, by delta: Int) {
        guard queue.canMove(id, by: delta) else { return }
        queue.move(id, by: delta)
        changed()
    }

    public func canMoveQueued(_ id: Int, to index: Int) -> Bool {
        queue.canMove(id, to: index)
    }

    public func moveQueued(_ id: Int, to index: Int) {
        guard queue.canMove(id, to: index) else { return }
        queue.move(id, to: index)
        changed()
    }

    public func clearManualQueue() {
        guard queue.manualCount > 0 else { return }
        queue.clearManual()
        changed()
    }

    public func clearManual() { clearManualQueue() }
    public func moveManual(from: IndexSet, to: Int) { queue.moveManual(from: from, to: to); changed() }
    public func moveUpcoming(from: IndexSet, to: Int) { queue.moveUpcoming(from: from, to: to); changed() }

    private func changed() {
        refill()
        if loaded { preloadNext() }
        sleepTimer.updateSongsAhead()
    }

    public func purge(_ track: String) {
        let wasCurrent = current?.id == track
        queue.purge(track)
        guard wasCurrent else {
            changed()
            return
        }
        _ = queue.advance(natural: false, mode: currentShuffleMode(), trackInfo: shuffleTrackInfo(),
                          playStats: currentPlayStats(), now: now())
        loadCurrent(autoplaying: false)
    }

    // MARK: Loop A-B

    public func markLoopPoint() {
        guard current != nil, durationMs > 0, state != .failed else { return }
        if loopActive {
            clearLoop()
            return
        }
        let pos = min(positionMs, durationMs)
        let latestEnd = durationMs - Self.loopEndMarginMs
        if loopStartMs >= 0 && pos >= loopStartMs + Self.minLoopMs && latestEnd >= loopStartMs + Self.minLoopMs {
            loopEndMs = min(pos, latestEnd)
        } else {
            loopStartMs = min(pos, max(0, latestEnd - Self.minLoopMs))
            loopEndMs = -1
        }
    }

    public func clearLoop() {
        guard loopStartMs >= 0 || loopEndMs >= 0 else { return }
        loopStartMs = -1
        loopEndMs = -1
    }

    // MARK: Engine polling & lifecycle

    /// Follow the engine: position, loop A-B, crossfade trigger, track end and failures.
    public func tick() {
        guard loaded, state == .playing || state == .paused else { return }
        let status = engine.status()
        if status.problem == .superseded {
            // Nothing is loaded there any more, so its position says nothing.
            loaded = false
            if state == .playing { stopped(by: .superseded) }
            return
        }
        // The stream knows better than what was said of the song.
        if status.durationMs > 0 && durationMs != status.durationMs { durationMs = status.durationMs }
        let position = max(0, durationMs > 0 ? min(status.positionMs, durationMs) : status.positionMs)
        if position != positionMs {
            positionMs = position
            anchorClock(at: Double(position))
        }
        if let problem = status.problem {
            loaded = false
            if state == .playing { stopped(by: problem) }
            return
        }
        if loopActive && state == .playing && position >= loopEndMs {
            seek(ms: loopStartMs)
            return
        }
        if state == .playing && tryStartCrossfade(at: position) {
            return
        }
        if status.ended {
            if state == .playing { ended() } else { finished = true }
        } else if let since = soundingSince, now().timeIntervalSince(since) > 15 {
            retries = 0
            soundingSince = nil
        }
    }

    /// An interruption or a lost output stopped the engine underneath us.
    public func engineStopped() {
        if isPlaying { pause() }
    }

    /// The audio output was rebuilt: what was loaded is gone.
    public func outputChanged() {
        guard loaded || state == .loading else { return }
        let resumeAfter = isPlaying
        tick()
        abandon()
        state = .paused
        if resumeAfter { start() }
    }

    /// Reports what was heard of a paused song, as the app may not come back
    /// from the background. One that plays goes on there and reports itself.
    public func flushListen() {
        guard var stretch = activeListen, stretch.playingSince == nil,
              PlayHistory.counts(stretch.track, listenedMs: stretch.accumulatedMs) else { return }
        finishListenStretch()
        stretch.reportedMs += stretch.accumulatedMs
        stretch.accumulatedMs = 0
        stretch.firstStartedAt = stretch.firstStartedAt ?? stretch.startedAt
        activeListen = stretch
    }

    // MARK: Crossfade, ReplayGain, Long Song Resume & Listen Tracking

    private func tryStartCrossfade(at position: Int) -> Bool {
        guard !crossfadeStarted, !sleepTimer.atSongEnd, !loopActive, crossfadeEnabled,
              let current, durationMs > 0 else { return false }
        let nextTrack: Track?
        if queue.repeatMode == .one {
            nextTrack = current
        } else {
            nextTrack = queue.upNext.first.flatMap { known[$0.trackID] }
        }
        guard let next = nextTrack, shouldCrossfade(from: current, to: next) else { return false }
        var duration = min(crossfadeSeconds * 1000, durationMs / 2)
        if next.durationMs > 0 { duration = min(duration, next.durationMs / 2) }
        guard duration >= 500 else { return false }

        let lead = next.videoID != nil ? Self.crossfadeStreamLeadMs : 0
        var end = durationMs
        if settings?.automix == true && position >= end / 2 {
            if lastSoundSerial != playSerial {
                let measured = engine.lastSoundMs()
                if measured > 0 {
                    lastSoundPositionMs = measured
                    lastSoundSerial = playSerial
                }
            }
            if lastSoundSerial == playSerial && lastSoundPositionMs > end / 2 {
                end = min(end, lastSoundPositionMs)
            }
        }
        guard position >= end - duration - lead else { return false }

        if queue.repeatMode == .one {
            loadCurrent(autoplaying: true, initialPositionMs: 0, crossfadeDurationMs: duration)
        } else if queue.advance(natural: true, mode: currentShuffleMode(), trackInfo: shuffleTrackInfo(),
                                playStats: currentPlayStats(), now: now()) != nil {
            loadCurrent(autoplaying: true, initialPositionMs: 0, crossfadeDurationMs: duration)
        }
        return true
    }

    private func shouldCrossfade(from: Track, to: Track) -> Bool {
        if settings?.crossfadeWithinAlbums == true { return true }
        if queue.repeatMode == .one { return true }
        return !Self.sameAlbum(from, to)
    }

    private static func sameAlbum(_ a: Track, _ b: Track) -> Bool {
        if !a.albumID.isEmpty && !b.albumID.isEmpty { return a.albumID == b.albumID }
        return !a.album.isEmpty
            && a.album.caseInsensitiveCompare(b.album) == .orderedSame
            && a.artist.caseInsensitiveCompare(b.artist) == .orderedSame
    }

    private func playingWholeAlbum(_ track: Track) -> Bool {
        guard !queue.shuffled, track.isLocalFile, !track.album.isEmpty else { return false }
        let items = ([queue.current].compactMap { $0 } + queue.history + queue.upNext)
            .compactMap { known[$0.trackID] }
        guard items.count >= 2 else { return false }
        return items.allSatisfy { $0.isLocalFile && $0.album == track.album && $0.albumID == track.albumID }
    }

    private func applyReplayGainIfNeeded(for track: Track) {
        guard track.isLocalFile, let settings else { return }
        let preferAlbum: Bool
        switch settings.replayGainMode {
        case .album: preferAlbum = true
        case .track: preferAlbum = false
        case .auto: preferAlbum = playingWholeAlbum(track)
        }
        engine.setReplayGain(
            preferAlbum: preferAlbum,
            preampDb: Float(settings.replayGainPreampDb),
            untaggedDb: Float(settings.replayGainUntaggedDb)
        )
    }

    private func songsAheadDurationMs(_ count: Int) -> Int {
        guard count > 0, let current else { return 0 }
        if queue.repeatMode == .one {
            return count * max(durationMs, max(0, current.durationMs))
        }
        var total = 0
        var remaining = count
        for item in queue.upNext {
            guard remaining > 0 else { break }
            total += max(0, known[item.trackID]?.durationMs ?? 0)
            remaining -= 1
        }
        if remaining > 0 && queue.repeatMode == .all {
            let cycleTracks = ([queue.current].compactMap { $0 } + queue.upNext.filter { !$0.isManual })
                .compactMap { known[$0.trackID] }
            if !cycleTracks.isEmpty {
                var idx = 0
                while remaining > 0 {
                    total += max(0, cycleTracks[idx % cycleTracks.count].durationMs)
                    idx += 1
                    remaining -= 1
                }
            }
        }
        return total
    }

    private func updateListenPlaying(_ playingNow: Bool) {
        guard var stretch = activeListen else { return }
        let currentTime = now()
        if playingNow {
            if stretch.playingSince == nil {
                if stretch.reportedMs > 0 && stretch.accumulatedMs == 0 { stretch.startedAt = currentTime }
                stretch.playingSince = currentTime
            }
        } else if let since = stretch.playingSince {
            stretch.accumulatedMs += Int(max(0, currentTime.timeIntervalSince(since) * 1000.0))
            stretch.playingSince = nil
        }
        activeListen = stretch
    }

    /// What plays now, as far as it has been heard: time on the clock, not
    /// places sought.
    public var currentListen: Listen? {
        guard let stretch = activeListen else { return nil }
        let running = stretch.playingSince.map { Int(max(0, now().timeIntervalSince($0) * 1000.0)) } ?? 0
        return Listen(track: stretch.track, startedAt: stretch.firstStartedAt ?? stretch.startedAt,
                      listenedMs: stretch.reportedMs + stretch.accumulatedMs + running, context: stretch.context)
    }

    private func finishListenStretch() {
        updateListenPlaying(false)
        guard let stretch = activeListen else { return }
        activeListen = nil
        if stretch.accumulatedMs > 0 {
            onListen?(Listen(
                track: stretch.track,
                startedAt: stretch.startedAt,
                listenedMs: stretch.accumulatedMs,
                context: stretch.context
            ))
        }
    }

    private func rememberLongSongPosition(_ track: Track, positionMs: Int, durationMs: Int) {
        let total = max(durationMs, track.durationMs)
        guard settings?.resumeLongSongs ?? true, total >= Self.longSongMs else { return }
        if positionMs < Self.longSongResumeMinMs || positionMs >= total - Self.longSongEndMarginMs {
            forgetLongSongPosition(track)
            return
        }
        if let existing = longSongPositions[track.id], abs(existing.positionMs - positionMs) < 5_000 {
            return
        }
        longSongPositions[track.id] = LongSongEntry(positionMs: positionMs, updatedAt: now().timeIntervalSince1970)
        while longSongPositions.count > Self.maxLongSongEntries {
            if let oldest = longSongPositions.min(by: { $0.value.updatedAt < $1.value.updatedAt })?.key {
                longSongPositions.removeValue(forKey: oldest)
            } else {
                break
            }
        }
        saveLongSongPositions()
    }

    private func longSongResumePosition(_ track: Track) -> Int {
        guard settings?.resumeLongSongs ?? true, track.durationMs >= Self.longSongMs,
              let entry = longSongPositions[track.id] else { return 0 }
        guard entry.positionMs >= Self.longSongResumeMinMs,
              entry.positionMs < track.durationMs - Self.longSongEndMarginMs else { return 0 }
        return entry.positionMs
    }

    private func forgetLongSongPosition(_ track: Track) {
        guard longSongPositions.removeValue(forKey: track.id) != nil else { return }
        saveLongSongPositions()
    }

    private func loadLongSongPositions() {
        guard let longSongsURL,
              let data = try? Data(contentsOf: longSongsURL),
              let decoded = try? JSONDecoder().decode([String: LongSongEntry].self, from: data) else { return }
        longSongPositions = decoded
    }

    private func saveLongSongPositions() {
        guard let longSongsURL else { return }
        if longSongPositions.isEmpty {
            try? FileManager.default.removeItem(at: longSongsURL)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(longSongPositions) else { return }
        try? FileManager.default.createDirectory(at: longSongsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: longSongsURL, options: .atomic)
    }

    // MARK: Autoplay refill

    private func refill() {
        guard autoplay, !sleepTimer.running, fillingTask == nil, queue.repeatMode == .off,
              queue.upcoming.count < 2, let current, current.videoID != nil else { return }
        let heard = Set((queue.history + queue.upNext).map(\.trackID) + [current.id])
        fillingTask = Task { [weak self, radioProvider] in
            let more = (try? await radioProvider(current, heard)) ?? []
            guard let self else { return }
            self.fillingTask = nil
            // Something else was chosen meanwhile: these would not go with it.
            guard self.current?.id == current.id else { return self.refill() }
            guard self.autoplay, !self.sleepTimer.running, self.queue.repeatMode == .off,
                  self.queue.upcoming.count < 2 else { return }
            let queued = Set(self.queue.upNext.map(\.trackID))
            let fresh = more.filter { !queued.contains($0.id) }
            self.remember(fresh)
            self.queue.extend(fresh.map(\.id))
            if self.loaded { self.preloadNext() }
        }
    }

    public func waitForRefill() async { await fillingTask?.value }
    public func waitForLoad() async {
        // A retry replaces the task being waited for.
        while state == .loading, let task = loadingTask { await task.value }
    }
}
