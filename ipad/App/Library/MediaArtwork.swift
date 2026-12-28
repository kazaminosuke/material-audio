// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A card's artwork: on hover it lifts a little, its shadow deepens and a round
/// badge fades in. The playing item gets an outline (qml/library/MediaArtwork.qml).
struct MediaArtwork: View {
    let source: String?
    var placeholderSymbol: String
    var fallbackKey: String
    var radius: CGFloat
    var circular: Bool
    var badgeSymbol: String
    var current: Bool
    var hovered: Bool
    var pressed: Bool
    /// The cover's edge turns to scallops, springing in.
    var wavy: Bool
    var cardID: String

    init(
        source: String?,
        placeholderSymbol: String = "music_note",
        fallbackKey: String = "",
        radius: CGFloat = Appearance.sizes.artworkRadius,
        circular: Bool = false,
        badgeSymbol: String = "arrow_forward",
        current: Bool = false,
        hovered: Bool = false,
        pressed: Bool = false,
        wavy: Bool = false,
        cardID: String = ""
    ) {
        self.source = source
        self.placeholderSymbol = placeholderSymbol
        self.fallbackKey = fallbackKey
        self.radius = radius
        self.circular = circular
        self.badgeSymbol = badgeSymbol
        self.current = current
        self.hovered = hovered
        self.pressed = pressed
        self.wavy = wavy
        self.cardID = cardID
    }

    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still

    private var effectiveFallbackKey: String {
        if !fallbackKey.isEmpty { return fallbackKey }
        if let source, !source.isEmpty { return source }
        return placeholderSymbol
    }

    private var hiddenForHeroReturn: Bool {
        guard let hero = ui.hero, hero.returning, !cardID.isEmpty else { return false }
        return hero.card == cardID
    }

    var body: some View {
        let engaged = hovered || pressed

        GeometryReader { geo in
            let effectiveRadius = circular ? geo.size.width / 2 : radius

            ZStack(alignment: .bottomTrailing) {
                ArtworkImage(
                    source,
                    radius: radius,
                    circular: circular,
                    placeholder: placeholderSymbol,
                    fallbackKey: effectiveFallbackKey,
                    crop: circular,
                    squiggle: true,
                    squiggleTurning: engaged,
                    border: false,
                    waviness: wavy && !circular ? 3.5 : 0
                )
                .overlay {
                    if current {
                        if circular {
                            Circle().strokeBorder(colors.primary, lineWidth: 2)
                        } else {
                            RoundedRectangle(cornerRadius: radius, style: .circular)
                                .strokeBorder(colors.primary, lineWidth: 2)
                        }
                    }
                }
                .scaleEffect(hovered && !pressed ? 1.015 : 1)
                .opacity(hiddenForHeroReturn ? 0 : 1)
                .animation(still.performance ? nil : .easeOut(duration: 0.16), value: hovered)
                .animation(still.performance ? nil : .easeOut(duration: 0.16), value: pressed)
                .softShadow(
                    radius: effectiveRadius,
                    blur: hovered ? 13 : 7,
                    y: hovered ? 6 : 3,
                    color: Color.black.opacity(hovered ? 0.22 : 0.11)
                )

                ZStack {
                    Circle()
                        .fill(Color.black.opacity(0.58))
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
                    Symbol(badgeSymbol, size: 18, fill: 1, weight: 600, color: .white)
                }
                .frame(width: 34, height: 34)
                .padding(10)
                .opacity(engaged ? 1 : 0)
                .scaleEffect(engaged ? 1 : 0.82)
                .animation(still.performance ? nil : .easeOut(duration: 0.16), value: engaged)
                .allowsHitTesting(false)
            }
        }
    }
}
