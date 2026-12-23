// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// How a visualizer lays out and moves its bars (src/render/SpectrumStyle.h).
struct SpectrumStyle: Equatable {
    enum Kind { case compact, immersive, ring, equalizer }
    enum Layout { case compact, mirrored, ascending }
    enum Alignment { case center, bottom }

    var layout = Layout.compact
    /// bars for compact and ascending layouts; per side for mirrored ones
    var count = 6
    var spacing: Float = 2.6
    var minimumHeight: Float = 3
    var baseLevel: Float = 0.08
    var levelScale: Float = 0.92
    var responseExponent: Float = 1
    var alignment = Alignment.center
    var inactiveOpacity = 0.45
    var glowOpacity = 0.32
    var glowRadius = 2.0
    /// from the first colour to the second and back, rather than along the row
    var symmetricGradient = false
    /// release time constant, seconds
    var animationDuration: Float = 0.075
    /// rise time constant: a hit has to land before the next poll retargets it
    var riseDuration: Float = 0.025
    /// how much of its range a bar loses away from the bass end
    var bassRangeFalloff: Float = 0
    var radial = false
    /// of a ring, as a fraction of half its item
    static let innerRadiusRatio = 0.66
    static let gapRatio = 0.032
    /// the field behind the bars, following their tips; 0 draws none
    var haloOpacity = 0.0
    /// the halo's soft edge, as a fraction of a ring's radius or a row's height
    var haloBlur = 0.035
    var drawsBars = true

    var barCount: Int { layout == .mirrored ? count * 2 : count }
    var drawsHalo: Bool { haloOpacity > 0 && (radial || alignment == .bottom) }

    /// How far bar `index` of the row is from the first colour to the second.
    func gradient(at index: Int) -> Double {
        let linear = barCount <= 1 ? 0 : Double(index) / Double(barCount - 1)
        return symmetricGradient ? 1 - abs(linear * 2 - 1) : linear
    }

    static func compact(height: Double) -> SpectrumStyle {
        var style = SpectrumStyle()
        style.minimumHeight = min(4, max(2, Float(height) * 0.2))
        return style
    }

    static var immersive: SpectrumStyle {
        var style = SpectrumStyle()
        style.layout = .mirrored
        style.count = 24
        style.spacing = 2.5
        style.minimumHeight = 3
        style.baseLevel = 0.02
        style.levelScale = 1.12
        style.responseExponent = 1.1
        style.alignment = .bottom
        style.inactiveOpacity = 0.4
        style.glowOpacity = 0.48
        style.glowRadius = 5
        style.symmetricGradient = true
        style.animationDuration = 0.045
        style.bassRangeFalloff = 0.12
        style.riseDuration = 0.016
        return style
    }

    /// The immersive band as one row, bass on the left.
    static var continuous: SpectrumStyle {
        var style = immersive
        style.layout = .ascending
        style.count = 48
        style.symmetricGradient = false
        return style
    }

    static var equalizer: SpectrumStyle {
        var style = immersive
        style.layout = .ascending
        style.count = 40
        style.glowOpacity = 0.85
        style.glowRadius = 9
        style.symmetricGradient = false
        return style
    }

    static var ring: SpectrumStyle {
        var style = immersive
        style.count = 36
        style.spacing = 2
        style.minimumHeight = 2
        style.glowOpacity = 0.5
        style.glowRadius = 4
        style.radial = true
        return style
    }

    /// What an item of this kind draws with. The sensitivity is the gain on the
    /// analyser's output.
    static func of(_ kind: Kind, height: Double = 34, wave: Bool = false, continuous: Bool = false,
                   sensitivity: Double = 1) -> SpectrumStyle {
        var style = switch kind {
        case .compact: compact(height: height > 0 ? height : 34)
        case .immersive: continuous ? Self.continuous : immersive
        case .ring: ring
        case .equalizer: equalizer
        }
        if wave, kind == .immersive || kind == .ring {
            style.haloOpacity = 1
            style.haloBlur = 0.014
            style.drawsBars = false
        }
        style.levelScale *= Float(sensitivity)
        return style
    }
}
