// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The immersive lyrics panel: large glowing white lines on scalloped pills with
/// vertical edge fades and glass LyricsDock (qml/immersive/ImmersiveLyrics.qml).
struct ImmersiveLyrics: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(PlayerStyle.self) private var playerStyle
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    var textScale: Double

    init(textScale: Double = 1) {
        self.textScale = textScale
    }

    private var glow: Color { playerStyle.primary.opacity(0.5) }

    private var emptyTitle: String {
        app.lyrics.awaitsPlay || !app.player.hasSong ? tr("Lyrics") : tr("Lyrics Unavailable")
    }

    private var emptyDescription: String {
        if app.lyrics.awaitsPlay {
            return tr("They appear when the song plays.")
        }
        if !app.player.hasSong {
            return tr("Play a song to see its lyrics.")
        }
        return app.lyrics.message.isEmpty ? UiState.catchphrase : tr(app.lyrics.message)
    }

    var body: some View {
        ZStack {
            if app.lyrics.loading {
                VStack(spacing: 14) {
                    LoadingSpinner(
                        size: 36,
                        color: colors.primary,
                        trackColor: Color.white.opacity(0.12)
                    )
                    StyledText(tr("Loading lyrics…"), color: Color.white.opacity(0.7))
                }
                .transition(.pageReveal(still))
            } else if !app.lyrics.has {
                EmptyState(
                    symbol: "lyrics",
                    title: emptyTitle,
                    description: emptyDescription,
                    actionText: app.lyrics.canAttach && !app.lyrics.awaitsPlay ? tr("Look for Lyrics") : "",
                    actionSymbol: "manage_search"
                ) {
                    ui.dialog = .lyricsFinder
                }
                .transition(.pageReveal(still))
            } else {
                LyricsList(
                    grand: true,
                    textScale: textScale,
                    suspended: false,
                    ink: .white,
                    glow: glow,
                    spacing: 26,
                    topMargin: 30,
                    bottomMargin: 30,
                    horizontalMargin: 8,
                    footerLeftPadding: 18,
                    footerTopPadding: 46,
                    footerColor: Color.white.opacity(0.4)
                )
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.08),
                            .init(color: .black, location: 0.92),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .transition(.pageReveal(still))
            }

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                LyricsDock(glass: true, toolsShown: true)
            }
        }
        .animation(still.performance ? nil : Motion.fast, value: app.lyrics.loading)
        .animation(still.performance ? nil : Motion.fast, value: app.lyrics.has)
        .onAppear {
            app.lyricsTools.setViewed("immersiveLyrics", true)
        }
        .onDisappear {
            app.lyricsTools.setViewed("immersiveLyrics", false)
        }
    }
}
