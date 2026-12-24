// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// What each lyrics source has of the playing song, to search under any title
/// or artist and pick from (qml/player/LyricsFinderDialog.qml).
struct LyricsFinderDialog: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    var onDismiss: (() -> Void)?

    @State private var title = ""
    @State private var artist = ""
    @State private var contentWidth: CGFloat = 560
    @State private var windowHeight: CGFloat = 800
    @State private var resultsHeight: CGFloat = 220

    init(onDismiss: (() -> Void)? = nil) {
        self.onDismiss = onDismiss
    }

    private var allowed: Bool {
        app.settings.externalLyricsEnabled && !app.settings.externalLyricsEnabledProviders.isEmpty
    }

    /// As tall as the results, up to what the window leaves for them.
    private var resultsAreaHeight: CGFloat {
        let least: CGFloat = app.lyricsFinder.results.isEmpty ? 220 : 0
        return max(least, min(resultsHeight, max(120, windowHeight - 320)))
    }

    private func dismiss() {
        if let onDismiss {
            onDismiss()
        } else {
            ui.dialog = nil
        }
    }

    private func search() {
        app.lyricsFinder.find(title: title, artist: artist)
    }

    private func timingLabel(for timing: Lyrics.Timing) -> String {
        switch timing {
        case .word: return tr("Timed by the word")
        case .line: return tr("Timed by the line")
        case .none: return tr("Not timed")
        }
    }

    private func timingSymbol(for timing: Lyrics.Timing) -> String {
        switch timing {
        case .word: return "match_word"
        case .line: return "view_headline"
        case .none: return "notes"
        }
    }

    var body: some View {
        StyledDialog(
            tr("Look for Lyrics"),
            symbol: "manage_search",
            width: 600,
            contentPadding: 20,
            onDismiss: dismiss
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if allowed {
                    Group {
                        if contentWidth < 460 {
                            VStack(alignment: .leading, spacing: 8) {
                                OutlinedTextField(
                                    text: $title,
                                    placeholder: tr("Title"),
                                    labelRises: true,
                                    accepted: search
                                )
                                OutlinedTextField(
                                    text: $artist,
                                    placeholder: tr("Artist"),
                                    labelRises: true,
                                    accepted: search
                                )
                                searchButton
                            }
                        } else {
                            HStack(spacing: 8) {
                                OutlinedTextField(
                                    text: $title,
                                    placeholder: tr("Title"),
                                    labelRises: true,
                                    accepted: search
                                )
                                OutlinedTextField(
                                    text: $artist,
                                    placeholder: tr("Artist"),
                                    labelRises: true,
                                    accepted: search
                                )
                                searchButton
                            }
                        }
                    }
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { contentWidth = geo.size.width }
                                .onChange(of: geo.size.width) { _, w in contentWidth = w }
                        }
                    )
                }

                ZStack {
                    if app.lyricsFinder.searching {
                        VStack(spacing: 12) {
                            LoadingSpinner()
                            StyledText(tr("Asking the sources…"), color: colors.onSurfaceVariant)
                        }
                        .frame(maxWidth: .infinity, minHeight: 220)
                        .transition(.listReveal(still))
                    } else if !allowed || (app.lyricsFinder.searched && app.lyricsFinder.results.isEmpty) {
                        EmptyState(
                            symbol: allowed ? "search_off" : "travel_explore",
                            title: allowed ? tr("Nothing Found") : tr("No Sources"),
                            description: allowed
                                ? tr("Try the name of the song alone, or the artist who sang it first.")
                                : tr("Lyrics sources are turned off."),
                            actionText: allowed ? "" : tr("Lyrics Settings")
                        ) {
                            dismiss()
                            ui.openSettings("lyrics")
                        }
                        .frame(maxWidth: .infinity, minHeight: 220)
                        .transition(.listReveal(still))
                    } else {
                        ScrollView(.vertical) {
                            VStack(spacing: 4) {
                                ForEach(Array(app.lyricsFinder.results.enumerated()), id: \.element.id) { index, item in
                                    let details = Format.joined([
                                        timingLabel(for: item.timing),
                                        item.original ? tr("Of the original song") : "",
                                        item.different ? tr("Words unlike those shown now") : ""
                                    ], " · ")
                                    RippleButton(
                                        radius: Appearance.rounding.normal,
                                        background: colors.layer1,
                                        bounce: false
                                    ) {
                                        if app.lyricsFinder.use(index) {
                                            ui.toast(tr("These are now the lyrics of this song"))
                                            dismiss()
                                        }
                                    } label: {
                                        HStack(spacing: 12) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                StyledText(
                                                    tr(item.provider),
                                                    weight: .medium,
                                                    color: colors.onSurface,
                                                    lines: 1
                                                )
                                                StyledText(
                                                    details,
                                                    size: Appearance.fontSize.smaller,
                                                    color: item.different ? colors.error : colors.primary,
                                                    lines: 1
                                                )
                                                StyledText(
                                                    item.previewText,
                                                    size: Appearance.fontSize.smallie,
                                                    color: colors.onSurfaceVariant,
                                                    lines: 3
                                                )
                                                .padding(.top, 4)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)

                                            Symbol(
                                                timingSymbol(for: item.timing),
                                                size: 22,
                                                color: colors.onSurfaceVariant
                                            )
                                        }
                                        .padding(.horizontal, 24)
                                        .padding(.vertical, 12)
                                    }
                                    .accessibilityLabel(tr(item.provider) + ", " + details)
                                }
                            }
                            .background(
                                GeometryReader { geo in
                                    Color.clear
                                        .onAppear { resultsHeight = geo.size.height }
                                        .onChange(of: geo.size.height) { _, height in resultsHeight = height }
                                }
                            )
                        }
                        .frame(height: resultsAreaHeight)
                    }
                }

                if app.lyricsFinder.searched && !app.lyricsFinder.unreachable.isEmpty {
                    let names = app.lyricsFinder.unreachable.map { tr($0) }.joined(separator: ", ")
                    StyledText(
                        tr("No answer from %1.", names),
                        size: Appearance.fontSize.smaller,
                        color: colors.outline,
                        lines: nil
                    )
                }
            }
        } buttons: {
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
            title = app.player.current?.title ?? ""
            artist = app.player.current?.artist ?? ""
            if allowed {
                search()
            }
        }
        .onDisappear {
            app.lyricsFinder.clear()
        }
        .onChange(of: app.player.current?.id) { _, _ in
            dismiss()
        }
    }

    private var searchButton: some View {
        IconButton(
            "search",
            label: tr("Search"),
            variant: .tonal,
            size: 56,
            iconSize: 22
        ) {
            search()
        }
        .disabled(
            app.lyricsFinder.searching
                || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )
    }
}
