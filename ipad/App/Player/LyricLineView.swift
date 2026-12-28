// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One line of lyrics: lead vocal, optional backing vocal, furigana/romaji and
/// translation, or an instrumental rest note (qml/player/LyricLineView.qml).
struct LyricLineView: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    var index: Int
    var line: LyricLine
    var translation: String
    var romaji: String
    var ruby: [SongLyrics.Ruby]
    var textScale: Double
    var ink: Color?
    var glow: Color
    var manualBrowsing: Bool
    var onSeek: () -> Void
    var menuEntries: () -> [MenuEntry]

    @State private var hovered = false
    @State private var pressed = false
    @State private var highlighted = false
    @State private var rippleOffset: CGFloat = 0
    @State private var restWidth: CGFloat = 0
    @State private var flashTask: Task<Void, Never>?
    @State private var rippleTask: Task<Void, Never>?

    init(
        index: Int,
        line: LyricLine,
        translation: String = "",
        romaji: String = "",
        ruby: [SongLyrics.Ruby] = [],
        textScale: Double = 1,
        ink: Color? = nil,
        glow: Color = .clear,
        manualBrowsing: Bool = false,
        onSeek: @escaping () -> Void = {},
        menuEntries: @escaping () -> [MenuEntry] = { [] }
    ) {
        self.index = index
        self.line = line
        self.translation = translation
        self.romaji = romaji
        self.ruby = ruby
        self.textScale = textScale
        self.ink = ink
        self.glow = glow
        self.manualBrowsing = manualBrowsing
        self.onSeek = onSeek
        self.menuEntries = menuEntries
    }

    private var resolvedInk: Color { ink ?? colors.onSurface }
    private var synchronized: Bool { app.lyrics.synchronized }
    private var active: Bool {
        !synchronized || (index >= app.lyrics.firstSung && index <= app.lyrics.lastSung)
    }
    private var textSize: CGFloat {
        CGFloat((30 * textScale * app.settings.lyricsTextScale).rounded())
    }
    private var inset: CGFloat { 24 }
    private var verticalPadding: CGFloat { 22 }
    private var restingScale: CGFloat { 0.96 }
    private var alignment: HorizontalAlignment { line.alternate && !line.rest ? .trailing : .leading }
    private var wordSweepEnabled: Bool {
        app.settings.smoothLyrics && synchronized && active
    }

    private var presence: Double {
        if active { return 1 }
        if manualBrowsing { return 0.66 }
        let away = abs(index - app.lyrics.activeIndex)
        if app.lyrics.activeIndex < 0 || away > 2 {
            return 0.26
        }
        if away == 2 {
            return 0.32
        }
        return 0.42
    }

    private var scaleAnimation: Animation? {
        if still.performance { return nil }
        return still.reduceMotion ? .easeOut(duration: 0.42) : Motion.bounce
    }

    private var fadeAnimation: Animation? {
        if still.performance { return nil }
        return .easeInOut(duration: 0.3)
    }

    private var romajiShown: String {
        app.lyricsTools.reading == .romaji ? romaji : ""
    }

    private var rubyShown: [SongLyrics.Ruby] {
        app.lyricsTools.reading == .furigana ? ruby : []
    }

    private func press() {
        guard synchronized else { return }
        highlighted = true
        flashTask?.cancel()
        flashTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            if !Task.isCancelled { highlighted = false }
        }
        onSeek()
    }

    var body: some View {
        Button { TouchTracker.shared.press(press) } label: { drawnLine }
            .buttonStyle(PlainPressStyle(pressed: $pressed, menu: menuEntries))
            .onHover { hovered = $0 }
            .onDisappear {
                pressed = false
                flashTask?.cancel()
                rippleTask?.cancel()
            }
    }

    private var drawnLine: some View {
        let textAnchor: UnitPoint = alignment == .trailing ? .trailing : .leading
        let leadingInset: CGFloat = line.rest ? inset + 6 : inset

        return VStack(alignment: alignment, spacing: 0) {
            if line.rest {
                LyricRest(
                    startMs: line.startMs,
                    endMs: line.endMs,
                    active: active,
                    fontSize: textSize,
                    color: resolvedInk
                )
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { restWidth = geo.size.width }
                                .onChange(of: geo.size.width) { _, width in restWidth = width }
                        }
                    )
                    .opacity(presence)
                    .animation(fadeAnimation, value: presence)
            } else {
                LyricText(
                    text: line.text,
                    fontSize: textSize,
                    weight: .bold,
                    alignment: alignment,
                    color: resolvedInk,
                    upcomingColor: resolvedInk.opacity(0.44),
                    timedRow: wordSweepEnabled && line.hasWordTimings ? index : -1,
                    words: line.words,
                    ruby: rubyShown,
                    inViewport: active && (line.hasWordTimings || line.hasBackgroundTimings),
                    background: false
                )
                .opacity(presence)
                .animation(fadeAnimation, value: presence)
                .shadow(
                    color: synchronized && active && !still.performance ? glow : .clear,
                    radius: 12,
                    x: 0,
                    y: 0
                )
                .animation(still.performance ? nil : .easeInOut(duration: 0.32), value: active)

                if !line.background.isEmpty {
                    LyricText(
                        text: line.background,
                        fontSize: CGFloat((Double(textSize) * 0.7).rounded()),
                        weight: .semibold,
                        alignment: alignment,
                        color: resolvedInk,
                        upcomingColor: resolvedInk.opacity(0.44),
                        timedRow: wordSweepEnabled && line.hasBackgroundTimings ? index : -1,
                        words: line.backgroundWords,
                        ruby: [],
                        inViewport: active && line.hasBackgroundTimings,
                        background: true
                    )
                    .opacity(presence * 0.8)
                    .animation(fadeAnimation, value: presence)
                    .padding(.top, 3)
                }

                if !romajiShown.isEmpty || !translation.isEmpty {
                    LyricNotes(
                        romaji: romajiShown,
                        translation: translation,
                        size: CGFloat((Double(textSize) * 0.62).rounded()),
                        color: resolvedInk,
                        alignment: alignment
                    )
                    .opacity(presence * 0.78)
                    .animation(fadeAnimation, value: presence)
                    .padding(.top, 5)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
        // Scale inside the horizontal inset so active and inactive text start edges align cleanly.
        .scaleEffect(active ? 1 : restingScale, anchor: textAnchor)
        .animation(scaleAnimation, value: active)
        .padding(.leading, leadingInset)
        .padding(.trailing, inset)
        .padding(.vertical, verticalPadding)
        .background {
            ZStack(alignment: .leading) {
                GeometryReader { geo in
                    WavyPill(
                        color: Color.white.opacity(active && synchronized ? 0.07 : 0),
                        pressed: active && pressed && synchronized,
                        hovered: active && hovered && synchronized,
                        cornerRadius: min(32, geo.size.height / 2)
                    )
                    .frame(
                        width: line.rest ? min(geo.size.width, restWidth + 2 * inset + 12) : geo.size.width,
                        height: geo.size.height
                    )
                    .animation(still.performance ? nil : .easeInOut(duration: 0.32), value: active)
                }

                RoundedRectangle(cornerRadius: 20, style: .circular)
                    .fill(resolvedInk.opacity(
                        (highlighted || (pressed && synchronized)) ? 0.13
                            : (hovered && synchronized ? 0.05 : 0)
                    ))
                    .animation(still.performance ? nil : .easeOut(duration: 0.18), value: highlighted)
                    .animation(still.performance ? nil : .easeOut(duration: 0.18), value: pressed)
                    .animation(still.performance ? nil : .easeOut(duration: 0.18), value: hovered)
            }
        }
        .scaleEffect(pressed && synchronized ? 0.985 : 1)
        .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: pressed)
        .offset(y: rippleOffset)
        .onChange(of: app.lyrics.activeIndex) { oldIndex, newIndex in
            guard synchronized, !still.reduceMotion, !still.performance,
                  oldIndex >= 0, newIndex >= 0, oldIndex != newIndex else { return }
            let staggerMs = min(abs(index - newIndex), 8) * 16
            rippleTask?.cancel()
            rippleOffset = newIndex > oldIndex ? 6 : -6
            rippleTask = Task { @MainActor in
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(Motion.outBack(0.56, overshoot: 0.6).delay(Double(staggerMs) / 1000.0)) {
                    rippleOffset = 0
                }
            }
        }
        .contentShape(Rectangle())
    }
}
