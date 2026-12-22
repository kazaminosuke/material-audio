// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

enum Destination: String, CaseIterable, Identifiable {
    case home, search, library, speaker, settings
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .home: return "Home"
        case .search: return "Search"
        case .library: return "Library"
        case .speaker: return "PC speaker"
        case .settings: return "Settings"
        }
    }
    var symbol: String {
        switch self {
        case .home: return "house"
        case .search: return "magnifyingglass"
        case .library: return "books.vertical"
        case .speaker: return "hifispeaker.2"
        case .settings: return "gearshape"
        }
    }
}

enum Route: Hashable {
    /// on YouTube Music
    case catalog(CatalogRoute)
    /// kept on this iPad
    case playlist(String)
    case liked
}

/// Navigation state, shared so that any row can open an album or artist.
@Observable
final class Navigator {
    var destination = Destination.home
    var paths: [Destination: [Route]] = [:]
    var showsNowPlaying = false
    var showsSignIn = false

    func open(_ route: Route) {
        showsNowPlaying = false
        if destination == .speaker || destination == .settings { destination = .library }
        if paths[destination]?.last != route { paths[destination, default: []].append(route) }
    }

    /// Choosing the current destination again goes back to its first page.
    func select(_ next: Destination) {
        if destination == next { paths[next] = [] }
        destination = next
    }
}

struct RootView: View {
    @ObservedObject var receiver: Receiver
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.accessibilityReduceMotion) private var systemCalm
    @State private var navigator = Navigator()
    @State private var seed = RGB(0.40, 0.31, 0.64)
    @Namespace private var artwork

    private var dark: Bool {
        switch model.settings.appearance {
        case .system: return systemScheme == .dark
        case .light: return false
        case .dark: return true
        }
    }

    var body: some View {
        @Bindable var navigator = navigator
        let palette = Palette(seed: seed, dark: dark)
        let calm = systemCalm || model.settings.reduceMotion
        GeometryReader { space in
            // Full screen and wide Split View get the rail; a narrow column
            // gets a bar along the bottom.
            let rail = space.size.width >= 700
            ZStack {
                HStack(spacing: 0) {
                    if rail { NavigationRail(navigator: navigator) }
                    VStack(spacing: 0) {
                        content
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if model.player.current != nil && !navigator.showsNowPlaying {
                            MiniPlayer(navigator: navigator, artwork: artwork, wide: space.size.width >= 700)
                                .padding(.horizontal, 12).padding(.bottom, 8)
                                .transition(calm ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        }
                        if !rail { NavigationBar(navigator: navigator) }
                    }
                }
                .accessibilityHidden(navigator.showsNowPlaying)
                if navigator.showsNowPlaying {
                    NowPlayingView(navigator: navigator, artwork: artwork)
                        .transition(calm ? .opacity : .move(edge: .bottom))
                        .zIndex(1)
                }
            }
            .animation(Motion.defaultSpatial.animation(calm), value: navigator.showsNowPlaying)
            .animation(Motion.defaultSpatial.animation(calm), value: model.player.current != nil)
        }
        .background(Color(palette.surface).ignoresSafeArea())
        .foregroundStyle(Color(palette.onSurface))
        .tint(Color(palette.primary))
        .environment(\.palette, palette)
        .environment(\.calm, calm)
        .environment(navigator)
        .preferredColorScheme(model.settings.appearance == .system ? nil : (dark ? .dark : .light))
        .task(id: model.player.current?.id) { await recolor() }
        .sheet(isPresented: $navigator.showsSignIn) {
            SignInView { session in Task { await model.account.signIn(session) } }
        }
        .alert("Could not change your YouTube Music library.",
               isPresented: Binding(get: { model.actionFailed }, set: { model.actionFailed = $0 })) {
            Button("OK", role: .cancel) {}
        }
    }

    private func recolor() async {
        guard let track = model.player.current else { return }
        var found: RGB?
        if let url = model.picture(of: track), let image = await Pictures.shared.load(url) {
            found = await Task.detached { averageColor(of: image) }.value
        }
        if !Task.isCancelled { seed = found ?? Palette.seed(for: track.artworkSeed) }
    }

    @ViewBuilder private var content: some View {
        @Bindable var navigator = navigator
        let destination = navigator.destination
        NavigationStack(path: Binding(
            get: { navigator.paths[destination] ?? [] },
            set: { navigator.paths[destination] = $0 })) {
            Group {
                switch destination {
                case .home: HomeView()
                case .search: SearchView()
                case .library: LibraryView()
                case .speaker: SpeakerView(receiver: receiver)
                case .settings: SettingsView(receiver: receiver)
                }
            }
            .navigationTitle(Text(destination.title))
            .navigationDestination(for: Route.self) { CollectionView(route: $0) }
        }
        .id(destination)
    }
}

private struct NavigationRail: View {
    var navigator: Navigator
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                ForEach(Destination.allCases) { item in
                    DestinationButton(item: item, navigator: navigator)
                }
            }
            .padding(.vertical, 16)
        }
        .frame(width: 92)
        .background(Color(palette.surfaceContainer).ignoresSafeArea())
    }
}

private struct NavigationBar: View {
    var navigator: Navigator
    @Environment(\.palette) private var palette

    var body: some View {
        HStack {
            ForEach(Destination.allCases) { item in
                DestinationButton(item: item, navigator: navigator).frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 8)
        .background(Color(palette.surfaceContainer).ignoresSafeArea())
    }
}

private struct DestinationButton: View {
    let item: Destination
    var navigator: Navigator
    @Environment(\.palette) private var palette
    @Environment(\.calm) private var calm

    var body: some View {
        let selected = navigator.destination == item
        Button {
            navigator.select(item)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: item.symbol)
                    .symbolVariant(selected ? .fill : .none)
                    .font(.title3)
                    .frame(width: selected ? 56 : 40, height: 32)
                    .background(selected ? Color(palette.secondaryContainer) : .clear, in: Capsule())
                Text(item.title).font(.caption2.weight(selected ? .semibold : .regular))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(Color(selected ? palette.onSecondaryContainer : palette.onSurfaceVariant))
            .frame(minWidth: 56, minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressable())
        .animation(Motion.fastSpatial.animation(calm), value: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// By itself, so that only this follows the position, which moves many times a
/// second.
private struct PlaybackProgress: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let duration = Double(max(1, model.player.durationMs))
        ProgressView(value: min(Double(model.player.positionMs), duration), total: duration)
            .progressViewStyle(.linear)
            .accessibilityHidden(true)
    }
}

private struct MiniPlayer: View {
    var navigator: Navigator
    var artwork: Namespace.ID
    var wide: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette

    var body: some View {
        if let track = model.player.current {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button {
                        navigator.showsNowPlaying = true
                    } label: {
                        HStack(spacing: 12) {
                            Artwork(seed: track.artworkSeed, picture: model.picture(of: track), corner: 14, small: true)
                                .matchedGeometryEffect(id: "artwork", in: artwork)
                                .frame(width: 52, height: 52)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(verbatim: track.artist).font(.caption).lineLimit(1)
                                    .foregroundStyle(Color(palette.onSurfaceVariant))
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Opens the player"))
                    if wide { IconButton(symbol: "backward.fill", label: "Previous") { model.player.previous() } }
                    PlayButton(playing: model.player.isPlaying, size: 48) { model.player.toggle() }
                    IconButton(symbol: "forward.fill", label: "Next") { model.player.next() }
                }
                .padding(8)
                PlaybackProgress()
                    .padding(.horizontal, 20)
                    .padding(.bottom, 4)
            }
            .background(Color(palette.surfaceContainerHigh), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
            .gesture(DragGesture(minimumDistance: 20).onEnded { drag in
                if drag.translation.height < -30 { navigator.showsNowPlaying = true }
            })
        }
    }
}
