// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// How tall the list and its lines are, as last laid out. Not observed: only
/// `follow` reads it.
private final class LyricsListHeights {
    var list: CGFloat = 0
    var lines: [Int: CGFloat] = [:]
}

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
    @State private var heights = LyricsListHeights()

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

    /// The anchor that puts the middle of a line at 34 % of the list's height,
    /// as the PC does; `scrollTo` lines up the same point of both.
    private func followAnchor(for index: Int) -> UnitPoint {
        let line = heights.lines[index] ?? 0
        let room = heights.list - line
        guard line > 0, room > 1 else { return UnitPoint(x: 0.5, y: 0.34) }
        let y = (heights.list * 0.34 - line / 2) / room
        return UnitPoint(x: 0.5, y: min(1, max(0, y)))
    }

    private func follow(proxy: ScrollViewProxy, animated: Bool) {
        guard app.lyrics.synchronized, !suspended, !manualBrowsing else { return }
        let count = app.lyrics.lines.count
        guard count > 0 else { return }
        let target = app.lyrics.activeIndex
        if target < 0 {
            proxy.scrollTo("lyricsTop", anchor: .top)
            return
        }
        guard target < count else { return }
        let anchor = followAnchor(for: target)
        if animated && !still.performance {
            withAnimation(.easeOut(duration: 0.42)) {
                proxy.scrollTo(target, anchor: anchor)
            }
        } else {
            proxy.scrollTo(target, anchor: anchor)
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
                        .background(
                            GeometryReader { geo in
                                Color.clear
                                    .onAppear { heights.lines[index] = geo.size.height }
                                    .onChange(of: geo.size.height) { _, height in heights.lines[index] = height }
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
                        // the PC's list has no spacing between the last line and its footer
                        .padding(.top, footerTopPadding - spacing)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, topMargin)
                .padding(.bottom, bottomMargin + 56)
                .padding(.horizontal, horizontalMargin)
                .id("lyricsTop")
            }
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { heights.list = geo.size.height }
                        .onChange(of: geo.size.height) { _, height in heights.list = height }
                }
            )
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
                    proxy.scrollTo("lyricsTop", anchor: .top)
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
