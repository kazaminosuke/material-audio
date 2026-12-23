// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Dismisses active text focus when tapping outside an input
/// (`qml/components/DismissTextFocus.qml`).
enum DismissTextFocus {
    @MainActor
    static func dismiss() {
        #if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }
}

extension View {
    func dismissTextFocusOnTap() -> some View {
        simultaneousGesture(
            TapGesture().onEnded { DismissTextFocus.dismiss() }
        )
    }
}
