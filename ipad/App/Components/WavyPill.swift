// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Pill with a scalloped edge running evenly around straight sides and rounded
/// ends (`qml/components/WavyPill.qml`, `shaders/wavy_pill.frag`).
struct WavyPill: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let color: Color?
    let pressed: Bool
    let hovered: Bool
    let cornerRadius: CGFloat?

    @State private var drift = DriftClock(speed: 2 * .pi / 1.6, period: 2 * .pi)
    @State private var trailing = false
    @State private var coasting = false
    @State private var trailTask: Task<Void, Never>?
    @State private var coastTask: Task<Void, Never>?

    private static let wavelength: CGFloat = 15
    private static let trailMs = 280
    private static let coastMs = 720

    init(color: Color? = nil, pressed: Bool = false, hovered: Bool = false, cornerRadius: CGFloat? = nil) {
        self.color = color
        self.pressed = pressed
        self.hovered = hovered
        self.cornerRadius = cornerRadius
    }

    private var motionAllowed: Bool {
        !still.noShapes && !still.reduceMotion && !still.performance
    }

    private var effectiveTrailing: Bool {
        trailing && motionAllowed
    }

    private var targetAmplitude: CGFloat {
        if still.noShapes { return 0 }
        if pressed { return 4 }
        if hovered || effectiveTrailing { return 3.2 }
        return 2.2
    }

    var body: some View {
        let active = (hovered || pressed || effectiveTrailing) && !still.noShapes
        let shouldRun = active && !still.reduceMotion && !still.performance
        let paused = still.performance || still.reduceMotion || (!shouldRun && !coasting)

        TimelineView(.animation(paused: paused)) { timeline in
            let phase = drift.step(at: timeline.date, active: active, reduceMotion: still.reduceMotion)
            WavyPillShape(
                amplitude: targetAmplitude,
                wavelength: Self.wavelength,
                phase: phase,
                cornerRadius: cornerRadius
            )
            .fill(color ?? colors.primary)
            .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: targetAmplitude)
        }
        .allowsHitTesting(false)
        .onChange(of: pressed, initial: true) { wasPressed, isPressed in
            if isPressed {
                trailTask?.cancel()
                trailTask = nil
                if motionAllowed { trailing = true }
            } else if wasPressed && motionAllowed {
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
            } else if pressed {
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

/// Scalloped rounded rectangle path evaluated parametrically around the
/// perimeter so scallops stay uniform and seam-free (`wavy_pill.frag` / `rounded_image.frag`).
struct WavyPillShape: Shape {
    var amplitude: CGFloat
    var wavelength: CGFloat
    var phase: Double
    var cornerRadius: CGFloat?

    var animatableData: CGFloat {
        get { amplitude }
        set { amplitude = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        guard w > 1, h > 1 else { return Path() }
        let requestedRadius = cornerRadius ?? (min(w, h) / 2)
        if abs(amplitude) < 0.01 {
            return Path(roundedRect: rect, cornerRadius: min(requestedRadius, min(w, h) / 2))
        }

        let inset = abs(amplitude) + 0.75
        let halfW = max(0.5, w * 0.5 - inset)
        let halfH = max(0.5, h * 0.5 - inset)
        let r = min(min(halfW, halfH), max(0, requestedRadius - inset))
        let sx = max(0, halfW - r)
        let sy = max(0, halfH - r)

        // Count scallops on the outer pill so the count never jumps during spring overshoot.
        let outerHalfW = max(0.5, w * 0.5 - 0.75)
        let outerHalfH = max(0.5, h * 0.5 - 0.75)
        let outerR = min(min(outerHalfW, outerHalfH), max(0, requestedRadius - 0.75))
        let outerStraightX = max(0, outerHalfW - outerR)
        let outerStraightY = max(0, outerHalfH - outerR)
        let outerPerimeter = 4 * (outerStraightX + outerStraightY) + 2 * .pi * outerR
        let scallops = max(1.0, floor(Double(outerPerimeter) / max(Double(wavelength), 1.0) + 0.5))

        let quarter = 0.5 * .pi * r
        let perimeter = 4 * (sx + sy) + 4 * quarter
        guard perimeter > 1 else {
            return Path(roundedRect: rect, cornerRadius: min(requestedRadius, min(w, h) / 2))
        }

        let steps = max(64, Int(ceil(scallops * 16)))
        let cx = rect.midX
        let cy = rect.midY
        var path = Path()

        // Segments clockwise starting from top-middle (0, -halfH).
        let s0 = sx
        let s1 = s0 + quarter
        let s2 = s1 + 2 * sy
        let s3 = s2 + quarter
        let s4 = s3 + 2 * sx
        let s5 = s4 + quarter
        let s6 = s5 + 2 * sy
        let s7 = s6 + quarter

        for i in 0 ..< steps {
            let along = perimeter * CGFloat(i) / CGFloat(steps)
            var px: CGFloat = 0
            var py: CGFloat = 0
            var nx: CGFloat = 0
            var ny: CGFloat = -1

            if along < s0 {
                px = along; py = -halfH; nx = 0; ny = -1
            } else if along < s1 {
                let a = r > 0 ? (along - s0) / r : 0
                nx = sin(a); ny = -cos(a)
                px = sx + r * nx; py = -sy + r * ny
            } else if along < s2 {
                px = halfW; py = -sy + (along - s1); nx = 1; ny = 0
            } else if along < s3 {
                let a = r > 0 ? (along - s2) / r : 0
                nx = cos(a); ny = sin(a)
                px = sx + r * nx; py = sy + r * ny
            } else if along < s4 {
                px = sx - (along - s3); py = halfH; nx = 0; ny = 1
            } else if along < s5 {
                let a = r > 0 ? (along - s4) / r : 0
                nx = -sin(a); ny = cos(a)
                px = -sx + r * nx; py = sy + r * ny
            } else if along < s6 {
                px = -halfW; py = sy - (along - s5); nx = -1; ny = 0
            } else if along < s7 {
                let a = r > 0 ? (along - s6) / r : 0
                nx = -cos(a); ny = -sin(a)
                px = -sx + r * nx; py = -sy + r * ny
            } else {
                px = -sx + (along - s7); py = -halfH; nx = 0; ny = -1
            }

            let wave = 0.5 + 0.5 * cos(2 * .pi * scallops * Double(along / perimeter) - phase)
            let push = amplitude * CGFloat(wave)
            let pt = CGPoint(x: cx + px + nx * push, y: cy + py + ny * push)
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        return path
    }
}
