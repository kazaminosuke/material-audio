// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MaterialAudioCore

@MainActor
final class LibraryCoreTests: XCTestCase {
    private func makeRig() -> (Library, FakeCatalog, LocalFiles, SmartPlaylists, Errors, URL) {
        let dir = libraryTempDirectory()
        let catalog = FakeCatalog()
        let errors = Errors()
        let localFiles = LocalFiles(directory: dir, errors: errors)
        let history = PlayHistory(fileURL: nil)
        let smart = SmartPlaylists(history: history, localFiles: localFiles, directory: dir)
        let library = Library(catalog: catalog, localFiles: localFiles, smartPlaylists: smart,
                              errors: errors, directory: dir)
        localFiles.onPlaylistsChanged = { [weak library] in library?.syncDeviceCollections() }
        smart.onChange = { [weak library] in library?.syncDeviceCollections() }
        return (library, catalog, localFiles, smart, errors, dir)
    }

    func testHomeFeedRoutesListenAgainAndPaginates() async {
        let (library, catalog, _, _, _, _) = makeRig()
        let tracks = catalog.allTracks
        let albumCard = Card(kind: .album, id: "MPRE1", title: "Album One")
        let artistCard = Card(kind: .artist, id: "UC1", title: "Artist One")
        let playlistCard = Card(kind: .playlist, id: "PL1", title: "Playlist One")
        catalog.setHomePage(HomePage(shelves: [
            CatalogShelf(id: "s1", title: "Listen Again", items: [.track(tracks[0])]),
            CatalogShelf(id: "s2", title: "Quick Picks", items: [.track(tracks[1]), .card(albumCard), .card(artistCard), .card(playlistCard)]),
        ], continuation: "p2"))
        catalog.setHomePage(HomePage(shelves: [
            CatalogShelf(id: "s3", title: "More Picks", items: [.track(tracks[2])]),
        ], continuation: nil), forContinuation: "p2")

        library.loadHomeIfNeeded()
        await library.waitForHome()
        XCTAssertEqual(library.recentlyPlayed.map(\.id), [tracks[0].id])
        XCTAssertEqual(library.recommendedSongs.map(\.id), [tracks[1].id])
        XCTAssertEqual(library.recommendedAlbums, [albumCard])
        XCTAssertEqual(library.recommendedArtists, [artistCard])
        XCTAssertEqual(library.recommendedPlaylists, [playlistCard])
        XCTAssertTrue(library.homeHasMore)

        library.loadMoreHome()
        await library.waitForHome()
        XCTAssertEqual(library.recommendedSongs.map(\.id), [tracks[1].id, tracks[2].id])
        XCTAssertFalse(library.homeHasMore)
    }

    func testSwitchingTheAccountLeavesNothingOfTheOneBefore() async {
        let (library, catalog, _, _, _, _) = makeRig()
        let song = catalog.allTracks[0]
        let first = Card(kind: .playlist, id: "PLfirst", title: "First", owned: true)
        catalog.libraryPlaylists = [first]
        catalog.setPage(CollectionPage(title: "Liked", tracks: [song]), for: .liked)
        library.setSignedIn(true)
        let liked = library.collection(.likedSongs)
        liked.load()
        await library.waitForCollections()
        await liked.waitForLoad()
        XCTAssertTrue(library.isLiked(song))
        XCTAssertEqual(library.accountPlaylists.map(\.id), ["PLfirst"])

        catalog.libraryPlaylists = []
        catalog.setPage(CollectionPage(title: "Liked", tracks: []), for: .liked)
        library.setSignedIn(true)
        XCTAssertTrue(library.accountPlaylists.isEmpty)
        await library.waitForCollections()
        await library.waitForHome()
        await liked.waitForLoad()
        XCTAssertTrue(library.accountPlaylists.isEmpty)
        XCTAssertTrue(liked.songs.isEmpty)
        XCTAssertFalse(library.isLiked(song))

        // Nor what was recommended to it, should the next Home not arrive.
        XCTAssertFalse(library.recommendedSongs.isEmpty)
        catalog.failure = .unreachable
        library.setSignedIn(false)
        await library.waitForHome()
        XCTAssertTrue(library.recommendedSongs.isEmpty)
        XCTAssertTrue(library.homeFailed)
    }

    func testSigningOutEndsWhatWasUnderWay() async {
        let (library, catalog, _, _, errors, _) = makeRig()
        let artist = Card(kind: .artist, id: "UC1", title: "Artist")
        var page = CollectionPage(title: "Artist", tracks: [])
        page.subscribed = false
        page.albumsParams = "albums"
        catalog.setPage(page, for: .artist("UC1"))
        library.setSignedIn(true)
        let model = library.collection(.artist(artist))
        model.load()
        await model.waitForLoad()
        await library.waitForCollections()
        await library.waitForHome()

        catalog.delayMs = 200
        model.loadAllReleases()
        model.toggleSubscribed()
        XCTAssertTrue(model.loadingReleases)
        XCTAssertTrue(model.busy)
        await Task.yield()
        library.setSignedIn(false)
        XCTAssertFalse(model.loadingReleases)
        await model.waitForAction()
        XCTAssertNil(model.subscribed)
        XCTAssertEqual(errors.message, "")
    }

    func testCollectionsPinsAndCanonicalCollectionCache() async {
        let (library, catalog, localFiles, smart, _, dir) = makeRig()
        let ytPlaylist = Card(kind: .playlist, id: "PLacct", title: "Account List", owned: true, songCount: -1)
        catalog.libraryPlaylists = [ytPlaylist]
        catalog.playlistCountsByID = ["PLacct": 17]
        catalog.libraryAlbums = [Card(kind: .album, id: "MPRE_lib", title: "Saved LP")]
        catalog.libraryArtists = [Card(kind: .artist, id: "UC_lib", title: "Subbed Artist")]

        let local = localFiles.createPlaylist(name: "My Local")!
        let smartID = smart.save(SmartPlaylist(name: "My Smart"))!

        library.setSignedIn(true)
        await library.waitForHome()
        await library.waitForCollections()

        XCTAssertEqual(library.accountPlaylists.first?.songCount, 17)
        XCTAssertEqual(Set(library.playlists.map(\.id)), Set(["PLacct", local.id, smartID]))
        XCTAssertEqual(library.libraryAlbums.map(\.id), ["MPRE_lib"])
        XCTAssertEqual(library.libraryArtists.map(\.id), ["UC_lib"])

        library.togglePinned(local)
        XCTAssertTrue(library.isPinned(local.id))
        XCTAssertEqual(library.pinnedPlaylists.map(\.id), [local.id])

        // Pins persist across reload.
        let again = Library(catalog: catalog, localFiles: localFiles, smartPlaylists: smart, errors: Errors(), directory: dir)
        XCTAssertTrue(again.isPinned(local.id))

        // Canonical PageKey cache returns the exact same CollectionModel instance.
        let m1 = library.collection(.playlist(Card(kind: .playlist, id: "PLacct", title: "Account List")))
        let m2 = library.collection(.playlist(Card(kind: .playlist, id: "PLacct", title: "Updated Title")))
        XCTAssertTrue(m1 === m2)
        XCTAssertEqual(m1.title, "Updated Title")
    }

    func testRatingsMutualExclusionSaveValidationAndRadio() async {
        let (library, catalog, _, _, errors, _) = makeRig()
        let track = catalog.allTracks[0]
        var noAlbum = track
        noAlbum.albumID = ""

        // Signed-out guard
        library.toggleLiked(track)
        XCTAssertFalse(errors.message.isEmpty)
        XCTAssertTrue(catalog.actions.isEmpty)

        library.setSignedIn(true)
        await library.waitForHome()
        await library.waitForCollections()

        library.toggleLiked(track)
        await library.waitForActions()
        XCTAssertTrue(library.isLiked(track))
        XCTAssertFalse(library.isDisliked(track))

        // Disliking clears liked
        library.toggleDisliked(track)
        await library.waitForActions()
        XCTAssertTrue(library.isDisliked(track))
        XCTAssertFalse(library.isLiked(track))

        // Saving without albumID reports error without calling catalog
        let actionsBefore = catalog.actions.count
        library.toggleSaved(noAlbum)
        XCTAssertEqual(catalog.actions.count, actionsBefore)

        library.toggleSaved(track)
        await library.waitForActions()
        XCTAssertTrue(library.isSaved(track))
        XCTAssertEqual(library.savedSongTotal, 1)

        // Radio callback
        var radioTracks: [Track] = []
        library.onPlayRadio = { tracks, _ in radioTracks = tracks }
        library.startRadio(track)
        await library.waitForActions()
        XCTAssertFalse(radioTracks.isEmpty)
    }

    func testALateRadioDoesNotReplaceWhatWasChosenSince() async {
        let (library, catalog, _, _, errors, _) = makeRig()
        var seeds: [String] = []
        var serial = 0
        library.playSerial = { serial }
        library.onPlayRadio = { _, seed in seeds.append(seed.id) }
        catalog.radioDelayMs = 20
        library.startRadio(catalog.allTracks[0])
        library.startRadio(catalog.allTracks[1])
        await library.waitForActions()
        XCTAssertEqual(seeds, [catalog.allTracks[1].id])
        library.startRadio(catalog.allTracks[2])
        await Task.yield()
        serial += 1
        await library.waitForActions()
        XCTAssertEqual(seeds, [catalog.allTracks[1].id])
        XCTAssertEqual(errors.message, "")
    }

    func testALibraryThatDoesNotLoadSaysSo() async {
        let (library, catalog, _, _, errors, _) = makeRig()
        library.setSignedIn(true)
        await library.waitForHome()
        await library.waitForCollections()
        XCTAssertEqual(errors.message, "")
        catalog.failure = .unreachable
        library.refreshCollections()
        await library.waitForCollections()
        XCTAssertEqual(errors.message, tr("Could not load this page."))
        XCTAssertFalse(library.loadingPlaylists)
        XCTAssertFalse(library.libraryAlbums.isEmpty)
    }

    func testANewPlaylistWithoutItsFirstSongSaysSo() async {
        let (library, catalog, _, _, errors, _) = makeRig()
        library.setSignedIn(true)
        await library.waitForHome()
        await library.waitForCollections()
        catalog.refusesSongs = true
        let failure = await library.save(PlaylistDraft(local: false, name: "New", first: catalog.allTracks[0]))
        XCTAssertNil(failure)
        XCTAssertEqual(library.lastSavedPlaylist?.songCount, 0)
        XCTAssertEqual(errors.message, tr("Could not add to the playlist."))
    }

    func testPlaylistDraftSaveAddRemoveDelete() async {
        let (library, catalog, _, _, _, _) = makeRig()
        let ytTrack = catalog.allTracks[0]
        let fileTrack = Track(id: "file:///tmp/a.mp3", title: "Local Song", artist: "Me", durationMs: 120_000, source: .file(name: "/tmp/a.mp3"))

        // Local playlist create + edit
        let err1 = await library.save(PlaylistDraft(local: true, name: "Roadtrip", description: "Fun", first: fileTrack, coverJPEG: Data([0xFF, 0xD8, 0xFF])))
        XCTAssertNil(err1)
        let localCard = library.lastSavedPlaylist!
        XCTAssertTrue(localCard.isLocal)
        XCTAssertNotNil(localCard.artworkURL)
        XCTAssertEqual(library.collection(.playlist(localCard)).songs, []) // not loaded yet
        library.collection(.playlist(localCard)).load()
        XCTAssertEqual(library.collection(.playlist(localCard)).songs, [fileTrack])

        let err2 = await library.save(PlaylistDraft(id: localCard.id, local: true, name: "Roadtrip 2", description: "Updated", removesCover: true))
        XCTAssertNil(err2)
        XCTAssertEqual(library.lastSavedPlaylist?.title, "Roadtrip 2")
        XCTAssertNil(library.lastSavedPlaylist?.artworkURL)

        // YouTube playlist create (requires sign in)
        let signedOutErr = await library.save(PlaylistDraft(local: false, name: "Cloud"))
        XCTAssertNotNil(signedOutErr)

        library.setSignedIn(true)
        await library.waitForHome()
        await library.waitForCollections()

        let ytErr = await library.save(PlaylistDraft(local: false, name: "Cloud", description: "Online", visibility: .unlisted, first: ytTrack))
        XCTAssertNil(ytErr)
        let ytCard = library.lastSavedPlaylist!
        XCTAssertEqual(ytCard.id, "PLnew")
        XCTAssertEqual(ytCard.visibility, .unlisted)
        // Renamed with its visibility unknown, it keeps the one it has.
        let renameErr = await library.save(PlaylistDraft(id: ytCard.id, name: "Cloud 2", visibility: nil))
        XCTAssertNil(renameErr)
        XCTAssertEqual(library.lastSavedPlaylist?.title, "Cloud 2")
        XCTAssertEqual(library.lastSavedPlaylist?.visibility, .unlisted)

        // Local tracks are only offered local editable playlists.
        XCTAssertEqual(library.editablePlaylists(for: fileTrack).map(\.id), [localCard.id])
        XCTAssertEqual(Set(library.editablePlaylists(for: ytTrack).map(\.id)), Set([localCard.id, ytCard.id]))

        await library.delete(localCard)
        await library.delete(ytCard)
        XCTAssertFalse(library.playlists.contains { $0.id == localCard.id || $0.id == ytCard.id })
    }

    func testCollectionModelFilterSortReorderArtistAndHistory() async {
        let (library, catalog, _, _, _, _) = makeRig()
        library.setSignedIn(true)
        await library.waitForHome()
        await library.waitForCollections()

        // Album model: facts + filter + sort + save toggle
        let albumCard = Card(kind: .album, id: catalog.albums[1].id, title: catalog.albums[1].title)
        let albumModel = library.collection(.album(albumCard))
        albumModel.load()
        await albumModel.waitForLoad()
        XCTAssertEqual(albumModel.facts, "Album  •  2024")
        XCTAssertEqual(albumModel.saved, false)

        albumModel.filterQuery = "title:harbor"
        XCTAssertEqual(albumModel.displayed.map(\.title), ["Paper Harbor"])
        albumModel.filterQuery = ""

        albumModel.toggleSort(.duration)
        XCTAssertEqual(albumModel.displayed.map(\.durationMs), albumModel.songs.map(\.durationMs).sorted())
        albumModel.toggleSort(.duration)
        XCTAssertTrue(albumModel.sortReversed)
        XCTAssertEqual(albumModel.displayed.map(\.durationMs), albumModel.songs.map(\.durationMs).sorted(by: >))

        albumModel.toggleSaved()
        await albumModel.waitForAction()
        XCTAssertEqual(albumModel.saved, true)

        // Artist model: topSongs, videos, releases, loadAllReleases, subscribe
        let artistCard = Card(kind: .artist, id: "UCartist1", title: "Harbor Index")
        var artistPage = CollectionPage(title: "Harbor Index", tracks: [catalog.allTracks[0], catalog.allTracks[1]])
        artistPage.topSongs = [catalog.allTracks[0]]
        artistPage.videos = [catalog.allTracks[1]]
        artistPage.releases = [Card(kind: .album, id: "MPRE_r1", title: "Release 1")]
        artistPage.subscribers = "120K subscribers"
        artistPage.songsPlaylistID = "PL_all_songs"
        artistPage.videosPlaylistID = "PL_all_videos"
        artistPage.albumsParams = "p_albums"
        artistPage.subscribed = false
        catalog.setPage(artistPage, for: .artist("UCartist1"))
        catalog.artistReleasesByKey["UCartist1:p_albums"] = [Card(kind: .album, id: "MPRE_r2", title: "Release 2")]

        let artistModel = library.collection(.artist(artistCard))
        artistModel.load()
        await artistModel.waitForLoad()
        XCTAssertEqual(artistModel.topSongs.map(\.id), [catalog.allTracks[0].id])
        XCTAssertEqual(artistModel.videos.map(\.id), [catalog.allTracks[1].id])
        XCTAssertTrue(artistModel.hasAllSongs)
        XCTAssertTrue(artistModel.hasAllVideos)
        XCTAssertTrue(artistModel.hasMoreReleases)

        artistModel.loadAllReleases()
        await artistModel.waitForLoad()
        XCTAssertEqual(artistModel.releases.map(\.id), ["MPRE_r1", "MPRE_r2"])
        XCTAssertFalse(artistModel.hasMoreReleases)

        artistModel.toggleSubscribed()
        await artistModel.waitForAction()
        XCTAssertEqual(artistModel.subscribed, true)

        // History removal
        var hTrack = catalog.allTracks[0]
        hTrack.historyToken = "tok_123"
        catalog.setPage(CollectionPage(title: "History", tracks: [hTrack]), for: .history)
        let historyModel = library.collection(.history)
        historyModel.load()
        await historyModel.waitForLoad()
        XCTAssertTrue(historyModel.canRemoveFromHistory(hTrack))
        historyModel.removeFromHistory(hTrack)
        await historyModel.waitForAction()
        XCTAssertTrue(historyModel.songs.isEmpty)
        XCTAssertTrue(catalog.actions.contains(.removeFromHistory(token: "tok_123")))
    }
}
