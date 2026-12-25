// SPDX-License-Identifier: GPL-3.0-or-later
// Rule-driven smart playlists over listening history and local files (src/library/SmartPlaylists.cpp).
import Foundation
import Observation

/// Definition of a smart playlist, mirroring the PC JSON schema.
public struct SmartPlaylist: Identifiable, Codable, Hashable, Sendable {
    public enum Match: String, Codable, Hashable, Sendable, CaseIterable {
        case all, any
    }

    public enum FieldKind: Hashable, Sendable {
        case text, number, days, source
    }

    public enum Field: String, Codable, Hashable, Sendable, CaseIterable {
        case title, artist, album, genre
        case plays, recentPlays, minutes, tempo, year
        case lastPlayed, firstPlayed
        case source

        public var kind: FieldKind {
            switch self {
            case .title, .artist, .album, .genre: return .text
            case .plays, .recentPlays, .minutes, .tempo, .year: return .number
            case .lastPlayed, .firstPlayed: return .days
            case .source: return .source
            }
        }

        public var ops: [Op] {
            switch kind {
            case .text: return [.contains, .lacks, .is]
            case .number: return [.atLeast, .atMost]
            case .days: return [.within, .before]
            case .source: return [.is]
            }
        }

        public var defaultOp: Op { ops[0] }

        public var defaultValue: String {
            switch self {
            case .title, .artist, .album, .genre: return ""
            case .plays: return "1"
            case .recentPlays: return "2"
            case .minutes: return "3"
            case .tempo: return "120"
            case .year: return "2020"
            case .lastPlayed: return "30"
            case .firstPlayed: return "14"
            case .source: return "file"
            }
        }
    }

    public enum Op: String, Codable, Hashable, Sendable, CaseIterable {
        case contains, lacks, `is`, atLeast, atMost, within, before
    }

    public enum Sort: String, Codable, Hashable, Sendable, CaseIterable {
        case plays, recentPlays, recent, oldest, added, title, artist, length, tempo, random
    }

    public struct Rule: Codable, Hashable, Sendable {
        public var field: Field
        public var op: Op
        public var value: String

        public init(field: Field, op: Op? = nil, value: String? = nil) {
            self.field = field
            self.op = op ?? field.defaultOp
            self.value = value ?? field.defaultValue
        }

        private enum CodingKeys: String, CodingKey { case field, op, value }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            field = try c.decode(Field.self, forKey: .field)
            op = try c.decodeIfPresent(Op.self, forKey: .op) ?? field.defaultOp
            if let s = try? c.decode(String.self, forKey: .value) {
                value = s
            } else if let n = try? c.decode(Double.self, forKey: .value) {
                value = Int(exactly: n).map { String($0) } ?? String(n)
            } else {
                value = ""
            }
        }
    }

    public var id: String
    public var name: String
    public var match: Match
    public var rules: [Rule]
    public var sort: Sort
    /// 0 means no explicit limit (still capped at 1000 songs).
    public var limit: Int

    public init(id: String = "", name: String = "", match: Match = .all,
                rules: [Rule] = [], sort: Sort = .plays, limit: Int = 50) {
        self.id = id
        self.name = name
        self.match = match
        self.rules = rules
        self.sort = sort
        self.limit = limit
    }
}

/// Ready-to-create smart playlist preset matching `qml/library/SmartTemplates.qml`.
public struct SmartPlaylistTemplate: Identifiable, Hashable, Sendable {
    public var id: String
    public var symbol: String
    public var shape: String
    public var name: String
    public var about: String
    public var definition: SmartPlaylist

    public init(id: String, symbol: String, shape: String, name: String, about: String, definition: SmartPlaylist) {
        self.id = id
        self.symbol = symbol
        self.shape = shape
        self.name = name
        self.about = about
        self.definition = definition
    }
}

@MainActor
@Observable
public final class SmartPlaylists {
    public static let maxPlaylists = 200
    public static let maxRules = 12
    public static let maxTextLength = 200
    public static let maxSongs = 1000
    public static let recentDays = 30
    private static let fileVersion = 1

    public struct Candidate: Sendable {
        public var track: Track
        public var plays: Int
        public var recentPlays: Int
        public var firstPlayed: Date?
        public var lastPlayed: Date?
        public var genre: String
        public var year: Int
        public var tempo: Double

        public init(track: Track, plays: Int = 0, recentPlays: Int = 0, firstPlayed: Date? = nil,
                    lastPlayed: Date? = nil, genre: String = "", year: Int = 0, tempo: Double = 0) {
            self.track = track
            self.plays = plays
            self.recentPlays = recentPlays
            self.firstPlayed = firstPlayed
            self.lastPlayed = lastPlayed
            self.genre = genre
            self.year = year
            self.tempo = tempo
        }
    }

    private struct StorageFile: Codable {
        var version: Int
        var playlists: [SmartPlaylist]
    }

    public static var templates: [SmartPlaylistTemplate] {
        [
            SmartPlaylistTemplate(
                id: "on-repeat", symbol: "local_fire_department", shape: "softBurst",
                name: tr("On Repeat"),
                about: tr("What you've played most these 30 days"),
                definition: SmartPlaylist(
                    name: tr("On Repeat"), match: .all,
                    rules: [.init(field: .recentPlays, op: .atLeast, value: "2")],
                    sort: .recentPlays, limit: 50
                )
            ),
            SmartPlaylistTemplate(
                id: "forgotten-favourites", symbol: "history", shape: "cookie9",
                name: tr("Forgotten Favourites"),
                about: tr("Played often, but not in two months"),
                definition: SmartPlaylist(
                    name: tr("Forgotten Favourites"), match: .all,
                    rules: [
                        .init(field: .plays, op: .atLeast, value: "5"),
                        .init(field: .lastPlayed, op: .before, value: "60"),
                    ],
                    sort: .plays, limit: 50
                )
            ),
            SmartPlaylistTemplate(
                id: "new-discoveries", symbol: "explore", shape: "clover4",
                name: tr("New Discoveries"),
                about: tr("First heard in the last two weeks"),
                definition: SmartPlaylist(
                    name: tr("New Discoveries"), match: .all,
                    rules: [.init(field: .firstPlayed, op: .within, value: "14")],
                    sort: .added, limit: 100
                )
            ),
            SmartPlaylistTemplate(
                id: "all-time-top-100", symbol: "favorite", shape: "heart",
                name: tr("All-Time Top 100"),
                about: tr("The hundred songs you've played most"),
                definition: SmartPlaylist(
                    name: tr("All-Time Top 100"), match: .all,
                    rules: [.init(field: .plays, op: .atLeast, value: "1")],
                    sort: .plays, limit: 100
                )
            ),
            SmartPlaylistTemplate(
                id: "up-tempo", symbol: "directions_run", shape: "sunny",
                name: tr("Up-Tempo"),
                about: tr("Songs of 120 to 180 beats a minute"),
                definition: SmartPlaylist(
                    name: tr("Up-Tempo"), match: .all,
                    rules: [
                        .init(field: .tempo, op: .atLeast, value: "120"),
                        .init(field: .tempo, op: .atMost, value: "180"),
                    ],
                    sort: .random, limit: 50
                )
            ),
            SmartPlaylistTemplate(
                id: "unheard-files", symbol: "folder_open", shape: "puffy",
                name: tr("Unheard Files"),
                about: tr("Music files you haven't played yet"),
                definition: SmartPlaylist(
                    name: tr("Unheard Files"), match: .all,
                    rules: [
                        .init(field: .source, op: .is, value: "file"),
                        .init(field: .plays, op: .atMost, value: "0"),
                    ],
                    sort: .random, limit: 50
                )
            ),
        ]
    }

    public private(set) var playlists: [Card] = []
    @ObservationIgnored public var onChange: (() -> Void)?

    @ObservationIgnored private let history: PlayHistory
    @ObservationIgnored private weak var localFiles: LocalFiles?
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let tempoOf: ((Track) -> Double)?
    @ObservationIgnored private let canPlay: ((Track) -> Bool)?
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var stored: [SmartPlaylist] = []
    @ObservationIgnored private var readable = true

    public init(history: PlayHistory, localFiles: LocalFiles? = nil, fileURL: URL? = nil,
                tempoOf: ((Track) -> Double)? = nil, canPlay: ((Track) -> Bool)? = nil,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.history = history
        self.localFiles = localFiles
        self.fileURL = fileURL
        self.tempoOf = tempoOf
        self.canPlay = canPlay
        self.now = now
        load()
        publish()
    }

    public convenience init(history: PlayHistory, localFiles: LocalFiles? = nil, directory: URL,
                            tempoOf: ((Track) -> Double)? = nil, canPlay: ((Track) -> Bool)? = nil,
                            now: @escaping @Sendable () -> Date = { Date() }) {
        self.init(history: history, localFiles: localFiles,
                  fileURL: directory.appendingPathComponent("smart-playlists.json"),
                  tempoOf: tempoOf, canPlay: canPlay, now: now)
    }

    public func definition(_ id: String) -> SmartPlaylist? {
        stored.first { $0.id == id }
    }

    /// Saves a new smart playlist (when `definition.id.isEmpty`) or updates an existing one.
    /// Returns the saved playlist ID (`"smart:..."`) on success, or `nil` on failure.
    @discardableResult
    public func save(_ definition: SmartPlaylist) -> String? {
        let kept = Self.sanitised(definition)
        guard !kept.name.isEmpty else { return nil }
        let before = stored
        let savedID: String
        if definition.id.isEmpty {
            guard stored.count < Self.maxPlaylists else { return nil }
            savedID = "smart:" + UUID().uuidString.lowercased()
            var entry = kept
            entry.id = savedID
            stored.insert(entry, at: 0)
        } else {
            guard let index = stored.firstIndex(where: { $0.id == definition.id }) else { return nil }
            savedID = definition.id
            var entry = kept
            entry.id = savedID
            stored[index] = entry
        }
        guard keep() else {
            stored = before
            return nil
        }
        publish()
        onChange?()
        return savedID
    }

    @discardableResult
    public func remove(_ id: String) -> Bool {
        let before = stored
        stored.removeAll { $0.id == id }
        guard stored.count != before.count else { return false }
        guard keep() else {
            stored = before
            return false
        }
        publish()
        onChange?()
        return true
    }

    public func preview(_ definition: SmartPlaylist) -> (count: Int, names: [String]) {
        let clean = Self.sanitised(definition)
        let picked = Self.pick(clean, from: candidates(withTempi: Self.asksForTempo(clean)), now: now())
        return (picked.count, Array(picked.prefix(3).map(\.title)))
    }

    public func songs(_ id: String) -> [Track] {
        guard let def = definition(id) else { return [] }
        return Self.pick(def, from: candidates(withTempi: Self.asksForTempo(def)), now: now())
    }

    public func playlist(_ id: String) -> Card? {
        playlists.first { $0.id == id }
    }

    public func refresh() {
        publish()
    }

    // MARK: - Rule Engine (Pure & Testable)

    public static func sanitised(_ definition: SmartPlaylist) -> SmartPlaylist {
        var cleanRules: [SmartPlaylist.Rule] = []
        for rule in definition.rules {
            guard cleanRules.count < maxRules else { break }
            let ops = rule.field.ops
            let op = ops.contains(rule.op) ? rule.op : ops[0]
            switch rule.field.kind {
            case .text:
                let text = String(rule.value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxTextLength))
                guard !text.isEmpty else { continue }
                cleanRules.append(.init(field: rule.field, op: op, value: text))
            case .source:
                let normalized = rule.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "file" ? "file" : "online"
                cleanRules.append(.init(field: rule.field, op: op, value: normalized))
            case .number, .days:
                guard let number = Double(rule.value.trimmingCharacters(in: .whitespacesAndNewlines)),
                      number.isFinite else { continue }
                let clamped = min(max(number, 0), 100_000)
                let formatted = clamped.rounded() == clamped ? String(Int(clamped)) : String(clamped)
                cleanRules.append(.init(field: rule.field, op: op, value: formatted))
            }
        }
        let cleanName = String(definition.name.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(maxTextLength))
        return SmartPlaylist(
            id: definition.id,
            name: cleanName,
            match: definition.match,
            rules: cleanRules,
            sort: definition.sort,
            limit: min(max(definition.limit, 0), maxSongs)
        )
    }

    public static func pick(_ definition: SmartPlaylist, from candidates: [Candidate], now: Date) -> [Track] {
        struct PreparedRule {
            var field: SmartPlaylist.Field
            var op: SmartPlaylist.Op
            var foldedText: String
            var rawText: String
            var number: Double
        }

        let rules = definition.rules.map { rule in
            PreparedRule(
                field: rule.field,
                op: rule.op,
                foldedText: rule.field.kind == .text ? TextMatch.folded(rule.value) : rule.value,
                rawText: rule.value,
                number: Double(rule.value) ?? 0
            )
        }

        func meets(_ rule: PreparedRule, _ c: Candidate) -> Bool {
            switch rule.field.kind {
            case .text:
                let fieldValue: String
                switch rule.field {
                case .title: fieldValue = c.track.title
                case .artist: fieldValue = c.track.artist
                case .album: fieldValue = c.track.album
                default: fieldValue = c.genre
                }
                let folded = TextMatch.folded(fieldValue)
                if rule.op == .is { return folded == rule.foldedText }
                return folded.contains(rule.foldedText) == (rule.op == .contains)
            case .number:
                let value: Double
                switch rule.field {
                case .plays: value = Double(c.plays)
                case .recentPlays: value = Double(c.recentPlays)
                case .minutes: value = Double(c.track.durationMs) / 60_000.0
                case .tempo: value = c.tempo
                default: value = Double(c.year)
                }
                // A song whose length, tempo or year isn't known is neither atLeast nor atMost.
                if value == 0 && rule.field != .plays && rule.field != .recentPlays { return false }
                return rule.op == .atLeast ? value >= rule.number : value <= rule.number
            case .days:
                let isLast = rule.field == .lastPlayed
                let date = isLast ? c.lastPlayed : c.firstPlayed
                // One never heard wasn't heard lately either.
                guard let date else { return isLast && rule.op == .before }
                let cutoff = now.addingTimeInterval(-rule.number * 24 * 60 * 60)
                let within = date >= cutoff
                return within == (rule.op == .within)
            case .source:
                return rule.rawText == "file" ? c.track.isLocalFile : !c.track.isLocalFile
            }
        }

        var picked = candidates.filter { candidate in
            if rules.isEmpty { return true }
            return definition.match == .any
                ? rules.contains { meets($0, candidate) }
                : rules.allSatisfy { meets($0, candidate) }
        }

        func since(_ date: Date?) -> Double { date?.timeIntervalSince1970 ?? 0 }

        // Stable sort preserving insertion order on ties.
        var indexed = picked.enumerated().map { ($0.offset, $0.element) }
        switch definition.sort {
        case .plays:
            indexed.sort { $0.1.plays != $1.1.plays ? $0.1.plays > $1.1.plays : $0.0 < $1.0 }
        case .recentPlays:
            indexed.sort { $0.1.recentPlays != $1.1.recentPlays ? $0.1.recentPlays > $1.1.recentPlays : $0.0 < $1.0 }
        case .recent:
            indexed.sort {
                let a = since($0.1.lastPlayed), b = since($1.1.lastPlayed)
                return a != b ? a > b : $0.0 < $1.0
            }
        case .oldest:
            indexed.sort {
                let a = since($0.1.lastPlayed), b = since($1.1.lastPlayed)
                return a != b ? a < b : $0.0 < $1.0
            }
        case .added:
            indexed.sort {
                let a = since($0.1.firstPlayed), b = since($1.1.firstPlayed)
                return a != b ? a > b : $0.0 < $1.0
            }
        case .title:
            indexed.sort {
                let a = TextMatch.folded($0.1.track.title), b = TextMatch.folded($1.1.track.title)
                return a != b ? a < b : $0.0 < $1.0
            }
        case .artist:
            indexed.sort {
                let a = TextMatch.folded($0.1.track.artist), b = TextMatch.folded($1.1.track.artist)
                return a != b ? a < b : $0.0 < $1.0
            }
        case .length:
            indexed.sort { $0.1.track.durationMs != $1.1.track.durationMs ? $0.1.track.durationMs < $1.1.track.durationMs : $0.0 < $1.0 }
        case .tempo:
            indexed.sort { $0.1.tempo != $1.1.tempo ? $0.1.tempo < $1.1.tempo : $0.0 < $1.0 }
        case .random:
            let comps = Calendar.current.dateComponents([.year, .month, .day], from: now)
            let dayKey = "\(comps.year ?? 0)-\(comps.month ?? 0)-\(comps.day ?? 0)"
            indexed.sort {
                let a = stableHash(dayKey + "|" + $0.1.track.uri)
                let b = stableHash(dayKey + "|" + $1.1.track.uri)
                return a != b ? a < b : $0.0 < $1.0
            }
        }
        picked = indexed.map(\.1)

        let cap = definition.limit > 0 ? min(definition.limit, maxSongs) : maxSongs
        if picked.count > cap { picked = Array(picked.prefix(cap)) }
        return picked.map(\.track)
    }

    // MARK: - Private

    private static func asksForTempo(_ definition: SmartPlaylist) -> Bool {
        definition.sort == .tempo || definition.rules.contains { $0.field == .tempo }
    }

    private static func isValidID(_ id: String) -> Bool {
        guard id.hasPrefix("smart:") else { return false }
        let suffix = id.dropFirst(6)
        guard (1...64).contains(suffix.utf8.count) else { return false }
        return suffix.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A)
                || (b >= 0x61 && b <= 0x7A) || b == 0x2D || b == 0x5F
        }
    }

    private func candidates(withTempi: Bool) -> [Candidate] {
        var found: [Candidate] = []
        var places: [String: Int] = [:]
        if let localFiles {
            for song in localFiles.allSongs {
                guard places[song.uri] == nil else { continue }
                places[song.uri] = found.count
                let tags = localFiles.tags(of: song)
                let year = tags.flatMap { Int(String($0.date.prefix(4))) } ?? 0
                found.append(Candidate(track: song, genre: tags?.genre ?? "", year: year))
            }
        }
        let recentCutoff = now().addingTimeInterval(-Double(Self.recentDays) * 24 * 60 * 60)
        for record in history.records {
            let index: Int
            if let existing = places[record.track.uri] {
                index = existing
            } else {
                // Skip local files no longer in the library, or unplayable tracks.
                if record.track.isLocalFile { continue }
                if let canPlay, !canPlay(record.track) { continue }
                index = found.count
                places[record.track.uri] = index
                found.append(Candidate(track: record.track))
            }
            if !found[index].track.isLocalFile {
                found[index].track = record.track
            }
            found[index].plays += 1
            if record.startedAt >= recentCutoff { found[index].recentPlays += 1 }
            if found[index].firstPlayed == nil || record.startedAt < found[index].firstPlayed! {
                found[index].firstPlayed = record.startedAt
            }
            if found[index].lastPlayed == nil || record.startedAt > found[index].lastPlayed! {
                found[index].lastPlayed = record.startedAt
            }
        }
        if withTempi, let tempoOf {
            for i in found.indices {
                found[i].tempo = tempoOf(found[i].track)
            }
        }
        return found
    }

    private func publish() {
        guard !stored.isEmpty else {
            playlists = []
            return
        }
        let needTempi = stored.contains { Self.asksForTempo($0) }
        let all = candidates(withTempi: needTempi)
        let current = now()
        playlists = stored.map { def in
            let picked = Self.pick(def, from: all, now: current)
            let art = picked.first(where: { !($0.artworkURL ?? "").isEmpty })?.artworkURL
            return Card(
                kind: .playlist, id: def.id, title: def.name, detail: tr("Smart Playlists"),
                artworkURL: art, owned: true, description: "", songCount: picked.count,
                visibility: .private
            )
        }
    }

    private func load() {
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else {
            readable = true
            return
        }
        readable = false
        guard let data = try? Data(contentsOf: fileURL), data.count <= 1024 * 1024,
              let file = try? JSONDecoder().decode(StorageFile.self, from: data),
              file.version == Self.fileVersion else {
            return
        }
        readable = true
        var seen = Set<String>()
        for entry in file.playlists {
            guard stored.count < Self.maxPlaylists,
                  Self.isValidID(entry.id),
                  seen.insert(entry.id).inserted else { continue }
            var clean = Self.sanitised(entry)
            clean.id = entry.id
            if !clean.name.isEmpty { stored.append(clean) }
        }
    }

    private func keep() -> Bool {
        guard let fileURL else { return true }
        guard readable else { return false }
        do {
            try saveJSON(StorageFile(version: Self.fileVersion, playlists: stored), to: fileURL)
            return true
        } catch {
            return false
        }
    }
}
