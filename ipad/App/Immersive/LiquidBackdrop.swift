// SPDX-License-Identifier: GPL-3.0-or-later
import MetalKit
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
/// cover's palette poured into a slow fluid that swells with the bass, by the
/// PC's own shaders (`BackdropRenderer`). It redraws at 30 Hz only while music
/// plays; with the live background off, or reduced motion, it is one still
/// frame that changes only with the cover.
struct LiquidBackdrop: View {
    @Environment(AppModel.self) private var app
    @Environment(PlayerStyle.self) private var playerStyle
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still
    @Environment(\.scenePhase) private var scenePhase

    var shown: Bool

    @State private var holdingSpectrum = false

    init(shown: Bool = true) {
        self.shown = shown
    }

    private var flows: Bool { app.settings.livingBackdrop && !still.reduceMotion && !still.performance }
    private var wantsSpectrum: Bool { flows && shown }

    private func updateSpectrumHold(_ want: Bool) {
        guard want != holdingSpectrum else { return }
        holdingSpectrum = want
        if want {
            SpectrumActivation.shared.retain(for: app.player)
        } else {
            SpectrumActivation.shared.release(for: app.player)
        }
    }

    private var shades: [SIMD4<Float>] {
        let palette = playerStyle.palette
        return (0 ..< 5).map { index in
            let color = palette.isEmpty ? colors.primary : palette[index % palette.count]
            let value = color.colorValue
            return SIMD4(Float(value.red), Float(value.green), Float(value.blue), Float(value.alpha)) / 65535
        }
    }

    var body: some View {
        ZStack {
            Color(red: 0x02 / 255.0, green: 0x02 / 255.0, blue: 0x03 / 255.0)
            BackdropField(
                colors: shades,
                blur: Float(app.settings.backdropBlur),
                reactivity: app.settings.backdropReactivity,
                flows: flows,
                playing: app.player.playing && shown && scenePhase != .background,
                pollLevels: { app.player.spectrumLevels() }
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { updateSpectrumHold(wantsSpectrum) }
        .onChange(of: wantsSpectrum) { _, want in updateSpectrumHold(want) }
        .onDisappear { updateSpectrumHold(false) }
    }
}

private struct BackdropField: UIViewRepresentable {
    let colors: [SIMD4<Float>]
    let blur: Float
    let reactivity: Double
    let flows: Bool
    let playing: Bool
    let pollLevels: () -> [Float]

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        var field: BackdropField
        private let clock = BackdropClockState()
        private let renderer: BackdropRenderer?

        init(_ field: BackdropField) {
            self.field = field
            renderer = MTLCreateSystemDefaultDevice().flatMap { try? BackdropRenderer(device: $0) }
        }

        var device: MTLDevice? { renderer?.device }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            if view.isPaused { view.setNeedsDisplay() }
        }

        func draw(in view: MTKView) {
            guard let renderer, view.bounds.width > 0, view.bounds.height > 0,
                  let drawable = view.currentDrawable else { return }
            let sample = clock.sample(at: Date().timeIntervalSinceReferenceDate, flows: field.flows, playing: field.playing,
                                      reactivity: field.reactivity, pollLevels: field.pollLevels)
            let bands = sample.energies.map { Float($0) }
            let scene = BackdropScene(
                size: SIMD2(Float(view.bounds.width), Float(view.bounds.height)),
                blur: field.blur,
                time: Float(sample.time),
                energy: bands.count > 3 ? SIMD4(bands[0], bands[1], bands[2], bands[3]) : .zero,
                lead: bands.count > 4 ? bands[4] : 0,
                colors: field.colors
            )
            renderer.render(scene, to: drawable.texture) { $0.present(drawable) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator.device)
        view.colorPixelFormat = BackdropRenderer.format
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 30
        view.isUserInteractionEnabled = false
        view.backgroundColor = UIColor(red: 2 / 255, green: 2 / 255, blue: 3 / 255, alpha: 1)
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.field = self
        let moving = flows && playing
        if view.isPaused == moving {
            view.enableSetNeedsDisplay = !moving
            view.isPaused = !moving
        }
        if !moving { view.setNeedsDisplay() }
    }
}
