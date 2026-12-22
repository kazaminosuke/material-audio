// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

public struct AppSettings: Codable, Equatable, Sendable {
    public enum Appearance: String, Codable, Sendable, CaseIterable { case system, light, dark }
    public enum LyricsMode: String, Codable, Sendable, CaseIterable { case words, lines, plain }
    public enum Quality: UInt32, Codable, Sendable, CaseIterable { case automatic = 0, aac = 1, low = 2 }
    public var appearance = Appearance.system
    public var reduceMotion = false
    public var lyricsMode = LyricsMode.words
    public var autoplay = true
    public var quality = Quality.automatic
    /// Ask other sources when the service's lyrics are missing or coarse.
    public var externalLyrics = true
    /// and for the person's own files, which sends their tags out
    public var searchLocalLyrics = false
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

/// Decodes with the core, so what is timed is what plays.
public struct CoreAudioExtractor: AudioExtractor {
    private let bridge: CoreBridge
    public init(bridge: CoreBridge) { self.bridge = bridge }
    public func pcm16kMono(for track: Track, file: URL?) async throws -> Data {
        if let id = track.videoID { return try await bridge.hear("youtube:track:" + id) }
        guard let file else { throw CocoaError(.fileNoSuchFile) }
        return try await bridge.hear(file.path)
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
    public let account: AccountModel
    public private(set) var home: Loadable<HomePage> = .loading
    public private(set) var loadingMore = false
    /// the signed-in account's playlists that songs can be added to
    public private(set) var accountPlaylists: [Card] = []
    /// a change to the account that did not go through
    public var actionFailed = false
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
            engine.qualityChanged(settings.quality)
            if settings.externalLyrics != oldValue.externalLyrics
                || settings.searchLocalLyrics != oldValue.searchLocalLyrics {
                reloadLyrics()
            }
            if settings.automaticPCTiming && !oldValue.automaticPCTiming { alignAutomatically() }
        }
    }

    @ObservationIgnored private let engine: PlaybackEngine
    @ObservationIgnored private let embeddedLyrics: @Sendable (URL) -> String?
    @ObservationIgnored private let searchDelayMs: Int
    @ObservationIgnored private var started = false
    @ObservationIgnored private var homeTicket = 0
    /// the catalog's words for songs heard since launch
    @ObservationIgnored private var found: [String: String] = [:]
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

    public init(directory: URL, catalog: CatalogService, engine: PlaybackEngine, session: SessionHost,
                secrets: SecretStore, aligner: RemoteLyricsAligner, extractor: AudioExtractor,
                endpoint: @escaping @MainActor () async -> AlignEndpoint?, queue: PlayQueue = PlayQueue(),
                embeddedLyrics: @escaping @Sendable (URL) -> String? = { _ in nil }, searchDelayMs: Int = 350,
                retrySleep: @escaping @Sendable (Int) async throws -> Void = {
                    try await Task.sleep(for: .seconds($0))
                }) {
        self.catalog = catalog
        self.engine = engine
        self.aligner = aligner
        self.extractor = extractor
        self.endpoint = endpoint
        self.embeddedLyrics = embeddedLyrics
        self.searchDelayMs = searchDelayMs
        let library = LibraryStore(directory: directory)
        self.library = library
        lyricsStore = LyricsStore(directory: directory.appendingPathComponent("Lyrics", isDirectory: true))
        settingsFile = directory.appendingPathComponent("settings.json")
        settings = load(AppSettings.self, from: settingsFile) ?? AppSettings()
        account = AccountModel(host: session, catalog: catalog, store: secrets)
        player = PlayerModel(engine: engine, catalog: catalog, queue: queue, sleep: retrySleep)
        player.autoplay = settings.autoplay
        engine.qualityChanged(settings.quality)
        player.didChangeTrack = { [weak self] in self?.trackChanged() }
        player.isSignedIn = { [weak self] in self?.account.isSignedIn ?? false }
        account.didChange = { [weak self] in
            Task { @MainActor [weak self] in await self?.loadHome() }
            Task { @MainActor [weak self] in await self?.loadAccountPlaylists() }
        }
    }

    /// Once per launch, however often the system makes a new window: taking
    /// up the sign-in again would stop what plays.
    public func start() async {
        guard !started else { return }
        started = true
        // The first page is another one with an account, and a request under
        // way when the account changes comes to nothing.
        await account.restore()
        if !account.isSignedIn { await loadHome() }
    }

    public func track(_ id: String) -> Track? { player.track(id) ?? library.track(id) }

    public func tracks(_ ids: [String]) -> [Track] { ids.compactMap(track) }

    // MARK: browsing

    private static func catalogError(_ error: Error) -> CatalogError { error as? CatalogError ?? .failed }

    public func loadHome() async {
        homeTicket += 1
        let ticket = homeTicket
        if home.value == nil { home = .loading }
        do {
            let page = try await catalog.home(continuation: nil)
            if ticket == homeTicket { home = .loaded(page) }
        } catch {
            if ticket == homeTicket { home = .failed }
        }
    }

    public func loadMoreHome() async {
        guard !loadingMore, var page = home.value, let cursor = page.continuation else { return }
        loadingMore = true
        defer { loadingMore = false }
        let ticket = homeTicket
        guard let more = try? await catalog.home(continuation: cursor), ticket == homeTicket else { return }
        page.shelves += more.shelves
        page.continuation = more.continuation == cursor ? nil : more.continuation
        home = .loaded(page)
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
        searching = Task { [weak self, catalog, searchDelayMs] in
            // not a request for every keystroke
            if searchDelayMs > 0 { try? await Task.sleep(for: .milliseconds(searchDelayMs)) }
            if Task.isCancelled { return }
            var answer: SearchResults?
            do { answer = try await catalog.search(text) } catch {}
            if Task.isCancelled { return }
            guard let self else { return }
            let local = self.filteredImports(text)
            if answer == nil && local.isEmpty {
                self.searchState = .failed
            } else {
                var results = answer ?? SearchResults()
                results.tracks = local + results.tracks
                self.searchState = .loaded(results)
            }
        }
    }

    public func waitForSearch() async { await searching?.value }

    public func loadMoreSongs() async {
        guard !loadingMore, var results = searchState.value, let cursor = results.continuation else { return }
        loadingMore = true
        defer { loadingMore = false }
        let text = query
        guard let more = try? await catalog.moreSongs(text, continuation: cursor), query == text else { return }
        let seen = Set(results.tracks.map(\.id))
        results.tracks += more.tracks.filter { !seen.contains($0.id) }
        results.continuation = more.continuation == cursor ? nil : more.continuation
        searchState = .loaded(results)
    }

    /// The next part of a long playlist added to what is shown.
    public func more(_ route: CatalogRoute, after page: CollectionPage) async -> CollectionPage? {
        guard let cursor = page.continuation,
              let next = try? await catalog.page(route, continuation: cursor) else { return nil }
        var page = page
        let seen = Set(page.tracks.map(\.id))
        page.tracks += next.tracks.filter { !seen.contains($0.id) }
        page.continuation = next.continuation == cursor ? nil : next.continuation
        page.itemIDs.merge(next.itemIDs) { first, _ in first }
        return page
    }

    public func filteredImports(_ filter: String) -> [Track] {
        library.imports.filter { matches(filter, [$0.title, $0.artist, $0.album]) }
    }

    public func deleteImport(_ id: String) {
        library.deleteImport(id)
        lyricsStore.forget(id)
        player.purge(id)
    }

    // MARK: the account

    /// A change to the account. false, and `actionFailed`, when refused.
    @discardableResult
    public func perform(_ action: CatalogAction) async -> Bool {
        do {
            try await catalog.perform(action)
            return true
        } catch {
            actionFailed = true
            return false
        }
    }

    public func loadAccountPlaylists() async {
        guard account.isSignedIn else {
            accountPlaylists = []
            return
        }
        let found = try? await catalog.library(.playlists, continuation: nil)
        if account.isSignedIn { accountPlaylists = found?.cards.filter(\.owned) ?? [] }
    }

    /// Sign in with what the paired PC hands over. Throws an `AlignError`.
    public func signInFromPC() async throws {
        guard let endpoint = await endpoint() else { throw AlignError.notPaired }
        await account.signIn(try await aligner.session(endpoint: endpoint))
    }

    public func signOut() async {
        // it plays through the account
        if player.current?.videoID != nil { player.pause() }
        await account.signOut()
    }

    /// Kept on this iPad at once, and on the account when signed in.
    public func toggleLike(_ track: Track) async {
        let on = !library.isLiked(track.id)
        library.setLiked(track, on)
        guard account.isSignedIn, let id = track.videoID else { return }
        if !(await perform(.like(videoID: id, on))) { library.setLiked(track, !on) }
    }

    // MARK: lyrics

    private func trackChanged() {
        if let current = player.current { library.played(current) }
        reloadLyrics()
    }

    private func reloadLyrics() {
        lyricsTask?.cancel()
        lyrics = nil
        hasPCTiming = false
        guard let track = player.current else {
            lyricsOffsetMs = 0
            lyricsLoading = false
            return
        }
        lyricsLoading = true
        lyricsOffsetMs = lyricsStore.record(for: track.id).offsetMs
        lyricsTask = Task { [weak self] in await self?.findLyrics(track) }
    }

    /// The person's own words, else the file's or the service's, shown as soon
    /// as they arrive and then bettered from other sources.
    private func findLyrics(_ track: Track) async {
        func stale() -> Bool { Task.isCancelled || player.current?.id != track.id }
        if lyricsStore.record(for: track.id).userText == nil {
            var base: CatalogLyrics?
            if let file = library.url(of: track) {
                base = await Task.detached { [embeddedLyrics] in embeddedLyrics(file) }.value
                    .map { CatalogLyrics(text: $0) }
            } else {
                base = await catalog.lyrics(for: track)
            }
            if stale() { return }
            found[track.id] = base?.text
            if base != nil { show(track) }
            let coarse = base.map { Lyrics.parse($0.text)?.timing != .word } ?? true
            if settings.externalLyrics && coarse && (!track.isLocalFile || settings.searchLocalLyrics) {
                var asked = track
                if asked.durationMs <= 0 {
                    await player.waitForLoad()
                    asked.durationMs = player.durationMs
                }
                if let better = await catalog.betterLyrics(for: asked, than: base), !stale() {
                    found[track.id] = better.text
                }
                if stale() { return }
            }
        }
        show(track)
        lyricsLoading = false
        alignAutomatically()
    }

    private func show(_ track: Track) {
        let record = lyricsStore.record(for: track.id)
        lyricsOffsetMs = record.offsetMs
        hasPCTiming = record.timed != nil
        lyrics = LyricsStore.resolve(record: record, catalogText: found[track.id],
                                     durationMs: track.durationMs > 0 ? track.durationMs : player.durationMs)
    }

    public func waitForLyrics() async { await lyricsTask?.value }

    private func changeLyrics(_ track: Track, _ change: (inout LyricsRecord) -> Void) {
        do { try lyricsStore.update(track.id, change) } catch { saveFailed = true }
        if player.current?.id == track.id { show(track) }
    }

    /// Replace a song's lyrics; an empty text goes back to the catalog's.
    /// false when nothing in the text could be sung.
    @discardableResult
    public func setLyricsText(_ text: String, for track: Track) async -> Bool {
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !empty && (text.utf8.count > 256 * 1024 || Lyrics.parse(text) == nil) { return false }
        if alignTrackID == track.id { cancelAlignment() }
        changeLyrics(track) {
            $0.userText = empty ? nil : text
            $0.ignoresTimed = false
        }
        // The original may not have been looked for while other words were kept.
        if empty && player.current?.id == track.id && found[track.id] == nil { reloadLyrics() }
        return true
    }

    public func userLyricsText(for track: Track) async -> String {
        if let text = lyricsStore.record(for: track.id).userText { return text }
        return found[track.id] ?? ""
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
    public func setUsesPCTiming(_ use: Bool) {
        guard let track = player.current else { return }
        changeLyrics(track) { $0.ignoresTimed = !use }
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
        guard var track = player.current, let source = lyrics?.source else { return }
        if track.durationMs <= 0 { track.durationMs = player.durationMs }
        cancelAlignment()
        let ticket = alignGeneration
        alignTrackID = track.id
        alignState = .preparing
        let file = library.url(of: track)
        let report: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor [weak self] in self?.report(value, for: ticket) }
        }
        alignTask = Task { [weak self, aligner, extractor, endpoint, track] in
            let outcome: Result<AlignResult, AlignError>?
            do {
                guard let target = await endpoint() else { throw AlignError.notPaired }
                // known before the whole song is decoded for it
                guard AlignRequest.make(track: track, lyrics: source, pcm: Data()) != nil else {
                    throw AlignError.refused("unsupported")
                }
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
            guard let self, self.alignGeneration == ticket else { return }
            guard let outcome else { return self.cancelAlignment() }
            self.alignTask = nil
            switch outcome {
            case let .success(result):
                self.changeLyrics(track) {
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
