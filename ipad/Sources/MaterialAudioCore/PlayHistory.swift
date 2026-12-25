// SPDX-License-Identifier: GPL-3.0-or-later
// Local append-only listening log (src/stats/PlayHistory.cpp).
import Foundation

/// One song heard long enough to count, as stored in `listening-history.jsonl`.
public struct PlayRecord: Codable, Hashable, Sendable {
    public var startedAt: Date
    public var listenedMs: Int
    public var track: Track

    public init(startedAt: Date, listenedMs: Int, track: Track) {
        self.startedAt = startedAt
        self.listenedMs = listenedMs
        self.track = track
    }
}

/// Every song heard on this device for long enough to count, persisted one JSON
/// line per play so recording appends without rewriting earlier plays.
@MainActor
public final class PlayHistory {
    /// A play counts once 30 seconds have been heard...
    public static let minimumListenMs = 30_000
    /// ...or half of a shorter song.
    public static let minimumListenShare = 0.5

    public struct TrackPlays: Equatable, Sendable {
        public var count: Int
        public var lastPlayed: Date
        public init(count: Int, lastPlayed: Date) {
            self.count = count
            self.lastPlayed = lastPlayed
        }
    }

    private struct LineEntry: Codable {
        var t: Int64
        var ms: Int
        var track: Track
    }

    public private(set) var records: [PlayRecord] = []
    public var onRecorded: (() -> Void)?
    public let fileURL: URL?

    /// Pass `nil` for an in-memory history (tests).
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        load()
    }

    public convenience init(directory: URL) {
        self.init(fileURL: directory.appendingPathComponent("listening-history.jsonl"))
    }

    /// Whether `listenedMs` of `track` counts as a play.
    public static func counts(_ track: Track, listenedMs: Int) -> Bool {
        guard !track.id.isEmpty, listenedMs > 0 else { return false }
        if listenedMs >= minimumListenMs { return true }
        return track.durationMs > 0 && listenedMs >= Int(Double(track.durationMs) * minimumListenShare)
    }

    @discardableResult
    public func record(_ listen: Listen) -> Bool {
        record(listen.track, startedAt: listen.startedAt, listenedMs: listen.listenedMs)
    }

    @discardableResult
    public func record(_ track: Track, startedAt: Date, listenedMs: Int) -> Bool {
        guard Self.counts(track, listenedMs: listenedMs) else { return false }
        let entry = PlayRecord(startedAt: startedAt, listenedMs: listenedMs, track: track)
        records.append(entry)
        append(entry)
        onRecorded?()
        return true
    }

    /// Most recently played unique tracks, newest first.
    public var recentTracks: [Track] {
        var seen = Set<String>()
        var out: [Track] = []
        for record in records.reversed() where seen.insert(record.track.id).inserted {
            out.append(record.track)
        }
        return out
    }

    /// How many times each song was heard and when last, keyed by `track.id`.
    public func songPlays() -> [String: TrackPlays] {
        var plays: [String: TrackPlays] = [:]
        plays.reserveCapacity(records.count)
        for record in records {
            if var existing = plays[record.track.id] {
                existing.count += 1
                if record.startedAt > existing.lastPlayed { existing.lastPlayed = record.startedAt }
                plays[record.track.id] = existing
            } else {
                plays[record.track.id] = TrackPlays(count: 1, lastPlayed: record.startedAt)
            }
        }
        return plays
    }

    /// The whole history as CSV matching the PC export format.
    public func toCSV() -> Data {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)

        var lines = ["played_at,listened_ms,track,artists,album,uri"]
        lines.reserveCapacity(records.count + 1)
        for record in records {
            let timestamp = formatter.string(from: record.startedAt)
            let row = [
                timestamp,
                String(record.listenedMs),
                csvField(record.track.title),
                csvField(record.track.artist),
                csvField(record.track.album),
                csvField(record.track.uri),
            ].joined(separator: ",")
            lines.append(row)
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    private func csvField(_ value: String) -> String {
        "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        var loaded: [PlayRecord] = []
        var sorted = true
        var lastDate = Date.distantPast
        for slice in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true) {
            guard let line = try? decoder.decode(LineEntry.self, from: Data(slice)),
                  !line.track.id.isEmpty, line.t > 0 else { continue }
            let date = Date(timeIntervalSince1970: Double(line.t) / 1000.0)
            if date < lastDate { sorted = false }
            lastDate = date
            loaded.append(PlayRecord(startedAt: date, listenedMs: line.ms, track: line.track))
        }
        if !sorted {
            loaded.sort { $0.startedAt < $1.startedAt }
        }
        records = loaded
    }

    private func append(_ record: PlayRecord) {
        guard let fileURL else { return }
        let ms = Int64((record.startedAt.timeIntervalSince1970 * 1000.0).rounded())
        let entry = LineEntry(t: ms, ms: record.listenedMs, track: record.track)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard var line = try? encoder.encode(entry) else { return }
        line.append(UInt8(ascii: "\n"))
        let manager = FileManager.default
        try? manager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !manager.fileExists(atPath: fileURL.path) {
            try? line.write(to: fileURL, options: .atomic)
            return
        }
        guard let handle = try? FileHandle(forUpdating: fileURL) else { return }
        defer { try? handle.close() }
        do {
            let end = try handle.seekToEnd()
            if end > 0 {
                // A line cut short would take this one with it.
                try handle.seek(toOffset: end - 1)
                if try handle.read(upToCount: 1) != Data([UInt8(ascii: "\n")]) { line.insert(UInt8(ascii: "\n"), at: 0) }
                try handle.seekToEnd()
            }
            try handle.write(contentsOf: line)
        } catch {}
    }
}
