// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// What the person's Last.fm account has heard, here, on the PC and anywhere
/// else that scrobbles to it (qml/stats/LastFmSection.qml). Nothing without a
/// connected account.
struct LastFmSection: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors
    @Environment(\.openURL) private var openURL

    let width: CGFloat

    var body: some View {
        if app.lastFm.connected {
            VStack(alignment: .leading, spacing: 16) {
                heading
                controls
                if !app.lastFm.statsProblem.isEmpty {
                    StyledText(app.lastFm.statsProblem, color: colors.error, lines: nil)
                }
                if let stats = app.lastFm.stats {
                    totals(stats)
                    lists(stats)
                    if stats.recentHidden {
                        StyledText(
                            tr("Recent plays are hidden by your privacy settings on Last.fm."),
                            size: Appearance.fontSize.smaller,
                            color: colors.onSurfaceVariant,
                            lines: nil
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .task { await app.lastFm.loadStats() }
        }
    }

    private var since: String {
        guard let since = app.lastFm.stats?.since, since > 0 else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Strings.locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return " · " + tr("since %1", formatter.string(from: Date(timeIntervalSince1970: since)))
    }

    private var heading: some View {
        HStack(spacing: 12) {
            ShapeIcon("graphic_eq", shape: "burst", size: 40, iconSize: 22)
            VStack(alignment: .leading, spacing: 2) {
                StyledText("Last.fm", size: Appearance.fontSize.larger, weight: .bold, lines: 1)
                StyledText(app.lastFm.userName + since, color: colors.onSurfaceVariant, lines: 1)
            }
        }
    }

    private func name(_ period: LastFmPeriod) -> String {
        switch period {
        case .week: return tr("7 Days")
        case .month: return tr("1 Month")
        case .quarter: return tr("3 Months")
        case .half: return tr("6 Months")
        case .year: return tr("1 Year")
        case .overall: return tr("All Time")
        }
    }

    private var controls: some View {
        let periods = LastFmPeriod.allCases
        return FlowLayout(spacing: 12) {
            SegmentedControl(
                periods.map { Segment(text: name($0)) },
                current: periods.firstIndex(of: app.lastFm.period) ?? 0
            ) { index in
                Task { await app.lastFm.choose(periods[index]) }
            }
            IconButton("refresh", label: tr("Refresh")) {
                Task { await app.lastFm.loadStats(fresh: true) }
            }
            if app.lastFm.statsLoading {
                LoadingSpinner()
            }
        }
    }

    private func figure(_ value: Int) -> String { value.formatted(.number.locale(Strings.locale)) }

    private func totals(_ stats: LastFmStats) -> some View {
        let columns = width >= 900 ? 5 : width >= 560 ? 3 : 2
        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: columns),
            spacing: 12
        ) {
            // hidden together with the recent plays by a setting on last.fm
            if stats.period != LastFmPeriod.overall.rawValue, let plays = stats.plays {
                StatTile(value: figure(plays), label: tr("Plays in this period"), symbol: "play_arrow", accent: true)
            }
            StatTile(value: figure(stats.total), label: tr("Plays in all"), symbol: "graphic_eq", iconShape: "sunny")
            StatTile(value: figure(stats.trackCount), label: tr("Songs"), symbol: "music_note", iconShape: "heart")
            StatTile(value: figure(stats.artistCount), label: tr("Artists"), symbol: "person", iconShape: "cookie12")
            StatTile(value: figure(stats.albumCount), label: tr("Albums"), symbol: "album", iconShape: "flower")
        }
    }

    @ViewBuilder
    private func lists(_ stats: LastFmStats) -> some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 16, alignment: .top),
            count: width >= 860 ? 2 : 1
        )
        LazyVGrid(columns: columns, spacing: 16) {
            ranking(tr("Top Songs"), symbol: "music_note", iconShape: "heart", entries: stats.tracks)
            ranking(tr("Top Artists"), symbol: "person", iconShape: "cookie12", entries: stats.artists, circular: true)
            ranking(tr("Top Albums"), symbol: "album", iconShape: "sunny", entries: stats.albums)
            if !stats.recent.isEmpty {
                StatsSectionCard(title: tr("Recently Played"), symbol: "history", iconShape: "clamShell") {
                    ForEach(Array(stats.recent.prefix(10).enumerated()), id: \.offset) { index, entry in
                        RankRow(
                            rank: index + 1,
                            rankLabel: entry.playing ? "♪" : ago(entry.at),
                            detail: entry.playing ? tr("Playing now") : " ",
                            name: entry.name,
                            subtitle: entry.artist
                        ) { open(entry.url) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func ranking(
        _ title: String, symbol: String, iconShape: String, entries: [LastFmStats.Ranked], circular: Bool = false
    ) -> some View {
        if !entries.isEmpty {
            let most = Double(max(entries.first?.plays ?? 0, 1))
            StatsSectionCard(title: title, symbol: symbol, iconShape: iconShape) {
                ForEach(Array(entries.prefix(10).enumerated()), id: \.offset) { index, entry in
                    RankRow(
                        rank: index + 1,
                        name: entry.name,
                        subtitle: entry.artist,
                        plays: entry.plays,
                        share: Double(entry.plays) / most,
                        circular: circular,
                        placeholderSymbol: symbol
                    ) { open(entry.url) }
                }
            }
        }
    }

    private func open(_ address: String) {
        if let url = URL(string: address), url.scheme == "https" { openURL(url) }
    }

    private func ago(_ at: Double) -> String {
        let seconds = max(0, Date().timeIntervalSince1970 - at)
        if seconds < 60 { return tr("now") }
        if seconds < 3600 { return tr("%1m", Int(seconds / 60)) }
        if seconds < 86400 { return tr("%1h", Int(seconds / 3600)) }
        return tr("%1d", Int(seconds / 86400))
    }
}
