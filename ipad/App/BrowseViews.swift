// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

struct TrackRow: View {
    let track: Track
    /// the list it is in, so that playing it plays on from there
    let list: [Track]
    var playlistID: String?
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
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
                    Artwork(seed: track.artworkSeed, picture: model.library.pictureURL(of: track), corner: 8)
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
                    Text(verbatim: timeString(ms: track.durationMs)).font(.caption.monospacedDigit())
                        .foregroundStyle(Color(palette.onSurfaceVariant))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                TrackMenu(track: track, playlistID: playlistID)
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                    .foregroundStyle(Color(palette.onSurfaceVariant))
            }
            .accessibilityLabel(Text("Song options"))
        }
        .frame(minHeight: 56)
        .contextMenu { TrackMenu(track: track, playlistID: playlistID) }
    }
}

struct TrackMenu: View {
    let track: Track
    var playlistID: String?
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator

    var body: some View {
        Button { model.player.playNext(track) } label: { Label("Play next", systemImage: "text.insert") }
        Button { model.player.addToQueue(track) } label: { Label("Add to queue", systemImage: "text.append") }
        Button { model.library.toggleLike(track.id) } label: {
            if model.library.isLiked(track.id) {
                Label("Remove from Liked", systemImage: "heart.slash")
            } else {
                Label("Like", systemImage: "heart")
            }
        }
        let editable = model.library.playlists.filter(\.isEditable)
        if !editable.isEmpty {
            Menu {
                ForEach(editable) { list in
                    Button(list.title) { model.library.add(track.id, to: list.id) }
                }
            } label: { Label("Add to playlist", systemImage: "text.badge.plus") }
        }
        if let playlistID, model.library.playlists.contains(where: { $0.id == playlistID }) {
            Button(role: .destructive) { model.library.remove(track.id, from: playlistID) } label: {
                Label("Remove from this playlist", systemImage: "minus.circle")
            }
        }
        if !track.albumID.isEmpty && !track.isLocalFile {
            Button { navigator.open(.album(track.albumID)) } label: { Label("Go to album", systemImage: "square.stack") }
        }
        if !track.artist.isEmpty && !track.isLocalFile {
            Button { navigator.open(.artist(track.artist)) } label: { Label("Go to artist", systemImage: "music.mic") }
        }
        if track.isLocalFile {
            Button(role: .destructive) { model.deleteImport(track.id) } label: {
                Label("Delete from this iPad", systemImage: "trash")
            }
        }
    }
}

private struct Card: View {
    let title: String
    let detail: String
    let seed: UInt64
    var action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Artwork(seed: seed, corner: 20)
                Text(verbatim: title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(verbatim: detail).font(.caption).lineLimit(1)
                    .foregroundStyle(Color(palette.onSurfaceVariant))
            }
        }
        .buttonStyle(Pressable())
        .hoverEffect()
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
    @Environment(Navigator.self) private var navigator

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 20) {
                switch model.home {
                case .loading:
                    ProgressView().padding(40)
                case .failed:
                    Notice(symbol: "wifi.exclamationmark", title: "Could not load music",
                           detail: "Check the connection and try again.") { Task { await model.loadHome() } }
                case let .loaded(sections):
                    ForEach(sections) { section in
                        switch section.id {
                        case .quickPicks:
                            SectionTitle(title: "Quick picks")
                            LazyVGrid(columns: rowColumns, spacing: 4) {
                                ForEach(section.tracks) { TrackRow(track: $0, list: section.tracks) }
                            }
                        case .albums:
                            SectionTitle(title: "Albums")
                            LazyVGrid(columns: cardColumns, spacing: 16) {
                                ForEach(section.albums) { album in
                                    Card(title: album.title, detail: album.artist, seed: album.artworkSeed) {
                                        navigator.open(.album(album.id))
                                    }
                                }
                            }
                        case .playlists:
                            SectionTitle(title: "Playlists")
                            LazyVGrid(columns: cardColumns, spacing: 16) {
                                ForEach(section.playlists) { list in
                                    Card(title: list.title, detail: "", seed: stableHash(list.id)) {
                                        navigator.open(.playlist(list.id))
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .refreshable { await model.loadHome() }
    }
}

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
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
                    ForEach(found.artists, id: \.self) { artist in
                        Button { navigator.open(.artist(artist)) } label: {
                            Label(artist, systemImage: "music.mic")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }
                }
                if !found.albums.isEmpty {
                    SectionTitle(title: "Albums")
                    LazyVGrid(columns: cardColumns, spacing: 16) {
                        ForEach(found.albums) { album in
                            Card(title: album.title, detail: album.artist, seed: album.artworkSeed) {
                                navigator.open(.album(album.id))
                            }
                        }
                    }
                }
                if !found.tracks.isEmpty {
                    SectionTitle(title: "Songs")
                    ForEach(found.tracks) { TrackRow(track: $0, list: found.tracks) }
                }
            }
        }
    }
}

struct LibraryView: View {
    private enum Tab: CaseIterable {
        case playlists, files, recent
        var title: LocalizedStringKey {
            switch self {
            case .playlists: return "Playlists"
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
                case .files: files
                case .recent: recent
                }
            }
            .padding(20)
        }
        .alert("New playlist", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Create") { model.library.createPlaylist(name) }
            Button("Cancel", role: .cancel) {}
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio],
                      allowsMultipleSelection: true) { result in
            guard case let .success(urls) = result else { return }
            busy = true
            failedImports = 0
            Task {
                for url in urls {
                    do { try await model.library.bringIn(url) } catch { failedImports += 1 }
                }
                busy = false
            }
        }
    }

    @ViewBuilder private var playlists: some View {
        Chip(title: "New playlist", symbol: "plus") {
            name = ""
            naming = true
        }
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

/// An album, a playlist, an artist's songs or the liked songs.
struct CollectionView: View {
    let route: Route
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @Environment(\.palette) private var palette
    @State private var loaded: Loadable<(title: String, detail: String, tracks: [Track])> = .loading
    @State private var filter = ""
    @State private var renaming = false
    @State private var name = ""
    @State private var editing = false

    private var playlist: Playlist? {
        guard case let .playlist(id) = route else { return nil }
        return model.library.playlists.first { $0.id == id }
    }

    /// Liked songs and the person's playlists follow the library as it changes.
    private var live: (title: String, detail: String, tracks: [Track])? {
        if route == .liked {
            return (String(localized: "Liked songs"), "", model.tracks(model.library.likedIDs))
        }
        if let playlist { return (playlist.title, "", model.tracks(playlist.trackIDs)) }
        return loaded.value
    }

    var body: some View {
        List {
            if let page = live {
                let shown = page.tracks.filter { matches(filter, [$0.title, $0.artist]) }
                header(page)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                if shown.isEmpty {
                    Notice(symbol: "music.note", title: "No songs here").listRowBackground(Color.clear)
                }
                ForEach(shown) { track in
                    TrackRow(track: track, list: shown, playlistID: playlist?.id)
                        .listRowBackground(Color.clear)
                }
                .onMove(perform: playlist != nil && filter.isEmpty ? { from, to in
                    model.library.move(in: playlist!.id, from: from, to: to)
                } : nil)
                .onDelete(perform: playlist != nil ? { offsets in
                    for index in offsets { model.library.remove(shown[index].id, from: playlist!.id) }
                } : nil)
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
            if let playlist {
                Button(editing ? "Done" : "Edit") { editing.toggle() }
                Menu {
                    Button {
                        name = playlist.title
                        renaming = true
                    } label: { Label("Rename", systemImage: "pencil") }
                    Button(role: .destructive) {
                        navigator.paths[navigator.destination]?.removeAll { $0 == route }
                        model.library.deletePlaylist(playlist.id)
                    } label: { Label("Delete playlist", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel(Text("Playlist options"))
                }
            }
        }
        .alert("Rename playlist", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Rename") { if let playlist { model.library.rename(playlist.id, to: name) } }
            Button("Cancel", role: .cancel) {}
        }
        .task(id: route) { await load() }
    }

    private func header(_ page: (title: String, detail: String, tracks: [Track])) -> some View {
        HStack(alignment: .bottom, spacing: 16) {
            Artwork(seed: page.tracks.first?.artworkSeed ?? 7, corner: 24).frame(width: 140)
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: page.title).font(.title.bold()).lineLimit(2)
                if !page.detail.isEmpty {
                    Text(verbatim: page.detail).foregroundStyle(Color(palette.onSurfaceVariant))
                }
                ViewThatFits(in: .horizontal) {
                    HStack { playButtons(page.tracks) }
                    VStack(alignment: .leading) { playButtons(page.tracks) }
                }
                .disabled(page.tracks.isEmpty)
            }
        }
    }

    @ViewBuilder private func playButtons(_ tracks: [Track]) -> some View {
        Chip(title: "Play", symbol: "play.fill") { model.player.play(tracks, shuffle: false) }
        Chip(title: "Shuffle", symbol: "shuffle") {
            model.player.play(tracks, at: Int.random(in: 0 ..< max(1, tracks.count)), shuffle: true)
        }
    }

    private func load() async {
        loaded = .loading
        do {
            switch route {
            case let .album(id):
                let album = try await model.catalog.album(id: id)
                loaded = .loaded((album.title, "\(album.artist) · \(album.year)", album.tracks))
            case let .artist(name):
                loaded = .loaded((name, "", try await model.catalog.tracks(by: name)))
            case let .playlist(id):
                if playlist != nil { return }
                let sections = try await model.catalog.home()
                guard let list = sections.flatMap(\.playlists).first(where: { $0.id == id }) else {
                    throw CatalogError.notFound
                }
                loaded = .loaded((list.title, "", model.tracks(list.trackIDs)))
            case .liked:
                return
            }
        } catch {
            loaded = .failed
        }
    }
}
