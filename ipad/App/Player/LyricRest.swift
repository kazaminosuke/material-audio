// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The instrumental rest glyph shared by the side panel and immersive lyrics
/// (qml/player/LyricRest.qml).
struct LyricRest: View {
    var fontSize: CGFloat = 22
    var color: Color = .primary

    var body: some View {
        StyledText("♪", size: fontSize, weight: .bold, color: color, lines: 1)
            .accessibilityLabel(tr("Instrumental"))
    }
}
