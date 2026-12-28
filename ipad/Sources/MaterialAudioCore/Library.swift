// SPDX-License-Identifier: GPL-3.0-or-later
// Central Library coordinator: home feed, collections, pins, ratings, playlists and radio.
import Foundation
import Observation

@MainActor
@Observable
public final class Library {
    private enum PageKey: Hashable {
        case likedSongs, savedSongs, history, localTracks, localFiles, podcasts
        case playlist(String)
        case album(String)
        case artist(String)
        case artistSongs(String)
        case artistVideos(String)
        case podcast(String)
        case other(Page)

        init(_ page: Page) {
            switch page {
            case .likedSongs: self = .likedSongs
            case .savedSongs: self = .savedSongs
            case .history: self = .history
            case .localTracks: self = .localTracks
            case .localFiles: self = .localFiles
            case .podcasts: self = .podcasts
            case let .playlist(c): self = .playlist(c.id)
            case let .album(c): self = .album(c.id)
            case let .artist(c): self = .artist(c.id)
            case let .artistSongs(c): self = .artistSongs(c.id)
            case let .artistVideos(c): self = .artistVideos(c.id)
            case let .podcast(c): self = .podcast(c.id)
            default: self = .other(page)
            }
        }
    }

    private enum RatingChange { case liked, disliked, saved }

    public private(set) var signedIn = false

    // MARK: Home Feed
    public private(set) var recommendedSongs: [Track] = []
    public private(set) var recommendedPlaylists: [Card] = []
    public private(set) var recommendedAlbums: [Card] = []
    public private(set) var recommendedArtists: [Card] = []
    public private(set) var recentlyPlayed: [Track] = []
    public private(set) var loadingHome = false
    public private(set) var homeFailed = false
    public private(set) var loadingMoreHome = false
    public var homeHasMore: Bool { homeContinuation != nil }

    // MARK: Collections & Playlists
    public private(set) var accountPlaylists: [Card] = []
    public private(set) var playlists: [Card] = []
    public private(set) var pinnedPlaylists: [Card] = []
    public private(set) var loadingPlaylists = false
    public private(set) var libraryAlbums: [Card] = []
    public private(set) var libraryArtists: [Card] = []
    public private(set) var loadingLibraryAlbums = false
    public private(set) var loadingLibraryArtists = false

    // MARK: Podcasts
    public private(set) var podcastShows: [Card] = []
    public private(set) var podcastEpisodes: [Track] = []
    public private(set) var libraryPodcasts: [Card] = []
    public private(set) var loadingPodcasts = false
    public private(set) var loadingMorePodcasts = false
    public var podcastsHasMore: Bool { podcastsContinuation != nil }

    /// Set on successful `save(_ draft:)` so editors/pages can navigate to the created/updated playlist.
    public private(set) var lastSavedPlaylist: Card?
    public private(set) var savedSongTotal = -1

    // MARK: Observable Rating Revision
    private var ratingVersion = 0

    @ObservationIgnored public var onPlayRadio: (([Track], Track) -> Void)?
    /// Another number once another song was chosen.
    @ObservationIgnored var playSerial: () -> Int = { 0 }
    @ObservationIgnored private var radioTask: Task<Void, Never>?

    @ObservationIgnored private let catalog: any CatalogService
    @ObservationIgnored private let localFiles: LocalFiles
    @ObservationIgnored private let smartPlaylists: SmartPlaylists
    @ObservationIgnored private let errors: Errors
    @ObservationIgnored private let pinsURL: URL?

    private var homeContinuation: String?
    @ObservationIgnored private var homeLoaded = false
    private var podcastsContinuation: String?
    @ObservationIgnored private var podcastsLoaded = false
    private var pinnedIDs: [String] = []
    @ObservationIgnored private var collections: [PageKey: CollectionModel] = [:]
    @ObservationIgnored private var knownTracks: [String: Track] = [:]

    @ObservationIgnored private var likedIDs: Set<String> = []
    @ObservationIgnored private var dislikedIDs: Set<String> = []
    @ObservationIgnored private var savedIDs: Set<String> = []
    @ObservationIgnored private var pendingLiked: Set<String> = []
    @ObservationIgnored private var pendingDisliked: Set<String> = []
    @ObservationIgnored private var pendingSaved: Set<String> = []

    @ObservationIgnored private var accountGeneration = 0
    @ObservationIgnored private var homeTask: Task<Void, Never>?
    @ObservationIgnored private var collectionsTask: Task<Void, Never>?
    @ObservationIgnored private var podcastsTask: Task<Void, Never>?
    @ObservationIgnored private var libraryPodcastsTask: Task<Void, Never>?
    @ObservationIgnored private var actionTasks: [Task<Void, Never>] = []

    public init(catalog: any CatalogService, localFiles: LocalFiles, smartPlaylists: SmartPlaylists,
                errors: Errors, directory: URL? = nil) {
        self.catalog = catalog
        self.localFiles = localFiles
        self.smartPlaylists = smartPlaylists
        self.errors = errors
        self.pinsURL = directory?.appendingPathComponent("pinned-playlists.json")
        loadPins()
        rebuildPlaylists()
    }

    deinit {
        homeTask?.cancel()
        collectionsTask?.cancel()
        podcastsTask?.cancel()
        libraryPodcastsTask?.cancel()
        for task in actionTasks { task.cancel() }
    }

    // MARK: - Account State

    /// Signed in twice is another account: nothing of the one before stays.
    public func setSignedIn(_ signedIn: Bool) {
        if signedIn && self.signedIn { setSignedIn(false) }
        guard self.signedIn != signedIn else { return }
        self.signedIn = signedIn
        accountGeneration += 1
        homeTask?.cancel()
        collectionsTask?.cancel()
        podcastsTask?.cancel()
        libraryPodcastsTask?.cancel()
        for task in actionTasks { task.cancel() }
        actionTasks.removeAll()
        pendingLiked.removeAll()
        pendingDisliked.removeAll()
        pendingSaved.removeAll()

        if !signedIn {
            accountPlaylists = []
            libraryAlbums = []
            libraryArtists = []
            libraryPodcasts = []
            likedIDs = []
            dislikedIDs = []
            savedIDs = []
            savedSongTotal = -1
            loadingPlaylists = false
            loadingLibraryAlbums = false
            loadingLibraryArtists = false
            loadingPodcasts = false
            loadingMorePodcasts = false
            podcastsContinuation = nil
            podcastsLoaded = false
            ratingVersion += 1
            applyHomeShelves([], append: false)
            homeLoaded = false
            for model in collections.values { model.resetForSignOut() }
            rebuildPlaylists()
            refreshHome()
        } else {
            refreshHome()
            refreshCollections()
            if podcastsLoaded { refreshPodcasts() }
            for (key, model) in collections {
                switch key {
                case .savedSongs, .likedSongs, .history:
                    model.reload()
                case .playlist, .album, .artist, .artistSongs, .artistVideos, .podcast:
                    model.reload()
                default:
                    break
                }
            }
        }
    }

    /// Notify `Library` whenever `LocalFiles` or `SmartPlaylists` changes (wire via their callbacks).
    public func syncDeviceCollections() {
        rebuildPlaylists()
        for model in collections.values {
            model.syncFromLocalFiles()
            model.syncFromSmartPlaylists()
        }
    }

    // MARK: - Home Feed

    public func loadHomeIfNeeded() {
        if !homeLoaded && !loadingHome { refreshHome() }
    }

    public func refreshHome() {
        homeTask?.cancel()
        loadingHome = true
        loadingMoreHome = false
        homeFailed = false
        homeContinuation = nil
        let gen = accountGeneration
        homeTask = Task { [weak self] in
            await self?.fetchHome(continuation: nil, generation: gen)
        }
    }

    public func loadMoreHome() {
        guard !loadingHome, !loadingMoreHome, let cursor = homeContinuation else { return }
        loadingMoreHome = true
        let gen = accountGeneration
        homeTask = Task { [weak self] in
            await self?.fetchHome(continuation: cursor, generation: gen)
        }
    }

    // MARK: - Podcasts Hub

    public func loadPodcastsIfNeeded() {
        if !podcastsLoaded && !loadingPodcasts { refreshPodcasts() }
    }

    public func refreshPodcasts() {
        podcastsTask?.cancel()
        libraryPodcastsTask?.cancel()
        loadingPodcasts = true
        loadingMorePodcasts = false
        podcastsContinuation = nil
        let gen = accountGeneration
        podcastsTask = Task { [weak self] in
            await self?.fetchPodcasts(continuation: nil, generation: gen)
        }
        if signedIn {
            libraryPodcastsTask = Task { [weak self] in
                await self?.fetchLibraryPodcasts(generation: gen)
            }
        } else {
            libraryPodcasts = []
        }
    }

    public func loadMorePodcasts() {
        guard !loadingPodcasts, !loadingMorePodcasts, let cursor = podcastsContinuation else { return }
        loadingMorePodcasts = true
        let gen = accountGeneration
        podcastsTask = Task { [weak self] in
            await self?.fetchPodcasts(continuation: cursor, generation: gen)
        }
    }

    public func isPodcastSaved(_ id: String) -> Bool {
        libraryPodcasts.contains { $0.id == id }
    }

    // MARK: - Library Collections

    public func refreshCollections() {
        collectionsTask?.cancel()
        rebuildPlaylists()
        guard signedIn else { return }
        loadingPlaylists = true
        loadingLibraryAlbums = true
        loadingLibraryArtists = true
        let gen = accountGeneration
        collectionsTask = Task { [weak self] in
            await self?.fetchAccountCollections(generation: gen)
        }
    }

    // MARK: - Pinned Playlists

    public func isPinned(_ id: String) -> Bool {
        pinnedIDs.contains(id)
    }

    public func togglePinned(_ card: Card) {
        if let idx = pinnedIDs.firstIndex(of: card.id) {
            pinnedIDs.remove(at: idx)
        } else {
            pinnedIDs.append(card.id)
        }
        savePins()
        rebuildPinned()
    }

    // MARK: - Per-Page CollectionModel Cache

    public func collection(_ page: Page) -> CollectionModel {
        let key = PageKey(page)
        if let existing = collections[key] {
            if let card = page.card, !card.title.isEmpty {
                existing.syncCard(card)
            }
            return existing
        }
        let model = CollectionModel(page: page, catalog: catalog, localFiles: localFiles,
                                    smartPlaylists: smartPlaylists, errors: errors, library: self)
        collections[key] = model
        return model
    }

    // MARK: - Ratings & Library Song Saves

    public func isLiked(_ track: Track) -> Bool {
        _ = ratingVersion
        return likedIDs.contains(track.id)
    }

    public func isDisliked(_ track: Track) -> Bool {
        _ = ratingVersion
        return dislikedIDs.contains(track.id)
    }

    public func isSaved(_ track: Track) -> Bool {
        _ = ratingVersion
        return savedIDs.contains(track.id)
    }

    public func toggleLiked(_ track: Track) {
        guard track.isYouTubeMusic, let videoID = track.videoID else { return }
        guard signedIn else {
            errors.show(tr("Sign in to YouTube Music to rate songs."))
            return
        }
        guard !pendingLiked.contains(track.id) else { return }
        pendingLiked.insert(track.id)
        let target = !likedIDs.contains(track.id)
        runRatingToggle(track: track, videoID: videoID, kind: .liked, target: target)
    }

    public func toggleDisliked(_ track: Track) {
        guard track.isYouTubeMusic, let videoID = track.videoID else { return }
        guard signedIn else {
            errors.show(tr("Sign in to YouTube Music to rate songs."))
            return
        }
        guard !pendingDisliked.contains(track.id) else { return }
        pendingDisliked.insert(track.id)
        let target = !dislikedIDs.contains(track.id)
        runRatingToggle(track: track, videoID: videoID, kind: .disliked, target: target)
    }

    public func toggleSaved(_ track: Track) {
        guard track.isYouTubeMusic, let videoID = track.videoID else { return }
        guard signedIn else {
            errors.show(tr("Sign in to YouTube Music to save songs."))
            return
        }
        guard !track.albumID.isEmpty else {
            errors.show(tr("This song has no album information for saving."))
            return
        }
        guard !pendingSaved.contains(track.id) else { return }
        pendingSaved.insert(track.id)
        let target = !savedIDs.contains(track.id)
        runRatingToggle(track: track, videoID: videoID, kind: .saved, target: target)
    }

    // MARK: - Radio

    public func startRadio(_ track: Track) {
        guard track.isYouTubeMusic else { return }
        let gen = accountGeneration
        let serial = playSerial()
        radioTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let page = try await self.catalog.radioPage(after: track, continuation: nil)
                guard !Task.isCancelled, self.accountGeneration == gen, self.playSerial() == serial else { return }
                let tracks = page.tracks.isEmpty ? [track] : page.tracks
                self.rememberTracks(tracks)
                self.onPlayRadio?(tracks, track)
            } catch {
                guard !Task.isCancelled, self.accountGeneration == gen else { return }
                self.errors.show(tr("Could not start radio."))
            }
        }
        radioTask = task
        trackAction(task)
    }

    // MARK: - Playlist Editing & CRUD

    public func canEdit(_ card: Card) -> Bool {
        guard card.kind == .playlist else { return false }
        if card.isLocal { return true }
        return card.isYouTube && card.owned && signedIn
    }

    public var editablePlaylists: [Card] {
        playlists.filter { canEdit($0) }
    }

    public func editablePlaylists(for track: Track) -> [Card] {
        editablePlaylists.filter { card in
            card.isLocal || track.isYouTubeMusic
        }
    }

    public func add(_ track: Track, to card: Card) {
        guard canEdit(card) else { return }
        rememberTracks([track])
        if card.isLocal {
            if localFiles.addSongs([track], to: card.id) {
                rebuildPlaylists()
                collections[.playlist(card.id)]?.syncFromLocalFiles()
            }
            return
        }
        guard let videoID = track.videoID else {
            errors.show(tr("Only YouTube Music songs can be added to YouTube Music playlists."))
            return
        }
        let gen = accountGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.catalog.performAction(.addToPlaylist(id: card.id, videoID: videoID))
                guard !Task.isCancelled, self.accountGeneration == gen else { return }
                self.collections[.playlist(card.id)]?.syncPlaylistAdded(track)
                if let idx = self.accountPlaylists.firstIndex(where: { $0.id == card.id }),
                   self.accountPlaylists[idx].songCount >= 0 {
                    self.accountPlaylists[idx].songCount += 1
                    self.rebuildPlaylists()
                }
            } catch {
                guard !Task.isCancelled, self.accountGeneration == gen else { return }
                self.errors.show(tr("Could not add to the playlist."))
            }
        }
        trackAction(task)
    }

    public func remove(_ track: Track, from card: Card) {
        guard canEdit(card) else { return }
        if card.isLocal {
            if localFiles.removeSong(track.id, from: card.id) {
                rebuildPlaylists()
                collections[.playlist(card.id)]?.syncFromLocalFiles()
            }
            return
        }
        if let model = collections[.playlist(card.id)] {
            model.remove(track)
            return
        }
        guard let videoID = track.videoID, let itemID = track.playlistItemID, !itemID.isEmpty else { return }
        let gen = accountGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.catalog.performAction(.removeFromPlaylist(id: card.id, videoID: videoID, itemID: itemID))
                guard !Task.isCancelled, self.accountGeneration == gen else { return }
                self.collections[.playlist(card.id)]?.syncPlaylistRemoved(track.id)
            } catch {
                guard !Task.isCancelled, self.accountGeneration == gen else { return }
                self.errors.show(tr("Could not remove from the playlist."))
            }
        }
        trackAction(task)
    }

    /// Creates or updates a local or YouTube Music playlist.
    /// Returns an error message on failure, or `nil` on success (updating `lastSavedPlaylist`).
    public func save(_ draft: PlaylistDraft) async -> String? {
        let name = draft.name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !name.isEmpty else { return tr("Enter a playlist name.") }
        let isLocal = draft.local || (draft.id?.hasPrefix("local:") ?? false)

        if isLocal {
            let savedCard: Card?
            if let id = draft.id, !id.isEmpty {
                savedCard = localFiles.updatePlaylist(
                    id: id, name: name, description: draft.description,
                    coverJPEG: draft.coverJPEG, removesCover: draft.removesCover
                )
            } else {
                savedCard = localFiles.createPlaylist(
                    name: name, description: draft.description,
                    coverJPEG: draft.coverJPEG, first: draft.first
                )
            }
            guard let savedCard else { return tr("Could not save the playlist.") }
            lastSavedPlaylist = savedCard
            rebuildPlaylists()
            collections[.playlist(savedCard.id)]?.syncFromLocalFiles()
            return nil
        }

        guard signedIn else {
            return tr("Sign in to YouTube Music to edit playlists.")
        }
        let gen = accountGeneration
        do {
            if let id = draft.id, !id.isEmpty {
                _ = try await catalog.performAction(
                    .updatePlaylist(id: id, title: name, description: draft.description, visibility: draft.visibility)
                )
                guard accountGeneration == gen else { return nil }
                let existing = accountPlaylists.first { $0.id == id }
                let updated = Card(
                    kind: .playlist, id: id, title: name, detail: existing?.detail ?? "",
                    artworkURL: existing?.artworkURL, owned: true, description: draft.description,
                    songCount: existing?.songCount ?? -1, visibility: draft.visibility ?? existing?.visibility
                )
                if let idx = accountPlaylists.firstIndex(where: { $0.id == id }) {
                    accountPlaylists[idx] = updated
                }
                lastSavedPlaylist = updated
                rebuildPlaylists()
                collections[.playlist(id)]?.syncCard(updated)
                return nil
            } else {
                let visibility = draft.visibility ?? .private
                let outcome = try await catalog.performAction(
                    .createYouTubePlaylist(title: name, description: draft.description, visibility: visibility)
                )
                guard let newID = outcome.playlistID, !newID.isEmpty else {
                    return tr("Could not confirm playlist creation. Check your library before trying again.")
                }
                guard accountGeneration == gen else { return nil }
                var songCount = 0
                var artworkURL: String?
                if let first = draft.first, let videoID = first.videoID {
                    do {
                        _ = try await catalog.performAction(.addToPlaylist(id: newID, videoID: videoID))
                        songCount = 1
                        artworkURL = first.artworkURL
                        rememberTracks([first])
                    } catch {
                        // The playlist is there all the same.
                        errors.show(tr("Could not add to the playlist."))
                    }
                    guard accountGeneration == gen else { return nil }
                }
                let created = Card(
                    kind: .playlist, id: newID, title: name, detail: "",
                    artworkURL: artworkURL, owned: true, description: draft.description,
                    songCount: songCount, visibility: visibility
                )
                accountPlaylists.insert(created, at: 0)
                lastSavedPlaylist = created
                rebuildPlaylists()
                return nil
            }
        } catch {
            return tr("Could not save the playlist.")
        }
    }

    public func delete(_ card: Card) async {
        guard card.kind == .playlist else { return }
        if card.isLocal {
            if localFiles.deletePlaylist(card.id) {
                removePlaylistReferences(card.id)
            }
            return
        }
        if card.isSmart {
            if smartPlaylists.remove(card.id) {
                removePlaylistReferences(card.id)
            }
            return
        }
        guard card.owned, signedIn else { return }
        do {
            _ = try await catalog.performAction(.deletePlaylist(id: card.id))
            accountPlaylists.removeAll { $0.id == card.id }
            removePlaylistReferences(card.id)
        } catch {
            errors.show(tr("Could not delete the playlist."))
        }
    }

    // MARK: - M3U / M3U8 Import & Export

    /// Imports an `.m3u` / `.m3u8` file into a new playlist, matching local paths
    /// strictly against already-indexed `LocalFiles` tracks without touching files
    /// outside configured library roots.
    public func importM3uPlaylist(from url: URL, localOnly: Bool = false) async -> M3uImportOutcome {
        let doc = M3uPlaylist.parseFile(at: url)
        if let error = doc.error {
            return M3uImportOutcome(error: error)
        }
        guard !doc.entries.isEmpty else {
            return M3uImportOutcome(error: tr("The playlist file is empty."))
        }

        let baseDir = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let matched = M3uPlaylist.match(
            entries: doc.entries,
            indexedLocalTracks: localFiles.allSongs,
            localURL: { localFiles.url(of: $0) },
            baseDirectory: baseDir
        )

        let playlistName = doc.playlistName.isEmpty ? tr("Imported Playlist") : doc.playlistName
        let total = doc.entries.count

        // Signed-in YouTube-only playlist import (when not scoped to Local Files).
        if !localOnly && signedIn && matched.localTracks.isEmpty && !matched.youtubeEntries.isEmpty {
            let gen = accountGeneration
            do {
                let createdOutcome = try await catalog.performAction(
                    .createYouTubePlaylist(title: playlistName, description: "", visibility: .private)
                )
                guard accountGeneration == gen else {
                    return M3uImportOutcome(playlistName: playlistName, error: tr("Could not import the playlist."))
                }
                guard let newID = createdOutcome.playlistID, !newID.isEmpty else {
                    return M3uImportOutcome(unmatchedCount: total, totalCount: total,
                                            playlistName: playlistName, error: tr("Could not create the playlist."))
                }
                var added = 0
                var firstArtwork: String?
                for entry in matched.youtubeEntries {
                    do {
                        _ = try await catalog.performAction(.addToPlaylist(id: newID, videoID: entry.target))
                        guard accountGeneration == gen else {
                            return M3uImportOutcome(playlistName: playlistName, error: tr("Could not import the playlist."))
                        }
                        added += 1
                        if firstArtwork == nil, let known = track(entry.target) {
                            firstArtwork = known.artworkURL
                        }
                    } catch {
                        // Counted as unmatched below.
                    }
                }
                let card = Card(
                    kind: .playlist, id: newID, title: playlistName, detail: "",
                    artworkURL: firstArtwork, owned: true, description: "",
                    songCount: added, visibility: .private
                )
                accountPlaylists.removeAll { $0.id == newID }
                accountPlaylists.insert(card, at: 0)
                lastSavedPlaylist = card
                rebuildPlaylists()
                let unmatched = max(0, total - added)
                return M3uImportOutcome(
                    playlist: card, importedCount: added, unmatchedCount: unmatched,
                    totalCount: total, playlistName: card.title
                )
            } catch {
                return M3uImportOutcome(unmatchedCount: total, totalCount: total,
                                        playlistName: playlistName, error: tr("Could not create the playlist."))
            }
        }

        // Local playlist import (local tracks only when `localOnly`, or local + YouTube in order otherwise).
        var tracksToSave: [Track] = []
        var seenIDs = Set<String>()
        var unimportedEntries = matched.unmatchedCount
        for item in matched.orderedMatches {
            switch item {
            case let .local(t):
                if seenIDs.insert(t.id).inserted {
                    tracksToSave.append(t)
                }
            case let .youtube(entry):
                if localOnly {
                    unimportedEntries += 1
                } else {
                    let resolved = track(entry.target) ?? Track(
                        id: entry.target,
                        title: entry.title.isEmpty ? entry.target : entry.title,
                        artist: entry.artist,
                        durationMs: entry.durationMs,
                        source: .youtube(entry.target)
                    )
                    if seenIDs.insert(resolved.id).inserted {
                        tracksToSave.append(resolved)
                    }
                }
            case .spotify:
                unimportedEntries += 1
            }
        }

        guard let first = tracksToSave.first else {
            return M3uImportOutcome(
                unmatchedCount: total, totalCount: total, playlistName: playlistName,
                error: tr("No matching tracks were found in this playlist.")
            )
        }

        guard let created = localFiles.createPlaylist(name: playlistName, description: "", coverJPEG: nil, first: first) else {
            return M3uImportOutcome(
                unmatchedCount: total, totalCount: total, playlistName: playlistName,
                error: tr("Could not create the playlist.")
            )
        }
        if tracksToSave.count > 1 {
            _ = localFiles.addSongs(Array(tracksToSave.dropFirst()), to: created.id)
        }
        let finalCard = localFiles.playlist(created.id) ?? created
        lastSavedPlaylist = finalCard
        rebuildPlaylists()
        collections[.playlist(finalCard.id)]?.syncFromLocalFiles()

        let imported = localFiles.songs(of: finalCard.id).count
        return M3uImportOutcome(
            playlist: finalCard, importedCount: imported, unmatchedCount: unimportedEntries,
            totalCount: total, playlistName: finalCard.title
        )
    }

    /// Exports a playlist as UTF-8 `.m3u8` and returns the written file URL, or `nil` on failure.
    public func exportM3u8(for card: Card, songs providedSongs: [Track]? = nil, directory: URL? = nil) -> URL? {
        guard card.kind == .playlist, !card.id.isEmpty else { return nil }
        let resolvedSongs: [Track]
        if let providedSongs, !providedSongs.isEmpty {
            resolvedSongs = providedSongs
        } else if card.isLocal {
            resolvedSongs = localFiles.songs(of: card.id)
        } else if card.isSmart {
            resolvedSongs = smartPlaylists.songs(card.id)
        } else {
            resolvedSongs = collections[.playlist(card.id)]?.songs ?? []
        }
        guard !resolvedSongs.isEmpty else { return nil }

        let dir = directory ?? FileManager.default.temporaryDirectory
        let destination = dir.appendingPathComponent(M3uPlaylist.suggestedFilename(for: card.title))
        let result = M3uPlaylist.writeM3u8(
            to: destination,
            playlistName: card.title,
            tracks: resolvedSongs,
            localURL: { localFiles.url(of: $0) }
        )
        return result.ok ? destination : nil
    }

    // MARK: - Lookup & Share Links

    public func track(_ id: String) -> Track? {
        if let local = localFiles.allSongs.first(where: { $0.id == id }) { return local }
        if let remembered = knownTracks[id] { return remembered }
        if let rec = recommendedSongs.first(where: { $0.id == id }) { return rec }
        if let recent = recentlyPlayed.first(where: { $0.id == id }) { return recent }
        if let ep = podcastEpisodes.first(where: { $0.id == id }) { return ep }
        for model in collections.values {
            if let found = model.songs.first(where: { $0.id == id }) { return found }
        }
        return nil
    }

    public func shareLink(for card: Card) -> URL? {
        YouTubeMusicLink.shareURL(for: card)
    }

    public func shareLink(for track: Track) -> URL? {
        YouTubeMusicLink.shareURL(for: track)
    }

    public func url(of track: Track) -> URL? {
        localFiles.url(of: track)
    }

    public func recordAccountHistory(for track: Track) {
        guard signedIn, let videoID = track.videoID else { return }
        let task = Task { [catalog] in
            _ = try? await catalog.performAction(.recordHistory(videoID: videoID))
        }
        trackAction(task)
    }

    /// Filter a card list (albums, artists, playlists) with `SongQuery` semantics.
    public func filteredCards(_ cards: [Card], query: String) -> [Card] {
        let parsed = SongQuery(query)
        guard !parsed.isEmpty else { return cards }
        let cache = TextMatch.FoldCache()
        return cards.filter { parsed.matchesAny([$0.title, $0.detail, $0.description], cache: cache) }
    }

    // MARK: - Test Waiters

    public func waitForHome() async {
        if let task = homeTask { await task.value }
    }

    public func waitForCollections() async {
        if let task = collectionsTask { await task.value }
    }

    public func waitForPodcasts() async {
        if let task = podcastsTask { await task.value }
        if let task = libraryPodcastsTask { await task.value }
    }

    public func waitForActions() async {
        let current = actionTasks
        for task in current { await task.value }
    }

    // MARK: - Internal Coordination with CollectionModel

    func rememberTracks(_ tracks: [Track]) {
        for track in tracks { knownTracks[track.id] = track }
    }

    func syncRatings(from tracks: [Track]) {
        var changed = false
        for track in tracks where track.isYouTubeMusic {
            if let liked = track.liked {
                if liked { changed = likedIDs.insert(track.id).inserted || changed }
                else { changed = (likedIDs.remove(track.id) != nil) || changed }
            }
            if let disliked = track.disliked {
                if disliked { changed = dislikedIDs.insert(track.id).inserted || changed }
                else { changed = (dislikedIDs.remove(track.id) != nil) || changed }
            }
            if let saved = track.saved {
                if saved { changed = savedIDs.insert(track.id).inserted || changed }
                else { changed = (savedIDs.remove(track.id) != nil) || changed }
            }
        }
        if changed { ratingVersion += 1 }
    }

    func updateSavedSongs(_ tracks: [Track]) {
        savedIDs = Set(tracks.map(\.id))
        savedSongTotal = tracks.count
        ratingVersion += 1
    }

    func updateLikedSongs(_ tracks: [Track]) {
        likedIDs = Set(tracks.map(\.id))
        ratingVersion += 1
    }

    func applyAlbumSaved(_ card: Card, saved: Bool) {
        if saved {
            if !libraryAlbums.contains(where: { $0.id == card.id }) {
                libraryAlbums.insert(card, at: 0)
            }
        } else {
            libraryAlbums.removeAll { $0.id == card.id }
        }
    }

    func applyPlaylistSaved(_ card: Card, saved: Bool) {
        if saved {
            if !accountPlaylists.contains(where: { $0.id == card.id }) {
                accountPlaylists.insert(card, at: 0)
                rebuildPlaylists()
            }
        } else {
            accountPlaylists.removeAll { $0.id == card.id }
            rebuildPlaylists()
        }
    }

    func applyArtistSubscribed(_ card: Card, subscribed: Bool) {
        if subscribed {
            if !libraryArtists.contains(where: { $0.id == card.id }) {
                libraryArtists.insert(card, at: 0)
            }
        } else {
            libraryArtists.removeAll { $0.id == card.id }
        }
    }

    func applyPodcastSaved(_ card: Card, saved: Bool) {
        if saved {
            if !libraryPodcasts.contains(where: { $0.id == card.id }) {
                libraryPodcasts.insert(card, at: 0)
            }
        } else {
            libraryPodcasts.removeAll { $0.id == card.id }
        }
    }

    func cachedArtistSongsPlaylistID(for artistID: String) -> String? {
        collections[.artist(artistID)]?.cachedSongsPlaylistID
    }

    func cachedArtistVideosPlaylistID(for artistID: String) -> String? {
        collections[.artist(artistID)]?.cachedVideosPlaylistID
    }

    // MARK: - Private Fetching & State Updates

    private func fetchHome(continuation cursor: String?, generation: Int) async {
        let more = cursor != nil
        do {
            let page = try await catalog.home(continuation: cursor)
            guard !Task.isCancelled, accountGeneration == generation else { return }
            let next = page.continuation
            homeContinuation = (next != nil && next != cursor) ? next : nil
            applyHomeShelves(page.shelves, append: more)
            loadingHome = false
            loadingMoreHome = false
            homeFailed = false
            homeLoaded = true
        } catch {
            guard !Task.isCancelled, accountGeneration == generation else { return }
            loadingHome = false
            loadingMoreHome = false
            if !more { homeFailed = true }
            errors.show(tr("Could not load Home."))
        }
    }

    private func applyHomeShelves(_ shelves: [CatalogShelf], append: Bool) {
        var newSongs: [Track] = append ? recommendedSongs : []
        var newRecent: [Track] = append ? recentlyPlayed : []
        var newPlaylists: [Card] = append ? recommendedPlaylists : []
        var newAlbums: [Card] = append ? recommendedAlbums : []
        var newArtists: [Card] = append ? recommendedArtists : []

        var seenSongs = Set(newSongs.map(\.id))
        var seenRecent = Set(newRecent.map(\.id))
        var seenPlaylists = Set(newPlaylists.map(\.id))
        var seenAlbums = Set(newAlbums.map(\.id))
        var seenArtists = Set(newArtists.map(\.id))

        for shelf in shelves {
            let isListenAgain = Self.isRecentShelf(shelf.title)
            for item in shelf.items {
                switch item {
                case let .track(track):
                    knownTracks[track.id] = track
                    if isListenAgain {
                        if seenRecent.insert(track.id).inserted { newRecent.append(track) }
                    } else {
                        if seenSongs.insert(track.id).inserted { newSongs.append(track) }
                    }
                case let .card(card):
                    switch card.kind {
                    case .playlist:
                        if seenPlaylists.insert(card.id).inserted { newPlaylists.append(card) }
                    case .album:
                        if seenAlbums.insert(card.id).inserted { newAlbums.append(card) }
                    case .artist:
                        if seenArtists.insert(card.id).inserted { newArtists.append(card) }
                    case .podcast:
                        break
                    }
                }
            }
        }

        recommendedSongs = newSongs
        recentlyPlayed = newRecent
        recommendedPlaylists = newPlaylists
        recommendedAlbums = newAlbums
        recommendedArtists = newArtists
        syncRatings(from: newSongs + newRecent)
    }

    private static func isRecentShelf(_ title: String) -> Bool {
        let lower = title.lowercased()
        return lower.contains("listen again")
            || lower.contains("recently played")
            || lower.contains("replay")
            || title.contains("もう一度聴く")
            || title.contains("最近再生")
    }

    private func fetchAccountCollections(generation: Int) async {
        async let playlistsResult: Result<[Card], Error> = {
            do { return .success(try await self.loadAllLibrary(.playlists)) } catch { return .failure(error) }
        }()
        async let albumsResult: Result<[Card], Error> = {
            do { return .success(try await self.loadAllLibrary(.albums)) } catch { return .failure(error) }
        }()
        async let artistsResult: Result<[Card], Error> = {
            do { return .success(try await self.loadAllLibrary(.artists)) } catch { return .failure(error) }
        }()
        async let podcastsResult: [Card]? = try? await self.loadAllLibraryPodcasts()

        let (pRes, alRes, arRes, podRes) = await (playlistsResult, albumsResult, artistsResult, podcastsResult)
        guard !Task.isCancelled, accountGeneration == generation else { return }

        if let loadedPodcasts = podRes, !loadedPodcasts.isEmpty {
            libraryPodcasts = loadedPodcasts
        }

        if case let .success(loadedPlaylists) = pRes {
            accountPlaylists = loadedPlaylists
            rebuildPlaylists()
            let missingCountIDs = loadedPlaylists.filter { $0.songCount < 0 }.map(\.id)
            if !missingCountIDs.isEmpty,
               let counts = try? await catalog.playlistCounts(ids: missingCountIDs),
               !Task.isCancelled, accountGeneration == generation {
                for i in accountPlaylists.indices {
                    if let count = counts[accountPlaylists[i].id] {
                        accountPlaylists[i].songCount = count
                    }
                }
                rebuildPlaylists()
            }
        }
        loadingPlaylists = false

        if case let .success(loadedAlbums) = alRes { libraryAlbums = loadedAlbums }
        loadingLibraryAlbums = false

        if case let .success(loadedArtists) = arRes { libraryArtists = loadedArtists }
        loadingLibraryArtists = false
        for case .failure in [pRes, alRes, arRes] {
            errors.show(tr("Could not load this page."))
            break
        }
    }

    private func loadAllLibrary(_ kind: LibraryKind) async throws -> [Card] {
        var collected: [Card] = []
        var seen = Set<String>()
        var cursor: String?
        for _ in 0..<25 {
            let page = try await catalog.library(kind, continuation: cursor)
            for card in page.cards where seen.insert(card.id).inserted {
                collected.append(card)
            }
            guard let next = page.continuation, next != cursor else { break }
            cursor = next
        }
        return collected
    }

    private func loadAllLibraryPodcasts() async throws -> [Card] {
        var collected: [Card] = []
        var seen = Set<String>()
        var cursor: String?
        for _ in 0..<25 {
            let page = try await catalog.libraryPodcasts(continuation: cursor)
            for card in page.cards where seen.insert(card.id).inserted {
                collected.append(card)
            }
            guard let next = page.continuation, next != cursor else { break }
            cursor = next
        }
        return collected
    }

    private func fetchPodcasts(continuation cursor: String?, generation: Int) async {
        let more = cursor != nil
        do {
            let page = try await catalog.podcasts(continuation: cursor)
            guard !Task.isCancelled, accountGeneration == generation else { return }
            let next = page.continuation
            podcastsContinuation = (next != nil && next != cursor) ? next : nil
            if more {
                var seenShows = Set(podcastShows.map(\.id))
                var shows = podcastShows
                for show in page.shows where seenShows.insert(show.id).inserted {
                    shows.append(show)
                }
                podcastShows = shows

                var seenEps = Set(podcastEpisodes.map(\.id))
                var eps = podcastEpisodes
                for ep in page.episodes where seenEps.insert(ep.id).inserted {
                    eps.append(ep)
                }
                podcastEpisodes = eps
            } else {
                podcastShows = page.shows
                podcastEpisodes = page.episodes
            }
            rememberTracks(page.episodes)
            syncRatings(from: page.episodes)
            loadingPodcasts = false
            loadingMorePodcasts = false
            podcastsLoaded = true
        } catch {
            guard !Task.isCancelled, accountGeneration == generation else { return }
            loadingPodcasts = false
            loadingMorePodcasts = false
            if !more { errors.show(tr("Could not load podcasts.")) }
        }
    }

    private func fetchLibraryPodcasts(generation: Int) async {
        guard let loaded = try? await loadAllLibraryPodcasts(),
              !Task.isCancelled, accountGeneration == generation else { return }
        libraryPodcasts = loaded
    }

    private func runRatingToggle(track: Track, videoID: String, kind: RatingChange, target: Bool) {
        let gen = accountGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                switch kind {
                case .liked: self.pendingLiked.remove(track.id)
                case .disliked: self.pendingDisliked.remove(track.id)
                case .saved: self.pendingSaved.remove(track.id)
                }
            }
            let action: CatalogAction
            switch kind {
            case .liked: action = .like(videoID: videoID, target)
            case .disliked: action = .dislike(videoID: videoID, target)
            case .saved: action = .saveSong(videoID: videoID, albumID: track.albumID, target)
            }
            do {
                let outcome = try await self.catalog.performAction(action)
                guard !Task.isCancelled, self.accountGeneration == gen else { return }
                let confirmed = outcome.confirmed ?? target
                switch kind {
                case .liked:
                    if confirmed {
                        self.likedIDs.insert(track.id)
                        self.dislikedIDs.remove(track.id)
                    } else {
                        self.likedIDs.remove(track.id)
                    }
                    self.collections[.likedSongs]?.syncLikedChange(track, liked: confirmed)
                case .disliked:
                    if confirmed {
                        self.dislikedIDs.insert(track.id)
                        self.likedIDs.remove(track.id)
                        self.collections[.likedSongs]?.syncLikedChange(track, liked: false)
                    } else {
                        self.dislikedIDs.remove(track.id)
                    }
                case .saved:
                    if confirmed {
                        if self.savedIDs.insert(track.id).inserted {
                            self.savedSongTotal = self.savedSongTotal < 0 ? self.savedIDs.count : self.savedSongTotal + 1
                        }
                    } else {
                        if self.savedIDs.remove(track.id) != nil, self.savedSongTotal > 0 {
                            self.savedSongTotal -= 1
                        }
                    }
                    self.collections[.savedSongs]?.syncSavedChange(track, saved: confirmed)
                }
                self.ratingVersion += 1
            } catch {
                guard !Task.isCancelled, self.accountGeneration == gen else { return }
                switch kind {
                case .liked: self.errors.show(tr("Could not update liked status."))
                case .disliked: self.errors.show(tr("Could not update song rating."))
                case .saved: self.errors.show(tr("Could not update saved songs."))
                }
            }
        }
        trackAction(task)
    }

    private func rebuildPlaylists() {
        var combined: [Card] = []
        var seen = Set<String>()
        for card in accountPlaylists + localFiles.playlists + smartPlaylists.playlists {
            if seen.insert(card.id).inserted { combined.append(card) }
        }
        playlists = combined
        rebuildPinned()
    }

    private func rebuildPinned() {
        let byID = Dictionary(uniqueKeysWithValues: playlists.map { ($0.id, $0) })
        pinnedPlaylists = pinnedIDs.compactMap { byID[$0] }
    }

    private func removePlaylistReferences(_ id: String) {
        collections.removeValue(forKey: .playlist(id))
        if pinnedIDs.contains(id) {
            pinnedIDs.removeAll { $0 == id }
            savePins()
        }
        rebuildPlaylists()
    }

    private func trackAction(_ task: Task<Void, Never>) {
        actionTasks.removeAll { $0.isCancelled }
        actionTasks.append(task)
    }

    private func loadPins() {
        guard let pinsURL, let loaded = loadJSON([String].self, from: pinsURL) else { return }
        pinnedIDs = loaded
    }

    private func savePins() {
        guard let pinsURL else { return }
        try? saveJSON(pinnedIDs, to: pinsURL)
    }
}
