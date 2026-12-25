// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MaterialAudioCore

@MainActor
final class SearchTests: XCTestCase {
    private func makeSearch(delayMs: Int = 15, suggestionDelayMs: Int = 10,
                            directory: URL? = nil) -> (Search, FakeCatalog, Settings, HistoryPause, Errors, URL) {
        let dir = directory ?? libraryTempDirectory()
        let catalog = FakeCatalog()
        let settings = Settings(directory: dir)
        let pause = HistoryPause(settings: settings)
        let errors = Errors()
        let search = Search(catalog: catalog, settings: settings, historyPause: pause,
                            errors: errors, directory: dir,
                            searchDelayMs: delayMs, suggestionDelayMs: suggestionDelayMs)
        return (search, catalog, settings, pause, errors, dir)
    }

    func testDebounceCoalescesRapidQueriesAndLoadsSuggestions() async {
        let (search, catalog, _, _, _, _) = makeSearch(delayMs: 30, suggestionDelayMs: 10)
        catalog.suggestionsByQuery["温室"] = ["温室", "温室の電源", "温室効果"]

        search.query = "harbor"
        search.query = "温室"
        await search.waitForSearch()
        await search.waitForSuggestions()

        XCTAssertEqual(catalog.searchAsked.count, 1)
        XCTAssertEqual(catalog.searchAsked[0].query, "温室")
        XCTAssertEqual(search.songs.map(\.title), ["温室の電源"])
        XCTAssertEqual(search.suggestions, ["温室の電源", "温室効果"])

        search.useSuggestion("温室の電源")
        XCTAssertEqual(search.query, "温室の電源")
        XCTAssertTrue(search.suggestions.isEmpty)
        XCTAssertEqual(search.recent.first, "温室の電源")
        await search.waitForSearch()
    }

    func testFiltersAndPaginationDeduplicate() async {
        let (search, catalog, _, _, _, _) = makeSearch(delayMs: 0)
        catalog.searchArtists = [Card(kind: .artist, id: "UC1", title: "Harbor Index")]
        catalog.searchPlaylists = [Card(kind: .playlist, id: "PL1", title: "Harbor Mix")]

        search.query = "harbor"
        await search.waitForSearch()
        XCTAssertTrue(search.hasResults)
        XCTAssertFalse(search.canLoadMore) // .all never paginates

        search.filter = .songs
        await search.waitForSearch()
        XCTAssertTrue(search.canLoadMore)
        XCTAssertTrue(search.albums.isEmpty)
        let firstCount = search.songs.count

        search.loadMore()
        await search.waitForSearch()
        XCTAssertFalse(search.canLoadMore)
        XCTAssertGreaterThan(search.songs.count, firstCount)
        XCTAssertEqual(Set(search.songs.map(\.id)).count, search.songs.count)

        search.filter = .artists
        await search.waitForSearch()
        XCTAssertEqual(search.artists.map(\.id), ["UC1"])

        search.filter = .playlists
        await search.waitForSearch()
        XCTAssertEqual(search.playlists.map(\.id), ["PL1"])
    }

    func testRecentQueriesAndPlaybackHistoryRespectPrivacyAndPersist() async {
        let (search, catalog, settings, pause, _, dir) = makeSearch(delayMs: 0)
        search.query = "harbor"
        search.commit()
        await search.waitForSearch()
        XCTAssertEqual(search.recent, ["harbor"])

        for track in catalog.allTracks.prefix(10) {
            search.played(track)
        }
        XCTAssertEqual(search.history.count, 10)
        XCTAssertEqual(search.historyPreview.count, 8)
        XCTAssertEqual(search.history.first?.id, catalog.allTracks[9].id)

        // Pause prevents new recent queries and played history entries.
        pause.pauseFor(minutes: 10)
        search.query = "secret"
        search.commit()
        search.played(catalog.allTracks[11])
        XCTAssertFalse(search.recent.contains("secret"))
        XCTAssertEqual(search.history.count, 10)
        pause.resume()

        // Persists across reload.
        let reloaded = Search(catalog: catalog, settings: settings, historyPause: pause,
                              errors: Errors(), directory: dir, searchDelayMs: 0, suggestionDelayMs: 0)
        XCTAssertEqual(reloaded.recent, ["harbor"])
        XCTAssertEqual(reloaded.history.count, 10)

        reloaded.removeRecent("harbor")
        XCTAssertTrue(reloaded.recent.isEmpty)

        settings.saveSearchHistory = false
        reloaded.query = "ignored"
        reloaded.commit()
        XCTAssertTrue(reloaded.recent.isEmpty)

        reloaded.clearHistory()
        XCTAssertTrue(reloaded.history.isEmpty)
    }

    func testCatchphraseAndLinksSkipCatalogSearch() async {
        let (search, catalog, _, _, errors, _) = makeSearch(delayMs: 0)
        var openedPage: Page?
        var playedTrack: Track?
        search.onOpenPage = { openedPage = $0 }
        search.onPlayTrack = { playedTrack = $0 }

        search.query = "  I Mean I Guess Bro  "
        XCTAssertTrue(search.isCatchphrase)
        await search.waitForSearch()
        XCTAssertTrue(catalog.searchAsked.isEmpty)

        // Album link -> opens page
        search.query = "https://music.youtube.com/browse/MPREb_12345"
        XCTAssertTrue(search.isLink)
        XCTAssertEqual(search.link, .album(Card(kind: .album, id: "MPREb_12345", title: "")))
        search.commit()
        XCTAssertEqual(openedPage, .album(Card(kind: .album, id: "MPREb_12345", title: "")))
        XCTAssertTrue(catalog.searchAsked.isEmpty)

        // Track link -> resolves via catalog.track(id) and plays
        let song = Track(id: "dQw4w9WgXcQ", title: "Resolved", artist: "Artist", durationMs: 212_000, source: .youtube("dQw4w9WgXcQ"))
        catalog.extraTracks["dQw4w9WgXcQ"] = song
        search.query = "https://youtu.be/dQw4w9WgXcQ"
        XCTAssertTrue(search.isLink)
        XCTAssertNil(search.link)
        search.commit()
        await search.waitForSearch()
        XCTAssertEqual(playedTrack, song)

        // Unsupported link -> reports error
        search.query = "https://example.com/not-youtube"
        XCTAssertTrue(search.isLink)
        search.commit()
        XCTAssertFalse(errors.message.isEmpty)
    }

    func testALinkGivenUpNeitherPlaysNorEndsTheNextSearch() async {
        let (search, catalog, _, _, errors, _) = makeSearch(delayMs: 0)
        var played: Track?
        search.onPlayTrack = { played = $0 }
        catalog.extraTracks["dQw4w9WgXcQ"] = catalog.allTracks[0]
        catalog.delayMs = 20
        search.query = "https://youtu.be/dQw4w9WgXcQ"
        search.commit()
        XCTAssertTrue(search.searching)
        search.query = "https://youtu.be/dQw4w9WgXc"
        XCTAssertFalse(search.searching)
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(played)

        catalog.failure = .unreachable
        search.query = "https://youtu.be/dQw4w9WgXcQ"
        search.commit()
        await search.waitForSearch()
        XCTAssertEqual(errors.message, tr("Could not load search results."))
    }

    func testFailureAndRetry() async {
        let (search, catalog, _, _, errors, _) = makeSearch(delayMs: 0)
        catalog.failure = .unreachable
        search.query = "harbor"
        await search.waitForSearch()
        XCTAssertTrue(search.failed)
        XCTAssertFalse(errors.message.isEmpty)

        catalog.failure = nil
        search.retry()
        await search.waitForSearch()
        XCTAssertFalse(search.failed)
        XCTAssertFalse(search.songs.isEmpty)
    }
}
