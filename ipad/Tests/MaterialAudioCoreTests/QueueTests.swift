// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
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
        XCTAssertEqual(q.upNext.map(\.trackID), ["c", "a", "b", "t1", "t2"])
        XCTAssertEqual(q.manualCount, 3)
        XCTAssertEqual(q.advance(natural: false)?.trackID, "c")
        XCTAssertEqual(q.back()?.trackID, "t0")
        XCTAssertEqual(q.manual.map(\.trackID), ["c", "a", "b"])
        for expected in ["c", "a", "b", "t1", "t2"] {
            XCTAssertEqual(q.advance(natural: false)?.trackID, expected)
        }
    }

    func testRemovedSongsStayRemoved() {
        var q = queue(4)
        q.remove(q.upNext.first { $0.trackID == "t2" }!.id)
        q.setShuffle(true)
        q.setShuffle(false)
        XCTAssertEqual(q.upNext.map(\.trackID), ["t1", "t3"])

        q.repeatMode = .all
        for expected in ["t1", "t3", "t0", "t1", "t3"] {
            XCTAssertEqual(q.advance(natural: true)?.trackID, expected)
        }
    }

    func testUnshufflingAfterADeletedSongSkipsNothing() {
        var q = queue(5, at: 2)
        q.setShuffle(true)
        q.purge("t0")
        q.setShuffle(false)
        XCTAssertEqual(q.upNext.map(\.trackID), ["t3", "t4"])
    }

    func testReshufflingOnALaterLapLeavesTheCurrentSongOut() {
        var q = queue(3)
        q.repeatMode = .all
        for _ in 0 ..< 3 { _ = q.advance(natural: true) }
        XCTAssertEqual(q.current?.trackID, "t0")
        q.reshuffle()
        XCTAssertEqual(q.upNext.map(\.trackID).sorted(), ["t1", "t2"])
    }

    func testASongNeverHeardIsNoHistory() {
        var q = queue(4, at: 1)
        XCTAssertEqual(q.advance(natural: true, heard: false)?.trackID, "t2")
        XCTAssertTrue(q.history.isEmpty)
        _ = q.advance(natural: true)
        XCTAssertEqual(q.back(heard: false)?.trackID, "t2")
        XCTAssertTrue(q.upNext.isEmpty)
    }

    func testPlayLastPlacesAfterContextAndBeforeAutoplay() {
        var q = queue(3)
        q.addToQueue("m1")
        q.extend(["auto1", "auto2"])
        q.playLast("last1")
        q.playLast("last2")
        XCTAssertEqual(q.upNext.map(\.trackID), ["m1", "t1", "t2", "last1", "last2", "auto1", "auto2"])
        XCTAssertEqual(q.manualCount, 1)
        let last1ID = q.upNext.first(where: { $0.trackID == "last1" })!.id
        XCTAssertFalse(q.isManuallyQueued(last1ID))
    }

    func testRequeueDeduplicatesPendingManualAndAutoplayWithoutDroppingContext() {
        var q = queue(3) // current t0, upcoming t1, t2
        q.addToQueue("a")
        q.addToQueue("b")
        q.playNext("b") // moves b ahead of a
        XCTAssertEqual(q.manual.map(\.trackID), ["b", "a"])

        // Queueing t2 as playNext adds manual copy while preserving context copy.
        q.playNext("t2")
        XCTAssertEqual(q.upNext.map(\.trackID), ["t2", "b", "a", "t1", "t2"])

        // Promoting an autoplay item removes the old autoplay copy.
        q.extend(["auto1"])
        q.addToQueue("auto1")
        XCTAssertEqual(q.upNext.filter { $0.trackID == "auto1" }.count, 1)
        XCTAssertTrue(q.manual.contains { $0.trackID == "auto1" })
    }

    func testMoveByDeltaAndToIndexAcrossManualAndContext() {
        var q = queue(4) // current t0, upNext t1, t2, t3
        q.addToQueue("m1")
        q.addToQueue("m2")
        // upNext = [m1, m2, t1, t2, t3]
        let m1 = q.upNext[0].id
        let m2 = q.upNext[1].id
        let t3 = q.upNext[4].id

        XCTAssertFalse(q.canMove(m1, by: -1))
        XCTAssertTrue(q.canMove(m1, by: 1))
        XCTAssertFalse(q.canMove(t3, by: 1))
        XCTAssertFalse(q.canMove(m1, by: 2))
        XCTAssertFalse(q.canMove(999, by: 1))

        q.move(m1, by: 1)
        XCTAssertEqual(q.upNext.map(\.trackID), ["m2", "m1", "t1", "t2", "t3"])

        // Dragging a manual track past ordinary tracks keeps its manual flag.
        XCTAssertTrue(q.canMove(m2, to: 3))
        XCTAssertFalse(q.canMove(m2, to: 0))
        XCTAssertFalse(q.canMove(m2, to: -1))
        q.move(m2, to: 3)
        XCTAssertEqual(q.upNext.map(\.trackID), ["m1", "t1", "t2", "m2", "t3"])
        XCTAssertTrue(q.isManuallyQueued(m2))
        XCTAssertEqual(q.manualCount, 2)

        // Moving an autoplay item promotes it so clear/discard doesn't drop it.
        q.extend(["auto1"])
        let autoID = q.upNext.last!.id
        q.move(autoID, to: 1)
        XCTAssertEqual(q.upNext[1].trackID, "auto1")
        q.discardAutoplay()
        XCTAssertEqual(q.upNext[1].trackID, "auto1")

        // Clearing manual removes both manual items even though m2 is between context items.
        q.clearManual()
        XCTAssertEqual(q.manualCount, 0)
        XCTAssertEqual(q.upNext.map(\.trackID), ["auto1", "t1", "t2", "t3"])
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
        let all = q.history + q.upNext + [q.current].compactMap { $0 }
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

    func testReshuffleEnablesShuffleAndPreservesManualItems() {
        var q = queue(10, at: 0)
        q.addToQueue("hand1")
        q.addToQueue("hand2")
        XCTAssertFalse(q.shuffled)
        q.reshuffle()
        XCTAssertTrue(q.shuffled)
        XCTAssertEqual(q.manual.map(\.trackID), ["hand1", "hand2"])
        XCTAssertEqual(q.upNext.prefix(2).map(\.trackID), ["hand1", "hand2"])
        XCTAssertEqual(Set(q.upcoming.map(\.trackID)), Set((1 ..< 10).map { "t\($0)" }))
        XCTAssertNotEqual(q.upcoming.map(\.trackID), (1 ..< 10).map { "t\($0)" })
    }

    func testSpreadKeyAndSpreadShuffle() {
        XCTAssertEqual(PlayQueue.spreadKey(artist: "Artist A, Artist B", album: "Al"), "artist a")
        XCTAssertEqual(PlayQueue.spreadKey(artist: "Band & Guest", album: "Al"), "band")
        XCTAssertEqual(PlayQueue.spreadKey(artist: "Singer feat. Rapper", album: "Al"), "singer")
        XCTAssertEqual(PlayQueue.spreadKey(artist: "歌手、コラボ", album: "Al"), "歌手")
        XCTAssertEqual(PlayQueue.spreadKey(artist: "   ", album: "Soundtrack"), "album:soundtrack")

        // 6 songs by A, 6 by B, 6 by C: spread shuffle avoids long same-artist runs.
        var ids: [String] = ["seed"]
        var info: [String: ShuffleTrackInfo] = ["seed": ShuffleTrackInfo(trackID: "seed", artist: "Seed")]
        for artist in ["Alpha", "Beta", "Gamma"] {
            for i in 0 ..< 6 {
                let id = "\(artist)-\(i)"
                ids.append(id)
                info[id] = ShuffleTrackInfo(trackID: id, artist: artist, album: "Album")
            }
        }
        var q = PlayQueue(randomSeed: 42)
        q.start(ids, at: 0, shuffle: true, mode: .spread, trackInfo: info)
        let artists = q.upcoming.map { info[$0.trackID]!.artist }
        XCTAssertEqual(artists.count, 18)
        var longestRun = 1
        var currentRun = 1
        for i in 1 ..< artists.count {
            if artists[i] == artists[i - 1] {
                currentRun += 1
                longestRun = max(longestRun, currentRun)
            } else {
                currentRun = 1
            }
        }
        XCTAssertLessThanOrEqual(longestRun, 2)
    }

    func testFavouritesShuffleBiasesTowardFrequentlyPlayedRecentSongs() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let ids = ["start"] + (0 ..< 20).map { "s\($0)" }
        var stats: [String: TrackPlayStats] = [:]
        // s0 is played often and recently; s19 has never been played.
        stats["s0"] = TrackPlayStats(count: 80, lastPlayedAt: now.addingTimeInterval(-3600))

        var favSum = 0
        var coldSum = 0
        let trials = 60
        for seed in 1 ... trials {
            var q = PlayQueue(randomSeed: UInt64(seed * 97 + 1))
            q.start(ids, at: 0, shuffle: true, mode: .favourites, playStats: stats, now: now)
            let order = q.upcoming.map(\.trackID)
            favSum += order.firstIndex(of: "s0") ?? 0
            coldSum += order.firstIndex(of: "s19") ?? 0
        }
        XCTAssertLessThan(favSum, coldSum)
    }
}
