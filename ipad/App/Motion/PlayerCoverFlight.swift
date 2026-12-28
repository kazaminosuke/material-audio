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
struct PlayerCoverFlight: View, Animatable {
    @Environment(AppModel.self) private var app

    let from: PlayerCoverSpot
    let to: PlayerCoverSpot
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private func between(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: UiState.space).origin
            let width = max(1, between(from.frame.width, to.frame.width))
            let height = max(1, between(from.frame.height, to.frame.height))
            let edge = max(1, min(width, height))
            let corner = max(0, min(edge / 2, between(from.radius, to.radius)))
            let midX = between(from.frame.midX, to.frame.midX) - origin.x
            let midY = between(from.frame.midY, to.frame.midY) - origin.y
            let small = max(1, min(from.frame.width, to.frame.width))
            let large = max(small, max(from.frame.width, to.frame.width))
            // the two sizes the covers are decoded at already, scaled
            ZStack(alignment: .topLeading) {
                face(small, width: width, height: height)
                face(large, width: width, height: height)
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .circular))
            .position(x: midX, y: midY)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func face(_ size: CGFloat, width: CGFloat, height: CGFloat) -> some View {
        let scaleX: CGFloat = width / size
        let scaleY: CGFloat = height / size
        return ArtworkImage(
            app.player.current?.artworkURL,
            radius: 0,
            fallbackKey: app.player.current?.id ?? "",
            fades: false
        )
        .frame(width: size, height: size)
        .scaleEffect(x: scaleX, y: scaleY, anchor: .topLeading)
        .frame(width: width, height: height, alignment: .topLeading)
    }
}
