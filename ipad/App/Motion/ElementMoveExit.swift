// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// `qml/motion/ElementMoveExit.qml`: 200 ms emphasizedAccel.
enum ElementMoveExitMotion {
    static let durationMs = 200
    static func animation(still: Stillness = .normal) -> Animation? {
        Motion.animation(Motion.emphasizedAccel(Appearance.motion(durationMs, still: still)), still: still)
    }
}
