// SPDX-License-Identifier: GPL-3.0-or-later
// Debounced catalog search, suggestions, filters, recent queries, playback history and link navigation.
import Foundation
import Observation

@MainActor
@Observable
public final class Search {
    public typealias Filter = CatalogSearchFilter

    public nonisolated static let catchphrase = "i mean i guess bro"
    public nonisolated static let recentLimit = 20
    public nonisolated static let historyLimit = 20
    public nonisolated static let historyPreviewLimit = 8
    public nonisolated static let defaultSearchDelayMs = 350
    public nonisolated static let defaultSuggestionDelayMs = 200

    private struct StoredHistory: Codable {
        var recent: [String] = []
        var played: [Track] = []
    }

    public var query: String = "" {
        didSet {
            if query != oldValue { handleQueryChanged() }
        }
    }

    public var filter: Filter = .all {
        didSet {
            if filter != oldValue { restartSearch() }
        }
    }

    public private(set) var songs: [Track] = []
    public private(set) var albums: [Card] = []
    public private(set) var artists: [Card] = []
    public private(set) var playlists: [Card] = []
    public private(set) var podcasts: [Card] = []
    public private(set) var searching = false
    public private(set) var failed = false
    public private(set) var loadingMore = false
    public private(set) var suggestions: [String] = []
    public private(set) var recent: [String] = []
    public private(set) var history: [Track] = []

    public var hasResults: Bool {
        !songs.isEmpty || !albums.isEmpty || !artists.isEmpty || !playlists.isEmpty || !podcasts.isEmpty
    }

    public var canLoadMore: Bool {
        filter != .all && nextCursor != nil
    }

    public var historyPreview: [Track] {
        Array(history.prefix(Self.historyPreviewLimit))
    }

    public var isCatchphrase: Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == Self.catchphrase
    }

    public var isLink: Bool {
        let lower = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("youtube:")
    }

    public var parsedLink: YouTubeMusicLink? {
        YouTubeMusicLink.parse(query)
    }

    public var link: Page? {
        guard let parsed = parsedLink else { return nil }
        switch parsed.kind {
        case .album: return .album(Card(kind: .album, id: parsed.id, title: ""))
        case .artist: return .artist(Card(kind: .artist, id: parsed.id, title: ""))
        case .playlist: return .playlist(Card(kind: .playlist, id: parsed.id, title: ""))
        case .podcast: return .podcast(Card(kind: .podcast, id: parsed.id, title: ""))
        case .track: return nil
        }
    }

    @ObservationIgnored public var onOpenPage: ((Page) -> Void)?
    @ObservationIgnored public var onPlayTrack: ((Track) -> Void)?
    @ObservationIgnored public var onResultsLoaded: (([Track]) -> Void)?

    @ObservationIgnored private let catalog: any CatalogService
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let historyPause: HistoryPause
    @ObservationIgnored private let errors: Errors
    @ObservationIgnored private let storageURL: URL?
    @ObservationIgnored private let searchDelayMs: Int
    @ObservationIgnored private let suggestionDelayMs: Int

    private var nextCursor: String?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var suggestionTask: Task<Void, Never>?
    @ObservationIgnored private var linkTask: Task<Void, Never>?
    @ObservationIgnored private var searchGeneration = 0
    @ObservationIgnored private var suggestionGeneration = 0

    public init(catalog: any CatalogService, settings: Settings, historyPause: HistoryPause,
                errors: Errors, directory: URL? = nil,
                searchDelayMs: Int = Search.defaultSearchDelayMs,
                suggestionDelayMs: Int = Search.defaultSuggestionDelayMs) {
        self.catalog = catalog
        self.settings = settings
        self.historyPause = historyPause
        self.errors = errors
        self.storageURL = directory?.appendingPathComponent("search-history.json")
        self.searchDelayMs = max(0, searchDelayMs)
        self.suggestionDelayMs = max(0, suggestionDelayMs)
        loadStored()
    }

    deinit {
        searchTask?.cancel()
        suggestionTask?.cancel()
        linkTask?.cancel()
    }

    // MARK: - Actions

    public func loadMore() {
        guard !searching, !loadingMore, let cursor = nextCursor, filter != .all else { return }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        loadingMore = true
        searchGeneration += 1
        let gen = searchGeneration
        let activeFilter = filter
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            await self?.runSearch(term: term, filter: activeFilter, continuation: cursor, generation: gen, immediate: true)
        }
    }

    public func retry() {
        guard failed else { return }
        restartSearch(immediate: true)
    }

    public func useSuggestion(_ suggestion: String) {
        guard suggestions.contains(suggestion) else { return }
        query = suggestion
        suggestionTask?.cancel()
        suggestionGeneration += 1
        suggestions = []
        recordRecent(suggestion)
    }

    public func useRecent(_ term: String) {
        let clean = Self.cleanTerm(term)
        guard !clean.isEmpty else { return }
        recordRecent(clean)
        if query == clean {
            restartSearch(immediate: true)
        } else {
            query = clean
        }
    }

    public func removeRecent(_ term: String) {
        let before = recent.count
        recent.removeAll { $0 == term }
        if recent.count != before { persist() }
    }

    public func clearRecent() {
        guard !recent.isEmpty else { return }
        recent = []
        persist()
    }

    /// Commits the current search box on Enter / Return: opens a pasted link or saves & runs the search immediately.
    public func commit() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isCatchphrase else { return }
        if isLink {
            openLink()
            return
        }
        recordRecent(trimmed)
        suggestionTask?.cancel()
        suggestionGeneration += 1
        suggestions = []
        if searching || !hasResults {
            restartSearch(immediate: true)
        }
    }

    public func openLink() {
        guard isLink else { return }
        guard let parsed = parsedLink else {
            errors.show(tr("This YouTube Music link is unsupported."))
            return
        }
        if let page = link {
            onOpenPage?(page)
            return
        }
        if parsed.kind == .track {
            linkTask?.cancel()
            searching = true
            linkTask = Task { [weak self] in
                guard let self else { return }
                // A query typed meanwhile has the say.
                defer { if !Task.isCancelled { self.searching = false } }
                do {
                    let track = try await self.catalog.track(parsed.id)
                    guard !Task.isCancelled else { return }
                    if let track {
                        self.onPlayTrack?(track)
                    } else {
                        self.errors.show(tr("This YouTube Music link is unsupported."))
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self.errors.show((error as? CatalogError) == .unreachable
                        ? tr("Could not load search results.") : tr("This YouTube Music link is unsupported."))
                }
            }
        }
    }

    public func played(_ track: Track) {
        recordRecent(query)
        guard !historyPause.paused else { return }
        history.removeAll { $0.id == track.id }
        history.insert(track, at: 0)
        if history.count > Self.historyLimit {
            history = Array(history.prefix(Self.historyLimit))
        }
        persist()
    }

    public func clearHistory() {
        guard !history.isEmpty else { return }
        history = []
        persist()
    }

    /// Call when `settings.saveSearchHistory` is turned off.
    public func syncSaveSearchHistory() {
        if !settings.saveSearchHistory && !recent.isEmpty {
            recent = []
            persist()
        }
    }

    public func clearAccountData() {
        clearResults()
        clearRecent()
        clearHistory()
    }

    public func waitForSearch() async {
        if let task = searchTask { await task.value }
        if let task = linkTask { await task.value }
    }

    public func waitForSuggestions() async {
        if let task = suggestionTask { await task.value }
    }

    // MARK: - Internals

    private func handleQueryChanged() {
        suggestionTask?.cancel()
        suggestionGeneration += 1
        suggestions = []
        restartSearch(immediate: false)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && !isCatchphrase && !isLink {
            let gen = suggestionGeneration
            suggestionTask = Task { [weak self] in
                await self?.loadSuggestions(term: trimmed, generation: gen)
            }
        }
    }

    private func restartSearch(immediate: Bool = false) {
        searchTask?.cancel()
        linkTask?.cancel()
        searchGeneration += 1
        nextCursor = nil
        failed = false
        loadingMore = false
        clearResults()

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isCatchphrase, !isLink else { return }
        searching = true
        let gen = searchGeneration
        let activeFilter = filter
        searchTask = Task { [weak self] in
            await self?.runSearch(term: trimmed, filter: activeFilter, continuation: nil, generation: gen, immediate: immediate)
        }
    }

    private func clearResults() {
        songs = []
        albums = []
        artists = []
        playlists = []
        podcasts = []
        searching = false
    }

    private func loadSuggestions(term: String, generation: Int) async {
        if suggestionDelayMs > 0 {
            try? await Task.sleep(for: .milliseconds(suggestionDelayMs))
        }
        guard !Task.isCancelled, suggestionGeneration == generation else { return }
        do {
            let raw = try await catalog.searchSuggestions(term)
            guard !Task.isCancelled, suggestionGeneration == generation else { return }
            suggestions = raw.filter { !$0.isEmpty && $0 != term }
        } catch {
            // Suggestions are optional; search reports its own errors.
        }
    }

    private func runSearch(term: String, filter: Filter, continuation: String?, generation: Int, immediate: Bool) async {
        let more = continuation != nil
        if !more && !immediate && searchDelayMs > 0 {
            try? await Task.sleep(for: .milliseconds(searchDelayMs))
        }
        guard !Task.isCancelled, searchGeneration == generation else { return }
        do {
            let results = try await catalog.search(term, filter: filter, continuation: continuation)
            guard !Task.isCancelled, searchGeneration == generation else { return }
            let next = results.continuation
            nextCursor = (filter != .all && next != nil && next != continuation) ? next : nil
            if more {
                songs = Self.appendUnique(songs, results.tracks)
                albums = Self.appendUnique(albums, results.albums)
                artists = Self.appendUnique(artists, results.artists)
                playlists = Self.appendUnique(playlists, results.playlists)
                podcasts = Self.appendUnique(podcasts, results.podcasts)
            } else {
                songs = results.tracks
                albums = results.albums
                artists = results.artists
                playlists = results.playlists
                podcasts = results.podcasts
            }
            searching = false
            loadingMore = false
            failed = false
            onResultsLoaded?(results.tracks)
        } catch {
            guard !Task.isCancelled, searchGeneration == generation else { return }
            searching = false
            loadingMore = false
            if !more { failed = true }
            errors.show(tr("Could not load search results."))
        }
    }

    private func recordRecent(_ raw: String) {
        guard settings.saveSearchHistory, !historyPause.paused else { return }
        let clean = Self.cleanTerm(raw)
        guard !clean.isEmpty, clean.lowercased() != Self.catchphrase else { return }
        let lower = clean.lowercased()
        guard !lower.hasPrefix("https://"), !lower.hasPrefix("http://"), !lower.hasPrefix("youtube:") else { return }
        recent.removeAll { $0.caseInsensitiveCompare(clean) == .orderedSame }
        recent.insert(clean, at: 0)
        if recent.count > Self.recentLimit {
            recent = Array(recent.prefix(Self.recentLimit))
        }
        persist()
    }

    private func loadStored() {
        guard let storageURL, let stored = load(StoredHistory.self, from: storageURL) else { return }
        recent = settings.saveSearchHistory ? Array(stored.recent.prefix(Self.recentLimit)) : []
        history = Array(stored.played.prefix(Self.historyLimit))
    }

    private func persist() {
        guard let storageURL else { return }
        try? save(StoredHistory(recent: recent, played: history), to: storageURL)
    }

    private static func cleanTerm(_ term: String) -> String {
        let collapsed = term.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(collapsed.prefix(256))
    }

    private static func appendUnique<T: Identifiable>(_ existing: [T], _ incoming: [T]) -> [T] {
        var seen = Set(existing.map(\.id))
        var out = existing
        for item in incoming where seen.insert(item.id).inserted {
            out.append(item)
        }
        return out
    }
}
