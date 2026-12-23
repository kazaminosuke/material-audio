// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The lyrics of the playing song, to be written, edited and timed line by line
/// or all together as text (qml/player/LyricsEditorDialog.qml).
struct LyricsEditorDialog: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors

    var line: Int
    var onDismiss: (() -> Void)?

    @State private var asText = false
    @State private var textDraft = ""
    @State private var problem = ""
    @State private var selectedIndex = 0
    @State private var focusInsertedIndex: Int? = nil
    @State private var playhead: Double = 0
    @State private var dialogWidth: CGFloat = 760
    @State private var windowHeight: CGFloat = 800
    @State private var clockTask: Task<Void, Never>?

    init(line: Int = -1, onDismiss: (() -> Void)? = nil) {
        self.line = line
        self.onDismiss = onDismiss
    }

    private var narrow: Bool { dialogWidth < 560 }
    private var sungRow: Int {
        app.lyricsEditor.playing ? app.lyricsEditor.row(atMs: playhead) : -1
    }

    private func dismiss() {
        if let onDismiss {
            onDismiss()
        } else {
            ui.dialog = nil
        }
    }

    private func stamp(_ ms: Int) -> String {
        guard ms >= 0 else { return "–:––" }
        return Format.playbackTime(ms) + "." + "\(ms % 1000 / 100)"
    }

    private func showText(_ textMode: Bool) {
        guard asText != textMode else { return }
        if textMode {
            textDraft = app.lyricsEditor.text
        } else {
            app.lyricsEditor.setText(textDraft)
            selectedIndex = 0
        }
        asText = textMode
    }

    private func step(_ by: Int, proxy: ScrollViewProxy? = nil) {
        let count = app.lyricsEditor.count
        guard count > 0 else { return }
        selectedIndex = max(0, min(count - 1, selectedIndex + by))
        if let proxy {
            let lookAhead = min(count - 1, selectedIndex + 3)
            proxy.scrollTo(lookAhead, anchor: .bottom)
            proxy.scrollTo(selectedIndex, anchor: .center)
        }
    }

    private func mark(proxy: ScrollViewProxy? = nil) {
        guard app.lyricsEditor.playing, selectedIndex >= 0, selectedIndex < app.lyricsEditor.count else { return }
        app.lyricsEditor.mark(selectedIndex)
        step(1, proxy: proxy)
    }

    private func save() {
        if asText {
            app.lyricsEditor.setText(textDraft)
        }
        if app.lyricsEditor.save() {
            dismiss()
        } else {
            problem = tr("The lyrics could not be saved.")
        }
    }

    private var footerNote: String {
        if !problem.isEmpty { return problem }
        if asText { return tr("Lines that stay as they are keep their times.") }
        if !app.lyricsEditor.playing {
            return tr("Another song is playing. Times can be set again when this one does.")
        }
        if app.lyricsEditor.untimed > 0 && app.lyricsEditor.untimed < app.lyricsEditor.count {
            return tr(
                "%n lines have no time yet. Saved now, they would be spread between the others.",
                n: app.lyricsEditor.untimed
            )
        }
        return tr("Press Space as each line begins. ← → moves its time, Enter plays from it.")
    }

    private var canSave: Bool {
        asText
            ? !textDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            : app.lyricsEditor.changed && app.lyricsEditor.count > 0
    }

    var body: some View {
        StyledDialog(
            tr("Edit Lyrics"),
            symbol: "lyrics",
            width: 760,
            contentPadding: 20,
            onDismiss: dismiss
        ) {
            VStack(alignment: .leading, spacing: 12) {
                SegmentedControl(
                    [
                        Segment(text: tr("Line by Line")),
                        Segment(text: tr("As Text"))
                    ],
                    current: asText ? 1 : 0
                ) { index in
                    showText(index == 1)
                }

                ScrollViewReader { proxy in
                    VStack(alignment: .leading, spacing: 12) {
                        editorArea(proxy: proxy)

                        if !asText {
                            FlowLayout(spacing: 8) {
                                IconButton(
                                    "replay_5",
                                    label: tr("Back 5 seconds"),
                                    size: 40
                                ) {
                                    app.player.seekBy(ms: -5000)
                                }
                                .disabled(!app.lyricsEditor.playing)

                                IconButton(
                                    app.player.playing ? "pause" : "play_arrow",
                                    label: app.player.playing ? tr("Pause") : tr("Play"),
                                    variant: .tonal,
                                    size: 40,
                                    alwaysFilled: true
                                ) {
                                    app.player.togglePlayback()
                                }
                                .disabled(!app.lyricsEditor.playing)

                                StyledText(
                                    app.lyricsEditor.playing
                                        ? stamp(Int(max(0, playhead)))
                                        : stamp(-1),
                                    lines: 1,
                                    tabular: true
                                )
                                .frame(width: 72, height: 40, alignment: .center)

                                TextButton(
                                    tr("This Line Is Sung Now"),
                                    symbol: "touch_app"
                                ) {
                                    mark(proxy: proxy)
                                }
                                .disabled(!app.lyricsEditor.playing || app.lyricsEditor.count == 0)
                            }
                        }
                    }
                    .focusable(!asText)
                    .focusEffectDisabled()
                    .onKeyPress(.space, phases: [.down, .repeat]) { press in
                        guard !asText else { return .ignored }
                        if press.phase == .down {
                            if press.modifiers.contains(.control) {
                                app.player.togglePlayback()
                            } else {
                                mark(proxy: proxy)
                            }
                        }
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        guard !asText else { return .ignored }
                        step(-1, proxy: proxy)
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        guard !asText else { return .ignored }
                        step(1, proxy: proxy)
                        return .handled
                    }
                    .onKeyPress(.leftArrow) {
                        guard !asText else { return .ignored }
                        app.lyricsEditor.nudge(selectedIndex, by: -50)
                        return .handled
                    }
                    .onKeyPress(.rightArrow) {
                        guard !asText else { return .ignored }
                        app.lyricsEditor.nudge(selectedIndex, by: 50)
                        return .handled
                    }
                    .onKeyPress(.return) {
                        guard !asText else { return .ignored }
                        app.lyricsEditor.playFrom(selectedIndex)
                        return .handled
                    }
                }

                StyledText(
                    footerNote,
                    size: Appearance.fontSize.smaller,
                    color: problem.isEmpty ? colors.onSurfaceVariant : colors.error,
                    lines: nil
                )
            }
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { dialogWidth = geo.size.width + 40 }
                        .onChange(of: geo.size.width) { _, w in dialogWidth = w + 40 }
                }
            )
        } buttons: {
            TextButton(tr("Save")) {
                save()
            }
            .disabled(!canSave)

            TextButton(tr("Cancel"), variant: .text) {
                dismiss()
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { windowHeight = geo.size.height }
                    .onChange(of: geo.size.height) { _, height in windowHeight = height }
            }
        )
        .onAppear {
            problem = ""
            let row = app.lyricsEditor.begin(line: line)
            asText = app.lyricsEditor.count == 0
            textDraft = app.lyricsEditor.text
            selectedIndex = max(0, row)
            playhead = app.lyrics.playheadMs()
            clockTask?.cancel()
            clockTask = Task { @MainActor in
                while !Task.isCancelled {
                    if app.lyricsEditor.playing {
                        playhead = app.lyrics.playheadMs()
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
        .onChange(of: app.lyricsEditor.count) { _, count in
            if count == 0 {
                selectedIndex = 0
            } else if selectedIndex >= count {
                selectedIndex = count - 1
            }
        }
        .onDisappear {
            clockTask?.cancel()
            clockTask = nil
        }
    }

    private func editorArea(proxy: ScrollViewProxy) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: Appearance.rounding.large, style: .circular)
                .fill(colors.surfaceContainerLow)

            if !asText && app.lyricsEditor.count == 0 {
                EmptyState(
                    symbol: "lyrics",
                    title: tr("No Lyrics Yet"),
                    description: tr("Write or paste them as text first."),
                    actionText: tr("As Text")
                ) {
                    showText(true)
                }
            } else if !asText {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(app.lyricsEditor.rows.enumerated()), id: \.element.id) { index, row in
                            LyricsEditorRow(
                                index: index,
                                row: row,
                                narrow: narrow,
                                selected: index == selectedIndex,
                                sung: index == sungRow,
                                autoFocus: focusInsertedIndex == index,
                                stampText: stamp(row.timeMs),
                                onChosen: {
                                    focusInsertedIndex = nil
                                    selectedIndex = index
                                },
                                onDone: { focusInsertedIndex = nil },
                                onAddBelow: {
                                    let nextIndex = min(app.lyricsEditor.count - 1, index + 1)
                                    selectedIndex = nextIndex
                                    focusInsertedIndex = nextIndex
                                }
                            )
                            .id(index)
                        }
                    }
                    .padding(.trailing, 8)
                }
                .padding(6)
                .onAppear {
                    if selectedIndex >= 0 && selectedIndex < app.lyricsEditor.count {
                        proxy.scrollTo(selectedIndex, anchor: .center)
                    }
                }
            } else {
                ZStack(alignment: .topLeading) {
                    if textDraft.isEmpty {
                        StyledText(
                            tr("Write or paste the lyrics here, a line to each line. LRC with times works, too."),
                            size: Appearance.fontSize.normal,
                            color: colors.onSurfaceVariant,
                            lines: nil
                        )
                        .padding(16)
                        .allowsHitTesting(false)
                    }
                    TextEditor(text: $textDraft)
                        .scrollContentBackground(.hidden)
                        .styledFont(size: Appearance.fontSize.normal)
                        .foregroundStyle(colors.onSurface)
                        .tint(colors.primary)
                        // with the insets the editor has of its own, 16 all round
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                }
            }
        }
        .frame(height: max(160, windowHeight - (narrow ? 430 : 370)))
        .clipShape(RoundedRectangle(cornerRadius: Appearance.rounding.large, style: .circular))
    }
}
