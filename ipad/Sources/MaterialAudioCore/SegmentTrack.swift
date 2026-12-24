// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Where the pill of a segmented control is while a finger takes it along: it
/// is as wide as the segment it is over, and on the way between two of them its
/// width is on the way as well.
public struct SegmentTrack: Equatable, Sendable {
    public struct Segment: Equatable, Sendable {
        public var start: Double
        public var width: Double
        public var enabled: Bool
        public init(start: Double, width: Double, enabled: Bool = true) {
            self.start = start
            self.width = width
            self.enabled = enabled
        }
        var middle: Double { start + width / 2 }
    }

    public struct Pill: Equatable, Sendable {
        public var middle: Double
        public var width: Double
    }

    /// from left to right
    public var segments: [Segment]
    /// How far the pill gives way past the ends.
    public static let stretch = 6.0

    public init(_ segments: [Segment]) { self.segments = segments }

    /// The pill with its middle taken to `x`.
    public func pill(at x: Double) -> Pill? {
        guard let first = segments.first, let last = segments.last else { return nil }
        if x <= first.middle {
            return Pill(middle: first.middle - Self.give(first.middle - x), width: first.width)
        }
        if x >= last.middle {
            return Pill(middle: last.middle + Self.give(x - last.middle), width: last.width)
        }
        for (left, right) in zip(segments, segments.dropFirst()) where x <= right.middle {
            let along = (x - left.middle) / max(0.001, right.middle - left.middle)
            return Pill(middle: x, width: left.width + (right.width - left.width) * along)
        }
        return Pill(middle: last.middle, width: last.width)
    }

    /// The segment a pill let go at `x` goes to; one that cannot be chosen is passed over.
    public func nearest(to x: Double) -> Int? {
        segments.indices.filter { segments[$0].enabled }
            .min { abs(segments[$0].middle - x) < abs(segments[$1].middle - x) }
    }

    /// The segment under a tap at `x`.
    public func segment(at x: Double) -> Int? {
        guard let first = segments.first, let last = segments.last else { return nil }
        if x < first.start { return 0 }
        if x >= last.start + last.width { return segments.count - 1 }
        return segments.lastIndex { x >= $0.start }
    }

    private static func give(_ past: Double) -> Double {
        stretch * (1 - 1 / (1 + max(0, past) / 40))
    }
}
