// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Numeric/character roller (`qml/components/RollingText.qml`): each changed
/// digit rolls independently over 250 ms OutCubic, or fades in place under
/// reduced motion.
struct RollingText: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let text: String
    let size: CGFloat
    let weight: Font.Weight
    let rounded: Bool
    let color: Color?
    let countsDown: Bool

    init(
        _ text: String,
        size: CGFloat = Appearance.fontSize.normal,
        weight: Font.Weight = .regular,
        rounded: Bool = false,
        color: Color? = nil,
        countsDown: Bool = true
    ) {
        self.text = text
        self.size = size
        self.weight = weight
        self.rounded = rounded
        self.color = color
        self.countsDown = countsDown
    }

    var body: some View {
        let chars = Array(text)
        HStack(spacing: 0) {
            ForEach(chars.indices, id: \.self) { index in
                RollingCell(
                    character: String(chars[index]),
                    size: size,
                    weight: weight,
                    rounded: rounded,
                    color: color ?? colors.onSurface,
                    countsDown: countsDown,
                    still: still
                )
            }
        }
    }
}

private struct RollingCell: View {
    let character: String
    let size: CGFloat
    let weight: Font.Weight
    let rounded: Bool
    let color: Color
    let countsDown: Bool
    let still: Stillness

    @State private var current: String
    @State private var previous: String = ""
    @State private var progress: CGFloat = 1
    @State private var cellHeight: CGFloat = 20

    init(
        character: String,
        size: CGFloat,
        weight: Font.Weight,
        rounded: Bool,
        color: Color,
        countsDown: Bool,
        still: Stillness
    ) {
        self.character = character
        self.size = size
        self.weight = weight
        self.rounded = rounded
        self.color = color
        self.countsDown = countsDown
        self.still = still
        self._current = State(initialValue: character)
    }

    var body: some View {
        let travel: CGFloat = still.reduceMotion ? 0 : cellHeight * (countsDown ? 1 : -1)
        // as wide as the new character; the old one is always there to roll away
        StyledText(current, size: size, weight: weight, color: color, lines: 1, tabular: true, rounded: rounded)
            .offset(y: -travel * (1 - progress))
            .opacity(Double(progress))
            .background(
                GeometryReader { proxy in
                    Color.clear.onAppear { cellHeight = max(1, proxy.size.height) }
                }
            )
            .overlay(alignment: .topLeading) {
                StyledText(previous, size: size, weight: weight, color: color, lines: 1, tabular: true, rounded: rounded)
                    .fixedSize()
                    .offset(y: travel * progress)
                    .opacity(Double(1 - progress))
                    .accessibilityHidden(true)
            }
            .clipped()
        .onChange(of: character) { _, next in
            guard next != current else { return }
            previous = current
            current = next
            if still.performance {
                progress = 1
                return
            }
            progress = 0
            withAnimation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.250)) {
                progress = 1
            }
        }
    }
}
