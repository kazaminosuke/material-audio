// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

@MainActor
final class SleepTimerTests: XCTestCase {
    func testFadeLevelMath() {
        XCTAssertEqual(SleepTimer.fadeLevel(fade: .none, remainingSeconds: 2, durationSeconds: 60), 1)
        XCTAssertEqual(SleepTimer.fadeLevel(fade: .finalSeconds, remainingSeconds: 15, durationSeconds: 60), 1)
        XCTAssertEqual(SleepTimer.fadeLevel(fade: .finalSeconds, remainingSeconds: 5, durationSeconds: 60), 0.5, accuracy: 0.001)
        XCTAssertEqual(SleepTimer.fadeLevel(fade: .finalSeconds, remainingSeconds: 2, durationSeconds: 4), 0.5, accuracy: 0.001)
        XCTAssertEqual(SleepTimer.fadeLevel(fade: .entire, remainingSeconds: 30, durationSeconds: 60), 0.5, accuracy: 0.001)
        XCTAssertEqual(SleepTimer.fadeLevel(fade: .entire, remainingSeconds: 0, durationSeconds: 60), 0, accuracy: 0.001)
    }

    func testTimedTimerWithNoFadePausesAtDeadline() {
        var clock = Date(timeIntervalSince1970: 1_000)
        var volume = 0.8
        var paused = false
        let timer = SleepTimer(
            now: { clock },
            autoTick: false,
            getVolume: { volume },
            setFadeVolume: { volume = $0 },
            restoreVolume: { volume = $0 },
            pausePlayback: { paused = true }
        )

        timer.start(seconds: 30, fade: .none)
        XCTAssertTrue(timer.running)
        XCTAssertFalse(timer.atSongEnd)
        XCTAssertEqual(timer.songsLeft, 0)
        XCTAssertEqual(timer.duration, 30)
        XCTAssertFalse(timer.managesVolume)

        clock = clock.addingTimeInterval(20)
        timer.tick()
        XCTAssertTrue(timer.running)
        XCTAssertFalse(paused)
        XCTAssertEqual(volume, 0.8)

        clock = clock.addingTimeInterval(10)
        timer.tick()
        XCTAssertFalse(timer.running)
        XCTAssertNil(timer.deadline)
        XCTAssertTrue(paused)
        XCTAssertEqual(volume, 0.8)
    }

    func testEntireFadeAttenuatesAndRestoresVolume() {
        var clock = Date(timeIntervalSince1970: 2_000)
        var volume = 0.8
        var paused = false
        let timer = SleepTimer(
            now: { clock },
            autoTick: false,
            getVolume: { volume },
            setFadeVolume: { volume = $0 },
            restoreVolume: { volume = $0 },
            pausePlayback: { paused = true }
        )

        timer.start(seconds: 60, fade: .entire)
        XCTAssertTrue(timer.managesVolume)

        clock = clock.addingTimeInterval(30)
        timer.tick()
        XCTAssertEqual(volume, 0.4, accuracy: 0.001)
        XCTAssertFalse(paused)

        clock = clock.addingTimeInterval(30)
        timer.tick()
        XCTAssertFalse(timer.running)
        XCTAssertTrue(paused)
        XCTAssertEqual(volume, 0.8, accuracy: 0.001)
    }

    func testFinalSecondsFadeActivatesOnlyInFinalTenSecondsAndCancelRestores() {
        var clock = Date(timeIntervalSince1970: 3_000)
        var volume = 1.0
        let timer = SleepTimer(
            now: { clock },
            autoTick: false,
            getVolume: { volume },
            setFadeVolume: { volume = $0 },
            restoreVolume: { volume = $0 }
        )

        timer.start(seconds: 60, fade: .finalSeconds)
        XCTAssertFalse(timer.managesVolume)

        clock = clock.addingTimeInterval(45)
        timer.tick()
        XCTAssertFalse(timer.managesVolume)
        XCTAssertEqual(volume, 1.0, accuracy: 0.001)

        clock = clock.addingTimeInterval(10) // 5 seconds left
        timer.tick()
        XCTAssertTrue(timer.managesVolume)
        XCTAssertEqual(volume, 0.5, accuracy: 0.001)

        timer.cancel()
        XCTAssertFalse(timer.running)
        XCTAssertFalse(timer.managesVolume)
        XCTAssertEqual(volume, 1.0, accuracy: 0.001)
    }

    func testAtSongEndAndAfterNSongsModes() {
        var clock = Date(timeIntervalSince1970: 4_000)
        var volume = 0.6
        var snapshot = SleepTimer.TrackSnapshot(hasSong: true, playing: true, loading: false,
                                                positionMs: 10_000, durationMs: 60_000)
        var ahead = 120_000 // two 60s songs ahead

        let timer = SleepTimer(
            now: { clock },
            autoTick: false,
            getVolume: { volume },
            setFadeVolume: { volume = $0 },
            restoreVolume: { volume = $0 },
            trackSnapshot: { snapshot },
            songsAheadMs: { count in count > 0 ? ahead : 0 }
        )

        timer.startAfterSongs(3, fade: .finalSeconds)
        XCTAssertTrue(timer.running)
        XCTAssertTrue(timer.atSongEnd)
        XCTAssertEqual(timer.songsLeft, 3)
        // Remaining = 50s current + 120s ahead = 170s.
        XCTAssertEqual(timer.duration, 170, accuracy: 0.5)

        // End of song 1 -> 2 songs left.
        XCTAssertEqual(timer.consumeSongEnd(), .continueCounting)
        XCTAssertEqual(timer.songsLeft, 2)
        ahead = 60_000
        snapshot.positionMs = 0
        timer.updateSongsAhead()

        // End of song 2 -> 1 song left.
        XCTAssertEqual(timer.consumeSongEnd(), .continueCounting)
        XCTAssertEqual(timer.songsLeft, 1)
        ahead = 0
        timer.updateSongsAhead()

        // Seeking near the end updates the deadline and enters the 10-second fade window.
        snapshot.positionMs = 55_000
        clock = clock.addingTimeInterval(1)
        timer.tick()
        XCTAssertTrue(timer.managesVolume)
        XCTAssertEqual(volume, 0.3, accuracy: 0.05)

        // Even if wall clock drifts past deadline, song-end mode waits for consumeSongEnd().
        clock = clock.addingTimeInterval(20)
        timer.tick()
        XCTAssertTrue(timer.running)

        XCTAssertEqual(timer.consumeSongEnd(), .stopNow)
        timer.finish(pausePlayback: false)
        XCTAssertFalse(timer.running)
        XCTAssertEqual(timer.songsLeft, 0)
        XCTAssertEqual(volume, 0.6, accuracy: 0.001)
    }

    func testInvalidStartIgnored() {
        let timer = SleepTimer(autoTick: false)
        timer.start(seconds: 0, fade: .none)
        XCTAssertFalse(timer.running)
        timer.startAtSongEnd(fade: .finalSeconds) // no current song
        XCTAssertFalse(timer.running)
    }
}
