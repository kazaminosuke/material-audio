// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The immersive player's song and controls in one strip for narrow widths where
/// a panel leaves no room beside it for the cover
/// (qml/immersive/ImmersiveMiniPlayer.qml).
struct ImmersiveMiniPlayer: View {
    @Environment(AppModel.self) private var app
    @Environment(PlayerStyle.self) private var playerStyle

    var coverInFlight: Bool
    var onArtworkRequested: () -> Void

    init(coverInFlight: Bool = false, onArtworkRequested: @escaping () -> Void = {}) {
        self.coverInFlight = coverInFlight
        self.onArtworkRequested = onArtworkRequested
    }

    var body: some View {
        VStack(spacing: 10) {
            SeekBar(
                activeColor: playerStyle.primary,
                trackColor: Color.white.opacity(0.2),
                showsPreview: true,
                followsCrossfade: true
            )
            .frame(height: 18)

            HStack(spacing: 14) {
                Button(action: onArtworkRequested) {
                    ArtworkImage(
                        app.player.current?.artworkURL,
                        radius: 12,
                        fallbackKey: app.player.current?.id ?? "",
                        crossfade: true
                    )
                    .frame(width: 48, height: 48)
                    .opacity(coverInFlight ? 0 : 1)
                    .playerCoverSpot(.strip, radius: 12)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Artwork"))

                VStack(alignment: .leading, spacing: 2) {
                    ScrollingText(
                        text: app.player.current?.title ?? "",
                        color: .white,
                        size: Appearance.fontSize.normal,
                        weight: .bold,
                        alignment: .leading
                    )
                    ScrollingText(
                        text: app.player.current?.artist ?? "",
                        color: Color.white.opacity(0.62),
                        size: Appearance.fontSize.smallie,
                        alignment: .leading
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .songSwipe(travel: 80)

                HStack(spacing: 8) {
                    TransportButton(
                        "skip_previous",
                        label: tr("Previous song"),
                        effect: .nudgeLeft,
                        size: 40,
                        iconSize: 28,
                        alwaysFilled: true,
                        color: .white,
                        hoverBackground: Color.white.opacity(0.1)
                    ) {
                        app.player.skipBackward()
                    }
                    .disabled(!app.player.canSkipBackward)

                    PlayButton(
                        size: 48,
                        playing: app.player.playing,
                        color: .white,
                        hoverColor: Color(white: 0.925),
                        iconColor: .black
                    ) {
                        app.player.togglePlayback()
                    }

                    TransportButton(
                        "skip_next",
                        label: tr("Next song"),
                        effect: .nudgeRight,
                        size: 40,
                        iconSize: 28,
                        alwaysFilled: true,
                        color: .white,
                        hoverBackground: Color.white.opacity(0.1)
                    ) {
                        app.player.skipForward()
                    }
                    .disabled(!app.player.canSkipForward)
                }
            }
        }
        .frame(height: 80, alignment: .top)
    }
}
