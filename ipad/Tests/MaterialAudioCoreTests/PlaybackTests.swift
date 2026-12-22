// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MaterialAudioCore

final class QueueTests: XCTestCase {
    private func queue(_ count: Int = 5, at start: Int = 0) -> PlayQueue {
        var queue = PlayQueue(randomSeed: 3)
        queue.start((0 ..< count).map { "t\($0)" }, at: start)
        return queue
    }

    func testAdvanceBackAndRepeat() {
        var q = queue(3)
        XCTAssertEqual(q.advance(natural: false)?.trackID, "t1")
        XCTAssertEqual(q.back()?.trackID, "t0")
        XCTAssertEqual(q.upcoming.map(\.trackID), ["t1", "t2"])
        XCTAssertNil(q.back())
        _ = q.advance(natural: true)
        _ = q.advance(natural: true)
        XCTAssertNil(q.advance(natural: true))
        XCTAssertEqual(q.current?.trackID, "t2")
        q.repeatMode = .all
        XCTAssertEqual(q.advance(natural: true)?.trackID, "t0")
        q.repeatMode = .one
        XCTAssertEqual(q.advance(natural: true)?.trackID, "t0")
        XCTAssertEqual(q.advance(natural: false)?.trackID, "t1")
    }

    func testManualQueueGoesFirstAndContextResumes() {
        var q = queue(3)
        q.addToQueue("a")
        q.addToQueue("b")
        q.playNext("c")
        XCTAssertEqual(q.manual.map(\.trackID), ["c", "a", "b"])
        XCTAssertEqual(q.advance(natural: false)?.trackID, "c")
        XCTAssertEqual(q.back()?.trackID, "t0")
        XCTAssertEqual(q.manual.map(\.trackID), ["c", "a", "b"])
        for expected in ["c", "a", "b", "t1", "t2"] {
            XCTAssertEqual(q.advance(natural: false)?.trackID, expected)
        }
    }

    func testReorderRemoveJumpAndPurge() {
        var q = queue(5)
        for t in ["a", "b", "c"] { q.addToQueue(t) }
        q.moveManual(from: [2], to: 0)
        XCTAssertEqual(q.manual.map(\.trackID), ["c", "a", "b"])
        q.moveManual(from: [0], to: 3)
        XCTAssertEqual(q.manual.map(\.trackID), ["a", "b", "c"])
        q.moveManual(from: [9], to: 0)
        q.moveManual(from: [0], to: 9)
        XCTAssertEqual(q.manual.map(\.trackID), ["a", "b", "c"])
        q.remove(q.manual[1].id)
        XCTAssertEqual(q.manual.map(\.trackID), ["a", "c"])
        XCTAssertEqual(q.jump(to: q.upcoming[2].id)?.trackID, "t3")
        XCTAssertEqual(q.upcoming.map(\.trackID), ["t4"])
        XCTAssertEqual(q.manual.count, 2)
        XCTAssertNil(q.jump(to: 999))
        q.purge("a")
        XCTAssertEqual(q.manual.map(\.trackID), ["c"])
        q.purge("t3")
        XCTAssertNil(q.current)
    }

    func testEveryItemKeepsItsOwnIDRoundAndRound() {
        var q = queue(3)
        q.repeatMode = .all
        for _ in 0 ..< 7 { _ = q.advance(natural: true) }
        for _ in 0 ..< 5 { _ = q.back() }
        let all = q.history + q.upcoming + [q.current].compactMap { $0 }
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
    }

    func testShuffleKeepsEveryUpcomingSongAndRestoresOrder() {
        var q = queue(30, at: 4)
        q.addToQueue("hand")
        q.setShuffle(true)
        XCTAssertEqual(Set(q.upcoming.map(\.trackID)), Set((5 ..< 30).map { "t\($0)" }))
        XCTAssertNotEqual(q.upcoming.map(\.trackID), (5 ..< 30).map { "t\($0)" })
        XCTAssertEqual(q.manual.map(\.trackID), ["hand"])
        q.setShuffle(false)
        XCTAssertEqual(q.upcoming.map(\.trackID), (5 ..< 30).map { "t\($0)" })
        var shuffled = PlayQueue(randomSeed: 9)
        shuffled.start(["a", "b", "c", "d"], at: 2, shuffle: true)
        XCTAssertEqual(shuffled.current?.trackID, "c")
        XCTAssertEqual(shuffled.upcoming.map(\.trackID).sorted(), ["a", "b", "d"])
    }
}

@MainActor
final class PlayerTests: XCTestCase {
    func testLoadPlayPauseSeekAndPrevious() async {
        let rig = Rig()
        let player = rig.model.player
        player.play(Array(rig.all.prefix(3)))
        XCTAssertEqual(player.state, .loading)
        XCTAssertTrue(player.isPlaying)
        await settle(rig)
        XCTAssertEqual(player.state, .playing)
        XCTAssertTrue(rig.engine.playing)
        XCTAssertEqual(rig.engine.preloaded, rig.all[1].id)
        player.seek(ms: 10_000)
        player.toggle()
        XCTAssertEqual(player.state, .paused)
        XCTAssertFalse(rig.engine.playing)
        XCTAssertEqual(player.positionMs, 10_000)
        player.seek(ms: 999_999)
        XCTAssertEqual(player.positionMs, player.durationMs)
        player.seek(ms: -5)
        XCTAssertEqual(player.positionMs, 0)
        player.next()
        await settle(rig)
        XCTAssertEqual(player.current?.id, rig.all[1].id)
        rig.engine.positionMs = 5000
        player.previous()
        XCTAssertEqual(player.current?.id, rig.all[1].id)
        XCTAssertEqual(player.positionMs, 0)
        player.previous()
        await settle(rig)
        XCTAssertEqual(player.current?.id, rig.all[0].id)
    }

    func testPauseAndSeekWhileLoading() async {
        let rig = Rig()
        let player = rig.model.player
        rig.engine.loadDelayMs = 30
        player.play([rig.all[0]])
        player.pause()
        XCTAssertEqual(player.state, .paused)
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(player.state, .paused)
        XCTAssertFalse(rig.engine.playing)
        XCTAssertTrue(rig.engine.loaded.isEmpty)
        player.seek(ms: 7000)
        player.resume()
        await player.waitForLoad()
        XCTAssertEqual(rig.engine.starts, [7000])

        player.play([rig.all[1]])
        try? await Task.sleep(for: .milliseconds(10))
        player.seek(ms: 9000)
        await player.waitForLoad()
        XCTAssertEqual(rig.engine.positionMs, 9000)
    }

    func testOnlyTheLastOfQuickSkipsSounds() async {
        let rig = Rig()
        let player = rig.model.player
        rig.engine.loadDelayMs = 20
        player.play(rig.all)
        player.next()
        player.next()
        await player.waitForLoad()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(rig.engine.loaded, [rig.all[2].id])
    }

    func testSongEndAdvancesOnce() async {
        let rig = Rig()
        let player = rig.model.player
        player.autoplay = false
        player.play(Array(rig.all.prefix(2)))
        await settle(rig)
        await finish(rig)
        XCTAssertEqual(player.current?.id, rig.all[1].id)
        await finish(rig)
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.positionMs, 0)
        player.tick()
        XCTAssertEqual(player.current?.id, rig.all[1].id)
        player.resume()
        await player.waitForLoad()
        XCTAssertEqual(rig.engine.starts.last, 0)
    }

    func testAutoplayExtendsTheQueueWithoutEnd() async {
        let rig = Rig()
        let player = rig.model.player
        player.play([rig.all[0]])
        await settle(rig)
        var played = Set<String>()
        for _ in 0 ..< 30 {
            await player.waitForRefill()
            XCTAssertFalse(player.queue.upcoming.isEmpty)
            played.insert(player.current!.id)
            await finish(rig)
            XCTAssertEqual(player.state, .playing)
        }
        XCTAssertGreaterThan(played.count, 8)
        player.autoplay = false
        player.play([rig.all[0]])
        await settle(rig)
        await finish(rig)
        XCTAssertEqual(player.state, .paused)
    }

    func testUnavailableSongsAreSkippedButNeverForever() async {
        let rig = Rig()
        let player = rig.model.player
        player.autoplay = false
        rig.engine.refusing = [rig.all[0].id: .unavailable]
        player.play(Array(rig.all.prefix(3)))
        await settle(rig)
        XCTAssertEqual(player.current?.id, rig.all[1].id)
        XCTAssertEqual(player.state, .playing)
        rig.engine.refusing = Dictionary(uniqueKeysWithValues: rig.all.map { ($0.id, .unavailable) })
        player.play(Array(rig.all.prefix(5)))
        await settle(rig)
        XCTAssertEqual(player.state, .failed)
        XCTAssertEqual(player.problem, .unavailable)
        rig.engine.refusing = [:]
        player.toggle()
        await player.waitForLoad()
        XCTAssertEqual(player.state, .playing)
    }

    func testARefusalIsShownNotRetriedAndAsksForSignIn() async {
        let rig = Rig()
        let player = rig.model.player
        rig.engine.failuresAhead = [.refused]
        player.play(rig.all)
        await settle(rig)
        XCTAssertEqual(player.state, .failed)
        XCTAssertEqual(player.problem, .signInRequired)
        XCTAssertEqual(player.current?.id, rig.all[0].id)
        XCTAssertTrue(rig.engine.loaded.isEmpty)

        player.isSignedIn = { true }
        player.retry()
        await player.waitForLoad()
        rig.engine.positionMs = 20_000
        rig.engine.broken = .refused
        player.tick()
        XCTAssertEqual(player.state, .failed)
        XCTAssertEqual(player.problem, .refused)
        XCTAssertEqual(rig.engine.loaded.count, 1)
    }

    func testALostConnectionIsReloadedWhereItStoppedAndGivenUpOnAtLast() async {
        let rig = Rig()
        let player = rig.model.player
        player.play([rig.all[0]])
        await settle(rig)
        rig.engine.positionMs = 12_000
        player.tick()
        rig.engine.broken = .offline
        player.tick()
        await player.waitForLoad()
        XCTAssertEqual(player.state, .playing)
        XCTAssertEqual(rig.engine.starts.last, 12_000)

        rig.engine.failuresAhead = Array(repeating: .offline, count: 10)
        rig.engine.broken = .offline
        player.tick()
        await player.waitForLoad()
        XCTAssertEqual(player.state, .failed)
        XCTAssertEqual(player.problem, .offline)
        // the four tries that a cut-off song is given, counting the one above
        XCTAssertEqual(rig.engine.failuresAhead.count, 7)
    }

    func testAChangedOutputReloadsInPlace() async {
        let rig = Rig()
        let player = rig.model.player
        player.play([rig.all[0]])
        await settle(rig)
        rig.engine.positionMs = 8000
        player.outputChanged()
        await player.waitForLoad()
        XCTAssertEqual(rig.engine.starts.last, 8000)
        player.pause()
        player.outputChanged()
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(rig.engine.loaded.count, 2)
    }

    func testQueueingWithNothingPlayingWaitsPaused() async {
        let rig = Rig()
        rig.model.player.addToQueue(rig.all[2])
        XCTAssertEqual(rig.model.player.current?.id, rig.all[2].id)
        XCTAssertEqual(rig.model.player.state, .paused)
        XCTAssertFalse(rig.engine.playing)
        rig.model.player.toggle()
        await rig.model.player.waitForLoad()
        XCTAssertTrue(rig.engine.playing)
    }

    /// Another account or output took the song out of the core.
    func testASongTheCoreLetGoOfIsLoadedAgainInPlace() async {
        let rig = Rig()
        let player = rig.model.player
        player.play([rig.all[0]])
        await settle(rig)
        rig.engine.positionMs = 9000
        player.tick()
        rig.engine.positionMs = 0
        rig.engine.broken = .superseded
        player.tick()
        XCTAssertEqual(player.positionMs, 9000)
        await player.waitForLoad()
        XCTAssertEqual(player.state, .playing)
        XCTAssertEqual(rig.engine.starts, [0, 9000])

        // while paused it waits for play
        player.pause()
        rig.engine.positionMs = 0
        rig.engine.broken = .superseded
        player.tick()
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.positionMs, 9000)
        player.resume()
        await player.waitForLoad()
        XCTAssertEqual(rig.engine.starts, [0, 9000, 9000])

        // but not for ever
        rig.engine.failuresAhead = Array(repeating: .superseded, count: 20)
        player.play([rig.all[1]])
        await player.waitForLoad()
        XCTAssertEqual(player.state, .failed)
        XCTAssertEqual(player.problem, .failed)
    }

    func testPausingAsTheSongEndsStaysPaused() async {
        let rig = Rig()
        let player = rig.model.player
        player.play(Array(rig.all.prefix(3)))
        await settle(rig)
        rig.engine.ended = true
        player.pause()
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.current?.id, rig.all[1].id)
        await settle(rig)
        XCTAssertFalse(rig.engine.playing)

        // the end is told once: seen while paused, it counts at the next play
        player.resume()
        await player.waitForLoad()
        player.pause()
        rig.engine.ended = true
        player.tick()
        rig.engine.ended = false
        XCTAssertEqual(player.current?.id, rig.all[1].id)
        player.resume()
        await player.waitForLoad()
        XCTAssertEqual(player.current?.id, rig.all[2].id)
        XCTAssertEqual(player.state, .playing)
    }

    func testTheEndWaitsForSimilarSongsStillOnTheirWay() async {
        let rig = Rig()
        let player = rig.model.player
        rig.catalog.radioDelayMs = 40
        player.play([rig.all[0]])
        await player.waitForLoad()
        rig.engine.ended = true
        player.tick()
        XCTAssertEqual(player.state, .loading)
        await player.waitForLoad()
        XCTAssertEqual(player.state, .playing)
        XCTAssertNotEqual(player.current?.id, rig.all[0].id)

        // they could not be had: asked for again at the end, then given up
        rig.catalog.failure = .unreachable
        player.play([rig.all[0]])
        await settle(rig)
        await finish(rig)
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.current?.id, rig.all[0].id)
    }

    func testSimilarSongsOfAnEarlierChoiceAreNotAdded() async {
        let rig = Rig()
        let player = rig.model.player
        rig.catalog.radioDelayMs = 30
        player.play([rig.all[0]])
        player.play([rig.all[5]])
        await settle(rig)
        await player.waitForRefill()
        let expected = try? await rig.catalog.radio(after: rig.all[5], excluding: [rig.all[0].id, rig.all[5].id])
        XCTAssertEqual(player.queue.upcoming.map(\.trackID), expected?.map(\.id))
    }

    func testPlayTriesAFailedSongAgain() async {
        let rig = Rig()
        let player = rig.model.player
        rig.engine.failuresAhead = [.failed]
        player.play([rig.all[0]])
        await settle(rig)
        XCTAssertEqual(player.state, .failed)
        player.resume()
        await player.waitForLoad()
        XCTAssertEqual(player.state, .playing)
    }

    func testRepeatCycleAndShuffle() {
        let rig = Rig()
        let player = rig.model.player
        XCTAssertEqual(player.queue.repeatMode, .off)
        player.cycleRepeat()
        XCTAssertEqual(player.queue.repeatMode, .all)
        player.cycleRepeat()
        XCTAssertEqual(player.queue.repeatMode, .one)
        player.cycleRepeat()
        XCTAssertEqual(player.queue.repeatMode, .off)
        player.play(rig.all, at: 0, shuffle: true)
        XCTAssertTrue(player.queue.shuffled)
        player.setShuffle(false)
        XCTAssertEqual(player.queue.upcoming.first?.trackID, rig.all[1].id)
    }
}
