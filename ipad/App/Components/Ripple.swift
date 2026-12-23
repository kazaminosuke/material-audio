// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material press ripple clipped to a rounded box (`qml/components/Ripple.qml`,
/// `shaders/ripple.frag`): solid through 60% of the radius, soft edge to 100%,
/// spreading over 1200 ms standardDecel and fading over 700 ms standardDecel.
struct Ripple: View {
    @Environment(\.stillness) private var still

    let color: Color
    let cornerRadius: CGFloat
    let topRadius: CGFloat?
    let bottomRadius: CGFloat?
    let triggerPoint: CGPoint?
    let triggerSerial: Int
    let pressed: Bool

    @State private var center: CGPoint = .zero
    @State private var spreadRadius: CGFloat = 0
    @State private var rippleOpacity: Double = 0
    @State private var boxSize: CGSize = .zero

    init(
        color: Color,
        cornerRadius: CGFloat = 0,
        topRadius: CGFloat? = nil,
        bottomRadius: CGFloat? = nil,
        triggerPoint: CGPoint? = nil,
        triggerSerial: Int = 0,
        pressed: Bool = false
    ) {
        self.color = color
        self.cornerRadius = cornerRadius
        self.topRadius = topRadius
        self.bottomRadius = bottomRadius
        self.triggerPoint = triggerPoint
        self.triggerSerial = triggerSerial
        self.pressed = pressed
    }

    var body: some View {
        let top = topRadius ?? cornerRadius
        let bottom = bottomRadius ?? cornerRadius
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                if rippleOpacity > 0.001 && spreadRadius > 0.5 {
                    Circle()
                        .fill(
                            RadialGradient(
                                stops: [
                                    .init(color: color, location: 0),
                                    .init(color: color, location: 0.6),
                                    .init(color: color.opacity(0), location: 1),
                                ],
                                center: .center,
                                startRadius: 0,
                                endRadius: spreadRadius
                            )
                        )
                        .frame(width: spreadRadius * 2, height: spreadRadius * 2)
                        .position(center)
                        .opacity(rippleOpacity)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(
                UnevenRoundedRectangle(
                    topLeadingRadius: min(top, min(size.width, size.height) / 2),
                    bottomLeadingRadius: min(bottom, min(size.width, size.height) / 2),
                    bottomTrailingRadius: min(bottom, min(size.width, size.height) / 2),
                    topTrailingRadius: min(top, min(size.width, size.height) / 2),
                    style: .continuous
                )
            )
            .onAppear { boxSize = size }
            .onChange(of: size) { _, newSize in boxSize = newSize }
            .onChange(of: triggerSerial) { _, _ in start(in: size) }
            .onChange(of: pressed) { _, isPressed in
                if isPressed {
                    start(in: size)
                } else {
                    release()
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func start(in size: CGSize) {
        guard !still.performance else { return }
        let pt = triggerPoint ?? CGPoint(x: size.width / 2, y: size.height / 2)
        center = pt
        let dx = max(pt.x, size.width - pt.x)
        let dy = max(pt.y, size.height - pt.y)
        let target = hypot(dx, dy)
        spreadRadius = 0
        rippleOpacity = 1
        withAnimation(Motion.standardDecel(Appearance.motion(1200, still: still))) {
            spreadRadius = target
        }
    }

    private func release() {
        withAnimation(Motion.standardDecel(Appearance.duration(700, still: still))) {
            rippleOpacity = 0
        }
    }
}
