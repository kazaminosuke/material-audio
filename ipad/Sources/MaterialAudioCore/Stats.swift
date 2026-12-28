// SPDX-License-Identifier: GPL-3.0-or-later
// Listening stats store (src/stats/StatsStore.h / StatsStore.cpp, local listening only).
import Foundation
import Observation

/// Listening statistics for the Stats page (mirrors `src/stats/StatsStore.h`).
@MainActor
@Observable
public final class Stats {
    public typealias Period = StatsPeriod

    public enum Source: Int, CaseIterable, Sendable {
        case local = 0
        case lastFm = 1
    }

    public var source: Source = .local

    public var period: Period = .weeks4 {
        didSet { if period != oldValue { refresh() } }
    }
    public var rankByTime = false {
        didSet { if rankByTime != oldValue { reorder() } }
    }
    public var tracking: Bool {
        get { settings.trackListening }
        set { settings.trackListening = newValue }
    }

    public var hasData: Bool { plays > 0 || !topTracks.isEmpty }
    public private(set) var plays = 0
    public private(set) var listenedMs = 0
    public private(set) var uniqueTracks = 0
    public private(set) var uniqueArtists = 0
    public private(set) var uniqueAlbums = 0
    public private(set) var streakDays = 0
    public private(set) var activeDays = 0
    public var peakHour: Int {
        guard let best = hourly.enumerated().max(by: { $0.element < $1.element }), best.element > 0 else { return -1 }
        return best.offset
    }

    public private(set) var topTracks: [StatEntry] = []
    public private(set) var topArtists: [StatEntry] = []
    public private(set) var topAlbums: [StatEntry] = []
    public private(set) var topGenres: [StatEntry] = []
    public private(set) var recent: [StatEntry] = []
    public var topTrackSongs: [Track] { topTracks.compactMap(\.track) }
    public var recentSongs: [Track] { recent.compactMap(\.track) }

    public private(set) var hourly: [Int] = Array(repeating: 0, count: 24)
    public private(set) var weekdays: [Int] = Array(repeating: 0, count: 7)
    public private(set) var calendarWeeks: [[Int]] = []
    public private(set) var calendarMonths: [(index: Int, name: String)] = []
    public private(set) var calendarMax = 0
    public private(set) var calendarTotal = 0
    public private(set) var historyCount = 0

    @ObservationIgnored public let history: PlayHistory
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let historyPause: HistoryPause
    @ObservationIgnored private let catalog: CatalogService?
    @ObservationIgnored private let cacheURL: URL?
    @ObservationIgnored private let exportDirectory: URL
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var snapshot = StatsSnapshot()
    @ObservationIgnored private var genres: [String: [String]] = [:]
    @ObservationIgnored private var artistArtwork: [String: String] = [:]
    @ObservationIgnored private var resolvedArtists: [String: Card] = [:]
    @ObservationIgnored private var artworkAsked = Set<String>()
    @ObservationIgnored private var artworkTask: Task<Void, Never>?

    private struct ArtistCacheEntry: Codable {
        var id: String?
        var name: String?
        var image: String?
        var genres: [String]?
    }

    private struct ArtistCacheFile: Codable {
        var artists: [String: ArtistCacheEntry] = [:]
    }

    public init(
        settings: Settings,
        history: PlayHistory,
        historyPause: HistoryPause,
        catalog: CatalogService? = nil,
        directory: URL? = nil,
        exportDirectory: URL? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .current
    ) {
        self.settings = settings
        self.history = history
        self.historyPause = historyPause
        self.catalog = catalog
        self.cacheURL = directory?.appendingPathComponent("artist-genres.json")
        self.exportDirectory = exportDirectory ?? FileManager.default.temporaryDirectory
        self.now = now
        self.calendar = calendar
        loadCache()
        refresh()
    }

    deinit {
        artworkTask?.cancel()
    }

    /// Records a listen from the player if tracking is enabled and history is not paused.
    public func record(_ listen: Listen) {
        record(track: listen.track, startedAt: listen.startedAt, listenedMs: listen.listenedMs)
    }

    public func record(track: Track, startedAt: Date, listenedMs: Int) {
        historyPause.check()
        guard tracking, !historyPause.paused else { return }
        if history.record(track, startedAt: startedAt, listenedMs: listenedMs) {
            refresh()
        }
    }

    public func refresh() {
        historyCount = history.records.count
        var next = StatsAggregator.aggregate(
            records: history.records,
            period: period,
            now: now(),
            genres: genres,
            resolvedArtists: resolvedArtists,
            calendar: calendar
        )
        for index in next.topArtists.indices where next.topArtists[index].artworkURL == nil {
            let entry = next.topArtists[index]
            let artistID = entry.card?.id ?? ""
            let found = (!artistID.isEmpty ? artistArtwork[artistID] : nil)
                ?? artistArtwork["name:" + entry.name.lowercased()]
            if let found {
                next.topArtists[index].artworkURL = found
                next.topArtists[index].card?.artworkURL = found
            }
        }
        apply(next)
        fetchMissingArtistArtworks(from: next.topArtists)
    }

    /// Writes the listening history to a CSV file and returns its URL, or nil if empty or unwritable.
    public func exportHistory() -> URL? {
        guard !history.records.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let filename = "swiftify-listening-history-\(formatter.string(from: now())).csv"
        let url = exportDirectory.appendingPathComponent(filename)
        do {
            try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
            try history.toCSV().write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    public func waitForArtworks() async {
        await artworkTask?.value
    }

    private func apply(_ next: StatsSnapshot) {
        snapshot = next
        plays = next.plays
        listenedMs = next.listenedMs
        uniqueTracks = next.uniqueTracks
        uniqueArtists = next.uniqueArtists
        uniqueAlbums = next.uniqueAlbums
        streakDays = next.streakDays
        activeDays = next.activeDays
        hourly = next.hourly
        weekdays = next.weekdays
        let cal = StatsAggregator.calendar(for: next.daily, today: now(), calendar: calendar)
        calendarWeeks = cal.weeks
        calendarMonths = cal.months
        calendarMax = cal.max
        calendarTotal = cal.total
        reorder()
    }

    private func reorder() {
        topTracks = StatsAggregator.reorder(snapshot.topTracks, rankByTime: rankByTime)
        topArtists = StatsAggregator.reorder(snapshot.topArtists, rankByTime: rankByTime)
        topAlbums = StatsAggregator.reorder(snapshot.topAlbums, rankByTime: rankByTime)
        topGenres = StatsAggregator.reorder(snapshot.topGenres, rankByTime: rankByTime)
        recent = snapshot.recent
    }

    private func fetchMissingArtistArtworks(from entries: [StatEntry]) {
        guard let catalog, artworkTask == nil else { return }
        var missing: [(id: String, name: String)] = []
        for entry in entries {
            let id = entry.card?.id ?? ""
            let artKey = id.isEmpty ? "name:" + entry.name.lowercased() : id
            let needsLookup = entry.artworkURL == nil || id.isEmpty
            let name = entry.card?.title.isEmpty == false ? (entry.card?.title ?? entry.name) : entry.name
            if needsLookup, (!id.isEmpty || !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
               !artworkAsked.contains(artKey), missing.count < 20 {
                artworkAsked.insert(artKey)
                missing.append((id: id, name: name))
            }
        }
        guard !missing.isEmpty else { return }
        artworkTask = Task { [weak self, catalog, missing] in
            defer { self?.artworkTask = nil }
            guard let items = try? await catalog.artistArtworks(missing), !Task.isCancelled, let self else { return }
            var updated = false
            for item in items {
                if let url = item.artworkURL, !url.isEmpty {
                    if !item.id.isEmpty && self.artistArtwork[item.id] != url {
                        self.artistArtwork[item.id] = url
                        updated = true
                    }
                    if !item.name.isEmpty {
                        let nameKey = "name:" + item.name.lowercased()
                        if self.artistArtwork[nameKey] != url {
                            self.artistArtwork[nameKey] = url
                            updated = true
                        }
                    }
                }
                if !item.id.isEmpty && !item.name.isEmpty {
                    let lower = item.name.lowercased()
                    var card = self.resolvedArtists[lower] ?? Card(kind: .artist, id: item.id, title: item.name)
                    if card.id != item.id || (item.artworkURL != nil && card.artworkURL != item.artworkURL) {
                        card.id = item.id
                        card.title = item.name
                        if let url = item.artworkURL { card.artworkURL = url }
                        self.resolvedArtists[lower] = card
                        updated = true
                    }
                }
            }
            if updated {
                self.saveCache()
                self.refresh()
            }
        }
    }

    private func loadCache() {
        guard let cacheURL, let file = load(ArtistCacheFile.self, from: cacheURL) else { return }
        for (key, entry) in file.artists {
            if let list = entry.genres { genres[key] = list }
            if let image = entry.image, !image.isEmpty { artistArtwork[key] = image }
            if let id = entry.id, !id.isEmpty, key.hasPrefix("name:") {
                let lower = String(key.dropFirst(5))
                if !lower.isEmpty {
                    let name = (entry.name?.isEmpty == false ? entry.name! : lower)
                    resolvedArtists[lower] = Card(kind: .artist, id: id, title: name, artworkURL: entry.image)
                }
            }
        }
    }

    private func saveCache() {
        guard let cacheURL else { return }
        var keys = Set(genres.keys)
        keys.formUnion(artistArtwork.keys)
        for name in resolvedArtists.keys { keys.insert("name:" + name) }
        var entries: [String: ArtistCacheEntry] = [:]
        for key in keys {
            var entry = ArtistCacheEntry()
            if let list = genres[key] { entry.genres = list }
            if let image = artistArtwork[key] { entry.image = image }
            if key.hasPrefix("name:"), let resolved = resolvedArtists[String(key.dropFirst(5))], !resolved.id.isEmpty {
                entry.id = resolved.id
                entry.name = resolved.title
            }
            entries[key] = entry
        }
        try? save(ArtistCacheFile(artists: entries), to: cacheURL)
    }
}
