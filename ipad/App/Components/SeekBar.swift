// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 Expressive seek bar: wavy played line while playing, slim track at
/// rest, thickened with handle while hovered or dragged, A-B loop range overlay,
/// and lyric/time preview tooltip (`qml/components/SeekBar.qml`, `shaders/wavy_progress.frag`,
/// `contract.md` §6).
struct SeekBar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    @Binding var expanded: Bool
    let activeColor: Color?
    let trackColor: Color?
    let showsPreview: Bool
    @Binding var scrubbing: Double?
    let followsCrossfade: Bool

    @State private var hovered = false
    @State private var hoverPreviewReady = false
    @State private var hoverDelayTask: Task<Void, Never>?
    @State private var hoverX: CGFloat = 0
    @State private var tooltipWidth: CGFloat = 88
    @State private var dragging = false
    @GestureState private var gestureDragging = false
    @State private var dragSongID: String?
    @State private var dragPositionMs: Double = -1
    @State private var lastSongID: String = ""
    @State private var lastTrackFraction: Double = 0
    @State private var handoverFrom: Double = 0
    @State private var handover: Double = 0
    @State private var shownAmplitude: CGFloat = 0

    private let restThickness: CGFloat = 4
    private let expandedThickness: CGFloat = 6
    private let wavelength: CGFloat = 34
    private let handleHeight: CGFloat = 18
    private let gap: CGFloat = 4

    init(
        expanded: Binding<Bool> = .constant(false),
        activeColor: Color? = nil,
        trackColor: Color? = nil,
        showsPreview: Bool = true,
        scrubbing: Binding<Double?> = .constant(nil),
        followsCrossfade: Bool = false
    ) {
        self._expanded = expanded
        self.activeColor = activeColor
        self.trackColor = trackColor
        self.showsPreview = showsPreview
        self._scrubbing = scrubbing
        self.followsCrossfade = followsCrossfade
    }

    private var isExpanded: Bool { expanded || hovered || dragging }

    private var targetAmplitude: CGFloat {
        guard app.player.playing, !still.reduceMotion, !still.noShapes else { return 0 }
        return isExpanded ? 2.4 : 1.6
    }

    private func lineThickness(_ expansion: CGFloat) -> CGFloat {
        restThickness + (expandedThickness - restThickness) * expansion
    }

    private func line(
        fraction: Double,
        phase: Double,
        amplitude: CGFloat,
        expansion: CGFloat,
        active: Color,
        track: Color
    ) -> some View {
        Canvas { context, size in
            let thickness = lineThickness(expansion)
            let handleWidth = 4 * expansion
            let midY = size.height / 2
            let half = thickness * 0.5
            let handleX = CGFloat(fraction) * size.width
            let handleSpace = handleWidth > 0 ? gap + handleWidth * 0.5 : 0

            // Played segment (wavy when playing, flat otherwise)
            let activeEnd = handleX - handleSpace
            if activeEnd > half {
                var playedPath = Path()
                if amplitude <= 0.01 {
                    playedPath.move(to: CGPoint(x: half, y: midY))
                    playedPath.addLine(to: CGPoint(x: activeEnd, y: midY))
                } else {
                    let steps = max(2, Int(ceil((activeEnd - half) / 2.0)))
                    for i in 0 ... steps {
                        let x = half + (activeEnd - half) * CGFloat(i) / CGFloat(steps)
                        let angle = 2 * .pi * Double(x) / Double(wavelength) + phase
                        let y = midY + amplitude * CGFloat(sin(angle))
                        if i == 0 { playedPath.move(to: CGPoint(x: x, y: y)) } else { playedPath.addLine(to: CGPoint(x: x, y: y)) }
                    }
                }
                context.stroke(playedPath, with: .color(active), style: StrokeStyle(lineWidth: thickness, lineCap: .round, lineJoin: .round))
            }

            // Remaining track
            let trackStart = handleX + (handleWidth > 0 ? handleSpace : gap)
            if trackStart < size.width - half {
                var restPath = Path()
                restPath.move(to: CGPoint(x: trackStart, y: midY))
                restPath.addLine(to: CGPoint(x: size.width - half, y: midY))
                context.stroke(restPath, with: .color(track), style: StrokeStyle(lineWidth: thickness, lineCap: .round))
            }

            // Handle pill
            if handleWidth > 0.2 {
                let rect = CGRect(x: handleX - handleWidth / 2, y: midY - handleHeight / 2, width: handleWidth, height: handleHeight)
                context.fill(Path(roundedRect: rect, cornerRadius: handleWidth / 2), with: .color(active))
            }
        }
    }

    /// The A-B repeat section over the line.
    @ViewBuilder
    private func loopSection(width: CGFloat, durationMs: Double, thickness: CGFloat, active: Color) -> some View {
        let player = app.player
        if durationMs > 0 && player.loopStartMs >= 0 {
            let startX = width * CGFloat(min(1, Double(player.loopStartMs) / max(1, durationMs)))
            let endX = player.loopEndMs >= 0
                ? width * CGFloat(min(1, Double(player.loopEndMs) / max(1, durationMs)))
                : startX
            Capsule(style: .circular)
                .fill(active)
                .opacity(player.loopActive ? 0.3 : 0.7)
                .frame(width: max(3, (endX - startX).rounded()), height: thickness + 8)
                .offset(x: startX.rounded())
                .allowsHitTesting(false)
        }
    }

    /// Where a press would land, with the line sung there.
    private func preview(width: CGFloat, durationMs: Double, shown: Bool) -> some View {
        let pointerX = dragging && dragPositionMs >= 0 && durationMs > 0
            ? CGFloat(dragPositionMs / durationMs) * width
            : hoverX
        let atMs = min(1, max(0, Double(pointerX / width))) * durationMs
        let lyric = shown && app.lyrics.synchronized ? app.lyrics.lineText(atMs: Int(atMs.rounded())) : ""
        let text = lyric.isEmpty ? Format.playbackTime(atMs) : "\(Format.playbackTime(atMs))  ·  \(lyric)"
        let halfTip = min(width / 2, tooltipWidth / 2)
        return CappedWidth(maximum: 420) {
            StyledToolTip(text: text, visible: shown)
        }
        .background(
            GeometryReader { tipGeo in
                Color.clear
                    .onAppear { tooltipWidth = tipGeo.size.width }
                    .onChange(of: tipGeo.size.width) { _, w in tooltipWidth = w }
            }
        )
        // 8 over the bar, and half of its own 27
        .position(x: min(max(halfTip, pointerX), max(halfTip, width - halfTip)), y: -21.5)
        .allowsHitTesting(false)
    }

    var body: some View {
        let player = app.player
        let durationMs = Double(player.durationMs)
        let enabled = player.hasSong && durationMs > 0
        let active = activeColor ?? colors.primary
        let track = trackColor ?? colors.secondaryContainer
        let running = player.playing && !still.reduceMotion && !still.performance && durationMs > 0
        let turning = SpinClock.shared.moving
        let tipShown = showsPreview && enabled && (dragging || (hovered && hoverPreviewReady))

        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            ZStack(alignment: .leading) {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !running && !turning)) { timeline in
                    let liveMs = dragging && dragPositionMs >= 0
                        ? dragPositionMs
                        : (running ? player.exactPositionMs() : Double(player.positionMs))
                    let fraction = durationMs > 0 ? min(1, max(0, liveMs / durationMs)) : 0
                    let phase = -(AmbientSpin.value(at: timeline.date) * 4.36).truncatingRemainder(dividingBy: 2 * .pi)

                    // a canvas takes its values as they are: `Eased` hands it
                    // those on the way, each along its own curve
                    Eased(value: CGFloat(handover)) { handoverNow in
                        Eased(value: isExpanded ? 1 : 0) { expansion in
                            ZStack(alignment: .leading) {
                                Eased(value: shownAmplitude) { amplitude in
                                    line(
                                        fraction: fraction + (handoverFrom - fraction) * Double(handoverNow),
                                        phase: phase,
                                        amplitude: amplitude,
                                        expansion: expansion,
                                        active: active,
                                        track: track
                                    )
                                }
                                .opacity(player.hasSong ? 1 : 0.45)

                                loopSection(
                                    width: width,
                                    durationMs: durationMs,
                                    thickness: lineThickness(expansion),
                                    active: active
                                )
                            }
                        }
                        .animation(Motion.animation(Motion.fast, still: still), value: isExpanded)
                    }
                }

                // Hover / scrub preview tooltip
                if showsPreview {
                    preview(width: width, durationMs: durationMs, shown: tipShown)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case let .active(location):
                    let wasHovered = hovered
                    hovered = true
                    hoverX = location.x
                    if !wasHovered {
                        hoverDelayTask?.cancel()
                        hoverPreviewReady = false
                        hoverDelayTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(200))
                            if !Task.isCancelled && hovered {
                                hoverPreviewReady = true
                            }
                        }
                    }
                case .ended:
                    hovered = false
                    hoverPreviewReady = false
                    hoverDelayTask?.cancel()
                    hoverDelayTask = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($gestureDragging) { _, state, _ in state = true }
                    .onChanged { gesture in
                        guard enabled else { return }
                        if !dragging {
                            dragging = true
                            dragSongID = player.current?.id
                        }
                        guard dragSongID == player.current?.id else { return }
                        let ms = min(1, max(0, Double(gesture.location.x / width))) * durationMs
                        dragPositionMs = ms
                        scrubbing = ms
                    }
                    .onEnded { gesture in
                        let commit = dragging && dragSongID == player.current?.id
                        let target = min(1, max(0, Double(gesture.location.x / width))) * durationMs
                        dragging = false
                        dragSongID = nil
                        dragPositionMs = -1
                        scrubbing = nil
                        if commit {
                            player.seek(ms: Int(target.rounded()))
                        }
                    }
            )
            .onChange(of: gestureDragging) { _, activeNow in
                if !activeNow && dragging {
                    dragging = false
                    dragSongID = nil
                    dragPositionMs = -1
                    scrubbing = nil
                }
            }
        }
        .frame(height: 24)
        .onAppear {
            shownAmplitude = targetAmplitude
            lastSongID = player.current?.id ?? ""
            expanded = hovered || dragging
        }
        .onDisappear {
            hoverDelayTask?.cancel()
            hoverDelayTask = nil
            expanded = false
        }
        .onChange(of: hovered || dragging) { _, next in
            if expanded != next { expanded = next }
        }
        .onChange(of: player.positionMs) { _, pos in
            if durationMs > 0 && player.current?.id == lastSongID {
                lastTrackFraction = min(1, max(0, Double(pos) / durationMs))
            }
        }
        .onChange(of: targetAmplitude) { _, next in
            Motion.run(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.400), still: still) {
                shownAmplitude = next
            }
        }
        .onChange(of: player.current?.id ?? "") { _, nextID in
            if nextID != lastSongID {
                let prevFraction = lastTrackFraction
                lastSongID = nextID
                lastTrackFraction = 0
                dragging = false
                dragSongID = nil
                dragPositionMs = -1
                scrubbing = nil
                if followsCrossfade && player.crossfadeMs > 0 && !still.reduceMotion && !still.performance {
                    handoverFrom = prevFraction
                    handover = 1
                    withAnimation(.timingCurve(0.65, 0, 0.35, 1, duration: Double(player.crossfadeMs) / 1000.0)) {
                        handover = 0
                    }
                } else {
                    handover = 0
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(tr("Playback position"))
        .accessibilityValue("\(Format.playbackTime(dragging && dragPositionMs >= 0 ? dragPositionMs : Double(player.positionMs))) / \(Format.playbackTime(durationMs))")
        .accessibilityAdjustableAction { direction in
            player.seekBy(ms: direction == .increment ? 5000 : -5000)
        }
    }
}

/// Hands its content a value on the way from one to the next, for a canvas,
/// which draws outside SwiftUI's own animation.
private struct Eased<Content: View>: View, Animatable {
    var value: CGFloat
    @ViewBuilder let content: (CGFloat) -> Content

    var animatableData: CGFloat {
        get { value }
        set { value = newValue }
    }

    var body: some View { content(value) }
}
