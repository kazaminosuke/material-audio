// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// `qml/motion/ElementResize.qml`: 300 ms emphasized.
enum ElementResizeMotion {
    static let durationMs = 300
    static func animation(still: Stillness = .normal) -> Animation? {
        Motion.animation(Motion.emphasized(Appearance.motion(durationMs, still: still)), still: still)
    }
}
