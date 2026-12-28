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
    @State private var trailing = false
    @State private var coasting = false
    @State private var trailTask: Task<Void, Never>?
    @State private var coastTask: Task<Void, Never>?

    private static var trailMs: Int { 280 }
    private static var coastMs: Int { 720 }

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

    private var motionAllowed: Bool {
        !still.noShapes && !still.reduceMotion && !still.performance
    }

    var body: some View {
        let active = (wavy || (trailing && motionAllowed)) && !still.noShapes
        let amplitude: CGFloat = active ? depth : 0
        let shouldRun = active && !still.reduceMotion && !still.performance
        let paused = still.performance || still.reduceMotion || (!shouldRun && !coasting)

        TimelineView(.animation(paused: paused)) { timeline in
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
        .onChange(of: wavy, initial: true) { wasWavy, isWavy in
            if isWavy {
                trailTask?.cancel()
                trailTask = nil
                if motionAllowed { trailing = true }
            } else if wasWavy && motionAllowed {
                trailTask?.cancel()
                trailing = true
                trailTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(Self.trailMs))
                    guard !Task.isCancelled else { return }
                    trailing = false
                }
            } else {
                trailTask?.cancel()
                trailTask = nil
                trailing = false
            }
        }
        .onChange(of: shouldRun, initial: true) { wasRunning, isRunning in
            if isRunning {
                coastTask?.cancel()
                coastTask = nil
                coasting = true
            } else if wasRunning && motionAllowed {
                coastTask?.cancel()
                coasting = true
                coastTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(Self.coastMs))
                    guard !Task.isCancelled else { return }
                    coasting = false
                    drift.resetClock()
                }
            } else {
                coastTask?.cancel()
                coastTask = nil
                coasting = false
                drift.resetClock()
            }
        }
        .onChange(of: motionAllowed) { _, allowed in
            if !allowed {
                trailTask?.cancel()
                trailTask = nil
                coastTask?.cancel()
                coastTask = nil
                trailing = false
                coasting = false
                drift.resetClock()
            } else if wavy {
                trailing = true
            }
        }
        .onDisappear {
            trailTask?.cancel()
            trailTask = nil
            coastTask?.cancel()
            coastTask = nil
            trailing = false
            coasting = false
            drift.resetClock()
        }
    }
}
