// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Apple Music-style 3-dot indicator for >=5s intro and interlude gaps
/// (qml/player/LyricRest.qml). Smoothly fills across each third with a subtle
/// breathing pulse when active, and renders 3 static dots when inactive or
/// under reduced-motion / performance mode.
struct LyricRest: View {
    @Environment(AppModel.self) private var app
    @Environment(\.stillness) private var still

    var startMs: Int = 0
    var endMs: Int = 0
    var active: Bool = false
    var fontSize: CGFloat = 22
    var color: Color = .primary

    private var animated: Bool {
        active && app.lyrics.synchronized && !still.reduceMotion && !still.performance
    }

    private var clockRunning: Bool {
        animated && app.player.playing
    }

    private var dotSize: CGFloat {
        max(6, (fontSize * 0.34).rounded())
    }

    private var dotSpacing: CGFloat {
        max(4, (dotSize * 0.75).rounded())
    }

    private var rowHeight: CGFloat {
        max(dotSize, (fontSize * 1.15).rounded())
    }

    private func dotMetrics(index: Int, playhead: Double, playing: Bool) -> (opacity: Double, scale: CGFloat) {
        guard animated else {
            return (active ? 0.72 : 0.55, 1)
        }
        let duration = max(1.0, Double(endMs - startMs))
        let elapsed = playhead - Double(startMs)
        let remaining = Double(endMs) - playhead
        let progress = min(1.0, max(0.0, elapsed / duration))

        let exitFactor: Double
        if duration <= 900 || remaining >= 450 {
            exitFactor = 1
        } else {
            let t = min(1.0, max(0.0, remaining / 450.0))
            exitFactor = t * t * (3.0 - 2.0 * t)
        }

        let sliceStart = Double(index) / 3.0
        let sliceEnd = Double(index + 1) / 3.0
        let raw = min(1.0, max(0.0, (progress - sliceStart) / (sliceEnd - sliceStart)))
        let fill = raw * raw * (3.0 - 2.0 * raw)

        let opacity = (0.28 + 0.72 * fill) * exitFactor
        let breath = playing ? 0.5 + 0.5 * sin(elapsed * 0.0035 - Double(index) * 0.85) : 0.5
        let swell = sin(.pi * raw)
        let baseScale: Double
        if raw <= 0 {
            baseScale = 0.86 + 0.04 * breath
        } else if raw >= 1 {
            baseScale = 1.0 + 0.04 * (breath - 0.5)
        } else {
            baseScale = 0.86 + 0.14 * fill + 0.10 * swell + 0.03 * (breath - 0.5)
        }
        let scale = CGFloat(baseScale * (0.82 + 0.18 * exitFactor))
        return (opacity, scale)
    }

    var body: some View {
        // Subscribe to observable position/offset only while paused (matching
        // LyricText.swift), so seeking while paused updates without invalidating
        // views during playback.
        let staticPlayhead: Double = animated && !clockRunning
            ? Double(app.player.positionMs - app.lyrics.offsetMs)
            : 0
        let playing = app.player.playing

        TimelineView(.animation(paused: !clockRunning)) { _ in
            let playhead = animated ? (clockRunning ? app.lyrics.playheadMs() : staticPlayhead) : 0
            HStack(spacing: dotSpacing) {
                ForEach(0 ..< 3, id: \.self) { index in
                    let metrics = dotMetrics(index: index, playhead: playhead, playing: playing)
                    Circle()
                        .fill(color)
                        .frame(width: dotSize, height: dotSize)
                        .scaleEffect(metrics.scale)
                        .opacity(metrics.opacity)
                }
            }
            .frame(height: rowHeight)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("Instrumental"))
    }
}
