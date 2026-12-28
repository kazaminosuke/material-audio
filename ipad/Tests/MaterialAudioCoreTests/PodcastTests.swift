// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

@MainActor
private final class PodcastTestEngine: PlaybackEngine {
    var starts: [Int] = []
    var positionMs = 0
    var durationMs = 0
    var ended = false

    func load(_ track: Track, startMs: Int, crossfadeMs: Int) async throws -> LoadedStreamInfo {
        starts.append(startMs)
        positionMs = startMs
        durationMs = track.durationMs
        ended = false
        return LoadedStreamInfo()
    }

    func pause() {}
    func resume() throws {}
    func seek(ms: Int) { positionMs = ms }
    func stop() {}
    func status() -> EngineStatus {
        EngineStatus(positionMs: positionMs, durationMs: durationMs, ended: ended, problem: nil)
    }
    func clockPositionMs() -> Double? { nil }
    func preload(_ track: Track?) {}
    func qualityChanged(_ quality: AudioQuality) {}
    func setVolume(_ volume: Float) {}
    func setSkipSilence(_ enabled: Bool) {}
    func setAutomix(_ wanted: Bool) {}
    func setVolumeNormalization(_ enabled: Bool) {}
    func setReplayGain(preferAlbum: Bool, preampDb: Float, untaggedDb: Float) {}
    func lastSoundMs() -> Int { 0 }
    func setSpectrumEnabled(_ enabled: Bool) {}
    func spectrumLevels() -> [Float] { [] }
}

@MainActor
final class PodcastTests: XCTestCase {
    private func makeLibraryRig() -> (Library, FakeCatalog, Errors, URL) {
        let dir = libraryTempDirectory()
        let catalog = FakeCatalog()
        let errors = Errors()
        let localFiles = LocalFiles(directory: dir, errors: errors)
        let history = PlayHistory(fileURL: nil)
        let smart = SmartPlaylists(history: history, localFiles: localFiles, directory: dir)
        let library = Library(
            catalog: catalog,
            localFiles: localFiles,
            smartPlaylists: smart,
            errors: errors,
            directory: dir
        )
        return (library, catalog, errors, dir)
    }

    func testPodcastLinkParsingAndShareURL() {
        let fromURL = YouTubeMusicLink.parse("https://music.youtube.com/browse/MPSPPLshow_123")
        XCTAssertEqual(fromURL, YouTubeMusicLink(kind: .podcast, id: "MPSPPLshow_123"))

        let fromURI = YouTubeMusicLink.parse("youtube:podcast:MPSPPLshow_123")
        XCTAssertEqual(fromURI, YouTubeMusicLink(kind: .podcast, id: "MPSPPLshow_123"))

        XCTAssertNil(YouTubeMusicLink.parse("youtube:podcast:PLnotapodcast"))
        XCTAssertNil(YouTubeMusicLink.parse("https://music.youtube.com/browse/MPSP"))

        let card = Card(kind: .podcast, id: "MPSPPLshow_123", title: "Audio Notes", detail: "Host")
        XCTAssertTrue(card.isPodcast)
        XCTAssertTrue(card.isYouTube)
        XCTAssertEqual(card.shareURL?.absoluteString, "https://music.youtube.com/browse/MPSPPLshow_123")
    }

    func testCoreReplyParsesPodcastHubShowAndSaveRequests() throws {
        let hubJSON = """
        {
            "shows": [
                {"id": "MPSPPLshow1", "name": "Tech Weekly", "ownerName": "Host A", "artworkURL": "https://lh3.googleusercontent.com/s=w200-h200"}
            ],
            "episodes": [
                {"id": "epVid000001", "name": "Episode 1", "artists": "Tech Weekly", "albumName": "Tech Weekly", "albumID": "MPSPPLshow1", "durationMs": 1800000}
            ],
            "continuation": "hub-p2"
        }
        """
        let hub = CoreReply.podcasts(try CoreReply.object(hubJSON))
        XCTAssertEqual(hub.shows.count, 1)
        XCTAssertEqual(hub.shows[0].kind, .podcast)
        XCTAssertEqual(hub.shows[0].id, "MPSPPLshow1")
        XCTAssertEqual(hub.shows[0].detail, "Host A")
        XCTAssertEqual(hub.episodes.map(\.id), ["epVid000001"])
        XCTAssertEqual(hub.continuation, "hub-p2")

        let showJSON = """
        {
            "id": "MPSPPLshow1",
            "title": "Tech Weekly",
            "ownerName": "Host A",
            "description": "Deep dives into audio software.",
            "artworkURL": "https://lh3.googleusercontent.com/s=w400-h400",
            "saved": true,
            "items": [
                {"id": "epVid000001", "name": "Episode 1", "artists": "Host A", "albumID": "MPSPPLshow1", "durationMs": 300000}
            ],
            "continuation": "ep-p2"
        }
        """
        let page = CoreReply.page(try CoreReply.object(showJSON), route: .podcast("MPSPPLshow1"))
        XCTAssertEqual(page.title, "Tech Weekly")
        XCTAssertEqual(page.albumArtists, "Host A")
        XCTAssertEqual(page.detail, "Deep dives into audio software.")
        XCTAssertEqual(page.saved, true)
        XCTAssertEqual(page.tracks.count, 1)
        XCTAssertEqual(page.continuation, "ep-p2")

        let saveReq = YouTubeCatalog.request(for: .savePodcast(id: "MPSPPLshow1", true))
        XCTAssertEqual(saveReq["operation"] as? String, "podcastSave")
        XCTAssertEqual(saveReq["id"] as? String, "MPSPPLshow1")

        let unsaveReq = YouTubeCatalog.request(for: .savePodcast(id: "MPSPPLshow1", false))
        XCTAssertEqual(unsaveReq["operation"] as? String, "podcastUnsave")
    }

    func testPodcastHubShowPaginationAndLibrarySave() async {
        let (library, catalog, _, _) = makeLibraryRig()
        let show1 = Card(kind: .podcast, id: "MPSPPLshow1", title: "Show One", detail: "Host One")
        let show2 = Card(kind: .podcast, id: "MPSPPLshow2", title: "Show Two", detail: "Host Two")
        let ep1 = Track(id: "ep1", title: "Ep 1", artist: "Host One", album: "Show One",
                        albumID: "MPSPPLshow1", durationMs: 300_000, source: .youtube("ep1"))
        let ep2 = Track(id: "ep2", title: "Ep 2", artist: "Host One", album: "Show One",
                        albumID: "MPSPPLshow1", durationMs: 420_000, source: .youtube("ep2"))

        catalog.setPodcastsHubPage(PodcastHubPage(shows: [show1], episodes: [ep1], continuation: "p2"))
        catalog.setPodcastsHubPage(PodcastHubPage(shows: [show1, show2], episodes: [ep1, ep2], continuation: nil),
                                   forContinuation: "p2")
        catalog.libraryPodcasts = []

        var page1 = CollectionPage(title: "Show One", detail: "About Show One", tracks: [ep1], continuation: "more")
        page1.albumArtists = "Host One"
        page1.saved = false
        catalog.setPage(page1, for: .podcast("MPSPPLshow1"))
        catalog.setPage(CollectionPage(title: "Show One", tracks: [ep1, ep2], continuation: nil),
                        for: .podcast("MPSPPLshow1"), continuation: "more")

        library.setSignedIn(true)
        await library.waitForCollections()
        await library.waitForHome()

        library.loadPodcastsIfNeeded()
        await library.waitForPodcasts()
        XCTAssertEqual(library.podcastShows.map(\.id), ["MPSPPLshow1"])
        XCTAssertEqual(library.podcastEpisodes.map(\.id), ["ep1"])
        XCTAssertTrue(library.podcastsHasMore)

        library.loadMorePodcasts()
        await library.waitForPodcasts()
        XCTAssertEqual(library.podcastShows.map(\.id), ["MPSPPLshow1", "MPSPPLshow2"])
        XCTAssertEqual(library.podcastEpisodes.map(\.id), ["ep1", "ep2"])
        XCTAssertFalse(library.podcastsHasMore)

        let model = library.collection(.podcast(show1))
        model.load()
        await model.waitForLoad()
        XCTAssertEqual(model.songs.map(\.id), ["ep1"])
        XCTAssertEqual(model.saved, false)
        XCTAssertTrue(model.hasMore)

        model.loadMore()
        await model.waitForLoad()
        XCTAssertEqual(model.songs.map(\.id), ["ep1", "ep2"])
        XCTAssertFalse(model.hasMore)

        model.toggleSaved()
        await model.waitForAction()
        XCTAssertEqual(model.saved, true)
        XCTAssertTrue(library.isPodcastSaved("MPSPPLshow1"))
        XCTAssertEqual(catalog.actions.last, .savePodcast(id: "MPSPPLshow1", true))

        library.setSignedIn(false)
        await library.waitForHome()
        XCTAssertTrue(library.libraryPodcasts.isEmpty)
        XCTAssertNil(model.saved)
    }

    func testSearchPodcastsEpisodesFiltersAndPodcastLink() async {
        let dir = libraryTempDirectory()
        let catalog = FakeCatalog()
        let settings = Settings(directory: dir)
        let pause = HistoryPause(settings: settings)
        let search = Search(catalog: catalog, settings: settings, historyPause: pause,
                            errors: Errors(), directory: dir, searchDelayMs: 0, suggestionDelayMs: 0)

        let show = Card(kind: .podcast, id: "MPSPPLtech", title: "Audio Craft", detail: "Jane")
        let ep = Track(id: "epTech1", title: "Audio Craft Episode 10", artist: "Jane",
                       album: "Audio Craft", albumID: "MPSPPLtech", durationMs: 600_000, source: .youtube("epTech1"))
        catalog.searchPodcasts = [show]
        catalog.searchEpisodes = [ep]

        search.query = "audio"
        search.filter = .podcasts
        await search.waitForSearch()
        XCTAssertEqual(search.podcasts.map(\.id), ["MPSPPLtech"])
        XCTAssertTrue(search.songs.isEmpty)
        XCTAssertTrue(search.hasResults)

        search.filter = .episodes
        await search.waitForSearch()
        XCTAssertEqual(search.songs.map(\.id), ["epTech1"])
        XCTAssertTrue(search.podcasts.isEmpty)

        search.query = "https://music.youtube.com/browse/MPSPPLtech"
        XCTAssertEqual(search.link, .podcast(Card(kind: .podcast, id: "MPSPPLtech", title: "")))
    }

    func testPodcastEpisodesResumeAtAnyDurationWhileShortMusicDoesNot() async {
        let dir = libraryTempDirectory()
        let settings = Settings(directory: dir)
        settings.resumeLongSongs = true

        // 5-minute podcast episode (below 15-minute long-song threshold)
        let episode = Track(id: "ep-short", title: "Quick Brief", artist: "Host",
                            album: "Daily Show", albumID: "MPSPPLdaily",
                            durationMs: 300_000, source: .youtube("ep-short"))
        // 5-minute regular music track (should NOT save/resume position)
        let music = Track(id: "song-short", title: "Pop Song", artist: "Band",
                          album: "LP", albumID: "MPRElp1",
                          durationMs: 300_000, source: .youtube("song-short"))

        let engine1 = PodcastTestEngine()
        let player1 = Player(engine: engine1, radio: { _, _ in [] }, settings: settings,
                             directory: dir, autoTickSleepTimer: false)
        player1.autoplay = false

        player1.play([episode, music], at: 0, from: PlayContext(id: "podcast:MPSPPLdaily", name: "Daily Show"))
        await player1.waitForLoad()
        engine1.positionMs = 90_000
        player1.tick()

        // Leaving episode saves its resume position.
        player1.skipForward()
        await player1.waitForLoad()
        XCTAssertEqual(player1.resumePositionMs(for: episode), 90_000)

        // Regular music played past 30s does NOT save a resume position.
        let engineMusic = PodcastTestEngine()
        let playerMusic = Player(engine: engineMusic, radio: { _, _ in [] }, settings: settings,
                                 directory: dir, autoTickSleepTimer: false)
        playerMusic.autoplay = false
        playerMusic.play([music, episode], at: 0)
        await playerMusic.waitForLoad()
        engineMusic.positionMs = 110_000
        playerMusic.tick()
        playerMusic.skipForward()
        await playerMusic.waitForLoad()
        XCTAssertEqual(playerMusic.resumePositionMs(for: music), 0)

        // New Player instance resumes the 5-minute podcast episode at 90_000 ms.
        let engine2 = PodcastTestEngine()
        let player2 = Player(engine: engine2, radio: { _, _ in [] }, settings: settings,
                             directory: dir, autoTickSleepTimer: false)
        player2.autoplay = false
        var resumedAt: Int?
        player2.onLongSongResumed = { resumedAt = $0 }
        player2.play([episode], at: 0, from: PlayContext(id: "podcast:MPSPPLdaily", name: "Daily Show"))
        await player2.waitForLoad()
        XCTAssertEqual(resumedAt, 90_000)
        XCTAssertEqual(engine2.starts.last, 90_000)

        // Regular music still starts at 0.
        player2.play([music], at: 0)
        await player2.waitForLoad()
        XCTAssertEqual(engine2.starts.last, 0)
    }
}
