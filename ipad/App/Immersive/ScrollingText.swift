// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Text that scrolls horizontally when its contents overflow the available
/// width instead of eliding; still and elided with reduced motion or performance
/// mode (qml/immersive/ScrollingText.qml).
struct ScrollingText: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    var text: String
    var color: Color?
    var size: CGFloat
    var weight: Font.Weight
    var alignment: HorizontalAlignment
    var spacing: CGFloat
    var speed: CGFloat
    var pauseDuration: Double
    var running: Bool
    var rounded: Bool
    var animateChange: Bool
    var shrinkToFit: Bool

    @State private var containerWidth: CGFloat = 0
    @State private var textWidth: CGFloat = 0
    @State private var cycleOrigin = Date()

    init(
        text: String,
        color: Color? = nil,
        size: CGFloat = Appearance.fontSize.small,
        weight: Font.Weight = .regular,
        alignment: HorizontalAlignment = .center,
        spacing: CGFloat = 48,
        speed: CGFloat = 38,
        pauseDuration: Double = 2.0,
        running: Bool = true,
        rounded: Bool = false,
        animateChange: Bool = false,
        shrinkToFit: Bool = false
    ) {
        self.text = text
        self.color = color
        self.size = size
        self.weight = weight
        self.alignment = alignment
        self.spacing = spacing
        self.speed = speed
        self.pauseDuration = pauseDuration
        self.running = running
        self.rounded = rounded
        self.animateChange = animateChange
        self.shrinkToFit = shrinkToFit
    }

    private var resolvedColor: Color { color ?? colors.onSurface }
    private var overflows: Bool { containerWidth > 0 && textWidth > containerWidth + 0.5 }
    private var shouldScroll: Bool { overflows && running && !still.reduceMotion }
    private var scrollDistance: CGFloat { textWidth + spacing }
    private var travelDuration: Double { max(0.1, Double(scrollDistance / max(1, speed))) }
    private var targetEdge: CGFloat {
        min(0.12, max(0.04, containerWidth > 0 ? 24.0 / containerWidth : 0.08))
    }

    private func labelView(elided: Bool, animates: Bool = false) -> some View {
        StyledText(
            text,
            size: size,
            weight: weight,
            color: resolvedColor,
            lines: 1,
            rounded: rounded,
            animateChange: animates
        )
        .fixedSize(horizontal: !elided, vertical: true)
    }

    var body: some View {
        GeometryReader { geo in
            Group {
                if shouldScroll {
                    TimelineView(.animation) { timeline in
                        let elapsed = max(0, timeline.date.timeIntervalSince(cycleOrigin))
                        let cycle = pauseDuration + travelDuration
                        let phase = cycle > 0 ? elapsed.truncatingRemainder(dividingBy: cycle) : 0
                        let xOffset: CGFloat = phase <= pauseDuration
                            ? 0
                            : -scrollDistance * CGFloat((phase - pauseDuration) / travelDuration)

                        let currentScroll = max(0, -xOffset)
                        let remainingScroll = max(0, scrollDistance + xOffset)
                        let edgeDistance = min(currentScroll, remainingScroll)
                        let fadeProgress = min(1, edgeDistance / 24.0)
                        let leftEdge = targetEdge * fadeProgress
                        let rightEdge = targetEdge

                        HStack(spacing: spacing) {
                            labelView(elided: false)
                            labelView(elided: false)
                        }
                        .offset(x: xOffset)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
                        .mask {
                            LinearGradient(
                                stops: [
                                    .init(color: leftEdge > 0.001 ? .clear : .black, location: 0),
                                    .init(color: .black, location: leftEdge),
                                    .init(color: .black, location: 1 - rightEdge),
                                    .init(color: .clear, location: 1)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        }
                    }
                } else {
                    labelView(elided: overflows, animates: animateChange)
                        .frame(
                            width: geo.size.width,
                            height: geo.size.height,
                            alignment: alignment == .center ? .center : (alignment == .trailing ? .trailing : .leading)
                        )
                }
            }
            .onAppear { containerWidth = geo.size.width }
            .onChange(of: geo.size.width) { _, width in
                containerWidth = width
                cycleOrigin = Date()
            }
        }
        .clipped()
        .frame(maxWidth: shrinkToFit && textWidth > 0 ? textWidth + 1 : nil)
        .frame(height: measuredHeight)
        .background(
            labelView(elided: false)
                .hidden()
                .background(
                    GeometryReader { sample in
                        Color.clear
                            .preference(key: ScrollingTextWidthKey.self, value: ceil(sample.size.width))
                    }
                )
        )
        .onPreferenceChange(ScrollingTextWidthKey.self) { measured in
            textWidth = measured
        }
        .onChange(of: text) { _, _ in
            cycleOrigin = Date()
        }
        .onChange(of: shouldScroll) { _, _ in
            cycleOrigin = Date()
        }
        .animation(animateChange && !still.performance ? Motion.fast : nil, value: text)
    }

    private var measuredHeight: CGFloat {
        ceil(size * 1.32)
    }
}

private struct ScrollingTextWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
