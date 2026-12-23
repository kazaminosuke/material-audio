// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// Reference-counts active spectrum consumers (visualizers and the living
/// backdrop) so the engine's analyser runs while at least one is on screen and
/// stops when the last leaves.
@MainActor
final class SpectrumActivation {
    static let shared = SpectrumActivation()
    private var activeCount = 0

    func retain(for player: Player) {
        activeCount += 1
        if activeCount == 1 {
            player.setSpectrumEnabled(true)
        }
    }

    func release(for player: Player) {
        activeCount = max(0, activeCount - 1)
        if activeCount == 0 {
            player.setSpectrumEnabled(false)
        }
    }
}

/// The live spectrum bars, wave or ring visualizer (src/render/SpectrumItem).
struct SpectrumView: View {
    @Environment(AppModel.self) private var app
    @Environment(PlayerStyle.self) private var playerStyle
    @Environment(\.stillness) private var still

    var kind: SpectrumStyle.Kind
    var wave: Bool
    var continuous: Bool
    var sensitivity: Double
    var active: Bool
    var cutWaves: Int
    var cutRadius: CGFloat
    var cutAmplitude: CGFloat
    var cutPhase: Double
    var cutFollowsPlayback: Bool

    @State private var bars = SpectrumBars()
    @State private var settling = false
    @State private var settleTask: Task<Void, Never>?

    init(
        kind: SpectrumStyle.Kind,
        wave: Bool = false,
        continuous: Bool = false,
        sensitivity: Double = 1,
        active: Bool = true,
        cutWaves: Int = 0,
        cutRadius: CGFloat = 0,
        cutAmplitude: CGFloat = 0,
        cutPhase: Double = 0,
        cutFollowsPlayback: Bool = false
    ) {
        self.kind = kind
        self.wave = wave
        self.continuous = continuous
        self.sensitivity = sensitivity
        self.active = active
        self.cutWaves = cutWaves
        self.cutRadius = cutRadius
        self.cutAmplitude = cutAmplitude
        self.cutPhase = cutPhase
        self.cutFollowsPlayback = cutFollowsPlayback
    }

    private var wantsAnimation: Bool {
        active || app.player.loading || settling
    }

    private var frameInterval: TimeInterval {
        if still.performance { return 1.0 / 30.0 }
        return kind == .compact ? 1.0 / 60.0 : 1.0 / 60.0
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: frameInterval, paused: !wantsAnimation)) { timeline in
            Canvas(rendersAsynchronously: false) { context, size in
                guard size.width > 0, size.height > 0 else { return }
                let now = timeline.date.timeIntervalSinceReferenceDate
                let style = SpectrumStyle.of(
                    kind,
                    height: Double(size.height),
                    wave: wave,
                    continuous: continuous,
                    sensitivity: sensitivity
                )
                let source = SpectrumSource.shared
                if active {
                    source.poll(at: now) { app.player.spectrumLevels() }
                }
                let loadingPhase = source.loadingPhase(at: now, loading: app.player.loading)
                bars.step(
                    to: now,
                    style: style,
                    active: active,
                    bands: source.levels,
                    loadingPhase: loadingPhase
                )
                draw(in: &context, size: size, style: style, at: timeline.date)
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            SpectrumActivation.shared.retain(for: app.player)
        }
        .onDisappear {
            settleTask?.cancel()
            settleTask = nil
            SpectrumActivation.shared.release(for: app.player)
        }
        .onChange(of: active) { _, nowActive in
            settleTask?.cancel()
            if nowActive {
                settling = false
            } else {
                settling = true
                settleTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(SpectrumBars.settling + 0.15))
                    if !Task.isCancelled {
                        settling = false
                    }
                }
            }
        }
    }

    private func palettePair() -> (Color, Color) {
        let palette = playerStyle.palette
        if let first = palette.first {
            let second = palette.count > 1 ? palette[1] : first
            return (first, second)
        }
        return (
            Color(red: 1.0, green: 0x3d / 255.0, blue: 0x8a / 255.0),
            Color(red: 0xd6 / 255.0, green: 0x24 / 255.0, blue: 0x6c / 255.0)
        )
    }

    private func rgbaComponents(_ color: Color) -> (Double, Double, Double, Double) {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Double(r), Double(g), Double(b), Double(a))
    }

    private func barColor(at index: Int, style: SpectrumStyle, first: (Double, Double, Double, Double),
                          second: (Double, Double, Double, Double)) -> Color {
        let t = style.gradient(at: index)
        return Color(
            red: first.0 + (second.0 - first.0) * t,
            green: first.1 + (second.1 - first.1) * t,
            blue: first.2 + (second.2 - first.2) * t,
            opacity: first.3 + (second.3 - first.3) * t
        )
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, style: SpectrumStyle, at date: Date) {
        let opacity = bars.opacity
        guard opacity > 0.001 else { return }
        let (firstColor, secondColor) = palettePair()
        let first = rgbaComponents(firstColor)
        let second = rgbaComponents(secondColor)

        if style.radial {
            drawRadial(in: &context, size: size, style: style, opacity: opacity,
                       firstColor: firstColor, secondColor: secondColor, first: first, second: second, at: date)
        } else {
            drawLinear(in: &context, size: size, style: style, opacity: opacity,
                       firstColor: firstColor, secondColor: secondColor, first: first, second: second)
        }
    }

    private func drawLinear(in context: inout GraphicsContext, size: CGSize, style: SpectrumStyle, opacity: Double,
                            firstColor: Color, secondColor: Color,
                            first: (Double, Double, Double, Double), second: (Double, Double, Double, Double)) {
        let width = Double(size.width)
        let height = Double(size.height)

        if style.drawsHalo {
            let points = bars.rowOutline(width: width, height: height)
            if points.count >= 2 {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: height))
                for pt in points {
                    path.addLine(to: pt)
                }
                path.addLine(to: CGPoint(x: width, y: height))
                path.closeSubpath()

                let stops: [Gradient.Stop] = style.symmetricGradient
                    ? [
                        .init(color: firstColor.opacity(0.95), location: 0),
                        .init(color: secondColor.opacity(0.95), location: 0.5),
                        .init(color: firstColor.opacity(0.95), location: 1)
                    ]
                    : [
                        .init(color: firstColor.opacity(0.95), location: 0),
                        .init(color: secondColor.opacity(0.95), location: 1)
                    ]
                let shading = GraphicsContext.Shading.linearGradient(
                    Gradient(stops: stops),
                    startPoint: CGPoint(x: 0, y: height / 2),
                    endPoint: CGPoint(x: width, y: height / 2)
                )
                context.drawLayer { layer in
                    layer.opacity = style.haloOpacity * opacity
                    if !still.performance, style.haloBlur > 0 {
                        layer.addFilter(.blur(radius: CGFloat(height * style.haloBlur)))
                    }
                    layer.fill(path, with: shading)
                }
            }
        }

        guard style.drawsBars else { return }
        let items = bars.row(width: width, height: height)
        guard !items.isEmpty else { return }

        let renderBars: (inout GraphicsContext) -> Void = { ctx in
            for (index, bar) in items.enumerated() {
                let y = style.alignment == .center ? (height - bar.height) / 2 : height - bar.height
                let radius = min(bar.width, bar.height) / 2
                let rect = CGRect(x: bar.x, y: y, width: bar.width, height: bar.height)
                let color = barColor(at: index, style: style, first: first, second: second)
                ctx.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(color))
            }
        }

        if style.glowOpacity > 0, style.glowRadius > 0, !still.performance {
            context.drawLayer { glow in
                glow.opacity = style.glowOpacity * opacity
                glow.addFilter(.blur(radius: CGFloat(style.glowRadius)))
                renderBars(&glow)
            }
        }

        context.drawLayer { crisp in
            crisp.opacity = opacity
            renderBars(&crisp)
        }
    }

    private func drawRadial(in context: inout GraphicsContext, size: CGSize, style: SpectrumStyle, opacity: Double,
                            firstColor: Color, secondColor: Color,
                            first: (Double, Double, Double, Double), second: (Double, Double, Double, Double),
                            at date: Date) {
        let edge = Double(min(size.width, size.height))
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let ring = bars.ring(edge: edge)

        let applyCut: (inout GraphicsContext) -> Void = { ctx in
            guard cutWaves > 0, cutRadius > 0 else { return }
            let phase: Double = if cutFollowsPlayback {
                (!still.reduceMotion && !still.performance)
                    ? (Double(cutWaves) * 0.1 * AmbientSpin.value(at: date)).truncatingRemainder(dividingBy: 2 * .pi)
                    : 0
            } else {
                cutPhase
            }
            var clipPath = Path()
            clipPath.addRect(CGRect(origin: .zero, size: size))
            let steps = max(72, cutWaves * 14)
            for i in 0 ... steps {
                let turn = 2 * .pi * Double(i) / Double(steps)
                let r = Double(cutRadius) + Double(cutAmplitude) * sin(Double(cutWaves) * turn - phase)
                let pt = CGPoint(x: Double(center.x) + r * sin(turn), y: Double(center.y) - r * cos(turn))
                if i == 0 { clipPath.move(to: pt) } else { clipPath.addLine(to: pt) }
            }
            clipPath.closeSubpath()
            ctx.clip(to: clipPath, style: FillStyle(eoFill: true))
        }

        if style.drawsHalo {
            let radii = bars.ringOutline(edge: edge)
            if radii.count >= 3 {
                var path = Path()
                let total = radii.count - 1
                for i in 0 ... total {
                    let theta = -.pi / 2 + 2 * .pi * Double(i) / Double(total)
                    let r = radii[i]
                    let pt = CGPoint(x: Double(center.x) + cos(theta) * r, y: Double(center.y) + sin(theta) * r)
                    if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                path.closeSubpath()
                let gradient = Gradient(colors: [firstColor, secondColor, firstColor])
                let shading = GraphicsContext.Shading.conicGradient(
                    gradient,
                    center: center,
                    angle: .degrees(-90)
                )
                context.drawLayer { layer in
                    applyCut(&layer)
                    layer.opacity = style.haloOpacity * opacity
                    if !still.performance, style.haloBlur > 0 {
                        layer.addFilter(.blur(radius: CGFloat(edge / 2 * style.haloBlur)))
                    }
                    layer.fill(path, with: shading)
                }
            }
        }

        guard style.drawsBars, !ring.lengths.isEmpty else { return }

        let renderRingBars: (inout GraphicsContext) -> Void = { ctx in
            for index in ring.lengths.indices {
                let theta = ring.angle(index)
                let length = ring.lengths[index]
                let bw = ring.barWidth
                let color = barColor(at: index, style: style, first: first, second: second)
                var barCtx = ctx
                barCtx.translateBy(x: center.x, y: center.y)
                barCtx.rotate(by: .radians(theta))
                let rect = CGRect(x: ring.foot, y: -bw / 2, width: length, height: bw)
                barCtx.fill(Path(roundedRect: rect, cornerRadius: bw / 2), with: .color(color))
            }
        }

        if style.glowOpacity > 0, style.glowRadius > 0, !still.performance {
            context.drawLayer { glow in
                applyCut(&glow)
                glow.opacity = style.glowOpacity * opacity
                glow.addFilter(.blur(radius: CGFloat(style.glowRadius)))
                renderRingBars(&glow)
            }
        }

        context.drawLayer { crisp in
            applyCut(&crisp)
            crisp.opacity = opacity
            renderRingBars(&crisp)
        }
    }
}
