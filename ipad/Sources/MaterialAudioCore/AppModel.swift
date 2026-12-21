// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

public struct AppSettings: Codable, Equatable, Sendable {
    public enum Appearance: String, Codable, Sendable, CaseIterable { case system, light, dark }
    public enum LyricsMode: String, Codable, Sendable, CaseIterable { case words, lines, plain }
    public var appearance = Appearance.system
    public var reduceMotion = false
    public var lyricsMode = LyricsMode.words
    public var autoplay = true
    /// Ask the PC by itself for untimed or line-timed lyrics being shown.
    public var automaticPCTiming = false
    public init() {}
}

public enum Loadable<Value: Sendable>: Sendable {
    case loading
    case loaded(Value)
    case failed

    public var value: Value? { if case let .loaded(value) = self { return value }; return nil }
    public var isFailed: Bool { if case .failed = self { return true }; return false }
}

/// Where the 16 kHz audio sent to the PC comes from.
public protocol AudioExtractor: Sendable {
    func pcm16kMono(for track: Track, file: URL?) async throws -> Data
}

/// Demo songs are synthesized; files need the platform's decoder.
public struct DemoAudioExtractor: AudioExtractor {
    public init() {}
    public func pcm16kMono(for track: Track, file: URL?) async throws -> Data {
        guard case let .demo(seed) = track.source else { throw CocoaError(.featureUnsupported) }
        return DemoSynth.littleEndian(DemoSynth.samples(seed: seed, durationMs: track.durationMs,
                                                        rate: AlignRequest.sampleRate))
    }
}

/// The app's whole state. Views only show it and call it.
@MainActor
@Observable
public final class AppModel {
    public enum AlignState: Equatable, Sendable {
        case idle
        case preparing
        case sending
        case working(Double)
        case applied
        case failed(AlignError)
    }

    public let catalog: CatalogService
    public let library: LibraryStore
    public let player: PlayerModel
    public private(set) var home: Loadable<[HomeSection]> = .loading
    public private(set) var searchState: Loadable<SearchResults> = .loaded(SearchResults())
    public private(set) var query = ""
    public private(set) var lyrics: ResolvedLyrics?
    public private(set) var lyricsLoading = false
    public private(set) var lyricsOffsetMs = 0
    /// Stored, not read from disk on demand: the lyrics view asks every frame.
    public private(set) var hasPCTiming = false
    public private(set) var alignState = AlignState.idle
    /// the song `alignState` is about
    public private(set) var alignTrackID: String?
    public private(set) var saveFailed = false
    public var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            do { try save(settings, to: settingsFile) } catch { saveFailed = true }
            player.autoplay = settings.autoplay
            if settings.automaticPCTiming && !oldValue.automaticPCTiming { alignAutomatically() }
        }
    }

    @ObservationIgnored private let lyricsStore: LyricsStore
    @ObservationIgnored private let aligner: RemoteLyricsAligner
    @ObservationIgnored private let extractor: AudioExtractor
    @ObservationIgnored private let endpoint: @MainActor () async -> AlignEndpoint?
    @ObservationIgnored private let settingsFile: URL
    @ObservationIgnored private var searching: Task<Void, Never>?
    @ObservationIgnored private var lyricsTask: Task<Void, Never>?
    @ObservationIgnored private var alignTask: Task<Void, Never>?
    @ObservationIgnored private var alignGeneration = 0
    /// automatic requests are made once per song and launch
    @ObservationIgnored private var asked = Set<String>()

    public init(directory: URL, catalog: CatalogService, engine: PlaybackEngine, aligner: RemoteLyricsAligner,
                extractor: AudioExtractor, endpoint: @escaping @MainActor () async -> AlignEndpoint?,
                queue: PlayQueue = PlayQueue()) {
        self.catalog = catalog
        self.aligner = aligner
        self.extractor = extractor
        self.endpoint = endpoint
        let library = LibraryStore(directory: directory)
        self.library = library
        lyricsStore = LyricsStore(directory: directory.appendingPathComponent("Lyrics", isDirectory: true))
        settingsFile = directory.appendingPathComponent("settings.json")
        settings = load(AppSettings.self, from: settingsFile) ?? AppSettings()
        player = PlayerModel(engine: engine, catalog: catalog, queue: queue) { id in
            catalog.track(id: id) ?? library.imports.first { $0.id == id }
        }
        player.autoplay = settings.autoplay
        player.didChangeTrack = { [weak self] in self?.trackChanged() }
    }

    public func track(_ id: String) -> Track? {
        catalog.track(id: id) ?? library.imports.first { $0.id == id }
    }

    public func tracks(_ ids: [String]) -> [Track] { ids.compactMap(track) }

    // MARK: browsing

    public func loadHome() async {
        home = .loading
        do {
            home = .loaded(try await catalog.home())
        } catch {
            home = .failed
        }
    }

    /// Each call withdraws the one before, so only the last answer shows.
    public func search(_ text: String) {
        query = text
        searching?.cancel()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            searchState = .loaded(SearchResults())
            return
        }
        searchState = .loading
        searching = Task { [weak self, catalog] in
            let result: Loadable<SearchResults>
            do {
                var found = try await catalog.search(text)
                if let self {
                    let local = self.library.imports.filter { matches(text, [$0.title, $0.artist, $0.album]) }
                    found.tracks = local + found.tracks
                }
                result = .loaded(found)
            } catch {
                result = .failed
            }
            if !Task.isCancelled { self?.searchState = result }
        }
    }

    public func waitForSearch() async { await searching?.value }

    public func filteredImports(_ filter: String) -> [Track] {
        library.imports.filter { matches(filter, [$0.title, $0.artist, $0.album]) }
    }

    public func deleteImport(_ id: String) {
        library.deleteImport(id)
        lyricsStore.forget(id)
        player.purge(id)
    }

    // MARK: lyrics

    private func trackChanged() {
        if let current = player.current { library.played(current.id) }
        reloadLyrics()
    }

    private func reloadLyrics() {
        lyricsTask?.cancel()
        guard let track = player.current else {
            lyrics = nil
            hasPCTiming = false
            lyricsOffsetMs = 0
            lyricsLoading = false
            return
        }
        lyrics = nil
        hasPCTiming = false
        lyricsLoading = true
        lyricsOffsetMs = lyricsStore.record(for: track.id).offsetMs
        lyricsTask = Task { [weak self, catalog] in
            let text = await catalog.lyricsText(for: track)
            guard let self, !Task.isCancelled, self.player.current?.id == track.id else { return }
            self.show(track, catalogText: text)
            self.lyricsLoading = false
            self.alignAutomatically()
        }
    }

    private func show(_ track: Track, catalogText: String?) {
        let record = lyricsStore.record(for: track.id)
        lyricsOffsetMs = record.offsetMs
        hasPCTiming = record.timed != nil
        lyrics = LyricsStore.resolve(record: record, catalogText: catalogText, durationMs: track.durationMs)
    }

    public func waitForLyrics() async { await lyricsTask?.value }

    private func changeLyrics(_ track: Track, _ change: (inout LyricsRecord) -> Void) async {
        do { try lyricsStore.update(track.id, change) } catch { saveFailed = true }
        let text = await catalog.lyricsText(for: track)
        if player.current?.id == track.id { show(track, catalogText: text) }
    }

    /// Replace a song's lyrics; an empty text goes back to the catalog's.
    /// false when nothing in the text could be sung.
    @discardableResult
    public func setLyricsText(_ text: String, for track: Track) async -> Bool {
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !empty && (text.utf8.count > 256 * 1024 || Lyrics.parse(text) == nil) { return false }
        if alignTrackID == track.id { cancelAlignment() }
        await changeLyrics(track) {
            $0.userText = empty ? nil : text
            $0.ignoresTimed = false
        }
        return true
    }

    public func userLyricsText(for track: Track) async -> String {
        if let text = lyricsStore.record(for: track.id).userText { return text }
        return await catalog.lyricsText(for: track) ?? ""
    }

    public func adjustOffset(by ms: Int) { setOffset(lyricsOffsetMs + ms) }

    public func setOffset(_ ms: Int) {
        guard let track = player.current else { return }
        do { try lyricsStore.update(track.id) { $0.offsetMs = ms } } catch { saveFailed = true }
        lyricsOffsetMs = lyricsStore.record(for: track.id).offsetMs
    }

    /// The position lyrics are followed at.
    public var lyricsPositionMs: Int { player.positionMs - lyricsOffsetMs }

    public func seek(toLine index: Int) {
        guard let lines = lyrics?.lyrics, lines.timing != .none, lines.lines.indices.contains(index) else { return }
        player.seek(ms: lines.lines[index].startMs + lyricsOffsetMs)
    }

    /// Set the PC's timing aside, or take it up again.
    public func setUsesPCTiming(_ use: Bool) async {
        guard let track = player.current else { return }
        await changeLyrics(track) { $0.ignoresTimed = !use }
    }

    // MARK: PC timing

    private func alignAutomatically() {
        guard settings.automaticPCTiming, let track = player.current, let lyrics, lyrics.origin != .pc,
              let source = lyrics.source, !lyricsStore.record(for: track.id).ignoresTimed,
              !asked.contains(track.id), alignTask == nil, source.lines.contains(where: \.isSung) else { return }
        asked.insert(track.id)
        requestPCTiming()
    }

    public func cancelAlignment() {
        alignGeneration += 1
        alignTask?.cancel()
        alignTask = nil
        alignState = .idle
        alignTrackID = nil
    }

    /// Ask the paired PC to time the current song. The result is kept for
    /// that song, even if another is playing when it arrives.
    public func requestPCTiming() {
        guard let track = player.current, let source = lyrics?.source else { return }
        cancelAlignment()
        let ticket = alignGeneration
        alignTrackID = track.id
        alignState = .preparing
        let file = library.url(of: track)
        let report: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor [weak self] in self?.report(value, for: ticket) }
        }
        alignTask = Task { [weak self, aligner, extractor, endpoint] in
            let outcome: Result<AlignResult, AlignError>?
            do {
                guard let target = await endpoint() else { throw AlignError.notPaired }
                let pcm = try await extractor.pcm16kMono(for: track, file: file)
                try Task.checkCancellation()
                guard let request = AlignRequest.make(track: track, lyrics: source, pcm: pcm) else {
                    throw AlignError.refused("unsupported")
                }
                if self?.alignGeneration == ticket { self?.alignState = .sending }
                let result = try await aligner.align(request, endpoint: target, progress: report)
                outcome = .success(result)
            } catch is CancellationError {
                outcome = nil
            } catch let error as AlignError {
                outcome = .failure(error)
            } catch {
                outcome = .failure(.refused("audioFailed"))
            }
            guard let self, self.alignGeneration == ticket, let outcome else { return }
            self.alignTask = nil
            switch outcome {
            case let .success(result):
                await self.changeLyrics(track) {
                    $0.timed = .init(sourceKey: LyricsStore.key(source), lyrics: result.lyrics, model: result.model)
                    $0.ignoresTimed = false
                }
                if self.alignGeneration == ticket { self.alignState = .applied }
            case let .failure(error):
                self.alignState = .failed(error)
            }
        }
    }

    private func report(_ value: Double, for ticket: Int) {
        guard alignGeneration == ticket, alignTask != nil, alignState != .applied else { return }
        alignState = .working(value)
    }

    public func waitForAlignment() async { await alignTask?.value }
}
