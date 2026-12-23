// SPDX-License-Identifier: GPL-3.0-or-later
// Pause for listening and search history (src/stats/HistoryPause.cpp).
import Foundation
import Observation

/// A pause in listening and search history: while it lasts nothing played is
/// counted in stats, nothing is sent to YouTube Music history and no search is
/// remembered. Lasts a chosen number of minutes or until resumed, and outlives
/// restarts through `Settings.historyPausedUntil`.
@MainActor
@Observable
public final class HistoryPause {
    /// Maximum timed pause: one week, matching PC `kLongestPauseMinutes`.
    public static let maxPauseMinutes = 7 * 24 * 60
    /// Re-check interval while paused, so waking from sleep ends the pause on time.
    private static let maxWaitSeconds: Double = 60

    public private(set) var paused = false
    /// When the pause ends; nil when not paused or paused indefinitely.
    public private(set) var until: Date?

    @ObservationIgnored public var onChange: (() -> Void)?
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var timerTask: Task<Void, Never>?

    public init(settings: Settings, now: @escaping @Sendable () -> Date = { Date() }) {
        self.settings = settings
        self.now = now
        check()
    }

    deinit {
        timerTask?.cancel()
    }

    /// Pauses for `minutes`, or until resumed when `minutes <= 0`.
    public func pauseFor(minutes: Int) {
        if minutes <= 0 {
            settings.historyPausedUntil = -1
        } else {
            let clamped = min(minutes, Self.maxPauseMinutes)
            settings.historyPausedUntil = now().timeIntervalSince1970 + Double(clamped * 60)
        }
        check()
    }

    public func resume() {
        settings.historyPausedUntil = 0
        check()
    }

    /// Re-evaluates `settings.historyPausedUntil` against the current time.
    public func check() {
        timerTask?.cancel()
        timerTask = nil

        let wasPaused = paused
        let oldUntil = until
        let raw = settings.historyPausedUntil

        if raw < 0 {
            paused = true
            until = nil
        } else if raw == 0 {
            paused = false
            until = nil
        } else {
            let left = raw - now().timeIntervalSince1970
            if left <= 0 {
                settings.historyPausedUntil = 0
                paused = false
                until = nil
            } else {
                paused = true
                until = Date(timeIntervalSince1970: raw)
                let delay = min(left, Self.maxWaitSeconds)
                timerTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(max(1, Int((delay * 1000).rounded()))))
                    guard !Task.isCancelled else { return }
                    self?.check()
                }
            }
        }

        if paused != wasPaused || until != oldUntil {
            onChange?()
        }
    }
}
