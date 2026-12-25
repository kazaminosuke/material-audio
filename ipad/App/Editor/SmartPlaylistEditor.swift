// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The rules of a playlist that fills itself, with what they come to as they
/// are changed (qml/editor/SmartPlaylistEditor.qml).
struct SmartPlaylistEditor: View {
    let playlistID: String?
    let template: String?
    var onDismiss: (() -> Void)?

    init(playlistID: String? = nil, template: String? = nil, onDismiss: (() -> Void)? = nil) {
        self.playlistID = playlistID
        self.template = template
        self.onDismiss = onDismiss
        // not at its name as on the PC: the keyboard would cover the rules
        self._nameFocused = State(initialValue: false)
    }

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme

    private struct EditableRule: Identifiable, Equatable {
        let id = UUID()
        var field: SmartPlaylist.Field
        var op: SmartPlaylist.Op
        var value: String
    }

    @State private var name = ""
    @State private var nameFocused: Bool
    @State private var match: SmartPlaylist.Match = .all
    @State private var sort: SmartPlaylist.Sort = .plays
    @State private var limitText = "50"
    @State private var rules: [EditableRule] = []
    @State private var foundCount = 0
    @State private var foundNames: [String] = []
    @State private var problem = ""
    @State private var settleTask: Task<Void, Never>?
    @State private var windowHeight: CGFloat = 700
    @State private var rulesSize = CGSize(width: 572, height: 40)

    private var creating: Bool { (playlistID ?? "").isEmpty }
    private var nameIsEmpty: Bool { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var fieldOptions: [(value: String, text: String)] {
        [
            ("plays", tr("Times played")),
            ("recentPlays", tr("Times played in 30 days")),
            ("lastPlayed", tr("Last played")),
            ("firstPlayed", tr("First played")),
            ("artist", tr("Artist")),
            ("title", tr("Title")),
            ("album", tr("Album")),
            ("minutes", tr("Minutes long")),
            ("tempo", tr("Tempo (BPM)")),
            ("source", tr("Plays from")),
            ("genre", tr("Genre (music files)")),
            ("year", tr("Year (music files)")),
        ]
    }

    private var sortOptions: [(value: String, text: String)] {
        [
            ("plays", tr("Most played")),
            ("recentPlays", tr("Most played in 30 days")),
            ("recent", tr("Last played first")),
            ("oldest", tr("Longest unplayed first")),
            ("added", tr("Newly discovered first")),
            ("title", tr("Title")),
            ("artist", tr("Artist")),
            ("length", tr("Shortest first")),
            ("tempo", tr("Slowest first")),
            ("random", tr("Mixed up every day")),
        ]
    }

    private func opsOptions(for field: SmartPlaylist.Field) -> [(value: String, text: String)] {
        switch fieldKind(field) {
        case .text:
            return [
                ("contains", tr("contains")),
                ("lacks", tr("doesn't contain")),
                ("is", tr("is exactly")),
            ]
        case .number:
            return [
                ("atLeast", tr("at least")),
                ("atMost", tr("at most")),
            ]
        case .days:
            return [
                ("within", tr("in the last (days)")),
                ("before", tr("not in the last (days)")),
            ]
        case .source:
            return [
                ("is", tr("is exactly")),
            ]
        }
    }

    private enum FieldKind { case text, number, days, source }

    private func fieldKind(_ field: SmartPlaylist.Field) -> FieldKind {
        switch field {
        case .plays, .recentPlays, .minutes, .tempo, .year: .number
        case .lastPlayed, .firstPlayed: .days
        case .source: .source
        case .artist, .title, .album, .genre: .text
        }
    }

    private func defaultOp(for field: SmartPlaylist.Field) -> SmartPlaylist.Op {
        switch fieldKind(field) {
        case .text: .contains
        case .number: .atLeast
        case .days: .within
        case .source: .is
        }
    }

    private func defaultValue(for field: SmartPlaylist.Field) -> String {
        switch field {
        case .plays: "5"
        case .recentPlays: "3"
        case .lastPlayed: "30"
        case .firstPlayed: "14"
        case .minutes: "4"
        case .tempo: "120"
        case .source: "online"
        case .year: "2020"
        case .artist, .title, .album, .genre: ""
        }
    }

    private func field(from raw: String) -> SmartPlaylist.Field {
        SmartPlaylist.Field(rawValue: raw) ?? .plays
    }

    private func op(from raw: String) -> SmartPlaylist.Op {
        SmartPlaylist.Op(rawValue: raw) ?? .atLeast
    }

    private func sortValue(from raw: String) -> SmartPlaylist.Sort {
        SmartPlaylist.Sort(rawValue: raw) ?? .plays
    }

    private func currentDefinition() -> SmartPlaylist {
        SmartPlaylist(
            id: playlistID ?? "",
            name: name,
            match: match,
            rules: rules.map { SmartPlaylist.Rule(field: $0.field, op: $0.op, value: $0.value) },
            sort: sort,
            limit: Int(limitText.trimmingCharacters(in: .whitespaces)) ?? 0
        )
    }

    private func refreshPreview() {
        let result = app.smartPlaylists.preview(currentDefinition())
        foundCount = result.count
        foundNames = result.names
    }

    private func schedulePreview() {
        settleTask?.cancel()
        settleTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            refreshPreview()
        }
    }

    private func loadInitial() {
        if let id = playlistID, !id.isEmpty, let existing = app.smartPlaylists.definition(id) {
            name = existing.name
            match = existing.match
            sort = existing.sort
            limitText = existing.limit > 0 ? "\(existing.limit)" : ""
            rules = existing.rules.map { EditableRule(field: $0.field, op: $0.op, value: $0.value) }
        } else if let template, !template.isEmpty,
                  let preset = SmartPlaylists.templates.first(where: { $0.id == template || $0.name == template }) {
            let def = preset.definition
            name = def.name
            match = def.match
            sort = def.sort
            limitText = def.limit > 0 ? "\(def.limit)" : ""
            rules = def.rules.map { EditableRule(field: $0.field, op: $0.op, value: $0.value) }
        } else {
            name = ""
            match = .all
            sort = .plays
            limitText = "50"
            rules = [EditableRule(field: .plays, op: .atLeast, value: "3")]
        }
        problem = ""
        refreshPreview()
    }

    private func addRule() {
        guard rules.count < 12 else { return }
        rules.append(EditableRule(field: .plays, op: .atLeast, value: "5"))
        refreshPreview()
    }

    private func changeField(at index: Int, to raw: String) {
        guard rules.indices.contains(index) else { return }
        let next = field(from: raw)
        rules[index].field = next
        rules[index].op = defaultOp(for: next)
        rules[index].value = defaultValue(for: next)
        refreshPreview()
    }

    private func dismiss() {
        if let onDismiss { onDismiss() } else { ui.dialog = nil }
    }

    private func save() {
        guard !nameIsEmpty else { return }
        let made = creating
        guard let savedID = app.smartPlaylists.save(currentDefinition()), !savedID.isEmpty else {
            problem = tr("The playlist could not be saved.")
            return
        }
        dismiss()
        if made, let card = app.smartPlaylists.playlists.first(where: { $0.id == savedID }) {
            ui.open(.playlist(card))
        }
    }

    var body: some View {
        StyledDialog(
            creating ? tr("New Smart Playlist") : tr("Edit Smart Playlist"),
            symbol: "auto_awesome",
            iconShape: "sunny",
            width: 620,
            outsideCloses: false,
            onDismiss: dismiss
        ) {
            VStack(alignment: .leading, spacing: 12) {
                OutlinedTextField(
                    text: $name,
                    placeholder: tr("Name"),
                    labelRises: true,
                    focus: $nameFocused,
                    accepted: save
                )

                SegmentedControl(
                    [
                        Segment(text: tr("Meets every rule")),
                        Segment(text: tr("Meets any rule")),
                    ],
                    current: match == .any ? 1 : 0
                ) { index in
                    match = index == 1 ? .any : .all
                    refreshPreview()
                }

                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                            ruleRow(index: index, rule: rule)
                        }
                    }
                    .background {
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { rulesSize = geo.size }
                                .onChange(of: geo.size) { _, size in rulesSize = size }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                // no taller than the rules are, however few
                .frame(height: min(rulesSize.height, max(120, windowHeight - 480)))

                TextButton(tr("Add Rule"), variant: .text, symbol: "add") {
                    addRule()
                }
                .disabled(rules.count >= 12)

                FlowLayout(spacing: 12) {
                    StyledText(tr("Order"), size: Appearance.fontSize.small, color: colors.onSurfaceVariant, lines: 1)
                        .frame(height: 40)

                    ChoiceButton(options: sortOptions, value: sort.rawValue) { chosen in
                        sort = sortValue(from: chosen)
                        refreshPreview()
                    }
                    .frame(width: 210)

                    StyledText(tr("At most"), size: Appearance.fontSize.small, color: colors.onSurfaceVariant, lines: 1)
                        .frame(height: 40)

                    OutlinedTextField(
                        text: $limitText,
                        placeholder: tr("No limit"),
                        compact: true,
                        accepted: save
                    )
                    .keyboardType(.numberPad)
                    .frame(width: 110, height: 40)
                    .onChange(of: limitText) { _, _ in schedulePreview() }
                }

                StyledText(
                    !problem.isEmpty
                        ? problem
                        : foundCount == 0
                        ? tr("No songs meet these rules yet. Songs you play here are added as you listen.")
                        : Format.joined([Format.songCount(foundCount), foundNames.joined(separator: ", ")], "  •  "),
                    size: Appearance.fontSize.smaller,
                    color: !problem.isEmpty ? colors.error : colors.onSurfaceVariant,
                    lines: nil
                )
            }
        } buttons: {
            TextButton(creating ? tr("Create") : tr("Save")) {
                save()
            }
            .disabled(nameIsEmpty)

            TextButton(tr("Cancel"), variant: .text) {
                dismiss()
            }
        }
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { windowHeight = geo.size.height }
                    .onChange(of: geo.size.height) { _, height in windowHeight = height }
            }
        }
        .onAppear(perform: loadInitial)
        .onDisappear { settleTask?.cancel() }
    }

    private func ruleRow(index: Int, rule: EditableRule) -> some View {
        let kind = fieldKind(rule.field)
        let valueBinding = Binding<String>(
            get: { rules.indices.contains(index) ? rules[index].value : "" },
            set: { newValue in
                guard rules.indices.contains(index) else { return }
                rules[index].value = newValue
                schedulePreview()
            }
        )

        // by the room there is, not by how long the words typed into it are
        return Group {
            if rulesSize.width >= 480 {
                HStack(spacing: 8) {
                    ChoiceButton(options: fieldOptions, value: rule.field.rawValue) { chosen in
                        changeField(at: index, to: chosen)
                    }
                    .frame(width: 190)

                    ChoiceButton(options: opsOptions(for: rule.field), value: rule.op.rawValue) { chosen in
                        guard rules.indices.contains(index) else { return }
                        rules[index].op = op(from: chosen)
                        refreshPreview()
                    }
                    .frame(width: 170)

                    ruleValueControl(index: index, rule: rule, kind: kind, binding: valueBinding)
                        .frame(minWidth: 80, maxWidth: .infinity)

                    IconButton("close", label: tr("Remove rule"), size: 40, iconSize: 20) {
                        guard rules.indices.contains(index) else { return }
                        rules.remove(at: index)
                        refreshPreview()
                    }
                }
                .frame(height: 40)
            } else {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        ChoiceButton(options: fieldOptions, value: rule.field.rawValue) { chosen in
                            changeField(at: index, to: chosen)
                        }
                        .frame(maxWidth: .infinity)

                        IconButton("close", label: tr("Remove rule"), size: 40, iconSize: 20) {
                            guard rules.indices.contains(index) else { return }
                            rules.remove(at: index)
                            refreshPreview()
                        }
                    }
                    .frame(height: 40)

                    HStack(spacing: 8) {
                        ChoiceButton(options: opsOptions(for: rule.field), value: rule.op.rawValue) { chosen in
                            guard rules.indices.contains(index) else { return }
                            rules[index].op = op(from: chosen)
                            refreshPreview()
                        }
                        .frame(width: 170)

                        ruleValueControl(index: index, rule: rule, kind: kind, binding: valueBinding)
                            .frame(minWidth: 80, maxWidth: .infinity)
                    }
                    .frame(height: 40)
                }
                .frame(height: 88)
            }
        }
    }

    @ViewBuilder
    private func ruleValueControl(
        index: Int,
        rule: EditableRule,
        kind: FieldKind,
        binding: Binding<String>
    ) -> some View {
        if kind == .source {
            ChoiceButton(
                options: [
                    ("online", tr("Streaming")),
                    ("file", tr("Music files")),
                ],
                value: rule.value == "file" ? "file" : "online"
            ) { chosen in
                guard rules.indices.contains(index) else { return }
                rules[index].value = chosen
                refreshPreview()
            }
        } else {
            OutlinedTextField(
                text: binding,
                placeholder: kind == .text ? tr("Text") : tr("Number"),
                compact: true,
                accepted: save
            )
            .frame(height: 40)
        }
    }
}
