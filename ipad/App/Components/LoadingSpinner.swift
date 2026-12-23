// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 Expressive morphing-shape loading indicator
/// (`qml/components/LoadingSpinner.qml`, `contract.md` §6).
struct LoadingSpinner: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let size: CGFloat
    let color: Color?
    let trackColor: Color?
    let running: Bool

    @State private var startDate = Date()

    private static let sequence: [String] = [
        "softBurst", "heart", "cookie9", "ghostish", "flower", "bun", "sunny", "clover4", "pixelCircle",
    ]
    private static let stepDuration: Double = 0.650
    private static let turnPeriod: Double = 4.800
    private static let pulsePeriod: Double = 1.400

    init(size: CGFloat = 40, color: Color? = nil, trackColor: Color? = nil, running: Bool = true) {
        self.size = size
        self.color = color
        self.trackColor = trackColor
        self.running = running
    }

    var body: some View {
        let animating = running && !still.reduceMotion && !still.noShapes && !still.performance
        let pulsing = running && (still.reduceMotion || still.noShapes) && !still.performance
        let hasTrack = trackColor != nil && trackColor != .clear
        let innerRatio: CGFloat = hasTrack ? 0.62 : 0.86
        let fillColor = color ?? colors.primary

        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !animating && !pulsing)) { timeline in
            let elapsed = max(0, timeline.date.timeIntervalSince(startDate))
            ZStack {
                if let trackColor, hasTrack {
                    Circle().fill(trackColor)
                }
                shapeBody(elapsed: elapsed, animating: animating, pulsing: pulsing, fillColor: fillColor)
                    .frame(width: size * innerRatio, height: size * innerRatio)
            }
            .frame(width: size, height: size)
        }
        .onAppear { startDate = Date() }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func shapeBody(elapsed: Double, animating: Bool, pulsing: Bool, fillColor: Color) -> some View {
        if animating {
            let stepFloat = elapsed / Self.stepDuration
            let stepIndex = Int(floor(stepFloat))
            let rawT = stepFloat - floor(stepFloat)
            let u = rawT - 1
            let overshoot = 2.0
            let easedMorph = 1 + (overshoot + 1) * u * u * u + overshoot * u * u
            let fromName = Self.sequence[stepIndex % Self.sequence.count]
            let toName = Self.sequence[(stepIndex + 1) % Self.sequence.count]
            let turn = (elapsed / Self.turnPeriod * 360.0).truncatingRemainder(dividingBy: 360.0)
            // the kick is a spring of its own (stiffness and damping), not the morph's curve
            let kickTime = rawT * Self.stepDuration
            let kickLeft = exp(-9.375 * kickTime) * (cos(9.98 * kickTime) + 0.939 * sin(9.98 * kickTime))
            let kick = (Double(stepIndex) + 1 - kickLeft) * 90.0
            MaterialShape(fromName, morphTo: toName, morph: easedMorph, angle: (turn + kick).truncatingRemainder(dividingBy: 360.0))
                .fill(fillColor)
        } else {
            let wave = pulsing ? 0.35 + 0.65 * (0.5 + 0.5 * cos(2 * .pi * elapsed / (0.700 * 2))) : 1.0
            let name = still.noShapes ? "circle" : Self.sequence[0]
            MaterialShape(name)
                .fill(fillColor)
                .opacity(wave)
        }
    }
}
