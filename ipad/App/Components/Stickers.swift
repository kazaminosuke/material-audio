// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Faint tonal Material shapes scattered behind a hero or placeholder
/// (`qml/components/Stickers.qml`, `contract.md` §6). Uses exact FNV-1a +
/// Mulberry32 layout so the same key always draws the same composition.
struct Stickers: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let key: String
    let count: Int
    let minimumSize: CGFloat
    let maximumSize: CGFloat
    let strength: Double
    let clipRadius: CGFloat

    private struct Spec {
        let x: CGFloat
        let y: CGFloat
        let size: CGFloat
        let shape: String
        let tone: Int
        let angle: Double
        let pace: Double
    }

    private static let shapePool: [String] = [
        "heart", "ghostish", "bun", "flower", "sunny", "cookie9", "clover4",
        "softBoom", "puffy", "pixelCircle", "softBurst", "clamShell", "arch",
        "fan", "gem", "cookie6", "clover8", "verySunny", "puffyDiamond", "burst",
    ]

    init(
        _ key: String = "swiftify",
        count: Int = 4,
        minimumSize: CGFloat = 70,
        maximumSize: CGFloat = 200,
        strength: Double = 1,
        clipRadius: CGFloat = -1
    ) {
        self.key = key
        self.count = count
        self.minimumSize = minimumSize
        self.maximumSize = maximumSize
        self.strength = strength
        self.clipRadius = clipRadius
    }

    private var specs: [Spec] {
        guard count > 0 else { return [] }
        var state = Self.seedOf(key)
        func next() -> Double {
            state = state &+ 0x6d2b_79f5
            var t = state
            t = (t ^ (t >> 15)) &* (t | 1)
            t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
            return Double(t ^ (t >> 14)) / 4_294_967_296.0
        }
        return (0 ..< count).map { index in
            let x = (Double(index) + 0.15 + 0.7 * next()) / Double(count)
            let y = -0.15 + 1.25 * next()
            let size = Double(minimumSize) + Double(maximumSize - minimumSize) * next()
            let shape = Self.shapePool[Int(floor(next() * Double(Self.shapePool.count))) % Self.shapePool.count]
            let tone = Int(floor(next() * 3.0)) % 3
            let angle = next() * 360.0
            let sign: Double = next() < 0.5 ? -1 : 1
            let pace = sign * (12 + 26 * next())
            return Spec(x: CGFloat(x), y: CGFloat(y), size: CGFloat(size), shape: shape, tone: tone, angle: angle, pace: pace)
        }
    }

    private static func seedOf(_ text: String) -> UInt32 {
        var hash: UInt32 = 2_166_136_261
        for unit in text.utf16 {
            hash ^= UInt32(unit)
            hash = hash &* 16_777_619
        }
        return hash
    }

    private func toneColor(_ which: Int, alpha: Double) -> Color {
        let base: Color
        switch which {
        case 0: base = colors.primaryContainer
        case 1: base = colors.tertiaryContainer
        default: base = colors.secondaryContainer
        }
        return base.opacity(alpha)
    }

    var body: some View {
        if !still.noShapes && count > 0 {
            let alpha = (colors.dark ? 0.32 : 0.5) * strength
            let items = specs
            let spinning = SpinClock.shared.moving
            // with no clip of their own they reach past the box, which a canvas would cut
            let bleedX: CGFloat = clipRadius >= 0 ? 0 : maximumSize / 2
            let bleedY: CGFloat = clipRadius >= 0 ? 0 : maximumSize

            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !spinning)) { timeline in
                let spin = AmbientSpin.value(at: timeline.date)
                Canvas { context, size in
                    let boxWidth = size.width - 2 * bleedX
                    let boxHeight = size.height - 2 * bleedY
                    for spec in items {
                        let rect = CGRect(
                            x: bleedX + spec.x * boxWidth - spec.size / 2,
                            y: bleedY + spec.y * boxHeight - spec.size / 2,
                            width: spec.size,
                            height: spec.size
                        )
                        let angle = (spec.angle + spin * spec.pace).truncatingRemainder(dividingBy: 360)
                        let path = MaterialShape(spec.shape, angle: angle).path(in: rect)
                        context.fill(path, with: .color(toneColor(spec.tone, alpha: alpha)))
                    }
                }
            }
            .clipShape(
                RoundedRectangle(cornerRadius: max(0, clipRadius), style: .circular)
            )
            .padding(.horizontal, -bleedX)
            .padding(.vertical, -bleedY)
            .allowsHitTesting(false)
        }
    }
}
