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

    var body: some View {
        let player = app.player
        let durationMs = Double(player.durationMs)
        let enabled = player.hasSong && durationMs > 0
        let active = activeColor ?? colors.primary
        let track = trackColor ?? colors.secondaryContainer
        let running = player.playing && !still.reduceMotion && !still.performance && durationMs > 0
        let thickness = isExpanded ? expandedThickness : restThickness
        let handleWidth: CGFloat = isExpanded ? 4 : 0

        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !running && handover <= 0.001)) { timeline in
                let liveMs = dragging && dragPositionMs >= 0
                    ? dragPositionMs
                    : (running ? player.exactPositionMs() : Double(player.positionMs))
                let rawFraction = durationMs > 0 ? min(1, max(0, liveMs / durationMs)) : 0
                let shownFraction = rawFraction + (handoverFrom - rawFraction) * handover
                let phase = (shownAmplitude > 0.01 && running)
                    ? -(AmbientSpin.value(at: timeline.date) * 4.36).truncatingRemainder(dividingBy: 2 * .pi)
                    : 0

                ZStack(alignment: .leading) {
                    Canvas { context, size in
                        let midY = size.height / 2
                        let half = thickness * 0.5
                        let handleX = CGFloat(shownFraction) * size.width
                        let handleSpace = handleWidth > 0 ? gap + handleWidth * 0.5 : 0

                        // Played segment (wavy when playing, flat otherwise)
                        let activeEnd = handleX - handleSpace
                        if activeEnd > half {
                            var playedPath = Path()
                            if shownAmplitude <= 0.01 {
                                playedPath.move(to: CGPoint(x: half, y: midY))
                                playedPath.addLine(to: CGPoint(x: activeEnd, y: midY))
                            } else {
                                let steps = max(2, Int(ceil((activeEnd - half) / 2.0)))
                                for i in 0 ... steps {
                                    let x = half + (activeEnd - half) * CGFloat(i) / CGFloat(steps)
                                    let angle = 2 * .pi * Double(x) / Double(wavelength) + phase
                                    let y = midY + shownAmplitude * CGFloat(sin(angle))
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
                            let hx = min(max(handleWidth / 2, handleX), size.width - handleWidth / 2)
                            let rect = CGRect(x: hx - handleWidth / 2, y: midY - handleHeight / 2, width: handleWidth, height: handleHeight)
                            context.fill(Path(roundedRect: rect, cornerRadius: handleWidth / 2), with: .color(active))
                        }
                    }
                    .opacity(player.hasSong ? 1 : 0.45)

                    // A-B repeat section overlay
                    if durationMs > 0 && player.loopStartMs >= 0 {
                        let startX = width * CGFloat(min(1, Double(player.loopStartMs) / max(1, durationMs)))
                        let endX = player.loopEndMs >= 0
                            ? width * CGFloat(min(1, Double(player.loopEndMs) / max(1, durationMs)))
                            : startX
                        let pillW = max(3, (endX - startX).rounded())
                        let pillH = thickness + 8
                        Capsule()
                            .fill(active)
                            .opacity(player.loopActive ? 0.3 : 0.7)
                            .frame(width: pillW, height: pillH)
                            .offset(x: startX.rounded())
                            .allowsHitTesting(false)
                    }

                    // Hover / scrub preview tooltip
                    if showsPreview && enabled && (dragging || (hovered && hoverPreviewReady)) {
                        let pointerX = dragging && dragPositionMs >= 0 && durationMs > 0
                            ? CGFloat(dragPositionMs / durationMs) * width
                            : hoverX
                        let atMs = min(1, max(0, Double(pointerX / width))) * durationMs
                        let lyric = app.lyrics.synchronized ? app.lyrics.lineText(atMs: Int(atMs.rounded())) : ""
                        let text = lyric.isEmpty ? Format.playbackTime(atMs) : "\(Format.playbackTime(atMs))  ·  \(lyric)"
                        let halfTip = min(width / 2, max(24, tooltipWidth / 2))
                        StyledToolTipBubble(text: text)
                            .frame(maxWidth: min(420, max(120, width)))
                            .background(
                                GeometryReader { tipGeo in
                                    Color.clear
                                        .onAppear { tooltipWidth = tipGeo.size.width }
                                        .onChange(of: tipGeo.size.width) { _, w in tooltipWidth = w }
                                }
                            )
                            .position(x: min(max(halfTip, pointerX), max(halfTip, width - halfTip)), y: -18)
                            .allowsHitTesting(false)
                    }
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
            Motion.run(.timingCurve(0.22, 1, 0.36, 1, duration: 0.400), still: still) {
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
