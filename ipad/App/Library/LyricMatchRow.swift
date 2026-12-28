// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The line of a song's lyrics that a search found, under the song's row:
/// pressed, the song plays from there (qml/library/LyricMatchRow.qml).
struct LyricMatchRow: View {
    let row: Int
    let line: LyricsSearch.Line

    init(row: Int, line: LyricsSearch.Line) {
        self.row = row
        self.line = line
    }

    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still
    @State private var hovered = false
    @State private var pressed = false

    var body: some View {
        Button {
            app.lyricsSearch.playLine(row)
        } label: {
            HStack(spacing: 8) {
                Symbol(
                    (hovered || pressed) && line.timed ? "play_arrow" : "lyrics",
                    size: 16,
                    fill: 1,
                    color: colors.primary
                )

                highlightedLine
                    .styledFont(size: Appearance.fontSize.smaller)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .frame(height: 32)
        }
        .buttonStyle(LyricMatchRowButtonStyle(hovered: hovered, pressed: $pressed, colors: colors, still: still))
        .onHover { hovered = $0 }
        .onDisappear { pressed = false }
        .help(line.timed ? tr("Play from this line") : "")
        .accessibilityLabel(tr("Play from this line"))
    }

    private var highlightedLine: Text {
        Text(line.before).foregroundStyle(colors.onSurfaceVariant)
            + Text(line.hit).bold().foregroundStyle(colors.primary)
            + Text(line.after).foregroundStyle(colors.onSurfaceVariant)
    }
}

private struct LyricMatchRowButtonStyle: ButtonStyle {
    let hovered: Bool
    @Binding var pressed: Bool
    let colors: MaterialScheme
    let still: Stillness

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color = configuration.isPressed
            ? colors.surfaceContainerHighest
            : hovered ? colors.surfaceContainerHigh : colors.surfaceContainer
        configuration.label
            .background(Capsule(style: .circular).fill(fill))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(still.performance ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(still.performance ? nil : .easeOut(duration: 0.12), value: hovered)
            .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, down in pressed = down }
    }
}
