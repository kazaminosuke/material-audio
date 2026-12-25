// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MaterialAudioCore

@MainActor
final class SmartPlaylistsTests: XCTestCase {
    private func makeTrack(_ id: String, title: String, artist: String = "Artist", album: String = "Album",
                           durationMs: Int = 180_000, local: Bool = false) -> Track {
        Track(id: id, title: title, artist: artist, album: album, durationMs: durationMs,
              source: local ? .file(name: "/music/\(id).flac") : .youtube(id))
    }

    func testRuleEngineMatchesTextNumberDaysAndSource() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let day: TimeInterval = 86_400

        let a = SmartPlaylists.Candidate(
            track: makeTrack("a", title: "スイッチひとつ", artist: "薄荷回路", durationMs: 240_000),
            plays: 10, recentPlays: 4,
            firstPlayed: now.addingTimeInterval(-5 * day),
            lastPlayed: now.addingTimeInterval(-1 * day),
            genre: "Electronic", year: 2024, tempo: 140
        )
        let b = SmartPlaylists.Candidate(
            track: makeTrack("b", title: "Old Ballad", artist: "Sade", durationMs: 120_000, local: true),
            plays: 6, recentPlays: 0,
            firstPlayed: now.addingTimeInterval(-120 * day),
            lastPlayed: now.addingTimeInterval(-90 * day),
            genre: "Soul", year: 1984, tempo: 0 // unknown tempo
        )
        let c = SmartPlaylists.Candidate(
            track: makeTrack("c", title: "Unheard Local", artist: "Indie", durationMs: 180_000, local: true),
            plays: 0, recentPlays: 0, firstPlayed: nil, lastPlayed: nil,
            genre: "Rock", year: 0, tempo: 128
        )
        let all = [a, b, c]

        // Kana folded text match
        let kanaDef = SmartPlaylist(name: "Kana", rules: [.init(field: .title, op: .contains, value: "すいっち")])
        XCTAssertEqual(SmartPlaylists.pick(kanaDef, from: all, now: now).map(\.id), ["a"])

        // Unknown tempo/year (0) never matches atLeast OR atMost
        let tempoDef = SmartPlaylist(name: "Slow", rules: [.init(field: .tempo, op: .atMost, value: "130")])
        XCTAssertEqual(SmartPlaylists.pick(tempoDef, from: all, now: now).map(\.id), ["c"])

        // Forgotten favourites: plays >= 5 AND lastPlayed before 60 days
        let forgotten = SmartPlaylist(name: "Forgotten", match: .all, rules: [
            .init(field: .plays, op: .atLeast, value: "5"),
            .init(field: .lastPlayed, op: .before, value: "60"),
        ])
        XCTAssertEqual(SmartPlaylists.pick(forgotten, from: all, now: now).map(\.id), ["b"])

        // Unheard song counts as lastPlayed before N days, NOT firstPlayed before N days
        let unheardBefore = SmartPlaylist(name: "Old", rules: [.init(field: .lastPlayed, op: .before, value: "30")])
        XCTAssertEqual(SmartPlaylists.pick(unheardBefore, from: all, now: now).map(\.id), ["b", "c"])

        // Unheard local files
        let unheardFiles = SmartPlaylist(name: "Files", rules: [
            .init(field: .source, op: .is, value: "file"),
            .init(field: .plays, op: .atMost, value: "0"),
        ])
        XCTAssertEqual(SmartPlaylists.pick(unheardFiles, from: all, now: now).map(\.id), ["c"])

        // Match any
        let anyDef = SmartPlaylist(name: "Any", match: .any, rules: [
            .init(field: .genre, op: .is, value: "soul"),
            .init(field: .firstPlayed, op: .within, value: "10"),
        ], sort: .length)
        XCTAssertEqual(SmartPlaylists.pick(anyDef, from: all, now: now).map(\.id), ["b", "a"])

        // Random sort is stable within the same day
        let randDef = SmartPlaylist(name: "Mix", sort: .random, limit: 2)
        let r1 = SmartPlaylists.pick(randDef, from: all, now: now).map(\.id)
        let r2 = SmartPlaylists.pick(randDef, from: all, now: now.addingTimeInterval(60)).map(\.id)
        XCTAssertEqual(r1, r2)
        XCTAssertEqual(r1.count, 2)
    }

    func testAHugeNumberInARuleIsReadable() throws {
        let rule = try JSONDecoder().decode(SmartPlaylist.Rule.self, from: Data(#"{"field":"plays","value":1e300}"#.utf8))
        XCTAssertEqual(Double(rule.value), 1e300)
        let small = try JSONDecoder().decode(SmartPlaylist.Rule.self, from: Data(#"{"field":"plays","value":5.0}"#.utf8))
        XCTAssertEqual(small.value, "5")
    }

    func testPersistencePreviewTemplatesAndCorruptFileProtection() throws {
        let dir = libraryTempDirectory()
        let history = PlayHistory(fileURL: nil)
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let t1 = makeTrack("v1", title: "Alpha")
        let t2 = makeTrack("v2", title: "Beta")
        history.record(t1, startedAt: now.addingTimeInterval(-3600), listenedMs: 60_000)
        history.record(t1, startedAt: now.addingTimeInterval(-1800), listenedMs: 60_000)
        history.record(t2, startedAt: now.addingTimeInterval(-900), listenedMs: 60_000)

        let smart = SmartPlaylists(history: history, directory: dir, now: { now })
        XCTAssertEqual(SmartPlaylists.templates.count, 6)

        let template = SmartPlaylists.templates[0].definition // On Repeat: recentPlays >= 2
        let preview = smart.preview(template)
        XCTAssertEqual(preview.count, 1)
        XCTAssertEqual(preview.names, ["Alpha"])

        let savedID = try XCTUnwrap(smart.save(template))
        XCTAssertTrue(savedID.hasPrefix("smart:"))
        XCTAssertEqual(smart.songs(savedID).map(\.id), ["v1"])

        // Update existing
        var edited = try XCTUnwrap(smart.definition(savedID))
        edited.name = "Renamed Repeat"
        XCTAssertEqual(smart.save(edited), savedID)

        // Reload from disk
        let reloaded = SmartPlaylists(history: history, directory: dir, now: { now })
        XCTAssertEqual(reloaded.playlists.map(\.title), ["Renamed Repeat"])
        XCTAssertEqual(reloaded.songs(savedID).map(\.id), ["v1"])

        XCTAssertTrue(reloaded.remove(savedID))
        XCTAssertTrue(reloaded.playlists.isEmpty)

        // Corrupt file refuses silent overwrite
        let corruptDir = libraryTempDirectory()
        let file = corruptDir.appendingPathComponent("smart-playlists.json")
        try Data("not-json".utf8).write(to: file)
        let guarded = SmartPlaylists(history: history, directory: corruptDir, now: { now })
        XCTAssertNil(guarded.save(template))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "not-json")
    }
}
