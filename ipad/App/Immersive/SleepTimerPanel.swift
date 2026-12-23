// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The sleep timer panel: time presets & steppers, song-count trigger, fade-out
/// selector, and live draining squiggle ring countdown
/// (qml/immersive/SleepTimerPanel.qml).
struct SleepTimerPanel: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    @State private var hours = 0
    @State private var minutes = 30
    @State private var seconds = 0
    @State private var songs = 1
    @State private var remaining = 0
    @State private var ringAvailableWidth: CGFloat = 236
    @State private var tickTask: Task<Void, Never>?

    init() {}

    private let fades: [SleepTimerFade] = [.none, .finalSeconds, .entire]
    private let presetMinutes = [15, 30, 45, 60, 90]

    private var ink: Color { colors.onSurface }
    private var secondaryText: Color { ink.opacity(0.6) }
    private var fadeIndex: Int {
        fades.firstIndex(of: app.settings.sleepTimerFade) ?? 0
    }
    private var durationSeconds: Int {
        hours * 3600 + minutes * 60 + (app.settings.debuggingEnabled ? seconds : 0)
    }

    private func explanation(for index: Int) -> String {
        switch index {
        case 0: return tr("track just stops when the timer runs out")
        case 1: return tr("track fades out at the last 10 seconds")
        default: return tr("track steadily fades out along with the timers whole duration, volume cant be adjusted during this time...")
        }
    }

    private func refreshRemaining() {
        let timer = app.player.sleepTimer
        guard timer.running, let deadline = timer.deadline else {
            remaining = 0
            return
        }
        remaining = max(0, Int(ceil(deadline.timeIntervalSinceNow)))
    }

    private func positional(_ total: Int) -> String {
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return String(format: "%d:%02d:%02d", h, m, s)
    }

    var body: some View {
        VStack(spacing: 14) {
            if app.player.sleepTimer.running {
                runningCard
            } else {
                durationCard
                songsCard
                fadeCard
            }
        }
        .frame(maxWidth: 460)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .onAppear { startTickingIfNeeded() }
        .onChange(of: app.player.sleepTimer.running) { _, _ in startTickingIfNeeded() }
        .onChange(of: app.player.sleepTimer.deadline) { _, _ in refreshRemaining() }
        .onDisappear {
            tickTask?.cancel()
            tickTask = nil
        }
    }

    private func startTickingIfNeeded() {
        refreshRemaining()
        tickTask?.cancel()
        guard app.player.sleepTimer.running else {
            tickTask = nil
            return
        }
        tickTask = Task { @MainActor in
            while !Task.isCancelled && app.player.sleepTimer.running {
                refreshRemaining()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var runningCard: some View {
        PanelCard {
            let timer = app.player.sleepTimer
            let progress = timer.duration > 0 ? min(1.0, Double(remaining) / timer.duration) : 0.0
            let caption: String = {
                if timer.songsLeft > 1 {
                    return tr("until %n songs end", n: timer.songsLeft)
                }
                if timer.atSongEnd {
                    return tr("until this song ends")
                }
                return tr("until playback stops")
            }()

            let ringSize = min(236, max(1, ringAvailableWidth))

            ZStack {
                SquiggleRing(
                    color: colors.primary,
                    trackColor: ink.opacity(0.14),
                    thickness: 5,
                    amplitude: 3,
                    wavelength: 24,
                    progress: progress
                )
                .frame(width: ringSize, height: ringSize)
                .animation(still.performance ? nil : .linear(duration: 1.0), value: progress)

                VStack(spacing: 6) {
                    RollingText(
                        positional(remaining),
                        size: 40,
                        weight: .bold,
                        rounded: true,
                        color: ink
                    )
                    StyledText(caption, color: secondaryText, lines: 1)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 236)
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { ringAvailableWidth = geo.size.width }
                        .onChange(of: geo.size.width) { _, w in ringAvailableWidth = w }
                }
            )

            wideButton(
                tr("Cancel Timer"),
                symbol: "close",
                background: ink.opacity(0.14),
                hoverBackground: ink.opacity(0.2),
                ripple: ink.opacity(0.24),
                labelColor: colors.error
            ) {
                app.player.sleepTimer.cancel()
            }
        }
    }

    private var durationCard: some View {
        PanelCard(title: tr("Stop after a time")) {
            HStack(spacing: 6) {
                ForEach(presetMinutes, id: \.self) { preset in
                    let chosen = hours * 60 + minutes == preset && (!app.settings.debuggingEnabled || seconds == 0)
                    RippleButton(
                        radius: chosen ? Appearance.rounding.small : 18,
                        background: chosen ? colors.primary : ink.opacity(0.08),
                        hoverBackground: chosen ? colors.primaryHover : ink.opacity(0.14)
                    ) {
                        hours = preset / 60
                        minutes = preset % 60
                        seconds = 0
                    } label: {
                        StyledText(
                            "\(preset)",
                            size: Appearance.fontSize.smallie,
                            weight: .semibold,
                            color: chosen ? colors.onPrimary : ink,
                            lines: 1,
                            tabular: true
                        )
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                    }
                    .accessibilityLabel("\(preset) " + tr("min"))
                }
            }

            // one row, or a column when the row would not fit
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { durationSteppers }
                VStack(spacing: 8) { durationSteppers }
            }
            .frame(maxWidth: .infinity, alignment: .center)

            wideButton(
                tr("Start Timer"),
                symbol: "bedtime",
                background: colors.primary,
                hoverBackground: colors.primaryHover,
                ripple: colors.primaryActive,
                labelColor: colors.onPrimary
            ) {
                app.player.sleepTimer.start(seconds: durationSeconds, fade: app.settings.sleepTimerFade)
            }
            .disabled(durationSeconds <= 0)
        }
    }

    @ViewBuilder
    private var durationSteppers: some View {
        stepperPill(
            value: hours,
            minimum: 0,
            maximum: 12,
            label: "\(hours) " + tr("h"),
            labelWidth: 52
        ) { hours = $0 }

        stepperPill(
            value: minutes,
            minimum: 0,
            maximum: 59,
            label: "\(minutes) " + tr("min"),
            labelWidth: 52
        ) { minutes = $0 }

        if app.settings.debuggingEnabled {
            stepperPill(
                value: seconds,
                minimum: 0,
                maximum: 59,
                label: "\(seconds) " + tr("s"),
                labelWidth: 52
            ) { seconds = $0 }
        }
    }

    private var songsCard: some View {
        PanelCard(title: tr("Stop when songs end")) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { songsControls }
                VStack(spacing: 8) { songsControls }
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    @ViewBuilder
    private var songsControls: some View {
        stepperPill(
            value: songs,
            minimum: 1,
            maximum: 20,
            label: "\(songs)",
            labelWidth: 32
        ) { songs = $0 }

        TextButton(
            songs == 1 ? tr("End of Song") : tr("After %n Songs", n: songs),
            variant: .filled,
            symbol: "music_off",
            background: ink.opacity(0.14),
            hoverBackground: ink.opacity(0.2),
            rippleColor: ink.opacity(0.24),
            labelColor: ink
        ) {
            app.player.sleepTimer.startAfterSongs(songs, fade: app.settings.sleepTimerFade)
        }
        .disabled(!app.player.hasSong || app.player.durationMs <= 0)
    }

    private var fadeCard: some View {
        PanelCard(title: tr("Fade Out")) {
            GeometryReader { geo in
                let segWidth = max(1, (geo.size.width - 8) / 3)
                SegmentedControl(
                    [
                        Segment(text: tr("None")),
                        Segment(text: tr("Last 10 Seconds")),
                        Segment(text: tr("Whole Timer"))
                    ],
                    current: fadeIndex,
                    trackColor: ink.opacity(0.08),
                    indicatorColor: ink.opacity(0.92),
                    contentColor: ink.opacity(0.8),
                    selectedContentColor: colors.surface,
                    horizontalPadding: 6,
                    segmentWidth: segWidth
                ) { index in
                    app.settings.sleepTimerFade = fades[index]
                }
            }
            .frame(height: 44)

            StyledText(
                explanation(for: fadeIndex),
                size: Appearance.fontSize.smaller,
                color: secondaryText,
                lines: nil,
                animateChange: true,
                changeDistanceY: 0
            )
        }
    }

    /// A `TextButton` as wide as its card, which that one cannot be.
    private func wideButton(
        _ text: String,
        symbol: String,
        background: Color,
        hoverBackground: Color,
        ripple: Color,
        labelColor: Color,
        action: @escaping () -> Void
    ) -> some View {
        RippleButton(
            radius: Appearance.rounding.full,
            background: background,
            ripple: ripple,
            hoverBackground: hoverBackground,
            action: action
        ) {
            HStack(spacing: 8) {
                Symbol(symbol, size: 18, fill: 1, color: labelColor)
                StyledText(text, weight: .semibold, color: labelColor, lines: 1)
            }
            .padding(.leading, 16)
            .padding(.trailing, 24)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
        }
        .accessibilityLabel(text)
    }

    private func stepperPill(
        value: Int,
        minimum: Int,
        maximum: Int,
        label: String,
        labelWidth: CGFloat = 64,
        stepped: @escaping (Int) -> Void
    ) -> some View {
        HStack(spacing: 2) {
            IconButton(
                "remove",
                label: tr("Decrease"),
                size: 36,
                iconSize: 20,
                color: ink,
                hoverBackground: ink.opacity(0.1),
                autoRepeat: true
            ) {
                stepped(max(minimum, value - 1))
            }
            .disabled(value <= minimum)

            StyledText(
                label,
                weight: .medium,
                color: ink,
                lines: 1,
                tabular: true
            )
            .frame(width: labelWidth, alignment: .center)

            IconButton(
                "add",
                label: tr("Increase"),
                size: 36,
                iconSize: 20,
                color: ink,
                hoverBackground: ink.opacity(0.1),
                autoRepeat: true
            ) {
                stepped(min(maximum, value + 1))
            }
            .disabled(value >= maximum)
        }
        .padding(.horizontal, 4)
        .frame(height: 44)
        .background(
            Capsule(style: .circular)
                .fill(ink.opacity(0.08))
        )
    }
}
