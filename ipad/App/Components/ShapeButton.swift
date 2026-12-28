// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Button backed by a morphing Material shape (`qml/components/ShapeButton.qml`, `contract.md` §6).
struct ShapeButton<Content: View>: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still
    @Environment(\.isEnabled) private var isEnabled

    let shape: String
    let morphTo: String?
    let morphed: Bool
    let color: Color?
    let hoverColor: Color?
    let size: CGFloat
    let label: String
    let spinRate: Double
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var hovered = false
    @State private var pressed = false
    @State private var pressSeen = false
    @State private var pressBeganAt: Date?
    @State private var pressEndedAt: Date?
    @State private var tapBouncing = false
    @State private var tapBounceTask: Task<Void, Never>?

    private static var tapBounceMs: Int { 150 }

    init(
        _ shape: String,
        morphTo: String? = nil,
        morphed: Bool = false,
        color: Color? = nil,
        size: CGFloat,
        label: String,
        spinRate: Double = 0,
        hoverColor: Color? = nil,
        action: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.shape = shape
        self.morphTo = morphTo
        self.morphed = morphed
        self.color = color
        self.hoverColor = hoverColor
        self.size = size
        self.label = label
        self.spinRate = spinRate
        self.action = action
        self.content = content
    }

    var body: some View {
        let baseColor = color ?? colors.primary
        let engaged = hovered || pressed || tapBouncing
        let resolvedColor = engaged ? (hoverColor ?? baseColor) : baseColor
        let squished = pressed || tapBouncing
        let turns = spinRate != 0 && !still.noShapes
        let spinning = turns && SpinClock.shared.moving
        let room = (size * 0.16).rounded()
        let extent = size / max(1, size + 2 * room)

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
            ZStack {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !spinning)) { timeline in
                    let turn = turns
                        ? (AmbientSpin.value(at: timeline.date) * spinRate).truncatingRemainder(dividingBy: 360)
                        : 0
                    let fromName = still.noShapes ? "circle" : shape
                    let toName = still.noShapes ? "circle" : (morphTo ?? shape)
                    let morphValue: Double = still.noShapes ? 0 : (morphed ? 1 : 0)
                    MaterialShape(fromName, morphTo: toName, morph: morphValue, angle: turn)
                        .fill(resolvedColor)
                        .frame(width: (size + 2 * room) * extent, height: (size + 2 * room) * extent)
                        .animation(Motion.animation(Motion.defaultSpatial(reduced: still.reduceMotion), still: still), value: morphed)
                        .animation(Motion.animation(Motion.fast, still: still), value: engaged)
                }

                content()
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(ShapePressStyle(pressed: $pressed))
        .scaleEffect(squished ? 0.88 : 1)
        .opacity(isEnabled ? 1 : 0.38)
        .onHover { hovered = $0 }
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
        .animation(Motion.animation(Motion.bounce(reduced: still.reduceMotion), still: still), value: squished)
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct ShapePressStyle: ButtonStyle {
    @Binding var pressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Circle())
            .onChange(of: configuration.isPressed) { _, down in pressed = down }
    }
}
