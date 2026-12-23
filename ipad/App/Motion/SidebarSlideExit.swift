// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// `qml/motion/SidebarSlideExit.qml`: 250 ms standardAccel.
enum SidebarSlideExitMotion {
    static let durationMs = 250
    static func animation(still: Stillness = .normal) -> Animation? {
        Motion.animation(Motion.standardAccel(Appearance.motion(durationMs, still: still)), still: still)
    }
}
