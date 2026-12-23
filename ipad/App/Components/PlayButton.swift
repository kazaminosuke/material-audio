// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Play/pause shape button (`qml/components/PlayButton.qml`, `contract.md` §6):
/// morphs from `softCookie` to spinning `cookie9` while playing, popping the
/// glyph on state changes and bursting cookies when starting playback.
struct PlayButton: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still
    @Environment(UiState.self) private var ui

    let size: CGFloat
    let playing: Bool
    let color: Color?
    let hoverColor: Color?
    let iconColor: Color?
    let iconSize: CGFloat?
    let action: () -> Void

    @State private var glyphScale: CGFloat = 1
    @State private var glyphPopTask: Task<Void, Never>?
    @State private var centerInRoot: CGPoint = .zero

    init(
        size: CGFloat,
        playing: Bool,
        color: Color? = nil,
        hoverColor: Color? = nil,
        iconColor: Color? = nil,
        iconSize: CGFloat? = nil,
        action: @escaping () -> Void
    ) {
        self.size = size
        self.playing = playing
        self.color = color
        self.hoverColor = hoverColor
        self.iconColor = iconColor
        self.iconSize = iconSize
        self.action = action
    }

    var body: some View {
        let resolvedIconSize = iconSize ?? (size * 0.52).rounded()
        let label = playing ? tr("Pause") : tr("Play")

        ShapeButton(
            "softCookie",
            morphTo: "cookie9",
            morphed: playing,
            color: color ?? colors.primary,
            size: size,
            label: label,
            spinRate: playing ? 25 : 0,
            hoverColor: hoverColor
        ) {
            if !playing {
                ui.burst("play", at: centerInRoot)
            }
            action()
        } content: {
            Symbol(
                playing ? "pause" : "play_arrow",
                size: resolvedIconSize,
                fill: 1,
                color: iconColor ?? colors.onPrimary
            )
            .scaleEffect(glyphScale)
        }
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { centerInRoot = CGPoint(x: proxy.frame(in: UiState.space).midX, y: proxy.frame(in: UiState.space).midY) }
                    .onChange(of: proxy.frame(in: UiState.space)) { _, rect in
                        centerInRoot = CGPoint(x: rect.midX, y: rect.midY)
                    }
            }
        )
        .onChange(of: playing) { _, _ in
            glyphPopTask?.cancel()
            guard !still.performance else {
                glyphScale = 1
                return
            }
            glyphScale = 0.55
            glyphPopTask = Task { @MainActor in
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(Motion.outBack(0.480, overshoot: 2.6)) {
                    glyphScale = 1
                }
            }
        }
        .onDisappear {
            glyphPopTask?.cancel()
            glyphPopTask = nil
        }
    }
}
