// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A place in a top list: its rank, its picture, what it is, and how much it
/// was heard, over a bar as long as its share of the first place's (qml/stats/RankRow.qml).
struct RankRow: View {
    let rank: Int
    var rankLabel: String
    var detail: String
    let name: String
    var subtitle: String
    var artworkURL: String?
    var plays: Int
    var listenedMs: Double
    var share: Double
    var circular: Bool
    var current: Bool
    var placeholderSymbol: String
    var timeFirst: Bool
    var menuEntries: (() -> [MenuEntry])?
    let action: () -> Void

    init(
        rank: Int,
        rankLabel: String = "",
        detail: String = "",
        name: String,
        subtitle: String = "",
        artworkURL: String? = nil,
        plays: Int = -1,
        listenedMs: Double = 0,
        share: Double = 0,
        circular: Bool = false,
        current: Bool = false,
        placeholderSymbol: String = "music_note",
        timeFirst: Bool = false,
        menuEntries: (() -> [MenuEntry])? = nil,
        action: @escaping () -> Void
    ) {
        self.rank = rank
        self.rankLabel = rankLabel
        self.detail = detail
        self.name = name
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.plays = plays
        self.listenedMs = listenedMs
        self.share = share
        self.circular = circular
        self.current = current
        self.placeholderSymbol = placeholderSymbol
        self.timeFirst = timeFirst
        self.menuEntries = menuEntries
        self.action = action
    }

    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still
    @State private var hovered = false
    @State private var pressed = false
    @State private var pressSeen = false
    @State private var unseenTaps = 0
    @State private var rowWidth: CGFloat = 500
    @State private var revealed = false
    @State private var revealTask: Task<Void, Never>?

    private var podium: Bool {
        rankLabel.isEmpty && rank <= 3
    }

    private var reduced: Bool {
        still.performance || still.reduceMotion
    }

    private var targetShare: Double {
        max(0, min(1, share))
    }

    private var displayedShare: Double {
        (revealed || reduced) ? targetShare : 0
    }

    private var revealDelay: Double {
        min(0.24, Double(max(0, rank - 1)) * 0.025)
    }

    private var pressScale: CGFloat {
        guard pressed && !reduced else { return 1 }
        return 1 - min(0.02, 8 / max(rowWidth, 1))
    }

    private var playsText: String {
        guard plays >= 0 else { return "" }
        return plays == 1 ? tr("%n play", n: plays) : tr("%n plays", n: plays)
    }

    private var timeText: String {
        Format.totalDuration(listenedMs)
    }

    private var firstFigure: String {
        if timeFirst && !timeText.isEmpty { return timeText }
        return !playsText.isEmpty ? playsText : timeText
    }

    private var otherFigure: String {
        firstFigure == timeText ? playsText : timeText
    }

    private func startReveal() {
        revealTask?.cancel()
        revealTask = nil
        if reduced {
            revealed = true
            return
        }
        revealed = false
        revealTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            revealed = true
        }
    }

    var body: some View {
        Button {
            TouchTracker.shared.press {
                if !pressSeen { unseenTaps += 1 }
                pressSeen = false
                action()
            }
        } label: {
            ZStack(alignment: .leading) {
                // Background + share wash from the left + touch ripple
                RoundedRectangle(cornerRadius: 12, style: .circular)
                    .fill(
                        pressed ? (current ? colors.primary.opacity(0.14) : colors.onSurface.opacity(0.08))
                            : current ? colors.primary.opacity(0.08)
                            : hovered ? colors.onSurface.opacity(0.05)
                            : colors.onSurface.opacity(0)
                    )
                    .overlay(alignment: .leading) {
                        GeometryReader { geo in
                            RoundedRectangle(cornerRadius: 12, style: .circular)
                                .fill(
                                    colors.primary.opacity(
                                        pressed ? (podium ? 0.14 : 0.10)
                                            : podium ? 0.10 : 0.06
                                    )
                                )
                                .frame(width: geo.size.width * displayedShare)
                                .animation(
                                    reduced ? nil : .easeOut(duration: 0.5).delay(revealDelay),
                                    value: revealed
                                )
                                .animation(
                                    reduced ? nil : .easeOut(duration: 0.5),
                                    value: targetShare
                                )
                                .animation(
                                    still.performance ? nil : .easeOut(duration: 0.12),
                                    value: pressed
                                )
                        }
                        .allowsHitTesting(false)
                    }
                    .overlay {
                        Ripple(
                            color: colors.primary.opacity(0.12),
                            cornerRadius: 12,
                            taps: unseenTaps,
                            pressed: pressed
                        )
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .circular)
                            .strokeBorder(colors.secondary.opacity(0), lineWidth: 2)
                    )
                    .animation(still.performance ? nil : .easeOut(duration: 0.12), value: hovered)
                    .animation(still.performance ? nil : .easeOut(duration: 0.12), value: pressed)

                HStack(spacing: 0) {
                    StyledText(
                        rankLabel.isEmpty ? "\(rank)" : rankLabel,
                        size: podium ? Appearance.fontSize.larger
                            : !rankLabel.isEmpty ? Appearance.fontSize.smallest
                            : Appearance.fontSize.normal,
                        weight: podium ? .bold : .semibold,
                        color: podium ? colors.primary : colors.onSurfaceVariant,
                        lines: 1,
                        tabular: true
                    )
                    .frame(width: 30, alignment: .center)

                    ArtworkImage(
                        artworkURL,
                        radius: 8,
                        circular: circular,
                        placeholder: placeholderSymbol,
                        squiggle: false
                    )
                    .frame(width: 42, height: 42)
                    .padding(.leading, 10)

                    VStack(alignment: .leading, spacing: 2) {
                        StyledText(
                            name,
                            size: Appearance.fontSize.small,
                            weight: .semibold,
                            color: current ? colors.primary : colors.onSurface,
                            lines: 1
                        )
                        if !subtitle.isEmpty {
                            StyledText(
                                subtitle,
                                size: Appearance.fontSize.smaller,
                                color: colors.onSurfaceVariant,
                                lines: 1
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 14)
                    .padding(.trailing, 12)

                    VStack(alignment: .trailing, spacing: 1) {
                        StyledText(
                            detail.isEmpty ? firstFigure : detail,
                            size: Appearance.fontSize.smallie,
                            weight: .semibold,
                            color: colors.onSurface,
                            lines: 1
                        )
                        if detail.isEmpty && !otherFigure.isEmpty && otherFigure != firstFigure {
                            StyledText(
                                otherFigure,
                                size: Appearance.fontSize.smallest,
                                color: colors.outline,
                                lines: 1
                            )
                        }
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 14)
            }
            .frame(height: 60)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .circular))
        }
        .buttonStyle(PlainPressStyle(pressed: $pressed, menu: menuEntries))
        .scaleEffect(pressScale)
        .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: pressed)
        .offeredWidth { rowWidth = $0 }
        .onHover { hovered = $0 }
        .onChange(of: pressed) { _, down in
            if down { pressSeen = true }
        }
        .onAppear {
            startReveal()
        }
        .onDisappear {
            revealTask?.cancel()
            revealTask = nil
            revealed = false
        }
        .onChange(of: reduced) { _, isReduced in
            if isReduced {
                revealTask?.cancel()
                revealTask = nil
                revealed = true
            }
        }
    }
}
