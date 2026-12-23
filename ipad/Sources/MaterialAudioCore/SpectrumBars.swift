// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The bars of one visualizer between the analyser and the screen
/// (src/render/SpectrumItem): where each stands, where it is going and how far
/// the whole has dimmed. A view steps it once for every frame it draws.
final class SpectrumBars {
    /// pull on a paused bar, levels per second squared: a full bar lands in about half a second
    private static let pauseGravity: Float = 8
    private static let pauseFade = 0.35
    /// how long after the music stops everything has come to rest
    static let settling = 0.8

    private(set) var style = SpectrumStyle()
    private(set) var levels: [Float] = []
    private(set) var targets: [Float] = []
    private(set) var opacity = 1.0
    private var fallVelocities: [Float] = []
    private var active = false
    private var loading = false
    private var fade: (from: Double, to: Double, elapsed: Double)?
    private var lastStep: Double?

    var isMoving: Bool {
        levels.count == targets.count && zip(levels, targets).contains { abs($0 - $1) >= 0.0005 }
    }
    var wantsFrames: Bool { !levels.isEmpty && (active || loading || isMoving || fade != nil) }

    /// One frame: aims the bars at the bands and moves them on to `time`, in
    /// seconds. Asked again for the moment it is at, it changes nothing.
    func step(to time: Double, style: SpectrumStyle, active: Bool, bands: [Float], loadingPhase: Float?) {
        let first = levels.isEmpty
        let restyled = style != self.style
        self.style = style
        if first || restyled || active != self.active || (loadingPhase != nil) != loading {
            self.active = active
            loading = loadingPhase != nil
            let rest = active || loading ? 1 : style.inactiveOpacity
            // one that appears already paused starts dim; paused on screen, it
            // dims as its bars fall
            if first || restyled {
                opacity = rest
                fade = nil
            } else if abs(rest - opacity) >= 0.001 || fade != nil {
                fade = (opacity, rest, 0)
            }
        }
        aim(bands: bands, loadingPhase: loadingPhase)
        guard time != lastStep else { return }
        let elapsed = lastStep.map { time - $0 } ?? 1.0 / 60
        lastStep = time
        advance(elapsed)
    }

    private func aim(bands: [Float], loadingPhase: Float?) {
        let count = style.barCount
        var next: [Float]
        if let loadingPhase {
            // bars sweep across and wait a moment; a ring pulses down both sides
            // at once, then waits longer, so it reads as a breath round the cover
            next = style.radial ? SpectrumShaping.ringLoadingPulse(count: count, phase: loadingPhase, rest: 0.45)
                : SpectrumShaping.loadingPulse(count: count, phase: loadingPhase, rest: 0.22)
        } else if !active {
            // paused: aim every bar at rest, and let them fall there
            next = [Float](repeating: 0, count: count)
        } else {
            switch style.layout {
            case .compact: next = SpectrumShaping.compact(bands, count: count)
            case .ascending: next = SpectrumShaping.bassExpanded(bands, perSide: count)
            case .mirrored:
                let side = SpectrumShaping.bassExpanded(bands, perSide: style.count)
                next = side + side.reversed()
            }
        }
        next = next.map { level in
            let level = level.isFinite ? min(max(level, 0), 1) : 0
            return min(max(style.baseLevel + style.levelScale * pow(level, style.responseExponent), 0), 1)
        }
        if targets.count == next.count, !zip(targets, next).contains(where: { abs($0 - $1) >= 0.002 }) { return }
        targets = next
        if levels.count != next.count {
            levels = next
            fallVelocities = [Float](repeating: 0, count: next.count)
        }
    }

    /// One frame's worth of easing.
    func advance(_ seconds: Double) {
        let frame = Float(min(max(seconds, 1.0 / 240), 1.0 / 15))
        let falling = !active && !loading
        for index in levels.indices {
            let difference = targets[index] - levels[index]
            var next: Float
            if falling, difference < 0 {
                // nothing drives the bars once playback stops, so they drop under
                // gravity instead of easing out on the music's release
                fallVelocities[index] += Self.pauseGravity * frame
                next = max(targets[index], levels[index] - fallVelocities[index] * frame)
            } else {
                fallVelocities[index] = 0
                let constant = max(difference > 0 ? style.riseDuration : style.animationDuration, 0.005)
                next = levels[index] + difference * (1 - exp(-frame / constant))
            }
            if abs(targets[index] - next) < 0.0005 {
                next = targets[index]
                fallVelocities[index] = 0
            }
            levels[index] = next
        }
        if var fade {
            fade.elapsed += max(0, seconds)
            let left = 1 - min(1, fade.elapsed / Self.pauseFade)
            opacity = fade.to + (fade.from - fade.to) * left * left * left
            self.fade = left > 0 ? fade : nil
        }
    }

    // MARK: Geometry

    struct Bar: Equatable { var x: Double, width: Double, height: Double }

    private func rangeWeight(_ index: Int) -> Float {
        let count = levels.count
        guard style.bassRangeFalloff > 0, count > 1 else { return 1 }
        let distance = style.layout == .mirrored
            ? Float(min(index, count - 1 - index)) / Float(max(count / 2 - 1, 1))
            : Float(index) / Float(count - 1)
        return 1 - style.bassRangeFalloff * min(distance, 1)
    }

    /// The bars of a row that fills `width` by `height`.
    func row(width: Double, height: Double) -> [Bar] {
        let count = levels.count
        guard count > 0, width > 0, height > 0 else { return [] }
        let spacing = min(Double(style.spacing), max(0, (width - Double(count)) / Double(max(count - 1, 1))))
        let bar = max(0, width - spacing * Double(count - 1)) / Double(count)
        // a bar at rest reads as a dot rather than a flattened pill
        let resting = max(Double(style.minimumHeight), bar)
        return levels.indices.map { index in
            Bar(x: Double(index) * (bar + spacing), width: bar,
                height: min(height, max(resting, height * Double(levels[index] * rangeWeight(index)))))
        }
    }

    /// The outline of a row's wave: a smooth line through the bar tops,
    /// levelled out to the row's ends.
    func rowOutline(width: Double, height: Double) -> [CGPoint] {
        let bars = row(width: width, height: height)
        guard let first = bars.first, let last = bars.last else { return [] }
        func top(_ bar: Bar) -> Double { height - min(height, bar.height + height * 0.04) }
        let tips = [CGPoint(x: 0, y: top(first))]
            + bars.map { CGPoint(x: $0.x + $0.width / 2, y: top($0)) }
            + [CGPoint(x: width, y: top(last))]
        return Self.smooth(tips)
    }

    /// Catmull-Rom through the points as cubic béziers, eight steps a segment,
    /// its ends clamped.
    static func smooth(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count > 1 else { return points }
        let steps = 8
        func at(_ index: Int) -> CGPoint { points[min(max(index, 0), points.count - 1)] }
        var curve: [CGPoint] = []
        curve.reserveCapacity((points.count - 1) * steps + 1)
        for segment in 0 ..< points.count - 1 {
            let p0 = at(segment - 1), p1 = at(segment), p2 = at(segment + 1), p3 = at(segment + 2)
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            for step in 0 ..< steps {
                let t = Double(step) / Double(steps), u = 1 - t
                let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                curve.append(CGPoint(x: a * p1.x + b * c1.x + c * c2.x + d * p2.x,
                                     y: a * p1.y + b * c1.y + c * c2.y + d * p2.y))
            }
        }
        curve.append(points[points.count - 1])
        return curve
    }

    /// A ring's bars, in an item whose shorter side is `edge`. The feet stand
    /// under the round cover, whose wavy cut is where the bars appear.
    struct Ring: Equatable {
        /// from the centre
        var foot: Double
        var barWidth: Double
        /// from the foot
        var lengths: [Double]
        /// The angle a bar stands at, clockwise from the right: they begin at the
        /// top, each half a step on, so that the two sides match.
        func angle(_ index: Int) -> Double {
            -.pi / 2 + 2 * .pi * (Double(index) + 0.5) / Double(lengths.count)
        }
    }

    func ring(edge: Double) -> Ring {
        let count = levels.count
        let inner = edge / 2 * SpectrumStyle.innerRadiusRatio
        let barWidth = max(1.5, 2 * .pi * inner / Double(max(count, 1)) - Double(style.spacing))
        // where a bar shows from at rest, clear of the artwork's circle
        let restCircle = inner + edge / 2 * SpectrumStyle.gapRatio
        let foot = inner * 0.8
        let longest = max(1, edge / 2 - restCircle)
        let resting = max(Double(style.minimumHeight), barWidth, longest * 0.18)
        let travel = max(0, longest - resting)
        return Ring(foot: foot, barWidth: barWidth, lengths: levels.indices.map { index in
            restCircle - foot + resting + travel * Double(levels[index] * rangeWeight(index))
        })
    }

    /// The radius of a ring's wave at eight points between every two bars, from
    /// the first bar all the way round to it again.
    func ringOutline(edge: Double) -> [Double] {
        let ring = ring(edge: edge)
        let count = ring.lengths.count
        guard count >= 3 else { return [] }
        var radii = ring.lengths.map { ring.foot + $0 + edge / 2 * 0.05 }
        // two passes of a 1-2-1 average round off a lone bar without flattening the ring
        for _ in 0 ..< 2 {
            radii = (0 ..< count).map { index in
                (radii[(index + count - 1) % count] + 2 * radii[index] + radii[(index + 1) % count]) / 4
            }
        }
        let steps = 8
        return (0 ... count * steps).map { point in
            let segment = (point / steps) % count
            let t = Double(point % steps) / Double(steps)
            let r0 = radii[(segment + count - 1) % count], r1 = radii[segment]
            let r2 = radii[(segment + 1) % count], r3 = radii[(segment + 2) % count]
            let linear = (r2 - r0) * t
            let square = (2 * r0 - 5 * r1 + 4 * r2 - r3) * t * t
            let cube = (3 * r1 - r0 - 3 * r2 + r3) * t * t * t
            return 0.5 * (2 * r1 + linear + square + cube)
        }
    }
}
