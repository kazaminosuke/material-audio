// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// A cover or a song's name that is pushed aside for the next song, to the
/// left, or for the one before, to the right.
private struct SongSwipe: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.stillness) private var still

    let travel: CGFloat

    @State private var shift: CGFloat = 0
    @State private var change: Task<Void, Never>?

    private var reach: CGFloat { min(90, travel * 0.4) }

    func body(content: Content) -> some View {
        content
            .offset(x: shift)
            .opacity(1 - min(0.7, Double(abs(shift) / max(1, travel)) * 0.9))
            .onSwipe(to: [.leading, .trailing], enabled: { app.player.hasSong && ui.dialog == nil && ui.menu == nil }) { event in
                switch event {
                case let .moved(by):
                    change?.cancel()
                    let possible = by.width < 0 ? app.player.canSkipForward : app.player.canSkipBackward
                    // where there is no song that way it hardly gives
                    shift = possible ? by.width : by.width * 0.2
                case let .ended(by, flung):
                    if by.width < 0, -flung.width > reach, app.player.canSkipForward {
                        leave(left: true)
                    } else if by.width > 0, flung.width > reach, app.player.canSkipBackward {
                        leave(left: false)
                    } else {
                        comeBack()
                    }
                case .cancelled:
                    comeBack()
                }
            }
            .onDisappear {
                change?.cancel()
                shift = 0
            }
    }

    private func comeBack() {
        withAnimation(Motion.animation(Motion.expressiveFastSpatial(0.35), still: still)) { shift = 0 }
    }

    private func leave(left: Bool) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let skip = { left ? app.player.skipForward() : app.player.skipBackward() }
        guard !still.performance, !still.reduceMotion else {
            shift = 0
            skip()
            return
        }
        change?.cancel()
        change = Task { @MainActor in
            withAnimation(.easeOut(duration: 0.14)) { shift = left ? -travel : travel }
            try? await Task.sleep(for: .milliseconds(140))
            // the song changes even if the view is on its way out
            skip()
            guard !Task.isCancelled else { return }
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { shift = (left ? travel : -travel) * 0.6 }
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.expressiveDefaultSpatial(0.44)) { shift = 0 }
        }
    }
}

extension View {
    func songSwipe(travel: CGFloat) -> some View { modifier(SongSwipe(travel: travel)) }
}
