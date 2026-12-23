// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Window-level toast overlay reading `ui.message` (`contract.md` §6).
struct ToastHost: View {
    @Environment(UiState.self) private var ui

    @State private var shown = false
    @State private var text = ""
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        Toast(text: text, shown: shown)
            .onChange(of: ui.message.serial) { _, _ in
                guard !ui.message.text.isEmpty else { return }
                text = ui.message.text
                shown = true
                hideTask?.cancel()
                let serial = ui.message.serial
                hideTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(Toast.displayDurationMs))
                    guard !Task.isCancelled, ui.message.serial == serial else { return }
                    shown = false
                }
            }
    }
}
