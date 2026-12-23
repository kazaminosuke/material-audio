// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Page-edge gradient fade (`qml/components/EdgeFade.qml`, `contract.md` §6).
struct EdgeFade: View {
    @Environment(\.scheme) private var colors

    let atBottom: Bool
    let ground: Color?

    init(atBottom: Bool = false, ground: Color? = nil) {
        self.atBottom = atBottom
        self.ground = ground
    }

    var body: some View {
        let base = ground ?? colors.layer1
        let stops: [Gradient.Stop] = atBottom
            ? [
                .init(color: base.opacity(0), location: 0),
                .init(color: base.opacity(0.82), location: 0.5),
                .init(color: base, location: 1),
            ]
            : [
                .init(color: base, location: 0),
                .init(color: base.opacity(0.82), location: 0.5),
                .init(color: base.opacity(0), location: 1),
            ]
        LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false)
    }
}
