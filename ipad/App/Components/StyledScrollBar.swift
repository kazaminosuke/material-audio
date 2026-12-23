// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Slim pill scrollbar indicator matching `qml/components/StyledScrollBar.qml`:
/// 6 pt resting thickness expanding to 10 pt on hover/press, 3 pt padding,
/// minimum thumb fraction 0.06, 0.45 opacity when active.
struct StyledScrollBar: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let horizontal: Bool
    let position: CGFloat
    let size: CGFloat
    let active: Bool

    @State private var hovered = false
    @State private var pressed = false

    private let minimumSize: CGFloat = 0.06

    init(horizontal: Bool = false, position: CGFloat = 0, size: CGFloat = 1, active: Bool = false) {
        self.horizontal = horizontal
        self.position = position
        self.size = size
        self.active = active
    }

    var body: some View {
        if size < 1 {
            let thickness: CGFloat = (hovered || pressed) ? 10 : 6
            let thumbFraction = min(1, max(minimumSize, size))
            let shown = active || hovered || pressed

            GeometryReader { proxy in
                let track = horizontal ? proxy.size.width - 6 : proxy.size.height - 6
                let thumbLen = max(12, track * thumbFraction)
                let offset = max(0, min(track - thumbLen, track * position))

                Capsule(style: .circular)
                    .fill(pressed ? colors.onSurface : colors.onSurfaceVariant)
                    .opacity(shown ? 0.45 : 0)
                    .frame(
                        width: horizontal ? thumbLen : thickness,
                        height: horizontal ? thickness : thumbLen
                    )
                    .offset(
                        x: horizontal ? offset + 3 : 3,
                        y: horizontal ? 3 : offset + 3
                    )
                    .animation(Motion.animation(.linear(duration: active ? 0.100 : 0.600), still: still), value: shown)
                    .animation(Motion.animation(Motion.fast, still: still), value: thickness)
            }
            .frame(
                width: horizontal ? nil : thickness + 6,
                height: horizontal ? thickness + 6 : nil
            )
            .onHover { hovered = $0 }
        }
    }
}
