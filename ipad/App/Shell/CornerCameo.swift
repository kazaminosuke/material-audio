// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Ten seconds into a song from one particular soundtrack, a figure pops up
/// from the window's bottom-right corner, gives a thumbs up for five seconds,
/// and pops back down — once each time a song plays (qml/shell/CornerCameo.qml).
struct CornerCameo: View {
    @Environment(AppModel.self) private var app
    @Environment(\.stillness) private var still

    /// How far up it is: 0 out of sight below the corner, 1 all the way up.
    @State private var lift: CGFloat = 0
    /// The song it last came up for, so a song brings it once.
    @State private var seenTrackID: String?
    @State private var popTask: Task<Void, Never>?

    init() {}

    private var due: Bool {
        guard let song = app.player.current else { return false }
        return Self.isItsSoundtrack(song.album)
    }

    /// The soundtracks it comes up for, by their English, Japanese or romaji names.
    static func isItsSoundtrack(_ album: String) -> Bool {
        let lower = album.lowercased()
        return lower.contains("hero academia") || lower.contains("boku no hero") || album.contains("僕のヒーローアカデミア")
    }

    private func check() {
        guard due,
              let song = app.player.current,
              app.player.positionMs >= 10_000,
              seenTrackID != song.id else { return }
        seenTrackID = song.id
        pop()
    }

    private func pop() {
        popTask?.cancel()
        popTask = Task { @MainActor in
            Motion.run(Motion.outBack(0.56, overshoot: 1.7), still: still) {
                lift = 1
            }
            // up in 560 ms, then held for five seconds
            try? await Task.sleep(for: .milliseconds(still.performance ? 5000 : 5560))
            guard !Task.isCancelled else { return }
            Motion.run(Motion.inBack(0.42, overshoot: 1.4), still: still) {
                lift = 0
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            if due {
                let figureHeight = min(geo.size.height * 0.55, 440)
                let figureWidth = figureHeight * 534 / 909
                let x = geo.size.width - figureWidth - 28
                let y = geo.size.height - lift * figureHeight

                if let uiImage = UIImage(named: "cameo") {
                    Image(uiImage: uiImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: figureWidth, height: figureHeight)
                        .rotationEffect(.degrees((1 - min(Double(lift), 1)) * 14), anchor: .bottom)
                        .offset(x: x, y: y)
                        .allowsHitTesting(false)
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .onChange(of: app.player.positionMs) { _, _ in check() }
        .onChange(of: app.player.current?.id) { _, _ in check() }
        .onDisappear { popTask?.cancel() }
    }
}
