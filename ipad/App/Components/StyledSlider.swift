// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 Expressive split-track slider with slim vertical handle and stop dot
/// (`qml/components/StyledSlider.qml`, `contract.md` §6).
struct StyledSlider: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still
    @Environment(\.isEnabled) private var isEnabled

    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let trackThickness: CGFloat
    let activeColor: Color?
    let inactiveColor: Color?
    let handleColor: Color?
    let customHandleLength: CGFloat?
    let stopIndicator: Bool
    /// the value in a bubble over the handle while it is held (`showValueTip`)
    let showsValueTip: Bool
    let valueText: ((Double) -> String)?
    let label: String
    let ended: (() -> Void)?
    let moved: (Double) -> Void

    @State private var dragging = false
    @State private var dragValue: Double?
    @GestureState private var gestureActive = false

    init(
        value: Double,
        in range: ClosedRange<Double> = 0 ... 1,
        step: Double = 0,
        trackThickness: CGFloat = 16,
        activeColor: Color? = nil,
        inactiveColor: Color? = nil,
        handleColor: Color? = nil,
        handleLength: CGFloat? = nil,
        stopIndicator: Bool = true,
        showsValueTip: Bool = false,
        valueText: ((Double) -> String)? = nil,
        label: String,
        ended: (() -> Void)? = nil,
        moved: @escaping (Double) -> Void
    ) {
        self.value = value
        self.range = range
        self.step = step
        self.trackThickness = trackThickness
        self.activeColor = activeColor
        self.inactiveColor = inactiveColor
        self.handleColor = handleColor
        self.customHandleLength = handleLength
        self.stopIndicator = stopIndicator
        self.showsValueTip = showsValueTip
        self.valueText = valueText
        self.label = label
        self.ended = ended
        self.moved = moved
    }

    private var shownValue: Double { dragValue ?? value }

    private var fraction: CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return CGFloat(min(max((shownValue - range.lowerBound) / span, 0), 1))
    }

    private var handleLength: CGFloat { customHandleLength ?? (trackThickness + 14) }
    private var handleThickness: CGFloat { dragging ? 2 : 4 }
    private var outerRadius: CGFloat { min(trackThickness / 2, 8) }
    private let gap: CGFloat = 4

    var body: some View {
        let active = activeColor ?? colors.primary
        let inactive = inactiveColor ?? colors.secondaryContainer
        let handle = handleColor ?? active
        let innerRadius = Appearance.rounding.unsharpen

        GeometryReader { proxy in
            let trackLength = max(1, proxy.size.width)
            let handleAt = fraction * trackLength
            let activeWidth = max(0, handleAt - gap - handleThickness / 2)
            let inactiveStart = handleAt + gap + handleThickness / 2
            let inactiveWidth = max(0, trackLength - inactiveStart)
            let midY = proxy.size.height / 2

            ZStack(alignment: .leading) {
                if activeWidth > 0.5 {
                    UnevenRoundedRectangle(
                        topLeadingRadius: outerRadius,
                        bottomLeadingRadius: outerRadius,
                        bottomTrailingRadius: innerRadius,
                        topTrailingRadius: innerRadius,
                        style: .circular
                    )
                    .fill(active)
                    .frame(width: activeWidth, height: trackThickness)
                    .position(x: activeWidth / 2, y: midY)
                }

                if inactiveWidth > 0.5 {
                    ZStack(alignment: .trailing) {
                        UnevenRoundedRectangle(
                            topLeadingRadius: innerRadius,
                            bottomLeadingRadius: innerRadius,
                            bottomTrailingRadius: outerRadius,
                            topTrailingRadius: outerRadius,
                            style: .circular
                        )
                        .fill(inactive)

                        if stopIndicator && inactiveWidth > 12 {
                            Circle()
                                .fill(colors.onSecondaryContainer)
                                .frame(width: 4, height: 4)
                                .padding(.trailing, 6 - 2)
                        }
                    }
                    .frame(width: inactiveWidth, height: trackThickness)
                    .position(x: inactiveStart + inactiveWidth / 2, y: midY)
                }

                Capsule(style: .circular)
                    .fill(handle)
                    .frame(width: handleThickness, height: handleLength)
                    .animation(Motion.animation(Motion.fast, still: still), value: dragging)
                    .position(x: handleAt, y: midY)

                if showsValueTip, let valueText {
                    // 8 over the handle, and half of its own 27
                    StyledToolTip(text: valueText(shownValue), visible: dragging)
                        .fixedSize()
                        .position(x: handleAt, y: midY - handleLength / 2 - 21.5)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($gestureActive) { _, state, _ in
                        state = true
                    }
                    .onChanged { gesture in
                        guard isEnabled else { return }
                        dragging = true
                        let rawFrac = min(max(Double(gesture.location.x / trackLength), 0), 1)
                        let next = snapped(range.lowerBound + rawFrac * (range.upperBound - range.lowerBound))
                        dragValue = next
                        moved(next)
                    }
                    .onEnded { gesture in
                        guard isEnabled else { return }
                        let rawFrac = min(max(Double(gesture.location.x / trackLength), 0), 1)
                        let next = snapped(range.lowerBound + rawFrac * (range.upperBound - range.lowerBound))
                        moved(next)
                        dragging = false
                        dragValue = nil
                        ended?()
                    }
            )
            .onChange(of: gestureActive) { _, activeNow in
                // Recover cleanly if a parent ScrollView cancels the drag before `onEnded`.
                if !activeNow && (dragging || dragValue != nil) {
                    dragging = false
                    dragValue = nil
                    ended?()
                }
            }
        }
        .frame(height: handleLength)
        .opacity(isEnabled ? 1 : 0.38)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(valueText?(shownValue) ?? (String(Int((fraction * 100).rounded())) + "%"))
        .accessibilityAdjustableAction { direction in
            let delta = step > 0 ? step : (range.upperBound - range.lowerBound) / 20
            let next = snapped(shownValue + (direction == .increment ? delta : -delta))
            moved(next)
            ended?()
        }
    }

    private func snapped(_ candidate: Double) -> Double {
        let clamped = min(max(candidate, range.lowerBound), range.upperBound)
        guard step > 0 else { return clamped }
        let steps = ((clamped - range.lowerBound) / step).rounded()
        return min(max(range.lowerBound + steps * step, range.lowerBound), range.upperBound)
    }
}
