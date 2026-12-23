// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A song's waveform as bars (src/playback/WaveformItem): each is as tall as the
/// loudest of the steps under it.
enum SpectrumWaveform {
    /// Each bar's height from 0 to 1, or -1 where nothing under it is heard yet.
    /// `durationMs` is the song's length; the waveform's own when 0.
    static func bars(peaks: [UInt8], bucketMs: Int, durationMs: Double, count: Int) -> [Double] {
        guard !peaks.isEmpty, bucketMs > 0, count > 0 else { return [] }
        let step = Double(bucketMs)
        let span = durationMs > 0 ? durationMs : Double(peaks.count) * step
        return (0 ..< count).map { bar in
            let from = Int((span * Double(bar) / Double(count) / step).rounded(.down))
            let to = min(max(from + 1, Int((span * Double(bar + 1) / Double(count) / step).rounded(.up))), peaks.count)
            var loudest: UInt8 = 0
            if from < to { for at in from ..< to { loudest = max(loudest, peaks[at]) } }
            guard loudest > 0 else { return -1 }
            // squared, so the loud and the quiet parts stand apart
            let level = Double(loudest - 1) / 254
            return level * level
        }
    }
}
