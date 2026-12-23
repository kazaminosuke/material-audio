// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The six-bar meter in the player bar and over the playing row (qml/visualizers/CompactMeter.qml).
struct CompactMeter: View {
    @Environment(AppModel.self) private var app

    var active: Bool

    init(active: Bool = true) {
        self.active = active
    }

    var body: some View {
        SpectrumView(
            kind: .compact,
            sensitivity: app.settings.visualizerSensitivity,
            active: active
        )
    }
}
