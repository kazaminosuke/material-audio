// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Local Tracks: every music file of the person's own, from the folders and
/// files they added (`LocalFiles`), with what each file's own tags say about it
/// (qml/views/LocalTracksView.qml).
struct LocalTracksView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors: MaterialScheme
    @State private var folderPickerPresented = false
    @State private var filePickerPresented = false

    init() {}

    var body: some View {
        let localFiles = app.localFiles
        let songs = localFiles.songs
        let totalMs = songs.reduce(0) { $0 + max(0, $1.durationMs) }
        let sources = localFiles.sources
        let description: String = if sources.count == 1 {
            sources[0].name
        } else if sources.count > 1 {
            "\(sources.count)" + tr(" folders and files")
        } else {
            ""
        }
        let context = PlayContext(id: "local", name: tr("Local Tracks"))

        SongListPage(
            songs: songs,
            context: context,
            loading: localFiles.scanning && songs.isEmpty,
            loadingText: tr("Looking through your music…"),
            showsEmpty: songs.isEmpty,
            emptySymbol: "folder_open",
            emptyTitle: sources.isEmpty ? tr("No Local Files Yet") : tr("No Music Found"),
            emptyDescription: sources.isEmpty
                ? tr("Add a folder of music, or drag files in from another app.")
                : tr("The folders you added hold no music Material Audio can play.")
        ) {
            CollectionHero(
                kind: "LOCAL FILES",
                title: tr("Local Tracks"),
                description: description,
                facts: Format.joined([Format.songCount(songs.count), Format.totalDuration(totalMs)], "  •  ")
            ) {
                ZStack {
                    RoundedRectangle(cornerRadius: Appearance.sizes.artworkRadius, style: .circular)
                        .fill(
                            LinearGradient(
                                colors: [colors.tertiaryContainer, colors.primaryContainer],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    Symbol("folder_open", size: 96, fill: 1, color: colors.onPrimaryContainer)
                }
            } actions: {
                HeroButton(
                    text: tr("Play"),
                    symbol: "play_arrow",
                    wavy: true,
                    burst: "play",
                    asWideAs: [HeroButtonWords(text: tr("Play"), extra: 28), HeroButtonWords(text: tr("Shuffle"))]
                ) {
                    app.player.play(songs, at: 0, from: context)
                }
                .disabled(songs.isEmpty)

                // Play's twin in the primary's softer tone
                HeroButton(
                    text: tr("Shuffle"),
                    symbol: "shuffle",
                    wavy: true,
                    burst: "play",
                    asWideAs: [HeroButtonWords(text: tr("Play"), extra: 28), HeroButtonWords(text: tr("Shuffle"))],
                    background: colors.primaryContainer,
                    hoverBackground: colors.primaryContainerHover,
                    rippleColor: colors.primaryContainerActive,
                    labelColor: colors.onPrimaryContainer
                ) {
                    app.player.shufflePlay(songs, from: context)
                }
                .disabled(songs.isEmpty)

                HeroButton(
                    text: tr("Add Folder"),
                    variant: .outlined,
                    symbol: "create_new_folder"
                ) {
                    folderPickerPresented = true
                }

                LocalRescanButton(
                    enabled: !sources.isEmpty && !localFiles.scanning,
                    action: { localFiles.rescan() }
                )
            }
        }
        .musicPicker(
            folderPresented: $folderPickerPresented,
            filesPresented: $filePickerPresented,
            playlistID: nil
        )
    }
}

private struct LocalRescanButton: View {
    let enabled: Bool
    let action: () -> Void

    @Environment(\.heroActionsMetrics) private var metrics

    var body: some View {
        IconButton(
            "refresh",
            label: tr("Look Again"),
            size: metrics.actionSize,
            action: action
        )
        .disabled(!enabled)
    }
}
