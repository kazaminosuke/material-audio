// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// What goes under a line of lyrics: romaji reading and translation
/// (qml/player/LyricNotes.qml).
struct LyricNotes: View {
    @Environment(\.scheme) private var colors

    var romaji: String
    var translation: String
    var size: CGFloat
    var color: Color?
    var alignment: HorizontalAlignment

    init(
        romaji: String = "",
        translation: String = "",
        size: CGFloat = 14,
        color: Color? = nil,
        alignment: HorizontalAlignment = .leading
    ) {
        self.romaji = romaji
        self.translation = translation
        self.size = size
        self.color = color
        self.alignment = alignment
    }

    var any: Bool { !romaji.isEmpty || !translation.isEmpty }
    private var resolvedColor: Color { color ?? colors.onSurface }
    private var textAlignment: TextAlignment {
        switch alignment {
        case .trailing: return .trailing
        case .center: return .center
        default: return .leading
        }
    }

    var body: some View {
        if any {
            VStack(alignment: alignment, spacing: 2) {
                if !romaji.isEmpty {
                    StyledText(romaji, size: size, weight: .medium, color: resolvedColor, lines: nil)
                        .multilineTextAlignment(textAlignment)
                        .opacity(0.8)
                        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
                }
                if !translation.isEmpty {
                    StyledText(translation, size: size, weight: .medium, color: resolvedColor, lines: nil)
                        .multilineTextAlignment(textAlignment)
                        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
                }
            }
        }
    }
}
