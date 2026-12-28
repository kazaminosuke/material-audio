// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

private final class StubLyricsProvider: LyricsProviderClient, @unchecked Sendable {
    var youtube: [String: String] = [:]
    var external: [String: String] = [:]
    var captions: [String: String] = [:]
    var candidates: String = #"{"items":[],"unreachable":[]}"#
    var externalQueries: [ExternalLyricsQuery] = []
    /// thrown one after the other, before anything is answered
    var troubles: [CoreError] = []
    var asked = 0

    func youtubeLyrics(videoID: String) async throws -> String {
        asked += 1
        if !troubles.isEmpty { throw troubles.removeFirst() }
        guard let reply = youtube[videoID] else { throw URLError(.resourceUnavailable) }
        return reply
    }

    func episodeCaptions(videoID: String) async throws -> String {
        captions[videoID] ?? #"{"timed":false,"source":"","lines":[]}"#
    }

    func externalLyrics(query: ExternalLyricsQuery) async throws -> String {
        externalQueries.append(query)
        guard let reply = external[query.videoID ?? query.title] else {
            throw URLError(.resourceUnavailable)
        }
        return reply
    }

    func lyricsCandidates(query: ExternalLyricsQuery) async throws -> String {
        candidates
    }
}

private func makeCoreTempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ma-lyrics-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

final class LyricsCoreTests: XCTestCase {
    func testTTMLRoundTripPreservesWordsBackingDuetAndProvider() {
        let original = Lyrics(lines: [
            LyricLine(
                startMs: 1000, endMs: 4000, text: "Hello world",
                words: [
                    LyricWord(startMs: 1000, endMs: 2200, at: 0, length: 5),
                    LyricWord(startMs: 2300, endMs: 4000, at: 6, length: 5),
                ],
                hasKnownEnd: true,
                background: "oh yeah",
                backgroundWords: [
                    LyricWord(startMs: 3000, endMs: 3600, at: 0, length: 2),
                    LyricWord(startMs: 3600, endMs: 4200, at: 3, length: 4),
                ],
                alternate: false
            ),
            LyricLine(startMs: 5000, endMs: 7000, text: "Answer back", hasKnownEnd: true, alternate: true),
        ], synchronized: true, provider: "AMLL")

        let data = original.toTtml()!
        let parsed = Lyrics.fromTtml(String(decoding: data, as: UTF8.self))!
        XCTAssertTrue(parsed.synchronized)
        XCTAssertEqual(parsed.provider, "AMLL")
        XCTAssertEqual(parsed.lines.count, 2)
        XCTAssertEqual(parsed.lines[0].text, "Hello world")
        XCTAssertEqual(parsed.lines[0].words.count, 2)
        XCTAssertEqual(parsed.lines[0].background, "oh yeah")
        XCTAssertEqual(parsed.lines[0].backgroundWords.count, 2)
        XCTAssertFalse(parsed.lines[0].alternate)
        XCTAssertTrue(parsed.lines[1].alternate)
    }

    func testALongSongIsReadBackWhole() throws {
        let lines = (0 ..< 700).map { LyricLine(startMs: $0 * 1000, endMs: $0 * 1000 + 900, text: "Line \($0)", hasKnownEnd: true) }
        let written = try XCTUnwrap(Lyrics(lines: lines, synchronized: true).toTtml())
        XCTAssertEqual(Lyrics.fromTtml(String(decoding: written, as: UTF8.self))?.lines.count, 700)
        let lrc = (0 ..< 700).map { "[\($0 / 60):\(String(format: "%02d", $0 % 60))]Line \($0)" }.joined(separator: "\n")
        XCTAssertEqual(Lyrics.fromLrc(lrc)?.lines.count, 700)
    }

    func testTTMLEscapesAMarkedAmpersand() throws {
        // One character each, of two scalars.
        let text = "R&\u{fe0f}B <\u{338} x"
        let written = try XCTUnwrap(Lyrics(lines: [LyricLine(startMs: 1000, endMs: 2000, text: text, hasKnownEnd: true)],
                                           synchronized: true).toTtml())
        let read = try XCTUnwrap(Lyrics.fromTtml(String(decoding: written, as: UTF8.self))?.lines.first?.text)
        XCTAssertEqual(Array(read.utf16), Array(text.utf16))
    }

    func testOneStampForEveryLineIsNoTiming() throws {
        let lyrics = try XCTUnwrap(Lyrics.fromLrc("[00:00.00]One\n[00:00.00]Two\n[00:00.00]Three"))
        XCTAssertFalse(lyrics.synchronized)
        XCTAssertEqual(lyrics.lines.map(\.text), ["One", "Two", "Three"])
    }

    func testWordStampsNeverRunBackwards() throws {
        let line = try XCTUnwrap(Lyrics.fromLrc("[00:10.00]<00:09.00>One <00:12.00>two <00:11.00>three<00:13.00>\n[00:20.00]Next")?.lines.first)
        XCTAssertEqual(line.words.map(\.startMs), [10_000, 12_000, 12_000])
        XCTAssertEqual(line.words.map(\.endMs), [12_000, 12_000, 13_000])
    }

    func testWordsStayInPlaceBehindAWideSpace() throws {
        let line = try XCTUnwrap(Lyrics.fromLrc("[00:01.00]\u{3000}<00:01.00>君は<00:02.00>\u{3000}空へ<00:03.00>")?.lines.first)
        let units = Array(line.text.utf16)
        XCTAssertEqual(line.words.map { word in
            word.at + word.length <= units.count
                ? String(decoding: units[word.at ..< word.at + word.length], as: UTF16.self) : "outside"
        }, ["君は", "空へ"])
    }

    func testTTMLRejectsDTDAndSequentialTimeContainer() {
        XCTAssertNil(Lyrics.fromTtml("<!DOCTYPE tt><tt><body><div><p>hi</p></div></body></tt>"))
        XCTAssertNil(Lyrics.fromTtml(#"<tt xmlns="http://www.w3.org/ns/ttml"><body timeContainer="seq"><div><p begin="1s">hi</p></div></body></tt>"#))
    }

    func testDropCreditsMarkRestsAndLanguageDetection() {
        var lyrics = Lyrics(lines: [
            LyricLine(startMs: 0, endMs: 1000, text: "Song - Singer"),
            LyricLine(startMs: 1000, endMs: 2000, text: "作詞：誰か"),
            LyricLine(startMs: 8000, endMs: 10_000, text: "君は空を見上げた", hasKnownEnd: true),
            LyricLine(startMs: 20_000, endMs: 23_000, text: "星が光る夜", hasKnownEnd: true),
            LyricLine(startMs: 24_000, endMs: 25_000, text: "Mixed by Someone"),
        ], synchronized: true)
        lyrics.dropCredits(title: "Song", artists: "Singer")
        XCTAssertEqual(lyrics.lines.map(\.text), ["君は空を見上げた", "星が光る夜"])
        XCTAssertEqual(Lyrics.languageOf(lyrics.lines.map(\.text)), "ja")

        lyrics.markRests(durationMs: 35_000)
        // Intro rest (0..8000), interlude rest (10000..20000), outro rest (23000..35000).
        XCTAssertEqual(lyrics.lines.filter(\.rest).count, 3)

        XCTAssertEqual(Lyrics.languageOf(["the night is young and you are my star"]), "en")
        XCTAssertEqual(Lyrics.languageOf(["사랑해 나의 별"]), "ko")
        XCTAssertEqual(Lyrics.languageOf(["Привет мир"]), "ru")
    }

    func testAProvidersNameForAnInterludeIsNotSung() throws {
        var lyrics = try XCTUnwrap(Lyrics.fromLrc("""
        [00:00.00](Intro)
        [00:08.00]one two
        [00:10.00]three four
        [00:12.00]【間奏】
        [00:30.00]five six
        [00:32.00]music is here
        [00:34.00]- Guitar Solo -
        [00:50.00]intro to you
        [00:52.00][Instrumental]
        """))
        lyrics.markRests(durationMs: 70_000)
        XCTAssertEqual(lyrics.lines.filter { !$0.rest }.map(\.text), ["one two", "three four", "five six", "music is here", "intro to you"])
        XCTAssertEqual(lyrics.lines.filter(\.rest).map(\.startMs), [0, 12_000, 34_000, 52_000])
        XCTAssertEqual(lyrics.lines.filter(\.rest).map(\.endMs), [8000, 30_000, 50_000, 70_000])
    }

    func testALineSungAgainTakesAsLongAsBefore() throws {
        // held far longer than its syllables would tell
        var lyrics = try XCTUnwrap(Lyrics.fromLrc("""
        [00:10.00]one two three four
        [00:12.00]five six seven eight
        [00:14.00]ah
        [00:23.00]one two three four
        [00:25.00]five six seven eight
        [00:27.00]nine ten eleven
        [00:29.00]Ah
        [01:00.00]one two three four
        """))
        lyrics.markRests(durationMs: 63_000)
        let rest = try XCTUnwrap(lyrics.lines.first { $0.rest && $0.startMs > 20_000 })
        XCTAssertEqual(rest.startMs, 38_000)
        XCTAssertEqual(rest.endMs, 60_000)
    }

    func testCoincidentLinesSungRangeWordIndexAndNextChange() {
        let lyrics = Lyrics(lines: [
            LyricLine(startMs: 1000, endMs: 5000, text: "First", words: [
                LyricWord(startMs: 1000, endMs: 2500, at: 0, length: 5),
            ], hasKnownEnd: true),
            LyricLine(startMs: 3000, endMs: 6000, text: "Second", hasKnownEnd: true),
            LyricLine(startMs: 3000, endMs: 6000, text: "Harmony", hasKnownEnd: true, alternate: true),
        ], synchronized: true)

        XCTAssertEqual(lyrics.lineIndex(at: 3500), 1)
        // Line 0 still overlaps by >= 700 ms past line 1's start, and line 2 is coincident with line 1.
        XCTAssertEqual(lyrics.sungLines(index: 1, at: 3500), 0 ... 2)
        XCTAssertEqual(lyrics.wordIndex(line: 0, at: 1500), 0)
        XCTAssertNil(lyrics.wordIndex(line: 0, at: 2600))
        XCTAssertEqual(lyrics.nextChange(index: 0, at: 1500), 2500)
    }

    private static let words = #"{"provider":"AMLL","syncedLyrics":"[00:01.00]<00:01.00>君は <00:02.00>空へ<00:04.00>\n[00:05.00]<00:05.00>星を <00:06.00>見る<00:08.00>"}"#
    private static let plain = #"{"source":"YouTube Music","timed":false,"lines":[{"text":"君は空へ"},{"text":"星を見る"}]}"#

    @MainActor
    private func makeLyrics() -> (SongLyrics, StubLyricsProvider, LyricsStore) {
        let dir = makeCoreTempDir()
        let store = LyricsStore(directory: dir.appendingPathComponent("Lyrics", isDirectory: true))
        let client = StubLyricsProvider()
        let settings = Settings(directory: dir)
        settings.lyricsTimingMode = .always
        let lyrics = SongLyrics(settings: settings, store: store, providerClient: client)
        lyrics.retryDelay = {}
        return (lyrics, client, store)
    }

    @MainActor
    func testAnEpisodeShowsItsCaptionsAndNoSongsLyrics() async {
        let (lyrics, client, _) = makeLyrics()
        client.captions["ep1"] = #"{"timed":true,"source":"YouTube Automatic Captions","language":"ja","lines":["#
            + #"{"text":"はい","startMs":1000,"endMs":2000},{"text":"それで","startMs":90000,"endMs":91000}]}"#
        for id in ["ep1", "ep2", "song"] {
            client.youtube[id] = Self.plain
            client.external[id] = Self.words
        }
        // one is told by its flag, the other by its show
        let first = Track(id: "ep1", title: "#1", artist: "Host", durationMs: 5_400_000, source: .youtube("ep1"), isEpisode: true)
        let second = Track(id: "ep2", title: "#2", artist: "Host", albumID: "MPSPPLshow", durationMs: 600_000, source: .youtube("ep2"))
        lyrics.trackChanged(to: first)
        await lyrics.waitForLoad()
        XCTAssertEqual(lyrics.provider, "YouTube Automatic Captions")
        XCTAssertTrue(lyrics.synchronized)
        // a minute without words is no interlude
        XCTAssertEqual(lyrics.lines.map(\.text), ["はい", "それで"])

        lyrics.trackChanged(to: second)
        await lyrics.waitForLoad()
        XCTAssertFalse(lyrics.has)
        XCTAssertFalse(lyrics.message.isEmpty)
        XCTAssertEqual(client.asked, 0)
        XCTAssertTrue(client.externalQueries.isEmpty)

        lyrics.trackChanged(to: Track(id: "song", title: "Star", artist: "Miku", durationMs: 30_000, source: .youtube("song")))
        await lyrics.waitForLoad()
        XCTAssertEqual(lyrics.provider, "AMLL")
        XCTAssertEqual(client.asked, 1)
    }

    /// Lyrics shown while the better source was out of reach are not kept.
    @MainActor
    func testBetterLyricsArriveAfterASourceFailed() async {
        let (lyrics, client, _) = makeLyrics()
        let track = Track(id: "yt1", title: "Star", artist: "Miku", durationMs: 30_000, source: .youtube("yt1"))
        client.youtube["yt1"] = Self.plain
        lyrics.trackChanged(to: track)
        await lyrics.waitForLoad()
        XCTAssertTrue(lyrics.has)
        XCTAssertFalse(lyrics.synchronized)

        client.external["yt1"] = Self.words
        lyrics.trackChanged(to: track)
        await lyrics.waitForLoad()
        XCTAssertEqual(lyrics.shown?.timing, .word)

        // Those are kept.
        let asked = client.asked
        lyrics.trackChanged(to: track)
        await lyrics.waitForLoad()
        XCTAssertEqual(client.asked, asked)
    }

    @MainActor
    func testKeptLyricsAreLookedUpAgainWhenOld() async throws {
        let (lyrics, client, store) = makeLyrics()
        let track = Track(id: "yt1", title: "Star", artist: "Miku", durationMs: 30_000, source: .youtube("yt1"))
        client.youtube["yt1"] = Self.plain
        client.external["yt1"] = "{}"
        lyrics.trackChanged(to: track)
        await lyrics.waitForLoad()
        XCTAssertEqual(client.asked, 1)
        var entry = try XCTUnwrap(store.cachedFiles().first.flatMap { LyricsStore.readCached(at: $0) })
        for (days, asked) in [(1.0, 1), (3.0, 2)] {
            entry.cachedAt = Date().timeIntervalSince1970 - days * 86_400
            store.saveCached(entry)
            lyrics.trackChanged(to: track)
            await lyrics.waitForLoad()
            XCTAssertEqual(client.asked, asked)
        }
    }

    @MainActor
    func testLyricsAreSoughtOnceTheLengthIsKnown() async {
        let (lyrics, client, _) = makeLyrics()
        client.youtube["yt1"] = Self.plain
        lyrics.trackChanged(to: Track(id: "yt1", title: "Star", artist: "Miku", durationMs: 0, source: .youtube("yt1")))
        await lyrics.waitForLoad()
        XCTAssertFalse(lyrics.synchronized)
        client.external["yt1"] = Self.words
        lyrics.playbackUpdated(positionMs: 0, durationMs: 30_000, playing: true, loading: false)
        await lyrics.waitForLoad()
        XCTAssertEqual(lyrics.shown?.timing, .word)
        XCTAssertEqual(client.externalQueries.last?.durationMs, 30_000)
    }

    @MainActor
    func testALostConnectionIsTriedOnceMoreAndNamed() async {
        let (lyrics, client, _) = makeLyrics()
        let track = Track(id: "yt1", title: "Star", artist: "Miku", durationMs: 30_000, source: .youtube("yt1"))
        let next = Track(id: "yt2", title: "Sun", artist: "Miku", durationMs: 30_000, source: .youtube("yt2"))
        let offline = CoreError("Could not communicate with YouTube Music.")
        client.youtube = ["yt1": Self.plain, "yt2": Self.plain]
        client.external = ["yt1": "{}", "yt2": "{}"]
        lyrics.playbackUpdated(positionMs: 0, durationMs: 0, playing: true, loading: false)
        client.troubles = [offline]
        lyrics.trackChanged(to: track)
        await lyrics.waitForLoad()
        XCTAssertFalse(lyrics.requestFailed)
        XCTAssertTrue(lyrics.has)

        client.troubles = [offline]
        lyrics.playbackUpdated(positionMs: 0, durationMs: 30_000, playing: true, loading: false, upcoming: [next])
        await lyrics.waitForPrefetch()
        XCTAssertEqual(lyrics.lookups.map(\.state), [.ready])

        let other = Track(id: "yt3", title: "Moon", artist: "Miku", durationMs: 30_000, source: .youtube("yt3"))
        client.troubles = [offline, offline]
        client.external["yt3"] = "{}"
        lyrics.playbackUpdated(positionMs: 0, durationMs: 30_000, playing: true, loading: false, upcoming: [other])
        await lyrics.waitForPrefetch()
        XCTAssertEqual(lyrics.lookups.map(\.state), [.failed])
    }

    @MainActor
    func testSongLyricsLoadingDelayAttachDetachAndPreview() async throws {
        let dir = makeCoreTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = Settings(directory: dir)
        let store = LyricsStore(directory: dir.appendingPathComponent("Lyrics", isDirectory: true))
        let client = StubLyricsProvider()
        let track = Track(id: "yt1", title: "Star", artist: "Miku", durationMs: 30_000, source: .youtube("yt1"))

        client.youtube["yt1"] = #"{"source":"YouTube Music","timed":true,"lines":[{"startMs":1000,"endMs":4000,"text":"君は空へ"},{"startMs":5000,"endMs":8000,"text":"星を見る"}]}"#
        client.external["yt1"] = #"{"provider":"AMLL","syncedLyrics":"[00:01.00]<00:01.00>君は <00:02.00>空へ<00:04.00>\n[00:05.00]<00:05.00>星を <00:06.00>見る<00:08.00>"}"#

        var sought: [Int] = []
        var exactPos = 2500.0
        var errors: [String] = []
        let songLyrics = SongLyrics(
            settings: settings, store: store, providerClient: client,
            exactPositionMs: { exactPos },
            seek: { sought.append($0) },
            reportError: { errors.append($0) }
        )

        songLyrics.trackChanged(to: track, durationMs: 30_000)
        await songLyrics.waitForLoad()

        XCTAssertTrue(songLyrics.has)
        XCTAssertTrue(songLyrics.synchronized)
        XCTAssertEqual(songLyrics.provider, "AMLL")
        XCTAssertEqual(songLyrics.shown?.timing, .word)

        // Per-song delay + global offset affect playheadMs, activeIndex, lineText, and seek.
        songLyrics.delayMs = 500
        settings.lyricsGlobalOffsetMs = 200
        XCTAssertEqual(songLyrics.offsetMs, 700)
        XCTAssertEqual(songLyrics.playheadMs(), 1800)
        XCTAssertEqual(songLyrics.lineText(atMs: 2500), "君は 空へ")
        songLyrics.seek(toLine: 1)
        XCTAssertEqual(sought, [5700])

        // Automatic preview is overridden when user sets a non-zero manual delay.
        let autoLyrics = Lyrics(lines: [LyricLine(startMs: 500, endMs: 3500, text: "auto")], synchronized: true)
        songLyrics.preview(autoLyrics, origin: .automatic)
        XCTAssertTrue(songLyrics.previewing)
        XCTAssertEqual(songLyrics.delayMs, 0)
        songLyrics.delayMs = 300
        XCTAssertFalse(songLyrics.previewing)
        XCTAssertEqual(songLyrics.delayMs, 300)

        // Attach local LRC file and detach back to remote.
        let lrcURL = dir.appendingPathComponent("custom.lrc")
        try Data("[00:02.00]添付された歌詞".utf8).write(to: lrcURL)
        XCTAssertTrue(songLyrics.attach(file: lrcURL))
        await songLyrics.waitForLoad()
        XCTAssertTrue(songLyrics.hasLocal)
        XCTAssertEqual(songLyrics.lines.first?.text, "添付された歌詞")

        let badURL = dir.appendingPathComponent("empty.lrc")
        try Data("   ".utf8).write(to: badURL)
        XCTAssertFalse(songLyrics.attach(file: badURL))
        XCTAssertFalse(errors.isEmpty)

        songLyrics.detachLocal()
        await songLyrics.waitForLoad()
        XCTAssertFalse(songLyrics.hasLocal)
        XCTAssertEqual(songLyrics.provider, "AMLL")

        exactPos = 6000
        songLyrics.playbackUpdated(positionMs: 6000, durationMs: 30_000, playing: true, loading: false)
        XCTAssertEqual(songLyrics.activeIndex, 1)
    }
}
