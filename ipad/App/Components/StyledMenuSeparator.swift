// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Wavy divider inside a `StyledMenu` (`qml/components/StyledMenuSeparator.qml`).
struct StyledMenuSeparator: View {
    @Environment(\.scheme) private var colors

    var body: some View {
        WavyLine(color: colors.outlineVariant, thickness: 1.5, amplitude: 1.4, wavelength: 12)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
    }
}
