// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MaterialAudioCore

final class LyricsTests: XCTestCase {
    func testPlainLinesAndTags() {
        let plain = Lyrics.parse("[ar:someone]\none\n\ntwo\n")!
        XCTAssertEqual(plain.timing, .none)
        XCTAssertEqual(plain.lines.map(\.text), ["one", "two"])
        XCTAssertNil(plain.lineIndex(at: 1000))
        XCTAssertNil(Lyrics.parse("[00:01.00]\n...\n"))
        XCTAssertNil(Lyrics.parse(""))
        XCTAssertEqual(Lyrics.parse("[Chorus] sing")!.lines[0].text, "[Chorus] sing")
    }

    func testLineTimesOffsetAndRepeatedStamps() {
        let lyrics = Lyrics.parse("[offset:500]\n[00:10.00][00:30.00]again\n[00:20.00]middle", durationMs: 40_000)!
        XCTAssertEqual(lyrics.timing, .line)
        XCTAssertEqual(lyrics.lines.map(\.startMs), [9500, 19_500, 29_500])
        XCTAssertEqual(lyrics.lines.map(\.text), ["again", "middle", "again"])
        XCTAssertEqual(lyrics.lines.last!.endMs, 40_000)
        XCTAssertNil(lyrics.lineIndex(at: 9499))
        XCTAssertEqual(lyrics.lineIndex(at: 9500), 0)
        XCTAssertEqual(lyrics.lineIndex(at: 29_600), 2)
        XCTAssertEqual(lyrics.sungLength(line: 0, at: 9500), 5)
        XCTAssertEqual(lyrics.sungLength(line: 1, at: 9500), 0)
    }

    func testEnhancedWordsCountUtf16AndFillProportionally() {
        let lyrics = Lyrics.parse("[00:01.00]<00:01.00>𠮷 <00:02.00>ab<00:03.00>", durationMs: 9000)!
        XCTAssertEqual(lyrics.timing, .word)
        let line = lyrics.lines[0]
        XCTAssertEqual(line.text, "𠮷 ab")
        XCTAssertEqual(line.words.map(\.at), [0, 3])
        XCTAssertEqual(line.words.map(\.length), [2, 2])
        XCTAssertEqual(line.words.map(\.endMs), [2000, 3000])
        XCTAssertEqual(lyrics.sungLength(line: 0, at: 1500), 1)
        XCTAssertEqual(lyrics.sungLength(line: 0, at: 2000), 3)
        XCTAssertEqual(lyrics.sungLength(line: 0, at: 2500), 4)
        XCTAssertEqual(lyrics.sungLength(line: 0, at: 8000), 5)
    }

    func testStoreProtectsWordTimingsAndForgetsStalePCTiming() {
        let catalog = "[00:01.00]a b"
        var record = LyricsRecord()
        let base = LyricsStore.resolve(record: record, catalogText: catalog, durationMs: 9000)!
        record.timed = .init(sourceKey: LyricsStore.key(base.source!),
                             lyrics: Lyrics(lines: [LyricLine(startMs: 5, endMs: 9, text: "a b")], timing: .line),
                             model: "m")
        XCTAssertEqual(LyricsStore.resolve(record: record, catalogText: catalog, durationMs: 9000)!.origin, .pc)
        record.ignoresTimed = true
        XCTAssertEqual(LyricsStore.resolve(record: record, catalogText: catalog, durationMs: 9000)!.origin, .catalog)
        record.ignoresTimed = false
        record.userText = "other words"
        XCTAssertEqual(LyricsStore.resolve(record: record, catalogText: catalog, durationMs: 9000)!.origin, .user)
        record.userText = "[00:01.00]<00:01.00>a<00:02.00>b"
        let worded = LyricsStore.resolve(record: record, catalogText: catalog, durationMs: 9000)!
        XCTAssertNil(worded.source)
        XCTAssertEqual(worded.origin, .user)
    }

    func testSearchFolding() {
        XCTAssertTrue(matches("ｗｅｅｋｅｎｄ", ["Weekend Geometry"]))
        XCTAssertTrue(matches("cafe noir", ["Noir", "Café"]))
        XCTAssertTrue(matches("すいっち", ["スイッチひとつ"]))
        XCTAssertFalse(matches("か", ["が"]))
        XCTAssertFalse(matches("weekend zzz", ["Weekend"]))
        XCTAssertEqual(timeString(ms: 3_725_000), "1:02:05")
        XCTAssertEqual(timeString(ms: -1), "0:00")
    }
}

@MainActor
final class LibraryTests: XCTestCase {
    func testLikesPlaylistsAndImportsPersist() throws {
        let directory = temporaryDirectory()
        let source = directory.appendingPathComponent("曲 one.m4a")
        try Data([1, 2, 3]).write(to: source)
        let store = LibraryStore(directory: directory)
        store.toggleLike("a")
        store.toggleLike("b")
        store.toggleLike("a")
        XCTAssertNil(store.createPlaylist("   "))
        let list = store.createPlaylist(" Mine ")!
        store.add("a", to: list.id)
        store.add("a", to: list.id)
        store.add("b", to: list.id)
        store.move(in: list.id, from: [1], to: 0)
        store.rename(list.id, to: "")
        let track = try store.importFile(at: source, title: " ", artist: "X", album: nil, durationMs: 1000)
        XCTAssertEqual(track.title, "曲 one")
        XCTAssertThrowsError(try store.importFile(at: source, title: nil, artist: nil, album: nil, durationMs: 0))
        store.add(track.id, to: list.id)

        let again = LibraryStore(directory: directory)
        XCTAssertEqual(again.likedIDs, ["b"])
        XCTAssertEqual(again.playlists[0].title, "Mine")
        XCTAssertEqual(again.playlists[0].trackIDs, ["b", "a", track.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: again.url(of: track)!.path))
        again.deleteImport(track.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: again.url(of: track)!.path))
        XCTAssertEqual(again.playlists[0].trackIDs, ["b", "a"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        again.remove("a", from: list.id)
        again.deletePlaylist(list.id)
        XCTAssertTrue(LibraryStore(directory: directory).playlists.isEmpty)
    }

    func testDamagedLibraryIsKeptAside() throws {
        let directory = temporaryDirectory()
        try Data("{".utf8).write(to: directory.appendingPathComponent("library.json"))
        let store = LibraryStore(directory: directory)
        XCTAssertTrue(store.playlists.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("library.damaged.json").path))
    }
}

@MainActor
final class AppModelTests: XCTestCase {
    func testHomeSearchAndErrorStates() async {
        let rig = Rig()
        await rig.model.loadHome()
        XCTAssertEqual(rig.model.home.value?.count, 3)
        rig.model.search("harbor")
        rig.model.search("温室")
        await rig.model.waitForSearch()
        XCTAssertEqual(rig.model.searchState.value?.tracks.map(\.title), ["温室の電源"])
        rig.model.search("   ")
        XCTAssertEqual(rig.model.searchState.value?.isEmpty, true)
        rig.catalog.simulatesFailure = true
        rig.model.search("a")
        await rig.model.waitForSearch()
        XCTAssertTrue(rig.model.searchState.isFailed)
        await rig.model.loadHome()
        XCTAssertTrue(rig.model.home.isFailed)
        rig.catalog.simulatesFailure = false
        await rig.model.loadHome()
        XCTAssertNotNil(rig.model.home.value)
    }

    func testSettingsPersist() {
        let rig = Rig()
        rig.model.settings.appearance = .dark
        rig.model.settings.autoplay = false
        XCTAssertFalse(rig.model.player.autoplay)
        let again = Rig(directory: rig.directory)
        XCTAssertEqual(again.model.settings.appearance, .dark)
        XCTAssertFalse(again.model.player.autoplay)
    }

    private func start(_ rig: Rig, _ index: Int) async {
        rig.model.player.play(rig.all, at: index)
        await rig.model.waitForLyrics()
    }

    func testOffsetIsPerSongAndMovesTheTapSeek() async {
        let rig = Rig()
        await start(rig, 0)
        rig.model.adjustOffset(by: 500)
        rig.model.seek(toLine: 1)
        XCTAssertEqual(rig.model.player.positionMs, rig.model.lyrics!.lyrics.lines[1].startMs + 500)
        rig.engine.positionMs = 9500
        rig.model.player.tick()
        XCTAssertEqual(rig.model.lyricsPositionMs, 9000)
        await start(rig, 1)
        XCTAssertEqual(rig.model.lyricsOffsetMs, 0)
        await start(rig, 0)
        XCTAssertEqual(rig.model.lyricsOffsetMs, 500)
        rig.model.setOffset(999_999)
        XCTAssertEqual(rig.model.lyricsOffsetMs, LyricsStore.maxOffsetMs)
    }

    func testPCTimingIsAppliedCachedRevertedAndDroppedOnEdit() async {
        let rig = Rig()
        await start(rig, 1)  // line timed
        XCTAssertEqual(rig.model.lyrics?.lyrics.timing, .line)
        rig.model.requestPCTiming()
        await rig.model.waitForAlignment()
        XCTAssertEqual(rig.model.alignState, .applied)
        XCTAssertEqual(rig.model.lyrics?.origin, .pc)
        XCTAssertEqual(rig.model.lyrics?.lyrics.timing, .word)
        XCTAssertTrue(rig.model.hasPCTiming)

        let again = Rig(directory: rig.directory)
        await start(again, 1)
        XCTAssertEqual(again.model.lyrics?.origin, .pc)
        await again.model.setUsesPCTiming(false)
        XCTAssertEqual(again.model.lyrics?.origin, .catalog)
        await again.model.setUsesPCTiming(true)
        XCTAssertEqual(again.model.lyrics?.origin, .pc)

        let track = again.model.player.current!
        let accepted = await again.model.setLyricsText("新しい一行", for: track)
        XCTAssertTrue(accepted)
        XCTAssertEqual(again.model.lyrics?.origin, .user)
        let refused = await again.model.setLyricsText("...", for: track)
        XCTAssertFalse(refused)
        _ = await again.model.setLyricsText("", for: track)
        XCTAssertEqual(again.model.lyrics?.origin, .pc)
    }

    func testHandTimedWordsAreNeverSent() async {
        let rig = Rig(aligner: FakeAligner { _ in XCTFail("sent"); throw AlignError.timedOut })
        await start(rig, 0)  // word timed
        XCTAssertNil(rig.model.lyrics?.source)
        rig.model.requestPCTiming()
        await rig.model.waitForAlignment()
        XCTAssertEqual(rig.model.alignState, .idle)
    }

    func testFailuresKeepTheLyricsAndSayWhy() async {
        let rig = Rig(aligner: FakeAligner { _ in throw AlignError.refused("weak") })
        await start(rig, 3)
        let before = rig.model.lyrics
        rig.model.requestPCTiming()
        await rig.model.waitForAlignment()
        XCTAssertEqual(rig.model.alignState, .failed(.refused("weak")))
        XCTAssertEqual(rig.model.lyrics, before)
        let unpaired = Rig(paired: false)
        await start(unpaired, 3)
        unpaired.model.requestPCTiming()
        await unpaired.model.waitForAlignment()
        XCTAssertEqual(unpaired.model.alignState, .failed(.notPaired))
    }

    func testALateAnswerBelongsToItsSongAndCancelDropsIt() async {
        let rig = Rig(aligner: FakeAligner { request in
            try await Task.sleep(for: .milliseconds(50))
            return timedReply(request)
        })
        await start(rig, 1)
        let asked = rig.model.player.current!.id
        rig.model.requestPCTiming()
        await start(rig, 2)
        await rig.model.waitForAlignment()
        XCTAssertNotEqual(rig.model.lyrics?.origin, .pc)
        await start(rig, 1)
        XCTAssertEqual(rig.model.player.current?.id, asked)
        XCTAssertEqual(rig.model.lyrics?.origin, .pc)

        await start(rig, 3)
        rig.model.requestPCTiming()
        rig.model.cancelAlignment()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(rig.model.alignState, .idle)
        XCTAssertNotEqual(rig.model.lyrics?.origin, .pc)
    }

    func testAutomaticRequestsAreOptInAndOncePerSong() async {
        let count = Counter()
        let rig = Rig(aligner: FakeAligner { _ in count.add(); throw AlignError.refused("weak") })
        await start(rig, 1)
        await rig.model.waitForAlignment()
        XCTAssertEqual(count.value, 0)
        rig.model.settings.automaticPCTiming = true
        await rig.model.waitForAlignment()
        XCTAssertEqual(count.value, 1)
        await start(rig, 2)  // no lyrics at all
        await start(rig, 1)
        await rig.model.waitForAlignment()
        XCTAssertEqual(count.value, 1)
    }

    func testDeletingAnImportedSongLeavesNothingBehind() async throws {
        let rig = Rig()
        let source = rig.directory.appendingPathComponent("s.wav")
        try Data([0]).write(to: source)
        let track = try rig.model.library.importFile(at: source, title: "S", artist: nil, album: nil,
                                                     durationMs: 4000)
        rig.model.player.play([track, rig.all[0]])
        rig.model.deleteImport(track.id)
        XCTAssertEqual(rig.model.player.current?.id, rig.all[0].id)
        XCTAssertEqual(rig.model.player.state, .paused)
        XCTAssertTrue(rig.model.filteredImports("").isEmpty)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
