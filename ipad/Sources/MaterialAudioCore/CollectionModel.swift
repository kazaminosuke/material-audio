// SPDX-License-Identifier: GPL-3.0-or-later
// Live per-page model for playlists, albums, artists, liked/saved songs, history and local tracks.
import Foundation
import Observation

@MainActor
@Observable
public final class CollectionModel {
    public enum SortOrder: String, CaseIterable, Codable, Hashable, Sendable {
        case playlist, title, artist, album, duration
    }

    public let page: Page
    public private(set) var card: Card?
    public private(set) var title: String
    public private(set) var description: String
    /// Individual navigable artists for an album page when reported by the catalog.
    public private(set) var artists: [Card] = []
    public private(set) var facts: String = ""
    public private(set) var artworkURL: String?
    public private(set) var songs: [Track] = []
    public private(set) var loading = false
    public private(set) var failed = false
    public private(set) var loadingMore = false
    public private(set) var busy = false

    public var filterQuery: String = ""
    public private(set) var sortOrder: SortOrder = .playlist
    public private(set) var sortReversed = false

    public private(set) var editable = false
    public private(set) var saved: Bool?

    // MARK: Artist-specific state
    public private(set) var topSongs: [Track] = []
    public private(set) var videos: [Track] = []
    public private(set) var releases: [Card] = []
    public private(set) var loadingReleases = false
    public private(set) var subscribed: Bool?
    public private(set) var subscribers: String = ""

    private var continuation: String?
    @ObservationIgnored private var loaded = false
    private var completePlaylistOrder = false
    @ObservationIgnored private var itemIDs: [String: String] = [:]
    private var songsPlaylistID: String?
    private var videosPlaylistID: String?
    private var albumsParams: String?
    private var singlesParams: String?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var releasesTask: Task<Void, Never>?
    @ObservationIgnored private var actionTask: Task<Void, Never>?
    @ObservationIgnored private var loadGeneration = 0

    @ObservationIgnored private let catalog: any CatalogService
    @ObservationIgnored private let localFiles: LocalFiles
    @ObservationIgnored private let smartPlaylists: SmartPlaylists
    @ObservationIgnored private let errors: Errors
    @ObservationIgnored private weak var library: Library?

    public var hasMore: Bool { continuation != nil }
    public var hasAllSongs: Bool { !(songsPlaylistID ?? "").isEmpty }
    public var hasAllVideos: Bool { !(videosPlaylistID ?? "").isEmpty }
    public var hasMoreReleases: Bool { !(albumsParams ?? "").isEmpty || !(singlesParams ?? "").isEmpty }

    public var songsPlaylistCard: Card? {
        guard let id = songsPlaylistID, !id.isEmpty else { return nil }
        return Card(kind: .playlist, id: id, title: tr("%1: All Songs", title), detail: title, artworkURL: artworkURL)
    }

    public var videosPlaylistCard: Card? {
        guard let id = videosPlaylistID, !id.isEmpty else { return nil }
        return Card(kind: .playlist, id: id, title: tr("%1: All Videos", title), detail: title, artworkURL: artworkURL)
    }

    public var canReorder: Bool {
        guard editable,
              sortOrder == .playlist,
              !sortReversed,
              filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        if case let .playlist(c) = page, c.isLocal { return true }
        return completePlaylistOrder
    }

    /// Filtered (via PC `SongQuery`) and sorted view of `songs`.
    public var displayed: [Track] {
        let query = SongQuery(filterQuery)
        let cache = TextMatch.FoldCache()
        var list = query.isEmpty ? songs : songs.filter { query.matches($0, cache: cache) }
        switch sortOrder {
        case .playlist:
            if sortReversed { list.reverse() }
        case .title:
            list = Self.stableSort(list, reversed: sortReversed) { TextMatch.folded($0.title) }
        case .artist:
            list = Self.stableSort(list, reversed: sortReversed) { TextMatch.folded($0.artist) }
        case .album:
            list = Self.stableSort(list, reversed: sortReversed) { TextMatch.folded($0.album) }
        case .duration:
            list = Self.stableSort(list, reversed: sortReversed) { $0.durationMs }
        }
        return list
    }

    init(page: Page, catalog: any CatalogService, localFiles: LocalFiles,
         smartPlaylists: SmartPlaylists, errors: Errors, library: Library?) {
        self.page = page
        self.card = page.card
        self.catalog = catalog
        self.localFiles = localFiles
        self.smartPlaylists = smartPlaylists
        self.errors = errors
        self.library = library

        switch page {
        case .likedSongs:
            self.title = tr("Liked Songs")
            self.description = ""
            self.artworkURL = nil
        case .savedSongs:
            self.title = tr("Favourite Songs")
            self.description = ""
            self.artworkURL = nil
        case .history:
            self.title = tr("History")
            self.description = ""
            self.artworkURL = nil
        case .localTracks, .localFiles:
            self.title = tr("Local Files")
            self.description = ""
            self.artworkURL = nil
        case let .playlist(c):
            self.title = c.title
            self.description = c.description
            self.artworkURL = c.artworkURL
            self.editable = c.isLocal || (c.isYouTube && c.owned && (library?.signedIn ?? false))
        case let .album(c):
            self.title = c.title
            self.description = c.detail
            self.artworkURL = c.artworkURL
        case let .artist(c):
            self.title = c.title
            self.description = c.detail
            self.artworkURL = c.artworkURL
        case let .artistSongs(c):
            self.title = c.kind == .artist ? tr("%1: All Songs", c.title) : c.title
            self.description = c.detail
            self.artworkURL = c.artworkURL
        case let .artistVideos(c):
            self.title = c.kind == .artist ? tr("%1: All Videos", c.title) : c.title
            self.description = c.detail
            self.artworkURL = c.artworkURL
        case let .podcast(c):
            self.title = c.title
            self.description = c.description
            self.artworkURL = c.artworkURL
            self.saved = library?.signedIn == true ? library?.isPodcastSaved(c.id) : nil
        default:
            self.title = ""
            self.description = ""
            self.artworkURL = nil
        }
    }

    deinit {
        loadTask?.cancel()
        releasesTask?.cancel()
        actionTask?.cancel()
    }

    // MARK: - Loading

    public func load() {
        if loaded || loading { return }
        reload()
    }

    public func reload() {
        loadTask?.cancel()
        loadGeneration += 1
        let gen = loadGeneration
        failed = false
        loadingMore = false
        continuation = nil

        switch page {
        case .localTracks, .localFiles:
            songs = localFiles.songs
            loaded = true
            loading = false
            return
        case let .playlist(c) where c.isLocal:
            refreshLocalPlaylist(id: c.id)
            loaded = true
            loading = false
            return
        case let .playlist(c) where c.isSmart:
            refreshSmartPlaylist(id: c.id)
            loaded = true
            loading = false
            return
        default:
            break
        }

        loading = true
        loadTask = Task { [weak self] in
            await self?.fetchPage(continuation: nil, generation: gen)
        }
    }

    public func loadMore() {
        guard !loading, !loadingMore, let cursor = continuation else { return }
        loadingMore = true
        let gen = loadGeneration
        loadTask = Task { [weak self] in
            await self?.fetchPage(continuation: cursor, generation: gen)
        }
    }

    public func loadAllReleases() {
        guard case let .artist(artistCard) = page, !loadingReleases, hasMoreReleases else { return }
        let paramsList = [albumsParams, singlesParams].compactMap { $0 }.filter { !$0.isEmpty }
        guard !paramsList.isEmpty else { return }
        loadingReleases = true
        releasesTask?.cancel()
        releasesTask = Task { [weak self] in
            guard let self else { return }
            var combined = self.releases
            var seen = Set(combined.map(\.id))
            var succeeded = true
            for params in paramsList {
                do {
                    let more = try await self.catalog.artistReleases(id: artistCard.id, params: params)
                    guard !Task.isCancelled else { return }
                    for release in more where seen.insert(release.id).inserted {
                        combined.append(release)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    succeeded = false
                }
            }
            self.releases = combined
            if succeeded {
                self.albumsParams = nil
                self.singlesParams = nil
            }
            self.loadingReleases = false
        }
    }

    public func waitForLoad() async {
        if let task = loadTask { await task.value }
        if let task = releasesTask { await task.value }
    }

    public func waitForAction() async {
        if let task = actionTask { await task.value }
    }

    // MARK: - Sorting & Editing

    public func toggleSort(_ order: SortOrder) {
        if sortOrder == order {
            sortReversed.toggle()
        } else {
            sortOrder = order
            sortReversed = false
        }
    }

    public func move(from: Int, to: Int) {
        guard canReorder, songs.indices.contains(from), songs.indices.contains(to), from != to else { return }
        guard case let .playlist(c) = page else { return }
        if c.isLocal {
            if localFiles.reorder(in: c.id, from: from, to: to) {
                songs = localFiles.songs(of: c.id)
            }
            return
        }
        guard !busy, c.isYouTube, c.owned, library?.signedIn == true else { return }
        let moved = songs[from]
        guard let itemID = moved.playlistItemID ?? itemIDs[moved.id], !itemID.isEmpty else { return }
        let previous = songs
        var updated = songs
        let element = updated.remove(at: from)
        updated.insert(element, at: to)
        let beforeItemID: String?
        if to + 1 < updated.count {
            let after = updated[to + 1]
            beforeItemID = after.playlistItemID ?? itemIDs[after.id]
        } else {
            beforeItemID = nil
        }
        songs = updated
        busy = true
        actionTask = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.busy = false } }
            do {
                _ = try await self.catalog.performAction(.moveInPlaylist(id: c.id, itemID: itemID, beforeItemID: beforeItemID))
            } catch {
                guard !Task.isCancelled else { return }
                self.songs = previous
                self.errors.show(tr("Could not reorder the playlist."))
            }
        }
    }

    public func remove(_ track: Track) {
        switch page {
        case .history:
            removeFromHistory(track)
        case .likedSongs:
            library?.toggleLiked(track)
        case .savedSongs:
            library?.toggleSaved(track)
        case let .playlist(c):
            if c.isLocal {
                if localFiles.removeSong(track.id, from: c.id) {
                    songs.removeAll { $0.id == track.id }
                    updateCardSongCount(songs.count)
                }
            } else if editable, !busy {
                guard let itemID = track.playlistItemID ?? itemIDs[track.id], !itemID.isEmpty,
                      let videoID = track.videoID else { return }
                let previous = songs
                songs.removeAll { $0.id == track.id && ($0.playlistItemID == nil || $0.playlistItemID == itemID) }
                busy = true
                actionTask = Task { [weak self] in
                    guard let self else { return }
                    defer { if !Task.isCancelled { self.busy = false } }
                    do {
                        _ = try await self.catalog.performAction(.removeFromPlaylist(id: c.id, videoID: videoID, itemID: itemID))
                        guard !Task.isCancelled else { return }
                        self.updateCardSongCount(self.songs.count)
                    } catch {
                        guard !Task.isCancelled else { return }
                        self.songs = previous
                        self.errors.show(tr("Could not remove from the playlist."))
                    }
                }
            }
        default:
            break
        }
    }

    public func toggleSaved() {
        guard !busy, library?.signedIn == true, let current = saved else { return }
        let next = !current
        switch page {
        case let .album(c):
            busy = true
            saved = next
            actionTask = Task { [weak self] in
                guard let self else { return }
                defer { if !Task.isCancelled { self.busy = false } }
                do {
                    _ = try await self.catalog.performAction(.saveAlbum(id: c.id, next))
                    guard !Task.isCancelled else { return }
                    self.library?.applyAlbumSaved(c, saved: next)
                } catch {
                    guard !Task.isCancelled else { return }
                    self.saved = current
                    self.errors.show(tr("Could not update your library."))
                }
            }
        case let .playlist(c) where c.isYouTube && !c.owned:
            busy = true
            saved = next
            actionTask = Task { [weak self] in
                guard let self else { return }
                defer { if !Task.isCancelled { self.busy = false } }
                do {
                    _ = try await self.catalog.performAction(.savePlaylist(id: c.id, next))
                    guard !Task.isCancelled else { return }
                    self.library?.applyPlaylistSaved(c, saved: next)
                } catch {
                    guard !Task.isCancelled else { return }
                    self.saved = current
                    self.errors.show(tr("Could not update your library."))
                }
            }
        case let .podcast(c):
            busy = true
            saved = next
            actionTask = Task { [weak self] in
                guard let self else { return }
                defer { if !Task.isCancelled { self.busy = false } }
                do {
                    _ = try await self.catalog.performAction(.savePodcast(id: c.id, next))
                    guard !Task.isCancelled else { return }
                    self.library?.applyPodcastSaved(self.card ?? c, saved: next)
                } catch {
                    guard !Task.isCancelled else { return }
                    self.saved = current
                    self.errors.show(tr("Could not update your library."))
                }
            }
        default:
            break
        }
    }

    public func toggleSubscribed() {
        guard case let .artist(c) = page, !busy, library?.signedIn == true, let current = subscribed else { return }
        let next = !current
        busy = true
        subscribed = next
        actionTask = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.busy = false } }
            do {
                _ = try await self.catalog.performAction(.subscribe(artistID: c.id, next))
                guard !Task.isCancelled else { return }
                self.library?.applyArtistSubscribed(c, subscribed: next)
            } catch {
                guard !Task.isCancelled else { return }
                self.subscribed = current
                self.errors.show(tr("Could not update your library."))
            }
        }
    }

    // MARK: - Watch History Removal

    public func canRemoveFromHistory(_ track: Track) -> Bool {
        page == .history && (library?.signedIn ?? false) && !(track.historyToken ?? "").isEmpty
    }

    public func removeFromHistory(_ track: Track) {
        guard canRemoveFromHistory(track), !busy, let token = track.historyToken else { return }
        let previous = songs
        songs.removeAll { $0.id == track.id && $0.historyToken == token }
        busy = true
        actionTask = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.busy = false } }
            do {
                _ = try await self.catalog.performAction(.removeFromHistory(token: token))
            } catch {
                guard !Task.isCancelled else { return }
                self.songs = previous
                self.errors.show(tr("Could not remove from history."))
            }
        }
    }

    // MARK: - Sync Hooks from Library

    func syncCard(_ updated: Card) {
        card = updated
        if !updated.title.isEmpty { title = updated.title }
        if !updated.description.isEmpty || updated.isLocal { description = updated.description }
        if updated.artworkURL != nil || updated.isLocal { artworkURL = updated.artworkURL }
        if case .playlist = page {
            editable = updated.isLocal || (updated.isYouTube && updated.owned && (library?.signedIn ?? false))
        }
    }

    func syncFromLocalFiles() {
        switch page {
        case .localTracks, .localFiles:
            songs = localFiles.songs
            loaded = true
        case let .playlist(c) where c.isLocal:
            refreshLocalPlaylist(id: c.id)
        default:
            break
        }
    }

    func syncFromSmartPlaylists() {
        if case let .playlist(c) = page, c.isSmart {
            refreshSmartPlaylist(id: c.id)
        }
    }

    func syncLikedChange(_ track: Track, liked: Bool) {
        guard page == .likedSongs, loaded else { return }
        if liked {
            if !songs.contains(where: { $0.id == track.id }) {
                songs.insert(track, at: 0)
            }
        } else {
            songs.removeAll { $0.id == track.id }
        }
    }

    func syncSavedChange(_ track: Track, saved: Bool) {
        guard page == .savedSongs, loaded else { return }
        if saved {
            if !songs.contains(where: { $0.id == track.id }) {
                songs.insert(track, at: 0)
            }
        } else {
            songs.removeAll { $0.id == track.id }
        }
    }

    func syncPlaylistAdded(_ track: Track) {
        guard case .playlist = page, loaded else { return }
        if !songs.contains(where: { $0.id == track.id }) {
            songs.append(track)
            updateCardSongCount(songs.count)
        }
    }

    func syncPlaylistRemoved(_ trackID: String) {
        guard case .playlist = page, loaded else { return }
        songs.removeAll { $0.id == trackID }
        updateCardSongCount(songs.count)
    }

    func resetForSignOut() {
        guard !isDeviceOnlyPage else { return }
        loadTask?.cancel()
        releasesTask?.cancel()
        actionTask?.cancel()
        loadGeneration += 1
        loaded = false
        loading = false
        loadingMore = false
        loadingReleases = false
        failed = false
        busy = false
        continuation = nil
        saved = nil
        subscribed = nil
        editable = false
        artists = []
        if page == .likedSongs || page == .savedSongs || page == .history || card?.owned == true {
            songs = []
        }
    }

    // MARK: - Private Fetching

    private var isDeviceOnlyPage: Bool {
        switch page {
        case .localTracks, .localFiles: return true
        case let .playlist(c): return c.isLocal || c.isSmart
        default: return false
        }
    }

    private func refreshLocalPlaylist(id: String) {
        if let updated = localFiles.playlist(id) {
            syncCard(updated)
        }
        songs = localFiles.songs(of: id)
        editable = true
        completePlaylistOrder = true
    }

    private func refreshSmartPlaylist(id: String) {
        if let updated = smartPlaylists.playlist(id) {
            syncCard(updated)
        }
        songs = smartPlaylists.songs(id)
        editable = false
    }

    private func fetchPage(continuation cursor: String?, generation: Int) async {
        let more = cursor != nil
        do {
            let route = try await resolveRoute()
            guard !Task.isCancelled, loadGeneration == generation else { return }
            guard let route else {
                loading = false
                loadingMore = false
                loaded = true
                return
            }
            let reply = try await catalog.page(route, continuation: cursor)
            guard !Task.isCancelled, loadGeneration == generation else { return }
            apply(reply, more: more)
            loading = false
            loadingMore = false
            failed = false
            loaded = true
            library?.syncRatings(from: reply.tracks)
            library?.rememberTracks(reply.tracks)
            if page == .savedSongs {
                library?.updateSavedSongs(songs)
            } else if page == .likedSongs {
                library?.updateLikedSongs(songs)
            }
        } catch {
            guard !Task.isCancelled, loadGeneration == generation else { return }
            loading = false
            loadingMore = false
            if !more { failed = true }
            errors.show(tr("Could not load this page."))
        }
    }

    private func resolveRoute() async throws -> CatalogRoute? {
        switch page {
        case .likedSongs: return .liked
        case .savedSongs: return .saved
        case .history: return .history
        case let .album(c): return .album(c.id)
        case let .playlist(c): return .playlist(c.id)
        case let .artist(c): return .artist(c.id)
        case let .podcast(c): return .podcast(c.id)
        case let .artistSongs(c):
            if c.kind == .playlist { return .playlist(c.id) }
            if let cached = library?.cachedArtistSongsPlaylistID(for: c.id) { return .playlist(cached) }
            let artistPage = try await catalog.page(.artist(c.id), continuation: nil)
            if !artistPage.title.isEmpty { title = tr("%1: All Songs", artistPage.title) }
            if let id = artistPage.songsPlaylistID, !id.isEmpty { return .playlist(id) }
            songs = artistPage.topSongs.isEmpty ? artistPage.tracks : artistPage.topSongs
            return nil
        case let .artistVideos(c):
            if c.kind == .playlist { return .playlist(c.id) }
            if let cached = library?.cachedArtistVideosPlaylistID(for: c.id) { return .playlist(cached) }
            let artistPage = try await catalog.page(.artist(c.id), continuation: nil)
            if !artistPage.title.isEmpty { title = tr("%1: All Videos", artistPage.title) }
            if let id = artistPage.videosPlaylistID, !id.isEmpty { return .playlist(id) }
            songs = artistPage.videos
            return nil
        default:
            return nil
        }
    }

    private func apply(_ reply: CollectionPage, more: Bool) {
        let next = reply.continuation
        continuation = (next != nil && next != continuation) ? next : nil

        if !more {
            if !reply.title.isEmpty {
                switch page {
                case .artistSongs, .artistVideos:
                    if title.isEmpty { title = reply.title }
                default:
                    title = reply.title
                }
            }
            if !reply.detail.isEmpty { description = reply.detail }
            if let art = reply.artworkURL, !art.isEmpty { artworkURL = art }
            itemIDs = reply.itemIDs
            completePlaylistOrder = reply.completePlaylistOrder

            if case let .playlist(c) = page {
                editable = c.isLocal || ((reply.owned || c.owned) && (library?.signedIn ?? false))
                if !editable, library?.signedIn == true, let replySaved = reply.saved {
                    saved = replySaved
                } else if editable {
                    saved = nil
                }
                if var updatedCard = card {
                    if !reply.title.isEmpty { updatedCard.title = reply.title }
                    if !reply.detail.isEmpty { updatedCard.description = reply.detail }
                    if let art = reply.artworkURL, !art.isEmpty { updatedCard.artworkURL = art }
                    if let count = reply.songCount { updatedCard.songCount = count }
                    if let privacy = reply.privacy { updatedCard.visibility = privacy }
                    updatedCard.owned = reply.owned || updatedCard.owned
                    card = updatedCard
                }
            } else if case .album = page {
                if library?.signedIn == true { saved = reply.saved }
                facts = Self.formatAlbumFacts(category: reply.albumCategory, year: reply.albumYear)
                if !reply.albumArtists.isEmpty {
                    description = reply.albumArtists
                    if var updatedCard = card, updatedCard.detail.isEmpty {
                        updatedCard.detail = reply.albumArtists
                        card = updatedCard
                    }
                }
                var resolvedArtists = Card.navigableArtists(from: reply.albumArtistItems)
                if resolvedArtists.isEmpty && !reply.albumArtists.isEmpty {
                    let expected = reply.albumArtists
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                    if let match = reply.tracks.first(where: { track in
                        let linked = track.navigableArtists
                        guard !linked.isEmpty else { return false }
                        let joined = linked.map(\.title).filter { !$0.isEmpty }.joined(separator: ", ").lowercased()
                        return joined == expected
                            || track.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == expected
                    }) {
                        resolvedArtists = match.navigableArtists
                    }
                }
                artists = resolvedArtists
            } else if case .artist = page {
                topSongs = reply.topSongs.isEmpty ? reply.tracks : reply.topSongs
                videos = reply.videos
                releases = reply.releases
                subscribers = String(reply.subscribers.prefix(64))
                songsPlaylistID = reply.songsPlaylistID
                videosPlaylistID = reply.videosPlaylistID
                albumsParams = reply.albumsParams
                singlesParams = reply.singlesParams
                if library?.signedIn == true { subscribed = reply.subscribed }
            } else if case let .podcast(c) = page {
                if library?.signedIn == true {
                    saved = reply.saved ?? library?.isPodcastSaved(c.id)
                }
                if var updatedCard = card {
                    if !reply.title.isEmpty { updatedCard.title = reply.title }
                    if !reply.albumArtists.isEmpty { updatedCard.detail = reply.albumArtists }
                    if !reply.detail.isEmpty { updatedCard.description = reply.detail }
                    if let art = reply.artworkURL, !art.isEmpty { updatedCard.artworkURL = art }
                    card = updatedCard
                }
            }
            songs = reply.tracks
        } else {
            for (k, v) in reply.itemIDs { itemIDs[k] = v }
            if page == .history {
                songs.append(contentsOf: reply.tracks)
            } else {
                struct TrackOccurrenceKey: Hashable {
                    var id: String
                    var playlistItemID: String
                }
                var seen = Set(songs.map { TrackOccurrenceKey(id: $0.id, playlistItemID: $0.playlistItemID ?? "") })
                for track in reply.tracks {
                    let key = TrackOccurrenceKey(id: track.id, playlistItemID: track.playlistItemID ?? "")
                    if seen.insert(key).inserted { songs.append(track) }
                }
            }
            if continuation == nil && reply.completePlaylistOrder {
                completePlaylistOrder = true
            }
        }
    }

    private func updateCardSongCount(_ count: Int) {
        if var c = card {
            c.songCount = count
            card = c
        }
    }

    var cachedSongsPlaylistID: String? { songsPlaylistID }
    var cachedVideosPlaylistID: String? { videosPlaylistID }

    private static func formatAlbumFacts(category: String, year: String) -> String {
        var parts: [String] = []
        switch category.lowercased() {
        case "single": parts.append(tr("Single"))
        case "ep": parts.append(tr("EP"))
        case "album": parts.append(tr("Album"))
        default: break
        }
        let cleanYear = year.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanYear.isEmpty && cleanYear.count <= 16 {
            parts.append(cleanYear)
        }
        return parts.joined(separator: "  •  ")
    }

    private static func stableSort<K: Comparable>(_ list: [Track], reversed: Bool, key: (Track) -> K) -> [Track] {
        list.enumerated().sorted { a, b in
            let ka = key(a.element), kb = key(b.element)
            if ka == kb { return a.offset < b.offset }
            return reversed ? ka > kb : ka < kb
        }.map(\.element)
    }
}
