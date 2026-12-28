// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A genre to explore: a two-colour gradient with a big faint shape of its own
/// cut off by the corner, its symbol on it, turning when hovered (qml/library/GenreCard.qml).
struct GenreCard: View {
    let name: String
    let symbol: String
    let startColor: Color
    let endColor: Color
    var width: CGFloat?
    let action: () -> Void

    init(
        name: String,
        symbol: String,
        startColor: Color,
        endColor: Color,
        width: CGFloat? = nil,
        action: @escaping () -> Void
    ) {
        self.name = name
        self.symbol = symbol
        self.startColor = startColor
        self.endColor = endColor
        self.width = width
        self.action = action
    }

    @Environment(\.stillness) private var still
    @State private var hovered = false
    @State private var pressed = false
    @State private var pressSeen = false
    @State private var pressBeganAt: Date?
    @State private var pressEndedAt: Date?
    @State private var tapBouncing = false
    @State private var tapBounceTask: Task<Void, Never>?
    @State private var tiltAcross: Double = 0
    @State private var tiltDown: Double = 0

    private static let tapBounceMs = 150

    private static let shapes = [
        "flower", "cookie9", "clover4", "sunny", "puffy", "ghostish", "bun",
        "heart", "softBoom", "pixelCircle", "clover8", "gem", "arch", "fan",
    ]

    /// The genre's own shape, from its name.
    private var shapeName: String {
        var hash: UInt32 = 0
        for codeUnit in name.utf16 {
            hash = hash &* 31 &+ UInt32(codeUnit)
        }
        return Self.shapes[Int(hash) % Self.shapes.count]
    }

    var body: some View {
        Button {
            TouchTracker.shared.press {
                if !still.performance {
                    let now = Date()
                    let seenForTap = pressed || (pressSeen && pressEndedAt.map { now.timeIntervalSince($0) < 0.25 } ?? false)
                    let heldMs = seenForTap ? max(0, Int((pressBeganAt.map { now.timeIntervalSince($0) } ?? 0) * 1000)) : 0
                    let remainingMs = max(0, Self.tapBounceMs - heldMs)
                    if remainingMs >= 16 {
                        tapBounceTask?.cancel()
                        tapBouncing = true
                        tapBounceTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(remainingMs))
                            if !Task.isCancelled { tapBouncing = false }
                        }
                    }
                }
                pressSeen = false
                pressBeganAt = nil
                pressEndedAt = nil
                action()
            }
        } label: {
            GenreCardBody(
                name: name,
                symbol: symbol,
                shapeName: shapeName,
                startColor: startColor,
                endColor: endColor,
                hovered: hovered,
                pressed: pressed || tapBouncing
            )
        }
        .buttonStyle(GenreCardButtonStyle(hovered: hovered, tapBouncing: tapBouncing, pressed: $pressed, still: still))
        .frame(width: width ?? Appearance.sizes.cardSize, height: 112)
        .rotation3DEffect(.degrees(tiltAcross), axis: (x: 0, y: 1, z: 0))
        .rotation3DEffect(.degrees(tiltDown), axis: (x: 1, y: 0, z: 0))
        .animation(still.performance ? nil : Motion.defaultSpatial, value: tiltAcross)
        .animation(still.performance ? nil : Motion.defaultSpatial, value: tiltDown)
        .onContinuousHover { phase in
            switch phase {
            case let .active(location):
                hovered = true
                if !still.performance {
                    let w = max(1, width ?? Appearance.sizes.cardSize)
                    tiltAcross = (Double(location.x) / Double(w) - 0.5) * 12
                    tiltDown = (0.5 - Double(location.y) / 112.0) * 10
                }
            case .ended:
                hovered = false
                tiltAcross = 0
                tiltDown = 0
            }
        }
        .onChange(of: pressed) { _, down in
            if down {
                pressSeen = true
                pressBeganAt = Date()
                pressEndedAt = nil
                tapBounceTask?.cancel()
                tapBounceTask = nil
                tapBouncing = false
            } else {
                pressEndedAt = Date()
            }
        }
        .onDisappear {
            pressed = false
            pressSeen = false
            pressBeganAt = nil
            pressEndedAt = nil
            tapBouncing = false
            tapBounceTask?.cancel()
            tapBounceTask = nil
        }
        .accessibilityLabel(tr(name))
    }
}

private struct GenreCardBody: View {
    let name: String
    let symbol: String
    let shapeName: String
    let startColor: Color
    let endColor: Color
    let hovered: Bool
    let pressed: Bool

    @Environment(\.stillness) private var still

    var body: some View {
        let engaged = hovered || pressed

        GeometryReader { geo in
            WavyClip(radius: Appearance.sizes.artworkRadius, wavy: engaged) {
                ZStack(alignment: .bottomLeading) {
                    LinearGradient(
                        colors: [startColor, endColor],
                        startPoint: .leading,
                        endPoint: .trailing
                    )

                    ZStack {
                        MaterialShape(still.noShapes ? "circle" : shapeName)
                            .fill(Color.white.opacity(0.16))
                            .frame(width: 136, height: 136)
                            .rotationEffect(.degrees(hovered ? 34 : (pressed ? 24 : 8)))
                            .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: hovered)
                            .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: pressed)

                        Symbol(
                            symbol,
                            size: 50,
                            fill: 1,
                            weight: 600,
                            color: Color.white.opacity(0.34)
                        )
                        .rotationEffect(.degrees(10))
                        .offset(x: -8, y: 8)
                    }
                    .position(x: geo.size.width - 100 + 68, y: -16 + 68)

                    StyledText(
                        tr(name),
                        size: Appearance.fontSize.larger,
                        weight: .bold,
                        color: .white,
                        lines: 1
                    )
                    .padding(14)
                }
                .clipShape(RoundedRectangle(cornerRadius: Appearance.sizes.artworkRadius, style: .circular))
            }
        }
        .softShadow(
            radius: Appearance.sizes.artworkRadius,
            blur: hovered ? 12 : 6,
            y: hovered ? 6 : 3,
            color: Color.black.opacity(hovered ? 0.2 : 0.1)
        )
    }
}

private struct GenreCardButtonStyle: ButtonStyle {
    let hovered: Bool
    let tapBouncing: Bool
    @Binding var pressed: Bool
    let still: Stillness

    func makeBody(configuration: Configuration) -> some View {
        let squished = configuration.isPressed || tapBouncing
        return configuration.label
            .scaleEffect(squished ? 0.95 : (hovered ? 1.03 : 1))
            .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: squished)
            .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: hovered)
            .onChange(of: configuration.isPressed) { _, down in pressed = down }
    }
}
