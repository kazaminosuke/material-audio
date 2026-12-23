// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// `qml/motion/SidebarSlideEnter.qml`: 300 ms standardDecel.
enum SidebarSlideEnterMotion {
    static let durationMs = 300
    static func animation(still: Stillness = .normal) -> Animation? {
        Motion.animation(Motion.standardDecel(Appearance.motion(durationMs, still: still)), still: still)
    }
}
