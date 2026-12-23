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

    var glass: Bool
    var toolsShown: Bool

    @State private var autoDismissTask: Task<Void, Never>?

    init(glass: Bool = false, toolsShown: Bool = true) {
        self.glass = glass
        self.toolsShown = toolsShown
    }

    private var working: Bool { app.lyricsTools.job != .none }
    private var message: String {
        if !app.lyricsTools.error.isEmpty {
            return app.lyricsTools.error
        }
        switch app.lyricsTools.job {
        case .timing:
            return app.lyricsTools.progress < 0.15
                ? tr("Reading the song…")
                : tr("Timing the lyrics…")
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
            HStack(spacing: 4) {
                Spacer(minLength: 0)

                if (toolsShown || app.sound.karaoke) && !open && app.player.hasSong && app.lyrics.has {
                    IconButton(
                        "mic",
                        label: app.sound.karaoke ? tr("Turn Off Karaoke") : tr("Karaoke"),
                        variant: glass ? .standard : .tonal,
                        size: 40,
                        iconSize: 21,
                        toggled: app.sound.karaoke
                    ) {
                        app.sound.karaoke.toggle()
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }

                if toolsShown && !open && app.player.hasSong && !app.lyrics.loading {
                    IconButton(
                        "lyrics",
                        label: tr("Lyrics Tools"),
                        variant: glass ? .standard : .tonal,
                        size: 40,
                        iconSize: 21
                    ) {
                        ui.dialog = .lyricsTools
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .padding(10)

            // Status / preview dock pill
            if open {
                GeometryReader { geo in
                    let barWidth = min(max(0, geo.size.width - 20), 520)
                    let stacked = asking && barWidth < 440

                    ZStack(alignment: .leading) {
                        if working {
                            Rectangle()
                                .fill(colors.primary.opacity(0.18))
                                .frame(width: barWidth * CGFloat(min(1, max(0, app.lyricsTools.progress))))
                                .animation(still.performance ? nil : .easeOut(duration: 0.2), value: app.lyricsTools.progress)
                        }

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
                    }
                    .frame(width: barWidth)
                    .background(
                        glass
                            ? Color(red: 0.11, green: 0.11, blue: 0.12, opacity: 0.86)
                            : colors.surfaceContainerHighest
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 28))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 10)
                }
                .frame(minHeight: 76)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(still.performance ? nil : Motion.fast, value: open)
        .animation(still.performance ? nil : Motion.fast, value: toolsShown)
        .onChange(of: shouldAutoDismiss) { _, armed in
            autoDismissTask?.cancel()
            guard armed else { return }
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
