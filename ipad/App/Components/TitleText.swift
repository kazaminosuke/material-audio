// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Rounded expressive heading (`qml/components/TitleText.qml`): Google Sans Flex
/// with `ROND: 100, wdth: 110, wght: 720`.
struct TitleText: View {
    enum Level {
        case title, headline, display

        var size: CGFloat {
            switch self {
            case .title: return Appearance.fontSize.title
            case .headline: return Appearance.fontSize.headline
            case .display: return Appearance.fontSize.display
            }
        }
    }

    let text: String
    let size: CGFloat
    let color: Color?
    let lines: Int?

    init(_ text: String, size: CGFloat = Appearance.fontSize.title, color: Color? = nil, lines: Int? = 1) {
        self.text = text
        self.size = size
        self.color = color
        self.lines = lines
    }

    init(_ text: String, level: Level, color: Color? = nil, lines: Int? = 1) {
        self.init(text, size: level.size, color: color, lines: lines)
    }

    var body: some View {
        StyledText(text, size: size, weight: .bold, color: color, lines: lines, rounded: true)
            .tracking(size >= Appearance.fontSize.display ? -0.4 : 0)
    }
}
