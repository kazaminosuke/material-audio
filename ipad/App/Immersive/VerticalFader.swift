// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One equalizer band fader (qml/immersive/VerticalFader.qml): a thin track
/// filled from its middle and a cap that glows in the accent. Dragging moves
/// relatively so a grab never jumps.
struct VerticalFader: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.stillness) private var still

    var label: String
    var value: Double
    var from: Double
    var to: Double
    var stepSize: Double
    var glowing: Bool
    var accent: Color
    var capColor: Color
    var trackColor: Color
    var moved: (Double) -> Void

    @State private var dragging = false
    @GestureState private var gestureActive = false
    @State private var originValue: Double = 0

    init(
        label: String,
        value: Double = 0,
        from: Double = -12,
        to: Double = 12,
        stepSize: Double = 0.5,
        glowing: Bool = true,
        accent: Color = .white,
        capColor: Color = .white,
        trackColor: Color = Color.white.opacity(0.12),
        moved: @escaping (Double) -> Void
    ) {
        self.label = label
        self.value = value
        self.from = from
        self.to = to
        self.stepSize = stepSize
        self.glowing = glowing
        self.accent = accent
        self.capColor = capColor
        self.trackColor = trackColor
        self.moved = moved
    }

    private let capWidth: CGFloat = 26
    private let capHeight: CGFloat = 15
    private let faderHeight: CGFloat = 132

    private var travel: CGFloat { max(1, faderHeight - capHeight) }
    private var fraction: Double {
        to > from ? min(1, max(0, (value - from) / (to - from))) : 0.5
    }
    private var displacement: CGFloat {
        CGFloat(0.5 - fraction) * travel
    }

    private func quantized(_ proposed: Double) -> Double {
        let clamped = min(max(proposed, from), to)
        return stepSize > 0 ? (clamped / stepSize).rounded() * stepSize : clamped
    }

    private func step(_ direction: Int) {
        let next = quantized(value + Double(direction) * stepSize)
        if next != value {
            moved(next)
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Capsule(style: .circular)
                .fill(trackColor)
                .frame(width: 5, height: faderHeight)

            Capsule(style: .circular)
                .fill(accent)
                .frame(width: 5, height: abs(displacement))
                .offset(y: faderHeight / 2 + min(0, displacement))

            ZStack {
                Capsule(style: .circular)
                    .fill(capColor)
                    .frame(width: capWidth, height: capHeight)
                    .softShadow(
                        radius: capHeight / 2,
                        blur: 6,
                        y: 0,
                        color: accent.opacity(glowing ? 0.4 : 0)
                    )
                    .softShadow(
                        radius: capHeight / 2,
                        blur: 3,
                        y: 1,
                        color: Color.black.opacity(0.3)
                    )

                RoundedRectangle(cornerRadius: 1, style: .circular)
                    .fill(accent.opacity(0.55))
                    .frame(width: capWidth - 12, height: 2)
            }
            .offset(y: (faderHeight - capHeight) / 2 + displacement)
        }
        .frame(width: 44, height: faderHeight)
        .contentShape(Rectangle())
        .opacity(isEnabled ? 1 : 0.4)
        .animation(
            dragging || still.performance ? nil : .easeOut(duration: 0.25),
            value: displacement
        )
        .animation(still.performance ? nil : .easeInOut(duration: 0.22), value: glowing)
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($gestureActive) { _, state, _ in state = true }
                .onChanged { gesture in
                    guard isEnabled else { return }
                    if !dragging {
                        dragging = true
                        originValue = value
                    }
                    let delta = -Double(gesture.translation.height) / Double(travel) * (to - from)
                    let next = quantized(originValue + delta)
                    if next != value {
                        moved(next)
                    }
                }
                .onEnded { _ in
                    dragging = false
                }
        )
        .onChange(of: gestureActive) { _, active in
            if !active && dragging { dragging = false }
        }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(String(format: "%.1f", value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
    }
}
