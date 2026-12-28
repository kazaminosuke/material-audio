// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Cover artwork clipped to a rounded rectangle, circle, scalloped edge, or
/// turning squiggle ring over a procedural record sleeve placeholder
/// (`qml/components/ArtworkImage.qml`, `shaders/rounded_image.frag`, `contract.md` §6).
struct ArtworkImage: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still
    @Environment(\.displayScale) private var displayScale

    let url: String?
    let radius: CGFloat
    let circular: Bool
    let placeholder: String
    let fallbackKey: String
    let crop: Bool
    let squiggle: Bool
    let squiggleTurning: Bool
    let border: Bool
    let squiggleColor: Color?
    let squiggleFollowsPlayback: Bool
    let crossfade: Bool
    let fades: Bool
    let waviness: CGFloat

    #if canImport(UIKit)
    @State private var frontImage: UIImage?
    @State private var backImage: UIImage?
    @State private var loadedURL: String = ""
    @State private var frontOpacity: Double = 1
    #endif
    @State private var hovered = false
    @State private var boxSize: CGSize = CGSize(width: 64, height: 64)
    @State private var waveDrift = DriftClock(speed: 2 * .pi / 2.4, period: 2 * .pi)
    @State private var squiggleDrift = DriftClock(speed: 1, period: 2 * .pi)
    @State private var trailingWaviness: CGFloat = 0
    @State private var squiggleTrailing = false
    @State private var coasting = false
    @State private var waveTrailTask: Task<Void, Never>?
    @State private var squiggleTrailTask: Task<Void, Never>?
    @State private var coastTask: Task<Void, Never>?

    private static let wavelength: CGFloat = 22
    private static let maximumPixelSize = 2048
    private static let trailMs = 280
    private static let coastMs = 720

    init(
        _ url: String?,
        radius: CGFloat = Appearance.sizes.artworkRadius,
        circular: Bool = false,
        placeholder: String = "music_note",
        fallbackKey: String = "",
        crop: Bool = false,
        squiggle: Bool = true,
        squiggleTurning: Bool = false,
        border: Bool = false,
        squiggleColor: Color? = nil,
        squiggleFollowsPlayback: Bool = false,
        crossfade: Bool = false,
        fades: Bool = true,
        waviness: CGFloat = 0
    ) {
        self.url = url
        self.radius = radius
        self.circular = circular
        self.placeholder = placeholder
        self.fallbackKey = fallbackKey
        self.crop = crop
        self.squiggle = squiggle
        self.squiggleTurning = squiggleTurning
        self.border = border
        self.squiggleColor = squiggleColor
        self.squiggleFollowsPlayback = squiggleFollowsPlayback
        self.crossfade = crossfade
        self.fades = fades
        self.waviness = waviness
    }

    private var normalizedURL: String { url ?? "" }
    private var resolvedFallbackKey: String {
        if !fallbackKey.isEmpty { return fallbackKey }
        return normalizedURL.isEmpty ? placeholder : normalizedURL
    }

    private var decodePixels: Int {
        let side = max(boxSize.width, boxSize.height)
        let raw = Int(ceil(side * displayScale / 32.0)) * 32
        return min(Self.maximumPixelSize, max(16, raw))
    }

    private var motionAllowed: Bool {
        !still.noShapes && !still.reduceMotion && !still.performance
    }

    var body: some View {
        let effectiveWaviness: CGFloat = still.noShapes
            ? 0
            : (abs(waviness) > 0.01 ? waviness : (motionAllowed ? trailingWaviness : 0))
        let squiggleEffectiveActive = squiggleTurning || hovered || (squiggleTrailing && motionAllowed)

        GeometryReader { proxy in
            let size = proxy.size
            let minSide = min(size.width, size.height)
            let showsSquiggle = circular && squiggle && !still.noShapes && minSide >= 40
            let squiggleThickness = max(2, minSide * 0.02)
            let squiggleAmplitude = max(1.4, squiggleThickness * 0.7)
            let squiggleMiddle = minSide / 2 - squiggleAmplitude - squiggleThickness / 2 - 0.75
            let squiggleWaves = max(8.0, (2 * .pi * Double(squiggleMiddle) / Double(8 * squiggleThickness)).rounded())
            let turning = showsSquiggle && !still.reduceMotion && !still.performance && (squiggleFollowsPlayback
                ? SpinClock.shared.moving
                : squiggleEffectiveActive)
            let waving = !showsSquiggle && abs(effectiveWaviness) > 0.01 && !still.reduceMotion && !still.performance
            let driftActive = (!showsSquiggle && waving) || (showsSquiggle && !squiggleFollowsPlayback && turning)
            let paused = still.performance || still.reduceMotion || (!turning && !waving && !coasting)

            TimelineView(.animation(paused: paused)) { timeline in
                let wavePhase = waveDrift.step(at: timeline.date, active: abs(effectiveWaviness) > 0.01 && !still.noShapes, reduceMotion: still.reduceMotion)
                let squigglePhase: Double = {
                    guard showsSquiggle else { return 0 }
                    if squiggleFollowsPlayback {
                        return (squiggleWaves * 0.1 * AmbientSpin.value(at: timeline.date)).truncatingRemainder(dividingBy: 2 * .pi)
                    }
                    squiggleDrift.speed = squiggleWaves * 0.075
                    return squiggleDrift.step(at: timeline.date, active: squiggleEffectiveActive, reduceMotion: still.reduceMotion)
                }()

                let effectiveRadius = circular ? minSide / 2 : radius
                let content = artworkStack(size: size)

                ZStack {
                    if showsSquiggle {
                        let insetRadius = max(1, squiggleMiddle - 2 * squiggleThickness)
                        content
                            .clipShape(
                                ArtworkSquiggleShape(
                                    radius: insetRadius,
                                    amplitude: squiggleAmplitude,
                                    waves: squiggleWaves,
                                    phase: squigglePhase
                                )
                            )

                        ArtworkSquiggleShape(
                            radius: squiggleMiddle,
                            amplitude: squiggleAmplitude,
                            waves: squiggleWaves,
                            phase: squigglePhase
                        )
                        .stroke(squiggleColor ?? colors.primary, style: StrokeStyle(lineWidth: squiggleThickness, lineCap: .round, lineJoin: .round))
                    } else {
                        let shape = RoundedRectangle(cornerRadius: effectiveRadius, style: .circular)
                        content
                            .clipShape(
                                WavyPillShape(
                                    amplitude: effectiveWaviness,
                                    wavelength: Self.wavelength,
                                    phase: wavePhase,
                                    cornerRadius: effectiveRadius
                                )
                            )
                            .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: effectiveWaviness)
                            .overlay {
                                if border && abs(effectiveWaviness) < 0.01 {
                                    shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                                }
                            }
                    }
                }
                .frame(width: size.width, height: size.height)
            }
            .onAppear { boxSize = size }
            .onChange(of: size) { _, next in boxSize = next }
            .onChange(of: driftActive, initial: true) { wasActive, isActive in
                if isActive {
                    coastTask?.cancel()
                    coastTask = nil
                    coasting = true
                } else if wasActive && motionAllowed {
                    coastTask?.cancel()
                    coasting = true
                    coastTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(Self.coastMs))
                        guard !Task.isCancelled else { return }
                        coasting = false
                        waveDrift.resetClock()
                        squiggleDrift.resetClock()
                    }
                } else {
                    coastTask?.cancel()
                    coastTask = nil
                    coasting = false
                    waveDrift.resetClock()
                    squiggleDrift.resetClock()
                }
            }
        }
        .onHover { hovered = $0 }
        .onChange(of: waviness, initial: true) { oldValue, newValue in
            if abs(newValue) > 0.01 {
                waveTrailTask?.cancel()
                waveTrailTask = nil
                if motionAllowed { trailingWaviness = newValue }
            } else if abs(oldValue) > 0.01 && motionAllowed {
                waveTrailTask?.cancel()
                trailingWaviness = oldValue
                waveTrailTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(Self.trailMs))
                    guard !Task.isCancelled else { return }
                    trailingWaviness = 0
                }
            } else {
                waveTrailTask?.cancel()
                waveTrailTask = nil
                trailingWaviness = 0
            }
        }
        .onChange(of: squiggleTurning, initial: true) { wasTurning, isTurning in
            if isTurning {
                squiggleTrailTask?.cancel()
                squiggleTrailTask = nil
                if motionAllowed { squiggleTrailing = true }
            } else if wasTurning && motionAllowed {
                squiggleTrailTask?.cancel()
                squiggleTrailing = true
                squiggleTrailTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(Self.trailMs))
                    guard !Task.isCancelled else { return }
                    squiggleTrailing = false
                }
            } else {
                squiggleTrailTask?.cancel()
                squiggleTrailTask = nil
                squiggleTrailing = false
            }
        }
        .onChange(of: motionAllowed) { _, allowed in
            if !allowed {
                waveTrailTask?.cancel()
                waveTrailTask = nil
                squiggleTrailTask?.cancel()
                squiggleTrailTask = nil
                coastTask?.cancel()
                coastTask = nil
                trailingWaviness = 0
                squiggleTrailing = false
                coasting = false
                waveDrift.resetClock()
                squiggleDrift.resetClock()
            } else {
                if abs(waviness) > 0.01 { trailingWaviness = waviness }
                if squiggleTurning { squiggleTrailing = true }
            }
        }
        .onDisappear {
            hovered = false
            waveTrailTask?.cancel()
            waveTrailTask = nil
            squiggleTrailTask?.cancel()
            squiggleTrailTask = nil
            coastTask?.cancel()
            coastTask = nil
            trailingWaviness = 0
            squiggleTrailing = false
            coasting = false
            waveDrift.resetClock()
            squiggleDrift.resetClock()
        }
        #if canImport(UIKit)
        .task(id: "\(normalizedURL)|\(decodePixels)") {
            await loadArtwork()
        }
        #endif
    }

    @ViewBuilder
    private func artworkStack(size: CGSize) -> some View {
        #if canImport(UIKit)
        let cached = frontImage ?? ArtworkLoader.shared.cachedImage(normalizedURL, pixels: decodePixels)
        ZStack {
            if cached == nil || frontOpacity < 1 {
                if crossfade, let backImage {
                    fittedImage(backImage, in: size)
                } else {
                    let sleeve = ArtworkLoader.shared.fallbackCover(
                        key: resolvedFallbackKey,
                        dark: colors.dark,
                        pixels: max(64, decodePixels)
                    )
                    Image(uiImage: sleeve)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                }
            }
            if let image = cached {
                fittedImage(image, in: size)
                    .opacity(frontOpacity)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        #else
        colors.surfaceContainerHighest
        #endif
    }

    #if canImport(UIKit)
    @ViewBuilder
    private func fittedImage(_ uiImage: UIImage, in size: CGSize) -> some View {
        let imgAspect = uiImage.size.height > 0 ? uiImage.size.width / uiImage.size.height : 1
        let fitNonSquare = !crop && abs(imgAspect - 1) > 0.02
        ZStack {
            if fitNonSquare {
                colors.surfaceContainerHighest
                Image(uiImage: uiImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                Image(uiImage: uiImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    @MainActor
    private func loadArtwork() async {
        let target = normalizedURL
        if target.isEmpty {
            backImage = nil
            frontImage = nil
            loadedURL = ""
            frontOpacity = 1
            return
        }
        if let hit = ArtworkLoader.shared.cachedImage(target, pixels: decodePixels) {
            if loadedURL != target && crossfade { backImage = frontImage }
            frontImage = hit
            loadedURL = target
            frontOpacity = 1
            return
        }
        if !crossfade && loadedURL != target {
            backImage = nil
            frontImage = nil
            loadedURL = ""
            frontOpacity = 1
        }
        let fetched = await ArtworkLoader.shared.image(target, pixels: decodePixels)
        guard !Task.isCancelled else { return }
        guard let fetched else {
            backImage = nil
            frontImage = nil
            loadedURL = ""
            frontOpacity = 1
            return
        }
        let sameCover = loadedURL == target
        if !sameCover && crossfade { backImage = frontImage }
        frontImage = fetched
        loadedURL = target
        if fades && !sameCover && !still.performance {
            frontOpacity = 0
            withAnimation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.280)) {
                frontOpacity = 1
            }
        } else {
            frontOpacity = 1
        }
    }
    #endif
}

private struct ArtworkSquiggleShape: Shape {
    var radius: CGFloat
    var amplitude: CGFloat
    var waves: Double
    var phase: Double

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let steps = max(72, Int(ceil(waves * 14)))
        var path = Path()
        for i in 0 ..< steps {
            let turn = 2 * .pi * Double(i) / Double(steps)
            let r = Double(radius) + Double(amplitude) * sin(waves * turn - phase)
            let pt = CGPoint(x: Double(center.x) + r * sin(turn), y: Double(center.y) - r * cos(turn))
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        return path
    }
}
