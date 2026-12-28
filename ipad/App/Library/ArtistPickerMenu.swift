// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Tappable artist label: jumps directly to the artist when there is one, or
/// opens a compact M3E `StyledMenu` picker anchored to itself when there are
/// multiple artists (`AlbumView`, `ImmersiveNowPlaying`, `PlayerBar`).
struct ArtistLinkButton<Label: View>: View {
    @Environment(UiState.self) private var ui
    @Environment(\.stillness) private var still

    let artists: [Card]
    let enabled: Bool
    let pressScale: CGFloat
    @ViewBuilder let label: (_ hovered: Bool, _ pressed: Bool) -> Label

    @State private var hovered = false
    @State private var pressed = false
    @State private var pressSeen = false
    @State private var pressBeganAt: Date?
    @State private var pressEndedAt: Date?
    @State private var tapBouncing = false
    @State private var tapBounceTask: Task<Void, Never>?
    @State private var frameInRoot: CGRect = .zero

    private static var tapBounceMs: Int { 150 }

    init(
        artists: [Card],
        enabled: Bool = true,
        pressScale: CGFloat = 0.96,
        @ViewBuilder label: @escaping (_ hovered: Bool, _ pressed: Bool) -> Label
    ) {
        self.artists = artists
        self.enabled = enabled
        self.pressScale = pressScale
        self.label = label
    }

    init(
        track: Track?,
        enabled: Bool = true,
        pressScale: CGFloat = 0.96,
        @ViewBuilder label: @escaping (_ hovered: Bool, _ pressed: Bool) -> Label
    ) {
        self.init(
            artists: track?.navigableArtists ?? [],
            enabled: enabled,
            pressScale: pressScale,
            label: label
        )
    }

    var body: some View {
        let targets = Card.navigableArtists(from: artists)
        let canTap = enabled && !targets.isEmpty
        let squished = canTap && (pressed || tapBouncing)
        let isHovered = canTap && hovered

        Group {
            if canTap {
                Button {
                    TouchTracker.shared.press {
                        if !still.performance {
                            let now = Date()
                            let seenForTap = pressed || (pressSeen && pressEndedAt.map { now.timeIntervalSince($0) < 0.25 } ?? false)
                            let heldMs = seenForTap ? max(0, Int((pressBeganAt.map { now.timeIntervalSince($0) } ?? 0) * 1000)) : 0
                            let remainingMs = max(0, Self.tapBounceMs - heldMs)
                            if remainingMs >= 16 {
                                tapBounceTask?.cancel()
                                tapBouncing = true
                                tapBounceTask = Task { @MainActor in
                                    try? await Task.sleep(for: .milliseconds(remainingMs))
                                    if !Task.isCancelled { tapBouncing = false }
                                }
                            }
                        }
                        pressSeen = false
                        pressBeganAt = nil
                        pressEndedAt = nil
                        ui.openArtists(targets, at: frameInRoot)
                    }
                } label: {
                    label(isHovered, squished)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PlainPressStyle(pressed: $pressed))
                .scaleEffect(squished ? pressScale : 1)
                .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: squished)
                .accessibilityLabel(
                    targets.count == 1
                        ? (targets[0].title.isEmpty ? tr("Go to Artist") : targets[0].title)
                        : tr("Go to Artist")
                )
            } else {
                label(false, false)
            }
        }
        .onHover { hovered = $0 }
        .onChange(of: pressed) { _, down in
            if down {
                pressSeen = true
                pressBeganAt = Date()
                pressEndedAt = nil
                tapBounceTask?.cancel()
                tapBounceTask = nil
                tapBouncing = false
            } else {
                pressEndedAt = Date()
            }
        }
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { frameInRoot = proxy.frame(in: UiState.space) }
                    .onChange(of: proxy.frame(in: UiState.space)) { _, rect in frameInRoot = rect }
            }
        )
        .onDisappear {
            hovered = false
            pressed = false
            pressSeen = false
            pressBeganAt = nil
            pressEndedAt = nil
            tapBouncing = false
            tapBounceTask?.cancel()
            tapBounceTask = nil
        }
    }
}
