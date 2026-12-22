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
        let a = FakeCatalog().albums[0].tracks[0], b = FakeCatalog().albums[0].tracks[1]
        store.setLiked(a, true)
        store.setLiked(b, true)
        store.setLiked(a, false)
        XCTAssertNil(store.createPlaylist("   "))
        let list = store.createPlaylist(" Mine ")!
        store.add(a, to: list.id)
        store.add(a, to: list.id)
        store.add(b, to: list.id)
        store.move(in: list.id, from: [1], to: 0)
        store.rename(list.id, to: "")
        let track = try store.importFile(at: source, title: " ", artist: "X", album: nil, durationMs: 1000)
        XCTAssertEqual(track.title, "曲 one")
        XCTAssertThrowsError(try store.importFile(at: source, title: nil, artist: nil, album: nil, durationMs: 0))
        store.add(track, to: list.id)

        let again = LibraryStore(directory: directory)
        XCTAssertEqual(again.likedIDs, [b.id])
        // a song is remembered while something names it
        XCTAssertEqual(again.track(a.id), a)
        XCTAssertEqual(again.playlists[0].title, "Mine")
        XCTAssertEqual(again.playlists[0].trackIDs, [b.id, a.id, track.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: again.url(of: track)!.path))
        again.deleteImport(track.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: again.url(of: track)!.path))
        XCTAssertEqual(again.playlists[0].trackIDs, [b.id, a.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        again.remove(a.id, from: list.id)
        again.deletePlaylist(list.id)
        let last = LibraryStore(directory: directory)
        XCTAssertTrue(last.playlists.isEmpty)
        XCTAssertNil(last.track(a.id))
        XCTAssertEqual(last.track(b.id), b)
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
    func testHomeSearchMoreAndErrorStates() async {
        let rig = Rig()
        await rig.model.loadHome()
        XCTAssertEqual(rig.model.home.value?.shelves.count, 2)
        await rig.model.loadMoreHome()
        XCTAssertEqual(rig.model.home.value?.shelves.map(\.id), ["picks", "albums", "more"])
        XCTAssertNil(rig.model.home.value?.continuation)
        rig.model.search("harbor")
        rig.model.search("温室")
        await rig.model.waitForSearch()
        XCTAssertEqual(rig.model.searchState.value?.tracks.map(\.title), ["温室の電源"])
        await rig.model.loadMoreSongs()
        XCTAssertEqual(rig.model.searchState.value?.tracks.count, 3)
        XCTAssertNil(rig.model.searchState.value?.continuation)
        rig.model.search("   ")
        XCTAssertEqual(rig.model.searchState.value?.isEmpty, true)
        rig.catalog.failure = .unreachable
        rig.model.search("a")
        await rig.model.waitForSearch()
        XCTAssertTrue(rig.model.searchState.isFailed)
        // what was shown stays while a refresh fails only if nothing was shown
        await rig.model.loadHome()
        XCTAssertTrue(rig.model.home.isFailed)
        rig.catalog.failure = nil
        await rig.model.loadHome()
        XCTAssertNotNil(rig.model.home.value)
    }

    func testTheFirstPageIsAskedForOnceAndAfterTheAccount() async throws {
        let rig = Rig()
        await rig.model.start()
        await rig.model.start()
        XCTAssertEqual(rig.catalog.homeAsked, 1)
        XCTAssertNotNil(rig.model.home.value)

        try rig.secrets.write(Data(YouTubeSession(cookies: ["SAPISID": "x"], userAgent: "Test/1234567").json.utf8))
        let again = Rig(directory: rig.directory, secrets: rig.secrets)
        await again.model.start()
        XCTAssertTrue(again.model.account.isSignedIn)
        for _ in 0 ..< 100 where again.model.home.value == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(again.catalog.homeAsked, 1)
        XCTAssertEqual(again.session.sessions.count, 1)
    }

    func testSigningOutPausesWhatPlaysThroughTheAccount() async {
        let rig = Rig()
        await rig.model.account.signIn(YouTubeSession(cookies: ["SAPISID": "x"], userAgent: "Test/1234567"))
        await start(rig, 0)
        await rig.model.signOut()
        XCTAssertEqual(rig.model.player.state, .paused)
        XCTAssertFalse(rig.engine.playing)
    }

    func testLikesGoToTheAccountOnlyWhenSignedInAndComeBackWhenRefused() async {
        let rig = Rig()
        let song = rig.all[0]
        await rig.model.toggleLike(song)
        XCTAssertTrue(rig.model.library.isLiked(song.id))
        XCTAssertTrue(rig.catalog.actions.isEmpty)
        await rig.model.account.signIn(YouTubeSession(cookies: ["SAPISID": "x"], userAgent: "Test/1234567"))
        await rig.model.toggleLike(song)
        XCTAssertEqual(rig.catalog.actions, [.like(videoID: song.id, false)])
        rig.catalog.failure = .refused
        await rig.model.toggleLike(song)
        XCTAssertFalse(rig.model.library.isLiked(song.id))
        XCTAssertTrue(rig.model.actionFailed)
    }

    func testLyricsFromElsewhereReplaceCoarseOnesWhenAllowed() async {
        let rig = Rig()
        rig.catalog.better = [rig.all[1].id: "[00:01.00]<00:01.00>a <00:02.00>b",
                              rig.all[2].id: "[00:01.00]found"]
        await start(rig, 1)
        XCTAssertEqual(rig.model.lyrics?.lyrics.timing, .word)
        await start(rig, 2)
        XCTAssertEqual(rig.model.lyrics?.lyrics.lines.map(\.text), ["found"])
        // word-timed already: nothing is asked
        await start(rig, 0)
        XCTAssertFalse(rig.catalog.betterAsked.contains(rig.all[0].id))
        rig.model.settings.externalLyrics = false
        await start(rig, 1)
        XCTAssertEqual(rig.model.lyrics?.lyrics.timing, .line)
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
        await settle(rig)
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
        again.model.setUsesPCTiming(false)
        XCTAssertEqual(again.model.lyrics?.origin, .catalog)
        again.model.setUsesPCTiming(true)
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

    func testAnAnswerGivenUpByTheTransportEndsTheWait() async {
        let rig = Rig(aligner: FakeAligner { _ in throw CancellationError() })
        await start(rig, 1)
        rig.model.requestPCTiming()
        await rig.model.waitForAlignment()
        XCTAssertEqual(rig.model.alignState, .idle)
        XCTAssertNil(rig.model.alignTrackID)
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
        await settle(rig)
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
