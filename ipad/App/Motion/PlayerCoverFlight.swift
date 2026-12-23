// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Where a player shows its cover, in the root's coordinates.
struct PlayerCoverSpot: Equatable, Sendable {
    enum Place: Hashable, Sendable { case bar, strip, artwork }

    var frame: CGRect
    var radius: CGFloat
}

struct PlayerCoverKey: PreferenceKey {
    static let defaultValue: [PlayerCoverSpot.Place: PlayerCoverSpot] = [:]
    static func reduce(value: inout [PlayerCoverSpot.Place: PlayerCoverSpot],
                       nextValue: () -> [PlayerCoverSpot.Place: PlayerCoverSpot]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    /// Tells the flights where this cover is.
    func playerCoverSpot(_ place: PlayerCoverSpot.Place, radius: CGFloat) -> some View {
        background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: PlayerCoverKey.self,
                    value: [place: PlayerCoverSpot(frame: geo.frame(in: UiState.space), radius: radius)]
                )
            }
        )
    }
}

/// The cover shared by a player strip and its expanded view
/// (qml/motion/PlayerCoverFlight.qml). The owner animates `progress` from 0 at
/// `from` to 1 at `to`, and hides both covers meanwhile; turned round halfway,
/// it flies back from where it is.
struct PlayerCoverFlight: View {
    @Environment(AppModel.self) private var app

    let from: PlayerCoverSpot
    let to: PlayerCoverSpot
    let progress: CGFloat

    private func between(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: UiState.space).origin
            let edge = max(1, between(from.frame.width, to.frame.width))
            let corner = max(0, min(edge / 2, between(from.radius, to.radius)))
            let x = between(from.frame.minX, to.frame.minX) - origin.x
            let y = between(from.frame.minY, to.frame.minY) - origin.y
            let small = max(1, min(from.frame.width, to.frame.width))
            let large = max(small, max(from.frame.width, to.frame.width))
            // the two sizes the covers are decoded at already, scaled
            ZStack(alignment: .topLeading) {
                face(small, edge: edge, corner: corner)
                face(large, edge: edge, corner: corner)
            }
            .frame(width: edge, height: edge, alignment: .topLeading)
            .position(x: x + edge / 2, y: y + edge / 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func face(_ size: CGFloat, edge: CGFloat, corner: CGFloat) -> some View {
        let scale: CGFloat = edge / size
        return ArtworkImage(
            app.player.current?.artworkURL,
            radius: corner / scale,
            fallbackKey: app.player.current?.id ?? "",
            fades: false
        )
        .frame(width: size, height: size)
        .scaleEffect(scale, anchor: .topLeading)
        .frame(width: edge, height: edge, alignment: .topLeading)
    }
}
