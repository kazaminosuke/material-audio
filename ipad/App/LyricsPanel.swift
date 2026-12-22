// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct LyricsPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    @Environment(\.calm) private var calm
    @State private var following = true
    @State private var editing = false
    /// the line being sung, kept by `LineFollower`
    @State private var sungLine: Int?

    var body: some View {
        VStack(spacing: 8) {
            if model.lyricsLoading {
                ProgressView().frame(maxHeight: .infinity)
            } else if let resolved = model.lyrics {
                lines(resolved.lyrics)
            } else {
                VStack {
                    Notice(symbol: "text.quote", title: "No lyrics for this song")
                    Chip(title: "Add lyrics", symbol: "plus") { editing = true }
                }
                .frame(maxHeight: .infinity)
            }
            controls
        }
        .sheet(isPresented: $editing) { LyricsEditor() }
        .onChange(of: model.player.current?.id) { following = true }
    }

    private func lines(_ lyrics: Lyrics) -> some View {
        let mode = model.settings.lyricsMode
        let timed = lyrics.timing != .none && mode != .plain
        let current = timed ? sungLine : nil
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                        let active = index == current
                        LyricRow(line: line, active: active, past: timed && index < (current ?? -1), timed: timed,
                                 words: active && mode == .words && lyrics.timing == .word
                                     ? (lyrics: lyrics, index: index) : nil) {
                            guard timed else { return }
                            model.seek(toLine: index)
                            following = true
                        }
                        .id(index)
                    }
                }
                .padding(.vertical, 40)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background { if timed { LineFollower(lyrics: lyrics, line: $sungLine) } }
            .simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { _ in following = false })
            .onChange(of: current) { _, line in
                if following, let line {
                    withAnimation(Motion.slowSpatial.animation(calm)) { proxy.scrollTo(line, anchor: .center) }
                }
            }
            .onChange(of: following) { _, now in
                if now, let current { proxy.scrollTo(current, anchor: .center) }
            }
            .onAppear {
                if let current { proxy.scrollTo(current, anchor: .center) }
            }
            .overlay(alignment: .bottom) {
                if !following && timed {
                    Chip(title: "Follow the song", symbol: "arrow.down.to.line") { following = true }
                        .padding(8)
                }
            }
        }
    }

    private var controls: some View {
        @Bindable var model = model
        return VStack(spacing: 6) {
            alignStatus
            HStack {
                if model.lyrics?.lyrics.timing != Lyrics.Timing.none && model.lyrics != nil {
                    IconButton(symbol: "minus", label: "Show lyrics earlier") { model.adjustOffset(by: -100) }
                    Button {
                        model.setOffset(0)
                    } label: {
                        Text("\(model.lyricsOffsetMs) ms").font(.caption.monospacedDigit()).frame(minWidth: 64)
                    }
                    .accessibilityHint(Text("Resets the lyrics delay"))
                    IconButton(symbol: "plus", label: "Show lyrics later") { model.adjustOffset(by: 100) }
                }
                Spacer()
                Menu {
                    Picker("Display", selection: $model.settings.lyricsMode) {
                        Text("Word by word").tag(AppSettings.LyricsMode.words)
                        Text("Line by line").tag(AppSettings.LyricsMode.lines)
                        Text("Text only").tag(AppSettings.LyricsMode.plain)
                    }
                    Button { editing = true } label: { Label("Edit lyrics", systemImage: "pencil") }
                    if model.lyrics?.source != nil {
                        Button { model.requestPCTiming() } label: {
                            Label("Time on the PC", systemImage: "desktopcomputer")
                        }
                    }
                    if model.hasPCTiming {
                        if model.lyrics?.origin == .pc {
                            Button { model.setUsesPCTiming(false) } label: {
                                Label("Use the original timing", systemImage: "arrow.uturn.backward")
                            }
                        } else {
                            Button { model.setUsesPCTiming(true) } label: {
                                Label("Use the PC's timing", systemImage: "desktopcomputer")
                            }
                        }
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Lyrics options"))
            }
        }
    }

    @ViewBuilder private var alignStatus: some View {
        let here = model.alignTrackID == model.player.current?.id
        HStack(spacing: 8) {
            if here {
                switch model.alignState {
                case .idle: EmptyView()
                case .preparing:
                    ProgressView()
                    Text("Preparing the audio…")
                    cancel
                case .sending:
                    ProgressView()
                    Text("Sending to the PC…")
                    cancel
                case let .working(value):
                    ProgressView(value: value).frame(width: 80)
                    Text("The PC is timing the lyrics…")
                    cancel
                case .applied:
                    Label("Timed by the PC", systemImage: "checkmark.circle")
                case let .failed(error):
                    Label(explanation(error), systemImage: "exclamationmark.circle")
                        .foregroundStyle(Color(palette.error))
                    if error != .notPaired { Button("Try again") { model.requestPCTiming() } }
                }
            } else if model.lyrics?.origin == .pc {
                Label("Timed by the PC", systemImage: "desktopcomputer")
            }
        }
        .font(.footnote)
    }

    private var cancel: some View { Button("Cancel") { model.cancelAlignment() } }

    private func explanation(_ error: AlignError) -> LocalizedStringKey {
        switch error {
        case .notPaired: return "Save the PC's pairing first, under PC speaker."
        case .unreachable: return "Cannot reach the PC. Start lyric timing on it."
        case .authentication: return "The PC did not accept the pairing. Pair again."
        case .disconnected, .invalidReply: return "The connection to the PC broke."
        case .timedOut: return "The PC took too long."
        case let .refused(reason):
            switch reason {
            case "busy": return "The PC is busy. Try again later."
            case "model": return "No timing model is ready on the PC."
            case "weak", "disagree": return "The PC could not time these words reliably."
            case "unchanged": return "The timing was right already."
            case "unsupported": return "These lyrics cannot be timed."
            case "audioFailed": return "The song's audio could not be read."
            default: return "The PC could not time these lyrics."
            }
        }
    }
}

/// Turns the position, which moves many times a second, into the line being
/// sung, which seldom does, so that the list is not made anew each time.
private struct LineFollower: View {
    let lyrics: Lyrics
    @Binding var line: Int?
    @Environment(AppModel.self) private var model

    var body: some View {
        let now = lyrics.lineIndex(at: model.lyricsPositionMs)
        Color.clear.onChange(of: now, initial: true) { line = now }
    }
}

/// The words of the line being sung, coloured as far as the song has come.
private struct SungText: View {
    let lyrics: Lyrics
    let index: Int
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette

    var body: some View {
        Text(highlighted(Int(lyrics.sungLength(line: index, at: model.lyricsPositionMs).rounded())))
    }

    private func highlighted(_ count: Int) -> AttributedString {
        let text = lyrics.lines[index].text
        var end = String.Index(utf16Offset: max(0, min(count, text.utf16.count)), in: text)
        // never split a character in two
        if end < text.endIndex { end = text.rangeOfComposedCharacterSequence(at: end).lowerBound }
        var done = AttributedString(String(text[..<end]))
        done.foregroundColor = Color(palette.primary)
        var rest = AttributedString(String(text[end...]))
        rest.foregroundColor = Color(palette.onSurfaceVariant).opacity(0.6)
        return done + rest
    }
}

private struct LyricRow: View {
    let line: LyricLine
    let active: Bool
    let past: Bool
    let timed: Bool
    /// where the line is, when it is the one being sung and its words are timed
    let words: (lyrics: Lyrics, index: Int)?
    var tap: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.calm) private var calm

    var body: some View {
        Button(action: tap) {
            Group {
                if line.rest {
                    Image(systemName: "music.note").accessibilityLabel(Text("Instrumental"))
                } else if let words {
                    SungText(lyrics: words.lyrics, index: words.index)
                } else {
                    Text(verbatim: line.text)
                }
            }
            .font(.title2.weight(active ? .bold : .semibold))
            .multilineTextAlignment(.leading)
            .foregroundStyle(Color(active ? palette.primary : (timed ? palette.onSurfaceVariant : palette.onSurface)))
            .opacity(!timed || active ? 1 : (past ? 0.5 : 0.75))
            .scaleEffect(active && !calm ? 1.03 : 1, anchor: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(Motion.defaultEffects.animation(calm), value: active)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct LyricsEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var text = ""
    @State private var track: Track?
    @State private var refused = false
    @State private var importing = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading) {
                Text("Plain text, LRC, Enhanced LRC or TTML. An empty text restores the original.")
                    .font(.footnote).foregroundStyle(Color(palette.onSurfaceVariant))
                TextEditor(text: $text).font(.body.monospaced()).autocorrectionDisabled()
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(palette.outlineVariant)))
                if refused { Text("There is nothing to sing in this text.").foregroundStyle(Color(palette.error)) }
                Chip(title: "Import a lyrics file", symbol: "doc") { importing = true }
            }
            .padding()
            .navigationTitle("Edit lyrics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let track else { return }
                        Task {
                            if await model.setLyricsText(text, for: track) { dismiss() } else { refused = true }
                        }
                    }
                }
            }
        }
        // The song being edited stays the one it was opened for.
        .task {
            guard let current = model.player.current else { return }
            track = current
            text = await model.userLyricsText(for: current)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .data]) { result in
            guard case let .success(url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 256 * 1024,
               let data = try? Data(contentsOf: url), let read = String(data: data, encoding: .utf8) {
                text = read.replacingOccurrences(of: "\u{feff}", with: "")
                refused = false
            } else {
                refused = true
            }
        }
    }
}
