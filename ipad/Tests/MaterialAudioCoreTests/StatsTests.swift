// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MaterialAudioCore

@MainActor
final class StatsTests: XCTestCase {
    private func makeTrack(_ id: String, title: String, artist: String, album: String = "LP",
                           durationMs: Int = 180_000) -> Track {
        Track(id: id, title: title, artist: artist, album: album, albumID: album.isEmpty ? "" : "MPRE_" + album,
              artistID: "UC_" + artist, durationMs: durationMs, source: .youtube(id))
    }

    func testHistoryPauseTimedIndefiniteAndExpiry() {
        final class TestClock: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Date
            init(_ date: Date) { value = date }
            var now: Date {
                get { lock.withLock { value } }
                set { lock.withLock { value = newValue } }
            }
        }
        let dir = libraryTempDirectory()
        let settings = Settings(directory: dir)
        let clock = TestClock(Date(timeIntervalSince1970: 1_750_000_000))
        let pause = HistoryPause(settings: settings, now: { clock.now })

        XCTAssertFalse(pause.paused)
        XCTAssertNil(pause.until)

        pause.pauseFor(minutes: 30)
        XCTAssertTrue(pause.paused)
        XCTAssertEqual(pause.until?.timeIntervalSince1970 ?? 0, clock.now.timeIntervalSince1970 + 1800, accuracy: 1)

        // Clamps above 7 days
        pause.pauseFor(minutes: 99_999)
        XCTAssertEqual(pause.until?.timeIntervalSince1970 ?? 0,
                       clock.now.timeIntervalSince1970 + Double(HistoryPause.maxPauseMinutes * 60), accuracy: 1)

        // Advances past deadline -> check expires pause
        clock.now = clock.now.addingTimeInterval(Double(HistoryPause.maxPauseMinutes * 60 + 10))
        pause.check()
        XCTAssertFalse(pause.paused)
        XCTAssertEqual(settings.historyPausedUntil, 0)

        // Indefinite pause persists across restart
        pause.pauseFor(minutes: 0)
        XCTAssertTrue(pause.paused)
        XCTAssertNil(pause.until)
        let reloaded = HistoryPause(settings: Settings(directory: dir), now: { clock.now })
        XCTAssertTrue(reloaded.paused)
        XCTAssertNil(reloaded.until)

        reloaded.resume()
        XCTAssertFalse(reloaded.paused)
    }

    func testAPlayAfterAHalfWrittenOneIsKept() throws {
        let dir = libraryTempDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{\"ms\":60000,\"t\":17500".utf8).write(to: dir.appendingPathComponent("listening-history.jsonl"))
        let history = PlayHistory(directory: dir)
        for id in ["a", "b"] {
            history.record(makeTrack(id, title: id, artist: "A", durationMs: 240_000), startedAt: Date(), listenedMs: 60_000)
        }
        XCTAssertEqual(PlayHistory(directory: dir).records.map(\.track.id), ["a", "b"])
    }

    func testPlayHistoryThresholdsPersistenceSortingAndCSV() throws {
        let dir = libraryTempDirectory()
        let shortTrack = makeTrack("s1", title: "Short \"Hit\", Yes", artist: "A", durationMs: 20_000)
        let longTrack = makeTrack("l1", title: "Long", artist: "B", durationMs: 240_000)

        XCTAssertFalse(PlayHistory.counts(longTrack, listenedMs: 29_999))
        XCTAssertTrue(PlayHistory.counts(longTrack, listenedMs: 30_000))
        XCTAssertFalse(PlayHistory.counts(shortTrack, listenedMs: 9_999))
        XCTAssertTrue(PlayHistory.counts(shortTrack, listenedMs: 10_000))

        let history = PlayHistory(directory: dir)
        let t2 = Date(timeIntervalSince1970: 1_750_000_200)
        let t1 = Date(timeIntervalSince1970: 1_750_000_100)
        XCTAssertFalse(history.record(longTrack, startedAt: t2, listenedMs: 5_000))
        XCTAssertTrue(history.record(longTrack, startedAt: t2, listenedMs: 60_000))
        XCTAssertTrue(history.record(shortTrack, startedAt: t1, listenedMs: 15_000))

        // Append a corrupt line to disk to ensure loader skips it and sorts timestamps.
        let file = dir.appendingPathComponent("listening-history.jsonl")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{corrupt-json}\n".utf8))
        try handle.close()

        let reloaded = PlayHistory(directory: dir)
        XCTAssertEqual(reloaded.records.count, 2)
        XCTAssertEqual(reloaded.records.map(\.track.id), ["s1", "l1"]) // sorted chronologically

        let csv = String(decoding: reloaded.toCSV(), as: UTF8.self)
        XCTAssertTrue(csv.hasPrefix("played_at,listened_ms,track,artists,album,uri\n"))
        XCTAssertTrue(csv.contains("\"Short \"\"Hit\"\", Yes\""))
    }

    func testStatsAggregationPeriodsRankingExportAndPauseGuard() async throws {
        let dir = libraryTempDirectory()
        let settings = Settings(directory: dir)
        let now = Calendar.current.date(from: DateComponents(year: 2025, month: 6, day: 15, hour: 12, minute: 0))!
        let day: TimeInterval = 86_400
        let pause = HistoryPause(settings: settings, now: { now })
        let history = PlayHistory(directory: dir)
        let catalog = FakeCatalog()
        catalog.resolvedArtistArtworks = [
            ResolvedArtistArtwork(id: "UC_Alpha", name: "Alpha", artworkURL: "https://example.com/alpha.jpg"),
        ]

        let stats = Stats(settings: settings, history: history, historyPause: pause,
                          catalog: catalog, directory: dir, now: { now })

        let a = makeTrack("a", title: "One", artist: "Alpha", album: "First", durationMs: 120_000)
        let b = makeTrack("b", title: "Two", artist: "Beta", album: "", durationMs: 300_000)

        // Two short plays of `a` today, one long play of `b` yesterday
        stats.record(Listen(track: a, startedAt: now.addingTimeInterval(-600), listenedMs: 40_000, context: nil))
        stats.record(Listen(track: a, startedAt: now.addingTimeInterval(-300), listenedMs: 40_000, context: nil))
        stats.record(Listen(track: b, startedAt: now.addingTimeInterval(-day), listenedMs: 250_000, context: nil))

        // Paused play is ignored
        pause.pauseFor(minutes: 15)
        stats.record(Listen(track: b, startedAt: now, listenedMs: 250_000, context: nil))
        pause.resume()

        // Tracking disabled is ignored
        settings.trackListening = false
        stats.record(Listen(track: b, startedAt: now, listenedMs: 250_000, context: nil))
        settings.trackListening = true

        XCTAssertEqual(stats.historyCount, 3)
        XCTAssertEqual(stats.plays, 3)
        XCTAssertEqual(stats.uniqueTracks, 2)
        XCTAssertEqual(stats.uniqueArtists, 2)
        XCTAssertEqual(stats.uniqueAlbums, 1) // empty album excluded
        XCTAssertEqual(stats.streakDays, 2)
        XCTAssertEqual(stats.hourly.count, 24)
        XCTAssertEqual(stats.weekdays.count, 7)
        XCTAssertEqual(stats.calendarWeeks.count, 53)
        XCTAssertEqual(stats.calendarWeeks.first?.count, 7)

        // By plays: Alpha (2) beats Beta (1)
        XCTAssertEqual(stats.topTracks.first?.id, "a")
        // By time: Beta (250s) beats Alpha (80s)
        stats.rankByTime = true
        XCTAssertEqual(stats.topTracks.first?.id, "b")
        XCTAssertEqual(stats.topTracks.first?.share ?? 0, 1.0, accuracy: 0.001)

        // Period .today only includes the 2 plays of `a`
        stats.period = .today
        XCTAssertEqual(stats.plays, 2)
        XCTAssertEqual(stats.topTracks.map(\.id), ["a"])

        // Export CSV
        let exported = try XCTUnwrap(stats.exportHistory())
        XCTAssertTrue(FileManager.default.fileExists(atPath: exported.path))
    }
}
