// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Shelf section heading: `ShapeIcon`, rounded `TitleText`, `WavyLine`, and
/// optional tonal `"See All"` button (`qml/components/SectionHeader.qml`, `contract.md` §6).
struct SectionHeader: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let title: String
    let symbol: String
    let iconShape: String
    let seeAll: (() -> Void)?

    @State private var hovered = false
    @State private var iconPressed = false
    @State private var iconPulsed = false
    @State private var pulseTask: Task<Void, Never>?
    @State private var availableWidth: CGFloat = 600

    init(
        _ title: String,
        symbol: String,
        iconShape: String = "cookie9",
        seeAll: (() -> Void)? = nil
    ) {
        self.title = title
        self.symbol = symbol
        self.iconShape = iconShape
        self.seeAll = seeAll
    }

    var body: some View {
        Group {
            if seeAll == nil {
                row(iconOnly: false)
            } else {
                // the button drops its words where they and the title do not fit
                ViewThatFits(in: .horizontal) {
                    row(iconOnly: false)
                    row(iconOnly: true)
                }
            }
        }
        .frame(height: 40)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { availableWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, w in availableWidth = w }
            }
        )
        .onHover { hovered = $0 }
        .onDisappear {
            iconPressed = false
            iconPulsed = false
            pulseTask?.cancel()
            pulseTask = nil
        }
    }

    private func pulseIcon() {
        guard !still.performance && !still.reduceMotion else { return }
        pulseTask?.cancel()
        iconPulsed = true
        pulseTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(320))
            if !Task.isCancelled { iconPulsed = false }
        }
    }

    private func row(iconOnly: Bool) -> some View {
        HStack(spacing: 0) {
            if !symbol.isEmpty {
                Button {
                    TouchTracker.shared.press(pulseIcon)
                } label: {
                    ShapeIcon(
                        symbol,
                        shape: iconShape,
                        size: 34,
                        iconSize: 18,
                        hovered: hovered || iconPressed || iconPulsed
                    )
                    .scaleEffect(iconPressed ? 0.92 : 1)
                    .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: iconPressed)
                }
                .buttonStyle(PlainPressStyle(pressed: $iconPressed))
                .accessibilityHidden(true)
                .padding(.trailing, 12)
            }

            TitleText(
                title,
                size: availableWidth < 320 ? Appearance.fontSize.larger : Appearance.fontSize.title,
                color: colors.onSurface,
                lines: 1
            )
            .layoutPriority(1)

            // at least 12 before the button; the squiggle is 16 from the title
            // and 14 from the button, and shows once it is longer than 24
            Color.clear
                .frame(minWidth: seeAll == nil ? 0 : 12, idealWidth: 24, maxWidth: .infinity)
                .frame(height: 8)
                .overlay(alignment: .leading) {
                    GeometryReader { proxy in
                        let length = proxy.size.width - 30
                        if length > 24 {
                            WavyLine(color: colors.outlineVariant)
                                .frame(width: length, height: 8)
                                .offset(x: 16)
                        }
                    }
                }

            if let seeAll {
                TextButton(
                    tr("See All"),
                    variant: .tonal,
                    symbol: "arrow_forward",
                    iconOnly: iconOnly,
                    compactSize: availableWidth < 280 ? 32 : 40
                ) {
                    pulseIcon()
                    seeAll()
                }
            }
        }
    }
}
