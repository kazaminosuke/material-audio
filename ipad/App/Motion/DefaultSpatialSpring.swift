// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// `qml/motion/DefaultSpatialSpring.qml`: Material 3 Expressive default spatial
/// spring (stiffness 380, damping ratio 0.8; Qt fit spring 4.0, damping 0.35 /
/// 0.42 reduced, epsilon 0.002).
enum DefaultSpatialSpringMotion {
    static let spring: Double = 4.0
    static let damping: Double = 0.35
    static let reducedDamping: Double = 0.42
    static let epsilon: Double = 0.002

    static func animation(still: Stillness = .normal) -> Animation? {
        Motion.animation(Motion.defaultSpatial(reduced: still.reduceMotion), still: still)
    }
}
