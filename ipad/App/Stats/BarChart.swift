// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// Plays over the hours of a day or the days of a week: a rounded bar for each,
/// the busiest in the accent colour, and the figure on hover or tap (qml/stats/BarChart.qml).
struct BarChart: View {
    let values: [Int]
    let labels: [String]
    var labelEvery: Int
    var unit: String
    var chartHeight: CGFloat

    init(
        values: [Int],
        labels: [String],
        labelEvery: Int = 1,
        unit: String = tr("plays"),
        chartHeight: CGFloat = 140
    ) {
        self.values = values
        self.labels = labels
        self.labelEvery = labelEvery
        self.unit = unit
        self.chartHeight = chartHeight
    }

    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still
    @State private var hoveredIndex: Int?
    @State private var selectedIndex: Int?
    @State private var pressedIndex: Int?
    @State private var bouncedIndex: Int?
    @State private var revealed = false
    @State private var revealTask: Task<Void, Never>?
    @State private var bounceTask: Task<Void, Never>?

    private var maximum: Int {
        values.max() ?? 0
    }

    private var gap: CGFloat {
        values.count > 12 ? 4 : 10
    }

    private var reduced: Bool {
        still.performance || still.reduceMotion
    }

    private var effectiveRevealed: Bool {
        revealed || reduced
    }

    private var activeTooltipIndex: Int? {
        hoveredIndex ?? selectedIndex
    }

    private func startReveal() {
        revealTask?.cancel()
        revealTask = nil
        if reduced {
            revealed = true
            return
        }
        revealed = false
        revealTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            revealed = true
        }
    }

    private func tapBar(_ index: Int) {
        selectedIndex = selectedIndex == index ? nil : index
        UISelectionFeedbackGenerator().selectionChanged()
        guard !reduced else { return }
        bounceTask?.cancel()
        bouncedIndex = index
        bounceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            if bouncedIndex == index {
                bouncedIndex = nil
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let count = values.count
            let barWidth: CGFloat = count > 0
                ? max(2, (geo.size.width - gap * CGFloat(count - 1)) / CGFloat(count))
                : 0
            let radius = min(barWidth / 2, 10)

            ZStack(alignment: .topLeading) {
                HStack(alignment: .bottom, spacing: gap) {
                    ForEach(values.indices, id: \.self) { index in
                        let value = values[index]
                        let peak = value > 0 && value == maximum
                        let hovered = hoveredIndex == index
                        let selected = selectedIndex == index
                        let pressed = pressedIndex == index
                        let bounced = bouncedIndex == index
                        let highlighted = hovered || selected || pressed
                        let targetHeight: CGFloat = maximum > 0
                            ? max(value > 0 ? 6 : 0, chartHeight * CGFloat(value) / CGFloat(maximum))
                            : 0
                        let displayedHeight: CGFloat = effectiveRevealed ? targetHeight : 0
                        let revealDelay = min(0.18, Double(index) * 0.008)
                        let barScaleX: CGFloat = reduced ? 1 : (pressed ? 1.06 : (bounced ? 1.08 : 1))
                        let barScaleY: CGFloat = reduced ? 1 : (pressed ? 0.94 : (bounced ? 1.04 : 1))
                        let label = index < labels.count ? labels[index] : ""
                        let tooltip = (label.isEmpty ? "" : label + " · ")
                            + value.formatted(.number.locale(Strings.locale)) + " " + unit

                        Button {
                            TouchTracker.shared.press {
                                tapBar(index)
                            }
                        } label: {
                            VStack(spacing: 0) {
                                ZStack(alignment: .bottom) {
                                    RoundedRectangle(cornerRadius: radius, style: .circular)
                                        .fill(colors.onSurface.opacity(pressed ? 0.10 : (highlighted ? 0.07 : 0.04)))
                                        .frame(width: barWidth, height: chartHeight)
                                        .animation(
                                            still.performance ? nil : .easeOut(duration: 0.12),
                                            value: highlighted
                                        )

                                    RoundedRectangle(cornerRadius: radius, style: .circular)
                                        .fill(
                                            peak ? (highlighted ? colors.primaryHover : colors.primary)
                                                : highlighted ? colors.tertiary
                                                : colors.primary.opacity(0.45)
                                        )
                                        .frame(width: barWidth, height: displayedHeight)
                                        .scaleEffect(x: barScaleX, y: barScaleY, anchor: .bottom)
                                        .animation(
                                            reduced ? nil : .easeOut(duration: 0.55).delay(revealDelay),
                                            value: revealed
                                        )
                                        .animation(
                                            reduced ? nil : .easeOut(duration: 0.55),
                                            value: targetHeight
                                        )
                                        .animation(
                                            still.performance ? nil : .easeOut(duration: 0.12),
                                            value: highlighted
                                        )
                                        .animation(
                                            Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still),
                                            value: pressed
                                        )
                                        .animation(
                                            Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still),
                                            value: bounced
                                        )
                                }
                                .frame(width: barWidth, height: chartHeight)

                                Spacer(minLength: 0)

                                if labelEvery > 0 && index % labelEvery == 0 && index < labels.count {
                                    StyledText(
                                        label,
                                        size: Appearance.fontSize.smallest,
                                        color: (peak || highlighted) ? colors.primary : colors.outline,
                                        lines: 1
                                    )
                                    .fixedSize()
                                } else {
                                    Color.clear.frame(height: 1)
                                }
                            }
                            .frame(width: barWidth, height: chartHeight + 26)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainPressStyle(pressed: Binding(
                            get: { pressedIndex == index },
                            set: { down in
                                if down {
                                    pressedIndex = index
                                } else if pressedIndex == index {
                                    pressedIndex = nil
                                }
                            }
                        )))
                        .onHover { inside in
                            hoveredIndex = inside ? index : (hoveredIndex == index ? nil : hoveredIndex)
                        }
                        .help(tooltip)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(tooltip)
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                    }
                }

                Group {
                    if let index = activeTooltipIndex, values.indices.contains(index) {
                        let value = values[index]
                        let label = index < labels.count ? labels[index] : ""
                        let tooltip = (label.isEmpty ? "" : label + " · ")
                            + value.formatted(.number.locale(Strings.locale)) + " " + unit
                        let centerX = CGFloat(index) * (barWidth + gap) + barWidth / 2
                        let clampedX = min(max(centerX, 60), max(60, geo.size.width - 60))

                        StyledText(
                            tooltip,
                            size: Appearance.fontSize.smaller,
                            weight: .medium,
                            color: colors.onTooltip,
                            lines: 1
                        )
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: Appearance.rounding.verySmall, style: .circular)
                                .fill(colors.tooltip)
                        )
                        .position(x: clampedX, y: 12)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                    }
                }
                .animation(Motion.animation(Motion.fast, still: still), value: activeTooltipIndex)
            }
        }
        .frame(height: chartHeight + 26)
        .onAppear {
            startReveal()
        }
        .onDisappear {
            revealTask?.cancel()
            revealTask = nil
            bounceTask?.cancel()
            bounceTask = nil
            revealed = false
            selectedIndex = nil
            pressedIndex = nil
            bouncedIndex = nil
        }
        .onChange(of: values) { _, _ in
            selectedIndex = nil
            hoveredIndex = nil
        }
        .onChange(of: reduced) { _, isReduced in
            if isReduced {
                revealTask?.cancel()
                revealTask = nil
                bounceTask?.cancel()
                bounceTask = nil
                revealed = true
                bouncedIndex = nil
            }
        }
    }
}
