// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// `qml/motion/ElementMoveFastColor.qml`: 200 ms expressiveEffects for colours.
enum ElementMoveFastColorMotion {
    static let durationMs = 200
    static func animation(still: Stillness = .normal) -> Animation? {
        Motion.animation(Motion.expressiveEffects(Appearance.duration(durationMs, still: still)), still: still)
    }
}
