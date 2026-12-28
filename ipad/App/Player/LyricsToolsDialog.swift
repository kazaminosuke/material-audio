// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

/// Everything about the playing song's lyrics in one place: readings,
/// per-song delay, on-device vs PC SA01 AI timing, kanji spelling
/// corrections, and lyrics sources (qml/player/LyricsToolsDialog.qml).
struct LyricsToolsDialog: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors

    var onDismiss: (() -> Void)?

    @State private var pickingFile = false
    @State private var windowHeight: CGFloat = 800
    @State private var toolsHeight: CGFloat = 520

    init(onDismiss: (() -> Void)? = nil) {
        self.onDismiss = onDismiss
    }

    private func dismiss() {
        if let onDismiss {
            onDismiss()
        } else {
            ui.dialog = nil
        }
    }

    private func needsModel(_ model: TimingModel) -> String {
        tr("Needs a model, %1 (%2).", model.name, Format.fileSize(model.size))
    }

    private var readingIndex: Int {
        switch app.lyricsTools.reading {
        case .off: return 0
        case .furigana: return 1
        case .romaji: return 2
        }
    }

    private func setReading(index: Int) {
        switch index {
        case 1: app.lyricsTools.reading = .furigana
        case 2: app.lyricsTools.reading = .romaji
        default: app.lyricsTools.reading = .off
        }
    }

    private var delayText: String {
        let ms = app.lyrics.delayMs
        let sign = ms > 0 ? "+" : (ms < 0 ? "−" : "")
        return sign + String(format: "%.1f", Double(abs(ms)) / 1000.0) + tr(" s")
    }

    private var timingTargetName: String {
        switch app.lyricsTools.place {
        case .pc:
            return app.pc.name.isEmpty ? tr("Paired PC") : app.pc.name
        case .device:
            return app.lyricsTools.deviceModelName
        case .automatic, .none:
            return app.timingModel.name
        }
    }

    private var timingHelpNote: String {
        guard app.lyricsTools.canTime else { return "" }
        if app.lyricsTools.place == nil {
            if !app.lyricsTools.placeProblem.isEmpty {
                return app.lyricsTools.placeProblem
            }
            if app.timingModel.state != .ready {
                return needsModel(app.timingModel)
            }
        }
        let help = app.lyrics.synchronized
            ? tr("Listens to the song, and moves lines that come early or late. What it cannot make out stays as it is.")
            : tr("Listens to the song, and sets each word to where it is sung.")
        return tr("Model for this song: %1", timingTargetName) + "\n" + help
    }

    private var canRunTimingNow: Bool {
        app.lyricsTools.canTime && app.lyricsTools.place != nil
    }

    private var needsOnDeviceDownload: Bool {
        app.lyricsTools.canTime
            && app.lyricsTools.place == nil
            && app.settings.lyricsTimingPlace != .pc
            && app.timingModel.state != .ready
    }

    private func diffAttributed(_ text: String, comparedTo other: String, accent: Color, base: Color) -> AttributedString {
        var result = AttributedString()
        let chars = Array(text)
        let otherChars = Array(other)
        for index in chars.indices {
            var part = AttributedString(String(chars[index]))
            let differs = index >= otherChars.count || chars[index] != otherChars[index]
            if differs {
                part.foregroundColor = accent
                part.inlinePresentationIntent = .stronglyEmphasized
            } else {
                part.foregroundColor = base
            }
            result.append(part)
        }
        return result
    }

    var body: some View {
        StyledDialog(
            tr("Lyrics Tools"),
            symbol: "lyrics",
            width: 560,
            contentPadding: 20,
            onDismiss: dismiss
        ) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    // Display
                    ContentSection(
                        tr("Display"),
                        symbol: "translate",
                        available: app.lyricsTools.hasLyrics
                    ) {
                        ConfigSwitch(
                            text: tr("Show a translation"),
                            note: app.lyricsTools.alreadyTranslated
                                ? tr("These lyrics are in that language already.")
                                : tr("Translates lyrics online when shown."),
                            checked: app.lyricsTools.showsTranslation
                        ) { checked in
                            app.lyricsTools.showsTranslation = checked
                        }

                        TranslationLanguageRow(
                            available: app.lyricsTools.showsTranslation
                        )

                        ConfigSelection(
                            text: tr("Readings"),
                            available: app.lyricsTools.available && app.lyricsTools.japanese,
                            currentIndex: readingIndex,
                            segments: [
                                Segment(text: tr("Off")),
                                Segment(text: tr("Furigana")),
                                Segment(text: tr("Romaji"))
                            ]
                        ) { index in
                            setReading(index: index)
                        }
                    }

                    // Timing
                    ContentSection(
                        tr("Timing"),
                        symbol: "timer",
                        available: app.lyricsTools.hasLyrics
                    ) {
                        SettingRow(
                            text: tr("Timing of this song"),
                            available: app.lyrics.synchronized || app.lyrics.delayMs != 0,
                            control: {
                                HStack(spacing: 8) {
                                    if app.lyrics.synchronized {
                                        IconButton(
                                            "remove",
                                            label: tr("Show lyrics earlier"),
                                            size: 36,
                                            iconSize: 20,
                                            autoRepeat: true
                                        ) {
                                            app.lyrics.delayMs -= 100
                                        }
                                    }
                                    StyledText(delayText, lines: 1, tabular: true)
                                        .frame(width: 56, alignment: .center)
                                    if app.lyrics.synchronized {
                                        IconButton(
                                            "add",
                                            label: tr("Show lyrics later"),
                                            size: 36,
                                            iconSize: 20,
                                            autoRepeat: true
                                        ) {
                                            app.lyrics.delayMs += 100
                                        }
                                    }
                                    if app.lyrics.delayMs != 0 {
                                        IconButton(
                                            "restart_alt",
                                            label: tr("Reset"),
                                            size: 36,
                                            iconSize: 20
                                        ) {
                                            app.lyrics.delayMs = 0
                                        }
                                    }
                                }
                            }
                        )

                        SettingRow(
                            text: tr("No model could be selected for this song"),
                            note: app.lyricsTools.placeProblem.isEmpty
                                ? tr("Download %1 or pair a PC in AI Settings.", app.timingModel.name)
                                : app.lyricsTools.placeProblem,
                            available: app.lyricsTools.timingAbstained,
                            interactive: true,
                            action: {
                                dismiss()
                                ui.openSettings("ai")
                            }
                        )

                        SettingRow(
                            text: app.lyrics.synchronized
                                ? tr("Correct the timing by AI")
                                : tr("Time the lyrics by AI"),
                            note: timingHelpNote,
                            available: app.lyricsTools.canTime,
                            control: {
                                if needsOnDeviceDownload {
                                    ModelAction(model: app.timingModel)
                                } else if canRunTimingNow {
                                    TextButton(tr("Start"), variant: .tonal) {
                                        app.lyricsTools.timeLyrics()
                                        dismiss()
                                        ui.openImmersive("lyrics", settings: app.settings)
                                    }
                                    .disabled(app.lyricsTools.job == .timing)
                                } else {
                                    TextButton(tr("AI Settings"), variant: .tonal) {
                                        dismiss()
                                        ui.openSettings("ai")
                                    }
                                }
                            }
                        )

                        SettingRow(
                            text: tr("Time from scratch by AI"),
                            note: tr("For lyrics timed to another version of the song. Their own times are not used."),
                            available: app.lyricsTools.canTimeAnew && app.lyrics.synchronized,
                            control: {
                                TextButton(tr("Start"), variant: .tonal) {
                                    app.lyricsTools.timeAnew()
                                    dismiss()
                                    ui.openImmersive("lyrics", settings: app.settings)
                                }
                                .disabled(app.lyricsTools.job == .timing)
                            }
                        )

                        SettingRow(
                            text: tr("Undo the last change"),
                            symbol: "undo",
                            available: app.lyricsTools.canUndo,
                            interactive: true,
                            action: {
                                app.lyricsTools.undo()
                            }
                        )
                    }

                    // Spelling
                    ContentSection(
                        tr("Spelling"),
                        symbol: "spellcheck",
                        available: !app.lyricsTools.corrections.isEmpty && !app.lyricsTools.previewing
                    ) {
                        SettingRow(
                            text: tr("Chinese forms of kanji in %n lines", n: app.lyricsTools.correctionCount),
                            control: {
                                TextButton(tr("Correct"), variant: .tonal) {
                                    app.lyricsTools.applyCorrections()
                                }
                            },
                            content: {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(Array(app.lyricsTools.corrections.prefix(5))) { change in
                                        VStack(alignment: .leading, spacing: 0) {
                                            Text(diffAttributed(
                                                change.before,
                                                comparedTo: change.after,
                                                accent: colors.error,
                                                base: colors.onSurfaceVariant
                                            ))
                                            .styledFont(size: Appearance.fontSize.smallie)
                                            Text(diffAttributed(
                                                change.after,
                                                comparedTo: change.before,
                                                accent: colors.primary,
                                                base: colors.onSurface
                                            ))
                                            .styledFont(size: Appearance.fontSize.smallie)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                        )
                    }

                    // Source
                    ContentSection(
                        tr("Source"),
                        symbol: "lyrics",
                        available: app.lyrics.canAttach || app.lyrics.hasLocal
                    ) {
                        SettingRow(
                            text: tr("Look for other lyrics…"),
                            note: tr("See what each source has, and choose."),
                            symbol: "manage_search",
                            available: app.lyrics.canAttach,
                            interactive: true,
                            action: {
                                dismiss()
                                ui.dialog = .lyricsFinder
                            }
                        )

                        SettingRow(
                            text: app.lyrics.has ? tr("Edit the lyrics…") : tr("Write the lyrics…"),
                            note: tr("Change the words, and set when each line is sung."),
                            symbol: "edit",
                            available: app.lyrics.canAttach,
                            interactive: true,
                            action: {
                                dismiss()
                                ui.dialog = .lyricsEditor(line: -1)
                            }
                        )

                        SettingRow(
                            text: tr("Use a lyrics file for this song…"),
                            note: tr("LRC or TTML"),
                            symbol: "upload_file",
                            available: app.lyrics.canAttach,
                            interactive: true,
                            action: {
                                pickingFile = true
                            }
                        )

                        SettingRow(
                            text: tr("Stop using the lyrics kept for this song"),
                            note: tr("Looks for them again. A file, a choice, timing and spelling saved for this song go."),
                            symbol: "link_off",
                            available: app.lyrics.hasLocal,
                            interactive: true,
                            action: {
                                app.lyrics.detachLocal()
                            }
                        )
                    }
                }
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { toolsHeight = geo.size.height }
                            .onChange(of: geo.size.height) { _, height in toolsHeight = height }
                    }
                )
            }
            .frame(height: min(toolsHeight, max(120, windowHeight - 220)))
        } buttons: {
            TextButton(tr("Done")) {
                dismiss()
            }

            if app.lyricsTools.available {
                TextButton(tr("AI Settings"), variant: .text) {
                    dismiss()
                    ui.openSettings("ai")
                }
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
            app.lyricsTools.checkSpelling()
        }
        .fileImporter(
            isPresented: $pickingFile,
            allowedContentTypes: [.plainText, .xml, .data],
            allowsMultipleSelection: false
        ) { result in
            guard case let .success(urls) = result, let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            _ = app.lyrics.attach(file: url)
        }
    }
}
