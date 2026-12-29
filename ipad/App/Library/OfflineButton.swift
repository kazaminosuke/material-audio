// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Keeps all of an album, a playlist or a podcast offline: how far that has
/// come while it goes on, and a menu to pause it, stop it or take it all away
/// (qml/library/OfflineButton.qml).
struct OfflineButton: View {
    let songs: [Track]
    /// More of the list is still to be loaded: it is, once it is wanted.
    var hasMore = false
    var loadingMore = false
    var loadMore: () -> Void = {}

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still

    private struct Loaded: Equatable {
        let count: Int
        let loading: Bool
    }

    /// The rest of the list is kept too as it comes in.
    @State private var following = false
    /// How much there was when more was asked for.
    @State private var followedCount = -1
    @State private var frameInRoot: CGRect = .zero

    private func save() {
        following = hasMore
        followedCount = -1
        app.offline.save(songs)
        if following && !loadingMore { follow() }
    }

    private func follow() {
        guard following else { return }
        app.offline.save(songs)
        // a page that brought nothing, as with no connection, is the last
        if !hasMore || (!loadingMore && songs.count == followedCount) {
            following = false
        } else if !loadingMore {
            followedCount = songs.count
            loadMore()
        }
    }

    var body: some View {
        let offline = app.offline
        let summary = offline.available ? offline.summary(of: songs) : Offline.Summary()
        if summary.total > 0 {
            let complete = summary.kept == summary.total && !hasMore
            let busy = summary.waiting + summary.paused > 0
            HeroButton(
                text: complete ? tr("Saved Offline")
                    : summary.waiting > 0 ? tr("%1 of %2", summary.kept, summary.total)
                    : summary.paused > 0 ? tr("Paused at %1 of %2", summary.kept, summary.total)
                    : summary.failed > 0 ? tr("%1 not saved", summary.failed)
                    : tr("Save Offline"),
                variant: complete ? .filled : .tonal,
                symbol: complete ? "offline_pin" : summary.waiting > 0 ? "downloading"
                    : summary.paused > 0 ? "pause" : summary.failed > 0 ? "error" : "download"
            ) {
                if complete || busy || summary.failed > 0 {
                    ui.popup(entries(summary), at: frameInRoot)
                } else {
                    save()
                }
            }
            // how much of the list is here, along the button's foot
            .overlay(alignment: .bottomLeading) {
                if busy {
                    GeometryReader { proxy in
                        Capsule()
                            .fill(colors.primary)
                            .frame(width: max(0, proxy.size.width - proxy.size.height) * summary.progress, height: 3)
                            .offset(x: proxy.size.height / 2, y: proxy.size.height - 8)
                            .animation(Motion.animation(.easeOut(duration: 0.3), still: still), value: summary.progress)
                    }
                    .allowsHitTesting(false)
                }
            }
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { frameInRoot = proxy.frame(in: UiState.space) }
                        .onChange(of: proxy.frame(in: UiState.space)) { _, rect in frameInRoot = rect }
                }
            )
            // both as one: a quick page may come and go between two looks
            .onChange(of: Loaded(count: songs.count, loading: loadingMore)) { _, now in
                if !now.loading { follow() }
            }
        }
    }

    private func entries(_ summary: Offline.Summary) -> [MenuEntry] {
        let offline = app.offline
        var items: [MenuEntry] = []
        func add(_ text: String, _ symbol: String, destructive: Bool = false, _ action: @escaping () -> Void) {
            items.append(.item(MenuItem(text: text, symbol: symbol, destructive: destructive, action: action)))
        }
        if summary.kept + summary.waiting + summary.paused + summary.failed < summary.total || hasMore {
            add(tr("Save the Rest Offline"), "download") { save() }
        }
        if summary.waiting > 0 {
            add(tr("Pause Downloads"), "pause") {
                following = false
                offline.pause(songs)
            }
        }
        if summary.paused + summary.failed > 0 {
            add(summary.paused > 0 ? tr("Resume Downloads") : tr("Try Again"),
                summary.paused > 0 ? "play_arrow" : "refresh") { offline.resume(songs) }
        }
        if summary.waiting + summary.paused + summary.failed > 0 {
            add(tr("Cancel Downloads"), "close") {
                following = false
                offline.cancel(songs)
            }
        }
        if summary.kept > 0 {
            add(tr("Remove All from Offline"), "delete", destructive: true) {
                following = false
                offline.remove(songs)
            }
        }
        return items
    }
}
