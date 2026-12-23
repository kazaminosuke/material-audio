// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Accumulates flow time while the backdrop is visible and music plays, holding
/// its phase on pause (src/render/BackdropClock.cpp).
@MainActor
private final class BackdropClockState {
    private var heldTime: Double = 0
    private var resumeStart: Double?
    private var isFlowing = false

    func sample(at now: Double, flows: Bool, playing: Bool, reactivity: Double,
                pollLevels: () -> [Float]) -> (time: Double, energies: [Double]) {
        guard flows else {
            isFlowing = false
            resumeStart = nil
            return (37, [0, 0, 0, 0, 0])
        }
        let active = flows && playing
        if active {
            if !isFlowing {
                isFlowing = true
                resumeStart = now
            }
            let elapsed = heldTime + (resumeStart.map { max(0, now - $0) } ?? 0)
            let source = SpectrumSource.shared
            source.poll(at: now, read: pollLevels)
            let bands = source.energies.map { Double($0) * reactivity }
            return (elapsed, bands)
        } else {
            if isFlowing, let start = resumeStart {
                heldTime += max(0, now - start)
            }
            isFlowing = false
            resumeStart = nil
            return (heldTime, [0, 0, 0, 0, 0])
        }
    }
}

/// The immersive player's backdrop (qml/immersive/LiquidBackdrop.qml): the
/// cover's palette poured into a slow fluid that swells with the bass, blurred
/// and shaded to match liquid_backdrop.frag + backdrop_composite.frag.
struct LiquidBackdrop: View {
    @Environment(AppModel.self) private var app
    @Environment(PlayerStyle.self) private var playerStyle
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    var shown: Bool

    @State private var clock = BackdropClockState()
    @State private var holdingSpectrum = false

    init(shown: Bool = true) {
        self.shown = shown
    }

    private var flows: Bool { app.settings.livingBackdrop && !still.reduceMotion && !still.performance }
    private var wantsSpectrum: Bool { flows && shown }
    private var sigma: Double { app.settings.backdropBlur }
    private var renderScale: Double { sigma > 2 ? max(1.0 / 8.0, 2.0 / sigma) : 1 }
    private var animating: Bool { flows && shown && app.player.playing }

    private func updateSpectrumHold(_ want: Bool) {
        guard want != holdingSpectrum else { return }
        holdingSpectrum = want
        if want {
            SpectrumActivation.shared.retain(for: app.player)
        } else {
            SpectrumActivation.shared.release(for: app.player)
        }
    }

    private func shade(_ index: Int) -> Color {
        let palette = playerStyle.palette
        return palette.isEmpty ? colors.primary : palette[index % palette.count]
    }

    var body: some View {
        GeometryReader { geo in
            let fullWidth = max(1, geo.size.width)
            let fullHeight = max(1, geo.size.height)
            let scale = max(1.0 / 8.0, min(1.0, renderScale))
            // Render the fluid at reduced resolution matching PC LiquidBackdrop.qml's
            // `textureSize = size * renderScale`, blur there with scaled sigma, and
            // stretch to fill the viewport — cutting GPU blur work by up to 64x.
            let texWidth = max(48, (fullWidth * CGFloat(scale)).rounded(.up))
            let texHeight = max(48, (fullHeight * CGFloat(scale)).rounded(.up))
            let scaledBlur = CGFloat(max(0, sigma * scale * 1.4))
            let bleedScale = 1.0 + CGFloat(min(0.12, sigma / 280.0))

            ZStack {
                Color(red: 0x02 / 255.0, green: 0x02 / 255.0, blue: 0x03 / 255.0)

                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animating)) { timeline in
                    let now = timeline.date.timeIntervalSinceReferenceDate
                    let sample = clock.sample(
                        at: now,
                        flows: flows && shown,
                        playing: app.player.playing,
                        reactivity: app.settings.backdropReactivity,
                        pollLevels: { app.player.spectrumLevels() }
                    )
                    let c0 = shade(0)
                    let c1 = shade(1)
                    let c2 = shade(2)
                    let c3 = shade(3)
                    let c4 = shade(4)

                    Canvas { context, size in
                        drawFluid(
                            in: &context,
                            size: size,
                            time: sample.time,
                            energies: sample.energies,
                            palette: [c0, c1, c2, c3, c4]
                        )
                    }
                    .frame(width: texWidth, height: texHeight)
                    .blur(radius: scaledBlur)
                    .saturation(1.08)
                    .drawingGroup()
                    .scaleEffect(
                        x: (fullWidth / texWidth) * bleedScale,
                        y: (fullHeight / texHeight) * bleedScale
                    )
                    .frame(width: fullWidth, height: fullHeight)
                }

                // backdrop_composite.frag: top 0.26 -> middle 0.0 -> bottom 0.46 shade + 0.8 wash
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(1 - (1 - 0.26) * 0.8), location: 0),
                        .init(color: Color.black.opacity(1 - 0.8), location: 0.5),
                        .init(color: Color.black.opacity(1 - (1 - 0.46) * 0.8), location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)
            }
            .frame(width: fullWidth, height: fullHeight)
        }
        .clipped()
        .allowsHitTesting(false)
        .onAppear { updateSpectrumHold(wantsSpectrum) }
        .onChange(of: wantsSpectrum) { _, want in updateSpectrumHold(want) }
        .onDisappear { updateSpectrumHold(false) }
    }

    private func drawFluid(in context: inout GraphicsContext, size: CGSize, time: Double,
                           energies: [Double], palette: [Color]) {
        let w = Double(size.width)
        let h = Double(size.height)
        guard w > 0, h > 0 else { return }

        let subBass = energies.count > 0 ? energies[0] : 0
        let bass = energies.count > 1 ? energies[1] : 0
        let upperBass = energies.count > 2 ? energies[2] : 0
        let vocal = energies.count > 3 ? energies[3] : 0
        let lead = energies.count > 4 ? energies[4] : 0

        let ground = Color(red: 0.009, green: 0.009, blue: 0.012)
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(ground))

        let warpQ = 3.2 * (1.0 + 0.30 * sin(time * 0.037)) + (subBass + bass) * 0.14
        let warpR = 3.2 * (1.0 + 0.30 * cos(time * 0.029)) + upperBass * 0.10

        let blobs: [(color: Color, angle: Double, speedA: Double, speedB: Double,
                     energy: Double, radiusX: Double, radiusY: Double, opacity: Double)] = [
            (palette[0], time * 0.011, 0.053, 0.041, 0.18 + subBass * 0.30, 0.62, 0.58, 0.72),
            (palette[1], time * -0.008 + 1.2, 0.037, 0.061, 0.18 + bass * 0.30, 0.56, 0.52, 0.68),
            (palette[2], time * 0.011 + 2.4, 0.029, 0.047, 0.16 + upperBass * 0.28, 0.54, 0.48, 0.64),
            (palette[3], time * -0.008 + 3.8, 0.043, 0.031, 0.16 + vocal * 0.38, 0.48, 0.46, 0.58),
            (palette[4], time * 0.011 + 5.1, 0.067, 0.023, 0.14 + lead * 0.42, 0.44, 0.42, 0.54),
            // Secondary folded bands driven by warpQ / warpR for poured-fluid depth
            (palette[1], -time * 0.011 + warpQ * 0.12, 0.047, 0.037, 0.16 + bass * 0.32, 0.42, 0.36, 0.44),
            (palette[0], time * 0.008 + warpR * 0.12, 0.031, 0.053, 0.14 + vocal * 0.30, 0.40, 0.34, 0.42)
        ]

        let maxDim = max(w, h)
        for (idx, blob) in blobs.enumerated() {
            let phaseX = sin(time * blob.speedA + Double(idx) * 1.37) * blob.energy
            let phaseY = cos(time * blob.speedB + Double(idx) * 1.91) * blob.energy
            let orbitX = cos(blob.angle) * 0.26 + phaseX * 0.42
            let orbitY = sin(blob.angle) * 0.24 + phaseY * 0.42
            let cx = w * (0.5 + orbitX)
            let cy = h * (0.5 + orbitY)
            let swell = 1.0 + blob.energy * 0.28
            let rx = maxDim * blob.radiusX * swell
            let ry = maxDim * blob.radiusY * swell

            let gradient = Gradient(stops: [
                .init(color: blob.color.opacity(blob.opacity), location: 0),
                .init(color: blob.color.opacity(blob.opacity * 0.45), location: 0.55),
                .init(color: blob.color.opacity(0), location: 1)
            ])
            var layer = context
            layer.translateBy(x: cx, y: cy)
            layer.rotate(by: .radians(blob.angle * 0.6))
            layer.scaleBy(x: 1, y: ry / max(1, rx))
            let circle = Path(ellipseIn: CGRect(x: -rx, y: -rx, width: rx * 2, height: rx * 2))
            layer.fill(
                circle,
                with: .radialGradient(gradient, center: .zero, startRadius: 0, endRadius: rx)
            )
        }

        // Vignette matching liquid_backdrop.frag: 0.35 + 0.4 * falloff over ground
        let diag = hypot(w, h) * 0.5
        let vignette = Gradient(stops: [
            .init(color: ground.opacity(0.25), location: 0.0),
            .init(color: ground.opacity(0.25), location: 0.35),
            .init(color: ground.opacity(0.65), location: 0.95),
            .init(color: ground.opacity(0.70), location: 1.0)
        ])
        context.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .radialGradient(
                vignette,
                center: CGPoint(x: w * 0.5, y: h * 0.5),
                startRadius: 0,
                endRadius: diag
            )
        )
    }
}
