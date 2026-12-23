// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Rounded rectangle soft shadow / glow (`src/render/SoftShadowItem.cpp`,
/// `shaders/soft_shadow.frag`, `contract.md` §6).
private struct SoftShadowModifier: ViewModifier {
    let radius: CGFloat
    let blur: CGFloat
    let x: CGFloat
    let y: CGFloat
    let color: Color

    func body(content: Content) -> some View {
        content.background(
            GeometryReader { proxy in
                let b = max(0, blur)
                let inset = 0.8 * b + 1
                let coreW = max(0, proxy.size.width - 2 * inset)
                let coreH = max(0, proxy.size.height - 2 * inset)
                let clampedRadius = min(max(0, radius), min(proxy.size.width, proxy.size.height) / 2)
                let coreRadius = max(0, clampedRadius - 0.75 * b)
                RoundedRectangle(cornerRadius: coreRadius, style: .continuous)
                    .fill(color)
                    .frame(width: coreW, height: coreH)
                    .blur(radius: b * 0.55)
                    .position(x: proxy.size.width / 2 + x, y: proxy.size.height / 2 + y)
                    .allowsHitTesting(false)
            }
        )
    }
}

extension View {
    func softShadow(radius: CGFloat, blur: CGFloat, x: CGFloat = 0, y: CGFloat = 0, color: Color) -> some View {
        modifier(SoftShadowModifier(radius: radius, blur: blur, x: x, y: y, color: color))
    }
}
