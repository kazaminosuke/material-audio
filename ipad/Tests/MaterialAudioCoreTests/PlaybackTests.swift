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
    func testPlayPauseSeekAndPrevious() {
        let rig = Rig()
        let player = rig.model.player
        player.play(Array(rig.all.prefix(3)))
        XCTAssertEqual(player.state, .playing)
        XCTAssertTrue(rig.engine.playing)
        player.seek(ms: 10_000)
        rig.engine.positionMs = 10_000
        player.toggle()
        XCTAssertEqual(player.state, .paused)
        XCTAssertFalse(rig.engine.playing)
        XCTAssertEqual(player.positionMs, 10_000)
        player.seek(ms: 999_999)
        XCTAssertEqual(player.positionMs, player.durationMs)
        player.seek(ms: -5)
        XCTAssertEqual(player.positionMs, 0)
        player.next()
        XCTAssertEqual(player.current?.id, rig.all[1].id)
        rig.engine.positionMs = 5000
        player.previous()
        XCTAssertEqual(player.current?.id, rig.all[1].id)
        XCTAssertEqual(player.positionMs, 0)
        player.previous()
        XCTAssertEqual(player.current?.id, rig.all[0].id)
    }

    func testSongEndAdvancesOnceAndStaleEndsAreIgnored() async {
        let rig = Rig()
        let player = rig.model.player
        player.autoplay = false
        player.play(Array(rig.all.prefix(2)))
        let first = rig.engine.endHandlers[0]
        first()
        XCTAssertEqual(player.current?.id, rig.all[1].id)
        first()
        XCTAssertEqual(player.current?.id, rig.all[1].id)
        rig.engine.finish()
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.positionMs, 0)
    }

    func testAutoplayExtendsTheQueueWithoutEnd() async {
        let rig = Rig()
        let player = rig.model.player
        player.play([rig.all[0]])
        var played = Set<String>()
        for _ in 0 ..< 30 {
            await player.waitForRefill()
            XCTAssertFalse(player.queue.upcoming.isEmpty)
            played.insert(player.current!.id)
            rig.engine.finish()
            XCTAssertEqual(player.state, .playing)
        }
        XCTAssertGreaterThan(played.count, 8)
        player.autoplay = false
        player.play([rig.all[0]])
        rig.engine.finish()
        XCTAssertEqual(player.state, .paused)
    }

    func testUnreadableSongsAreSkippedButNeverForever() {
        let rig = Rig()
        let player = rig.model.player
        player.autoplay = false
        rig.engine.unreadable = [rig.all[0].id]
        player.play(Array(rig.all.prefix(3)))
        XCTAssertEqual(player.current?.id, rig.all[1].id)
        XCTAssertEqual(player.state, .playing)
        rig.engine.unreadable = Set(rig.all.map(\.id))
        player.queue.repeatMode == .off ? player.cycleRepeat() : ()
        player.play(Array(rig.all.prefix(3)))
        XCTAssertEqual(player.state, .failed)
        rig.engine.unreadable = []
        player.toggle()
        XCTAssertEqual(player.state, .playing)
    }

    func testQueueingWithNothingPlayingLoadsPaused() {
        let rig = Rig()
        rig.model.player.addToQueue(rig.all[2])
        XCTAssertEqual(rig.model.player.current?.id, rig.all[2].id)
        XCTAssertEqual(rig.model.player.state, .paused)
        XCTAssertFalse(rig.engine.playing)
        rig.model.player.toggle()
        XCTAssertTrue(rig.engine.playing)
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

    func testDemoAudioIsSoundOfTheRightLength() {
        let samples = DemoSynth.samples(seed: 42, durationMs: 2000, rate: 8000)
        XCTAssertEqual(samples.count, 16_000)
        XCTAssertGreaterThan(samples.map { abs(Int($0)) }.max()!, 1000)
        let wave = DemoSynth.wave(samples, rate: 8000)
        XCTAssertEqual(wave.count, 44 + 32_000)
        XCTAssertEqual(String(decoding: wave.prefix(4), as: UTF8.self), "RIFF")
    }
}
