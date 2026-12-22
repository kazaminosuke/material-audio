// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

struct TrackRow: View {
    let track: Track
    /// the list it is in, so that playing it plays on from there
    let list: [Track]
    var playlistID: String?
    var removeFromAccount: (() -> Void)?
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette

    var body: some View {
        let current = model.player.current?.id == track.id
        HStack(spacing: 12) {
            Button {
                if current {
                    model.player.toggle()
                } else {
                    model.player.play(list, at: list.firstIndex(of: track) ?? 0)
                }
            } label: {
                HStack(spacing: 12) {
                    Artwork(seed: track.artworkSeed, picture: model.picture(of: track), corner: 8, small: true)
                        .frame(width: 48, height: 48)
                        .overlay {
                            if current {
                                Image(systemName: model.player.isPlaying ? "waveform" : "pause.fill")
                                    .foregroundStyle(.white)
                                    .shadow(radius: 3)
                            }
                        }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: track.title).lineLimit(1)
                            .fontWeight(current ? .semibold : .regular)
                            .foregroundStyle(Color(current ? palette.primary : palette.onSurface))
                        Text(verbatim: track.artist).font(.caption).lineLimit(1)
                            .foregroundStyle(Color(palette.onSurfaceVariant))
                    }
                    Spacer(minLength: 0)
                    Text(verbatim: track.durationMs > 0 ? timeString(ms: track.durationMs) : "")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color(palette.onSurfaceVariant))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                TrackMenu(track: track, playlistID: playlistID, removeFromAccount: removeFromAccount)
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                    .foregroundStyle(Color(palette.onSurfaceVariant))
            }
            .accessibilityLabel(Text("Song options"))
        }
        .frame(minHeight: 56)
        .contextMenu {
            TrackMenu(track: track, playlistID: playlistID, removeFromAccount: removeFromAccount)
        }
    }
}

struct TrackMenu: View {
    let track: Track
    var playlistID: String?
    /// set on a song in one of the account's own playlists
    var removeFromAccount: (() -> Void)?
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    var body: some View {
        Button { model.player.playNext(track) } label: { Label("Play next", systemImage: "text.insert") }
        Button { model.player.addToQueue(track) } label: { Label("Add to queue", systemImage: "text.append") }
        Button { Task { await model.toggleLike(track) } } label: {
            if model.library.isLiked(track.id) {
                Label("Remove from Liked", systemImage: "heart.slash")
            } else {
                Label("Like", systemImage: "heart")
            }
        }
        if !model.library.playlists.isEmpty {
            Menu {
                ForEach(model.library.playlists) { list in
                    Button(list.title) { model.library.add(track, to: list.id) }
                }
            } label: { Label("Add to playlist", systemImage: "text.badge.plus") }
        }
        if let video = track.videoID, !model.accountPlaylists.isEmpty {
            Menu {
                ForEach(model.accountPlaylists) { list in
                    Button(list.title) { Task { await model.perform(.addToPlaylist(id: list.id, videoID: video)) } }
                }
            } label: { Label("Add to a YouTube Music playlist", systemImage: "text.badge.plus") }
        }
        if let playlistID, model.library.playlists.contains(where: { $0.id == playlistID }) {
            Button(role: .destructive) { model.library.remove(track.id, from: playlistID) } label: {
                Label("Remove from this playlist", systemImage: "minus.circle")
            }
        }
        if let removeFromAccount {
            Button(role: .destructive, action: removeFromAccount) {
                Label("Remove from this playlist", systemImage: "minus.circle")
            }
        }
        if !track.albumID.isEmpty && !track.isLocalFile {
            Button { navigator.open(.catalog(.album(track.albumID))) } label: {
                Label("Go to album", systemImage: "square.stack")
            }
        }
        if !track.artistID.isEmpty {
            Button { navigator.open(.catalog(.artist(track.artistID))) } label: {
                Label("Go to artist", systemImage: "music.mic")
            }
        }
        if track.isLocalFile {
            Button(role: .destructive) { model.deleteImport(track.id) } label: {
                Label("Delete from this iPad", systemImage: "trash")
            }
        }
    }
}

private struct CardTile: View {
    let card: Card
    @Environment(Navigator.self) private var navigator
    @Environment(\.palette) private var palette

    var body: some View {
        Button {
            switch card.kind {
            case .album: navigator.open(.catalog(.album(card.id)))
            case .artist: navigator.open(.catalog(.artist(card.id)))
            case .playlist: navigator.open(.catalog(.playlist(card.id)))
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Artwork(seed: stableHash(card.id), picture: artworkAddress(card.artworkURL),
                        corner: card.kind == .artist ? 999 : 20)
                Text(verbatim: card.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(verbatim: card.detail).font(.caption).lineLimit(1)
                    .foregroundStyle(Color(palette.onSurfaceVariant))
            }
        }
        .buttonStyle(Pressable())
        .hoverEffect()
    }
}

private struct CardGrid: View {
    let cards: [Card]
    var body: some View {
        LazyVGrid(columns: cardColumns, spacing: 16) {
            ForEach(cards) { CardTile(card: $0) }
        }
    }
}

/// Asks for the next part when pressed.
private struct MoreButton: View {
    var load: () async -> Void
    @State private var busy = false

    var body: some View {
        Group {
            if busy {
                ProgressView()
            } else {
                Chip(title: "Show more", symbol: "chevron.down") { run() }
            }
        }
        .frame(maxWidth: .infinity)
        .padding()
    }

    private func run() {
        busy = true
        Task {
            await load()
            busy = false
        }
    }
}

private let cardColumns = [GridItem(.adaptive(minimum: 140, maximum: 220), spacing: 16, alignment: .top)]
private let rowColumns = [GridItem(.adaptive(minimum: 320), spacing: 16)]

private struct SectionTitle: View {
    let title: LocalizedStringKey
    var body: some View {
        Text(title).font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 20) {
                switch model.home {
                case .loading:
                    ProgressView().padding(40)
                case .failed:
                    Notice(symbol: "wifi.exclamationmark", title: "Could not load music",
                           detail: "Check the connection and try again.") { Task { await model.loadHome() } }
                case let .loaded(page):
                    if page.shelves.isEmpty {
                        Notice(symbol: "music.note.house", title: "Nothing to show yet",
                               detail: "Search for music, or sign in to see your own.")
                    }
                    ForEach(page.shelves) { shelf in shelfView(shelf) }
                    if page.continuation != nil { MoreButton { await model.loadMoreHome() } }
                }
            }
            .padding(20)
        }
        .refreshable { await model.loadHome() }
    }

    @ViewBuilder private func shelfView(_ shelf: Shelf) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: shelf.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if !shelf.subtitle.isEmpty {
                Text(verbatim: shelf.subtitle).font(.subheadline)
                    .foregroundStyle(Color(palette.onSurfaceVariant))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        let tracks = shelf.tracks
        if !tracks.isEmpty {
            LazyVGrid(columns: rowColumns, spacing: 4) {
                ForEach(tracks) { TrackRow(track: $0, list: tracks) }
            }
        }
        if !shelf.cards.isEmpty { CardGrid(cards: shelf.cards) }
    }
}

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "magnifyingglass").accessibilityHidden(true)
                    TextField("Songs, albums, artists", text: $text)
                        .focused($focused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                    if !text.isEmpty {
                        IconButton(symbol: "xmark.circle.fill", label: "Clear") { text = "" }
                    }
                }
                .padding(.horizontal, 16).frame(minHeight: 56)
                .background(Color(palette.surfaceContainerHigh), in: Capsule())
                results
            }
            .padding(20)
        }
        .onAppear {
            text = model.query
            if text.isEmpty { focused = true }
        }
        .onChange(of: text) { _, value in
            if value != model.query { model.search(value) }
        }
    }

    @ViewBuilder private var results: some View {
        switch model.searchState {
        case .loading:
            ProgressView().frame(maxWidth: .infinity).padding(40)
        case .failed:
            Notice(symbol: "wifi.exclamationmark", title: "Search failed",
                   detail: "Check the connection and try again.") { model.search(text) }
        case let .loaded(found):
            if found.isEmpty {
                if text.trimmingCharacters(in: .whitespaces).isEmpty {
                    Notice(symbol: "magnifyingglass", title: "Search for music")
                } else {
                    Notice(symbol: "questionmark.circle", title: "No results", detail: "Try other words.")
                }
            } else {
                if !found.artists.isEmpty {
                    SectionTitle(title: "Artists")
                    CardGrid(cards: found.artists)
                }
                if !found.albums.isEmpty {
                    SectionTitle(title: "Albums")
                    CardGrid(cards: found.albums)
                }
                if !found.playlists.isEmpty {
                    SectionTitle(title: "Playlists")
                    CardGrid(cards: found.playlists)
                }
                if !found.tracks.isEmpty {
                    SectionTitle(title: "Songs")
                    ForEach(found.tracks) { TrackRow(track: $0, list: found.tracks) }
                    if found.continuation != nil { MoreButton { await model.loadMoreSongs() } }
                }
            }
        }
    }
}

struct LibraryView: View {
    private enum Tab: CaseIterable {
        case playlists, account, files, recent
        var title: LocalizedStringKey {
            switch self {
            case .playlists: return "Playlists"
            case .account: return "YouTube Music"
            case .files: return "On this iPad"
            case .recent: return "Recent"
            }
        }
    }
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @Environment(\.palette) private var palette
    @State private var tab = Tab.playlists
    @State private var filter = ""
    @State private var naming = false
    @State private var namingOnAccount = false
    @State private var name = ""
    @State private var importing = false
    @State private var busy = false
    @State private var failedImports = 0

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                Picker("Section", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                TextField("Filter", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                switch tab {
                case .playlists: playlists
                case .account: AccountLibrary(filter: filter) { newPlaylist(onAccount: true) }
                case .files: files
                case .recent: recent
                }
            }
            .padding(20)
        }
        .alert("New playlist", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Create") {
                if namingOnAccount {
                    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task {
                        if !title.isEmpty, await model.perform(.createPlaylist(title: title)) {
                            await model.loadAccountPlaylists()
                        }
                    }
                } else {
                    model.library.createPlaylist(name)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio],
                      allowsMultipleSelection: true) { result in
            guard case let .success(urls) = result else { return }
            busy = true
            failedImports = 0
            Task {
                for url in urls {
                    let scoped = url.startAccessingSecurityScopedResource()
                    do { try await model.library.bringIn(url) } catch { failedImports += 1 }
                    if scoped { url.stopAccessingSecurityScopedResource() }
                }
                busy = false
            }
        }
    }

    private func newPlaylist(onAccount: Bool) {
        name = ""
        namingOnAccount = onAccount
        naming = true
    }

    @ViewBuilder private var playlists: some View {
        Chip(title: "New playlist", symbol: "plus") { newPlaylist(onAccount: false) }
            .frame(maxWidth: .infinity, alignment: .leading)
        row(title: Text("Liked songs"), count: model.library.likedIDs.count, symbol: "heart.fill", route: .liked)
        let mine = model.library.playlists.filter { matches(filter, [$0.title]) }
        ForEach(mine) { list in
            row(title: Text(verbatim: list.title), count: list.trackIDs.count, symbol: "music.note.list",
                route: .playlist(list.id))
        }
    }

    private func row(title: Text, count: Int, symbol: String, route: Route) -> some View {
        Button { navigator.open(route) } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).frame(width: 48, height: 48)
                    .background(Color(palette.secondaryContainer), in: RoundedRectangle(cornerRadius: 12))
                title
                Spacer()
                Text(verbatim: "\(count)").foregroundStyle(Color(palette.onSurfaceVariant))
                Image(systemName: "chevron.right").foregroundStyle(Color(palette.outline))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var files: some View {
        HStack {
            Chip(title: "Add music files", symbol: "square.and.arrow.down") { importing = true }
                .disabled(busy)
            if busy { ProgressView() }
            Spacer()
        }
        if failedImports > 0 {
            Text("\(failedImports) files could not be added.").font(.footnote)
                .foregroundStyle(Color(palette.error))
        }
        let songs = model.filteredImports(filter)
        if songs.isEmpty {
            Notice(symbol: "folder", title: "No files here",
                   detail: "Add music from the Files app. A copy stays on this iPad.")
        }
        ForEach(songs) { TrackRow(track: $0, list: songs) }
    }

    @ViewBuilder private var recent: some View {
        let songs = model.tracks(model.library.recentIDs).filter { matches(filter, [$0.title, $0.artist]) }
        if songs.isEmpty { Notice(symbol: "clock", title: "Nothing played yet") }
        ForEach(songs) { TrackRow(track: $0, list: songs) }
    }
}

/// The signed-in account's playlists, albums and artists.
private struct AccountLibrary: View {
    let filter: String
    var create: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @State private var kind = LibraryKind.playlists
    @State private var cards: [Card] = []
    @State private var continuation: String?
    @State private var state = Loadable<Bool>.loading
    /// what `cards` answers
    @State private var shown: Request?

    /// Asked again when the account's playlists changed.
    private struct Request: Equatable {
        var kind: LibraryKind
        var playlists: [Card]
    }

    var body: some View {
        if !model.account.isSignedIn {
            Notice(symbol: "person.crop.circle", title: "Not signed in",
                   detail: "Sign in to see your YouTube Music library.")
            Chip(title: "Sign in", symbol: "person.badge.key") { navigator.showsSignIn = true }
        } else {
            Picker("Section", selection: $kind) {
                Text("Playlists").tag(LibraryKind.playlists)
                Text("Albums").tag(LibraryKind.albums)
                Text("Artists").tag(LibraryKind.artists)
            }
            .pickerStyle(.segmented)
            // On what is always there: further down it may be off the screen,
            // where nothing runs.
            .task(id: Request(kind: kind, playlists: model.accountPlaylists)) { await load() }
            HStack {
                Chip(title: "Liked songs", symbol: "heart.fill") { navigator.open(.catalog(.liked)) }
                if kind == .playlists { Chip(title: "New playlist", symbol: "plus", action: create) }
                Spacer()
            }
            switch state {
            case .loading:
                ProgressView().padding(40)
            case .failed:
                Notice(symbol: "wifi.exclamationmark", title: "Could not load music",
                       detail: "Check the connection and try again.") { Task { await load() } }
            case .loaded:
                CardGrid(cards: cards.filter { matches(filter, [$0.title]) })
                if continuation != nil { MoreButton { await more() } }
            }
        }
    }

    private func load() async {
        let asked = Request(kind: kind, playlists: model.accountPlaylists)
        // only scrolled back into view
        guard asked != shown else { return }
        if shown?.kind != asked.kind || state.isFailed { state = .loading }
        do {
            let page = try await model.catalog.library(asked.kind, continuation: nil)
            guard asked.kind == kind else { return }
            (cards, continuation) = (page.cards, page.continuation)
            shown = asked
            state = .loaded(true)
        } catch {
            if asked.kind == kind && !Task.isCancelled { state = .failed }
        }
    }

    private func more() async {
        let asked = kind
        guard let cursor = continuation,
              let page = try? await model.catalog.library(asked, continuation: cursor), asked == kind else { return }
        let seen = Set(cards.map(\.id))
        cards += page.cards.filter { !seen.contains($0.id) }
        continuation = page.continuation == cursor ? nil : page.continuation
    }
}

/// An album, a playlist, an artist or the liked songs.
struct CollectionView: View {
    let route: Route
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @Environment(\.palette) private var palette
    @State private var loaded: Loadable<CollectionPage> = .loading
    @State private var filter = ""
    @State private var renaming = false
    @State private var name = ""
    @State private var editing = false

    private var playlist: Playlist? {
        guard case let .playlist(id) = route else { return nil }
        return model.library.playlists.first { $0.id == id }
    }

    /// This iPad's liked songs and playlists follow the library as it changes.
    private var live: CollectionPage? {
        if route == .liked {
            return CollectionPage(title: String(localized: "Liked songs"),
                                  tracks: model.tracks(model.library.likedIDs))
        }
        if let playlist {
            return CollectionPage(title: playlist.title, tracks: model.tracks(playlist.trackIDs))
        }
        return loaded.value
    }

    /// The account playlist that may be changed, if this is one.
    private var ownedPlaylist: String? {
        if case let .catalog(.playlist(id)) = route, loaded.value?.owned == true { return id }
        return nil
    }

    var body: some View {
        let listID = playlist?.id
        List {
            if let page = live {
                let shown = page.tracks.filter { matches(filter, [$0.title, $0.artist]) }
                header(page)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                if shown.isEmpty && page.releases.isEmpty {
                    Notice(symbol: "music.note", title: "No songs here").listRowBackground(Color.clear)
                }
                ForEach(shown) { track in
                    TrackRow(track: track, list: shown, playlistID: listID,
                             removeFromAccount: removal(track, page))
                        .listRowBackground(Color.clear)
                }
                .onMove(perform: mover(listID))
                .onDelete(perform: deleter(listID, shown))
                if case let .catalog(source) = route, page.continuation != nil {
                    MoreButton {
                        if let longer = await model.more(source, after: page) { loaded = .loaded(longer) }
                    }
                    .listRowBackground(Color.clear)
                }
                if !page.releases.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle(title: "Albums")
                        CardGrid(cards: page.releases)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else if loaded.isFailed {
                Notice(symbol: "wifi.exclamationmark", title: "Could not load music",
                       detail: "Check the connection and try again.") { Task { await load() } }
                    .listRowBackground(Color.clear)
            } else {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color(palette.surface))
        .environment(\.editMode, .constant(editing ? .active : .inactive))
        .searchable(text: $filter, prompt: Text("Filter"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if playlist != nil {
                Button(editing ? "Done" : "Edit") { editing.toggle() }
            }
            if playlist != nil || ownedPlaylist != nil {
                Menu {
                    Button {
                        name = live?.title ?? ""
                        renaming = true
                    } label: { Label("Rename", systemImage: "pencil") }
                    Button(role: .destructive) { delete() } label: {
                        Label("Delete playlist", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel(Text("Playlist options"))
                }
            }
        }
        .alert("Rename playlist", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Rename") { rename() }
            Button("Cancel", role: .cancel) {}
        }
        // Coming back to it keeps what is there, as far as it was opened.
        .task(id: route) { if loaded.value == nil { await load() } }
    }

    /// nil where songs cannot be moved. The ID is taken now: the playlist may
    /// be gone when the gesture ends.
    private func mover(_ id: String?) -> ((IndexSet, Int) -> Void)? {
        guard let id, filter.isEmpty else { return nil }
        return { from, to in model.library.move(in: id, from: from, to: to) }
    }

    private func deleter(_ id: String?, _ shown: [Track]) -> ((IndexSet) -> Void)? {
        guard let id else { return nil }
        return { offsets in
            for index in offsets { model.library.remove(shown[index].id, from: id) }
        }
    }

    private func rename() {
        if let playlist {
            model.library.rename(playlist.id, to: name)
        } else if let id = ownedPlaylist {
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            Task {
                if !title.isEmpty, await model.perform(.renamePlaylist(id: id, title: title)) {
                    await model.loadAccountPlaylists()
                    await load()
                }
            }
        }
    }

    private func delete() {
        let owned = ownedPlaylist
        navigator.paths[navigator.destination]?.removeAll { $0 == route }
        if let playlist {
            model.library.deletePlaylist(playlist.id)
        } else if let owned {
            Task {
                if await model.perform(.deletePlaylist(id: owned)) { await model.loadAccountPlaylists() }
            }
        }
    }

    private func removal(_ track: Track, _ page: CollectionPage) -> (() -> Void)? {
        guard let id = ownedPlaylist, let video = track.videoID, let item = page.itemIDs[track.id] else {
            return nil
        }
        return {
            Task {
                if await model.perform(.removeFromPlaylist(id: id, videoID: video, itemID: item)),
                   var page = loaded.value {
                    page.tracks.removeAll { $0.id == track.id }
                    loaded = .loaded(page)
                }
            }
        }
    }

    private func header(_ page: CollectionPage) -> some View {
        HStack(alignment: .bottom, spacing: 16) {
            Artwork(seed: page.tracks.first?.artworkSeed ?? 7,
                    picture: artworkAddress(page.artworkURL) ?? page.tracks.first.flatMap { model.picture(of: $0) },
                    corner: 24)
                .frame(width: 140)
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: page.title).font(.title.bold()).lineLimit(2)
                if !page.detail.isEmpty {
                    Text(verbatim: page.detail).lineLimit(3)
                        .foregroundStyle(Color(palette.onSurfaceVariant))
                }
                ViewThatFits(in: .horizontal) {
                    HStack { playButtons(page.tracks) }
                    VStack(alignment: .leading) { playButtons(page.tracks) }
                }
                .disabled(page.tracks.isEmpty)
                if model.account.isSignedIn { accountButton(page) }
            }
        }
    }

    /// Keep an album or playlist in the account's library, or follow an artist.
    @ViewBuilder private func accountButton(_ page: CollectionPage) -> some View {
        if case let .catalog(.album(id)) = route, let saved = page.saved {
            Chip(title: saved ? "Remove from library" : "Save to library",
                 symbol: saved ? "bookmark.slash" : "bookmark") {
                change(.saveAlbum(id: id, !saved)) { $0.saved = !saved }
            }
        } else if case let .catalog(.playlist(id)) = route, let saved = page.saved, !page.owned {
            Chip(title: saved ? "Remove from library" : "Save to library",
                 symbol: saved ? "bookmark.slash" : "bookmark") {
                change(.savePlaylist(id: id, !saved)) { $0.saved = !saved }
            }
        } else if case let .catalog(.artist(id)) = route, let subscribed = page.subscribed {
            Chip(title: subscribed ? "Unsubscribe" : "Subscribe",
                 symbol: subscribed ? "person.badge.minus" : "person.badge.plus") {
                change(.subscribe(artistID: id, !subscribed)) { $0.subscribed = !subscribed }
            }
        }
    }

    private func change(_ action: CatalogAction, _ apply: @escaping (inout CollectionPage) -> Void) {
        Task {
            guard await model.perform(action), var page = loaded.value else { return }
            apply(&page)
            loaded = .loaded(page)
        }
    }

    @ViewBuilder private func playButtons(_ tracks: [Track]) -> some View {
        Chip(title: "Play", symbol: "play.fill") { model.player.play(tracks, shuffle: false) }
        Chip(title: "Shuffle", symbol: "shuffle") {
            model.player.play(tracks, at: Int.random(in: 0 ..< max(1, tracks.count)), shuffle: true)
        }
    }

    private func load() async {
        guard case let .catalog(source) = route else { return }
        if loaded.value == nil { loaded = .loading }
        do {
            loaded = .loaded(try await model.catalog.page(source, continuation: nil))
        } catch {
            if !Task.isCancelled && loaded.value == nil { loaded = .failed }
        }
    }
}
