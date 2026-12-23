// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 segmented pill control (`qml/components/SegmentedControl.qml`, `contract.md` §6):
/// pill track, sliding selection indicator with `Motion.elementMove`, and hover
/// tint under the indicator.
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

    @Namespace private var indicatorNamespace
    @State private var hoveredIndex: Int?
    @GestureState private var pressedIndex: Int? = nil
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

                Button {
                    guard segment.enabled else { return }
                    activated(index)
                } label: {
                    ZStack {
                        Capsule()
                            .fill(
                                pressedIndex == index && segment.enabled
                                    ? colors.layer1Active
                                    : (hoveredIndex == index && segment.enabled ? colors.layer1Hover : .clear)
                            )
                            .animation(Motion.animation(Motion.fast, still: still), value: hoveredIndex)
                            .animation(Motion.animation(Motion.fast, still: still), value: pressedIndex)

                        if selected {
                            Capsule()
                                .fill(indicator)
                                .matchedGeometryEffect(id: "selectionIndicator", in: indicatorNamespace)
                        }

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
                        .padding(.horizontal, horizontalPadding)
                        .animation(Motion.animation(Motion.fast, still: still), value: selected)
                    }
                    .frame(width: segmentWidth > 0 ? segmentWidth : nil, height: segmentHeight)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .scaleEffect(pressedIndex == index && segment.enabled ? 0.96 : 1)
                .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: pressedIndex)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .updating($pressedIndex) { _, state, _ in
                            if segment.enabled { state = index }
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
        .padding(inset)
        .background(Capsule().fill(track))
        .animation(built ? Motion.animation(Motion.elementMove, still: still) : nil, value: current)
        .onAppear {
            Task { @MainActor in built = true }
        }
    }
}
