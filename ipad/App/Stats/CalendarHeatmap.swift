// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The last year a day a square, a week a column with Monday at the top, each
/// square as deep in the accent colour as that day was busy (qml/stats/CalendarHeatmap.qml).
struct CalendarHeatmap: View {
    let weeks: [[Int]]
    let months: [(index: Int, name: String)]
    let maximum: Int

    init(weeks: [[Int]], months: [(index: Int, name: String)], maximum: Int) {
        self.weeks = weeks
        self.months = months
        self.maximum = maximum
    }

    @Environment(\.scheme) private var colors: MaterialScheme
    @State private var pointedWeek: Int?
    @State private var pointedDay: Int?
    @State private var measuredWidth: CGFloat = 540

    private let dayLabelsWidth: CGFloat = 30
    private let gap: CGFloat = 3
    private let levelOpacities: [Double] = [0, 0.3, 0.5, 0.75, 1]

    private func level(for count: Int) -> Int {
        if count <= 0 || maximum <= 0 { return 0 }
        return min(4, Int(ceil(4.0 * Double(count) / Double(maximum))))
    }

    private func dateOf(week: Int, day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Strings.locale
        let today = calendar.startOfDay(for: Date())
        let weekday = (calendar.component(.weekday, from: today) + 5) % 7 // Mon = 0 ... Sun = 6
        let monday = calendar.date(byAdding: .day, value: -weekday, to: today) ?? today
        let delta = -7 * (weeks.count - 1 - week) + day
        return calendar.date(byAdding: .day, value: delta, to: monday) ?? today
    }

    private func shortWeekday(_ mondayOffset: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Strings.locale
        // shortWeekdaySymbols starts on Sunday (index 0); Monday is index 1
        let symbols = formatter.shortWeekdaySymbols ?? ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        return symbols[(mondayOffset + 1) % 7]
    }

    private func shortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Strings.locale
        formatter.dateStyle = .short
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    private func squareColor(depth: Int) -> Color {
        if depth == 0 {
            return colors.onSurface.opacity(0.06)
        }
        return colors.primary.opacity(levelOpacities[min(max(depth, 0), 4)])
    }

    private func cellSize(for totalWidth: CGFloat) -> CGFloat {
        guard !weeks.isEmpty else { return 12 }
        let raw = (totalWidth - dayLabelsWidth - gap * CGFloat(weeks.count - 1)) / CGFloat(weeks.count)
        return max(6, min(16, raw))
    }

    var body: some View {
        GeometryReader { geo in
            let cell = cellSize(for: geo.size.width)
            let step = cell + gap
            let gridWidth = max(0, CGFloat(weeks.count) * step - gap)
            let gridHeight = 7 * step - gap
            let cornerRadius = max(2, cell / 4)

            ZStack(alignment: .topLeading) {
                // Month labels over their first week
                ForEach(Array(months.enumerated()), id: \.offset) { _, entry in
                    StyledText(
                        entry.name,
                        size: Appearance.fontSize.smallest,
                        color: colors.outline,
                        lines: 1
                    )
                    .fixedSize()
                    .offset(x: dayLabelsWidth + CGFloat(entry.index) * step, y: 0)
                }

                // Monday, Wednesday and Friday down the side
                ForEach([0, 2, 4], id: \.self) { row in
                    StyledText(
                        shortWeekday(row),
                        size: Appearance.fontSize.smallest,
                        color: colors.outline,
                        lines: 1
                    )
                    .frame(width: dayLabelsWidth - 4, height: cell, alignment: .leading)
                    .offset(x: 0, y: 20 + CGFloat(row) * step)
                }

                // Heatmap grid drawn in Canvas for zero per-square view overhead
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in
                        for (weekIdx, days) in weeks.enumerated() {
                            let x = CGFloat(weekIdx) * step
                            for dayIdx in 0 ..< min(7, days.count) {
                                let count = days[dayIdx]
                                guard count >= 0 else { continue }
                                let y = CGFloat(dayIdx) * step
                                let rect = CGRect(x: x, y: y, width: cell, height: cell)
                                let path = Path(roundedRect: rect, cornerRadius: cornerRadius)
                                context.fill(path, with: .color(squareColor(depth: level(for: count))))
                            }
                        }
                    }
                    .frame(width: gridWidth, height: gridHeight)

                    if let w = pointedWeek, let d = pointedDay,
                       weeks.indices.contains(w), weeks[w].indices.contains(d),
                       weeks[w][d] >= 0 {
                        let count = weeks[w][d]
                        let countText = count == 1 ? tr("%n play", n: count) : tr("%n plays", n: count)
                        let tip = countText + " · " + shortDate(dateOf(week: w, day: d))

                        RoundedRectangle(cornerRadius: cornerRadius + 1.5, style: .circular)
                            .strokeBorder(colors.onSurface, lineWidth: 1.5)
                            .frame(width: cell + 3, height: cell + 3)
                            .offset(x: CGFloat(w) * step - 1.5, y: CGFloat(d) * step - 1.5)
                            .allowsHitTesting(false)

                        let tipX = min(max(CGFloat(w) * step + cell / 2, 60), max(60, gridWidth - 60))
                        let tipY = max(14, CGFloat(d) * step - 18)
                        StyledText(
                            tip,
                            size: Appearance.fontSize.smaller,
                            weight: .medium,
                            color: colors.onTooltip,
                            lines: 1
                        )
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: Appearance.rounding.verySmall, style: .circular)
                                .fill(colors.tooltip)
                        )
                        .position(x: tipX, y: tipY)
                        .allowsHitTesting(false)
                    }
                }
                .frame(width: gridWidth, height: gridHeight)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(location):
                        let w = Int(floor(location.x / step))
                        let d = Int(floor(location.y / step))
                        if weeks.indices.contains(w), weeks[w].indices.contains(d), weeks[w][d] >= 0 {
                            pointedWeek = w
                            pointedDay = d
                        } else {
                            pointedWeek = nil
                            pointedDay = nil
                        }
                    case .ended:
                        pointedWeek = nil
                        pointedDay = nil
                    }
                }
                .overlay {
                    // a tap marks a day until the next one, a finger that slides shows each
                    TouchPad { event in
                        func point(at location: CGPoint) {
                            let w = Int(floor(location.x / step))
                            let d = Int(floor(location.y / step))
                            guard weeks.indices.contains(w), weeks[w].indices.contains(d), weeks[w][d] >= 0 else { return }
                            pointedWeek = w
                            pointedDay = d
                        }
                        switch event {
                        case let .tapped(location):
                            let before = (pointedWeek, pointedDay)
                            point(at: location)
                            if before == (pointedWeek, pointedDay) {
                                pointedWeek = nil
                                pointedDay = nil
                            }
                        case let .began(location), let .moved(location):
                            point(at: location)
                        case .ended, .cancelled:
                            pointedWeek = nil
                            pointedDay = nil
                        case .pressed:
                            break
                        }
                    }
                }
                .offset(x: dayLabelsWidth, y: 20)

                // Key: Less, the 5 steps, More
                HStack(spacing: 4) {
                    StyledText(tr("Less"), size: Appearance.fontSize.smallest, color: colors.outline, lines: 1)
                    ForEach(0 ..< 5, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 3, style: .circular)
                            .fill(squareColor(depth: index))
                            .frame(width: 11, height: 11)
                    }
                    StyledText(tr("More"), size: Appearance.fontSize.smallest, color: colors.outline, lines: 1)
                }
                .frame(width: max(0, dayLabelsWidth + gridWidth), height: 20 + 7 * step + 28, alignment: .bottomTrailing)
                .allowsHitTesting(false)
            }
            .onAppear { measuredWidth = geo.size.width }
            .onChange(of: geo.size.width) { _, w in measuredWidth = w }
        }
        .frame(height: 20 + 7 * (cellSize(for: measuredWidth) + gap) + 28)
    }
}
