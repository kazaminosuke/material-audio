// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// Lazy menu trigger helper (`qml/components/MenuLoader.qml`): a button that is
/// held opens a `StyledMenu` at the finger. It goes by the button's own press,
/// which ends as soon as the list under it scrolls.
private struct HoldMenuModifier: ViewModifier {
    @Environment(UiState.self) private var ui

    let pressed: Bool
    let entries: (() -> [MenuEntry])?

    func body(content: Content) -> some View {
        content.modifier(HoldModifier(pressed: pressed, enabled: entries != nil) {
            guard let shown = entries?(), !shown.isEmpty else { return false }
            ui.popup(shown, at: CGRect(origin: TouchTracker.shared.locationInRoot, size: .zero))
            return true
        })
    }
}

/// `action` once the button is held for 0.4 s, instead of its press; it says
/// whether there was anything to do.
struct HoldModifier: ViewModifier {
    let pressed: Bool
    var enabled = true
    let action: () -> Bool

    @State private var holding: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onChange(of: pressed) { _, down in
                holding?.cancel()
                holding = nil
                guard down, enabled else { return }
                holding = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(400))
                    let touch = TouchTracker.shared
                    guard !Task.isCancelled, touch.touching, !touch.consumed, touch.travel < 12, action() else { return }
                    touch.consume()
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                }
            }
            .onDisappear { holding?.cancel() }
    }
}

extension View {
    /// For the label in a `ButtonStyle`: held, the button opens this menu.
    func menuOnHold(pressed: Bool, _ entries: (() -> [MenuEntry])?) -> some View {
        modifier(HoldMenuModifier(pressed: pressed, entries: entries))
    }
}

/// A button that is only its label, and may open a menu when held.
struct PlainPressStyle: ButtonStyle {
    var pressed: Binding<Bool>?
    var menu: (() -> [MenuEntry])?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, down in pressed?.wrappedValue = down }
            .menuOnHold(pressed: configuration.isPressed, menu)
    }
}
