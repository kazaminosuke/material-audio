// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

private final class FeaturesStubProvider: LyricsProviderClient, @unchecked Sendable {
    var youtube: [String: String] = [:]
    var candidatesReply: String = #"{"items":[],"unreachable":[]}"#
    var lastCandidateQuery: ExternalLyricsQuery?

    func youtubeLyrics(videoID: String) async throws -> String {
        guard let reply = youtube[videoID] else { throw URLError(.resourceUnavailable) }
        return reply
    }
    func externalLyrics(query: ExternalLyricsQuery) async throws -> String {
        throw URLError(.resourceUnavailable)
    }
    func lyricsCandidates(query: ExternalLyricsQuery) async throws -> String {
        lastCandidateQuery = query
        return candidatesReply
    }
}

private struct DummyAligner: RemoteLyricsAligner {
    func align(_ request: AlignRequest, endpoint: AlignEndpoint, waiting: @escaping @Sendable () -> Void,
               progress: @escaping @Sendable (Double) -> Void) async throws -> AlignResult {
        throw AlignError.notPaired
    }
    func session(endpoint: AlignEndpoint, waiting: @escaping @Sendable () -> Void) async throws -> YouTubeSession {
        throw AlignError.notPaired
    }
}

private func makeFeatureTempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ma-feat-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@MainActor
final class LyricsFeaturesTests: XCTestCase {
    // MARK: LyricsFinder

    func testLyricsFinderSearchUseAndTrackReset() async {
        let dir = makeFeatureTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = Settings(directory: dir)
        let store = LyricsStore(directory: dir.appendingPathComponent("Lyrics", isDirectory: true))
        let provider = FeaturesStubProvider()
        provider.candidatesReply = """
        {
          "items": [
            {
              "provider": "AMLL",
              "syncedLyrics": "[00:01.00]<00:01.00>A <00:02.00>B<00:03.00>\\n[00:04.00]Line two\\n[00:06.00]Line three\\n[00:08.00]Line four",
              "originalVersion": false,
              "different": false
            },
            {
              "provider": "LRCLIB",
              "plainLyrics": "Plain one\\nPlain two",
              "originalVersion": true,
              "different": true
            }
          ],
          "unreachable": ["kugou"]
        }
        """

        let songLyrics = SongLyrics(settings: settings, store: store, providerClient: provider)
        let finder = LyricsFinder(lyrics: songLyrics, settings: settings, providerClient: provider)
        let track = Track(id: "s1", title: "Title", artist: "Artist", album: "Alb",
                          durationMs: 30_000, source: .youtube("s1"))
        songLyrics.trackChanged(to: track, durationMs: 30_000)
        await songLyrics.waitForLoad()

        finder.find(title: "Title", artist: "Artist")
        await finder.waitForSearch()

        XCTAssertFalse(finder.searching)
        XCTAssertTrue(finder.searched)
        XCTAssertEqual(finder.results.count, 2)
        XCTAssertEqual(finder.results[0].provider, "AMLL")
        XCTAssertEqual(finder.results[0].timing, .word)
        XCTAssertEqual(finder.results[0].preview, ["A B", "Line two", "Line three"])
        XCTAssertEqual(finder.results[1].timing, .none)
        XCTAssertTrue(finder.results[1].original)
        XCTAssertTrue(finder.results[1].different)
        XCTAssertEqual(finder.unreachable, ["kugou"])
        XCTAssertEqual(provider.lastCandidateQuery?.album, "Alb")

        XCTAssertTrue(finder.use(0))
        await songLyrics.waitForLoad()
        XCTAssertTrue(songLyrics.hasLocal)
        XCTAssertEqual(songLyrics.shown?.timing, .word)

        // Switching songs clears finder results.
        let other = Track(id: "s2", title: "Other", artist: "B", durationMs: 20_000, source: .youtube("s2"))
        songLyrics.trackChanged(to: other, durationMs: 20_000)
        XCTAssertTrue(finder.results.isEmpty)
        XCTAssertFalse(finder.searched)
    }

    // MARK: LyricsSearch

    func testLyricsSearchFoldingMatchingRankingAndPlayLine() async {
        // Pure matching helpers.
        XCTAssertEqual(LyricsSearch.folded("Café カタカナ　テスト"), "cafe かたかな てすと")
        XCTAssertTrue(LyricsSearch.isEnough(LyricsSearch.plain("love")))
        XCTAssertFalse(LyricsSearch.isEnough(LyricsSearch.plain("lov")))
        XCTAssertTrue(LyricsSearch.isEnough(LyricsSearch.plain("夜空")))
        XCTAssertTrue(LyricsSearch.isPhrase("hello world again"))
        XCTAssertTrue(LyricsSearch.isPhrase("夜空に輝く星を見上げて"))

        let dir = makeFeatureTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LyricsStore(directory: dir.appendingPathComponent("Lyrics", isDirectory: true))
        let t1 = Track(id: "t1", title: "Mid", artist: "A", durationMs: 30_000, source: .youtube("t1"))
        let t2 = Track(id: "t2", title: "Whole", artist: "B", durationMs: 30_000, source: .youtube("t2"))

        let l1 = Lyrics(lines: [LyricLine(startMs: 5000, endMs: 9000, text: "輝く夜空の星")], synchronized: true)
        let l2 = Lyrics(lines: [LyricLine(startMs: 2000, endMs: 4000, text: "夜空")], synchronized: true)
        XCTAssertTrue(store.saveKeptLyrics(l1.toTtml(), for: t1))
        XCTAssertTrue(store.saveKeptLyrics(l2.toTtml(), for: t2))

        var played: (Track, Int)?
        let search = LyricsSearch(
            store: store,
            recentTracks: { [t1, t2] },
            playFrom: { played = ($0, $1) },
            debounceMs: 0
        )

        search.query = "夜空"
        await search.waitForSearch()

        // Whole-line match (t2) ranks ahead of mid-line match (t1).
        XCTAssertEqual(search.count, 2)
        XCTAssertEqual(search.songs.map(\.id), ["t2", "t1"])
        XCTAssertEqual(search.lines[0].before, "")
        XCTAssertEqual(search.lines[0].hit, "夜空")
        XCTAssertEqual(search.lines[0].after, "")
        XCTAssertEqual(search.lines[1].before, "輝く")
        XCTAssertEqual(search.lines[1].hit, "夜空")
        XCTAssertEqual(search.lines[1].after, "の星")

        // playLine starts 500 ms before the matched line's start.
        search.playLine(1)
        XCTAssertEqual(played?.0.id, "t1")
        XCTAssertEqual(played?.1, 4500)
    }

    // MARK: LyricsEditor

    func testLyricsEditorMarksNudgesLCSRewordsInterpolatesAndSaves() async {
        let dir = makeFeatureTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = Settings(directory: dir)
        settings.externalLyricsEnabled = false
        let store = LyricsStore(directory: dir.appendingPathComponent("Lyrics", isDirectory: true))
        let provider = FeaturesStubProvider()
        provider.youtube["ed"] = #"{"source":"YTM","timed":true,"lines":[{"startMs":1000,"endMs":3000,"text":"First line"},{"startMs":4000,"endMs":6000,"text":"Second line"},{"startMs":8000,"endMs":10000,"text":"Third line"}]}"#

        var currentPos = 6500.0
        var sought: [Int] = []
        var toggled = 0
        let songLyrics = SongLyrics(
            settings: settings, store: store, providerClient: provider,
            exactPositionMs: { currentPos }, seek: { sought.append($0) }
        )
        let model = TimingModel(directory: dir.appendingPathComponent("Models", isDirectory: true),
                                spareBytes: 0, availableSpace: { _ in 1_000_000 })
        let tools = LyricsTools(
            lyrics: songLyrics, settings: settings, timingModel: model,
            pcAligner: DummyAligner(),
            audioSource: ClosureTimingAudioSource { _, _ in Data() },
            isPCPaired: { false }, pcEndpoint: { nil }
        )
        let editor = LyricsEditor(
            lyrics: songLyrics, tools: tools,
            seek: { sought.append($0) },
            isPlaying: { false },
            togglePlayback: { toggled += 1 }
        )

        let track = Track(id: "ed", title: "Edit", artist: "A", durationMs: 20_000, source: .youtube("ed"))
        songLyrics.trackChanged(to: track, durationMs: 20_000)
        await songLyrics.waitForLoad()

        XCTAssertEqual(editor.begin(line: 1), 1)
        XCTAssertEqual(editor.count, 3)
        XCTAssertEqual(editor.untimed, 0)
        XCTAssertTrue(editor.playing)
        XCTAssertEqual(editor.row(atMs: 4500), 1)

        // Nudge & early flag.
        editor.setTime(2, 3000)
        XCTAssertTrue(editor.rows[2].early)
        editor.nudge(2, by: 5000)
        XCTAssertFalse(editor.rows[2].early)
        XCTAssertEqual(editor.rows[2].timeMs, 8000)

        // Mark uses playheadMs().
        currentPos = 4200
        editor.mark(1)
        XCTAssertEqual(editor.rows[1].timeMs, 4200)

        // playFrom seeks & resumes.
        editor.playFrom(1)
        XCTAssertEqual(sought.last, 4200)
        XCTAssertEqual(toggled, 1)

        // LCS setText preserves unchanged and 1-to-1 reworded line timestamps...
        editor.setText("First line\nSecond line edited\nThird line")
        XCTAssertEqual(editor.count, 3)
        XCTAssertEqual(editor.rows[0].timeMs, 1000)
        XCTAssertEqual(editor.rows[1].timeMs, 4200)
        XCTAssertEqual(editor.rows[2].timeMs, 8000)

        // ...and leaves a newly inserted line untimed while keeping surrounding anchors.
        editor.setText("First line\nSecond line edited\nBrand new line\nThird line")
        XCTAssertEqual(editor.count, 4)
        XCTAssertEqual(editor.rows[0].timeMs, 1000)
        XCTAssertEqual(editor.rows[1].timeMs, 4200)
        XCTAssertEqual(editor.rows[2].timeMs, -1)
        XCTAssertEqual(editor.rows[3].timeMs, 8000)
        XCTAssertEqual(editor.untimed, 1)

        // result() interpolates untimed row cleanly halfway between 4200 and 8000 -> 6100.
        let built = editor.result()
        XCTAssertTrue(built.synchronized)
        XCTAssertEqual(built.lines.map(\.startMs), [1000, 4200, 6100, 8000])

        // save() persists through LyricsTools.keepEdited and reloads SongLyrics.
        XCTAssertTrue(editor.save())
        await songLyrics.waitForLoad()
        XCTAssertFalse(editor.changed)
        XCTAssertTrue(songLyrics.hasLocal)
        XCTAssertEqual(songLyrics.lines.filter { !$0.rest }.count, 4)
        XCTAssertTrue(tools.canUndo)
    }
}
