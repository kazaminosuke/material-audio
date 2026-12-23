// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// `qml/motion/ElementMoveSmall.qml`: 350 ms expressiveFastSpatial.
enum ElementMoveSmallMotion {
    static let durationMs = 350
    static func animation(still: Stillness = .normal) -> Animation? {
        Motion.animation(Motion.expressiveFastSpatial(Appearance.motion(durationMs, still: still)), still: still)
    }
}
