// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 segmented pill control (`qml/components/SegmentedControl.qml`, `contract.md` §6):
/// pill track, sliding selection indicator with `Motion.elementMove`, and each
/// segment's hover and press tint under the indicator, its label over it.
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

    @Namespace private var places
    @State private var hoveredIndex: Int?
    @GestureState private var pressedIndex: Int? = nil
    @State private var pressPoint: CGPoint = .zero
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

    var body: some View {
        let track = trackColor ?? colors.surfaceContainerHigh
        let indicator = indicatorColor ?? colors.secondaryContainer
        let restForeground = contentColor ?? colors.onSurfaceVariant
        let selectedForeground = selectedContentColor ?? colors.onSecondaryContainer

        HStack(spacing: 0) {
            ForEach(segments.indices, id: \.self) { index in
                let segment = segments[index]
                let selected = index == current
                let foreground = selected ? selectedForeground : restForeground
                let accessName = segment.text.isEmpty ? segment.label : segment.text
                let down = pressedIndex == index && segment.enabled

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
                .matchedGeometryEffect(id: index, in: places)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .updating($pressedIndex) { _, state, _ in
                            if segment.enabled { state = index }
                        }
                        .onChanged { value in
                            if pressPoint != value.startLocation { pressPoint = value.startLocation }
                        }
                )
                .disabled(!segment.enabled)
                .opacity(segment.enabled ? 1 : 0.38)
                .onHover { inside in
                    if inside { hoveredIndex = index } else if hoveredIndex == index { hoveredIndex = nil }
                }
                .accessibilityLabel(accessName)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .help(segment.label)
            }
        }
        .background {
            ZStack {
                ForEach(segments.indices, id: \.self) { index in
                    SegmentTint(
                        hovered: hoveredIndex == index && segments[index].enabled,
                        pressed: pressedIndex == index && segments[index].enabled,
                        pressPoint: pressPoint,
                        radius: segmentHeight / 2
                    )
                    .matchedGeometryEffect(id: index, in: places, isSource: false)
                }
                if segments.indices.contains(current) {
                    Capsule(style: .circular)
                        .fill(indicator)
                        .matchedGeometryEffect(id: current, in: places, isSource: false)
                        .transition(.identity)
                }
            }
            .allowsHitTesting(false)
        }
        .padding(inset)
        .background(Capsule(style: .circular).fill(track))
        .animation(built ? Motion.animation(Motion.elementMove, still: still) : nil, value: current)
        .onAppear {
            Task { @MainActor in built = true }
        }
    }
}

/// A segment's hover and press tint, under the pill that slides over it.
private struct SegmentTint: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let hovered: Bool
    let pressed: Bool
    let pressPoint: CGPoint
    let radius: CGFloat

    var body: some View {
        ZStack {
            Capsule(style: .circular)
                .fill(colors.layer1Hover)
                .opacity(hovered ? 1 : 0)
                .animation(Motion.animation(Motion.fast, still: still), value: hovered)
            Ripple(
                color: colors.layer1Active,
                cornerRadius: radius,
                triggerPoint: pressPoint,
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
