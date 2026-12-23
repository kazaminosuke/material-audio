// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Clips content to a rounded rectangle whose edge turns into running scallops
/// while `wavy` (`qml/components/WavyClip.qml`). Stays plain when `noShapes` is on.
struct WavyClip<Content: View>: View {
    @Environment(\.stillness) private var still

    let radius: CGFloat
    let wavy: Bool
    let depth: CGFloat
    let wavelength: CGFloat
    @ViewBuilder let content: () -> Content

    @State private var drift = DriftClock(speed: 2 * .pi / 2.4, period: 2 * .pi)

    init(
        radius: CGFloat = Appearance.sizes.artworkRadius,
        wavy: Bool,
        depth: CGFloat = 3.5,
        wavelength: CGFloat = 22,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.radius = radius
        self.wavy = wavy
        self.depth = depth
        self.wavelength = wavelength
        self.content = content
    }

    var body: some View {
        let active = wavy && !still.noShapes
        let amplitude: CGFloat = active ? depth : 0
        let shouldRun = active && !still.reduceMotion && !still.performance

        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shouldRun && !drift.isMoving)) { timeline in
            let phase = drift.step(at: timeline.date, active: active, reduceMotion: still.reduceMotion)
            content()
                .clipShape(
                    WavyPillShape(
                        amplitude: amplitude,
                        wavelength: wavelength,
                        phase: phase,
                        cornerRadius: radius
                    )
                )
                .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: amplitude)
        }
    }
}
