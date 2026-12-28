// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A shelf or grid card: artwork, a title of up to two lines and a subtitle.
/// Pressing shrinks it slightly and dims it (qml/library/MediaCard.qml).
struct MediaCard<BadgeOverlay: View>: View {
    let artworkURL: String?
    var placeholderSymbol: String = "music_note"
    let title: String
    var fallbackKey: String = ""
    var subtitle: String = ""
    var circular: Bool = false
    var current: Bool = false
    var badgeSymbol: String = "arrow_forward"
    var artworkSize: CGFloat = Appearance.sizes.cardSize
    var titleLines: Int = 2
    var wavyOnHover: Bool? = nil
    var cardID: String = ""
    var launchesHero: Bool = true
    var menuEntries: (() -> [MenuEntry])? = nil
    let action: () -> Void
    @ViewBuilder var overlay: () -> BadgeOverlay

    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still
    @State private var hovered = false
    @State private var pressed = false
    @State private var tiltAcross: Double = 0
    @State private var tiltDown: Double = 0
    @State private var artworkFrame: CGRect = .zero

    init(
        artworkURL: String?,
        placeholderSymbol: String = "music_note",
        title: String,
        fallbackKey: String = "",
        subtitle: String = "",
        circular: Bool = false,
        current: Bool = false,
        badgeSymbol: String = "arrow_forward",
        artworkSize: CGFloat = Appearance.sizes.cardSize,
        titleLines: Int = 2,
        wavyOnHover: Bool? = nil,
        cardID: String = "",
        launchesHero: Bool = true,
        menuEntries: (() -> [MenuEntry])? = nil,
        action: @escaping () -> Void,
        @ViewBuilder overlay: @escaping () -> BadgeOverlay
    ) {
        self.artworkURL = artworkURL
        self.placeholderSymbol = placeholderSymbol
        self.title = title
        self.fallbackKey = fallbackKey
        self.subtitle = subtitle
        self.circular = circular
        self.current = current
        self.badgeSymbol = badgeSymbol
        self.artworkSize = artworkSize
        self.titleLines = titleLines
        self.wavyOnHover = wavyOnHover
        self.cardID = cardID
        self.launchesHero = launchesHero
        self.menuEntries = menuEntries
        self.action = action
        self.overlay = overlay
    }

    private var effectiveWavyOnHover: Bool {
        wavyOnHover ?? !circular
    }

    private var effectiveFallbackKey: String {
        fallbackKey.isEmpty ? title : fallbackKey
    }

    private func triggerAction() {
        if launchesHero, !still.reduceMotion, !still.performance, let artworkURL, !artworkURL.isEmpty, artworkFrame.width > 0 {
            ui.hero = UiState.Hero(
                artworkURL: artworkURL,
                circular: circular,
                from: artworkFrame,
                fromRadius: circular ? artworkSize / 2 : Appearance.sizes.artworkRadius,
                card: cardID.isEmpty ? effectiveFallbackKey : cardID,
                returning: false
            )
        }
        action()
    }

    var body: some View {
        Button { TouchTracker.shared.press(triggerAction) } label: {
            VStack(alignment: circular ? .center : .leading, spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    MediaArtwork(
                        source: artworkURL,
                        placeholderSymbol: placeholderSymbol,
                        fallbackKey: effectiveFallbackKey,
                        circular: circular,
                        badgeSymbol: badgeSymbol,
                        current: current,
                        hovered: hovered,
                        pressed: pressed,
                        wavy: effectiveWavyOnHover && (hovered || pressed),
                        cardID: cardID.isEmpty ? effectiveFallbackKey : cardID
                    )
                    .frame(width: artworkSize, height: artworkSize)
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { artworkFrame = geo.frame(in: UiState.space) }
                                .onChange(of: geo.frame(in: UiState.space)) { _, frame in
                                    artworkFrame = frame
                                }
                        }
                    )
                    .heroCardOrigin(id: cardID.isEmpty ? effectiveFallbackKey : cardID)

                    overlay()
                }
                .zIndex(1)

                StyledText(
                    title,
                    size: Appearance.fontSize.small,
                    weight: .semibold,
                    lines: titleLines
                )
                .multilineTextAlignment(circular ? .center : .leading)
                .frame(width: artworkSize, alignment: circular ? .center : .leading)
                .zIndex(0)

                if !subtitle.isEmpty {
                    StyledText(
                        subtitle,
                        size: Appearance.fontSize.smaller,
                        color: colors.onSurfaceVariant,
                        lines: 1
                    )
                    .multilineTextAlignment(circular ? .center : .leading)
                    .frame(width: artworkSize, alignment: circular ? .center : .leading)
                    .zIndex(0)
                }
            }
            .frame(width: artworkSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(MediaCardButtonStyle(hovered: hovered, pressed: $pressed, still: still, menu: menuEntries))
        .rotation3DEffect(.degrees(tiltAcross), axis: (x: 0, y: 1, z: 0))
        .rotation3DEffect(.degrees(tiltDown), axis: (x: 1, y: 0, z: 0))
        .animation(still.performance ? nil : Motion.defaultSpatial, value: tiltAcross)
        .animation(still.performance ? nil : Motion.defaultSpatial, value: tiltDown)
        .onContinuousHover { phase in
            switch phase {
            case let .active(location):
                hovered = true
                if !still.performance {
                    let w = max(1, artworkSize)
                    tiltAcross = (Double(location.x) / Double(w) - 0.5) * 12
                    tiltDown = (0.5 - Double(location.y) / Double(w)) * 10
                }
            case .ended:
                hovered = false
                tiltAcross = 0
                tiltDown = 0
            }
        }
        .onDisappear { pressed = false }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Format.joined([title, subtitle], ", "))
    }
}

extension MediaCard where BadgeOverlay == EmptyView {
    init(
        artworkURL: String?,
        placeholderSymbol: String = "music_note",
        title: String,
        fallbackKey: String = "",
        subtitle: String = "",
        circular: Bool = false,
        current: Bool = false,
        badgeSymbol: String = "arrow_forward",
        artworkSize: CGFloat = Appearance.sizes.cardSize,
        titleLines: Int = 2,
        wavyOnHover: Bool? = nil,
        cardID: String = "",
        launchesHero: Bool = true,
        menuEntries: (() -> [MenuEntry])? = nil,
        action: @escaping () -> Void
    ) {
        self.init(
            artworkURL: artworkURL,
            placeholderSymbol: placeholderSymbol,
            title: title,
            fallbackKey: fallbackKey,
            subtitle: subtitle,
            circular: circular,
            current: current,
            badgeSymbol: badgeSymbol,
            artworkSize: artworkSize,
            titleLines: titleLines,
            wavyOnHover: wavyOnHover,
            cardID: cardID,
            launchesHero: launchesHero,
            menuEntries: menuEntries,
            action: action
        ) {
            EmptyView()
        }
    }
}

private struct MediaCardButtonStyle: ButtonStyle {
    let hovered: Bool
    @Binding var pressed: Bool
    let still: Stillness
    let menu: (() -> [MenuEntry])?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : (hovered ? 1.03 : 1))
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: configuration.isPressed)
            .animation(still.performance ? nil : Motion.bounce(reduced: still.reduceMotion), value: hovered)
            .onChange(of: configuration.isPressed) { _, down in pressed = down }
            .menuOnHold(pressed: configuration.isPressed, menu)
    }
}
