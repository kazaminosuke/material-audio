// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// What can be done about a model now: fetch it, stop fetching it, or let it
/// go again (qml/settings/ModelAction.qml).
struct ModelAction: View {
    @Environment(\.scheme) private var colors

    let model: TimingModel
    var removable: Bool = false

    /// A press on the bin asks first: models take a while to fetch again.
    @State private var asking = false
    @State private var askResetTask: Task<Void, Never>?

    init(model: TimingModel, removable: Bool = false) {
        self.model = model
        self.removable = removable
    }

    private var busy: Bool {
        model.state == .downloading || model.state == .checking
    }

    var body: some View {
        HStack(spacing: 4) {
            if model.state == .absent {
                TextButton(
                    tr("Download"),
                    variant: .tonal,
                    symbol: "download"
                ) {
                    model.download()
                }
                .accessibilityLabel(tr("Download %1", model.name))
            }

            if busy {
                let percent = Int(floor(model.progress * 100))
                StyledText(
                    model.state == .checking
                        ? tr("Checking…")
                        : "\(percent)%",
                    color: colors.onSurfaceVariant,
                    tabular: true
                )
                IconButton(
                    "close",
                    label: tr("Stop Download"),
                    size: 36,
                    iconSize: 20
                ) {
                    model.cancel()
                }
            }

            if asking && model.state == .ready {
                TextButton(
                    tr("Delete"),
                    variant: .tonal,
                    symbol: "delete"
                ) {
                    askResetTask?.cancel()
                    asking = false
                    model.remove()
                }
                .accessibilityLabel(tr("Delete %1", model.name))
            }

            if removable && !asking && model.state == .ready {
                IconButton(
                    "delete",
                    label: tr("Delete %1", model.name),
                    size: 36,
                    iconSize: 20
                ) {
                    asking = true
                    askResetTask?.cancel()
                    askResetTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(5000))
                        if !Task.isCancelled {
                            asking = false
                        }
                    }
                }
            }
        }
        .onChange(of: model.state) { _, next in
            if next != .ready {
                askResetTask?.cancel()
                asking = false
            }
        }
        .onDisappear {
            askResetTask?.cancel()
        }
    }
}
