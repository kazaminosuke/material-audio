// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// Microphone song recognition modal (`qml/views/SongRecognitionDialog.qml`):
/// pauses active playback, animates a live RMS-reactive halo (static under
/// reduced motion / performance mode), shows the matched track card, and hands
/// off to YouTube Music search.
struct SongRecognitionSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(MicrophoneRecognizer.self) private var recognizer
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still
    @Environment(\.openURL) private var openURL

    private var stillUi: Bool { still.reduceMotion || still.performance }

    private var matchedResult: CoreBridge.RecognitionResult? {
        if case let .matched(result) = recognizer.state { return result }
        return nil
    }

    private var isFailure: Bool {
        switch recognizer.state {
        case .noMatch, .permissionDenied, .error: return true
        default: return false
        }
    }

    var body: some View {
        StyledDialog(
            tr("Recognize Song"),
            symbol: "mic",
            iconShape: "sunny",
            width: 440,
            onDismiss: {
                recognizer.cancel()
                ui.dismissDialog()
            }
        ) {
            switch recognizer.state {
            case .idle, .listening, .matching:
                listeningBody
            case let .matched(result):
                matchedBody(result)
            case .noMatch:
                failureBody(
                    symbol: "music_note",
                    isError: false,
                    title: tr("No match found"),
                    detail: tr("Move closer to the audio source and try again.")
                )
            case .permissionDenied:
                failureBody(
                    symbol: "mic_off",
                    isError: true,
                    title: tr("Microphone permission denied"),
                    detail: tr("Allow microphone access in your system settings to recognize songs.")
                )
            case let .error(message):
                failureBody(
                    symbol: "error",
                    isError: true,
                    title: tr("Recognition failed"),
                    detail: message
                )
            }
        } buttons: {
            if let result = matchedResult {
                TextButton(
                    tr("Search on YouTube Music"),
                    variant: .filled,
                    symbol: "search"
                ) {
                    openInSearch(result)
                }
            }

            if recognizer.state == .permissionDenied {
                TextButton(
                    tr("Open Settings"),
                    variant: .filled,
                    symbol: "settings"
                ) {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                }
            }

            if matchedResult != nil || isFailure {
                TextButton(
                    tr("Try Again"),
                    variant: (matchedResult != nil || recognizer.state == .permissionDenied) ? .tonal : .filled,
                    symbol: "refresh"
                ) {
                    recognizer.start()
                }
            }

            TextButton(
                recognizer.state.isActive ? tr("Cancel") : tr("Close"),
                variant: .text
            ) {
                recognizer.cancel()
                ui.dismissDialog()
            }
        }
        .onAppear {
            recognizer.start()
        }
        .onDisappear {
            recognizer.cancel()
        }
    }

    private var listeningBody: some View {
        let isMatching = recognizer.state == .matching
        let level = recognizer.level
        let progress = min(1.0, max(0.0, recognizer.elapsedSeconds / MicrophoneRecognizer.maxDurationSeconds))

        return VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(colors.primary)
                    .frame(width: 84, height: 84)
                    .scaleEffect(stillUi ? 1.18 : 1.0 + level * 0.55)
                    .opacity(stillUi ? 0.14 : 0.12 + level * 0.24)
                    .animation(stillUi ? nil : .easeOut(duration: 0.11), value: level)

                Circle()
                    .fill(colors.primaryContainer)
                    .frame(width: 80, height: 80)
                    .scaleEffect(stillUi ? 1.08 : 1.0 + level * 0.28)
                    .opacity(stillUi ? 0.24 : 0.24 + level * 0.30)
                    .animation(stillUi ? nil : .easeOut(duration: 0.09), value: level)

                ShapeIcon(
                    isMatching ? "graphic_eq" : "mic",
                    shape: "sunny",
                    size: 76,
                    iconSize: 34,
                    color: colors.primaryContainer,
                    iconColor: colors.onPrimaryContainer
                )
            }
            .frame(width: 136, height: 136)

            TitleText(
                isMatching ? tr("Matching…") : tr("Listening…"),
                size: Appearance.fontSize.large,
                color: colors.onSurface,
                lines: 1
            )
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)

            StyledText(
                tr("Hold your device near the music playing nearby."),
                color: colors.onSurfaceVariant,
                lines: nil
            )
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule(style: .circular)
                        .fill(colors.surfaceContainerHighest)
                    Capsule(style: .circular)
                        .fill(colors.primary)
                        .frame(width: geo.size.width * progress)
                        .animation(stillUi ? nil : .easeOut(duration: 0.12), value: progress)
                }
            }
            .frame(height: 6)
        }
        .frame(maxWidth: .infinity)
    }

    private func matchedBody(_ result: CoreBridge.RecognitionResult) -> some View {
        HStack(spacing: 14) {
            ArtworkImage(
                result.coverUrl.isEmpty ? nil : result.coverUrl,
                radius: Appearance.sizes.artworkRadius,
                placeholder: "music_note",
                squiggle: false
            )
            .frame(width: 72, height: 72)

            VStack(alignment: .leading, spacing: 4) {
                TitleText(
                    result.title,
                    size: Appearance.fontSize.large,
                    color: colors.onSurface,
                    lines: 2
                )
                if !result.artist.isEmpty {
                    StyledText(
                        result.artist,
                        color: colors.onSurfaceVariant,
                        lines: 2
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .circular)
                .fill(colors.surfaceContainerHighest)
        )
    }

    private func failureBody(symbol: String, isError: Bool, title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            ShapeIcon(
                symbol,
                shape: "puffy",
                size: 64,
                iconSize: 30,
                color: isError ? colors.errorContainer : colors.secondaryContainer,
                iconColor: isError ? colors.onErrorContainer : colors.onSecondaryContainer
            )

            TitleText(
                title,
                size: Appearance.fontSize.large,
                color: colors.onSurface,
                lines: 2
            )
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)

            if !detail.isEmpty {
                StyledText(
                    detail,
                    color: colors.onSurfaceVariant,
                    lines: nil
                )
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func openInSearch(_ result: CoreBridge.RecognitionResult) {
        let query = result.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = [result.title, result.artist]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let term = query.isEmpty ? fallback : query
        guard !term.isEmpty else {
            ui.dialog = nil
            return
        }
        app.search.query = term
        app.search.commit()
        ui.immersiveOpen = false
        ui.show(.search)
        ui.dialog = nil
    }
}
