// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// `qml/motion/Drift.qml`: a phase that eases up to `speed` while `active`
/// (650 ms InOutSine) and eases back to rest, carrying on from where it stopped.
final class DriftClock {
    static let easeDurationMs: Double = 650
    static let threshold: Double = 0.0001

    var speed: Double
    var period: Double
    private(set) var value: Double = 0
    private var rate: Double = 0
    private var target: Double = 0
    private var eased: (from: Double, since: TimeInterval) = (0, 0)
    private var lastTime: TimeInterval?

    init(speed: Double = 1, period: Double = 2 * .pi) {
        self.speed = speed
        self.period = period
    }

    var isMoving: Bool { abs(rate) > Self.threshold }

    func step(at date: Date, active: Bool, reduceMotion: Bool) -> Double {
        let now = date.timeIntervalSinceReferenceDate
        let dt: Double
        if let last = lastTime {
            dt = min(max(now - last, 0), 0.1)
        } else {
            dt = 0
        }
        lastTime = now
        let targetRate = (active && !reduceMotion) ? speed : 0
        if targetRate != target {
            target = targetRate
            eased = (rate, now)
        }
        let share = min(1, max(0, (now - eased.since) / (Self.easeDurationMs / 1000)))
        rate = eased.from + (target - eased.from) * 0.5 * (1 - cos(.pi * share))
        if abs(rate) > Self.threshold, period > 0 {
            value = (value + rate * dt).truncatingRemainder(dividingBy: period)
            if value < 0 { value += period }
        }
        return value
    }

    func resetClock() {
        lastTime = nil
    }
}
