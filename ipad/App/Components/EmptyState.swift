// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Page placeholder: a symbol on a spring-in tonal Material shape with stickers
/// behind it, title, description, and optional action button
/// (`qml/components/EmptyState.qml`, `contract.md` §6).
struct EmptyState: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let symbol: String
    let shape: String
    let title: String
    let description: String
    let actionText: String
    let actionSymbol: String
    let action: () -> Void

    @State private var badgeScale: CGFloat = 1
    @State private var badgeRotation: Double = 0

    init(
        symbol: String = "music_note",
        shape: String? = nil,
        title: String,
        description: String = "",
        actionText: String = "",
        actionSymbol: String = "",
        action: @escaping () -> Void = {}
    ) {
        self.symbol = symbol
        self.shape = shape ?? Self.defaultShape(for: symbol)
        self.title = title
        self.description = description
        self.actionText = actionText
        self.actionSymbol = actionSymbol
        self.action = action
    }

    static func defaultShape(for symbol: String) -> String {
        switch symbol {
        case "search_off": return "ghostish"
        case "music_note": return "heart"
        case "lyrics": return "bun"
        case "queue_music": return "clamShell"
        case "push_pin": return "clover4"
        case "album": return "sunny"
        case "star": return "heart"
        case "cloud_off", "wifi_off": return "pixelCircle"
        default: return "cookie9"
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Stickers(title, count: 3, minimumSize: 16, maximumSize: 30, strength: 1.8)
                    .frame(width: 190, height: 120)

                MaterialShape(still.noShapes ? "circle" : shape)
                    .fill(colors.secondaryContainer)
                    .frame(width: 80, height: 80)

                Symbol(symbol, size: 34, fill: 1, color: colors.onSecondaryContainer)
            }
            // the stickers belong to the badge, and spring in with it
            .scaleEffect(badgeScale)
            .rotationEffect(.degrees(badgeRotation))
            .frame(height: 80)

            TitleText(title, size: Appearance.fontSize.larger, color: colors.onSurface, lines: nil)
                .multilineTextAlignment(.center)

            if !description.isEmpty {
                StyledText(description, color: colors.onSurfaceVariant, lines: nil)
                    .multilineTextAlignment(.center)
            }

            if !actionText.isEmpty {
                TextButton(
                    actionText,
                    variant: .filled,
                    symbol: actionSymbol.isEmpty ? nil : actionSymbol,
                    action: action
                )
                .frame(height: 48, alignment: .bottom)
            }
        }
        .frame(maxWidth: 420)
        .onAppear {
            guard !still.performance else { return }
            badgeScale = 0.4
            badgeRotation = -60
            withAnimation(Motion.outBack(0.700, overshoot: 2.2)) {
                badgeScale = 1
            }
            withAnimation(Motion.outBack(0.900, overshoot: 1.4)) {
                badgeRotation = 0
            }
        }
    }
}
