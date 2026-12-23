// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// `qml/motion/ElementMove.qml`: 500 ms expressiveDefaultSpatial.
enum ElementMoveMotion {
    static let durationMs = 500
    static func animation(still: Stillness = .normal) -> Animation? {
        Motion.animation(Motion.expressiveDefaultSpatial(Appearance.motion(durationMs, still: still)), still: still)
    }
}
