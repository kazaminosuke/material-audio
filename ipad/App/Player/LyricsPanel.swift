// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The lyrics column in the side panel (qml/player/LyricsPanel.qml).
struct LyricsPanel: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    var suspended: Bool

    @State private var hovered = false

    init(suspended: Bool = false) {
        self.suspended = suspended
    }

    private var viewingLyrics: Bool { !suspended }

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
        return app.lyrics.message.isEmpty ? tr("i guess bro") : tr(app.lyrics.message)
    }

    var body: some View {
        ZStack {
            if app.lyrics.loading {
                VStack(spacing: 12) {
                    LoadingSpinner()
                    StyledText(tr("Loading lyrics…"), color: colors.onSurfaceVariant)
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
                .padding(.horizontal, 16)
                .transition(.pageReveal(still))
            } else {
                LyricsList(
                    grand: false,
                    textScale: 1,
                    suspended: suspended,
                    ink: colors.onSurface,
                    spacing: 22,
                    topMargin: 30,
                    bottomMargin: 30,
                    horizontalMargin: 24,
                    footerTopPadding: 18,
                    footerColor: colors.outline
                )
                .transition(.pageReveal(still))

                VStack(spacing: 0) {
                    EdgeFade(atBottom: false, ground: colors.layer1)
                        .frame(height: 26)
                        .clipShape(
                            UnevenRoundedRectangle(
                                topLeadingRadius: Appearance.rounding.large,
                                bottomLeadingRadius: 0,
                                bottomTrailingRadius: 0,
                                topTrailingRadius: Appearance.rounding.large, style: .circular)
                        )
                    Spacer(minLength: 0)
                    EdgeFade(atBottom: true, ground: colors.layer1)
                        .frame(height: 26)
                        .clipShape(
                            UnevenRoundedRectangle(
                                topLeadingRadius: 0,
                                bottomLeadingRadius: Appearance.rounding.large,
                                bottomTrailingRadius: Appearance.rounding.large,
                                topTrailingRadius: 0, style: .circular)
                        )
                }
                .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                LyricsDock(glass: false, toolsShown: true)
            }
        }
        .animation(still.performance ? nil : Motion.fast, value: app.lyrics.loading)
        .animation(still.performance ? nil : Motion.fast, value: app.lyrics.has)
        .onHover { hovered = $0 }
        .onAppear {
            app.lyricsTools.setViewed("lyricsPanel", viewingLyrics)
        }
        .onChange(of: viewingLyrics) { _, viewing in
            app.lyricsTools.setViewed("lyricsPanel", viewing)
        }
        .onDisappear {
            app.lyricsTools.setViewed("lyricsPanel", false)
        }
    }
}
