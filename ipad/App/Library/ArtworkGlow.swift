// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Two soft, offset shadows in a cover's own colours behind its artwork
/// (qml/library/ArtworkGlow.qml).
struct ArtworkGlow: View {
    var source: String?
    var intensity: Double
    var glowRadius: CGFloat
    var cornerRadius: CGFloat
    var circular: Bool
    var primary: Color?
    var secondary: Color?

    init(
        source: String? = nil,
        intensity: Double = 0.22,
        glowRadius: CGFloat = 24,
        cornerRadius: CGFloat = Appearance.sizes.artworkRadius,
        circular: Bool = false,
        primary: Color? = nil,
        secondary: Color? = nil
    ) {
        self.source = source
        self.intensity = intensity
        self.glowRadius = glowRadius
        self.cornerRadius = cornerRadius
        self.circular = circular
        self.primary = primary
        self.secondary = secondary
    }

    @Environment(\.scheme) private var colors: MaterialScheme
    @State private var loadedPrimary: Color?
    @State private var loadedSecondary: Color?

    private var effectivePrimary: Color {
        primary ?? loadedPrimary ?? colors.primary
    }

    private var effectiveSecondary: Color {
        secondary ?? loadedSecondary ?? colors.secondary
    }

    var body: some View {
        GeometryReader { geo in
            let r = circular ? geo.size.width / 2 : cornerRadius
            Color.clear
                .softShadow(
                    radius: r,
                    blur: glowRadius,
                    x: -0.22 * glowRadius,
                    y: 0.12 * glowRadius,
                    color: effectivePrimary.opacity(intensity)
                )
                .softShadow(
                    radius: r,
                    blur: glowRadius * 0.82,
                    x: 0.24 * glowRadius,
                    y: -0.08 * glowRadius,
                    color: effectiveSecondary.opacity(intensity * 0.72)
                )
        }
        .allowsHitTesting(false)
        .task(id: source) {
            guard primary == nil || secondary == nil,
                  let source, !source.isEmpty else {
                loadedPrimary = nil
                loadedSecondary = nil
                return
            }
            if let palette = await ArtworkPalette.colors(for: source) {
                loadedPrimary = palette.primary
                loadedSecondary = palette.secondary
            } else {
                loadedPrimary = nil
                loadedSecondary = nil
            }
        }
    }
}
