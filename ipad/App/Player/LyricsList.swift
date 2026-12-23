// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The auto-following lyrics list shared by the side panel and the immersive
/// player (qml/player/LyricsList.qml).
struct LyricsList: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    var grand: Bool
    var textScale: Double
    var suspended: Bool
    var ink: Color?
    var glow: Color
    var spacing: CGFloat
    var topMargin: CGFloat
    var bottomMargin: CGFloat
    var horizontalMargin: CGFloat
    var footerLeftPadding: CGFloat
    var footerTopPadding: CGFloat
    var footerColor: Color?

    @State private var manualBrowsing = false
    @State private var resumeTask: Task<Void, Never>?

    init(
        grand: Bool = false,
        textScale: Double = 1,
        suspended: Bool = false,
        ink: Color? = nil,
        glow: Color = .clear,
        spacing: CGFloat = 22,
        topMargin: CGFloat = 30,
        bottomMargin: CGFloat = 30,
        horizontalMargin: CGFloat = 24,
        footerLeftPadding: CGFloat = 0,
        footerTopPadding: CGFloat = 18,
        footerColor: Color? = nil
    ) {
        self.grand = grand
        self.textScale = textScale
        self.suspended = suspended
        self.ink = ink
        self.glow = glow
        self.spacing = spacing
        self.topMargin = topMargin
        self.bottomMargin = bottomMargin
        self.horizontalMargin = horizontalMargin
        self.footerLeftPadding = footerLeftPadding
        self.footerTopPadding = footerTopPadding
        self.footerColor = footerColor
    }

    private var attribution: String {
        let base = tr("Lyrics provided by ") + tr(app.lyrics.provider)
        guard !app.lyrics.synchronized else { return base }
        let suffix = app.lyrics.originalVersion
            ? tr("Original version (unsynced)")
            : tr("Unsynced")
        return base + " · " + suffix
    }

    private func beginManualBrowse() {
        guard app.lyrics.synchronized else { return }
        manualBrowsing = true
        resumeTask?.cancel()
        resumeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(4500))
            if !Task.isCancelled {
                manualBrowsing = false
            }
        }
    }

    private func resetFollow() {
        resumeTask?.cancel()
        manualBrowsing = false
    }

    private func follow(proxy: ScrollViewProxy, animated: Bool) {
        guard app.lyrics.synchronized, !suspended, !manualBrowsing else { return }
        let count = app.lyrics.lines.count
        guard count > 0 else { return }
        let target = app.lyrics.activeIndex
        let perform = {
            if target < 0 {
                proxy.scrollTo(0, anchor: .top)
            } else if target < count {
                proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: 0.34))
            }
        }
        if animated && !still.performance {
            withAnimation(.easeOut(duration: 0.42)) { perform() }
        } else {
            perform()
        }
    }

    private func lineMenuEntries(for index: Int) -> [MenuEntry] {
        guard app.lyrics.canAttach else { return [] }
        var entries: [MenuEntry] = []
        if app.lyrics.synchronized {
            entries.append(.item(MenuItem(
                text: tr("Play from this line"),
                symbol: "play_arrow",
                action: {
                    resetFollow()
                    app.lyrics.seek(toLine: index)
                }
            )))
        }
        entries.append(.item(MenuItem(
            text: tr("Edit this line…"),
            symbol: "edit",
            action: { ui.dialog = .lyricsEditor(line: index) }
        )))
        entries.append(.item(MenuItem(
            text: tr("Lyrics Tools"),
            symbol: "lyrics",
            action: { ui.dialog = .lyricsTools }
        )))
        return entries
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: spacing) {
                    ForEach(Array(app.lyrics.lines.enumerated()), id: \.offset) { index, line in
                        let translation = index < app.lyrics.translations.count ? app.lyrics.translations[index] : ""
                        let reading = index < app.lyrics.readings.count ? app.lyrics.readings[index] : nil
                        LyricLineView(
                            index: index,
                            line: line,
                            translation: translation,
                            romaji: reading?.romaji ?? "",
                            ruby: reading?.ruby ?? [],
                            grand: grand,
                            textScale: textScale,
                            suspended: suspended,
                            ink: ink,
                            glow: glow,
                            manualBrowsing: manualBrowsing,
                            onSeek: {
                                resetFollow()
                                app.lyrics.seek(toLine: index)
                            },
                            menuEntries: {
                                lineMenuEntries(for: index)
                            }
                        )
                        .id(index)
                    }

                    if !app.lyrics.provider.isEmpty {
                        StyledText(
                            attribution,
                            size: Appearance.fontSize.smaller,
                            color: footerColor ?? colors.outline,
                            lines: nil
                        )
                        .padding(.leading, footerLeftPadding)
                        .padding(.top, footerTopPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, topMargin)
                .padding(.bottom, bottomMargin + 56)
                .padding(.horizontal, horizontalMargin)
            }
            .overscrollStretch()
            .simultaneousGesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { _ in beginManualBrowse() }
            )
            .onAppear {
                follow(proxy: proxy, animated: false)
            }
            .onChange(of: app.lyrics.activeIndex) { _, _ in
                follow(proxy: proxy, animated: true)
            }
            .onChange(of: app.player.seekSerial) { _, _ in
                resetFollow()
                follow(proxy: proxy, animated: true)
            }
            .onChange(of: app.lyrics.lines.count) { _, _ in
                resetFollow()
                follow(proxy: proxy, animated: false)
            }
            .onChange(of: app.player.current?.id) { _, _ in
                resetFollow()
                if !app.lyrics.lines.isEmpty {
                    proxy.scrollTo(0, anchor: .top)
                }
            }
            .onChange(of: suspended) { _, isSuspended in
                if !isSuspended {
                    follow(proxy: proxy, animated: false)
                }
            }
            .onChange(of: manualBrowsing) { _, browsing in
                if !browsing {
                    follow(proxy: proxy, animated: true)
                }
            }
            .onDisappear { resumeTask?.cancel() }
        }
    }
}
