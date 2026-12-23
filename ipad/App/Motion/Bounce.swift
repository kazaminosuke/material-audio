// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// `qml/motion/Bounce.qml`: Material 3 Expressive fast spatial spring
/// (stiffness 800, damping ratio 0.6; Qt SpringAnimation fit spring 7.9,
/// damping 0.38 / 0.55 reduced, epsilon 0.002).
enum BounceMotion {
    static let spring: Double = 7.9
    static let damping: Double = 0.38
    static let reducedDamping: Double = 0.55
    static let epsilon: Double = 0.002

    static func animation(still: Stillness = .normal) -> Animation? {
        Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still)
    }
}
