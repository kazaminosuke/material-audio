// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// Material 3 segmented pill control (`qml/components/SegmentedControl.qml`, `contract.md` §6):
/// pill track, sliding selection indicator with `Motion.elementMove`, and each
/// segment's hover and press tint under the indicator, its label over it. A
/// finger that rests on it or slides along it takes the indicator with it.
struct SegmentedControl: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let segments: [Segment]
    let current: Int
    let trackColor: Color?
    let indicatorColor: Color?
    let contentColor: Color?
    let selectedContentColor: Color?
    let segmentHeight: CGFloat
    let horizontalPadding: CGFloat
    let iconSize: CGFloat
    let segmentWidth: CGFloat
    let activated: (Int) -> Void

    @State private var hoveredIndex: Int?
    @State private var pressedIndex: Int?
    /// The middle of the pill while a finger takes it along.
    @State private var heldAt: Double?
    /// From the finger to the pill's middle, when it took hold of the pill itself.
    @State private var grip: Double = 0
    @State private var under: Int?
    @State private var built = false

    private let inset: CGFloat = 4

    init(
        _ segments: [Segment],
        current: Int,
        trackColor: Color? = nil,
        indicatorColor: Color? = nil,
        contentColor: Color? = nil,
        selectedContentColor: Color? = nil,
        segmentHeight: CGFloat = 36,
        horizontalPadding: CGFloat = 14,
        iconSize: CGFloat = 20,
        segmentWidth: CGFloat = 0,
        activated: @escaping (Int) -> Void
    ) {
        self.segments = segments
        self.current = current
        self.trackColor = trackColor
        self.indicatorColor = indicatorColor
        self.contentColor = contentColor
        self.selectedContentColor = selectedContentColor
        self.segmentHeight = segmentHeight
        self.horizontalPadding = horizontalPadding
        self.iconSize = iconSize
        self.segmentWidth = segmentWidth
        self.activated = activated
    }

    /// The one whose label is lit: the pill's, wherever it is.
    private var lit: Int { heldAt == nil ? current : (under ?? current) }

    private func layout(_ anchors: [Int: Anchor<CGRect>], in proxy: GeometryProxy) -> SegmentTrack {
        SegmentTrack(segments.indices.map { index in
            let frame = anchors[index].map { proxy[$0] } ?? .zero
            return .init(start: frame.minX, width: frame.width, enabled: segments[index].enabled)
        })
    }

    private func touched(_ event: TouchPadEvent, on track: SegmentTrack) {
        switch event {
        case let .pressed(down, point):
            pressedIndex = down ? track.segment(at: point.x) : nil
        case let .tapped(point):
            guard let index = track.segment(at: point.x), segments[index].enabled else { return }
            activated(index)
        case let .began(point):
            let pill = track.segments.indices.contains(current) ? track.segments[current] : nil
            // taken hold of itself it keeps its place under the finger, or it comes to it
            if let pill, point.x >= pill.start, point.x < pill.start + pill.width {
                grip = pill.start + pill.width / 2 - point.x
            } else {
                grip = 0
            }
            pressedIndex = nil
            under = track.nearest(to: point.x + grip)
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(Motion.animation(Motion.fast, still: still)) { heldAt = point.x + grip }
        case let .moved(point):
            guard heldAt != nil else { return }
            let next = track.nearest(to: point.x + grip)
            if next != under {
                under = next
                UISelectionFeedbackGenerator().selectionChanged()
            }
            withAnimation(still.performance ? nil : .interactiveSpring(response: 0.14, dampingFraction: 0.86)) {
                heldAt = point.x + grip
            }
        case let .ended(point):
            guard heldAt != nil else { return }
            let chosen = track.nearest(to: point.x + grip)
            // the owner moves `current` in the same turn, and the pill goes there from the finger
            withAnimation(Motion.animation(Motion.elementMove, still: still)) {
                heldAt = nil
                under = nil
            }
            if let chosen, chosen != current { activated(chosen) }
        case .cancelled:
            withAnimation(Motion.animation(Motion.elementMove, still: still)) {
                heldAt = nil
                under = nil
            }
        }
    }

    @ViewBuilder
    private func pill(_ track: SegmentTrack, color: Color) -> some View {
        let held = heldAt.flatMap { track.pill(at: $0) }
        let rest = track.segments.indices.contains(current) ? track.segments[current] : nil
        let middle = held?.middle ?? rest.map { $0.start + $0.width / 2 }
        let width = held?.width ?? rest?.width
        if let middle, let width, width > 0 {
            Capsule(style: .circular)
                .fill(color)
                // held it swells a little, out to the edge of the track
                .frame(width: width + (held == nil ? 0 : inset), height: segmentHeight + (held == nil ? 0 : inset))
                .shadow(color: Color.black.opacity(held == nil ? 0 : 0.22), radius: 5, y: 1)
                .position(x: middle, y: segmentHeight / 2)
        }
    }

    var body: some View {
        let trackFill = trackColor ?? colors.surfaceContainerHigh
        let indicator = indicatorColor ?? colors.secondaryContainer
        let restForeground = contentColor ?? colors.onSurfaceVariant
        let selectedForeground = selectedContentColor ?? colors.onSecondaryContainer

        HStack(spacing: 0) {
            ForEach(segments.indices, id: \.self) { index in
                let segment = segments[index]
                let selected = index == lit
                let foreground = selected ? selectedForeground : restForeground
                let accessName = segment.text.isEmpty ? segment.label : segment.text
                let down = pressedIndex == index && segment.enabled

                // the finger is the pad's, over all of them; this is for the
                // keyboard, the pointer's label and VoiceOver
                Button {
                    guard segment.enabled else { return }
                    activated(index)
                } label: {
                    HStack(spacing: 6) {
                        if !segment.symbol.isEmpty {
                            Symbol(segment.symbol, size: iconSize, fill: selected ? 1 : 0, color: foreground)
                        }
                        if !segment.text.isEmpty {
                            StyledText(
                                segment.text,
                                size: Appearance.fontSize.smallie,
                                weight: .medium,
                                color: foreground,
                                lines: 1
                            )
                            .minimumScaleFactor(min(10, Appearance.fontSize.smallie) / Appearance.fontSize.smallie)
                        }
                    }
                    .animation(Motion.animation(Motion.fast, still: still), value: selected)
                    .padding(.horizontal, horizontalPadding)
                    .frame(width: segmentWidth > 0 ? segmentWidth : nil, height: segmentHeight)
                    .modifier(PressSquish(pressed: down))
                    .contentShape(Capsule(style: .circular))
                }
                .buttonStyle(SegmentStyle())
                .anchorPreference(key: SegmentFrames.self, value: .bounds) { [index: $0] }
                .disabled(!segment.enabled)
                .opacity(segment.enabled ? 1 : 0.38)
                .onHover { inside in
                    if inside { hoveredIndex = index } else if hoveredIndex == index { hoveredIndex = nil }
                }
                .accessibilityLabel(accessName)
                .accessibilityAddTraits(index == current ? [.isSelected] : [])
                .help(segment.label)
            }
        }
        .backgroundPreferenceValue(SegmentFrames.self) { anchors in
            GeometryReader { proxy in
                let track = layout(anchors, in: proxy)
                ZStack(alignment: .topLeading) {
                    ForEach(track.segments.indices, id: \.self) { index in
                        SegmentTint(
                            hovered: hoveredIndex == index && segments[index].enabled,
                            pressed: pressedIndex == index && segments[index].enabled,
                            radius: segmentHeight / 2
                        )
                        .frame(width: track.segments[index].width, height: segmentHeight)
                        .offset(x: track.segments[index].start)
                    }
                    pill(track, color: indicator)
                }
            }
            .allowsHitTesting(false)
        }
        .overlayPreferenceValue(SegmentFrames.self) { anchors in
            GeometryReader { proxy in
                let track = layout(anchors, in: proxy)
                TouchPad { touched($0, on: track) }
                    .padding(.vertical, -inset)
            }
        }
        .padding(inset)
        .background(Capsule(style: .circular).fill(trackFill))
        .animation(built ? Motion.animation(Motion.elementMove, still: still) : nil, value: current)
        .onAppear {
            Task { @MainActor in built = true }
        }
    }
}

private struct SegmentFrames: PreferenceKey {
    static let defaultValue: [Int: Anchor<CGRect>] = [:]
    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// A segment's hover and press tint, under the pill that slides over it.
private struct SegmentTint: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let hovered: Bool
    let pressed: Bool
    let radius: CGFloat

    var body: some View {
        ZStack {
            Capsule(style: .circular)
                .fill(colors.layer1Hover)
                .opacity((hovered || pressed) ? 1 : 0)
                .animation(Motion.animation(Motion.fast, still: still), value: hovered)
                .animation(Motion.animation(Motion.fast, still: still), value: pressed)
            Ripple(
                color: colors.layer1Active,
                cornerRadius: radius,
                pressed: pressed
            )
        }
    }
}

/// `RippleButton`'s squish: wide segments barely move.
private struct PressSquish: ViewModifier {
    @Environment(\.stillness) private var still

    let pressed: Bool

    @State private var width: CGFloat = 40

    func body(content: Content) -> some View {
        content
            .scaleEffect(pressed ? 1 - min(0.1, 5 / max(width, 1)) : 1)
            .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: pressed)
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { width = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, w in width = w }
                }
            )
    }
}

/// The label as it is: the system's plain style dims it while pressed.
private struct SegmentStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
