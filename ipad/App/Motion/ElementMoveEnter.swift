// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// `qml/motion/ElementMoveEnter.qml`: 400 ms emphasizedDecel.
enum ElementMoveEnterMotion {
    static let durationMs = 400
    static func animation(still: Stillness = .normal) -> Animation? {
        Motion.animation(Motion.emphasizedDecel(Appearance.motion(durationMs, still: still)), still: still)
    }
}
