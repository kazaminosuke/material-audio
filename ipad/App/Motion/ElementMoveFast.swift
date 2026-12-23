// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// `qml/motion/ElementMoveFast.qml`: 200 ms expressiveEffects.
enum ElementMoveFastMotion {
    static let durationMs = 200
    static func animation(still: Stillness = .normal) -> Animation? {
        Motion.animation(Motion.expressiveEffects(Appearance.motion(durationMs, still: still)), still: still)
    }
}
