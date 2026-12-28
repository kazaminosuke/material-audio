// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// At the foot of the lyrics: quick karaoke & Lyrics Tools triggers, and while
/// tools work or have an outcome/preview, the progress & Keep/Discard/Undo dock
/// (qml/player/LyricsDock.qml).
struct LyricsDock: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    var toolsShown: Bool

    @State private var autoDismissTask: Task<Void, Never>?
    @State private var containerWidth: CGFloat = 540

    init(toolsShown: Bool = true) {
        self.toolsShown = toolsShown
    }

    private var working: Bool { app.lyricsTools.job != .none }
    private var message: String {
        if !app.lyricsTools.error.isEmpty {
            return app.lyricsTools.error
        }
        switch app.lyricsTools.job {
        case .timing:
            if app.lyricsTools.awaitingApproval { return tr("Allow this on your PC…") }
            return app.lyricsTools.progress < 0.15
                ? tr("Reading the song…")
                : tr("Timing the lyrics…")
        case .translating:
            return tr("Translating…")
        case .none:
            break
        }
        if app.lyricsTools.manualPreview {
            return app.lyricsTools.outcome.isEmpty
                ? tr("This is the new timing. Keep it?")
                : app.lyricsTools.outcome
        }
        return app.lyricsTools.outcome
    }

    private var open: Bool { !message.isEmpty }
    private var asking: Bool {
        app.lyricsTools.manualPreview && !working && app.lyricsTools.error.isEmpty
    }
    private var shouldAutoDismiss: Bool {
        !app.lyricsTools.outcome.isEmpty && !app.lyricsTools.manualPreview && !working
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // Action buttons at bottom-right when the status bar is closed
            HStack(spacing: 8) {
                Spacer(minLength: 0)

                if (toolsShown || app.sound.karaoke) && !open && app.player.hasSong && app.lyrics.has {
                    let karaokeOn = app.sound.karaoke
                    IconButton(
                        "mic",
                        label: karaokeOn ? tr("Turn Off Karaoke") : tr("Karaoke"),
                        variant: .tonal,
                        size: 40,
                        iconSize: 21,
                        toggled: karaokeOn,
                        color: karaokeOn ? .white : Color.white.opacity(0.84),
                        background: Color.white.opacity(karaokeOn ? 0.22 : 0.10),
                        border: Color.white.opacity(karaokeOn ? 0.34 : 0.14),
                        hoverBackground: Color.white.opacity(karaokeOn ? 0.30 : 0.18),
                        rippleColor: Color.white.opacity(0.26)
                    ) {
                        app.sound.karaoke.toggle()
                    }
                    .transition(.pageReveal(still))
                }

                if toolsShown && !open && app.player.hasSong && !app.lyrics.loading {
                    IconButton(
                        "lyrics",
                        label: tr("Lyrics Tools"),
                        variant: .tonal,
                        size: 40,
                        iconSize: 21,
                        color: Color.white.opacity(0.84),
                        background: Color.white.opacity(0.10),
                        border: Color.white.opacity(0.14),
                        hoverBackground: Color.white.opacity(0.18),
                        rippleColor: Color.white.opacity(0.24)
                    ) {
                        ui.dialog = .lyricsTools
                    }
                    .transition(.pageReveal(still))
                }
            }
            .padding(10)

            // Status / preview dock pill
            if open {
                let barWidth = min(max(0, containerWidth - 20), 520)
                let stacked = asking && barWidth < 440

                Group {
                    if stacked {
                        VStack(alignment: .leading, spacing: 2) {
                            messageLabel(minHeight: 28)
                                .padding(.top, 4)
                            HStack(spacing: 4) {
                                Spacer(minLength: 0)
                                dockButtons
                            }
                        }
                    } else {
                        HStack(spacing: 4) {
                            messageLabel(minHeight: 40)
                            dockButtons
                        }
                    }
                }
                .padding(.leading, 18)
                .padding(.trailing, 8)
                .padding(.vertical, 8)
                .frame(width: barWidth)
                .background(alignment: .leading) {
                    if working {
                        Rectangle()
                            .fill(colors.primary.opacity(0.18))
                            .frame(width: barWidth * CGFloat(min(1, max(0, app.lyricsTools.progress))))
                            .animation(still.performance ? nil : .easeOut(duration: 0.2), value: app.lyricsTools.progress)
                    }
                }
                .background(Color(red: 0.11, green: 0.11, blue: 0.12, opacity: 0.86))
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .circular))
                .padding(.bottom, 10)
                .transition(.pageReveal(still))
            }
        }
        .offeredWidth { containerWidth = $0 }
        .animation(still.performance ? nil : Motion.fast, value: open)
        .animation(still.performance ? nil : Motion.fast, value: toolsShown)
        .onChange(of: "\(shouldAutoDismiss):\(app.lyricsTools.outcome)", initial: true) { _, _ in
            autoDismissTask?.cancel()
            guard shouldAutoDismiss else { return }
            autoDismissTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(8000))
                if !Task.isCancelled && shouldAutoDismiss {
                    app.lyricsTools.dismiss()
                }
            }
        }
        .onDisappear { autoDismissTask?.cancel() }
    }

    private func messageLabel(minHeight: CGFloat) -> some View {
        StyledText(
            message,
            size: Appearance.fontSize.smallie,
            color: app.lyricsTools.error.isEmpty ? colors.onSurface : colors.error,
            lines: nil
        )
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
    }

    @ViewBuilder
    private var dockButtons: some View {
        if asking {
            TextButton(tr("Discard"), variant: .text) {
                app.lyricsTools.discard()
            }
            TextButton(tr("Keep"), variant: .filled) {
                app.lyricsTools.keep()
            }
        }
        if app.lyricsTools.canUndo && !working && app.lyricsTools.error.isEmpty {
            TextButton(tr("Undo"), variant: .text) {
                app.lyricsTools.undo()
            }
        }
        if !asking {
            IconButton(
                "close",
                label: working ? tr("Cancel") : tr("Close"),
                size: 36,
                iconSize: 20
            ) {
                if working {
                    app.lyricsTools.cancel()
                } else {
                    app.lyricsTools.dismiss()
                }
            }
        }
    }
}
