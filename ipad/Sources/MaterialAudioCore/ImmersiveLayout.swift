// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Sizes the immersive player from its window (src/playback/ImmersiveLayout).
/// The spectrum's room is set aside before the artwork is sized, so a short
/// window never pushes the bars off the bottom.
struct ImmersiveLayout: Equatable {
    static let topBarHeight = 70.0
    static let bottomPadding = 18.0

    var windowWidth = 0.0
    var windowHeight = 0.0
    var showsSpectrum = true
    var showsPanel = false
    var circular = false
    /// When true, the spectrum renders in a bottom background/overlay layer
    /// behind the main content and does not consume vertical layout budget.
    var spectrumOverlaid = false

    var spectrumHeight: Double {
        guard showsSpectrum else { return 0 }
        return spectrumOverlaid
            ? min(180, max(96, windowHeight * 0.22))
            : min(150, max(72, windowHeight * 0.17))
    }
    var spectrumSpacing: Double { (showsSpectrum && !spectrumOverlaid) ? 16 : 0 }
    var contentHeight: Double {
        let reservedSpectrum = spectrumOverlaid ? 0 : (spectrumHeight + spectrumSpacing)
        return max(0, windowHeight - Self.topBarHeight - Self.bottomPadding - reservedSpectrum)
    }
    var compactSpacing: Bool { contentHeight < 460 }
    var contentSpacing: Double { compactSpacing ? 12 : 20 }
    /// how much larger a large window draws everything
    var scale: Double { min(max(min(windowWidth / 1440, windowHeight / 900), 1), 1.6) }
    var titleHeight: Double { compactSpacing ? 64 : 72 * scale }
    var titleFontSize: Double { compactSpacing ? 26 : 30 * scale }
    /// What goes under the artwork: two title lines, artist and album,
    /// progress, transport, and their gaps. The PC has its volume there as
    /// well, 30 tall and one more gap.
    var chromeHeight: Double { compactSpacing ? 274 - 42 : 246 - 50 + titleHeight }

    var artworkSize: Double {
        let (widthShare, heightShare) = switch (showsPanel, circular) {
        case (true, true): (0.34, 0.42)
        case (true, false): (0.27, 0.38)
        case (false, true): (0.48, 0.5)
        case (false, false): (0.38, 0.44)
        }
        return max(0, min((circular ? 500 : 380) * scale, windowWidth * widthShare, windowHeight * heightShare,
                          contentHeight - chromeHeight))
    }
}
