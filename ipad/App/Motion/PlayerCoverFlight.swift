// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Shared cover flying between the mini player bar and the immersive player
/// (`qml/motion/PlayerCoverFlight.qml`).
struct PlayerCoverFlight: View {
    @Environment(\.stillness) private var still

    var artworkURL: String?
    var departure: CGRect
    var landing: CGRect
    var startRadius: CGFloat
    var endRadius: CGFloat
    var durationMs: Int = 440
    var hold: Bool = false
    @Binding var flying: Bool

    @State private var progress: CGFloat = 0

    private var edge: CGFloat {
        max(1, departure.width + (landing.width - departure.width) * progress)
    }

    private var corner: CGFloat {
        max(0, min(edge / 2, startRadius + (endRadius - startRadius) * progress))
    }

    private var currentBox: CGRect {
        CGRect(
            x: departure.minX + (landing.minX - departure.minX) * progress,
            y: departure.minY + (landing.minY - departure.minY) * progress,
            width: edge,
            height: edge
        )
    }

    private var thumbnailSize: CGFloat { max(1, min(departure.width, landing.width)) }
    private var fullSize: CGFloat { max(1, max(departure.width, landing.width)) }

    var body: some View {
        Group {
            if flying, !still.reduceMotion, !still.performance, departure.width > 0, landing.width > 0 {
                let thumbScale = edge / thumbnailSize
                let fullScale = edge / fullSize
                ZStack(alignment: .topLeading) {
                    ArtworkImage(
                        artworkURL,
                        radius: corner / max(0.01, thumbScale),
                        fades: false
                    )
                    .frame(width: thumbnailSize, height: thumbnailSize)
                    .scaleEffect(thumbScale, anchor: .topLeading)

                    if fullSize > thumbnailSize {
                        ArtworkImage(
                            artworkURL,
                            radius: corner / max(0.01, fullScale),
                            fades: false
                        )
                        .frame(width: fullSize, height: fullSize)
                        .scaleEffect(fullScale, anchor: .topLeading)
                    }
                }
                .frame(width: edge, height: edge, alignment: .topLeading)
                .position(x: currentBox.midX, y: currentBox.midY)
                .allowsHitTesting(false)
            }
        }
        .onChange(of: flying) { _, active in
            guard active else {
                progress = 0
                return
            }
            guard !still.reduceMotion, !still.performance else {
                flying = false
                return
            }
            progress = 0
            let seconds = Double(durationMs) / 1000.0
            Motion.run(Motion.expressiveDefaultSpatial(seconds), still: still) {
                progress = 1
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(durationMs))
                if !hold { flying = false }
            }
        }
        .onChange(of: hold) { _, isHeld in
            if flying && !isHeld && progress >= 1 {
                flying = false
            }
        }
        .onChange(of: still.reduceMotion) { _, reduced in
            if reduced { flying = false }
        }
    }
}
