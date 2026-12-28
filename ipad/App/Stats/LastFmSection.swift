// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// What the person's Last.fm account has heard, here, on the PC and anywhere
/// else that scrobbles to it (qml/stats/LastFmSection.qml). When not connected,
/// explains how connecting Last.fm unifies PC and iPad listening history.
struct LastFmSection: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors
    @Environment(\.openURL) private var openURL

    let width: CGFloat

    var body: some View {
        Group {
            if app.lastFm.connected {
                VStack(alignment: .leading, spacing: 24) {
                    if !app.lastFm.statsProblem.isEmpty {
                        StyledText(app.lastFm.statsProblem, color: colors.error, lines: nil)
                    }
                    if app.lastFm.needsReconnect {
                        reconnectCard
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
                    } else if app.lastFm.statsLoading {
                        VStack(spacing: 12) {
                            LoadingSpinner()
                            StyledText(
                                tr("Counting your plays…"),
                                color: colors.onSurfaceVariant,
                                lines: 1
                            )
                        }
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 200)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                connectCard
            }
        }
        .task(id: app.lastFm.connected) {
            if app.lastFm.connected {
                await app.lastFm.loadStats()
            }
        }
    }

    private var connectCard: some View {
        StatsSectionCard(
            title: tr("Connect Last.fm"),
            symbol: "graphic_eq",
            iconShape: "burst"
        ) {
            VStack(alignment: .leading, spacing: 14) {
                StyledText(
                    tr("Connect your Last.fm account to bring together listening history from your PC and this iPad, and see your combined stats here."),
                    color: colors.onSurfaceVariant,
                    lines: nil
                )
                TextButton(
                    tr("Open Last.fm Settings"),
                    variant: .filled,
                    symbol: "settings"
                ) {
                    ui.openSettings("account")
                }
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
    }

    private var reconnectCard: some View {
        StatsSectionCard(
            title: tr("Connect Again"),
            symbol: "graphic_eq",
            iconShape: "burst"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                StyledText(
                    tr("Last.fm no longer accepts this sign-in. Connect again. Plays are kept until then."),
                    color: colors.onSurfaceVariant,
                    lines: nil
                )
                TextButton(
                    tr("Open Last.fm Settings"),
                    variant: .tonal,
                    symbol: "settings"
                ) {
                    ui.openSettings("account")
                }
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
    }

    private func figure(_ value: Int) -> String { value.formatted(.number.locale(Strings.locale)) }

    private func totals(_ stats: LastFmStats) -> some View {
        let hasPeriodPlays = stats.period != LastFmPeriod.overall.rawValue && stats.plays != nil
        let columns = width >= 900 ? 5 : width >= 560 ? 3 : 2
        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: columns),
            spacing: 12
        ) {
            // hidden together with the recent plays by a setting on last.fm
            if hasPeriodPlays, let plays = stats.plays {
                StatTile(
                    value: figure(plays),
                    label: tr("Plays in this period"),
                    symbol: "play_arrow",
                    accent: true,
                    trigger: app.lastFm.period,
                    animationIndex: 0
                )
            }
            StatTile(
                value: figure(stats.total),
                label: tr("Plays in all"),
                symbol: "graphic_eq",
                iconShape: "sunny",
                trigger: app.lastFm.period,
                animationIndex: hasPeriodPlays ? 1 : 0
            )
            StatTile(
                value: figure(stats.trackCount),
                label: tr("Songs"),
                symbol: "music_note",
                iconShape: "heart",
                trigger: app.lastFm.period,
                animationIndex: hasPeriodPlays ? 2 : 1
            )
            StatTile(
                value: figure(stats.artistCount),
                label: tr("Artists"),
                symbol: "person",
                iconShape: "cookie12",
                trigger: app.lastFm.period,
                animationIndex: hasPeriodPlays ? 3 : 2
            )
            StatTile(
                value: figure(stats.albumCount),
                label: tr("Albums"),
                symbol: "album",
                iconShape: "flower",
                trigger: app.lastFm.period,
                animationIndex: hasPeriodPlays ? 4 : 3
            )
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
                    .id("\(index)|\(entry.url)|\(entry.name)|\(entry.artist)")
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
