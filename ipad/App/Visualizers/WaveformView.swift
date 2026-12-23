// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A song's waveform as bars mirrored about the middle (src/playback/WaveformItem).
struct WaveformView: View {
    var peaks: [UInt8]
    var bucketMs: Int = 50
    var durationMs: Double = 0
    var color: Color = .white
    var barWidth: CGFloat = 2.5
    var barGap: CGFloat = 1.5

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0, barWidth > 0 else { return }
            let pitch = barWidth + barGap
            let count = Int((size.width + barGap) / pitch)
            let heights = SpectrumWaveform.bars(
                peaks: peaks,
                bucketMs: bucketMs,
                durationMs: durationMs,
                count: count
            )
            guard !heights.isEmpty else { return }

            let middle = size.height / 2
            let radius = barWidth / 2
            let faint = color.opacity(0.35)

            for (bar, value) in heights.enumerated() {
                let x = CGFloat(bar) * pitch
                if value < 0 {
                    let rect = CGRect(x: x, y: middle - 1, width: barWidth, height: 2)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(faint))
                } else {
                    let tall = max(barWidth, CGFloat(value) * size.height)
                    let rect = CGRect(x: x, y: middle - tall / 2, width: barWidth, height: tall)
                    context.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(color))
                }
            }
        }
        .allowsHitTesting(false)
    }
}
