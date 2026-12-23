// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Burst of tumbling Material shapes from a tap point (`qml/motion/ShapeBurst.qml`):
/// hearts for a favourite, cookies for play, clovers for a pin, flowers for a playlist.
struct ShapeBurst: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let kind: String
    let count: Int
    var onFinished: (() -> Void)?

    private struct Piece {
        let dx: Double
        let dy: Double
        let reach: Double
        let size: Double
        let shape: String
        let tone: Int
        let turn: Double
    }

    @State private var pieces: [Piece] = []
    @State private var startDate = Date()
    @State private var finished = false

    private static let durationMs: Double = 720
    private static let shapesByKind: [String: [String]] = [
        "hearts": ["heart"],
        "play": ["cookie9", "sunny", "cookie6", "softBurst"],
        "pin": ["clover4", "clover8"],
        "playlist": ["flower", "puffy", "cookie7"],
    ]

    init(kind: String = "play", count: Int = 10, onFinished: (() -> Void)? = nil) {
        self.kind = kind
        self.count = count
        self.onFinished = onFinished
    }

    private var tones: [Color] {
        kind == "hearts"
            ? [colors.primary, colors.tertiary, colors.error]
            : [colors.primary, colors.tertiary, colors.secondary]
    }

    var body: some View {
        TimelineView(.animation(paused: finished || still.performance)) { timeline in
            let elapsed = timeline.date.timeIntervalSince(startDate) * 1000.0
            let t = min(1.0, max(0.0, elapsed / Self.durationMs))
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let palette = tones
                let keepsShape = kind == "hearts"
                for piece in pieces {
                    let travel = 1 - pow(1 - t, 3)
                    let px = center.x + piece.dx * piece.reach * travel
                    let py = center.y + piece.dy * piece.reach * travel + 46 * t * t
                    let scale = t < 0.18
                        ? 0.3 + 0.7 * t / 0.18
                        : 1 - 0.45 * (t - 0.18) / 0.82
                    let alpha = t < 0.55 ? 1.0 : 1.0 - (t - 0.55) / 0.45
                    let side = piece.size * scale
                    guard side > 0.5, alpha > 0.01 else { continue }
                    let shapeName = (still.noShapes && !keepsShape) ? "circle" : piece.shape
                    let shape = MaterialShape(shapeName, angle: piece.turn * t)
                    let rect = CGRect(x: px - side / 2, y: py - side / 2, width: side, height: side)
                    let path = shape.path(in: rect)
                    var local = context
                    local.opacity = alpha
                    local.fill(path, with: .color(palette[piece.tone % palette.count]))
                }
            }
            .frame(width: 240, height: 240)
            .allowsHitTesting(false)
            .onChange(of: t >= 1.0) { _, done in
                if done && !finished {
                    finished = true
                    onFinished?()
                }
            }
        }
        .onAppear {
            if still.performance {
                finished = true
                onFinished?()
                return
            }
            startDate = Date()
            let kindShapes = Self.shapesByKind[kind] ?? Self.shapesByKind["play"]!
            pieces = (0 ..< count).map { index in
                let angle = 2 * .pi * (Double(index) + 0.6 * Double.random(in: 0 ..< 1)) / Double(max(1, count)) - .pi / 2
                return Piece(
                    dx: cos(angle),
                    dy: sin(angle),
                    reach: 34 + 46 * Double.random(in: 0 ..< 1),
                    size: 9 + 10 * Double.random(in: 0 ..< 1),
                    shape: kindShapes.randomElement() ?? "cookie9",
                    tone: Int.random(in: 0 ..< 3),
                    turn: (Bool.random() ? -1 : 1) * (120 + 260 * Double.random(in: 0 ..< 1))
                )
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(Int(Self.durationMs) + 40))
                if !finished {
                    finished = true
                    onFinished?()
                }
            }
        }
    }
}
