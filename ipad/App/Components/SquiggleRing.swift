// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Wavy progress/accent ring (`qml/components/SquiggleRing.qml`, `shaders/squiggle_ring.frag`).
/// With `progress < 1`, only that clockwise share from 12 o'clock is wavy and
/// the rest is a plain thin track with a gap at each end.
struct SquiggleRing: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let color: Color?
    let trackColor: Color?
    let thickness: CGFloat
    let amplitude: CGFloat
    let wavelength: CGFloat
    let progress: Double
    let speed: Double

    init(
        color: Color? = nil,
        trackColor: Color? = nil,
        thickness: CGFloat = 2.5,
        amplitude: CGFloat = 2,
        wavelength: CGFloat = 16,
        progress: Double = 1,
        speed: Double = 0.35
    ) {
        self.color = color
        self.trackColor = trackColor
        self.thickness = thickness
        self.amplitude = amplitude
        self.wavelength = wavelength
        self.progress = progress
        self.speed = speed
    }

    var body: some View {
        let strokeColor = color ?? colors.primary
        let resolvedTrack = trackColor ?? strokeColor.opacity(0.24)
        let animate = speed != 0 && !still.reduceMotion && !still.noShapes && !still.performance

        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animate)) { timeline in
            Canvas { context, size in
                let side = min(size.width, size.height)
                let radius = max(1, side / 2 - amplitude - thickness / 2 - 0.5)
                let waves: Double = still.noShapes ? 0 : max(5, (2 * .pi * Double(radius) / max(Double(wavelength), 1)).rounded())
                let phase = animate ? (waves * speed * AmbientSpin.value(at: timeline.date)).truncatingRemainder(dividingBy: 2 * .pi) : 0
                let clampedProgress = min(max(progress, 0), 1)
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let whole = clampedProgress >= 0.999
                let arcEnd = clampedProgress * 2 * .pi

                // Plain track for the remaining share when progress < 1.
                if !whole {
                    let gapPixels = Double(thickness * 1.5 + amplitude)
                    let gapAngle = gapPixels / max(Double(radius), 1)
                    let trackStart = arcEnd + gapAngle
                    let trackEnd = 2 * .pi - gapAngle
                    if trackEnd > trackStart {
                        var trackPath = Path()
                        trackPath.addArc(
                            center: center,
                            radius: radius,
                            startAngle: .radians(trackStart - .pi / 2),
                            endAngle: .radians(trackEnd - .pi / 2),
                            clockwise: false
                        )
                        context.stroke(
                            trackPath,
                            with: .color(resolvedTrack),
                            style: StrokeStyle(lineWidth: thickness * 0.8, lineCap: .round)
                        )
                    }
                }

                // Wavy active arc clockwise from top (12 o'clock).
                guard clampedProgress > 0.001 else { return }
                let steps = max(48, Int(ceil(max(waves, 12) * 14 * clampedProgress)))
                var wavePath = Path()
                for i in 0 ... steps {
                    let turn = arcEnd * Double(i) / Double(steps)
                    let r = Double(radius) + (waves > 0 ? Double(amplitude) * sin(waves * turn - phase) : 0)
                    let x = Double(center.x) + r * sin(turn)
                    let y = Double(center.y) - r * cos(turn)
                    let pt = CGPoint(x: x, y: y)
                    if i == 0 { wavePath.move(to: pt) } else { wavePath.addLine(to: pt) }
                }
                if whole { wavePath.closeSubpath() }
                context.stroke(
                    wavePath,
                    with: .color(strokeColor),
                    style: StrokeStyle(lineWidth: thickness, lineCap: .round, lineJoin: .round)
                )
            }
        }
        .allowsHitTesting(false)
    }
}
