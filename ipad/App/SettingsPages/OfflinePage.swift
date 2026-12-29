// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Songs kept to be played offline: the format, what is kept by itself and how
/// much of it, and what all of it takes (qml/settings/OfflinePage.qml).
struct OfflinePage: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors

    private static let presets = [500, 1000, 2000, 5000]

    /// A size of the person's own is being given.
    @State private var custom = false
    @State private var gigabytes = true
    @State private var size = ""
    @State private var editing = false

    private var formatNote: String {
        switch app.settings.offlineFormat {
        case .opusBest: tr("Opus at 256 kbps where your account has it, otherwise about 130 kbps.")
        case .opusBalanced: tr("Opus at about 130 kbps: hardly any audible difference, in less space.")
        case .aac: tr("AAC (M4A), at 256 kbps where your account has it, otherwise 128 kbps.")
        case .small: tr("Opus at about 50 to 70 kbps, for the least space.")
        }
    }

    private func shown() -> String {
        let megabytes = app.settings.offlineSmartMegabytes
        guard gigabytes else { return String(megabytes) }
        return megabytes % 1000 == 0 ? String(megabytes / 1000) : String(Double(megabytes) / 1000)
    }

    private func take() {
        if let megabytes = Offline.megabytes(size, gigabytes: gigabytes) { app.settings.offlineSmartMegabytes = megabytes }
        size = shown()
    }

    var body: some View {
        let settings = app.settings
        let offline = app.offline
        let preset = Self.presets.firstIndex(of: settings.offlineSmartMegabytes)
        let ownSize = custom || preset == nil
        SettingsPage {
            ContentSection(title: tr("Audio Format"), symbol: "high_quality") {
                SettingRow(text: offline.problem, symbol: "error", available: !offline.problem.isEmpty, rowKey: "offlineProblem")

                ConfigSelection(
                    text: tr("Offline audio format"),
                    note: formatNote,
                    keywords: "itag codec bitrate download",
                    rowKey: "offlineFormat",
                    currentIndex: OfflineFormat.allCases.firstIndex(of: settings.offlineFormat) ?? 0,
                    segments: [
                        Segment(text: tr("Best Opus")),
                        Segment(text: tr("Balanced Opus")),
                        Segment(text: tr("AAC")),
                        Segment(text: tr("Space Saver")),
                    ]
                ) { settings.offlineFormat = OfflineFormat.allCases[$0] }

                ConfigSwitch(
                    text: tr("Save podcasts small"),
                    note: tr("Podcast episodes are saved as low-bitrate Opus whatever the format above."),
                    rowKey: "offlinePodcastsSmall",
                    checked: settings.offlinePodcastsSmall
                ) { settings.offlinePodcastsSmall = $0 }

                ConfigSwitch(
                    text: tr("Download only over Wi-Fi"),
                    note: tr("Downloads and smart saving wait while the connection is metered or cellular. A network cable counts as Wi-Fi."),
                    rowKey: "offlineWifiOnly",
                    checked: settings.offlineWifiOnly
                ) { settings.offlineWifiOnly = $0 }
            }

            ContentSection(title: tr("Smart Saving"), symbol: "offline_bolt") {
                ConfigSwitch(
                    text: tr("Save the songs you play often"),
                    note: tr("Songs played more than once are saved in the background, the most played and latest first. When the space is used up, the least played make room."),
                    rowKey: "offlineSmart",
                    checked: settings.offlineSmart
                ) { settings.offlineSmart = $0 }

                ConfigSwitch(
                    text: tr("Include liked songs"),
                    available: settings.offlineSmart,
                    rowKey: "offlineSmartLiked",
                    checked: settings.offlineSmartLiked
                ) { settings.offlineSmartLiked = $0 }

                ConfigSelection(
                    text: tr("Space for smart saving"),
                    note: tr("Songs you saved yourself do not count and are never removed for space."),
                    available: settings.offlineSmart,
                    rowKey: "offlineLimit",
                    currentIndex: ownSize ? Self.presets.count : preset ?? 0,
                    segments: [
                        Segment(text: "500 MB"), Segment(text: "1 GB"), Segment(text: "2 GB"), Segment(text: "5 GB"),
                        Segment(text: tr("Custom")),
                    ]
                ) { index in
                    custom = index >= Self.presets.count
                    if custom {
                        gigabytes = settings.offlineSmartMegabytes >= 1000
                        size = shown()
                    } else {
                        settings.offlineSmartMegabytes = Self.presets[index]
                    }
                }

                SettingRow(
                    text: tr("Custom size"),
                    note: tr("From 50 MB up to 1,000 GB."),
                    available: settings.offlineSmart && ownSize,
                    rowKey: "offlineCustomLimit",
                    control: {
                        HStack(spacing: 8) {
                            OutlinedTextField(
                                text: $size, placeholder: tr("Size"), compact: true, focus: $editing, accepted: take
                            )
                            .keyboardType(.decimalPad)
                            .frame(width: 120)
                            SegmentedControl(
                                [Segment(text: "MB"), Segment(text: "GB")],
                                current: gigabytes ? 1 : 0,
                                segmentHeight: 32
                            ) { index in
                                // the number stays, and means the other unit
                                gigabytes = index == 1
                                take()
                            }
                        }
                    }
                )
            }

            ContentSection(title: tr("Storage"), symbol: "hard_drive") {
                usage(tr("Saved by you"), "offline_pin", "offlinePinnedUsage",
                      Format.joined([Format.songCount(offline.pinned.count), Format.fileSize(offline.pinnedBytes)]))
                usage(tr("Saved automatically"), "offline_bolt", "offlineSmartUsage",
                      Format.joined([Format.songCount(offline.smart.count), Format.fileSize(offline.smartBytes)]))
                SettingRow(text: tr("Total"), symbol: "database", rowKey: "offlineTotalUsage", control: {
                    StyledText(Format.fileSize(offline.pinnedBytes + offline.smartBytes), weight: .semibold, tabular: true)
                })

                SettingRow(
                    text: tr("Clear smart saving"),
                    symbol: "delete_sweep",
                    interactive: true,
                    enabled: !offline.smart.isEmpty,
                    rowKey: "offlineClearSmart",
                    action: { ui.pushDialog(.removeOffline(.smart)) }
                )
                SettingRow(
                    text: tr("Delete all offline data"),
                    symbol: "delete_forever",
                    interactive: true,
                    enabled: offline.available,
                    rowKey: "offlineClearAll",
                    action: { ui.pushDialog(.removeOffline(.all)) }
                )
            }
        }
        .onAppear {
            gigabytes = settings.offlineSmartMegabytes >= 1000
            size = shown()
        }
        .onChange(of: editing) { _, now in
            if !now { take() }
        }
    }

    private func usage(_ text: String, _ symbol: String, _ key: String, _ value: String) -> some View {
        SettingRow(text: text, symbol: symbol, rowKey: key, control: {
            StyledText(value, color: colors.onSurfaceVariant, lines: 1, tabular: true)
        })
    }
}
