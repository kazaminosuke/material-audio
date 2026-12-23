// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 Expressive wavy divider (`src/render/WavyLineItem.cpp`, `shaders/wavy_line.frag`).
/// Drawn as a straight line when `stillness.noShapes` is enabled.
struct WavyLine: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let color: Color?
    let thickness: CGFloat
    let amplitude: CGFloat
    let wavelength: CGFloat
    let moving: Bool

    init(
        color: Color? = nil,
        thickness: CGFloat = 1.5,
        amplitude: CGFloat = 1.6,
        wavelength: CGFloat = 14,
        moving: Bool = false
    ) {
        self.color = color
        self.thickness = thickness
        self.amplitude = amplitude
        self.wavelength = wavelength
        self.moving = moving
    }

    var body: some View {
        let flows = moving && !still.noShapes
        let animate = flows && SpinClock.shared.moving
        let effectiveAmplitude: CGFloat = still.noShapes ? 0 : amplitude
        let lineColor = color ?? colors.outlineVariant
        let minHeight = ceil(2 * amplitude + thickness + 2)

        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animate)) { timeline in
            let phase = flows ? (AmbientSpin.value(at: timeline.date) * 4).truncatingRemainder(dividingBy: 2 * .pi) : 0
            Canvas { context, size in
                guard size.width > thickness, wavelength > 0 else { return }
                let half = thickness * 0.5
                let midY = size.height * 0.5
                var path = Path()
                if effectiveAmplitude <= 0.01 {
                    path.move(to: CGPoint(x: half, y: midY))
                    path.addLine(to: CGPoint(x: max(half, size.width - half), y: midY))
                } else {
                    let startX = half
                    let endX = max(half, size.width - half)
                    let steps = max(2, Int(ceil((endX - startX) / 2.0)))
                    for i in 0 ... steps {
                        let x = startX + (endX - startX) * CGFloat(i) / CGFloat(steps)
                        let angle = 2 * .pi * Double(x) / Double(wavelength) + phase
                        let y = midY + effectiveAmplitude * CGFloat(sin(angle))
                        if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                    }
                }
                context.stroke(
                    path,
                    with: .color(lineColor),
                    style: StrokeStyle(lineWidth: thickness, lineCap: .round, lineJoin: .round)
                )
            }
        }
        .frame(minHeight: minHeight, maxHeight: minHeight)
        .allowsHitTesting(false)
    }
}
