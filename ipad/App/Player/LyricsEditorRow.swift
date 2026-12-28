// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One line of lyrics being edited: timestamp, editable words, and inline
/// nudge/play/insert/delete controls while selected
/// (qml/player/LyricsEditorRow.qml).
struct LyricsEditorRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    var index: Int
    var row: LyricsEditor.Row
    var narrow: Bool
    var selected: Bool
    var sung: Bool
    var autoFocus: Bool
    var stampText: String
    var onChosen: () -> Void
    var onDone: () -> Void
    var onAddBelow: () -> Void

    @State private var hovered = false
    @State private var pressed = false
    @State private var draft = ""
    @State private var originalBeforeEdit = ""
    @FocusState private var editingWords: Bool

    init(
        index: Int,
        row: LyricsEditor.Row,
        narrow: Bool = false,
        selected: Bool = false,
        sung: Bool = false,
        autoFocus: Bool = false,
        stampText: String,
        onChosen: @escaping () -> Void,
        onDone: @escaping () -> Void,
        onAddBelow: @escaping () -> Void
    ) {
        self.index = index
        self.row = row
        self.narrow = narrow
        self.selected = selected
        self.sung = sung
        self.autoFocus = autoFocus
        self.stampText = stampText
        self.onChosen = onChosen
        self.onDone = onDone
        self.onAddBelow = onAddBelow
    }

    private func commitWords() {
        let clamped = String(draft.prefix(500))
        if clamped != draft {
            draft = clamped
        }
        if clamped != row.words {
            app.lyricsEditor.setWords(index, clamped)
        }
    }

    private func revertWords() {
        draft = originalBeforeEdit
        if originalBeforeEdit != row.words {
            app.lyricsEditor.setWords(index, originalBeforeEdit)
        }
        editingWords = false
        onDone()
    }

    var body: some View {
        Group {
            if selected {
                rowContent
                    .onTapGesture {
                        editingWords = true
                    }
            } else {
                Button {
                    TouchTracker.shared.press(onChosen)
                } label: {
                    rowContent
                }
                .buttonStyle(PlainPressStyle(pressed: $pressed))
            }
        }
        .frame(minHeight: selected && narrow ? 92 : 44, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: Appearance.rounding.small, style: .circular)
                .fill(
                    selected ? colors.secondaryContainer
                        : (pressed ? colors.layer1Active : (hovered ? colors.layer1Hover : .clear))
                )
                .padding(.bottom, 2)
                .animation(still.performance ? nil : Motion.fast, value: selected)
                .animation(still.performance ? nil : Motion.fast, value: hovered)
                .animation(still.performance ? nil : Motion.fast, value: pressed)
        )
        .scaleEffect(!selected && pressed ? 0.985 : 1)
        .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: pressed)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onAppear {
            draft = row.words
            originalBeforeEdit = row.words
            if autoFocus && selected {
                Task { @MainActor in
                    await Task.yield()
                    editingWords = true
                }
            }
        }
        .onChange(of: autoFocus) { _, wantsFocus in
            if wantsFocus && selected {
                editingWords = true
            }
        }
        .onChange(of: row.words) { _, next in
            if !editingWords { draft = next }
        }
        .onChange(of: selected) { _, isSelected in
            if isSelected { pressed = false }
            if !isSelected && editingWords {
                commitWords()
                editingWords = false
            }
        }
        .onDisappear { pressed = false }
    }

    private var rowContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                // Active sung indicator bar
                RoundedRectangle(cornerRadius: 2, style: .circular)
                    .fill(colors.primary)
                    .frame(width: 4, height: 20)
                    .opacity(sung ? 1 : 0)
                    .padding(.leading, 4)
                    .offset(y: 1)

                StyledText(
                    stampText,
                    size: Appearance.fontSize.smallie,
                    color: row.early ? colors.error
                        : (selected ? colors.onSecondaryContainer : colors.onSurfaceVariant),
                    lines: 1,
                    tabular: true
                )
                .frame(width: 62, height: 42, alignment: .leading)
                .padding(.leading, 8)

                Group {
                    if selected {
                        TextField("", text: $draft)
                            .textFieldStyle(.plain)
                            .styledFont(size: Appearance.fontSize.normal)
                            .foregroundStyle(colors.onSecondaryContainer)
                            .tint(colors.primary)
                            .focused($editingWords)
                            .accessibilityLabel(tr("Lyrics"))
                            .onSubmit {
                                commitWords()
                                editingWords = false
                                onDone()
                            }
                            .onKeyPress(.escape) {
                                revertWords()
                                return .handled
                            }
                            .onChange(of: draft) { _, _ in
                                if editingWords {
                                    commitWords()
                                }
                            }
                            .onChange(of: editingWords) { _, focused in
                                if focused {
                                    originalBeforeEdit = row.words
                                } else {
                                    commitWords()
                                }
                            }
                    } else {
                        StyledText(
                            row.words,
                            size: Appearance.fontSize.normal,
                            color: colors.onSurface,
                            lines: 1
                        )
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                .padding(.leading, 8)
                .padding(.trailing, selected && !narrow ? 2 : 12)

                if selected && !narrow {
                    toolsRow
                        .padding(.trailing, 6)
                }
            }

            if selected && narrow {
                HStack {
                    Spacer(minLength: 0)
                    toolsRow
                }
                .padding(.trailing, 6)
                .padding(.bottom, 4)
            }
        }
        .contentShape(Rectangle())
    }

    private var toolsRow: some View {
        HStack(spacing: 0) {
            IconButton(
                "remove",
                label: tr("A moment earlier"),
                size: 36,
                iconSize: 18,
                autoRepeat: true
            ) {
                app.lyricsEditor.nudge(index, by: -50)
            }
            .disabled(row.timeMs < 0)

            IconButton(
                "add",
                label: tr("A moment later"),
                size: 36,
                iconSize: 18,
                autoRepeat: true
            ) {
                app.lyricsEditor.nudge(index, by: 50)
            }
            .disabled(row.timeMs < 0)

            IconButton(
                "play_arrow",
                label: tr("Play from this line"),
                size: 36,
                iconSize: 20
            ) {
                app.lyricsEditor.playFrom(index)
                onDone()
            }
            .disabled(row.timeMs < 0 || !app.lyricsEditor.playing)

            IconButton(
                "add_row_below",
                label: tr("Add a line below"),
                size: 36,
                iconSize: 18
            ) {
                app.lyricsEditor.insertAfter(index)
                onAddBelow()
            }

            IconButton(
                "delete",
                label: tr("Remove this line"),
                size: 36,
                iconSize: 18
            ) {
                app.lyricsEditor.remove(index)
            }
        }
    }
}
