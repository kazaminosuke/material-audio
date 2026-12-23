// SPDX-License-Identifier: GPL-3.0-or-later
// Listening statistics aggregation and calendar builder (src/stats/StatsAggregator.cpp).
import Foundation

/// The stretch of listening covered by stats.
public enum StatsPeriod: Int, CaseIterable, Codable, Hashable, Sendable {
    case today = 0
    case weeks4 = 1
    case months6 = 2
    case all = 3
}

/// One row in a top list or recent plays list.
public struct StatEntry: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var subtitle: String
    public var artworkURL: String?
    public var plays: Int
    public var listenedMs: Int
    public var share: Double
    public var track: Track?
    public var card: Card?
    public var at: Date?

    public init(id: String, name: String, subtitle: String = "", artworkURL: String? = nil,
                plays: Int = 0, listenedMs: Int = 0, share: Double = 0,
                track: Track? = nil, card: Card? = nil, at: Date? = nil) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.plays = plays
        self.listenedMs = listenedMs
        self.share = share
        self.track = track
        self.card = card
        self.at = at
    }
}

/// Calendar day key independent of time-of-day.
public struct StatsDay: Hashable, Comparable, Sendable {
    public var year: Int
    public var month: Int
    public var day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(_ date: Date, calendar: Calendar = .current) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        self.year = c.year ?? 1970
        self.month = c.month ?? 1
        self.day = c.day ?? 1
    }

    public func date(in calendar: Calendar = .current) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    public static func < (lhs: StatsDay, rhs: StatsDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }
}

public struct StatsSnapshot: Sendable {
    public var plays = 0
    public var listenedMs = 0
    public var uniqueTracks = 0
    public var uniqueArtists = 0
    public var uniqueAlbums = 0
    public var topTracks: [StatEntry] = []
    public var topArtists: [StatEntry] = []
    public var topAlbums: [StatEntry] = []
    public var topGenres: [StatEntry] = []
    public var recent: [StatEntry] = []
    public var hourly: [Int] = Array(repeating: 0, count: 24)
    public var weekdays: [Int] = Array(repeating: 0, count: 7)
    public var daily: [StatsDay: Int] = [:]
    public var streakDays = 0
    public var activeDays = 0

    public init() {}
}

public enum StatsAggregator {
    public static let topLimit = 50
    public static let recentLimit = 20

    public static func periodStart(_ period: StatsPeriod, now: Date, calendar: Calendar = .current) -> Date? {
        switch period {
        case .today: return calendar.startOfDay(for: now)
        case .weeks4: return calendar.date(byAdding: .day, value: -28, to: now)
        case .months6: return calendar.date(byAdding: .month, value: -6, to: now)
        case .all: return nil
        }
    }

    public static func streakEnding(at today: StatsDay, daily: [StatsDay: Int], calendar: Calendar = .current) -> Int {
        guard var cursor = today.date(in: calendar) else { return 0 }
        func played(_ date: Date) -> Bool { (daily[StatsDay(date, calendar: calendar)] ?? 0) > 0 }
        if !played(cursor) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: cursor) else { return 0 }
            cursor = yesterday
        }
        var streak = 0
        while played(cursor) {
            streak += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return streak
    }

    public static func aggregate(
        records: [PlayRecord],
        period: StatsPeriod,
        now: Date = Date(),
        genres: [String: [String]] = [:],
        resolvedArtists: [String: Card] = [:],
        calendar: Calendar = .current
    ) -> StatsSnapshot {
        var snapshot = StatsSnapshot()
        let start = periodStart(period, now: now, calendar: calendar)

        var knownByName: [String: Card] = [:]
        for (key, card) in resolvedArtists where !card.id.isEmpty {
            knownByName[key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = card
        }
        for record in records {
            let candidates = record.track.artists.isEmpty && !record.track.artistID.isEmpty
                ? [Card(kind: .artist, id: record.track.artistID, title: record.track.artist)]
                : record.track.artists
            for artist in candidates where !artist.id.isEmpty {
                let key = artist.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !key.isEmpty else { continue }
                if var existing = knownByName[key] {
                    if existing.artworkURL == nil, let url = artist.artworkURL {
                        existing.artworkURL = url
                        knownByName[key] = existing
                    }
                } else {
                    knownByName[key] = artist
                }
            }
        }

        var tracks: [String: StatEntry] = [:]
        var artists: [String: StatEntry] = [:]
        var albums: [String: StatEntry] = [:]
        var genreTallies: [String: StatEntry] = [:]
        var activeDays = Set<StatsDay>()

        for record in records {
            let day = StatsDay(record.startedAt, calendar: calendar)
            snapshot.daily[day, default: 0] += 1
            if let start, record.startedAt < start { continue }

            let song = record.track
            snapshot.plays += 1
            snapshot.listenedMs += record.listenedMs

            let comps = calendar.dateComponents([.hour, .weekday], from: record.startedAt)
            let hour = min(max(comps.hour ?? 0, 0), 23)
            let weekday = ((comps.weekday ?? 2) + 5) % 7 // Monday = 0 ... Sunday = 6
            snapshot.hourly[hour] += 1
            snapshot.weekdays[weekday] += 1
            activeDays.insert(day)

            tally(&tracks, key: song.id, record: record) {
                StatEntry(id: song.id, name: song.title, subtitle: song.artist, artworkURL: song.artworkURL, track: song)
            }

            let songArtists = artistsOf(song, knownByName: knownByName)
            var songGenres = Set<String>()
            for artist in songArtists {
                let key = artist.id.isEmpty ? "name:" + artist.title.lowercased() : artist.id
                tally(&artists, key: key, record: record, describe: {
                    StatEntry(id: key, name: artist.title, artworkURL: artist.artworkURL, card: artist)
                }, enrich: { entry in
                    if entry.artworkURL == nil, let url = artist.artworkURL {
                        entry.artworkURL = url
                        entry.card?.artworkURL = url
                    }
                    if entry.card?.id.isEmpty == true, !artist.id.isEmpty {
                        entry.card?.id = artist.id
                    }
                })
                if !artist.id.isEmpty, let list = genres[artist.id] {
                    songGenres.formUnion(list)
                }
            }
            for genre in songGenres {
                tally(&genreTallies, key: genre, record: record) {
                    StatEntry(id: genre, name: genre)
                }
            }

            let albumKey: String
            if !song.albumID.isEmpty {
                albumKey = song.albumID
            } else if !song.album.isEmpty {
                albumKey = "name:\(song.album.lowercased())|\(song.artist.lowercased())"
            } else {
                albumKey = ""
            }
            if !albumKey.isEmpty {
                tally(&albums, key: albumKey, record: record) {
                    let card = Card(kind: .album, id: song.albumID, title: song.album, detail: song.artist,
                                    artworkURL: song.artworkURL)
                    return StatEntry(id: albumKey, name: song.album, subtitle: song.artist,
                                     artworkURL: song.artworkURL, card: card)
                }
            }
        }

        snapshot.uniqueTracks = tracks.count
        snapshot.uniqueArtists = artists.count
        snapshot.uniqueAlbums = albums.count
        snapshot.activeDays = activeDays.count
        snapshot.topTracks = ranked(Array(tracks.values))
        snapshot.topArtists = ranked(Array(artists.values))
        snapshot.topAlbums = ranked(Array(albums.values))
        snapshot.topGenres = ranked(Array(genreTallies.values))
        snapshot.streakDays = streakEnding(at: StatsDay(now, calendar: calendar), daily: snapshot.daily,
                                           calendar: calendar)

        let latest = records.enumerated().sorted { lhs, rhs in
            if lhs.element.startedAt != rhs.element.startedAt {
                return lhs.element.startedAt > rhs.element.startedAt
            }
            return lhs.offset < rhs.offset
        }
        snapshot.recent = latest.prefix(recentLimit).enumerated().map { index, pair in
            let record = pair.element
            let ms = Int64((record.startedAt.timeIntervalSince1970 * 1000.0).rounded())
            return StatEntry(id: "\(record.track.id)@\(ms)-\(index)", name: record.track.title,
                             subtitle: record.track.artist, artworkURL: record.track.artworkURL,
                             plays: 1, listenedMs: record.listenedMs, share: 0,
                             track: record.track, at: record.startedAt)
        }
        return snapshot
    }

    public static func reorder(_ entries: [StatEntry], rankByTime: Bool) -> [StatEntry] {
        var sorted = entries
        if rankByTime {
            sorted.sort { lhs, rhs in
                if lhs.listenedMs != rhs.listenedMs { return lhs.listenedMs > rhs.listenedMs }
                if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        } else {
            sorted.sort { lhs, rhs in
                if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
                if lhs.listenedMs != rhs.listenedMs { return lhs.listenedMs > rhs.listenedMs }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }
        let top = sorted.reduce(0.0) { max($0, rankByTime ? Double($1.listenedMs) : Double($1.plays)) }
        for index in sorted.indices {
            let value = rankByTime ? Double(sorted[index].listenedMs) : Double(sorted[index].plays)
            sorted[index].share = top > 0 ? min(1.0, max(0.0, value / top)) : 0.0
        }
        return sorted
    }

    /// 53 weeks Monday-first ending in the week of `today`, `-1` for future days.
    public static func calendar(
        for daily: [StatsDay: Int],
        today: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = Strings.locale
    ) -> (weeks: [[Int]], months: [(index: Int, name: String)], max: Int, total: Int) {
        let weekCount = 53
        let todayDay = StatsDay(today, calendar: calendar)
        let todayStart = calendar.startOfDay(for: today)
        let weekday = ((calendar.component(.weekday, from: todayStart) + 5) % 7) // Monday = 0
        guard let lastMonday = calendar.date(byAdding: .day, value: -weekday, to: todayStart),
              let first = calendar.date(byAdding: .day, value: -7 * (weekCount - 1), to: lastMonday) else {
            return ([], [], 0, 0)
        }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        let shortMonths = formatter.shortStandaloneMonthSymbols ?? formatter.shortMonthSymbols ?? []

        var weeks: [[Int]] = []
        weeks.reserveCapacity(weekCount)
        var months: [(index: Int, name: String)] = []
        var maximum = 0
        var total = 0
        var shownMonth = -1

        for week in 0 ..< weekCount {
            var days: [Int] = []
            days.reserveCapacity(7)
            guard let monday = calendar.date(byAdding: .day, value: 7 * week, to: first) else { continue }
            for offset in 0 ..< 7 {
                guard let date = calendar.date(byAdding: .day, value: offset, to: monday) else { continue }
                let day = StatsDay(date, calendar: calendar)
                if day > todayDay {
                    days.append(-1)
                    continue
                }
                let count = daily[day] ?? 0
                if count > maximum { maximum = count }
                total += count
                days.append(count)
                if offset == 0 && day.month != shownMonth {
                    shownMonth = day.month
                    if week > 0 || day.day <= 7 {
                        let name = shortMonths.indices.contains(day.month - 1)
                            ? shortMonths[day.month - 1]
                            : String(day.month)
                        months.append((index: week, name: name))
                    }
                }
            }
            weeks.append(days)
        }
        return (weeks, months, maximum, total)
    }

    private static func ranked(_ list: [StatEntry]) -> [StatEntry] {
        let sorted = list.sorted { a, b in
            if a.plays != b.plays { return a.plays > b.plays }
            if a.listenedMs != b.listenedMs { return a.listenedMs > b.listenedMs }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        return Array(sorted.prefix(topLimit))
    }

    private static func tally(
        _ map: inout [String: StatEntry],
        key: String,
        record: PlayRecord,
        describe: () -> StatEntry,
        enrich: ((inout StatEntry) -> Void)? = nil
    ) {
        guard !key.isEmpty else { return }
        if var existing = map[key] {
            enrich?(&existing)
            existing.plays += 1
            existing.listenedMs += record.listenedMs
            map[key] = existing
        } else {
            var entry = describe()
            entry.plays = 1
            entry.listenedMs = record.listenedMs
            map[key] = entry
        }
    }

    static func isMetadataNoise(_ segment: String) -> Bool {
        let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.isEmpty { return true }
        if lower == "song" || lower == "video" || trimmed == "曲" || trimmed == "動画" { return true }
        if lower.contains("play") || lower.contains("view")
            || trimmed.contains("回視聴") || trimmed.contains("回再生") { return true }
        var hasColon = false
        for ch in lower {
            if ch == ":" { hasColon = true }
            else if !ch.isNumber { return false }
        }
        return hasColon
    }

    private static func resolveArtist(_ artist: Card, knownByName: [String: Card]) -> Card {
        var resolved = artist
        resolved.title = artist.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = resolved.title.lowercased()
        guard !key.isEmpty, let known = knownByName[key] else { return resolved }
        if resolved.id.isEmpty && !known.id.isEmpty { resolved.id = known.id }
        if resolved.artworkURL == nil, let url = known.artworkURL { resolved.artworkURL = url }
        return resolved
    }

    private static func artistsOf(_ track: Track, knownByName: [String: Card]) -> [Card] {
        if !track.artists.isEmpty {
            let resolved = track.artists.map { resolveArtist($0, knownByName: knownByName) }
                .filter { !$0.title.isEmpty || !$0.id.isEmpty }
            if !resolved.isEmpty { return resolved }
        }
        let dotParts = track.artist.split(separator: "•").map(String.init)
        var chunks = dotParts.filter { !isMetadataNoise($0) }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if chunks.isEmpty {
            let trimmed = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { chunks.append(trimmed) }
        }
        var seen = Set<String>()
        var result: [Card] = []
        for chunk in chunks {
            let parts = chunk.contains(", ")
                ? chunk.components(separatedBy: ", ")
                : chunk.components(separatedBy: "、")
            for raw in parts {
                let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { continue }
                let id = result.isEmpty ? track.artistID : ""
                let card = Card(kind: .artist, id: id, title: name)
                result.append(resolveArtist(card, knownByName: knownByName))
            }
        }
        return result
    }
}
