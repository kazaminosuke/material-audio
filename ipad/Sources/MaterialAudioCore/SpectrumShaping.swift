// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The level arithmetic of the visualizers (src/render/SpectrumShaping), kept
/// apart from drawing so that it can be tested.
enum SpectrumShaping {
    /// Maps the analysis bands onto `perSide` bars, giving the bass more of
    /// them. A bar covering several bands takes the strongest, so a narrow peak
    /// survives the reduction.
    static func bassExpanded(_ levels: [Float], perSide: Int) -> [Float] {
        guard !levels.isEmpty, perSide > 0 else { return [] }
        let bassBars: Float = 0.46, bassBands: Float = 0.30
        let lastBand = Float(levels.count - 1)
        let positions = (0 ..< perSide).map { index -> Float in
            let progress = perSide == 1 ? 0 : Float(index) / Float(perSide - 1)
            let source = progress <= bassBars
                ? progress / bassBars * bassBands
                : bassBands + (progress - bassBars) / (1 - bassBars) * (1 - bassBands)
            return source * lastBand
        }
        func interpolated(_ position: Float) -> Float {
            let lower = min(max(Int(position.rounded(.down)), 0), levels.count - 1)
            let upper = min(lower + 1, levels.count - 1)
            let blend = position - Float(lower)
            return min(max(levels[lower] * (1 - blend) + levels[upper] * blend, 0), 1)
        }
        return (0 ..< perSide).map { index in
            let position = positions[index]
            let lower = index == 0 ? 0 : (positions[index - 1] + position) / 2
            let upper = index == perSide - 1 ? lastBand : (position + positions[index + 1]) / 2
            guard upper - lower > 1 else { return interpolated(position) }
            // point sampling would skip a narrow vocal or synth peak entirely
            var peak = max(interpolated(lower), interpolated(upper))
            let first = Int(lower.rounded(.up)), last = Int(upper.rounded(.down))
            if first <= last { for band in first ... last { peak = max(peak, levels[band]) } }
            return min(max(peak, 0), 1)
        }
    }

    /// The small meter: rms with a little of the peak, per group of bands.
    static func compact(_ levels: [Float], count: Int) -> [Float] {
        guard count > 0 else { return [] }
        guard !levels.isEmpty else { return [Float](repeating: 0, count: count) }
        let bands = levels.count
        return (0 ..< count).map { index in
            let lower = index * bands / count
            let upper = min(max(lower + 1, (index + 1) * bands / count), bands)
            var peak: Float = 0, squares: Float = 0
            for band in lower ..< upper {
                peak = max(peak, levels[band])
                squares += levels[band] * levels[band]
            }
            let rms = (squares / Float(max(upper - lower, 1))).squareRoot()
            return min(max(rms * 0.72 + peak * 0.28, 0), 1)
        }
    }

    /// A bump that sweeps across `count` bars through the first part of a
    /// cycle, then rests off the end for the last `rest` of it (0 to 1), all
    /// bars at their floor. `phase` runs 0 to 1 over the cycle.
    static func loadingPulse(count: Int, phase: Float, rest: Float = 0) -> [Float] {
        guard count > 0 else { return [] }
        // the sweep takes what the rest leaves of the cycle; through the rest the
        // bump waits off the far end, where nothing of it shows
        let sweeping = 1 - min(max(rest, 0), 0.95)
        let progress = min(max(phase / sweeping, 0), 1)
        let width = max(0.9, Float(count) * 0.06)
        // it comes in from, and goes out to, far enough off either end that
        // none of it shows there: the wait is still
        let margin = width * 2.5
        let center = -margin + (Float(count - 1) + 2 * margin) * progress
        return (0 ..< count).map { index in
            let distance = abs(Float(index) - center) / width
            return 0.06 + exp(-(distance * distance) * 1.8) * 0.88
        }
    }

    /// A ring's: two bumps from the top, down either side at once to meet at the
    /// bottom, then the rest. `count` is every bar round the ring, clockwise from
    /// the top, as a mirrored layout lays them.
    static func ringLoadingPulse(count: Int, phase: Float, rest: Float) -> [Float] {
        guard count > 0 else { return [] }
        let half = (count + 1) / 2
        let side = loadingPulse(count: half, phase: phase, rest: rest)
        return side + side.prefix(count - half).reversed()
    }
}
