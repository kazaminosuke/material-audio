// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// Listening statistics page: period overview, top songs, artists, albums and
/// genres, hourly/weekday bar charts, year calendar heatmap, and recent plays
/// (qml/views/StatsView.qml).
struct StatsView: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme

    @State private var containerWidth: CGFloat = 900
    @State private var allTracks = false
    @State private var exportURL: URL?

    init() {}

    private var margin: CGFloat { Appearance.sizes.pageMargin }
    private var innerWidth: CGFloat { max(0, containerWidth - 2 * margin) }
    private var wide: Bool { innerWidth >= 860 }

    private var periodNames: [String] {
        [tr("today"), tr("the last 4 weeks"), tr("the last 6 months"), tr("all time")]
    }

    private func lastFmPeriodName(_ period: LastFmPeriod) -> String {
        switch period {
        case .week: return tr("7 Days")
        case .month: return tr("1 Month")
        case .quarter: return tr("3 Months")
        case .half: return tr("6 Months")
        case .year: return tr("1 Year")
        case .overall: return tr("All Time")
        }
    }

    private var lastFmSince: String {
        guard let since = app.lastFm.stats?.since, since > 0 else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Strings.locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return " · " + tr("since %1", formatter.string(from: Date(timeIntervalSince1970: since)))
    }

    private var weekdayNames: [String] {
        let formatter = DateFormatter()
        formatter.locale = Strings.locale
        let symbols = formatter.shortWeekdaySymbols ?? ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        // Monday first (index 1..6, then 0)
        return (1 ... 7).map { symbols[$0 % 7] }
    }

    private func longWeekdayName(_ mondayIndex: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Strings.locale
        let symbols = formatter.weekdaySymbols ?? ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        return symbols[(mondayIndex + 1) % 7]
    }

    private var hourNames: [String] {
        (0 ..< 24).map { hourName($0) }
    }

    private func hourName(_ hour: Int) -> String {
        let russian = Strings.language.hasPrefix("ru")
        var components = DateComponents()
        components.year = 2000
        components.month = 1
        components.day = 1
        components.hour = hour
        components.minute = 0
        let date = Calendar(identifier: .gregorian).date(from: components) ?? Date()
        let formatter = DateFormatter()
        formatter.locale = Strings.locale
        // "3 AM", and 3時 rather than the PC's 3 午前
        if russian { formatter.dateFormat = "HH:mm" } else { formatter.setLocalizedDateFormatFromTemplate("j") }
        return formatter.string(from: date)
    }

    private func figure(_ value: Double) -> String {
        Int(value.rounded()).formatted(.number.locale(Strings.locale))
    }

    private func figure(_ value: Int) -> String {
        value.formatted(.number.locale(Strings.locale))
    }

    private func listeningTime(_ milliseconds: Int) -> String {
        let minutes = Int((Double(milliseconds) / 60_000.0).rounded())
        if minutes >= 600 {
            return figure(Double(minutes) / 60.0) + tr(" hr")
        }
        return minutes >= 60 ? Format.totalDuration(milliseconds) : figure(minutes) + tr(" min")
    }

    private func amount(plays: Int, listenedMs: Int) -> String {
        if app.stats.rankByTime && listenedMs > 0 {
            return Format.totalDuration(listenedMs)
        }
        if plays >= 0 {
            return plays == 1 ? tr("%n play", n: plays) : tr("%n plays", n: plays)
        }
        return listenedMs > 0 ? Format.totalDuration(listenedMs) : ""
    }

    private func ago(_ date: Date?) -> String {
        guard let date else { return "" }
        let seconds = max(0, Date().timeIntervalSince(date))
        if seconds < 60 { return tr("now") }
        if seconds < 3600 { return tr("%1m", Int(seconds / 60)) }
        if seconds < 86400 { return tr("%1h", Int(seconds / 3600)) }
        return tr("%1d", Int(seconds / 86400))
    }

    private func openGenre(_ name: String) {
        app.search.query = name
        ui.show(.search)
    }

    private var busiestWeekdayNote: String {
        let weekdays = app.stats.weekdays
        var best = -1
        var most = 0
        for (idx, count) in weekdays.enumerated() where count > most {
            most = count
            best = idx
        }
        return best >= 0 ? tr("Busiest day: %1", longWeekdayName(best)) : ""
    }

    var body: some View {
        let stats = app.stats
        let isLastFm = stats.source == .lastFm
        let periodIdx = min(max(stats.period.rawValue, 0), periodNames.count - 1)
        let periodLabel = periodNames[periodIdx]
        let playsCountText = stats.historyCount == 1
            ? tr("%n play", n: stats.historyCount)
            : tr("%n plays", n: stats.historyCount)
        let localSubtitle = tr("Played in Material Audio") + " · " + playsCountText
            + (stats.tracking ? "" : " · " + tr("tracking paused"))
        let lastFmSubtitle = app.lastFm.connected
            ? app.lastFm.userName + lastFmSince
            : "Last.fm · " + tr("Not connected")

        ScrollView {
            ZStack(alignment: .topLeading) {
                Stickers("stats", count: 5)
                    .frame(maxWidth: .infinity)
                    .frame(height: 260)
                    .padding(.top, Appearance.sizes.topBarHeight)

                VStack(alignment: .leading, spacing: 24) {
                    // Heading
                    VStack(alignment: .leading, spacing: 6) {
                        StyledText(tr("Stats"), size: Appearance.fontSize.display, weight: .bold, lines: 1, rounded: true)
                            .tracking(-0.8)

                        HStack(spacing: 10) {
                            ShapeIcon(
                                isLastFm ? "graphic_eq" : "tablet_mac",
                                shape: isLastFm ? "burst" : "clamShell",
                                size: 30,
                                iconSize: 17,
                                color: colors.tertiaryContainer,
                                iconColor: colors.onTertiaryContainer
                            )
                            StyledText(
                                isLastFm ? lastFmSubtitle : localSubtitle,
                                size: Appearance.fontSize.small,
                                color: colors.onSurfaceVariant,
                                lines: 1
                            )
                        }
                    }
                    .padding(.horizontal, margin)

                    // Controls bar
                    FlowLayout(spacing: 12) {
                        SegmentedControl(
                            [
                                Segment(text: tr("This iPad"), symbol: "tablet_mac"),
                                Segment(text: "Last.fm", symbol: "graphic_eq"),
                            ],
                            current: stats.source.rawValue
                        ) { index in
                            if let next = Stats.Source(rawValue: index) {
                                stats.source = next
                            }
                        }

                        if isLastFm {
                            if app.lastFm.connected {
                                let lastFmPeriods = LastFmPeriod.allCases
                                SegmentedControl(
                                    lastFmPeriods.map { Segment(text: lastFmPeriodName($0)) },
                                    current: lastFmPeriods.firstIndex(of: app.lastFm.period) ?? 0
                                ) { index in
                                    Task { await app.lastFm.choose(lastFmPeriods[index]) }
                                }

                                IconButton("refresh", label: tr("Refresh")) {
                                    Task { await app.lastFm.loadStats(fresh: true) }
                                }
                                .disabled(app.lastFm.statsLoading)

                                if app.lastFm.statsLoading {
                                    LoadingSpinner()
                                }
                            }
                        } else {
                            SegmentedControl(
                                [
                                    Segment(text: tr("Today")),
                                    Segment(text: tr("4 Weeks")),
                                    Segment(text: tr("6 Months")),
                                    Segment(text: tr("All Time")),
                                ],
                                current: stats.period.rawValue
                            ) { index in
                                if let next = Stats.Period(rawValue: index) {
                                    stats.period = next
                                }
                            }

                            SegmentedControl(
                                [
                                    Segment(symbol: "leaderboard", label: tr("Rank by plays")),
                                    Segment(symbol: "schedule", label: tr("Rank by listening time")),
                                ],
                                current: stats.rankByTime ? 1 : 0
                            ) { index in
                                stats.rankByTime = index == 1
                            }

                            IconButton("refresh", label: tr("Refresh")) {
                                stats.refresh()
                            }

                            if stats.historyCount > 0 {
                                IconButton("download", label: tr("Export listening history as CSV")) {
                                    if let url = stats.exportHistory() {
                                        ui.toast(tr("Saved to %1", url.lastPathComponent))
                                        exportURL = url
                                    } else {
                                        ui.toast(tr("Could not export the history"))
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, margin)

                    if isLastFm {
                        LastFmSection(width: innerWidth)
                            .padding(.horizontal, margin)
                    } else {
                        // Empty state
                        if !stats.hasData {
                            EmptyState(
                                symbol: "insights",
                                title: tr("No plays yet"),
                                description: stats.tracking
                                    ? (stats.historyCount > 0
                                        ? tr("Nothing played %1. Try a longer period.", periodLabel)
                                        : tr("Songs you listen to for 30 seconds or more show up here."))
                                    : tr("Listening tracking is off. Turn it on in Settings to collect stats.")
                            )
                            .padding(.horizontal, margin)
                            .frame(maxWidth: .infinity)
                        }

                        // Overview tiles
                        if stats.hasData {
                            let cols = innerWidth >= 900 ? 6 : innerWidth >= 560 ? 3 : 2
                            let gridCols = Array(repeating: GridItem(.flexible(), spacing: 12), count: cols)
                            LazyVGrid(columns: gridCols, spacing: 12) {
                                StatTile(
                                    value: listeningTime(stats.listenedMs),
                                    label: tr("Listening time"),
                                    symbol: "headphones",
                                    iconShape: "sunny",
                                    accent: true,
                                    trigger: stats.period,
                                    animationIndex: 0
                                )
                                StatTile(
                                    value: figure(stats.plays),
                                    label: tr("Plays"),
                                    symbol: "play_arrow",
                                    iconShape: "cookie9",
                                    trigger: stats.period,
                                    animationIndex: 1
                                )
                                StatTile(
                                    value: figure(stats.uniqueTracks),
                                    label: tr("Songs"),
                                    symbol: "music_note",
                                    iconShape: "heart",
                                    trigger: stats.period,
                                    animationIndex: 2
                                )
                                StatTile(
                                    value: figure(stats.uniqueArtists),
                                    label: tr("Artists"),
                                    symbol: "person",
                                    iconShape: "cookie12",
                                    trigger: stats.period,
                                    animationIndex: 3
                                )
                                StatTile(
                                    value: stats.uniqueAlbums > 0 ? figure(stats.uniqueAlbums) : figure(stats.activeDays),
                                    label: stats.uniqueAlbums > 0 ? tr("Albums") : tr("Days listened"),
                                    symbol: stats.uniqueAlbums > 0 ? "album" : "today",
                                    iconShape: "flower",
                                    trigger: stats.period,
                                    animationIndex: 4
                                )
                                StatTile(
                                    value: stats.streakDays == 1
                                        ? tr("%n day", n: stats.streakDays)
                                        : tr("%n days", n: stats.streakDays),
                                    label: tr("Streak"),
                                    symbol: "local_fire_department",
                                    iconShape: "burst",
                                    trigger: stats.period,
                                    animationIndex: 5
                                )
                            }
                            .padding(.horizontal, margin)
                        }

                        // Top Songs
                        if !stats.topTracks.isEmpty {
                            let shownTracks = allTracks ? stats.topTracks : Array(stats.topTracks.prefix(10))
                            StatsSectionCard(
                                title: tr("Top Songs"),
                                symbol: "music_note",
                                iconShape: "heart",
                                note: tr("Top %1 · %2", min(stats.topTracks.count, 50), periodLabel)
                            ) {
                                ForEach(Array(shownTracks.enumerated()), id: \.element.id) { index, entry in
                                    RankRow(
                                        rank: index + 1,
                                        name: entry.name,
                                        subtitle: entry.subtitle,
                                        artworkURL: entry.artworkURL,
                                        plays: entry.plays,
                                        listenedMs: Double(entry.listenedMs),
                                        share: entry.share,
                                        current: app.player.hasSong && entry.track?.id == app.player.current?.id,
                                        timeFirst: stats.rankByTime,
                                        menuEntries: entry.track.map { track in
                                            { SongOptionsMenu.entries(for: track, app: app, ui: ui) }
                                        }
                                    ) {
                                        let playlist = stats.topTrackSongs
                                        if !playlist.isEmpty {
                                            app.player.play(playlist, at: min(index, playlist.count - 1))
                                        } else if let track = entry.track {
                                            app.player.playSong(track)
                                        }
                                    }
                                }

                                if stats.topTracks.count > 10 {
                                    TextButton(
                                        allTracks ? tr("Show fewer") : tr("Show all %1", stats.topTracks.count),
                                        variant: .text,
                                        symbol: allTracks ? "expand_less" : "expand_more"
                                    ) {
                                        allTracks.toggle()
                                    }
                                }
                            }
                            .padding(.horizontal, margin)
                        }

                        // Top Artists shelf
                        if !stats.topArtists.isEmpty {
                            Shelf(
                                tr("Top Artists"),
                                symbol: "person",
                                iconShape: "cookie12",
                                items: stats.topArtists
                            ) { index, entry in
                                let card = entry.card
                                let hasCard = !(card?.id ?? "").isEmpty
                                MediaCard(
                                    artworkURL: entry.artworkURL,
                                    placeholderSymbol: "person",
                                    title: "\(index + 1). \(entry.name)",
                                    subtitle: amount(plays: entry.plays, listenedMs: entry.listenedMs),
                                    circular: true,
                                    badgeSymbol: hasCard ? "chevron_right" : "person",
                                    titleLines: 1,
                                    cardID: card?.id ?? entry.id,
                                    launchesHero: hasCard
                                ) {
                                    if let card, !card.id.isEmpty {
                                        ui.open(.artist(card))
                                    }
                                }
                            }
                        }

                        // Top Albums shelf
                        if !stats.topAlbums.isEmpty {
                            Shelf(
                                tr("Top Albums"),
                                symbol: "album",
                                iconShape: "sunny",
                                items: stats.topAlbums
                            ) { index, entry in
                                let card = entry.card
                                let hasCard = !(card?.id ?? "").isEmpty
                                let sub = Format.joined(
                                    [amount(plays: entry.plays, listenedMs: entry.listenedMs), entry.subtitle],
                                    " · "
                                )
                                MediaCard(
                                    artworkURL: entry.artworkURL,
                                    placeholderSymbol: "album",
                                    title: "\(index + 1). \(entry.name)",
                                    subtitle: sub,
                                    badgeSymbol: hasCard ? "chevron_right" : "album",
                                    cardID: card?.id ?? entry.id,
                                    launchesHero: hasCard
                                ) {
                                    if let card, !card.id.isEmpty {
                                        ui.open(.album(card))
                                    }
                                }
                            }
                        }

                        // Top Genres
                        if !stats.topGenres.isEmpty {
                            StatsSectionCard(
                                title: tr("Top Genres"),
                                symbol: "sell",
                                iconShape: "clover8"
                            ) {
                                FlowLayout(spacing: 8) {
                                    ForEach(Array(stats.topGenres.prefix(24).enumerated()), id: \.element.id) { index, genre in
                                        let playTip = genre.plays > 0
                                            ? (genre.plays == 1 ? tr("%n play", n: genre.plays) : tr("%n plays", n: genre.plays)) + " · "
                                            : ""
                                        StatsGenreChip(
                                            name: genre.name,
                                            share: genre.share,
                                            topThree: index < 3,
                                            tooltip: playTip + tr("search for it")
                                        ) {
                                            openGenre(genre.name)
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, margin)
                        }

                        // By Hour & By Weekday
                        if stats.hasData {
                            let hourCard = StatsSectionCard(
                                title: tr("By Hour"),
                                symbol: "schedule",
                                iconShape: "cookie6",
                                note: stats.peakHour >= 0 ? tr("Most active around %1", hourName(stats.peakHour)) : ""
                            ) {
                                BarChart(
                                    values: stats.hourly,
                                    labels: hourNames,
                                    labelEvery: 6,
                                    unit: tr("plays")
                                )
                            }

                            let weekdayCard = StatsSectionCard(
                                title: tr("By Weekday"),
                                symbol: "calendar_month",
                                iconShape: "pentagon",
                                note: busiestWeekdayNote
                            ) {
                                BarChart(
                                    values: stats.weekdays,
                                    labels: weekdayNames,
                                    unit: tr("plays")
                                )
                            }

                            Group {
                                if wide {
                                    HStack(alignment: .top, spacing: 16) {
                                        hourCard
                                        weekdayCard
                                    }
                                } else {
                                    VStack(spacing: 16) {
                                        hourCard
                                        weekdayCard
                                    }
                                }
                            }
                            .padding(.horizontal, margin)
                        }

                        // Listening Calendar
                        if stats.calendarTotal > 0 {
                            StatsSectionCard(
                                title: tr("Listening Calendar"),
                                symbol: "calendar_month",
                                iconShape: "squircle",
                                note: tr("%n plays in the last year", n: stats.calendarTotal)
                            ) {
                                CalendarHeatmap(
                                    weeks: stats.calendarWeeks,
                                    months: stats.calendarMonths,
                                    maximum: stats.calendarMax
                                )
                            }
                            .padding(.horizontal, margin)
                        }

                        // Recently Played
                        if !stats.recent.isEmpty {
                            StatsSectionCard(
                                title: tr("Recently Played"),
                                symbol: "history",
                                iconShape: "clamShell"
                            ) {
                                ForEach(Array(stats.recent.enumerated()), id: \.element.id) { index, entry in
                                    RankRow(
                                        rank: index + 1,
                                        rankLabel: ago(entry.at),
                                        detail: Format.playbackTime(entry.listenedMs),
                                        name: entry.name,
                                        subtitle: entry.subtitle,
                                        artworkURL: entry.artworkURL,
                                        current: app.player.hasSong && entry.track?.id == app.player.current?.id,
                                        menuEntries: entry.track.map { track in
                                            { SongOptionsMenu.entries(for: track, app: app, ui: ui) }
                                        }
                                    ) {
                                        let playlist = stats.recentSongs
                                        if !playlist.isEmpty {
                                            app.player.play(playlist, at: min(index, playlist.count - 1))
                                        } else if let track = entry.track {
                                            app.player.playSong(track)
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, margin)
                        }
                    }
                }
                .padding(.top, Appearance.sizes.topBarHeight + 24)
                .padding(.bottom, Appearance.sizes.playerBarClearance)
                .background {
                    GeometryReader { geo in
                        let minY = geo.frame(in: .named("statsScroll")).minY
                        Color.clear
                            .preference(key: PageScrolledKey.self, value: minY < -8)
                    }
                }
            }
            .overscrollStretch()
        }
        .coordinateSpace(name: "statsScroll")
        .offeredWidth { containerWidth = $0 }
        .sheet(isPresented: Binding(get: { exportURL != nil }, set: { if !$0 { exportURL = nil } })) {
            if let url = exportURL {
                ActivityShareSheet(items: [url])
            }
        }
    }
}

private struct StatsGenreChip: View {
    let name: String
    let share: Double
    let topThree: Bool
    let tooltip: String
    let action: () -> Void

    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still
    @State private var hovered = false
    @State private var pressed = false

    private var reduced: Bool {
        still.performance || still.reduceMotion
    }

    var body: some View {
        let chipHeight = 36 + round(8 * share)
        let baseOpacity = 0.08 + 0.32 * share
        let fillOpacity = min(0.55, baseOpacity + (pressed ? 0.12 : (hovered ? 0.06 : 0)))

        Button {
            TouchTracker.shared.press(action)
        } label: {
            StyledText(
                name,
                size: topThree ? Appearance.fontSize.normal : Appearance.fontSize.smallie,
                weight: topThree ? .bold : .medium,
                color: colors.onSurface,
                lines: 1
            )
            .padding(.horizontal, 14)
            .frame(height: chipHeight)
            .background(
                Capsule(style: .circular)
                    .fill(colors.primary.opacity(fillOpacity))
                    .animation(still.performance ? nil : .easeOut(duration: 0.12), value: pressed)
                    .animation(still.performance ? nil : .easeOut(duration: 0.12), value: hovered)
            )
            .overlay(
                Capsule(style: .circular).strokeBorder(
                    colors.primary.opacity(topThree ? 0.5 : 0),
                    lineWidth: topThree ? 1 : 0
                )
            )
            .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(PlainPressStyle(pressed: $pressed))
        .scaleEffect((pressed && !reduced) ? 0.94 : 1)
        .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: pressed)
        .onHover { hovered = $0 }
        .help(tooltip)
        .accessibilityLabel(name)
    }
}

struct StatsSectionCard<Content: View>: View {
    let title: String
    let symbol: String
    var iconShape: String = "cookie9"
    var note: String = ""
    @ViewBuilder let content: () -> Content

    @Environment(\.scheme) private var colors: MaterialScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ShapeIcon(symbol, shape: iconShape, size: 32, iconSize: 18)
                // the note gives way, never the title
                StyledText(title, size: Appearance.fontSize.larger, weight: .bold, lines: 1)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                if !note.isEmpty {
                    StyledText(
                        note,
                        size: Appearance.fontSize.smaller,
                        color: colors.onSurfaceVariant,
                        lines: 1
                    )
                    .multilineTextAlignment(.trailing)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                content()
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .circular)
                .fill(colors.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .circular)
                .strokeBorder(colors.onSurface.opacity(0.08), lineWidth: 0.75)
        )
    }
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
