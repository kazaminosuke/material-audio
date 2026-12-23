// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The songs whose lyrics have the line that was searched for
/// (qml/library/LyricMatches.qml).
struct LyricMatches: View {
    let margin: CGFloat

    init(margin: CGFloat) {
        self.margin = margin
    }

    @Environment(AppModel.self) private var app
    @State private var unfolded = false

    private let few = 3

    var body: some View {
        let songs = app.lyricsSearch.songs
        let lines = app.lyricsSearch.lines
        let shownCount = unfolded ? songs.count : min(songs.count, few)

        VStack(alignment: .leading, spacing: 2) {
            SectionHeader(tr("In the Lyrics"), symbol: "lyrics", iconShape: "cookie6")
                .padding(.horizontal, margin)

            Spacer().frame(height: 8)

            ForEach(0 ..< shownCount, id: \.self) { index in
                VStack(alignment: .leading, spacing: 2) {
                    SongRow(
                        index: index,
                        song: songs[index],
                        songs: songs,
                        showsNumber: false,
                        fromSearch: true
                    )

                    if lines.indices.contains(index) {
                        LyricMatchRow(row: index, line: lines[index])
                            .padding(.leading, 70)
                            .padding(.trailing, 14)
                    }
                }
                .padding(.horizontal, margin)
                .padding(.bottom, 6)
            }

            if !unfolded && app.lyricsSearch.count > few {
                TextButton(
                    tr("Show all %1", app.lyricsSearch.count),
                    variant: .text
                ) {
                    unfolded = true
                }
                .padding(.leading, margin + 56)
            }
        }
        .padding(.top, 18)
        .padding(.bottom, 10)
        .onChange(of: app.lyricsSearch.query) { _, _ in
            unfolded = false
        }
    }
}
