// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Desktop window controls (qml/shell/WindowControls.qml). iPadOS manages its
/// own window chrome in Split View / Stage Manager, so this view renders
/// nothing on iPad while preserving the exact component contract and tokens.
struct WindowControls: View {
    var compact: Bool
    var onClose: () -> Void
    var onMaximize: () -> Void
    var onMinimize: () -> Void
    var isMaximized: Bool
    var showsControls: Bool

    init(
        compact: Bool = false,
        onClose: @escaping () -> Void = {},
        onMaximize: @escaping () -> Void = {},
        onMinimize: @escaping () -> Void = {},
        isMaximized: Bool = false,
        showsControls: Bool = false
    ) {
        self.compact = compact
        self.onClose = onClose
        self.onMaximize = onMaximize
        self.onMinimize = onMinimize
        self.isMaximized = isMaximized
        self.showsControls = showsControls
    }

    @Environment(\.scheme) private var colors: MaterialScheme

    var body: some View {
        if showsControls {
            HStack(spacing: 4) {
                ToolbarButton(
                    "close",
                    label: tr("Close window"),
                    shape: "cookie9",
                    size: compact ? 28 : 36,
                    iconSize: compact ? 15 : 18,
                    shapeHoverColor: colors.errorContainer,
                    shapePressedColor: colors.errorContainerActive,
                    action: onClose
                )

                ToolbarButton(
                    isMaximized ? "close_fullscreen" : "open_in_full",
                    label: isMaximized ? tr("Restore") : tr("Maximize"),
                    shape: "cookie6",
                    size: compact ? 28 : 36,
                    iconSize: compact ? 14 : 16,
                    action: onMaximize
                )

                ToolbarButton(
                    "remove",
                    label: tr("Minimize"),
                    shape: "pill",
                    size: compact ? 28 : 36,
                    iconSize: compact ? 15 : 18,
                    turnsOnHover: false,
                    action: onMinimize
                )
            }
        }
    }
}
