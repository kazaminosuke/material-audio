// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The speaker button that slides out into a volume pill; a second tap mutes
/// and moving away folds it back (qml/player/VolumeControl.qml).
struct VolumeControl: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    @State private var expanded = false
    @State private var collapseTask: Task<Void, Never>?

    init() {}

    private var volume: Double { app.player.volume }
    private var symbol: String {
        if volume <= 0.01 { return "volume_off" }
        if volume <= 0.34 { return "volume_mute" }
        if volume <= 0.67 { return "volume_down" }
        return "volume_up"
    }

    private func scheduleAutoCollapse() {
        collapseTask?.cancel()
        collapseTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled {
                Motion.run(Motion.small, still: still) {
                    expanded = false
                }
            }
        }
    }

    var body: some View {
        Color.clear
            .frame(width: 32, height: 32)
            .overlay(alignment: .trailing) {
                HStack(spacing: 6) {
                    if expanded {
                        StyledSlider(
                            value: volume,
                            in: 0 ... 1,
                            step: 0,
                            trackThickness: 8,
                            handleLength: 20,
                            stopIndicator: false,
                            showsValueTip: true,
                            valueText: { "\(Int(($0 * 100).rounded()))%" },
                            label: tr("Volume"),
                            ended: { scheduleAutoCollapse() },
                            moved: { next in
                                app.player.setVolume(next)
                                scheduleAutoCollapse()
                            }
                        )
                        .disabled(app.player.sleepTimer.managesVolume)
                        .padding(.leading, 12)
                        .transition(.opacity.animation(still.performance ? nil : .easeInOut(duration: 0.15)))
                    }

                    IconButton(
                        symbol,
                        label: expanded
                            ? (volume <= 0.01 ? tr("Unmute") : tr("Mute"))
                            : tr("Show Volume"),
                        size: 32,
                        iconSize: 20,
                        color: expanded ? colors.primary : colors.onSurfaceVariant
                    ) {
                        if expanded {
                            app.player.toggleMute()
                            scheduleAutoCollapse()
                        } else {
                            Motion.run(Motion.small, still: still) {
                                expanded = true
                            }
                            scheduleAutoCollapse()
                        }
                    }
                }
                .frame(width: expanded ? 172 : 32, height: expanded ? 42 : 32, alignment: .trailing)
                .background(
                    RoundedRectangle(cornerRadius: Appearance.rounding.normal, style: .circular)
                        .fill(colors.surfaceContainerHighest.opacity(expanded ? 1 : 0))
                )
                .animation(still.performance ? nil : Motion.small, value: expanded)
                .onHover { hovering in
                    if !hovering && expanded {
                        collapseTask?.cancel()
                        Motion.run(Motion.small, still: still) {
                            expanded = false
                        }
                    }
                }
            }
            .zIndex(3)
            .onDisappear { collapseTask?.cancel() }
    }
}
