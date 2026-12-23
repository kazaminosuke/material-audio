// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Rounded panel corner caps painted over square-clipped content
/// (`qml/components/CornerCaps.qml`).
struct CornerCaps: View {
    let radius: CGFloat
    let color: Color

    init(radius: CGFloat, color: Color) {
        self.radius = radius
        self.color = color
    }

    var body: some View {
        Canvas { context, size in
            guard radius > 0 else { return }
            let r = min(radius, min(size.width, size.height) / 2)
            let outer = Path(CGRect(origin: .zero, size: size))
            let inner = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: r, style: .continuous)
            var mask = outer
            mask.addPath(inner)
            context.fill(mask, with: .color(color), style: FillStyle(eoFill: true))
        }
        .allowsHitTesting(false)
    }
}
