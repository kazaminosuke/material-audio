// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// `qml/motion/ClickBounce.qml`: pressed button stretch (400 ms, expressiveDefaultSpatial).
enum ClickBounceMotion {
    static let durationMs = 400

    static func animation(still: Stillness = .normal) -> Animation? {
        Motion.animation(Motion.expressiveDefaultSpatial(Appearance.motion(durationMs, still: still)), still: still)
    }
}
