// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// `qml/motion/HoverFade.qml`: 350 ms standard.
enum HoverFadeMotion {
    static let durationMs = 350
    static func animation(still: Stillness = .normal) -> Animation? {
        Motion.animation(Motion.standard(Appearance.duration(durationMs, still: still)), still: still)
    }
}
