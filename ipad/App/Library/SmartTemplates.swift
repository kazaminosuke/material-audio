// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Playlists that fill themselves, ready to be made with a press
/// (qml/library/SmartTemplates.qml).
struct SmartTemplates: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme

    init() {}

    private struct TemplateItem: Identifiable {
        var id: String { nameKey }
        let symbol: String
        let shape: String
        let nameKey: String
        let aboutKey: String
        let rules: [SmartPlaylist.Rule]
        let sort: SmartPlaylist.Sort
        let limit: Int
    }

    private var templates: [TemplateItem] {
        [
            TemplateItem(
                symbol: "local_fire_department",
                shape: "softBurst",
                nameKey: /* tr */ "On Repeat",
                aboutKey: /* tr */ "What you've played most these 30 days",
                rules: [.init(field: .recentPlays, op: .atLeast, value: "2")],
                sort: .recentPlays,
                limit: 50
            ),
            TemplateItem(
                symbol: "history",
                shape: "cookie9",
                nameKey: /* tr */ "Forgotten Favourites",
                aboutKey: /* tr */ "Played often, but not in two months",
                rules: [
                    .init(field: .plays, op: .atLeast, value: "5"),
                    .init(field: .lastPlayed, op: .before, value: "60"),
                ],
                sort: .plays,
                limit: 50
            ),
            TemplateItem(
                symbol: "explore",
                shape: "clover4",
                nameKey: /* tr */ "New Discoveries",
                aboutKey: /* tr */ "First heard in the last two weeks",
                rules: [.init(field: .firstPlayed, op: .within, value: "14")],
                sort: .added,
                limit: 100
            ),
            TemplateItem(
                symbol: "favorite",
                shape: "heart",
                nameKey: /* tr */ "All-Time Top 100",
                aboutKey: /* tr */ "The hundred songs you've played most",
                rules: [.init(field: .plays, op: .atLeast, value: "1")],
                sort: .plays,
                limit: 100
            ),
            TemplateItem(
                symbol: "directions_run",
                shape: "sunny",
                nameKey: /* tr */ "Up-Tempo",
                aboutKey: /* tr */ "Songs of 120 to 180 beats a minute",
                rules: [
                    .init(field: .tempo, op: .atLeast, value: "120"),
                    .init(field: .tempo, op: .atMost, value: "180"),
                ],
                sort: .random,
                limit: 50
            ),
            TemplateItem(
                symbol: "folder_open",
                shape: "puffy",
                nameKey: /* tr */ "Unheard Files",
                aboutKey: /* tr */ "Music files you haven't played yet",
                rules: [
                    .init(field: .source, op: .is, value: "file"),
                    .init(field: .plays, op: .atMost, value: "0"),
                ],
                sort: .random,
                limit: 50
            ),
        ]
    }

    private func createFromTemplate(_ template: TemplateItem) {
        let definition = SmartPlaylist(
            id: "",
            name: tr(template.nameKey),
            match: .all,
            rules: template.rules,
            sort: template.sort,
            limit: template.limit
        )
        if let savedID = app.smartPlaylists.save(definition), !savedID.isEmpty,
           let card = app.smartPlaylists.playlists.first(where: { $0.id == savedID }) {
            ui.open(.playlist(card))
        }
    }

    var body: some View {
        let spacing: CGFloat = 12
        let columns = [GridItem(.adaptive(minimum: 260), spacing: spacing)]
        LazyVGrid(columns: columns, spacing: spacing) {
            ForEach(templates) { template in
                let name = tr(template.nameKey)
                let about = tr(template.aboutKey)
                RippleButton(
                    radius: Appearance.rounding.large,
                    background: colors.surfaceContainer,
                    hoverBackground: colors.surfaceContainerHigh
                ) {
                    createFromTemplate(template)
                } label: {
                    HStack(spacing: 14) {
                        ShapeIcon(
                            template.symbol,
                            shape: template.shape,
                            size: 40,
                            iconSize: 20
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            StyledText(
                                name,
                                size: Appearance.fontSize.small,
                                weight: .semibold,
                                lines: 1
                            )
                            StyledText(
                                about,
                                size: Appearance.fontSize.smaller,
                                color: colors.onSurfaceVariant,
                                lines: 1
                            )
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity)
                    .frame(height: 72)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Format.joined([name, about], ", "))
            }
        }
    }
}
