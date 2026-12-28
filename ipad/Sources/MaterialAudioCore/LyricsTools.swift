// SPDX-License-Identifier: GPL-3.0-or-later
// Lyrics AI tools: on-device HuBERT v4 + PC SA01 timing routing, background
// preparation queue, preview/keep/discard/undo, furigana/romaji readings,
// Japanese kanji spelling check, and opt-in online lyrics translation.
// Matches PC `src/ai/LyricsTools.h` and `contract.md` §4.
import Foundation
import Observation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Extracts 16 kHz mono s16le PCM audio for lyric timing.
public protocol TimingAudioSource: Sendable {
    func pcm16kMono(for track: Track, file: URL?) async throws -> Data
}

/// Closure-backed `TimingAudioSource`.
public struct ClosureTimingAudioSource: TimingAudioSource {
    private let extract: @Sendable (Track, URL?) async throws -> Data
    public init(_ extract: @escaping @Sendable (Track, URL?) async throws -> Data) {
        self.extract = extract
    }
    public func pcm16kMono(for track: Track, file: URL?) async throws -> Data {
        try await extract(track, file)
    }
}

@MainActor
@Observable
public final class LyricsTools {
    public enum Job: Equatable, Sendable {
        case none
        case timing
        case translating
    }

    public struct TranslationLanguage: Identifiable, Equatable, Hashable, Sendable {
        public var id: String { code }
        public let code: String
        public let name: String

        public init(code: String, name: String) {
            self.code = code
            self.name = name
        }
    }

    public static let languages: [TranslationLanguage] = [
        TranslationLanguage(code: "ja", name: "日本語"),
        TranslationLanguage(code: "en", name: "English"),
        TranslationLanguage(code: "de", name: "Deutsch"),
        TranslationLanguage(code: "ru", name: "Русский"),
        TranslationLanguage(code: "ko", name: "한국어"),
        TranslationLanguage(code: "zh", name: "中文"),
        TranslationLanguage(code: "es", name: "Español"),
        TranslationLanguage(code: "fr", name: "Français"),
        TranslationLanguage(code: "it", name: "Italiano"),
        TranslationLanguage(code: "pt", name: "Português"),
        TranslationLanguage(code: "id", name: "Bahasa Indonesia"),
    ]

    private static let maxCachedTranslations = 1000
    private static let maxTranslationCacheBytes = 512 * 1024

    public static func isSupportedLanguage(_ code: String) -> Bool {
        languages.contains(where: { $0.code == code })
    }

    public struct Correction: Identifiable, Equatable, Hashable, Sendable {
        public var id: Int { row }
        public var row: Int
        public var before: String
        public var after: String

        public init(row: Int, before: String, after: String) {
            self.row = row
            self.before = before
            self.after = after
        }
    }

    public struct PreparationStatus: Identifiable, Equatable, Hashable, Sendable {
        public var id: String { track.id }
        public var track: Track
        public var state: String
        public var active: Bool

        public init(track: Track, state: String, active: Bool) {
            self.track = track
            self.state = state
            self.active = active
        }
    }

    public struct TimingBackend: Equatable, Sendable {
        public var model: String
        public var mode: String
        public var backend: String
        public var place: LyricsTimingPlace

        public init(model: String = "", mode: String = "", backend: String = "",
                    place: LyricsTimingPlace = .device) {
            self.model = model
            self.mode = mode
            self.backend = backend
            self.place = place
        }
    }

    // MARK: Public observed state (contract.md §4 + PC LyricsTools.h)

    public let available: Bool
    public var hasLyrics: Bool { lyrics.has }
    public private(set) var language = ""
    public var japanese: Bool { language == "ja" }
    public var alreadyTranslated: Bool { !language.isEmpty && language == translationLanguage }

    public private(set) var job: Job = .none
    public private(set) var progress: Double = 0
    public private(set) var error = ""
    public private(set) var outcome = ""
    /// The PC is asking its person whether it may time these lyrics.
    public private(set) var awaitingApproval = false

    public var place: LyricsTimingPlace? {
        resolvePlace(for: lyrics.source, durationMs: timingDuration).place
    }
    public var placeProblem: String {
        resolvePlace(for: lyrics.source, durationMs: timingDuration).problem
    }
    public private(set) var lastPlace: LyricsTimingPlace?
    public private(set) var timingBackend: TimingBackend?

    private var canOfferDeviceDownload: Bool {
        settings.lyricsTimingPlace != .pc
            && !timingModel.isReady
            && (lyrics.source.map { TimingPolicy.supportsDeviceJapanese($0) } ?? false)
    }
    /// Timing from scratch may have to go elsewhere than correcting does.
    public var canTimeAnew: Bool {
        timingEligible && resolvePlace(for: lyrics.source, durationMs: timingDuration, anew: true).place != nil
    }
    /// What this iPad would time the song with.
    public var deviceModelName: String {
        (lyrics.source.flatMap { deviceModel(for: $0) } ?? timingModel).name
    }
    public var canTime: Bool { timingEligible && (place != nil || canOfferDeviceDownload) }
    public var timingAbstained: Bool { timingEligible && place == nil && !canOfferDeviceDownload }
    public var previewing: Bool { lyrics.previewing }
    public var manualPreview: Bool { lyrics.previewing && automaticPreviewScope == nil }
    public var canUndo: Bool {
        guard let undoState, let track = lyrics.currentTrack else { return false }
        return undoState.track.id == track.id && !previewing
    }

    public private(set) var corrections: [Correction] = []
    public private(set) var correctionCount = 0
    public private(set) var preparationStatus: [PreparationStatus] = []

    public var reading: LyricsReading {
        get { settings.lyricsReading }
        set {
            guard settings.lyricsReading != newValue else { return }
            settings.lyricsReading = newValue
            showReadings()
            schedulePreparation()
        }
    }

    public var showsTranslation: Bool {
        get { settings.lyricsTranslation }
        set {
            guard settings.lyricsTranslation != newValue else { return }
            settings.lyricsTranslation = newValue
            translationRefused = ""
            showTranslations()
        }
    }

    public var translationLanguage: String {
        get {
            let chosen = settings.lyricsTranslationLanguage
            if Self.isSupportedLanguage(chosen) { return chosen }
            if Self.isSupportedLanguage(appLanguage) { return appLanguage }
            if Self.isSupportedLanguage(settings.language) { return settings.language }
            return Self.isSupportedLanguage(Strings.language) ? Strings.language : "en"
        }
        set {
            guard Self.isSupportedLanguage(newValue), newValue != translationLanguage else { return }
            settings.lyricsTranslationLanguage = newValue
            translationRefused = ""
            showTranslations()
        }
    }

    public func setAppLanguage(_ language: String) {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = String(trimmed.prefix(while: { $0 != "-" && $0 != "_" }))
        let code = String(base.prefix(2))
        guard appLanguage != code else { return }
        appLanguage = code
        showTranslations()
    }

    // MARK: Private state

    private struct UndoSnapshot {
        var track: Track
        var kept: Data?
        var delayMs: Int
    }

    private struct PreparedTiming {
        var durationMs: Int
        var lyrics: Lyrics
        var place: LyricsTimingPlace
    }

    private struct Attempt {
        var key: String
        var state: String
        var durationMs: Int
    }

    private struct Plan {
        var state: String
        var key = ""
        var place: LyricsTimingPlace?
    }

    @ObservationIgnored private let lyrics: SongLyrics
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let timingModel: TimingModel
    @ObservationIgnored private let latinTimingModel: TimingModel?
    @ObservationIgnored private let deviceTiming: DeviceTimingEngine
    @ObservationIgnored private let pcAligner: RemoteLyricsAligner
    /// Lyrics are not prepared on the PC before this, after it said no: as
    /// long as it says no by itself (src/audio/RemoteApproval.h).
    @ObservationIgnored private var pcRefusedUntil: Date?
    private static let pcRefusalSeconds: TimeInterval = 600
    @ObservationIgnored private let audioSource: TimingAudioSource
    @ObservationIgnored private let pcPairedProvider: @MainActor () -> Bool
    @ObservationIgnored private let pcEndpointProvider: @MainActor () async -> AlignEndpoint?
    @ObservationIgnored private let fileURLProvider: @MainActor (Track) -> URL?
    @ObservationIgnored private let providerClient: LyricsProviderClient?
    @ObservationIgnored private let translationCacheDirectory: URL?
    @ObservationIgnored private let prepareDebounceMs: Int

    @ObservationIgnored private var viewedIDs: Set<AnyHashable> = []
    private var appLanguage = ""
    private var observedLines: [String] = []
    @ObservationIgnored private var observedTrackID: String?
    private var undoState: UndoSnapshot?
    @ObservationIgnored private var delayBehindPreview = 0
    @ObservationIgnored private var correctedLines: [(row: Int, text: String)] = []
    @ObservationIgnored private var skipCurrent = false
    private var automaticPreviewScope: LyricsTimingScope?
    @ObservationIgnored private var activeTimingPlace: LyricsTimingPlace?
    @ObservationIgnored private var activeTimingAnew = false
    @ObservationIgnored private var inBackground = false
    @ObservationIgnored private var preparingPlace: LyricsTimingPlace?

    @ObservationIgnored private var hearingTask: Task<Void, Never>?
    @ObservationIgnored private var hearingGeneration: UInt64 = 0
    @ObservationIgnored private var readingTask: Task<Void, Never>?
    @ObservationIgnored private var readingsForKey = ""
    @ObservationIgnored private var readingsCache: [String: [SongLyrics.Reading]] = [:]
    @ObservationIgnored private var readingsCacheOrder: [String] = []
    @ObservationIgnored private var translationTask: Task<Void, Never>?
    @ObservationIgnored private var translationGeneration: UInt64 = 0
    @ObservationIgnored private var translationForKey = ""
    @ObservationIgnored private var translationRefused = ""
    @ObservationIgnored private var spellingTask: Task<Void, Never>?

    @ObservationIgnored private var prepareDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var prepareTask: Task<Void, Never>?
    @ObservationIgnored private var prepareGeneration: UInt64 = 0
    @ObservationIgnored private var preparingTrackID = ""
    @ObservationIgnored private var preparingKey = ""
    @ObservationIgnored private var preparingState = ""
    @ObservationIgnored private var preparingDuration = 0
    @ObservationIgnored private var previewKey = ""
    @ObservationIgnored private var previewDuration = 0
    @ObservationIgnored private var preparedCache: [String: PreparedTiming] = [:]
    @ObservationIgnored private var preparedCacheOrder: [String] = []
    @ObservationIgnored private var attempts: [String: Attempt] = [:]

    public init(lyrics: SongLyrics,
                settings: Settings,
                timingModel: TimingModel,
                latinTimingModel: TimingModel? = nil,
                deviceTiming: DeviceTimingEngine = DeviceTiming(),
                pcAligner: RemoteLyricsAligner,
                audioSource: TimingAudioSource,
                isPCPaired: @escaping @MainActor () -> Bool,
                pcEndpoint: @escaping @MainActor () async -> AlignEndpoint?,
                fileURL: @escaping @MainActor (Track) -> URL? = { _ in nil },
                providerClient: LyricsProviderClient? = nil,
                translationCacheDirectory: URL? = nil,
                available: Bool = true,
                prepareDebounceMs: Int = 400) {
        self.lyrics = lyrics
        self.settings = settings
        self.timingModel = timingModel
        self.latinTimingModel = latinTimingModel
        self.deviceTiming = deviceTiming
        self.pcAligner = pcAligner
        self.audioSource = audioSource
        self.pcPairedProvider = isPCPaired
        self.pcEndpointProvider = pcEndpoint
        self.fileURLProvider = fileURL
        self.providerClient = providerClient
        self.translationCacheDirectory = translationCacheDirectory
        self.available = available
        self.prepareDebounceMs = prepareDebounceMs

        attachCallbacks()
        look()
    }

    private func attachCallbacks() {
        let prevChanged = lyrics.onChanged
        lyrics.onChanged = { [weak self] in
            prevChanged?()
            self?.look()
        }
        let prevDelay = lyrics.onDelayChanged
        lyrics.onDelayChanged = { [weak self] in
            prevDelay?()
            self?.schedulePreparation()
        }
        let prevPrepared = lyrics.onPreparedChanged
        lyrics.onPreparedChanged = { [weak self] in
            prevPrepared?()
            self?.schedulePreparation()
        }
        let prevDuration = lyrics.onDurationChanged
        lyrics.onDurationChanged = { [weak self] in
            prevDuration?()
            self?.handleDurationChanged()
        }
        let prevPlay = lyrics.onPlaybackStateChanged
        lyrics.onPlaybackStateChanged = { [weak self] in
            prevPlay?()
            self?.schedulePreparation()
        }
        for model in [timingModel, latinTimingModel].compactMap({ $0 }) {
            let prevModel = model.onStateChanged
            model.onStateChanged = { [weak self] in
                prevModel?()
                self?.handleRoutingChanged()
            }
        }
    }

    // MARK: External notifications

    public func setViewed(_ viewerID: AnyHashable, _ viewed: Bool) {
        if viewed {
            guard viewedIDs.insert(viewerID).inserted else { return }
            if viewedIDs.count > 1 { return }
        } else {
            guard viewedIDs.remove(viewerID) != nil else { return }
            if !viewedIDs.isEmpty { return }
        }
        lyrics.setViewed(!viewedIDs.isEmpty)
        if !viewedIDs.isEmpty {
            showReadings()
            showTranslations()
        }
        if settings.lyricsTimingMode == .visible { schedulePreparation() }
    }

    public func setViewed(_ id: String, _ viewed: Bool) {
        setViewed(AnyHashable(id), viewed)
    }

    public func settingsChanged() {
        handleRoutingChanged()
        if settings.lyricsTimingMode == .off {
            stopPreparation()
        }
        if let activeScope = automaticPreviewScope,
           (settings.lyricsTimingMode == .off
            || (activeScope == .includeLineTiming && settings.lyricsTimingScope == .untimedOnly)) {
            discard()
            skipCurrent = false
        }
        showReadings()
        showTranslations()
        schedulePreparation()
    }

    public func pcLinkChanged() {
        handleRoutingChanged()
    }

    /// iPadOS ends an app that works its processor hard while another is in
    /// front, and the music with it: songs are not timed ahead on this iPad
    /// then. The PC may go on, and so does what the person started.
    public func setInBackground(_ background: Bool) {
        guard inBackground != background else { return }
        inBackground = background
        if background && preparingPlace == .device { stopPreparation() }
        schedulePreparation()
    }

    private func handleRoutingChanged() {
        if job == .timing,
           activeTimingPlace != resolvePlace(for: lyrics.source, durationMs: timingDuration,
                                             anew: activeTimingAnew).place {
            cancel()
        }
        if timingModel.isReady || latinTimingModel?.isReady == true {
            attempts = attempts.filter { $0.value.state != "weak" && $0.value.state != "disagree" && $0.value.state != "model" }
        }
        schedulePreparation()
    }

    private func handleDurationChanged() {
        guard let track = lyrics.currentTrack, let source = lyrics.source else { return }
        let duration = timingDuration
        if automaticPreviewScope != nil {
            let route = plan(track: track, lyrics: source, durationMs: duration, current: true)
            if route.key != previewKey || !TimingPolicy.closeDuration(previewDuration, duration)
                || (lyrics.shown.map { !TimingPolicy.fitsRecording($0, durationMs: duration) } ?? true) {
                discard()
                skipCurrent = false
            } else if !lyrics.hasManualDelay(for: track), var revised = lyrics.shown {
                revised.markRests(durationMs: max(0, duration))
                lyrics.preview(revised, origin: .automatic)
            }
        }
        schedulePreparation()
    }

    // MARK: Eligibility & Place Routing

    private var timingDuration: Int {
        if lyrics.liveDurationMs > 0 { return lyrics.liveDurationMs }
        return lyrics.currentTrack?.durationMs ?? 0
    }

    private var timingEligible: Bool {
        guard available, lyrics.has, lyrics.currentTrack != nil else { return false }
        let duration = timingDuration
        guard duration <= TimingPolicy.maxDurationMs else { return false }
        return observedLines.contains { line in line.utf16.contains { Letters.isLetterOrNumber($0) } }
    }

    /// The model of this iPad for these lyrics, there or not. MMS is asked for
    /// in the settings, as on the PC, and only corrects: what it makes of a
    /// whole song without any times is too far off (docs/ipad-app.md).
    private func deviceModel(for source: Lyrics, anew: Bool = false) -> TimingModel? {
        if TimingPolicy.supportsDeviceJapanese(source) { return timingModel }
        guard let latinTimingModel, settings.latinTimingModel, latinTimingModel.isReady,
              source.synchronized, !anew, TimingPolicy.supportsDeviceLatin(source) else { return nil }
        return latinTimingModel
    }

    private func resolvePlace(for source: Lyrics?, durationMs: Int,
                              anew: Bool = false) -> (place: LyricsTimingPlace?, problem: String) {
        guard available, let source,
              source.lines.contains(where: \.isSung) else {
            return (nil, "")
        }
        if durationMs > TimingPolicy.maxDurationMs {
            return (nil, tr("The song is too long for this."))
        }
        let supportsDevice = TimingPolicy.supportsDeviceJapanese(source)
        let deviceReady = deviceModel(for: source, anew: anew)?.isReady ?? false
        let pcReady = pcPairedProvider()

        /// Lyrics that MMS could correct if it were there and turned on
        var latinProblem: String? {
            guard let latinTimingModel, source.synchronized, !anew,
                  TimingPolicy.supportsDeviceLatin(source) else { return nil }
            return tr("Pair a PC, or turn on %1 in AI Settings to correct these lyrics on this iPad.",
                      latinTimingModel.name)
        }

        switch settings.lyricsTimingPlace {
        case .device:
            if deviceReady { return (.device, "") }
            if let latinProblem { return (nil, latinProblem) }
            if supportsDevice {
                return (nil, tr("Download %1 in AI Settings to time lyrics on this iPad.", timingModel.name))
            }
            return (nil, tr("On-device timing supports Japanese lyrics. Pair a PC for other languages."))
        case .pc:
            if pcReady { return (.pc, "") }
            return (nil, tr("Pair this iPad with the PC first."))
        case .automatic:
            if deviceReady { return (.device, "") }
            if pcReady { return (.pc, "") }
            if supportsDevice {
                return (nil, tr("Download %1 or pair a PC in AI Settings.", timingModel.name))
            }
            return (nil, latinProblem ?? tr("Pair a PC for non-Japanese lyrics."))
        }
    }

    // MARK: Observing current lyrics

    private func look() {
        let trackID = lyrics.currentTrack?.id
        if trackID != observedTrackID {
            stopPreparation()
            skipCurrent = false
            undoState = nil
            lastPlace = nil
            if !error.isEmpty || !outcome.isEmpty { dismiss() }
        }
        if !previewing { automaticPreviewScope = nil }
        observedTrackID = trackID

        let now = lyrics.lines.map(\.text)
        if now != observedLines {
            observedLines = now
            language = Lyrics.languageOf(now)
            spellingTask?.cancel()
            spellingTask = nil
            corrections = []
            correctedLines = []
            correctionCount = 0
        }
        if job == .timing && !previewing { cancel() }
        showReadings()
        showTranslations()
        schedulePreparation()
    }

    // MARK: Readings (Furigana & Romaji)

    private func showReadings() {
        guard settings.lyricsReading != .off, japanese, !observedLines.isEmpty, available else {
            readingTask?.cancel()
            readingTask = nil
            readingsForKey = ""
            lyrics.setReadings([])
            return
        }
        let key = observedLines.joined(separator: "\n")
        if let cached = readingsCache[key] {
            readingTask?.cancel()
            readingTask = nil
            readingsForKey = ""
            lyrics.setReadings(cached)
            return
        }
        guard !viewedIDs.isEmpty else { return }
        if readingTask != nil && readingsForKey == key { return }
        readingTask?.cancel()
        readingsForKey = key
        let linesToRead = observedLines
        readingTask = Task { [weak self, deviceTiming] in
            do {
                let result = try await deviceTiming.readings(for: linesToRead)
                guard !Task.isCancelled, let self else { return }
                self.cacheReadings(result, for: key)
                if self.observedLines.joined(separator: "\n") == key && self.settings.lyricsReading != .off {
                    self.lyrics.setReadings(result)
                }
            } catch {
                // Readings are optional; the lyrics stay shown cleanly.
            }
            guard let self else { return }
            if self.readingsForKey == key {
                self.readingTask = nil
            }
            self.schedulePreparation()
        }
    }

    private func cacheReadings(_ value: [SongLyrics.Reading], for key: String) {
        if readingsCache[key] == nil {
            readingsCacheOrder.append(key)
            if readingsCacheOrder.count > 16 {
                let oldest = readingsCacheOrder.removeFirst()
                readingsCache.removeValue(forKey: oldest)
            }
        }
        readingsCache[key] = value
    }

    // MARK: Translations (opt-in online translator + SHA-256 disk cache)

    private func translationKey(for lines: [String], targetLanguage: String) -> String {
        let payload = "online\n\(targetLanguage)\n" + lines.joined(separator: "\n")
        return SHA256.hash(data: Data(payload.utf8))
            .map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }
            .joined()
    }

    private func translationCacheURL(for key: String) -> URL? {
        translationCacheDirectory?.appendingPathComponent("\(key).json")
    }

    private func cachedTranslations(for key: String, expectedCount: Int) -> [String]? {
        guard let url = translationCacheURL(for: key),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= Self.maxTranslationCacheBytes,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String].self, from: data),
              decoded.count == expectedCount else {
            return nil
        }
        return decoded
    }

    private func storeCachedTranslations(_ translations: [String], for key: String) {
        guard let dir = translationCacheDirectory,
              let url = translationCacheURL(for: key),
              let data = try? JSONEncoder().encode(translations) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let jsonFiles = files.filter { $0.pathExtension == "json" }
        guard jsonFiles.count > Self.maxCachedTranslations else { return }
        let sorted = jsonFiles.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate > rDate
        }
        for stale in sorted.dropFirst(Self.maxCachedTranslations) {
            try? FileManager.default.removeItem(at: stale)
        }
    }

    private func cancelTranslationTask() {
        translationGeneration &+= 1
        translationTask?.cancel()
        translationTask = nil
        translationForKey = ""
    }

    private func showTranslations() {
        guard showsTranslation, !alreadyTranslated, !observedLines.isEmpty else {
            cancelTranslationTask()
            lyrics.setTranslations([])
            if job == .translating { end() }
            return
        }
        let target = translationLanguage
        let key = translationKey(for: observedLines, targetLanguage: target)
        if translationTask != nil && translationForKey == key { return }
        if let cached = cachedTranslations(for: key, expectedCount: observedLines.count) {
            cancelTranslationTask()
            lyrics.setTranslations(cached)
            if job == .translating { end() }
            return
        }
        guard !viewedIDs.isEmpty, translationRefused != key, let client = providerClient else { return }
        cancelTranslationTask()
        translationForKey = key
        let ticket = translationGeneration
        let snapshot = observedLines
        let source = language
        translationTask = Task { [weak self] in
            await self?.runTranslate(
                key: key,
                lines: snapshot,
                targetLanguage: target,
                sourceLanguage: source,
                client: client,
                ticket: ticket
            )
        }
    }

    private func runTranslate(
        key: String,
        lines: [String],
        targetLanguage: String,
        sourceLanguage: String,
        client: LyricsProviderClient,
        ticket: UInt64
    ) async {
        if job == .none { begin(.translating) }
        var translations = Array(repeating: "", count: lines.count)
        let sungRows = lines.indices.filter { row in
            lines[row].utf16.contains { Letters.isLetterOrNumber($0) }
        }
        let maxBatchLines = 24
        let maxBatchBytes = 8_000
        var failed = false

        do {
            var pos = 0
            var done = 0
            let total = sungRows.count
            while pos < total {
                try Task.checkCancellation()
                var batchRows: [Int] = []
                var batchTexts: [String] = []
                var bytes = 0
                while pos < total && batchRows.count < maxBatchLines {
                    let row = sungRows[pos]
                    let text = lines[row]
                    let size = text.utf8.count
                    if !batchRows.isEmpty && bytes + size > maxBatchBytes { break }
                    batchRows.append(row)
                    batchTexts.append(text)
                    bytes += size
                    pos += 1
                }
                let translated = try await client.translateLyrics(
                    lines: batchTexts,
                    targetLanguage: targetLanguage,
                    sourceLanguage: sourceLanguage
                )
                try Task.checkCancellation()
                guard translationGeneration == ticket else { return }
                guard translated.count == batchRows.count else {
                    failed = true
                    break
                }
                for (offset, row) in batchRows.enumerated() {
                    translations[row] = translated[offset]
                    if observedLines == lines && showsTranslation && !alreadyTranslated {
                        lyrics.setTranslation(at: row, translated[offset])
                    }
                }
                done += batchRows.count
                if job == .translating && total > 0 {
                    advance(Double(done) / Double(total))
                }
            }
            if !failed {
                storeCachedTranslations(translations, for: key)
                if observedLines == lines && showsTranslation && !alreadyTranslated {
                    lyrics.setTranslations(translations)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            failed = true
        }

        guard translationGeneration == ticket else { return }
        translationTask = nil
        if failed {
            translationRefused = key
        }
        if job == .translating {
            endWithMessage(
                errorMessage: failed ? tr("Lyrics could not be translated right now.") : "",
                outcomeMessage: ""
            )
        }
    }

    // MARK: Manual timing (timeLyrics / timeAnew / cancel / keep / discard / undo / dismiss)

    public func timeLyrics() {
        hear(anew: false)
    }

    public func timeAnew() {
        hear(anew: true)
    }

    private func hear(anew: Bool) {
        func chosen() -> LyricsTimingPlace? {
            resolvePlace(for: lyrics.source, durationMs: timingDuration, anew: anew).place
        }
        guard timingEligible, let chosenPlace = chosen() else { return }
        if previewing {
            discard()
            guard timingEligible, chosen() != nil else { return }
        }
        skipCurrent = true
        stopPreparation()
        begin(.timing)
        hearingGeneration &+= 1
        let ticket = hearingGeneration
        let targetPlace = chosen() ?? chosenPlace
        activeTimingPlace = targetPlace
        activeTimingAnew = anew
        hearingTask = Task { [weak self] in
            await self?.runHear(anew: anew, place: targetPlace, ticket: ticket)
        }
    }

    private func runHear(anew: Bool, place targetPlace: LyricsTimingPlace, ticket: UInt64) async {
        guard let track = lyrics.currentTrack, var baseLyrics = lyrics.shown else {
            end()
            return
        }
        let duration = max(0, timingDuration)
        let correcting = baseLyrics.synchronized && !anew
        if correcting {
            let delay = lyrics.delayMs
            for i in baseLyrics.lines.indices {
                baseLyrics.lines[i].startMs = max(0, baseLyrics.lines[i].startMs + delay)
                baseLyrics.lines[i].endMs = max(0, baseLyrics.lines[i].endMs + delay)
                for j in baseLyrics.lines[i].words.indices {
                    baseLyrics.lines[i].words[j].startMs = max(0, baseLyrics.lines[i].words[j].startMs + delay)
                    if baseLyrics.lines[i].words[j].endMs > 0 {
                        baseLyrics.lines[i].words[j].endMs = max(0, baseLyrics.lines[i].words[j].endMs + delay)
                    }
                }
                for j in baseLyrics.lines[i].backgroundWords.indices {
                    baseLyrics.lines[i].backgroundWords[j].startMs = max(0, baseLyrics.lines[i].backgroundWords[j].startMs + delay)
                    if baseLyrics.lines[i].backgroundWords[j].endMs > 0 {
                        baseLyrics.lines[i].backgroundWords[j].endMs = max(0, baseLyrics.lines[i].backgroundWords[j].endMs + delay)
                    }
                }
            }
        }

        let file = fileURLProvider(track)
        var pcPort = PCLink.defaultPort
        var errorCode = ""
        var outcomeText = ""
        var producedLyrics: Lyrics?

        do {
            let pcm = try await audioSource.pcm16kMono(for: track, file: file)
            try Task.checkCancellation()
            guard hearingGeneration == ticket else { return }
            advance(0.15)

            switch targetPlace {
            case .device:
                guard let model = deviceModel(for: baseLyrics, anew: anew) else {
                    throw DeviceTimingError.model("model: gone")
                }
                var rows: [Int] = []
                var words: [String] = []
                var known: [Int] = []
                for (row, line) in baseLyrics.lines.enumerated() where line.isSung {
                    rows.append(row)
                    words.append(line.text)
                    known.append(line.startMs)
                }
                let request = DeviceTimingRequest(
                    modelPath: model.path.path,
                    modelId: model.id,
                    freeMemory: model.freeMemory,
                    lines: words,
                    known: correcting ? known : nil
                )
                let output = try await deviceTiming.time(request, pcm: pcm) { [weak self] part in
                    Task { @MainActor [weak self] in
                        guard let self, self.hearingGeneration == ticket, self.job == .timing else { return }
                        self.advance(0.15 + 0.85 * part)
                    }
                }
                try Task.checkCancellation()
                guard hearingGeneration == ticket else { return }
                timingBackend = TimingBackend(model: model.id, mode: "manual",
                                              backend: output.backend, place: .device)
                if correcting && !output.anchored {
                    errorCode = "other-times"
                } else if let better = TimingPolicy.applyTimed(
                    lyrics: baseLyrics, rows: rows, result: output,
                    durationMs: duration > 0 ? duration : pcm.count / 32, correcting: correcting
                ) {
                    if correcting && !better.isAnyBetter {
                        outcomeText = tr("The lyrics were right already.")
                    } else {
                        outcomeText = formatOutcome(better: better, correcting: correcting, confidence: output.confidence)
                        producedLyrics = better.lyrics
                    }
                } else {
                    errorCode = "no-path"
                }

            case .pc:
                guard let endpoint = await pcEndpointProvider() else { throw AlignError.notPaired }
                pcPort = endpoint.port
                try Task.checkCancellation()
                var trackForPC = track
                if trackForPC.durationMs <= 0 {
                    trackForPC.durationMs = duration > 0 ? duration : pcm.count / 32
                }
                let sourceForPC: Lyrics
                if anew || baseLyrics.timing == .word {
                    // PC SA01 refuses word-timed inputs; strip words (and times when anew) cleanly.
                    let stripped = baseLyrics.lines.filter(\.isSung).map {
                        LyricLine(startMs: anew ? 0 : $0.startMs, endMs: anew ? 0 : $0.endMs, text: $0.text)
                    }
                    sourceForPC = Lyrics(lines: stripped, synchronized: !anew && baseLyrics.synchronized,
                                         language: baseLyrics.language, provider: baseLyrics.provider)
                } else {
                    sourceForPC = baseLyrics
                }
                guard let request = AlignRequest.make(track: trackForPC, lyrics: sourceForPC, pcm: pcm) else {
                    throw AlignError.refused("unsupported")
                }
                let result = try await pcAligner.align(request, endpoint: endpoint, waiting: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.hearingGeneration == ticket, self.job == .timing else { return }
                        self.awaitingApproval = true
                    }
                }, progress: { [weak self] part in
                    Task { @MainActor [weak self] in
                        guard let self, self.hearingGeneration == ticket, self.job == .timing else { return }
                        self.awaitingApproval = false
                        self.advance(0.15 + 0.85 * part)
                    }
                })
                pcRefusedUntil = nil
                try Task.checkCancellation()
                guard hearingGeneration == ticket else { return }
                var pcLyrics = result.lyrics
                if pcLyrics.provider.isEmpty { pcLyrics.provider = baseLyrics.provider }
                if pcLyrics.language.isEmpty { pcLyrics.language = baseLyrics.language }
                pcLyrics.markRests(durationMs: max(0, trackForPC.durationMs))
                timingBackend = TimingBackend(model: result.model.isEmpty ? "pc" : result.model,
                                              mode: "manual", backend: "pc", place: .pc)
                producedLyrics = pcLyrics

            case .automatic:
                errorCode = "helper"
            }
        } catch is CancellationError {
            return
        } catch let devError as DeviceTimingError {
            if devError == .cancelled { return }
            errorCode = devError.reasonCode
        } catch let alignError as AlignError {
            guard hearingGeneration == ticket else { return }
            hearingTask = nil
            // Nothing to put right is a result, not a failure, as on this iPad.
            let message = Self.alignErrorMessage(alignError, port: pcPort)
            let unchanged = alignError == .refused("unchanged")
            endWithMessage(errorMessage: unchanged ? "" : message, outcomeMessage: unchanged ? message : "")
            return
        } catch {
            errorCode = "song"
        }

        guard hearingGeneration == ticket else { return }
        hearingTask = nil
        if let producedLyrics {
            delayBehindPreview = lyrics.delayMs
            lastPlace = targetPlace
            lyrics.preview(producedLyrics, origin: .manual)
        }
        end(errorCode: errorCode, outcomeMessage: outcomeText)
    }

    private func formatOutcome(better: TimingPolicy.TimedResult, correcting: Bool, confidence: Double) -> String {
        var said: [String] = []
        if correcting && abs(better.byMs) >= TimingPolicy.unnoticedMs {
            let tenths = Int((abs(Double(better.byMs)) / 100.0).rounded())
            let seconds = "\(tenths / 10).\(tenths % 10)"
            said.append(better.byMs > 0 ? tr("%1 s later", seconds) : tr("%1 s earlier", seconds))
        }
        if correcting && better.moved > 0 {
            said.append(better.moved == 1 ? tr("%n line moved", n: 1) : tr("%n lines moved", n: better.moved))
        }
        if correcting && better.worded > 0 {
            said.append(tr("timed by the word"))
        }
        var result = ""
        if !said.isEmpty {
            let separator = Strings.language == "ja" ? "、" : ", "
            result = tr("%1. Keep it?", said.joined(separator: separator))
        }
        if !correcting && confidence < TimingPolicy.sureConfidence {
            result = tr("The words were hard to make out, so this may not be right.")
        }
        return result
    }

    public func cancel() {
        if job == .translating {
            translationRefused = translationForKey
            cancelTranslationTask()
            end()
            return
        }
        hearingGeneration &+= 1
        hearingTask?.cancel()
        hearingTask = nil
        activeTimingPlace = nil
        if job != .none { end() }
    }

    @discardableResult
    private func keepShown(_ newLyrics: Lyrics) -> Bool {
        guard let track = lyrics.currentTrack else { return false }
        let snapshot = UndoSnapshot(
            track: track,
            kept: lyrics.keptLyrics(for: track),
            delayMs: previewing ? delayBehindPreview : lyrics.delayMs
        )
        guard let ttml = newLyrics.toTtml(), lyrics.keepLyrics(ttml, for: track) else {
            error = tr("The lyrics file could not be saved.")
            return false
        }
        undoState = snapshot
        return true
    }

    public func keep() {
        guard manualPreview, let shown = lyrics.shown else { return }
        let keptPlace = lastPlace
        let delay = lyrics.delayMs
        guard keepShown(shown) else { return }
        lyrics.delayMs = delay
        lastPlace = keptPlace
        error = ""
        outcome = tr("The new timing was saved.")
    }

    @discardableResult
    public func keepEdited(track: Track, lyrics edited: Lyrics) -> Bool {
        if track.id != lyrics.currentTrack?.id {
            guard let ttml = edited.toTtml() else { return false }
            return lyrics.keepLyrics(ttml, for: track)
        }
        let delay = lyrics.delayMs
        guard keepShown(edited) else { return false }
        lyrics.delayMs = delay
        error = ""
        outcome = tr("The lyrics were saved.")
        return true
    }

    public func discard() {
        guard previewing else { return }
        skipCurrent = true
        lastPlace = nil
        lyrics.endPreview()
        dismiss()
    }

    public func undo() {
        guard canUndo, let snapshot = undoState else { return }
        skipCurrent = true
        undoState = nil
        lastPlace = nil
        lyrics.delayMs = snapshot.delayMs
        lyrics.keepLyrics(snapshot.kept, for: snapshot.track)
        dismiss()
    }

    public func dismiss() {
        error = ""
        outcome = ""
    }

    private func begin(_ newJob: Job) {
        job = newJob
        awaitingApproval = false
        progress = 0
        error = ""
        outcome = ""
        schedulePreparation()
    }

    private func advance(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        if abs(clamped - progress) >= 0.001 || clamped >= 1 {
            progress = clamped
        }
    }

    private func end(errorCode: String = "", outcomeMessage: String = "") {
        endWithMessage(errorMessage: Self.deviceErrorMessage(errorCode), outcomeMessage: outcomeMessage)
    }

    private func endWithMessage(errorMessage: String, outcomeMessage: String) {
        job = .none
        activeTimingPlace = nil
        awaitingApproval = false
        progress = 0
        error = errorMessage
        outcome = outcomeMessage
        schedulePreparation()
    }

    nonisolated static func deviceErrorMessage(_ code: String) -> String {
        switch code {
        case "": return ""
        case "song", "too-short": return tr("The song could not be read.")
        case "too-long": return tr("The song is too long for this.")
        case "memory": return tr("This iPad has too little free memory for the model right now.")
        case "no-words", "too-many-words", "no-path": return tr("The lyrics do not fit this song.")
        case "other-times": return tr("The times of these lyrics do not fit this song. Try timing them from scratch.")
        default:
            if code.hasPrefix("model") {
                return tr("The model could not be run. Deleting and downloading it again may help.")
            }
            return tr("The AI helper stopped unexpectedly.")
        }
    }

    nonisolated static func alignErrorMessage(_ error: AlignError, port: UInt16 = PCLink.defaultPort) -> String {
        switch error {
        case .notPaired, .unreachable, .authentication: return PCLink.explanation(of: error, port: port)
        case .refused("denied"):
            return tr("The PC did not allow it. After a refusal it does not ask again for ten minutes, unless requests are turned off and on in its settings.")
        case .disconnected: return tr("The connection to the PC broke.")
        case .timedOut: return tr("The PC took too long.")
        case .refused("busy"): return tr("The PC is busy with another song.")
        case .refused("model"): return tr("The PC has no model ready for this song.")
        case .refused("weak"), .refused("disagree"), .refused("unsafe"):
            return tr("The PC could not match these lyrics to the song.")
        case .refused("unchanged"): return tr("The lyrics were right already.")
        case .refused("unsupported"): return tr("The lyrics do not fit this song.")
        case .refused("audioFailed"): return tr("The song could not be read.")
        case .refused, .invalidReply: return tr("The AI helper stopped unexpectedly.")
        }
    }

    // MARK: Spelling check

    public func checkSpelling() {
        guard japanese, available, !previewing, spellingTask == nil else { return }
        stopPreparation()
        let snapshot = observedLines
        spellingTask = Task { [weak self, deviceTiming] in
            do {
                let changes = try await deviceTiming.spelling(for: snapshot)
                guard !Task.isCancelled, let self, self.observedLines == snapshot else { return }
                var nextCorrected: [(row: Int, text: String)] = []
                var nextCorrections: [Correction] = []
                var seenPairs: Set<String> = []
                for change in changes {
                    guard snapshot.indices.contains(change.line),
                          change.text.utf16.count == snapshot[change.line].utf16.count else { continue }
                    let before = snapshot[change.line]
                    nextCorrected.append((change.line, change.text))
                    let pairKey = before + "\u{0}" + change.text
                    if seenPairs.insert(pairKey).inserted {
                        nextCorrections.append(Correction(row: change.line, before: before, after: change.text))
                    }
                }
                self.correctedLines = nextCorrected
                self.corrections = nextCorrections
                self.correctionCount = nextCorrected.count
            } catch {
                // Spelling check failure leaves lyrics untouched.
            }
            guard let self else { return }
            self.spellingTask = nil
            self.schedulePreparation()
        }
    }

    public func applyCorrections() {
        guard !correctedLines.isEmpty, !previewing, var current = lyrics.shown else { return }
        for (row, text) in correctedLines {
            guard current.lines.indices.contains(row),
                  current.lines[row].text.utf16.count == text.utf16.count else { return }
            current.lines[row].text = text
        }
        guard keepShown(current) else { return }
        correctedLines = []
        corrections = []
        correctionCount = 0
        outcome = tr("The spelling was corrected.")
    }

    // MARK: Automatic background timing & preparationStatus

    private func preparationKey(track: Track, lyrics source: Lyrics, place: LyricsTimingPlace,
                                scope: LyricsTimingScope) -> String {
        guard track.durationMs > 0, track.durationMs <= TimingPolicy.maxDurationMs,
              !(source.originalVersion && source.synchronized),
              !source.lines.isEmpty, source.lines.count <= Lyrics.maxLines,
              !(source.synchronized && scope != .includeLineTiming) else { return "" }
        var pieces = [
            track.id,
            place.rawValue,
            place == .device ? (deviceModel(for: source) ?? timingModel).id : "pc",
            source.provider,
            source.language,
            source.synchronized ? "1" : "0",
        ]
        var sung = 0
        var totalLength = 0
        for line in source.lines {
            if line.words.count > 1 || !line.backgroundWords.isEmpty || !line.background.isEmpty
                || line.alternate || line.text.utf16.count > 1024 { return "" }
            guard line.isSung else { continue }
            pieces.append("\(line.startMs):\(line.endMs):\(line.hasKnownEnd ? 1 : 0):\(line.text)")
            totalLength += line.text.utf16.count
            if totalLength > 64 * 1024 { return "" }
            sung += 1
        }
        guard sung > 0 else { return "" }
        return String(stableHash(pieces.joined(separator: "\n")), radix: 16)
    }

    private func plan(track: Track, lyrics source: Lyrics, durationMs: Int, current: Bool) -> Plan {
        let scope = settings.lyricsTimingScope
        if current && previewing {
            return Plan(state: automaticPreviewScope != nil ? "applied" : "manual")
        }
        if (current && skipCurrent) || lyrics.hasManualDelay(for: track) {
            return Plan(state: "manual")
        }
        if current && lyrics.hasLocal { return Plan(state: "saved") }
        if lyrics.store.hasEditedLyrics(for: track.id) { return Plan(state: "saved") }
        // What was said in an episode has its times, and is no singing to follow.
        if track.isPodcastEpisode { return Plan(state: "line") }
        if source.synchronized && scope != .includeLineTiming { return Plan(state: "line") }
        if durationMs <= 0 || durationMs > TimingPolicy.maxDurationMs { return Plan(state: "duration") }
        if source.originalVersion && source.synchronized { return Plan(state: "version") }
        if source.lines.count > Lyrics.maxLines { return Plan(state: "size") }
        for line in source.lines {
            if line.words.count > 1 { return Plan(state: "word") }
            if !line.backgroundWords.isEmpty || !line.background.isEmpty || line.alternate {
                return Plan(state: "duet")
            }
        }
        let resolved = resolvePlace(for: source, durationMs: durationMs)
        guard let targetPlace = resolved.place else { return Plan(state: "model") }
        var trackWithDuration = track
        trackWithDuration.durationMs = durationMs
        let key = preparationKey(track: trackWithDuration, lyrics: source, place: targetPlace, scope: scope)
        guard !key.isEmpty else { return Plan(state: "size") }
        if targetPlace == .pc, let pcRefusedUntil, Date() < pcRefusedUntil {
            return Plan(state: "denied", key: key, place: targetPlace)
        }
        if let known = preparedCache[key],
           TimingPolicy.closeDuration(known.durationMs, durationMs),
           TimingPolicy.fitsRecording(known.lyrics, durationMs: max(durationMs, known.durationMs)) {
            return Plan(state: "ready", key: key, place: targetPlace)
        }
        if prepareTask != nil && preparingKey == key {
            return Plan(state: preparingState, key: key, place: targetPlace)
        }
        if let attempt = attempts[track.id], attempt.key == key,
           TimingPolicy.closeDuration(attempt.durationMs, durationMs) {
            return Plan(state: attempt.state, key: key, place: targetPlace)
        }
        return Plan(state: "waiting", key: key, place: targetPlace)
    }

    private func rebuildPreparationStatus() {
        guard settings.lyricsTimingMode != .off, let current = lyrics.currentTrack else {
            if !preparationStatus.isEmpty { preparationStatus = [] }
            return
        }
        func makeEntry(_ track: Track, rawState: String) -> PreparationStatus {
            var state = rawState
            if state == "waiting" {
                if lyrics.lyricsPreparationSuspended { state = "hidden" }
                else if !lyrics.isPlaying { state = "paused" }
                else if job != .none || readingTask != nil || spellingTask != nil { state = "foreground" }
            }
            let active = state == "lyrics" || state == "audio" || state == "inference"
            return PreparationStatus(track: track, state: state, active: active)
        }

        var list: [PreparationStatus] = []
        let currentState: String
        if lyrics.retrying { currentState = "lookupRetry" }
        else if lyrics.pending { currentState = "lyrics" }
        else if lyrics.requestFailed { currentState = "lookupFailed" }
        else if let shown = lyrics.shown {
            currentState = plan(track: current, lyrics: shown, durationMs: timingDuration, current: true).state
        } else {
            currentState = lyrics.awaitsPlay ? "waiting" : "missing"
        }
        list.append(makeEntry(current, rawState: currentState))

        for lookup in lyrics.lookups {
            let state: String
            switch lookup.state {
            case .waiting: state = "waiting"
            case .fetching: state = "lyrics"
            case .retrying: state = "lookupRetry"
            case .missing: state = "missing"
            case .failed: state = "lookupFailed"
            case .saved: state = "saved"
            case .ready:
                if let entry = lyrics.prepared.first(where: { $0.track.id == lookup.track.id }) {
                    state = plan(track: entry.track, lyrics: entry.lyrics,
                                 durationMs: entry.track.durationMs, current: false).state
                } else {
                    state = "waiting"
                }
            }
            list.append(makeEntry(lookup.track, rawState: state))
        }
        if preparationStatus != list { preparationStatus = list }
    }

    private func previewPrepared() -> Bool {
        guard !lyrics.pending, !previewing, !skipCurrent, job != .timing,
              let track = lyrics.currentTrack, let shown = lyrics.shown else { return false }
        let duration = timingDuration
        let route = plan(track: track, lyrics: shown, durationMs: duration, current: true)
        guard route.state == "ready", let known = preparedCache[route.key] else { return false }
        previewKey = route.key
        previewDuration = known.durationMs
        automaticPreviewScope = shown.synchronized ? .includeLineTiming : .untimedOnly
        delayBehindPreview = lyrics.delayMs
        lastPlace = known.place
        var preview = known.lyrics
        if known.durationMs != duration && duration > 0 {
            preview.markRests(durationMs: duration)
        }
        lyrics.preview(preview, origin: .automatic)
        return true
    }

    private func stopPreparation() {
        prepareDebounceTask?.cancel()
        prepareDebounceTask = nil
        prepareGeneration &+= 1
        prepareTask?.cancel()
        prepareTask = nil
        preparingPlace = nil
        preparingTrackID = ""
        preparingKey = ""
        preparingState = ""
        preparingDuration = 0
    }

    public func schedulePreparation() {
        defer { rebuildPreparationStatus() }
        if lyrics.lyricsPreparationSuspended && job == .none && lyrics.isPlaying && !lyrics.isTrackLoading {
            if prepareTask == nil || preparingState != "inference" { stopPreparation() }
            return
        }
        let windowIDs = Set(lyrics.prepared.map(\.track.id))
        attempts = attempts.filter { $0.key == lyrics.currentTrack?.id || windowIDs.contains($0.key) }

        guard settings.lyricsTimingMode != .off, available,
              lyrics.isPlaying, !lyrics.isTrackLoading else {
            stopPreparation()
            return
        }
        if previewPrepared() { return }
        if job != .none || spellingTask != nil {
            stopPreparation()
            return
        }
        if readingTask != nil {
            if prepareTask == nil || preparingState != "inference" { stopPreparation() }
            return
        }
        if prepareTask != nil {
            if let current = lyrics.currentTrack, preparingTrackID == current.id,
               !lyrics.pending, let shown = lyrics.shown, !previewing, !skipCurrent,
               !lyrics.hasManualDelay(for: current),
               TimingPolicy.closeDuration(timingDuration, preparingDuration),
               plan(track: current, lyrics: shown, durationMs: timingDuration, current: true).key == preparingKey {
                return
            }
            if let entry = lyrics.prepared.first(where: { $0.track.id == preparingTrackID }),
               TimingPolicy.closeDuration(entry.track.durationMs, preparingDuration),
               plan(track: entry.track, lyrics: entry.lyrics, durationMs: entry.track.durationMs, current: false).key == preparingKey {
                return
            }
            stopPreparation()
        }
        guard prepareDebounceTask == nil else { return }
        let delay = prepareDebounceMs
        prepareDebounceTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            guard !Task.isCancelled, let self else { return }
            self.prepareDebounceTask = nil
            self.prepareNext()
        }
    }

    private func prepareNext() {
        guard !lyrics.lyricsPreparationSuspended, settings.lyricsTimingMode != .off, available,
              lyrics.isPlaying, !lyrics.isTrackLoading, job == .none, prepareTask == nil,
              readingTask == nil, spellingTask == nil else { return }
        if previewPrepared() { return }

        func startIfWaiting(track: Track, source: Lyrics, durationMs: Int, current: Bool) -> Bool {
            let route = plan(track: track, lyrics: source, durationMs: durationMs, current: current)
            guard route.state == "waiting", let targetPlace = route.place,
                  !(inBackground && targetPlace == .device) else { return false }
            prepareGeneration &+= 1
            let ticket = prepareGeneration
            preparingTrackID = track.id
            preparingKey = route.key
            preparingDuration = durationMs
            preparingState = "waiting"
            preparingPlace = targetPlace
            prepareTask = Task { [weak self] in
                await self?.runPrepare(track: track, source: source, durationMs: durationMs,
                                       place: targetPlace, key: route.key, ticket: ticket)
            }
            return true
        }

        if !lyrics.pending, let track = lyrics.currentTrack, let shown = lyrics.shown {
            if startIfWaiting(track: track, source: shown, durationMs: timingDuration, current: true) { return }
        }
        for entry in lyrics.prepared {
            if startIfWaiting(track: entry.track, source: entry.lyrics,
                              durationMs: entry.track.durationMs, current: false) { return }
        }
        deviceTiming.releaseModel()
    }

    private func runPrepare(track: Track, source: Lyrics, durationMs: Int,
                            place targetPlace: LyricsTimingPlace, key: String, ticket: UInt64) async {
        let mode = track.id == lyrics.currentTrack?.id ? "current" : "ahead"
        var preparedLyrics: Lyrics?
        var failureState = "unsafe"
        var effectiveDuration = durationMs

        do {
            preparingState = "audio"
            rebuildPreparationStatus()
            let pcm = try await audioSource.pcm16kMono(for: track, file: fileURLProvider(track))
            try Task.checkCancellation()
            guard prepareGeneration == ticket else { return }
            guard !pcm.isEmpty, pcm.count % 2 == 0 else { throw DeviceTimingError.tooShort }
            let heardMs = min(pcm.count / 32, 1_000_000)
            let liveCurrent = track.id == lyrics.currentTrack?.id && lyrics.liveDurationMs > 0
            if !liveCurrent && TimingPolicy.closeDuration(durationMs, heardMs) {
                effectiveDuration = max(durationMs, heardMs)
            }

            preparingState = "inference"
            rebuildPreparationStatus()

            switch targetPlace {
            case .device:
                guard let model = deviceModel(for: source) else {
                    failureState = "model"
                    break
                }
                var rows: [Int] = []
                var words: [String] = []
                var known: [Int] = []
                for (row, line) in source.lines.enumerated() where line.isSung {
                    rows.append(row)
                    words.append(line.text)
                    known.append(line.startMs)
                }
                let req = DeviceTimingRequest(modelPath: model.path.path, modelId: model.id,
                                              freeMemory: model.freeMemory, lines: words,
                                              known: source.synchronized ? known : nil)
                let output = try await deviceTiming.time(req, pcm: pcm) { _ in }
                try Task.checkCancellation()
                guard prepareGeneration == ticket else { return }
                timingBackend = TimingBackend(model: model.id, mode: mode,
                                              backend: output.backend, place: .device)

                if !source.synchronized {
                    if output.confidence < TimingPolicy.sureConfidence
                        || TimingPolicy.suspectUntimedClock(output, rows: rows.count, durationMs: effectiveDuration) {
                        failureState = "weak"
                    } else if TimingPolicy.plausibleUntimed(lyrics: source, rows: rows,
                                                            result: output, durationMs: effectiveDuration),
                              let cand = TimingPolicy.applyTimed(lyrics: source, rows: rows, result: output,
                                                                 durationMs: effectiveDuration, correcting: false),
                              TimingPolicy.fitsRecording(cand.lyrics, durationMs: effectiveDuration) {
                        preparedLyrics = cand.lyrics
                    }
                } else {
                    var assessment = TimingPolicy.assessGuided(source: source, rows: rows,
                                                               first: output, durationMs: effectiveDuration)
                    if assessment.status == .checkLargeMove {
                        let shiftMs = 10
                        let padBytes = 160 * 2
                        guard pcm.count > padBytes else { throw DeviceTimingError.tooShort }
                        var shiftedPCM = Data(count: padBytes)
                        shiftedPCM.append(pcm.prefix(pcm.count - padBytes))
                        let shiftedKnown = known.map { $0 + shiftMs }
                        let pass2Req = DeviceTimingRequest(modelPath: model.path.path, modelId: model.id,
                                                           freeMemory: model.freeMemory,
                                                           lines: words, known: shiftedKnown)
                        let check = try await deviceTiming.time(pass2Req, pcm: shiftedPCM) { _ in }
                        try Task.checkCancellation()
                        guard prepareGeneration == ticket else { return }
                        assessment = TimingPolicy.assessGuided(source: source, rows: rows, first: output,
                                                               durationMs: effectiveDuration,
                                                               check: check, checkShiftMs: shiftMs)
                    }
                    switch assessment.status {
                    case .applied:
                        if let ready = assessment.lyrics, TimingPolicy.fitsRecording(ready, durationMs: effectiveDuration) {
                            preparedLyrics = ready
                        }
                    case .unchanged: failureState = "unchanged"
                    case .disagree: failureState = "disagree"
                    case .weak, .checkLargeMove: failureState = "weak"
                    }
                }

            case .pc:
                guard let endpoint = await pcEndpointProvider() else {
                    failureState = "model"
                    break
                }
                var trackForPC = track
                trackForPC.durationMs = effectiveDuration
                guard let req = AlignRequest.make(track: trackForPC, lyrics: source, pcm: pcm) else {
                    failureState = "unsupported"
                    break
                }
                let result = try await pcAligner.align(req, endpoint: endpoint) { _ in }
                try Task.checkCancellation()
                guard prepareGeneration == ticket else { return }
                pcRefusedUntil = nil
                var ready = result.lyrics
                if ready.provider.isEmpty { ready.provider = source.provider }
                if ready.language.isEmpty { ready.language = source.language }
                ready.markRests(durationMs: effectiveDuration)
                timingBackend = TimingBackend(model: result.model.isEmpty ? "pc" : result.model,
                                              mode: mode, backend: "pc", place: .pc)
                if TimingPolicy.fitsRecording(ready, durationMs: effectiveDuration) {
                    preparedLyrics = ready
                }

            case .automatic:
                failureState = "model"
            }
        } catch is CancellationError {
            return
        } catch let devErr as DeviceTimingError {
            if devErr == .cancelled { return }
            switch devErr {
            case .tooShort: failureState = "audioFailed"
            case .noWords, .tooManyWords: failureState = "unsupported"
            default: failureState = "aiFailed"
            }
        } catch let alignErr as AlignError {
            switch alignErr {
            case .refused("denied"):
                // Its person said no, or was not there: the song is not at
                // fault, and the next ones are not sent to be refused.
                if prepareGeneration == ticket {
                    pcRefusedUntil = Date().addingTimeInterval(Self.pcRefusalSeconds)
                }
                failureState = "denied"
            case let .refused(reason): failureState = reason
            default: failureState = "aiFailed"
            }
        } catch {
            failureState = "audioFailed"
        }

        guard prepareGeneration == ticket else { return }
        prepareTask = nil
        preparingPlace = nil
        preparingTrackID = ""
        preparingKey = ""
        preparingState = ""
        preparingDuration = 0

        if let preparedLyrics {
            attempts.removeValue(forKey: track.id)
            cachePrepared(PreparedTiming(durationMs: effectiveDuration, lyrics: preparedLyrics, place: targetPlace),
                          for: key)
        } else if failureState != "denied" {
            attempts[track.id] = Attempt(key: key, state: failureState, durationMs: durationMs)
        }
        schedulePreparation()
    }

    private func cachePrepared(_ entry: PreparedTiming, for key: String) {
        if preparedCache[key] == nil {
            preparedCacheOrder.append(key)
            if preparedCacheOrder.count > 12 {
                let oldest = preparedCacheOrder.removeFirst()
                preparedCache.removeValue(forKey: oldest)
            }
        }
        preparedCache[key] = entry
    }

    // MARK: Testing helpers

    public func waitForWork() async {
        await hearingTask?.value
        await readingTask?.value
        await translationTask?.value
        await spellingTask?.value
        await prepareDebounceTask?.value
        await prepareTask?.value
    }
}
