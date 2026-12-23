// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Error snackbar reading `app.errors`, auto-dismissing after 8 seconds
/// (`qml/components/Snackbar.qml`, `contract.md` §6).
struct Snackbar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    @State private var dismissTask: Task<Void, Never>?

    private var evaluatingStoredLogin: Bool {
        if case .checking = app.account.state { return true }
        return false
    }

    var body: some View {
        let message = app.errors.message
        let shown = !message.isEmpty

        HStack(spacing: 12) {
            ShapeIcon(
                "warning",
                shape: "softBoom",
                size: 32,
                iconSize: 18,
                color: colors.error,
                iconColor: colors.onError
            )

            StyledText(
                message,
                size: Appearance.fontSize.small,
                color: colors.onErrorContainer,
                lines: nil
            )
            .textSelection(.enabled)
            .frame(maxWidth: 440, alignment: .leading)

            IconButton(
                "close",
                label: tr("Close"),
                size: 32,
                iconSize: 20,
                color: colors.onErrorContainer
            ) {
                dismiss()
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 12)
        .frame(maxWidth: 560)
        .background(
            RoundedRectangle(cornerRadius: Appearance.rounding.normal, style: .continuous)
                .fill(colors.errorContainer)
        )
        .animation(Motion.animation(.linear(duration: shown ? 0.200 : 0.150), still: still)) { view in
            view.opacity(shown ? 1 : 0)
        }
        .animation(Motion.animation(Motion.small, still: still)) { view in
            view.scaleEffect(shown ? 1 : 0.94)
        }
        .allowsHitTesting(shown)
        .accessibilityHidden(!shown)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(message)
        .onAppear {
            scheduleDismiss()
        }
        .onChange(of: app.errors.serial) { _, _ in
            scheduleDismiss()
        }
        .onChange(of: evaluatingStoredLogin) { _, checking in
            if checking {
                dismissTask?.cancel()
                dismissTask = nil
            } else {
                scheduleDismiss()
            }
        }
        .onChange(of: app.errors.message) { _, msg in
            if msg.isEmpty {
                dismissTask?.cancel()
                dismissTask = nil
            } else {
                scheduleDismiss()
            }
        }
        .onDisappear {
            dismissTask?.cancel()
            dismissTask = nil
        }
    }

    private func scheduleDismiss() {
        dismissTask?.cancel()
        guard !app.errors.message.isEmpty, !evaluatingStoredLogin else { return }
        let serial = app.errors.serial
        dismissTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(8000))
            guard !Task.isCancelled, app.errors.serial == serial, !evaluatingStoredLogin else { return }
            app.errors.clear()
        }
    }

    private func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        app.errors.clear()
    }
}
