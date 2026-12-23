// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The equalizer's response curve (qml/immersive/EqualizerCurve.qml): each band
/// summed as a Gaussian bump with a soft gradient fill, glow strokes and band dots.
struct EqualizerCurve: View {
    @Environment(\.stillness) private var still

    var gains: [Double]
    var maximumGain: Double
    var active: Bool
    var tint: Color
    var neutral: Color

    @State private var startGains: [Double] = []
    @State private var targetGains: [Double] = []
    @State private var progress: Double = 1

    init(
        gains: [Double],
        maximumGain: Double = 12,
        active: Bool = true,
        tint: Color = .white,
        neutral: Color = Color.white.opacity(0.55)
    ) {
        self.gains = gains
        self.maximumGain = maximumGain
        self.active = active
        self.tint = tint
        self.neutral = neutral
    }

    var body: some View {
        EqualizerCurveCanvas(
            start: startGains,
            target: targetGains,
            progress: progress,
            maximumGain: maximumGain,
            active: active,
            tint: tint,
            neutral: neutral
        )
        .onAppear {
            startGains = gains
            targetGains = gains
            progress = 1
        }
        .onChange(of: gains) { _, next in
            startGains = shownGains()
            targetGains = next
            if still.performance {
                progress = 1
            } else {
                progress = 0
                withAnimation(.easeOut(duration: 0.25)) {
                    progress = 1
                }
            }
        }
    }

    private func shownGains() -> [Double] {
        targetGains.indices.map { band in
            let from = band < startGains.count ? startGains[band] : 0
            return from + (targetGains[band] - from) * progress
        }
    }
}

private struct EqualizerCurveCanvas: View, Animatable {
    var start: [Double]
    var target: [Double]
    var progress: Double
    var maximumGain: Double
    var active: Bool
    var tint: Color
    var neutral: Color

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    private func shown() -> [Double] {
        target.indices.map { band in
            let from = band < start.count ? start[band] : 0
            return from + (target[band] - from) * progress
        }
    }

    private func level(_ values: [Double], at position: Double) -> Double {
        let spacing = 1.0 / Double(values.count - 1)
        let width = spacing * 0.85
        var total = 0.0
        for band in values.indices {
            let distance = (position - Double(band) * spacing) / width
            total += values[band] * exp(-distance * distance)
        }
        return total
    }

    var body: some View {
        Canvas { context, size in
            let values = shown()
            guard values.count >= 2, size.width > 0, size.height > 0 else { return }

            let width = Double(size.width)
            let height = Double(size.height)
            let midline = height / 2
            let reach = height / 2 - 8

            var peak = 0.0
            var position = 0.0
            while position <= 1.0001 {
                peak = max(peak, abs(level(values, at: position)))
                position += 0.02
            }
            let span = max(maximumGain * 1.4, peak)
            let colour = active ? tint : neutral
            let atY: (Double) -> Double = { pos in
                midline - level(values, at: pos) / span * reach
            }

            var midPath = Path()
            midPath.move(to: CGPoint(x: 0, y: midline))
            midPath.addLine(to: CGPoint(x: width, y: midline))
            context.stroke(
                midPath,
                with: .color(neutral.opacity(0.3)),
                style: StrokeStyle(lineWidth: 1, dash: [3, 4])
            )

            let steps = max(Int(width / 2), 24)
            var curvePath = Path()
            for step in 0 ... steps {
                let pos = Double(step) / Double(steps)
                let pt = CGPoint(x: pos * width, y: atY(pos))
                if step == 0 {
                    curvePath.move(to: pt)
                } else {
                    curvePath.addLine(to: pt)
                }
            }

            var fillPath = curvePath
            fillPath.addLine(to: CGPoint(x: width, y: midline))
            fillPath.addLine(to: CGPoint(x: 0, y: midline))
            fillPath.closeSubpath()
            let fillGradient = Gradient(stops: [
                .init(color: colour.opacity(0.34), location: 0),
                .init(color: colour.opacity(0.02), location: 1)
            ])
            context.fill(
                fillPath,
                with: .linearGradient(
                    fillGradient,
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: height)
                )
            )

            let roundStyle: (CGFloat) -> StrokeStyle = { lineWidth in
                StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            }
            if active {
                context.stroke(curvePath, with: .color(colour.opacity(0.12)), style: roundStyle(11))
                context.stroke(curvePath, with: .color(colour.opacity(0.3)), style: roundStyle(5))
            }
            context.stroke(
                curvePath,
                with: .color(colour.opacity(active ? 1 : 0.6)),
                style: roundStyle(2.5)
            )

            let spacing = 1.0 / Double(values.count - 1)
            for band in values.indices {
                let pos = Double(band) * spacing
                let radius = abs(values[band]) > 0.05 ? 4.5 : 3.0
                let cx = pos * width
                let cy = atY(pos)
                let dotRect = CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: dotRect), with: .color(colour))
            }
        }
    }
}
