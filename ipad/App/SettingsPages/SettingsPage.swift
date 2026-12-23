// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One page of settings: groups of rows, one under another (qml/settings/SettingsPage.qml).
struct SettingsPage<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
