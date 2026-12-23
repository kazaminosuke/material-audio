// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 Expressive & end4 motion curves (`contract.md` §6, `qml/motion/*`).
enum Motion {
    // MARK: - Named animations matching qml/motion/*
    static let elementMove: Animation = expressiveDefaultSpatial(0.500)
    static let enter: Animation = emphasizedDecel(0.400)
    static let exit: Animation = emphasizedAccel(0.200)
    static let fast: Animation = expressiveEffects(0.200)
    static let small: Animation = expressiveFastSpatial(0.350)
    static let resize: Animation = emphasized(0.300)
    static let hoverFade: Animation = standard(0.350)
    static let clickBounce: Animation = expressiveDefaultSpatial(0.400)
    static let bounce: Animation = .interpolatingSpring(
        stiffness: MotionSpring.fastSpatial.stiffness,
        damping: MotionSpring.fastSpatial.damping(reduced: false)
    )
    static let defaultSpatial: Animation = .interpolatingSpring(
        stiffness: MotionSpring.defaultSpatial.stiffness,
        damping: MotionSpring.defaultSpatial.damping(reduced: false)
    )
    static let sidebarEnter: Animation = standardDecel(0.300)
    static let sidebarExit: Animation = standardAccel(0.250)

    static func bounce(reduced: Bool) -> Animation {
        .interpolatingSpring(
            stiffness: MotionSpring.fastSpatial.stiffness,
            damping: MotionSpring.fastSpatial.damping(reduced: reduced)
        )
    }

    static func defaultSpatial(reduced: Bool) -> Animation {
        .interpolatingSpring(
            stiffness: MotionSpring.defaultSpatial.stiffness,
            damping: MotionSpring.defaultSpatial.damping(reduced: reduced)
        )
    }

    // MARK: - Parameterized curves
    static func emphasized(_ seconds: Double) -> Animation {
        Animation(EmphasizedCurveAnimation(duration: seconds))
    }

    static func emphasizedDecel(_ seconds: Double) -> Animation {
        .timingCurve(0.05, 0.7, 0.1, 1.0, duration: seconds)
    }

    static func emphasizedAccel(_ seconds: Double) -> Animation {
        .timingCurve(0.3, 0.0, 0.8, 0.15, duration: seconds)
    }

    static func standard(_ seconds: Double) -> Animation {
        .timingCurve(0.2, 0.0, 0.0, 1.0, duration: seconds)
    }

    static func standardDecel(_ seconds: Double) -> Animation {
        .timingCurve(0.0, 0.0, 0.0, 1.0, duration: seconds)
    }

    static func standardAccel(_ seconds: Double) -> Animation {
        .timingCurve(0.3, 0.0, 1.0, 1.0, duration: seconds)
    }

    static func expressiveFastSpatial(_ seconds: Double) -> Animation {
        .timingCurve(0.42, 1.67, 0.21, 0.90, duration: seconds)
    }

    static func expressiveDefaultSpatial(_ seconds: Double) -> Animation {
        .timingCurve(0.38, 1.21, 0.22, 1.00, duration: seconds)
    }

    static func expressiveSlowSpatial(_ seconds: Double) -> Animation {
        .timingCurve(0.39, 1.29, 0.35, 0.98, duration: seconds)
    }

    static func expressiveEffects(_ seconds: Double) -> Animation {
        .timingCurve(0.34, 0.80, 0.34, 1.00, duration: seconds)
    }

    static func outBack(_ seconds: Double, overshoot: Double = 1.70158) -> Animation {
        Animation(BackCurveAnimation(duration: seconds, overshoot: overshoot, isOut: true))
    }

    static func inBack(_ seconds: Double, overshoot: Double = 1.70158) -> Animation {
        Animation(BackCurveAnimation(duration: seconds, overshoot: overshoot, isOut: false))
    }

    // MARK: - Performance-mode-aware execution
    static func animation(_ animation: Animation, still: Stillness) -> Animation? {
        still.performance ? nil : animation
    }

    @discardableResult
    static func run<Result>(_ animation: Animation?, still: Stillness, _ body: () throws -> Result) rethrows -> Result {
        if still.performance || animation == nil {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            return try withTransaction(transaction, body)
        }
        return try withAnimation(animation, body)
    }
}

/// Exact Qt `QEasingCurve::OutBack` / `InBack` cubic overshoot curve.
struct BackCurveAnimation: CustomAnimation {
    let duration: TimeInterval
    let overshoot: Double
    let isOut: Bool

    func animate<V>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? where V: VectorArithmetic {
        guard duration > 0, time < duration else { return nil }
        let t = max(0, min(1, time / duration))
        let progress: Double
        if isOut {
            let u = t - 1
            progress = 1 + (overshoot + 1) * u * u * u + overshoot * u * u
        } else {
            progress = (overshoot + 1) * t * t * t - overshoot * t * t
        }
        return value.scaled(by: progress)
    }
}

/// Material 3's two-segment emphasized cubic Bezier spline:
/// `[0.05, 0, 2/15, 0.06, 1/6, 0.4, 5/24, 0.82, 0.25, 1, 1, 1]`.
struct EmphasizedCurveAnimation: CustomAnimation {
    let duration: TimeInterval

    func animate<V>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? where V: VectorArithmetic {
        guard duration > 0, time < duration else { return nil }
        let x = max(0, min(1, time / duration))
        let y = Self.evaluate(x)
        return value.scaled(by: y)
    }

    static func evaluate(_ x: Double) -> Double {
        let midX = 1.0 / 6.0
        if x <= midX {
            return solveSegment(
                targetX: x,
                p0: (0, 0),
                p1: (0.05, 0),
                p2: (2.0 / 15.0, 0.06),
                p3: (midX, 0.4)
            )
        }
        return solveSegment(
            targetX: x,
            p0: (midX, 0.4),
            p1: (5.0 / 24.0, 0.82),
            p2: (0.25, 1.0),
            p3: (1.0, 1.0)
        )
    }

    private static func solveSegment(
        targetX: Double,
        p0: (Double, Double),
        p1: (Double, Double),
        p2: (Double, Double),
        p3: (Double, Double)
    ) -> Double {
        func cubic(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ t: Double) -> Double {
            let u = 1 - t
            return u * u * u * a + 3 * u * u * t * b + 3 * u * t * t * c + t * t * t * d
        }
        var lo = 0.0
        var hi = 1.0
        for _ in 0 ..< 16 {
            let mid = 0.5 * (lo + hi)
            if cubic(p0.0, p1.0, p2.0, p3.0, mid) < targetX { lo = mid } else { hi = mid }
        }
        return cubic(p0.1, p1.1, p2.1, p3.1, 0.5 * (lo + hi))
    }
}

/// Shared continuous spin clock (`UiState.spin` / `AmbientClock::spin`) evaluated
/// on demand by `TimelineView` consumers so idle UI does zero frame work.
enum AmbientSpin {
    /// Radians per second matching the PC's shared music spin clock (`0.9` rad/s).
    static let rate: Double = 0.9

    static func value(at date: Date) -> Double {
        date.timeIntervalSinceReferenceDate * rate
    }
}
