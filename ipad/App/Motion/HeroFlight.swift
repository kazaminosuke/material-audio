// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct HeroDestination: Equatable {
    var rect: CGRect
    var radius: CGFloat
}

struct HeroDestinationKey: PreferenceKey {
    static let defaultValue: HeroDestination? = nil
    static func reduce(value: inout HeroDestination?, nextValue: () -> HeroDestination?) {
        if let next = nextValue() { value = next }
    }
}

struct HeroCardOriginsKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    /// Marks a collection hero cover as the landing target for `HeroFlight`.
    func heroDestination(radius: CGFloat = Appearance.sizes.artworkRadius) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: HeroDestinationKey.self,
                    value: HeroDestination(rect: proxy.frame(in: UiState.space), radius: radius)
                )
            }
        )
    }

    /// Reports a card cover's frame in `UiState.space` so returning hero
    /// flights land back on the card they came from.
    func heroCardOrigin(id: String) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: HeroCardOriginsKey.self,
                    value: [id: proxy.frame(in: UiState.space)]
                )
            }
        )
    }
}

/// Cover flying between a card and a collection hero (`qml/motion/HeroFlight.qml`).
struct HeroFlight: View {
    @Environment(UiState.self) private var ui
    @Environment(\.stillness) private var still
    @Environment(\.displayScale) private var displayScale

    var destination: HeroDestination?
    var cardOrigins: [String: CGRect] = [:]

    @State private var progress: CGFloat = 0
    @State private var activeHero: UiState.Hero?
    @State private var flightTask: Task<Void, Never>?
    @State private var deadlineTask: Task<Void, Never>?

    private static let deadlineMs: UInt64 = 2200

    init(destination: HeroDestination? = nil, cardOrigins: [String: CGRect] = [:]) {
        self.destination = destination
        self.cardOrigins = cardOrigins
    }

    var body: some View {
        Group {
            if let hero = activeHero, let target = resolvedTarget(for: hero) {
                let from = hero.from
                let to = target.rect
                let size = max(1, from.width + (to.width - from.width) * progress)
                let x = from.minX + (to.minX - from.minX) * progress
                let y = from.minY + (to.minY - from.minY) * progress
                let cornerRadius = max(0, hero.fromRadius + (target.radius - hero.fromRadius) * progress)
                let baseSize = max(1, from.width)
                let baseScale = size / baseSize
                let heroSize = Appearance.sizes.headerArtwork
                let heroScale = size / max(1, heroSize)

                ZStack(alignment: .topLeading) {
                    ArtworkImage(
                        hero.artworkURL,
                        radius: cornerRadius / max(0.01, baseScale),
                        circular: hero.circular,
                        crop: hero.circular,
                        squiggleTurning: false,
                        fades: false
                    )
                    .frame(width: baseSize, height: baseSize)
                    .scaleEffect(baseScale, anchor: .topLeading)

                    ArtworkImage(
                        hero.artworkURL,
                        radius: cornerRadius / max(0.01, heroScale),
                        circular: hero.circular,
                        crop: hero.circular,
                        squiggleTurning: false
                    )
                    .frame(width: heroSize, height: heroSize)
                    .scaleEffect(heroScale, anchor: .topLeading)
                }
                .frame(width: size, height: size, alignment: .topLeading)
                .position(x: x + size / 2, y: y + size / 2)
                .allowsHitTesting(false)
            }
        }
        .onChange(of: ui.hero) { _, newHero in
            startFlight(newHero)
        }
        .onChange(of: still.reduceMotion) { _, reduced in
            if reduced { land() }
        }
        .onDisappear {
            flightTask?.cancel()
            flightTask = nil
            deadlineTask?.cancel()
            deadlineTask = nil
        }
    }

    private func resolvedTarget(for hero: UiState.Hero) -> HeroDestination? {
        if hero.returning, let cardRect = cardOrigins[hero.card] {
            return HeroDestination(
                rect: cardRect,
                radius: hero.circular ? cardRect.width / 2 : Appearance.sizes.artworkRadius
            )
        }
        return destination
    }

    private func startFlight(_ hero: UiState.Hero?) {
        flightTask?.cancel()
        flightTask = nil
        deadlineTask?.cancel()
        deadlineTask = nil
        guard let hero, !still.reduceMotion, !still.performance else {
            activeHero = nil
            progress = 0
            if ui.hero != nil { ui.hero = nil }
            return
        }
        activeHero = hero
        progress = 0
        flightTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled, activeHero == hero else { return }
            Motion.run(Motion.defaultSpatial(reduced: still.reduceMotion), still: still) {
                progress = 1
            }
            try? await Task.sleep(for: .milliseconds(360))
            // the cover waits for the page's own, up to the deadline
            if !hero.returning, !hero.artworkURL.isEmpty {
                _ = await ArtworkLoader.shared.image(
                    hero.artworkURL, pixels: Int((Appearance.sizes.headerArtwork * displayScale).rounded(.up))
                )
            }
            guard !Task.isCancelled, activeHero == hero else { return }
            land()
        }
        deadlineTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(Self.deadlineMs)))
            guard !Task.isCancelled else { return }
            land()
        }
    }

    private func land() {
        flightTask?.cancel()
        flightTask = nil
        deadlineTask?.cancel()
        deadlineTask = nil
        activeHero = nil
        progress = 0
        if ui.hero != nil { ui.hero = nil }
    }
}
