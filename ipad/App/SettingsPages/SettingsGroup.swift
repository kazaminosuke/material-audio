// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Context passed from `SettingsGroup` to each `SettingRow` inside it so rows
/// know whether they lead or trail the group and round their outer corners.
struct SettingsGroupContext: Equatable {
    let groupID: UUID
    let firstID: UUID?
    let lastID: UUID?
}

private struct SettingsGroupContextKey: EnvironmentKey {
    static let defaultValue: SettingsGroupContext? = nil
}

extension EnvironmentValues {
    var settingsGroupContext: SettingsGroupContext? {
        get { self[SettingsGroupContextKey.self] }
        set { self[SettingsGroupContextKey.self] = newValue }
    }
}

/// Maps each `SettingsGroup` UUID to the vertical positions of its visible `SettingRow`s.
struct SettingsGroupRowPositions: PreferenceKey {
    static let defaultValue: [UUID: [UUID: CGFloat]] = [:]

    static func reduce(value: inout [UUID: [UUID: CGFloat]], nextValue: () -> [UUID: [UUID: CGFloat]]) {
        for (groupID, rows) in nextValue() {
            value[groupID, default: [:]].merge(rows) { _, latest in latest }
        }
    }
}

/// The rows of one group of settings, drawn as a connected list: a hair of
/// space between them, and round only at the group's own ends (qml/settings/SettingsGroup.qml).
struct SettingsGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    @State private var groupID = UUID()
    @State private var shownRows: [UUID] = []

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .coordinateSpace(name: groupID)
        .environment(
            \.settingsGroupContext,
            SettingsGroupContext(groupID: groupID, firstID: shownRows.first, lastID: shownRows.last)
        )
        .onPreferenceChange(SettingsGroupRowPositions.self) { all in
            let entries = all[groupID] ?? [:]
            let ordered = entries
                .sorted { lhs, rhs in
                    if abs(lhs.value - rhs.value) > 0.5 { return lhs.value < rhs.value }
                    return lhs.key.uuidString < rhs.key.uuidString
                }
                .map(\.key)
            if ordered != shownRows {
                shownRows = ordered
            }
        }
    }
}
