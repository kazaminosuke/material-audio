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

    private var podium: Bool {
        rankLabel.isEmpty && rank <= 3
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

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .leading) {
                // Background + share wash from the left
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        current ? colors.primary.opacity(0.08)
                            : hovered ? colors.onSurface.opacity(0.05)
                            : colors.onSurface.opacity(0)
                    )
                    .overlay(alignment: .leading) {
                        GeometryReader { geo in
                            let clamped = max(0, min(1, share))
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(colors.primary.opacity(podium ? 0.10 : 0.06))
                                .frame(width: geo.size.width * clamped)
                                .animation(still.performance ? nil : .easeOut(duration: 0.5), value: clamped)
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(colors.secondary.opacity(0), lineWidth: 2)
                    )
                    .animation(still.performance ? nil : .easeOut(duration: 0.12), value: hovered)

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
                        fallbackKey: name,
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
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .modifier(OptionalMenuModifier(entries: menuEntries))
    }
}

private struct OptionalMenuModifier: ViewModifier {
    let entries: (() -> [MenuEntry])?

    func body(content: Content) -> some View {
        if let entries {
            content.onMenuRequest(entries)
        } else {
            content
        }
    }
}
