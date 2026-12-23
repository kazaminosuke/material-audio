// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Plays over the hours of a day or the days of a week: a rounded bar for each,
/// the busiest in the accent colour, and the figure on hover (qml/stats/BarChart.qml).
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

    private var maximum: Int {
        values.max() ?? 0
    }

    private var gap: CGFloat {
        values.count > 12 ? 4 : 10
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
                        let barHeight: CGFloat = maximum > 0
                            ? max(value > 0 ? 6 : 0, chartHeight * CGFloat(value) / CGFloat(maximum))
                            : 0
                        let label = index < labels.count ? labels[index] : ""
                        let tooltip = (label.isEmpty ? "" : label + " · ")
                            + value.formatted(.number.locale(Strings.locale)) + " " + unit

                        VStack(spacing: 0) {
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: radius, style: .continuous)
                                    .fill(colors.onSurface.opacity(0.04))
                                    .frame(width: barWidth, height: chartHeight)

                                RoundedRectangle(cornerRadius: radius, style: .continuous)
                                    .fill(
                                        peak ? colors.primary
                                            : hovered ? colors.tertiary
                                            : colors.primary.opacity(0.45)
                                    )
                                    .frame(width: barWidth, height: barHeight)
                                    .animation(
                                        still.performance ? nil : .easeOut(duration: 0.55),
                                        value: barHeight
                                    )
                                    .animation(
                                        still.performance ? nil : .easeOut(duration: 0.12),
                                        value: hovered
                                    )
                            }
                            .frame(width: barWidth, height: chartHeight)

                            Spacer(minLength: 0)

                            if labelEvery > 0 && index % labelEvery == 0 && index < labels.count {
                                StyledText(
                                    label,
                                    size: Appearance.fontSize.smallest,
                                    color: peak ? colors.primary : colors.outline,
                                    lines: 1
                                )
                                .fixedSize()
                            } else {
                                Color.clear.frame(height: 1)
                            }
                        }
                        .frame(width: barWidth, height: chartHeight + 26)
                        .contentShape(Rectangle())
                        .onHover { inside in
                            hoveredIndex = inside ? index : (hoveredIndex == index ? nil : hoveredIndex)
                        }
                        .onTapGesture {
                            hoveredIndex = hoveredIndex == index ? nil : index
                        }
                        .help(tooltip)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(tooltip)
                    }
                }

                if let index = hoveredIndex, values.indices.contains(index) {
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
                        RoundedRectangle(cornerRadius: Appearance.rounding.verySmall, style: .continuous)
                            .fill(colors.tooltip)
                    )
                    .position(x: clampedX, y: 12)
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(height: chartHeight + 26)
    }
}
