// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// One choice in a `SegmentedControl` (`qml/components/Segment.qml`, `contract.md` §6).
struct Segment: Hashable, Sendable {
    var text: String
    var symbol: String
    var label: String
    var enabled: Bool

    init(text: String = "", symbol: String = "", label: String = "", enabled: Bool = true) {
        self.text = text
        self.symbol = symbol
        self.label = label
        self.enabled = enabled
    }
}
