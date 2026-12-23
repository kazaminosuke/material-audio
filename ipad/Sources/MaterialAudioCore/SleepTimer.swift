// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// Stops playback after a chosen time, at the end of this song, or after N songs,
/// optionally fading volume down so silence lands on the deadline.
/// Matches PC `PlaybackController` sleep timer + `InteractionState.h` `sleepFadeLevel`.
@MainActor
@Observable
public final class SleepTimer {
    public struct TrackSnapshot: Equatable, Sendable {
        public var hasSong: Bool
        public var playing: Bool
        public var loading: Bool
        public var positionMs: Int
        public var durationMs: Int

        public init(hasSong: Bool = false, playing: Bool = false, loading: Bool = false,
                    positionMs: Int = 0, durationMs: Int = 0) {
            self.hasSong = hasSong
            self.playing = playing
            self.loading = loading
            self.positionMs = positionMs
            self.durationMs = durationMs
        }
    }

    public enum SongEndOutcome: Equatable, Sendable {
        case notWaiting
        case continueCounting
        case stopNow
    }

    public private(set) var deadline: Date?
    /// Whole length of the running timer in seconds (for progress ring).
    public private(set) var duration: Double = 0
    /// Running until the current song (or `songsLeft` songs) ends rather than a wall-clock duration.
    public private(set) var atSongEnd = false
    /// How many songs end before stopping, counting the one playing; 0 for a timed countdown.
    public var songsLeft: Int { atSongEnd ? remainingSongs : 0 }
    /// True while the timer is actively attenuating volume (slider locked in UI).
    public private(set) var managesVolume = false
    public var running: Bool { deadline != nil }

    private var remainingSongs = 0

    @ObservationIgnored private var fade = SleepTimerFade.none
    @ObservationIgnored private var volumeBefore: Double = -1
    @ObservationIgnored private var aheadMs: Int = 0
    @ObservationIgnored private var effectiveDeadline: Date?
    @ObservationIgnored private var rate: Double = 1.0
    @ObservationIgnored private var ratePositionMs: Int = 0
    @ObservationIgnored private var rateClockAt: Date?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private let autoTick: Bool
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored var getVolume: () -> Double
    @ObservationIgnored var setFadeVolume: (Double) -> Void
    @ObservationIgnored var restoreVolume: (Double) -> Void
    @ObservationIgnored var pausePlayback: () -> Void
    @ObservationIgnored var trackSnapshot: () -> TrackSnapshot
    @ObservationIgnored var songsAheadMs: (Int) -> Int

    public init(
        now: @escaping () -> Date = { Date() },
        autoTick: Bool = true,
        getVolume: @escaping () -> Double = { 1.0 },
        setFadeVolume: @escaping (Double) -> Void = { _ in },
        restoreVolume: @escaping (Double) -> Void = { _ in },
        pausePlayback: @escaping () -> Void = {},
        trackSnapshot: @escaping () -> TrackSnapshot = { TrackSnapshot() },
        songsAheadMs: @escaping (Int) -> Int = { _ in 0 }
    ) {
        self.now = now
        self.autoTick = autoTick
        self.getVolume = getVolume
        self.setFadeVolume = setFadeVolume
        self.restoreVolume = restoreVolume
        self.pausePlayback = pausePlayback
        self.trackSnapshot = trackSnapshot
        self.songsAheadMs = songsAheadMs
    }

    deinit {
        tickTask?.cancel()
    }

    /// Volume multiplier in `0...1` as a fraction of the starting volume.
    /// Silence lands exactly on the deadline in both fading modes.
    public static func fadeLevel(fade: SleepTimerFade, remainingSeconds: Double, durationSeconds: Double) -> Double {
        guard durationSeconds > 0 else { return 1 }
        switch fade {
        case .none:
            return 1
        case .finalSeconds:
            let window = min(10.0, durationSeconds)
            return remainingSeconds < window ? max(0.0, remainingSeconds / window) : 1
        case .entire:
            return min(max(remainingSeconds / durationSeconds, 0.0), 1.0)
        }
    }

    public func start(seconds: Int, fade: SleepTimerFade = .finalSeconds) {
        cancel()
        guard seconds > 0 else { return }
        let current = now()
        let end = current.addingTimeInterval(Double(seconds))
        deadline = end
        effectiveDeadline = end
        duration = Double(seconds)
        volumeBefore = getVolume()
        self.fade = fade
        atSongEnd = false
        remainingSongs = 0
        aheadMs = 0
        managesVolume = computeManagesVolume(at: current)
        startTicker()
    }

    public func startAtSongEnd(fade: SleepTimerFade = .finalSeconds) {
        startAfterSongs(1, fade: fade)
    }

    public func startAfterSongs(_ songs: Int, fade: SleepTimerFade = .finalSeconds) {
        cancel()
        let snapshot = trackSnapshot()
        guard snapshot.hasSong, snapshot.durationMs > 0, songs > 0 else { return }
        let current = now()
        atSongEnd = true
        remainingSongs = min(songs, 99)
        aheadMs = max(0, songsAheadMs(remainingSongs - 1))
        rate = 1.0
        ratePositionMs = snapshot.positionMs
        rateClockAt = current
        let remaining = (max(0.0, Double(snapshot.durationMs - snapshot.positionMs)) + Double(aheadMs)) / 1000.0
        let end = current.addingTimeInterval(remaining)
        deadline = end
        effectiveDeadline = end
        duration = max(1.0, remaining)
        volumeBefore = getVolume()
        self.fade = fade
        managesVolume = computeManagesVolume(at: current)
        startTicker()
    }

    public func cancel() {
        tickTask?.cancel()
        tickTask = nil
        let saved = volumeBefore
        volumeBefore = -1
        deadline = nil
        effectiveDeadline = nil
        duration = 0
        fade = .none
        atSongEnd = false
        remainingSongs = 0
        aheadMs = 0
        rate = 1.0
        ratePositionMs = 0
        rateClockAt = nil
        managesVolume = false
        if saved >= 0 { restoreVolume(saved) }
    }

    /// Recomputes remaining time when the queue changes while waiting for N songs.
    public func updateSongsAhead() {
        guard atSongEnd, running else { return }
        aheadMs = max(0, songsAheadMs(remainingSongs - 1))
        followSongEnd(at: now())
    }

    /// Called by `Player` when a track reaches its natural end.
    public func consumeSongEnd() -> SongEndOutcome {
        guard running, atSongEnd else { return .notWaiting }
        if remainingSongs > 1 {
            remainingSongs -= 1
            return .continueCounting
        }
        return .stopNow
    }

    /// Ends the timer, optionally pausing playback and restoring the pre-fade volume.
    public func finish(pausePlayback shouldPause: Bool) {
        let saved = volumeBefore
        tickTask?.cancel()
        tickTask = nil
        volumeBefore = -1
        deadline = nil
        effectiveDeadline = nil
        duration = 0
        fade = .none
        atSongEnd = false
        remainingSongs = 0
        aheadMs = 0
        rate = 1.0
        ratePositionMs = 0
        rateClockAt = nil
        managesVolume = false
        if shouldPause { pausePlayback() }
        if saved >= 0 { restoreVolume(saved) }
    }

    /// Advances the timer once; driven every 250 ms while running and callable directly in tests.
    public func tick() {
        guard running else { return }
        let current = now()
        if atSongEnd {
            followSongEnd(at: current)
        }
        guard let target = effectiveDeadline ?? deadline else { return }
        let remaining = target.timeIntervalSince(current)
        if remaining > 0 || atSongEnd {
            if fade != .none, volumeBefore >= 0 {
                let level = Self.fadeLevel(fade: fade, remainingSeconds: max(remaining, 0), durationSeconds: duration)
                setFadeVolume(volumeBefore * level)
            }
            let managed = computeManagesVolume(at: current)
            if managed != managesVolume { managesVolume = managed }
            return
        }
        finish(pausePlayback: true)
    }

    private func computeManagesVolume(at current: Date) -> Bool {
        guard let target = effectiveDeadline ?? deadline else { return false }
        switch fade {
        case .none:
            return false
        case .entire:
            return true
        case .finalSeconds:
            let window = min(10.0, duration)
            return target.timeIntervalSince(current) <= window
        }
    }

    private func followSongEnd(at current: Date) {
        let snapshot = trackSnapshot()
        let wall = rateClockAt.map { current.timeIntervalSince($0) } ?? 0
        let movedMs = snapshot.positionMs - ratePositionMs
        rateClockAt = current
        ratePositionMs = snapshot.positionMs
        if snapshot.playing && !snapshot.loading && wall >= 0.2 && movedMs > 0 {
            let wallMs = wall * 1000.0
            if Double(movedMs) < wallMs * 4.0 {
                let measured = min(max(Double(movedMs) / wallMs, 0.25), 4.0)
                rate = 0.8 * rate + 0.2 * measured
            }
        }
        let durationMs = Double(max(0, snapshot.durationMs))
        let remaining = (max(0.0, durationMs - Double(snapshot.positionMs)) + Double(aheadMs)) / rate / 1000.0
        let nextDeadline = current.addingTimeInterval(remaining)
        effectiveDeadline = nextDeadline
        if let shown = deadline, abs(nextDeadline.timeIntervalSince(shown)) > 0.75 {
            deadline = nextDeadline
        }
    }

    private func startTicker() {
        tickTask?.cancel()
        guard autoTick else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, self.running else { return }
                self.tick()
            }
        }
    }
}
