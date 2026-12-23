// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A setting that is one of a few choices, as segmented buttons. Where the row
/// is too narrow they go under the name and share its width (qml/settings/ConfigSelection.qml).
struct ConfigSelection: View {
    let text: String
    var note: String = ""
    var symbol: String = ""
    var keywords: String = ""
    var available: Bool = true
    var enabled: Bool = true
    var rowKey: String? = nil
    let currentIndex: Int
    let segments: [Segment]
    var segmentPadding: CGFloat = 14
    let activated: (Int) -> Void

    var body: some View {
        SettingRow(
            text: text,
            note: note,
            symbol: symbol,
            keywords: keywords,
            available: available,
            enabled: enabled,
            rowKey: rowKey,
            control: {
                SegmentedControl(
                    segments,
                    current: currentIndex,
                    segmentHeight: 32,
                    horizontalPadding: segmentPadding,
                    activated: activated
                )
                .disabled(!enabled)
            }
        )
    }
}
