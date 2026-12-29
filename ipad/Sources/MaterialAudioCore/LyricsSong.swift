// SPDX-License-Identifier: GPL-3.0-or-later
// Lyrics state for the playing song, per-song delay, local attachment, preview
// overlay, readings/translations, and queue lookahead prefetch.
import Foundation
import Observation

public struct ExternalLyricsQuery: Equatable, Sendable {
    public struct KnownLine: Equatable, Sendable {
        public var text: String
        public var startMs: Int
        public init(text: String, startMs: Int) {
            self.text = text
            self.startMs = startMs
        }
    }

    public var title: String
    public var artist: String
    public var album: String?
    public var durationMs: Int
    public var providers: [String]
    public var videoID: String?
    public var knownLines: [KnownLine]?
    public var knownTimed: Bool

    public init(title: String, artist: String, album: String? = nil, durationMs: Int,
                providers: [String], videoID: String? = nil,
                knownLines: [KnownLine]? = nil, knownTimed: Bool = false) {
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.providers = providers
        self.videoID = videoID
        self.knownLines = knownLines
        self.knownTimed = knownTimed
    }

    func jsonObject(operation: String) -> [String: Any] {
        var body: [String: Any] = [
            "operation": operation,
            "title": title,
            "artist": artist,
            "durationMs": durationMs,
            "providers": providers,
        ]
        if let album { body["album"] = album }
        if let videoID { body["videoId"] = videoID }
        if let knownLines {
            body["known"] = [
                "timed": knownTimed,
                "lines": knownLines.map { ["text": $0.text, "startMs": $0.startMs] as [String: Any] },
            ] as [String: Any]
        }
        return body
    }
}

/// Fetches native YouTube Music lyrics, external fallback lyrics, candidate lists,
/// and opt-in online lyrics translations.
public protocol LyricsProviderClient: Sendable {
    func youtubeLyrics(videoID: String) async throws -> String
    /// The captions of a podcast's episode, in the shape of `youtubeLyrics`.
    func episodeCaptions(videoID: String) async throws -> String
    func externalLyrics(query: ExternalLyricsQuery) async throws -> String
    func lyricsCandidates(query: ExternalLyricsQuery) async throws -> String
    func translateLyrics(lines: [String], targetLanguage: String, sourceLanguage: String) async throws -> [String]
}

public extension LyricsProviderClient {
    func episodeCaptions(videoID: String) async throws -> String {
        throw URLError(.unsupportedURL)
    }

    func translateLyrics(lines: [String], targetLanguage: String, sourceLanguage: String) async throws -> [String] {
        throw URLError(.unsupportedURL)
    }
}

/// Bridges `LyricsProviderClient` to `CoreBridge.request(_:)` (or any closure).
public struct CoreLyricsProviderClient: LyricsProviderClient {
    private let send: @Sendable ([String: Any]) async throws -> String

    public init(send: @escaping @Sendable ([String: Any]) async throws -> String) {
        self.send = send
    }

    public init(bridge: CoreBridge) {
        self.send = { try await bridge.request($0) }
    }

    public func youtubeLyrics(videoID: String) async throws -> String {
        try await send(["operation": "lyrics", "id": videoID])
    }

    public func episodeCaptions(videoID: String) async throws -> String {
        try await send(["operation": "captions", "id": videoID])
    }

    public func externalLyrics(query: ExternalLyricsQuery) async throws -> String {
        try await send(query.jsonObject(operation: "fallback_lyrics"))
    }

    public func lyricsCandidates(query: ExternalLyricsQuery) async throws -> String {
        try await send(query.jsonObject(operation: "lyrics_candidates"))
    }

    public func translateLyrics(lines: [String], targetLanguage: String, sourceLanguage: String) async throws -> [String] {
        var body: [String: Any] = [
            "operation": "translate_lyrics",
            "lines": lines,
            "to": targetLanguage,
        ]
        if !sourceLanguage.isEmpty { body["from"] = sourceLanguage }
        let reply = try await send(body)
        guard let obj = try? JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any],
              let items = obj["translations"] as? [String],
              items.count == lines.count else {
            throw CoreError("invalid translation reply")
        }
        return items
    }
}

/// Lyrics for the currently playing song, matching `contract.md` §4 and PC `PlaybackController`.
@MainActor
@Observable
public final class SongLyrics {
    public struct Ruby: Codable, Equatable, Hashable, Sendable {
        public var at: Int
        public var length: Int
        public var kana: String

        public init(at: Int, length: Int, kana: String) {
            self.at = at
            self.length = length
            self.kana = kana
        }
    }

    public struct Reading: Codable, Equatable, Hashable, Sendable {
        public var romaji: String
        public var ruby: [Ruby]

        public init(romaji: String = "", ruby: [Ruby] = []) {
            self.romaji = romaji
            self.ruby = ruby
        }
    }

    public enum TimingOrigin: Equatable, Sendable {
        case manual
        case automatic
    }

    public struct PreparedEntry: Equatable, Sendable {
        public var track: Track
        public var lyrics: Lyrics
    }

    public struct LookupStatus: Equatable, Sendable {
        public enum State: Equatable, Sendable {
            case waiting, fetching, retrying, missing, failed, saved, ready
        }
        public var track: Track
        public var state: State
    }

    // MARK: Public observed state (contract.md §4)

    public private(set) var shown: Lyrics?
    public var lines: [LyricLine] { shown?.lines ?? [] }
    public var has: Bool { shown != nil }
    public var synchronized: Bool { shown?.synchronized ?? false }
    public private(set) var loading = false
    public var awaitsPlay: Bool { currentTrack != nil && shown == nil && !loading && message.isEmpty }
    public private(set) var message = ""
    public var provider: String { shown?.provider ?? "" }
    public var originalVersion: Bool { shown?.originalVersion ?? false }
    public private(set) var translations: [String] = []
    public private(set) var readings: [Reading] = []

    public private(set) var activeIndex = -1
    public private(set) var sungRange: ClosedRange<Int>?
    public var firstSung: Int { sungRange?.lowerBound ?? -1 }
    public var lastSung: Int { sungRange?.upperBound ?? -1 }
    public private(set) var activeWord = -1

    public var delayMs: Int {
        get { storedDelayMs }
        set { setDelayMs(newValue) }
    }
    public var offsetMs: Int { storedDelayMs + settings.lyricsGlobalOffsetMs }

    public var canAttach: Bool { currentTrack != nil && !loading }
    public private(set) var hasLocal = false
    public var previewing: Bool { behindPreview != nil }

    // MARK: Internal / AI coordination state

    public private(set) var currentTrack: Track?
    public private(set) var timingOrigin: TimingOrigin = .manual
    public var source: Lyrics? { behindPreview ?? shown }
    public private(set) var pending = false
    public private(set) var requestFailed = false
    public private(set) var retrying = false
    public private(set) var prepared: [PreparedEntry] = []
    public private(set) var lookups: [LookupStatus] = []
    public private(set) var isPlaying = false
    public private(set) var isTrackLoading = false
    public private(set) var liveDurationMs = 0
    public private(set) var viewed = false

    public var lyricsPreparationSuspended: Bool {
        settings.lyricsTimingMode == .visible && !viewed
    }

    public let store: LyricsStore
    @ObservationIgnored public var onChanged: (() -> Void)?
    @ObservationIgnored public var onDelayChanged: (() -> Void)?
    @ObservationIgnored public var onPreparedChanged: (() -> Void)?
    @ObservationIgnored public var onDurationChanged: (() -> Void)?
    @ObservationIgnored public var onTrackChanged: (() -> Void)?
    @ObservationIgnored public var onPlaybackStateChanged: (() -> Void)?

    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let providerClient: LyricsProviderClient
    @ObservationIgnored private let exactPositionProvider: @MainActor () -> Double
    @ObservationIgnored private let seekHandler: @MainActor (Int) -> Void
    @ObservationIgnored private let fileURLProvider: @MainActor (Track) -> URL?
    @ObservationIgnored private let embeddedLyricsReader: @Sendable (URL) -> String?
    @ObservationIgnored private let offline: Offline?
    @ObservationIgnored private let reportError: @MainActor (String) -> Void

    private var storedDelayMs = 0
    @ObservationIgnored private var livePositionMs = 0
    private var behindPreview: Lyrics?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    @ObservationIgnored private var prefetchKeys: [String] = []
    @ObservationIgnored private var loadGeneration: UInt64 = 0
    @ObservationIgnored private var upcomingWindow: [Track] = []
    /// The other sources go by the length, which was not known yet.
    @ObservationIgnored private var awaitsDuration = false
    @ObservationIgnored private var pruned = false
    /// For tests.
    @ObservationIgnored var retryDelay: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) }

    public init(settings: Settings,
                store: LyricsStore,
                providerClient: LyricsProviderClient,
                exactPositionMs: @escaping @MainActor () -> Double = { 0 },
                seek: @escaping @MainActor (Int) -> Void = { _ in },
                fileURL: @escaping @MainActor (Track) -> URL? = { _ in nil },
                embeddedLyrics: @escaping @Sendable (URL) -> String? = { _ in nil },
                offline: Offline? = nil,
                reportError: @escaping @MainActor (String) -> Void = { _ in }) {
        self.settings = settings
        self.store = store
        self.providerClient = providerClient
        self.exactPositionProvider = exactPositionMs
        self.seekHandler = seek
        self.fileURLProvider = fileURL
        self.embeddedLyricsReader = embeddedLyrics
        self.offline = offline
        self.reportError = reportError
    }

    // MARK: Playhead & seek

    public func playheadMs() -> Double {
        exactPositionProvider() - Double(offsetMs)
    }

    public func lineText(atMs ms: Int) -> String {
        guard let shown, shown.synchronized,
              let index = shown.lineIndex(at: ms - offsetMs),
              shown.lines.indices.contains(index) else { return "" }
        return Lyrics.simplified(shown.lines[index].text)
    }

    public func seek(toLine index: Int) {
        guard let shown, shown.synchronized, shown.lines.indices.contains(index) else { return }
        seekHandler(max(0, shown.lines[index].startMs + offsetMs))
    }

    // MARK: Per-song delay

    public func hasManualDelay(for track: Track) -> Bool {
        store.hasManualDelay(for: track.id)
    }

    private func restoreDelay() {
        let next = currentTrack.map { store.delayMs(for: $0.id) } ?? 0
        if storedDelayMs != next {
            storedDelayMs = next
            onDelayChanged?()
        }
    }

    private func setDelayMs(_ value: Int) {
        let clamped = min(max(value, -LyricsStore.maxOffsetMs), LyricsStore.maxOffsetMs)
        let overrideAutomatic = previewing && timingOrigin == .automatic && clamped != 0
        if !previewing || overrideAutomatic, let track = currentTrack {
            store.setDelayMs(clamped, for: track.id)
        }
        if overrideAutomatic {
            endPreview()
            return
        }
        guard storedDelayMs != clamped else { return }
        storedDelayMs = clamped
        updateActiveLine()
        onDelayChanged?()
    }

    // MARK: Playback & lifecycle integration

    public func trackChanged(to track: Track?, durationMs: Int = 0, startLoading: Bool = true) {
        let changed = currentTrack?.id != track?.id
        currentTrack = track
        liveDurationMs = durationMs > 0 ? durationMs : (track?.durationMs ?? 0)
        livePositionMs = 0
        behindPreview = nil
        translations = []
        readings = []
        if changed { onTrackChanged?() }
        guard let track else {
            cancelLoad()
            cancelPrefetch()
            shown = nil
            hasLocal = false
            loading = false
            pending = false
            requestFailed = false
            retrying = false
            message = ""
            storedDelayMs = 0
            updateActiveLine()
            onChanged?()
            return
        }
        restoreDelay()
        if startLoading {
            reload()
        } else {
            cancelLoad()
            shown = nil
            hasLocal = store.hasLocalLyrics(for: track.id)
            loading = false
            pending = false
            message = ""
            updateActiveLine()
            onChanged?()
        }
    }

    public func playbackUpdated(positionMs: Int, durationMs: Int, playing: Bool, loading trackLoading: Bool,
                                upcoming: [Track] = []) {
        let durationChanged = durationMs > 0 && durationMs != liveDurationMs
        if durationMs > 0 { liveDurationMs = durationMs }
        livePositionMs = positionMs
        let playStateChanged = playing != isPlaying || trackLoading != isTrackLoading
        isPlaying = playing
        isTrackLoading = trackLoading
        upcomingWindow = upcoming
        updateActiveLine()
        if playing && awaitsPlay { reload() }
        if liveDurationMs > 0 && awaitsDuration && !loading && !pending && !synchronized && !hasLocal && !previewing {
            awaitsDuration = false
            if settings.externalLyricsEnabled { reload() }
        }
        if durationChanged { onDurationChanged?() }
        if playStateChanged {
            onPlaybackStateChanged?()
            prefetchNext()
        } else if playing && !trackLoading {
            prefetchNext()
        }
    }

    public func setViewed(_ isViewed: Bool) {
        guard viewed != isViewed else { return }
        viewed = isViewed
        prefetchNext()
    }

    public func settingsChanged() {
        updateActiveLine()
        if currentTrack != nil {
            reload()
        }
    }

    public func refreshPrefetch() {
        prefetchNext()
    }

    public func updateActiveLine() {
        let pos = livePositionMs - offsetMs
        let index = shown?.lineIndex(at: pos) ?? -1
        let range = index >= 0 ? shown?.sungLines(index: index, at: pos) : nil
        let word = index >= 0 ? (shown?.wordIndex(line: index, at: pos) ?? -1) : -1
        if activeIndex != index { activeIndex = index }
        if sungRange != range { sungRange = range }
        if activeWord != word { activeWord = word }
    }

    // MARK: Readings & translations

    public func setReadings(_ next: [Reading]) {
        if readings != next { readings = next }
    }

    public func setTranslations(_ next: [String]) {
        if translations != next { translations = next }
    }

    public func setTranslation(at index: Int, _ text: String) {
        guard lines.indices.contains(index) else { return }
        if translations.count != lines.count {
            translations = Array(repeating: "", count: lines.count)
        }
        if translations[index] != text {
            translations[index] = text
        }
    }

    // MARK: Attach / Detach / Use / Preview / Keep

    @discardableResult
    public func attach(file url: URL) -> Bool {
        guard canAttach, let track = currentTrack else { return false }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= Lyrics.sidecarLimit,
              let data = try? Data(contentsOf: url) else {
            reportError(tr("The lyrics file could not be read."))
            return false
        }
        let ext = url.pathExtension.lowercased()
        let isTtml = ext == "ttml" || ext == "xml"
        let text = String(decoding: data, as: UTF8.self)
        let parsed = isTtml ? Lyrics.fromTtml(text) : Lyrics.fromLrc(text, durationMs: effectiveDuration(for: track))
        guard let parsed, !parsed.lines.isEmpty else {
            reportError(tr("That file has no lyrics Swiftify can read (LRC or TTML)."))
            return false
        }
        guard store.saveAttachedLyrics(data, ttml: isTtml, for: track) else {
            reportError(tr("The lyrics file could not be saved."))
            return false
        }
        store.forgetCached(trackID: track.id)
        reload()
        return true
    }

    public func detachLocal() {
        guard let track = currentTrack else { return }
        store.removeLocalLyrics(for: track.id)
        try? store.update(track.id) { $0.userText = nil }
        store.forgetCached(trackID: track.id)
        behindPreview = nil
        reload()
    }

    @discardableResult
    public func use(_ lyrics: Lyrics) -> Bool {
        guard canAttach, let track = currentTrack else { return false }
        let saved: Bool
        if lyrics.synchronized, let ttml = lyrics.toTtml() {
            saved = store.saveAttachedLyrics(ttml, ttml: true, for: track)
        } else {
            let plain = Data(lyrics.lines.filter { !$0.rest }.map(\.text).joined(separator: "\n").utf8)
            saved = store.saveAttachedLyrics(plain, ttml: false, for: track)
        }
        guard saved else {
            reportError(tr("The lyrics file could not be saved."))
            return false
        }
        store.forgetCached(trackID: track.id)
        behindPreview = nil
        reload()
        return true
    }

    public func preview(_ lyrics: Lyrics, origin: TimingOrigin = .manual) {
        guard shown != nil else { return }
        timingOrigin = origin
        if behindPreview == nil { behindPreview = shown }
        shown = lyrics
        setDelayMs(0)
        translations = []
        readings = []
        updateActiveLine()
        onChanged?()
    }

    public func endPreview() {
        guard let original = behindPreview else { return }
        behindPreview = nil
        shown = original
        translations = []
        readings = []
        restoreDelay()
        updateActiveLine()
        onChanged?()
    }

    public func keptLyrics(for track: Track) -> Data? {
        store.keptLyrics(for: track.id)
    }

    @discardableResult
    public func keepLyrics(_ ttml: Data?, for track: Track) -> Bool {
        guard store.saveKeptLyrics(ttml, for: track) else { return false }
        store.forgetCached(trackID: track.id)
        if currentTrack?.id == track.id {
            behindPreview = nil
            reload()
        }
        return true
    }

    public func reload() {
        cancelLoad()
        guard let track = currentTrack else { return }
        loadGeneration &+= 1
        let ticket = loadGeneration
        behindPreview = nil
        shown = nil
        translations = []
        readings = []
        message = ""
        requestFailed = false
        retrying = false
        awaitsDuration = false
        hasLocal = store.hasLocalLyrics(for: track.id)
        loading = true
        pending = true
        updateActiveLine()
        onChanged?()

        loadTask = Task { [weak self] in
            await self?.runLoad(track: track, ticket: ticket)
        }
    }

    public func waitForLoad() async {
        await loadTask?.value
    }

    public func waitForPrefetch() async {
        await prefetchTask?.value
    }

    private func cancelLoad() {
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
    }

    private func cancelPrefetch() {
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetchKeys = []
        if !prepared.isEmpty || !lookups.isEmpty {
            prepared = []
            lookups = []
            onPreparedChanged?()
        }
    }

    private func effectiveDuration(for track: Track) -> Int {
        if currentTrack?.id == track.id, liveDurationMs > 0 { return liveDurationMs }
        return track.durationMs
    }

    private func activeProviders(for track: Track) -> [String] {
        // An episode has its video's captions, and no song's lyrics.
        guard settings.externalLyricsEnabled, !track.isPodcastEpisode else { return [] }
        if track.isLocalFile && !settings.externalLyricsForFiles { return [] }
        return settings.activeExternalLyricsProviders
    }

    private func cacheKey(for track: Track, providers: [String], durationMs: Int) -> String {
        if track.isPodcastEpisode { return "\(track.id)|captions" }
        return "\(track.id)|\(providers.joined(separator: ","))|\(settings.wordLyrics ? "w" : "l")|\(durationMs)"
    }

    private struct FetchOutcome {
        var lyrics: Lyrics?
        var fromExternal = false
        var reply = ""
        var durationMs = 0
        var settled = true
        /// a trouble that may be over in a moment
        var retryable = false

        mutating func failed(_ error: Error) {
            retryable = (settled || retryable) && (error as? CoreError)?.catalogError == .unreachable
            settled = false
        }
    }

    private func cached(_ key: String, trackID: String, durationMs: Int) -> FetchOutcome? {
        guard let kept = store.loadCached(key: key, trackID: trackID) else { return nil }
        let total = max(durationMs, kept.durationMs)
        let found = kept.fromExternal ? Lyrics.fromLrclib(Data(kept.reply.utf8), durationMs: total)
            : Lyrics.fromYoutubeMusic(Data(kept.reply.utf8))
        // The poorer they are, the sooner there may be better ones.
        let hours: Double
        if let found, found.synchronized {
            hours = found.lines.contains { $0.words.count > 1 } ? 60 * 24 : 7 * 24
        } else {
            hours = found == nil ? 12 : 2 * 24
        }
        guard Date().timeIntervalSince1970 - kept.cachedAt <= hours * 3600 else { return nil }
        return FetchOutcome(lyrics: found, fromExternal: kept.fromExternal, reply: kept.reply, durationMs: total)
    }

    /// What is kept with a song that is kept offline. Those of other sources
    /// only show while these are wanted.
    private func keptOffline(_ track: Track, providers: [String], durationMs: Int) async -> FetchOutcome? {
        guard let offline, let kept = await offline.lyrics(of: track), !(kept.fromExternal && providers.isEmpty) else { return nil }
        let total = durationMs > 0 ? durationMs : kept.durationMs
        guard let found = kept.fromExternal ? Lyrics.fromLrclib(Data(kept.reply.utf8), durationMs: total)
            : Lyrics.fromYoutubeMusic(Data(kept.reply.utf8)) else { return nil }
        return FetchOutcome(lyrics: found, fromExternal: kept.fromExternal, reply: kept.reply, durationMs: total)
    }

    /// Found at last, they are there the next time without a network.
    private func keepOffline(_ outcome: FetchOutcome, track: Track) {
        guard outcome.lyrics != nil else { return }
        offline?.keep(Offline.KeptLyrics(reply: outcome.reply, fromExternal: outcome.fromExternal,
                                         durationMs: outcome.durationMs), of: track)
    }

    /// Not what a source that failed left to be desired: the next lookup seeks
    /// better ones. A song without any is not asked about each time it plays.
    private func remember(_ outcome: FetchOutcome, track: Track, providers: [String]) {
        guard outcome.settled else { return }
        if !pruned {
            pruned = true
            Task.detached(priority: .utility) { [store] in store.pruneCache() }
        }
        let none = outcome.lyrics == nil
        store.saveCached(LyricsStore.CachedEntry(
            key: cacheKey(for: track, providers: providers, durationMs: outcome.durationMs), track: track,
            reply: none ? "{}" : outcome.reply, fromExternal: none || outcome.fromExternal, durationMs: outcome.durationMs
        ))
    }

    private func runLoad(track: Track, ticket: UInt64) async {
        func isStale() -> Bool { Task.isCancelled || loadGeneration != ticket || currentTrack?.id != track.id }
        let duration = effectiveDuration(for: track)
        let providers = activeProviders(for: track)

        // 1. Saved / attached lyrics for this song always win.
        if var local = store.loadLocalLyrics(for: track.id) {
            if isStale() { return }
            local.markRests(durationMs: max(0, duration))
            applyLoaded(local, isLocal: true, failed: false)
            prefetchNext()
            return
        }
        // Legacy userText fallback (from pre-rebuild iPad records).
        if let legacyText = store.record(for: track.id).userText,
           var parsed = Lyrics.parse(legacyText, durationMs: duration) {
            if isStale() { return }
            parsed.markRests(durationMs: max(0, duration))
            applyLoaded(parsed, isLocal: true, failed: false)
            prefetchNext()
            return
        }

        // 2. Local file sidecar / embedded lyrics.
        var embedded: Lyrics?
        if track.isLocalFile, let file = fileURLProvider(track) {
            if let sidecar = Self.sidecarBeside(file, durationMs: duration) {
                if isStale() { return }
                var found = sidecar
                found.markRests(durationMs: max(0, duration))
                applyLoaded(found, isLocal: false, failed: false)
                prefetchNext()
                return
            }
            let raw = await Task.detached(priority: .utility) { [embeddedLyricsReader] in
                embeddedLyricsReader(file)
            }.value
            if isStale() { return }
            if let raw {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                var parsed = trimmed.hasPrefix("<") ? Lyrics.fromTtml(raw) : Lyrics.fromLrc(raw, durationMs: duration)
                parsed?.provider = Lyrics.musicFileProvider
                embedded = parsed
                if let parsed, parsed.synchronized || providers.isEmpty {
                    var ready = parsed
                    ready.markRests(durationMs: max(0, duration))
                    applyLoaded(ready, isLocal: false, failed: false)
                    prefetchNext()
                    return
                }
            }
        }

        // 3. Cached or remote YouTube Music + external sources.
        var shownEarly = false
        var outcome = FetchOutcome(durationMs: duration)
        if !track.isLocalFile || !providers.isEmpty {
            let key = cacheKey(for: track, providers: providers, durationMs: duration)
            if let kept = cached(key, trackID: track.id, durationMs: duration) {
                outcome = kept
            } else if let kept = await keptOffline(track, providers: providers, durationMs: duration),
                      kept.lyrics?.synchronized == true {
                // The song plays with no network, and so do its lyrics.
                outcome = kept
            } else {
                if isStale() { return }
                outcome = await fetchRemote(track: track, durationMs: duration, providers: providers, early: { [weak self] earlyLyrics in
                    guard let self, !isStale() else { return }
                    shownEarly = true
                    var ready = earlyLyrics
                    if !track.isPodcastEpisode { ready.markRests(durationMs: max(0, duration)) }
                    self.applyLoaded(ready, isLocal: false, failed: false, stillPending: true)
                })
                if isStale() { return }
                if outcome.retryable && outcome.lyrics == nil && embedded == nil && settings.lyricsTimingMode != .off {
                    retrying = true
                    onPreparedChanged?()
                    try? await retryDelay()
                    if isStale() { return }
                    retrying = false
                    onPreparedChanged?()
                    if isPlaying && !isTrackLoading {
                        outcome = await fetchRemote(track: track, durationMs: duration, providers: providers, early: nil)
                        if isStale() { return }
                    }
                }
                remember(outcome, track: track, providers: providers)
                keepOffline(outcome, track: track)
                if outcome.lyrics == nil, let kept = await keptOffline(track, providers: providers, durationMs: duration) {
                    outcome = kept
                }
                if isStale() { return }
            }
            awaitsDuration = outcome.durationMs <= 0 && !providers.isEmpty && outcome.lyrics?.synchronized != true
            if let embedded, outcome.lyrics == nil || !(outcome.lyrics?.synchronized ?? false) {
                outcome.lyrics = embedded
                outcome.fromExternal = false
            }
        }
        if isStale() { return }

        pending = false
        if !shownEarly || (outcome.fromExternal && !previewing) {
            if var found = outcome.lyrics {
                if outcome.fromExternal { found.dropCredits(title: track.title, artists: track.artist) }
                // Silence between two sentences is no interlude.
                if !track.isPodcastEpisode {
                    found.markRests(durationMs: max(0, max(duration, outcome.durationMs)))
                }
                applyLoaded(found, isLocal: false, failed: false)
            } else {
                applyLoaded(nil, isLocal: false, failed: !outcome.settled)
            }
        } else {
            loading = false
            onPreparedChanged?()
        }
        prefetchNext()
    }

    private func fetchRemote(track: Track, durationMs: Int, providers: [String],
                             early: (@MainActor (Lyrics) -> Void)?) async -> FetchOutcome {
        var native: Lyrics?
        var found = FetchOutcome()

        if let videoID = track.videoID {
            do {
                let reply = track.isPodcastEpisode
                    ? try await providerClient.episodeCaptions(videoID: videoID)
                    : try await providerClient.youtubeLyrics(videoID: videoID)
                if let parsed = Lyrics.fromYoutubeMusic(Data(reply.utf8)) {
                    native = parsed
                    found.reply = reply
                    if parsed.language.isEmpty {
                        native?.language = Lyrics.languageOf(parsed.lines.map(\.text))
                    }
                    if let native { early?(native) }
                }
            } catch {
                found.failed(error)
            }
        }
        if Task.isCancelled { return FetchOutcome(settled: false) }
        found.lyrics = native
        // It may have become known meanwhile.
        let durationMs = durationMs > 0 || currentTrack?.id != track.id ? durationMs : liveDurationMs
        found.durationMs = durationMs

        let needsExternal = !providers.isEmpty && (
            native == nil
            || !(native?.synchronized ?? false)
            || (settings.wordLyrics && native?.timing != .word)
        )
        if needsExternal && !track.title.isEmpty && !track.artist.isEmpty
            && (durationMs > 0 || (track.videoID != nil && native?.synchronized != true)) {
            let knownLines = native?.lines.filter { !$0.rest }.map {
                ExternalLyricsQuery.KnownLine(text: $0.text, startMs: $0.startMs)
            }
            let query = ExternalLyricsQuery(
                title: track.title,
                artist: track.artist,
                album: track.album,
                durationMs: durationMs,
                providers: providers,
                videoID: track.videoID,
                knownLines: knownLines,
                knownTimed: native?.synchronized ?? false
            )
            do {
                let reply = try await providerClient.externalLyrics(query: query)
                if var external = Lyrics.fromLrclib(Data(reply.utf8), durationMs: durationMs) {
                    if external.language.isEmpty {
                        external.language = Lyrics.languageOf(external.lines.map(\.text))
                    }
                    let replacesNative = native == nil
                        || (external.synchronized && (!(native?.synchronized ?? false) || (settings.wordLyrics && external.timing == .word)))
                    if replacesNative {
                        found.lyrics = external
                        found.fromExternal = true
                        found.reply = reply
                    }
                }
            } catch {
                found.failed(error)
            }
        }
        return found
    }

    private func applyLoaded(_ lyrics: Lyrics?, isLocal: Bool, failed: Bool, stillPending: Bool = false) {
        loading = false
        pending = stillPending
        requestFailed = failed && lyrics == nil
        hasLocal = isLocal || (currentTrack.map { store.hasLocalLyrics(for: $0.id) } ?? false)
        if var lyrics {
            if lyrics.language.isEmpty {
                lyrics.language = Lyrics.languageOf(lyrics.lines.map(\.text))
            }
            shown = lyrics
            message = ""
        } else {
            shown = nil
            message = currentTrack?.isPodcastEpisode == true
                ? tr("This episode has no captions.") : tr("i guess bro")
        }
        translations = []
        readings = []
        updateActiveLine()
        onChanged?()
    }

    private func prefetchNext() {
        let count = settings.lyricsLookahead
        let automatic = settings.lyricsTimingMode != .off
        guard count > 0, !lyricsPreparationSuspended, isPlaying, !isTrackLoading,
              !pending, currentTrack != nil else {
            if !automatic || !isPlaying { cancelPrefetch() }
            return
        }
        guard automatic || (settings.externalLyricsEnabled && !settings.activeExternalLyricsProviders.isEmpty) else {
            cancelPrefetch()
            return
        }
        var seen = Set([currentTrack!.id])
        var window: [Track] = []
        for track in upcomingWindow where window.count < count {
            guard track.durationMs > 0, !track.isPodcastEpisode, seen.insert(track.id).inserted else { continue }
            window.append(track)
        }
        let keys = window.map { "\($0.id)|\($0.durationMs)" }
        if keys == prefetchKeys { return }
        if window.isEmpty {
            cancelPrefetch()
            return
        }
        prefetchTask?.cancel()
        prefetchKeys = keys
        let existingPrepared = Dictionary(uniqueKeysWithValues: prepared.map { ("\($0.track.id)|\($0.track.durationMs)", $0) })
        prepared = []
        lookups = []
        var missing: [Track] = []
        for (i, track) in window.enumerated() {
            if let kept = existingPrepared[keys[i]] {
                prepared.append(kept)
                lookups.append(LookupStatus(track: track, state: .ready))
            } else {
                lookups.append(LookupStatus(track: track, state: .waiting))
                missing.append(track)
            }
        }
        onPreparedChanged?()
        guard !missing.isEmpty else { return }
        prefetchTask = Task { [weak self] in
            await self?.runPrefetch(missing)
        }
    }

    private func runPrefetch(_ tracks: [Track], again: Bool = false) async {
        var later: [Track] = []
        for track in tracks {
            if Task.isCancelled { return }
            updateLookup(trackID: track.id, state: .fetching)
            if store.hasLocalLyrics(for: track.id) {
                updateLookup(trackID: track.id, state: .saved)
                continue
            }
            let providers = activeProviders(for: track)
            var found: Lyrics?
            var inside: Lyrics?
            var outcome = FetchOutcome()
            if track.isLocalFile, let file = fileURLProvider(track) {
                found = Self.sidecarBeside(file, durationMs: track.durationMs)
                if found == nil {
                    let raw = await Task.detached(priority: .utility) { [embeddedLyricsReader] in
                        embeddedLyricsReader(file)
                    }.value
                    if Task.isCancelled { return }
                    if let raw {
                        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        inside = trimmed.hasPrefix("<") ? Lyrics.fromTtml(raw) : Lyrics.fromLrc(raw, durationMs: track.durationMs)
                        inside?.provider = Lyrics.musicFileProvider
                        if inside?.synchronized == true || providers.isEmpty { found = inside }
                    }
                }
            }
            if found == nil && (!track.isLocalFile || !providers.isEmpty) {
                let key = cacheKey(for: track, providers: providers, durationMs: track.durationMs)
                if let kept = cached(key, trackID: track.id, durationMs: track.durationMs) {
                    outcome = kept
                } else if let kept = await keptOffline(track, providers: providers, durationMs: track.durationMs),
                          kept.lyrics?.synchronized == true {
                    outcome = kept
                } else {
                    outcome = await fetchRemote(track: track, durationMs: track.durationMs,
                                                providers: providers, early: nil)
                    if Task.isCancelled { return }
                    remember(outcome, track: track, providers: providers)
                    keepOffline(outcome, track: track)
                    if outcome.lyrics == nil, let kept = await keptOffline(track, providers: providers, durationMs: track.durationMs) {
                        outcome = kept
                    }
                }
                if let inside, outcome.lyrics?.synchronized != true {
                    outcome.lyrics = inside
                    outcome.fromExternal = false
                }
                found = outcome.lyrics
            }
            guard var ready = found else {
                if outcome.retryable && !again && settings.lyricsTimingMode != .off {
                    later.append(track)
                    updateLookup(trackID: track.id, state: .retrying)
                } else {
                    updateLookup(trackID: track.id, state: outcome.settled ? .missing : .failed)
                }
                continue
            }
            if outcome.fromExternal { ready.dropCredits(title: track.title, artists: track.artist) }
            if ready.language.isEmpty { ready.language = Lyrics.languageOf(ready.lines.map(\.text)) }
            ready.markRests(durationMs: max(0, track.durationMs))
            prepared.append(PreparedEntry(track: track, lyrics: ready))
            // One tried again comes after songs that follow it.
            let place = Dictionary(prefetchKeys.enumerated().map { ($1, $0) }, uniquingKeysWith: { $1 })
            prepared.sort {
                place["\($0.track.id)|\($0.track.durationMs)", default: .max] < place["\($1.track.id)|\($1.track.durationMs)", default: .max]
            }
            updateLookup(trackID: track.id, state: .ready)
        }
        // The rest of the window goes before the one more try.
        guard !later.isEmpty, (try? await retryDelay()) != nil else { return }
        await runPrefetch(later, again: true)
    }

    private func updateLookup(trackID: String, state: LookupStatus.State) {
        if let index = lookups.firstIndex(where: { $0.track.id == trackID }) {
            lookups[index].state = state
            onPreparedChanged?()
        }
    }

    private static func sidecarBeside(_ musicFile: URL, durationMs: Int) -> Lyrics? {
        let dir = musicFile.deletingLastPathComponent()
        let base = musicFile.deletingPathExtension().lastPathComponent
        for suffix in [".swiftify.ttml", ".lrc", ".LRC", ".Lrc", ".ttml", ".TTML"] {
            let candidate = dir.appendingPathComponent(base + suffix)
            guard let size = try? candidate.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size > 0, size <= Lyrics.sidecarLimit,
                  let data = try? Data(contentsOf: candidate) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            let parsed = suffix.lowercased().hasSuffix(".ttml")
                ? Lyrics.fromTtml(text) : Lyrics.fromLrc(text, durationMs: durationMs)
            if let parsed { return parsed }
        }
        return nil
    }
}
