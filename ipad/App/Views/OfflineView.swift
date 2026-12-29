// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The songs kept on this iPad to be played offline: those kept by hand, those
/// heard again and again, and what is on its way (qml/views/OfflineView.qml).
struct OfflineView: View {
    enum Section: Int { case manual, automatic, downloads }

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme

    @State private var section = Section.manual

    init() {}

    var body: some View {
        let offline = app.offline
        let downloads = section == .downloads
        let songs = switch section {
        case .manual: offline.pinned
        case .automatic: offline.smart
        case .downloads: offline.queued
        }
        let bytes = section == .manual ? offline.pinnedBytes : offline.smartBytes
        let context = PlayContext(id: "offline", name: tr("Offline"))

        SongListPage(
            songs: songs,
            context: context,
            showsEmpty: songs.isEmpty,
            emptySymbol: "download",
            emptyTitle: !offline.problem.isEmpty ? tr("Offline Songs Are Unavailable")
                : downloads ? tr("No Downloads") : tr("No Offline Songs"),
            emptyDescription: emptyDescription
        ) {
            CollectionHero(
                kind: "OFFLINE",
                title: tr("Offline"),
                description: downloads && !offline.waitingFor.isEmpty ? offline.waitingFor
                    : tr("Saved on this iPad with their covers and lyrics. They play without a connection."),
                facts: Format.joined([Format.songCount(songs.count), downloads ? "" : Format.fileSize(bytes)], "  •  ")
            ) {
                ZStack {
                    RoundedRectangle(cornerRadius: Appearance.sizes.artworkRadius, style: .circular)
                        .fill(
                            LinearGradient(
                                colors: [colors.primary, colors.tertiary],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    Symbol("offline_pin", size: 96, fill: 1, color: colors.onPrimary)
                }
            } actions: {
                if downloads {
                    OfflineButton(songs: songs)
                } else {
                    HeroButton(text: tr("Play"), symbol: "play_arrow", wavy: true, burst: "play") {
                        app.player.playInOrder(songs, from: context)
                    }
                    .disabled(songs.isEmpty)

                    HeroButton(text: tr("Shuffle"), variant: .tonal, symbol: "shuffle") {
                        app.player.shufflePlay(songs, from: context)
                    }
                    .disabled(songs.isEmpty)

                    HeroButton(text: tr("Remove All"), variant: .tonal, symbol: "delete") {
                        ui.dialog = .removeOffline(section == .manual ? .pinned : .smart)
                    }
                    .disabled(songs.isEmpty)
                }
            }

            SegmentedControl(
                [
                    Segment(text: tr("Saved by You"), symbol: "offline_pin"),
                    Segment(text: tr("Automatic"), symbol: "offline_bolt"),
                    Segment(text: tr("Downloads"), symbol: "download"),
                ],
                current: section.rawValue
            ) { section = Section(rawValue: $0) ?? .manual }
                .padding(.horizontal, Appearance.sizes.pageMargin)
                .padding(.bottom, 16)
        }
    }

    private var emptyDescription: String {
        if !app.offline.problem.isEmpty { return app.offline.problem }
        switch section {
        case .manual: return tr("Choose Save Offline in the menu of a song, or on an album, playlist or podcast page.")
        case .automatic:
            return app.settings.offlineSmart ? tr("Songs you play again and again are saved here by themselves.")
                : tr("Smart saving is off. Turn it on in Settings.")
        case .downloads: return tr("Songs on their way to this iPad appear here.")
        }
    }
}
