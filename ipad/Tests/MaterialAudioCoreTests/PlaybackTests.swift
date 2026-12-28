// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

@MainActor
private final class MockPlaybackEngine: PlaybackEngine {
    var loaded: [String] = []
    var starts: [Int] = []
    var crossfades: [Int] = []
    var preloaded: String?
    var quality = AudioQuality.auto
    var volume: Float = 1.0
    var skipSilence = false
    var automix = false
    var normalizeVolume = false
    var replayGain: (preferAlbum: Bool, preamp: Float, untagged: Float)?
    var spectrumEnabled = false
    var spectrum: [Float] = (0 ..< 48).map { Float($0) / 48.0 }
    var reportedLastSoundMs = 0
    var streamInfoByTrack: [String: LoadedStreamInfo] = [:]
    var playing = false
    var positionMs = 0
    var durationMs = 0
    var clockPositionOverride: Double?
    var ended = false
    var broken: PlaybackProblem?
    var refusing: [String: PlaybackProblem] = [:]
    var failuresAhead: [PlaybackProblem] = []
    var loadDelayMs = 0
    private var generation = 0

    func load(_ track: Track, startMs: Int, crossfadeMs: Int) async throws -> LoadedStreamInfo {
        generation += 1
        let ticket = generation
        if loadDelayMs > 0 { try await Task.sleep(for: .milliseconds(loadDelayMs)) }
        guard ticket == generation else { throw PlaybackProblem.superseded }
        if !failuresAhead.isEmpty { throw failuresAhead.removeFirst() }
        if let problem = refusing[track.id] { throw problem }
        loaded.append(track.id)
        starts.append(startMs)
        crossfades.append(crossfadeMs)
        positionMs = startMs
        ended = false
        broken = nil
        playing = true
        return streamInfoByTrack[track.id] ?? LoadedStreamInfo()
    }

    func pause() { generation += 1; playing = false }
    func resume() throws { playing = true }
    func seek(ms: Int) { positionMs = ms }
    func stop() { pause() }
    func status() -> EngineStatus {
        EngineStatus(positionMs: positionMs, durationMs: durationMs, ended: ended, problem: broken)
    }
    func clockPositionMs() -> Double? { clockPositionOverride }
    func preload(_ track: Track?) { preloaded = track?.id }
    func qualityChanged(_ quality: AudioQuality) { self.quality = quality }
    func setVolume(_ volume: Float) { self.volume = volume }
    func setSkipSilence(_ enabled: Bool) { skipSilence = enabled }
    func setAutomix(_ wanted: Bool) { automix = wanted }
    func setVolumeNormalization(_ enabled: Bool) { normalizeVolume = enabled }
    func setReplayGain(preferAlbum: Bool, preampDb: Float, untaggedDb: Float) {
        replayGain = (preferAlbum, preampDb, untaggedDb)
    }
    func lastSoundMs() -> Int { reportedLastSoundMs }
    func setSpectrumEnabled(_ enabled: Bool) { spectrumEnabled = enabled }
    func spectrumLevels() -> [Float] { spectrum }
}

private final class MockRadio: @unchecked Sendable {
    private let lock = NSLock()
    private var _pool: [Track]
    private var _delayMs = 0
    private var _failing = false

    init(pool: [Track]) { _pool = pool }

    var delayMs: Int {
        get { lock.withLock { _delayMs } }
        set { lock.withLock { _delayMs = newValue } }
    }
    var failing: Bool {
        get { lock.withLock { _failing } }
        set { lock.withLock { _failing = newValue } }
    }

    func fetch(after track: Track, excluding: Set<String>) async throws -> [Track] {
        let delay = delayMs
        if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
        if failing { throw CatalogError.unreachable }
        let pool = lock.withLock { _pool }
        let fresh = pool.filter { !excluding.contains($0.id) }
        return Array((fresh.isEmpty ? pool.filter { $0.id != track.id } : fresh).prefix(4))
    }
}

@MainActor
final class PlayerTests: XCTestCase {
    private var directory: URL!
    private var tracks: [Track]!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("player-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        tracks = (0 ..< 15).map { i in
            Track(
                id: "track-\(i)",
                title: "Song \(i)",
                artist: "Artist \(i % 3)",
                album: "Album \(i / 3)",
                albumID: "alb-\(i / 3)",
                artistID: "art-\(i % 3)",
                durationMs: 180_000,
                source: .youtube("vid-\(i)")
            )
        }
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makePlayer(
        engine: MockPlaybackEngine? = nil,
        radio: MockRadio? = nil,
        settings: Settings? = nil,
        now: @escaping () -> Date = { Date() }
    ) -> (Player, MockPlaybackEngine, MockRadio) {
        let engine = engine ?? MockPlaybackEngine()
        let radioSource = radio ?? MockRadio(pool: tracks)
        let player = Player(
            engine: engine,
            radio: { track, excluding in try await radioSource.fetch(after: track, excluding: excluding) },
            settings: settings,
            directory: directory,
            queue: PlayQueue(randomSeed: 7),
            now: now,
            autoTickSleepTimer: false,
            sleep: { _ in await Task.yield() }
        )
        return (player, engine, radioSource)
    }

    private func settle(_ player: Player) async {
        await player.waitForLoad()
        await player.waitForRefill()
    }

    private func finish(_ player: Player, _ engine: MockPlaybackEngine) async {
        engine.ended = true
        player.tick()
        await player.waitForLoad()
    }

    // MARK: Core reliability tests (preserved from earlier PlayerTests)

    func testLoadPlayPauseSeekAndPrevious() async {
        let (player, engine, _) = makePlayer()
        player.play(Array(tracks.prefix(3)))
        XCTAssertEqual(player.state, .loading)
        XCTAssertTrue(player.playing)
        XCTAssertTrue(player.loading)
        await settle(player)
        XCTAssertEqual(player.state, .playing)
        XCTAssertTrue(engine.playing)
        XCTAssertEqual(engine.preloaded, tracks[1].id)
        player.seek(ms: 10_000)
        player.seekBy(ms: 5_000)
        XCTAssertEqual(player.positionMs, 15_000)
        player.togglePlayback()
        XCTAssertEqual(player.state, .paused)
        XCTAssertFalse(engine.playing)
        player.seek(ms: 999_999)
        XCTAssertEqual(player.positionMs, player.durationMs)
        player.seek(ms: -5)
        XCTAssertEqual(player.positionMs, 0)
        player.skipForward()
        await settle(player)
        XCTAssertEqual(player.current?.id, tracks[1].id)
        engine.positionMs = 5000
        player.skipBackward()
        XCTAssertEqual(player.current?.id, tracks[1].id)
        XCTAssertEqual(player.positionMs, 0)
        player.skipBackward()
        await settle(player)
        XCTAssertEqual(player.current?.id, tracks[0].id)
    }

    func testPauseAndSeekWhileLoading() async {
        let (player, engine, _) = makePlayer()
        engine.loadDelayMs = 30
        player.play([tracks[0]])
        player.pause()
        XCTAssertEqual(player.state, .paused)
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(player.state, .paused)
        XCTAssertFalse(engine.playing)
        XCTAssertTrue(engine.loaded.isEmpty)
        player.seek(ms: 7000)
        player.resume()
        await player.waitForLoad()
        XCTAssertEqual(engine.starts, [7000])

        player.play([tracks[1]])
        try? await Task.sleep(for: .milliseconds(10))
        player.seek(ms: 9000)
        await player.waitForLoad()
        XCTAssertEqual(engine.positionMs, 9000)
    }

    func testOnlyTheLastOfQuickSkipsSounds() async {
        let (player, engine, _) = makePlayer()
        engine.loadDelayMs = 20
        player.play(tracks)
        player.skipForward()
        player.skipForward()
        await player.waitForLoad()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(engine.loaded, [tracks[2].id])
    }

    func testSongEndAdvancesOnce() async {
        let (player, engine, _) = makePlayer()
        player.autoplay = false
        player.play(Array(tracks.prefix(2)))
        await settle(player)
        await finish(player, engine)
        XCTAssertEqual(player.current?.id, tracks[1].id)
        await finish(player, engine)
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.positionMs, 0)
        player.tick()
        XCTAssertEqual(player.current?.id, tracks[1].id)
        player.resume()
        await player.waitForLoad()
        XCTAssertEqual(engine.starts.last, 0)
    }

    func testAutoplayExtendsTheQueueWithoutEnd() async {
        let (player, engine, _) = makePlayer()
        player.play([tracks[0]])
        await settle(player)
        var played = Set<String>()
        for _ in 0 ..< 30 {
            await player.waitForRefill()
            XCTAssertFalse(player.queue.upcoming.isEmpty)
            played.insert(player.current!.id)
            await finish(player, engine)
            XCTAssertEqual(player.state, .playing)
        }
        XCTAssertGreaterThan(played.count, 8)
        player.autoplay = false
        player.play([tracks[0]])
        await settle(player)
        await finish(player, engine)
        XCTAssertEqual(player.state, .paused)
    }

    func testUnavailableSongsAreSkippedButNeverForever() async {
        let (player, engine, _) = makePlayer()
        player.autoplay = false
        engine.refusing = [tracks[0].id: .unavailable]
        player.play(Array(tracks.prefix(3)))
        await settle(player)
        XCTAssertEqual(player.current?.id, tracks[1].id)
        XCTAssertEqual(player.state, .playing)

        engine.refusing = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, .unavailable) })
        player.play(Array(tracks.prefix(5)))
        await settle(player)
        XCTAssertEqual(player.state, .failed)
        XCTAssertEqual(player.problem, .unavailable)
        engine.refusing = [:]
        player.togglePlayback()
        await player.waitForLoad()
        XCTAssertEqual(player.state, .playing)
    }

    func testManyUnavailableSongsInARowAreSkipped() async {
        let (player, engine, _) = makePlayer()
        player.autoplay = false
        engine.refusing = Dictionary(uniqueKeysWithValues: tracks[1 ... 8].map { ($0.id, .unavailable) })
        player.play(tracks)
        await settle(player)
        await finish(player, engine)
        await settle(player)
        XCTAssertEqual(player.current?.id, tracks[9].id)
        XCTAssertEqual(player.state, .playing)
        // What never played is no history.
        XCTAssertEqual(player.previouslyPlayed.map(\.track.id), [tracks[0].id])
    }

    func testPreviousGoesBackPastAnUnavailableSong() async {
        let (player, engine, _) = makePlayer()
        player.autoplay = false
        player.play(Array(tracks.prefix(4)))
        await settle(player)
        for _ in 0 ..< 2 { player.next(); await settle(player) }
        XCTAssertEqual(player.current?.id, tracks[2].id)
        engine.refusing = [tracks[1].id: .unavailable]
        player.previous()
        await settle(player)
        XCTAssertEqual(player.current?.id, tracks[0].id)
        XCTAssertEqual(player.state, .playing)
        XCTAssertEqual(player.upNext.map(\.track.id), [tracks[2].id, tracks[3].id])
    }

    func testACrossfadeGoesOnToTheSongAfterAnUnavailableOne() async {
        let settings = Settings(directory: directory)
        settings.crossfadeEnabled = true
        settings.crossfadeDurationSeconds = 5
        settings.crossfadeWithinAlbums = true
        let (player, engine, _) = makePlayer(settings: settings)
        player.autoplay = false
        engine.refusing = [tracks[1].id: .unavailable]
        player.play(Array(tracks.prefix(3)))
        await settle(player)
        engine.positionMs = 176_000
        player.tick()
        await settle(player)
        XCTAssertEqual(player.current?.id, tracks[2].id)
        XCTAssertEqual(engine.crossfades, [0, 5_000])
    }

    func testTurningAutoplayOffTakesItsSuggestionsAway() async {
        let (player, _, _) = makePlayer()
        player.play([tracks[0]])
        await settle(player)
        await player.waitForRefill()
        XCTAssertFalse(player.upNext.isEmpty)
        player.addToQueue(tracks[14])
        player.autoplay = false
        XCTAssertEqual(player.upNext.map(\.track.id), [tracks[14].id])
    }

    func testTheStreamsLengthReplacesAWrongOne() async {
        let (player, engine, _) = makePlayer()
        player.autoplay = false
        player.play([tracks[0]])
        await settle(player)
        engine.durationMs = 200_000
        engine.positionMs = 190_000
        player.tick()
        XCTAssertEqual(player.durationMs, 200_000)
        XCTAssertEqual(player.positionMs, 190_000)
        player.seek(ms: 500_000)
        XCTAssertEqual(player.positionMs, 200_000)
    }

    func testRefusalIsShownNotRetriedAndAsksForSignIn() async {
        let (player, engine, _) = makePlayer()
        engine.failuresAhead = [.refused]
        player.play(tracks)
        await settle(player)
        XCTAssertEqual(player.state, .failed)
        XCTAssertEqual(player.problem, .signInRequired)
        XCTAssertEqual(player.current?.id, tracks[0].id)
        XCTAssertTrue(engine.loaded.isEmpty)

        player.isSignedIn = { true }
        player.retry()
        await player.waitForLoad()
        engine.positionMs = 20_000
        engine.broken = .refused
        player.tick()
        XCTAssertEqual(player.state, .failed)
        XCTAssertEqual(player.problem, .refused)
        XCTAssertEqual(engine.loaded.count, 1)
    }

    func testLostConnectionRetriesInPlaceSetsReconnectingAndGivesUpAfterFour() async {
        let (player, engine, _) = makePlayer()
        player.play([tracks[0]])
        await settle(player)
        engine.positionMs = 12_000
        player.tick()
        engine.broken = .offline
        player.tick()
        XCTAssertTrue(player.reconnecting)
        await player.waitForLoad()
        XCTAssertFalse(player.reconnecting)
        XCTAssertEqual(player.state, .playing)
        XCTAssertEqual(engine.starts.last, 12_000)

        engine.failuresAhead = Array(repeating: .offline, count: 10)
        engine.broken = .offline
        player.tick()
        await player.waitForLoad()
        XCTAssertEqual(player.state, .failed)
        XCTAssertEqual(player.problem, .offline)
        XCTAssertFalse(player.reconnecting)
        XCTAssertEqual(engine.failuresAhead.count, 7)
    }

    func testChangedOutputReloadsInPlace() async {
        let (player, engine, _) = makePlayer()
        player.play([tracks[0]])
        await settle(player)
        engine.positionMs = 8000
        player.outputChanged()
        await player.waitForLoad()
        XCTAssertEqual(engine.starts.last, 8000)
        player.pause()
        player.outputChanged()
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(engine.loaded.count, 2)
    }

    func testQueueingWithNothingPlayingWaitsPaused() async {
        let (player, engine, _) = makePlayer()
        player.addToQueue(tracks[2])
        XCTAssertEqual(player.current?.id, tracks[2].id)
        XCTAssertEqual(player.state, .paused)
        XCTAssertFalse(engine.playing)
        player.togglePlayback()
        await player.waitForLoad()
        XCTAssertTrue(engine.playing)
    }

    func testSupersededSongIsReloadedInPlace() async {
        let (player, engine, _) = makePlayer()
        player.play([tracks[0]])
        await settle(player)
        engine.positionMs = 9000
        player.tick()
        engine.positionMs = 0
        engine.broken = .superseded
        player.tick()
        XCTAssertEqual(player.positionMs, 9000)
        await player.waitForLoad()
        XCTAssertEqual(player.state, .playing)
        XCTAssertEqual(engine.starts, [0, 9000])

        player.pause()
        engine.positionMs = 0
        engine.broken = .superseded
        player.tick()
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.positionMs, 9000)
        player.resume()
        await player.waitForLoad()
        XCTAssertEqual(engine.starts, [0, 9000, 9000])

        engine.failuresAhead = Array(repeating: .superseded, count: 20)
        player.play([tracks[1]])
        await player.waitForLoad()
        XCTAssertEqual(player.state, .failed)
        XCTAssertEqual(player.problem, .failed)
    }

    func testPausingAsSongEndsStaysPaused() async {
        let (player, engine, _) = makePlayer()
        player.play(Array(tracks.prefix(3)))
        await settle(player)
        engine.ended = true
        player.pause()
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.current?.id, tracks[1].id)
        await settle(player)
        XCTAssertFalse(engine.playing)

        player.resume()
        await player.waitForLoad()
        player.pause()
        engine.ended = true
        player.tick()
        engine.ended = false
        XCTAssertEqual(player.current?.id, tracks[1].id)
        player.resume()
        await player.waitForLoad()
        XCTAssertEqual(player.current?.id, tracks[2].id)
        XCTAssertEqual(player.state, .playing)
    }

    func testEndWaitsForSimilarSongsStillOnTheirWay() async {
        let (player, engine, radio) = makePlayer()
        radio.delayMs = 40
        player.play([tracks[0]])
        await player.waitForLoad()
        engine.ended = true
        player.tick()
        XCTAssertEqual(player.state, .loading)
        await player.waitForLoad()
        XCTAssertEqual(player.state, .playing)
        XCTAssertNotEqual(player.current?.id, tracks[0].id)

        radio.failing = true
        player.play([tracks[0]])
        await settle(player)
        await finish(player, engine)
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.current?.id, tracks[0].id)
    }

    func testSimilarSongsOfEarlierChoiceAreNotAdded() async {
        let (player, _, radio) = makePlayer()
        radio.delayMs = 30
        player.play([tracks[0]])
        player.play([tracks[5]])
        await settle(player)
        await player.waitForRefill()
        let expected = try? await radio.fetch(after: tracks[5], excluding: [tracks[0].id, tracks[5].id])
        XCTAssertEqual(player.queue.upcoming.map(\.trackID), expected?.map(\.id))
    }

    // MARK: New contract.md §4 features

    func testPlayContextShufflePlayInOrderAndManualQueueOperations() async {
        let (player, _, _) = makePlayer()
        player.autoplay = false
        let ctx = PlayContext(id: "album:alb-0", name: "Album 0")
        player.playInOrder(Array(tracks.prefix(4)), from: ctx)
        await player.waitForLoad()

        XCTAssertEqual(player.playingCollection, "album:alb-0")
        XCTAssertEqual(player.playingCollectionName, "Album 0")
        XCTAssertFalse(player.shuffle)
        XCTAssertEqual(player.upNext.map(\.track.id), [tracks[1].id, tracks[2].id, tracks[3].id])

        player.addToQueue(tracks[10])
        player.playNext(tracks[11])
        player.playLast(tracks[12])
        XCTAssertEqual(player.manualQueueCount, 2)
        XCTAssertEqual(player.upNext.map(\.track.id), [tracks[11].id, tracks[10].id, tracks[1].id, tracks[2].id, tracks[3].id, tracks[12].id])
        let firstID = player.upNext[0].id
        let lastID = player.upNext[5].id
        XCTAssertTrue(player.isManuallyQueued(firstID))
        XCTAssertFalse(player.isManuallyQueued(lastID))

        XCTAssertTrue(player.canMoveQueued(firstID, by: 1))
        XCTAssertFalse(player.canMoveQueued(firstID, by: -1))
        player.moveQueued(firstID, by: 1)
        XCTAssertEqual(player.upNext[1].id, firstID)

        XCTAssertTrue(player.canMoveQueued(firstID, to: 4))
        player.moveQueued(firstID, to: 4)
        XCTAssertEqual(player.upNext[4].id, firstID)
        XCTAssertTrue(player.isManuallyQueued(firstID))

        player.removeQueued(lastID)
        XCTAssertFalse(player.upNext.contains { $0.id == lastID })

        let targetID = player.upNext[2].id
        let targetTrackID = player.upNext[2].track.id
        player.playFromQueue(targetID)
        await player.waitForLoad()
        XCTAssertEqual(player.current?.id, targetTrackID)
        // Manual queue preserved when jumping to a non-manual item.
        XCTAssertEqual(player.manualQueueCount, 2)

        player.clearManualQueue()
        XCTAssertEqual(player.manualQueueCount, 0)

        player.shufflePlay(Array(tracks.prefix(6)), from: PlayContext(id: "playlist:p1", name: "Mix"))
        XCTAssertTrue(player.shuffle)
        XCTAssertEqual(player.playingCollection, "playlist:p1")

        player.playSong(tracks[0])
        XCTAssertNil(player.playingCollection)
        XCTAssertEqual(player.playingCollectionName, "")
    }

    func testLoopABMarkClearWrapAndResetOnTrackChange() async {
        let (player, engine, _) = makePlayer()
        player.autoplay = false
        player.play(Array(tracks.prefix(2)))
        await player.waitForLoad()

        XCTAssertEqual(player.loopStartMs, -1)
        XCTAssertEqual(player.loopEndMs, -1)
        XCTAssertFalse(player.loopActive)

        // First mark sets start.
        engine.positionMs = 10_000
        player.tick()
        player.markLoopPoint()
        XCTAssertEqual(player.loopStartMs, 10_000)
        XCTAssertEqual(player.loopEndMs, -1)
        XCTAssertFalse(player.loopActive)

        // Second mark too close (< 350ms) resets start.
        engine.positionMs = 10_200
        player.tick()
        player.markLoopPoint()
        XCTAssertEqual(player.loopStartMs, 10_200)
        XCTAssertEqual(player.loopEndMs, -1)

        // Second mark >= 350ms later activates loop.
        engine.positionMs = 20_000
        player.tick()
        player.markLoopPoint()
        XCTAssertEqual(player.loopStartMs, 10_200)
        XCTAssertEqual(player.loopEndMs, 20_000)
        XCTAssertTrue(player.loopActive)

        // Reaching loopEndMs wraps back to loopStartMs.
        engine.positionMs = 20_100
        player.tick()
        XCTAssertEqual(player.positionMs, 10_200)
        XCTAssertEqual(engine.positionMs, 10_200)

        // Third press clears loop.
        player.markLoopPoint()
        XCTAssertFalse(player.loopActive)
        XCTAssertEqual(player.loopStartMs, -1)
        XCTAssertEqual(player.loopEndMs, -1)

        // Track change also clears loop.
        engine.positionMs = 5_000
        player.tick()
        player.markLoopPoint()
        engine.positionMs = 15_000
        player.tick()
        player.markLoopPoint()
        XCTAssertTrue(player.loopActive)
        player.skipForward()
        XCTAssertFalse(player.loopActive)
    }

    func testExactPositionMsExtrapolatesAtPlaybackTempo() async {
        var clock = Date(timeIntervalSince1970: 10_000)
        let (player, engine, _) = makePlayer(now: { clock })
        player.autoplay = false
        player.play([tracks[0]])
        await player.waitForLoad()

        engine.positionMs = 5_000
        player.tick()
        XCTAssertEqual(player.exactPositionMs(), 5_000, accuracy: 1.0)

        clock = clock.addingTimeInterval(0.4)
        XCTAssertEqual(player.exactPositionMs(), 5_400, accuracy: 1.0)

        player.setPlaybackTempo(1.5)
        clock = clock.addingTimeInterval(0.4)
        XCTAssertEqual(player.exactPositionMs(), 6_000, accuracy: 1.0)

        // Paused does not extrapolate.
        player.pause()
        clock = clock.addingTimeInterval(2.0)
        XCTAssertEqual(player.exactPositionMs(), Double(player.positionMs), accuracy: 1.0)
    }

    func testVolumeMuteAndSettingsPersistence() {
        let settings = Settings(directory: directory)
        settings.volume = 0.7
        let (player, engine, _) = makePlayer(settings: settings)
        XCTAssertEqual(player.volume, 0.7, accuracy: 0.001)
        XCTAssertEqual(engine.volume, 0.7, accuracy: 0.001)

        player.adjustVolume(0.15)
        XCTAssertEqual(player.volume, 0.85, accuracy: 0.001)
        XCTAssertEqual(settings.volume, 0.85, accuracy: 0.001)

        player.toggleMute()
        XCTAssertEqual(player.volume, 0.0, accuracy: 0.001)
        player.toggleMute()
        XCTAssertEqual(player.volume, 0.85, accuracy: 0.001)

        player.setVolume(.nan)
        XCTAssertEqual(player.volume, 0.85, accuracy: 0.001)
        player.setVolume(2.0)
        XCTAssertEqual(player.volume, 1.0, accuracy: 0.001)
    }

    func testSleepTimerIntegrationParksNextSongAtEnd() async {
        let (player, engine, _) = makePlayer()
        player.autoplay = false
        player.play(Array(tracks.prefix(3)))
        await player.waitForLoad()

        player.sleepTimer.startAfterSongs(2, fade: .none)
        XCTAssertTrue(player.sleepTimer.running)
        XCTAssertEqual(player.sleepTimer.songsLeft, 2)

        // Song 1 ends -> advances and plays song 2 with 1 song left.
        await finish(player, engine)
        XCTAssertEqual(player.current?.id, tracks[1].id)
        XCTAssertEqual(player.state, .playing)
        XCTAssertEqual(player.sleepTimer.songsLeft, 1)

        // Song 2 ends -> timer stops and cues song 3 parked (paused at 0).
        await finish(player, engine)
        XCTAssertFalse(player.sleepTimer.running)
        XCTAssertEqual(player.current?.id, tracks[2].id)
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.positionMs, 0)
    }

    func testCrossfadeTriggerRespectsSameAlbumAndAutomix() async {
        let settings = Settings(directory: directory)
        settings.crossfadeEnabled = true
        settings.crossfadeDurationSeconds = 5
        settings.crossfadeWithinAlbums = false
        let (player, engine, _) = makePlayer(settings: settings)
        player.autoplay = false

        // Tracks 0 and 1 share album alb-0 -> no crossfade when crossfadeWithinAlbums == false.
        player.play([tracks[0], tracks[1], tracks[3]]) // tracks[3] is in alb-1
        await player.waitForLoad()
        engine.positionMs = 176_000 // within 5s + 1.5s lead of 180s
        player.tick()
        XCTAssertEqual(player.current?.id, tracks[0].id)
        XCTAssertEqual(player.crossfadeMs, 0)

        // Move to track 1 -> next is track 3 (different album) -> triggers 5000ms crossfade!
        player.skipForward()
        await player.waitForLoad()
        engine.positionMs = 174_000 // >= 180_000 - 5_000 - 1_500 = 173_500
        player.tick()
        await player.waitForLoad()
        XCTAssertEqual(player.current?.id, tracks[3].id)
        XCTAssertEqual(player.crossfadeMs, 5_000)
        XCTAssertEqual(engine.crossfades.last, 5_000)
    }

    func testOnListenReportsAccumulatedPlayingTimeExcludingPauses() async {
        var clock = Date(timeIntervalSince1970: 20_000)
        let (player, _, _) = makePlayer(now: { clock })
        player.autoplay = false
        var listens: [Listen] = []
        player.onListen = { listens.append($0) }

        player.play([tracks[0], tracks[1]], from: PlayContext(id: "playlist:p1", name: "P1"))
        await player.waitForLoad()
        clock = clock.addingTimeInterval(12)
        player.pause()
        clock = clock.addingTimeInterval(30) // paused time must not count
        player.resume()
        clock = clock.addingTimeInterval(8)
        player.skipForward()
        await player.waitForLoad()

        XCTAssertEqual(listens.count, 1)
        XCTAssertEqual(listens[0].track.id, tracks[0].id)
        XCTAssertEqual(listens[0].listenedMs, 20_000)
        XCTAssertEqual(listens[0].context, "playlist:p1")

        clock = clock.addingTimeInterval(35)
        player.pause()
        player.flushListen()
        XCTAssertEqual(listens.count, 2)
        XCTAssertEqual(listens[1].track.id, tracks[1].id)
        XCTAssertEqual(listens[1].listenedMs, 35_000)
    }

    func testGoingToTheBackgroundLosesNothingOfASong() async {
        var clock = Date(timeIntervalSince1970: 20_000)
        let (player, _, _) = makePlayer(now: { clock })
        player.autoplay = false
        var listens: [Listen] = []
        player.onListen = { listens.append($0) }
        player.play([tracks[0], tracks[1]])
        await player.waitForLoad()

        // locked while it plays
        clock = clock.addingTimeInterval(20)
        player.flushListen()
        clock = clock.addingTimeInterval(20)
        XCTAssertTrue(listens.isEmpty)
        XCTAssertEqual(player.currentListen?.listenedMs, 40_000)

        // paused, left, and taken up again
        player.pause()
        player.flushListen()
        player.flushListen()
        XCTAssertEqual(listens.map(\.listenedMs), [40_000])
        clock = clock.addingTimeInterval(600)
        player.resume()
        clock = clock.addingTimeInterval(50)
        XCTAssertEqual(player.currentListen?.listenedMs, 90_000)
        XCTAssertEqual(player.currentListen?.startedAt, Date(timeIntervalSince1970: 20_000))
        player.skipForward()
        XCTAssertEqual(listens.map(\.listenedMs), [40_000, 50_000])
        XCTAssertEqual(listens.last?.startedAt, Date(timeIntervalSince1970: 20_640))
    }

    func testLongSongResumePersistsAndForgetsOnRestartOrCompletion() async {
        let settings = Settings(directory: directory)
        settings.resumeLongSongs = true
        let longTrack = Track(id: "mix-1", title: "Live Set", artist: "DJ", durationMs: 3_600_000, source: .youtube("mix1"))

        let (player, engine, _) = makePlayer(settings: settings)
        player.autoplay = false
        player.play([longTrack, tracks[0]])
        await player.waitForLoad()
        engine.positionMs = 600_000
        player.tick()
        player.skipForward()
        await player.waitForLoad()

        // New Player instance resumes mix-1 at 600_000 ms.
        let engine2 = MockPlaybackEngine()
        let (player2, _, _) = makePlayer(engine: engine2, settings: settings)
        player2.autoplay = false
        var resumedAt: Int?
        player2.onLongSongResumed = { resumedAt = $0 }
        player2.play([longTrack])
        await player2.waitForLoad()
        XCTAssertEqual(resumedAt, 600_000)
        XCTAssertEqual(engine2.starts.last, 600_000)

        // Completing the song forgets its saved position.
        await finish(player2, engine2)
        let engine3 = MockPlaybackEngine()
        let (player3, _, _) = makePlayer(engine: engine3, settings: settings)
        player3.autoplay = false
        player3.play([longTrack])
        await player3.waitForLoad()
        XCTAssertEqual(engine3.starts.last, 0)
    }

    func testWhatPlayedLastComesBackPausedWhereItWas() async throws {
        let settings = Settings(directory: directory)
        let (player, engine, _) = makePlayer(settings: settings)
        player.autoplay = false
        player.restorePlaybackState()
        XCTAssertNil(player.current)
        player.play(Array(tracks.prefix(4)), at: 1, shuffle: false, from: PlayContext(id: "album:x", name: "Album"))
        await player.waitForLoad()
        player.skipForward()
        await player.waitForLoad()
        player.cycleRepeatMode()
        player.addToQueue(tracks[0])
        engine.durationMs = 200_000
        engine.positionMs = 61_000
        player.tick()
        player.savePlaybackState()

        let again = MockPlaybackEngine()
        let radio = MockRadio(pool: tracks)
        let (next, _, _) = makePlayer(engine: again, radio: radio, settings: settings)
        XCTAssertNil(next.current)
        var changes = 0
        next.onTrackChange { changes += 1 }
        next.restorePlaybackState()
        XCTAssertEqual(next.current, tracks[2])
        XCTAssertEqual(next.state, .paused)
        XCTAssertEqual(next.positionMs, 61_000)
        XCTAssertEqual(next.exactPositionMs(), 61_000)
        XCTAssertEqual(next.durationMs, 200_000)
        XCTAssertEqual(next.upNext, player.upNext)
        XCTAssertEqual(next.upNext.map(\.manual), [true, false])
        XCTAssertEqual(next.previouslyPlayed, player.previouslyPlayed)
        XCTAssertEqual(next.repeatMode, .all)
        XCTAssertEqual(next.playingCollection, "album:x")
        XCTAssertEqual(next.playingCollectionName, "Album")
        await settle(next)
        XCTAssertEqual(again.loaded, [], "nothing is loaded before it is played")
        XCTAssertEqual(changes, 0)

        // a song queued now has an ID of its own
        next.playNext(tracks[4])
        XCTAssertEqual(Set(next.upNext.map(\.id)).count, next.upNext.count)
        next.togglePlayback()
        await next.waitForLoad()
        XCTAssertEqual(again.loaded, [tracks[2].id])
        XCTAssertEqual(again.starts, [61_000])
        XCTAssertEqual(next.state, .playing)
        XCTAssertEqual(changes, 1)
    }

    func testAKeptPositionIsOfItsSongAndABrokenStateIsNone() async throws {
        let (player, engine, _) = makePlayer()
        player.autoplay = false
        player.restorePlaybackState()
        player.play(Array(tracks.prefix(3)))
        await player.waitForLoad()
        engine.positionMs = 50_000
        player.tick()
        player.savePlaybackState()
        let positionFile = directory.appendingPathComponent("playback-position.json")
        let stateFile = directory.appendingPathComponent("playback-state.json")
        let old = try Data(contentsOf: positionFile)
        player.skipForward()
        await player.waitForLoad()
        player.savePlaybackState()
        // the app ended between the two files
        try old.write(to: positionFile)
        let (other, _, _) = makePlayer()
        other.restorePlaybackState()
        XCTAssertEqual(other.current?.id, tracks[1].id)
        XCTAssertEqual(other.positionMs, 0)

        try Data("{\"version\":1}".utf8).write(to: stateFile)
        let (none, _, _) = makePlayer()
        none.restorePlaybackState()
        XCTAssertNil(none.current)
        XCTAssertEqual(none.state, .idle)
    }

    func testAQueueBeyondMeasureIsKeptAroundTheSong() throws {
        var queue = PlayQueue(randomSeed: 3)
        queue.start((0 ..< 5000).map { "t\($0)" }, at: 3000, shuffle: false)
        let saved = try XCTUnwrap(queue.saved)
        XCTAssertEqual(saved.context.count, PlayQueue.savedLimit)
        XCTAssertTrue(saved.context.contains { $0.track == "t3000" })
        var restored = PlayQueue(randomSeed: 4)
        XCTAssertTrue(restored.restore(saved, known: saved.trackIDs.subtracting(["t3001"])))
        XCTAssertEqual(restored.current, queue.current)
        XCTAssertEqual(restored.upNext.first?.trackID, "t3002")
        XCTAssertFalse(restored.restore(saved, known: ["t1"]))
        // shuffled and back, the chosen order goes on from the song
        restored.setShuffle(true)
        restored.setShuffle(false)
        XCTAssertEqual(restored.upNext.first?.trackID, "t3002")
    }

    func testSpectrumDelegationAndStreamFormatAndArtworkUpgrade() async {
        let (player, engine, _) = makePlayer()
        engine.streamInfoByTrack[tracks[0].id] = LoadedStreamInfo(
            format: "Opus · 135 kbps · 48 kHz · itag 251",
            artworkURL: "https://lh3.googleusercontent.com/hires=w1200-h1200"
        )
        player.setSpectrumEnabled(true)
        XCTAssertTrue(engine.spectrumEnabled)
        let levels = player.spectrumLevels()
        XCTAssertEqual(levels.count, 48)
        XCTAssertEqual(levels[24], 0.5, accuracy: 0.001)

        player.play([tracks[0]])
        await player.waitForLoad()
        XCTAssertEqual(player.streamFormat, "Opus · 135 kbps · 48 kHz · itag 251")
        XCTAssertEqual(player.current?.artworkURL, "https://lh3.googleusercontent.com/hires=w1200-h1200")
    }

    // MARK: Autoplay radio paging & library shuffle mode

    private func makeCatalogPlayer(
        catalog: FakeCatalog,
        settings: Settings? = nil
    ) -> (Player, MockPlaybackEngine) {
        let engine = MockPlaybackEngine()
        let player = Player(
            engine: engine,
            catalog: catalog,
            settings: settings,
            directory: directory,
            queue: PlayQueue(randomSeed: 7),
            autoTickSleepTimer: false,
            sleep: { _ in await Task.yield() }
        )
        return (player, engine)
    }

    func testRadioAutoplayPreservesSeedAndContinuationAcrossRefills() async {
        let catalog = FakeCatalog()
        catalog.setRadioPage([tracks[1], tracks[2]], continuation: "c1", for: tracks[0].id, cursor: nil)
        catalog.setRadioPage([tracks[3], tracks[4]], continuation: "c2", for: tracks[0].id, cursor: "c1")
        catalog.setRadioPage([tracks[5]], continuation: nil, for: tracks[0].id, cursor: "c2")

        let settings = Settings(directory: directory)
        let (player, engine) = makeCatalogPlayer(catalog: catalog, settings: settings)
        XCTAssertEqual(player.autoplayMode, .radio)

        player.play([tracks[0]])
        await settle(player)
        XCTAssertEqual(player.upNext.map(\.track.id), [tracks[1].id, tracks[2].id])
        XCTAssertEqual(catalog.radioPageRequests.count, 1)
        XCTAssertEqual(catalog.radioPageRequests[0].trackID, tracks[0].id)
        XCTAssertNil(catalog.radioPageRequests[0].continuation)

        // Advancing to track-1 drops upcoming to 1 (< 2) -> continues from track-0 + "c1" without seed drift.
        await finish(player, engine)
        await player.waitForRefill()
        XCTAssertEqual(player.current?.id, tracks[1].id)
        XCTAssertEqual(player.upNext.map(\.track.id), [tracks[2].id, tracks[3].id, tracks[4].id])
        XCTAssertEqual(catalog.radioPageRequests.count, 2)
        XCTAssertEqual(catalog.radioPageRequests[1].trackID, tracks[0].id)
        XCTAssertEqual(catalog.radioPageRequests[1].continuation, "c1")

        // Advance through track-2 to track-3 -> upcoming drops to [track-4] -> continues from track-0 + "c2".
        await finish(player, engine)
        await finish(player, engine)
        await player.waitForRefill()
        XCTAssertEqual(player.current?.id, tracks[3].id)
        XCTAssertEqual(player.upNext.map(\.track.id), [tracks[4].id, tracks[5].id])
        XCTAssertEqual(catalog.radioPageRequests.count, 3)
        XCTAssertEqual(catalog.radioPageRequests[2].trackID, tracks[0].id)
        XCTAssertEqual(catalog.radioPageRequests[2].continuation, "c2")
    }

    func testRadioAutoplayResetsOnManualPlayModeSwitchAndAutoplayOff() async {
        let catalog = FakeCatalog()
        catalog.setRadioPage([tracks[1], tracks[2]], continuation: "c1", for: tracks[0].id, cursor: nil)
        catalog.setRadioPage([tracks[7], tracks[8]], continuation: "s1", for: tracks[6].id, cursor: nil)

        let settings = Settings(directory: directory)
        let (player, _) = makeCatalogPlayer(catalog: catalog, settings: settings)
        player.autoplayLibrarySnapshot = {
            AutoplayLibrarySnapshot(recommendedSongs: [self.tracks[10], self.tracks[11]])
        }

        player.play([tracks[0]])
        await settle(player)
        XCTAssertEqual(catalog.radioPageRequests.last?.trackID, tracks[0].id)
        XCTAssertNil(catalog.radioPageRequests.last?.continuation)

        // Manual play replacement resets seed & continuation cleanly.
        player.play([tracks[6]])
        await settle(player)
        XCTAssertEqual(catalog.radioPageRequests.last?.trackID, tracks[6].id)
        XCTAssertNil(catalog.radioPageRequests.last?.continuation)
        XCTAssertEqual(player.upNext.map(\.track.id), [tracks[7].id, tracks[8].id])

        // Turning autoplay off discards autoplay suggestions and resets radio continuation.
        player.autoplay = false
        XCTAssertTrue(player.upNext.isEmpty)
        player.autoplay = true
        await player.waitForRefill()
        XCTAssertEqual(catalog.radioPageRequests.last?.trackID, tracks[6].id)
        XCTAssertNil(catalog.radioPageRequests.last?.continuation)

        // Switching mode via Settings discards radio suggestions and refills from library.
        settings.youtubeAutoplayMode = .library
        player.syncSettings()
        await player.waitForRefill()
        XCTAssertEqual(player.autoplayMode, .library)
        XCTAssertEqual(Set(player.upNext.map(\.track.id)), Set([tracks[10].id, tracks[11].id]))

        // Switching back to radio discards library suggestions and starts a fresh radio chain.
        let beforeSwitch = catalog.radioPageRequests.count
        settings.youtubeAutoplayMode = .radio
        player.syncSettings()
        await player.waitForRefill()
        XCTAssertEqual(catalog.radioPageRequests.count, beforeSwitch + 1)
        XCTAssertEqual(catalog.radioPageRequests.last?.trackID, tracks[6].id)
        XCTAssertNil(catalog.radioPageRequests.last?.continuation)
    }

    func testRadioAutoplayFiltersDuplicatesDislikedAndFollowsUpToThreeEmptyPages() async {
        let catalog = FakeCatalog()
        // Page 1 returns tracks[1], tracks[2] + cursor "c1".
        catalog.setRadioPage([tracks[1], tracks[2]], continuation: "c1", for: tracks[0].id, cursor: nil)
        // Refill 2: "c1" and "c2" yield only already-heard duplicates, "c3" yields a dup + disliked + fresh track-3.
        catalog.setRadioPage([tracks[0], tracks[1], tracks[2]], continuation: "c2", for: tracks[0].id, cursor: "c1")
        catalog.setRadioPage([tracks[1], tracks[2]], continuation: "c3", for: tracks[0].id, cursor: "c2")
        catalog.setRadioPage([tracks[3], tracks[3], tracks[4]], continuation: "c4", for: tracks[0].id, cursor: "c3")
        // Refill 3: 4 empty pages in a row — must stop after 3 pages ("c4", "c5", "c6") and never fetch "c7".
        catalog.setRadioPage([tracks[1]], continuation: "c5", for: tracks[0].id, cursor: "c4")
        catalog.setRadioPage([tracks[2]], continuation: "c6", for: tracks[0].id, cursor: "c5")
        catalog.setRadioPage([tracks[3]], continuation: "c7", for: tracks[0].id, cursor: "c6")
        catalog.setRadioPage([tracks[9]], continuation: nil, for: tracks[0].id, cursor: "c7")

        let (player, engine) = makeCatalogPlayer(catalog: catalog)
        player.isDisliked = { $0.id == self.tracks[4].id }

        player.play([tracks[0]])
        await settle(player)
        XCTAssertEqual(player.upNext.map(\.track.id), [tracks[1].id, tracks[2].id])

        // Advance to tracks[1] -> upcoming has [tracks[2]] -> follows c1 -> c2 -> c3 and lands tracks[3] only.
        await finish(player, engine)
        await player.waitForRefill()
        XCTAssertEqual(player.upNext.map(\.track.id), [tracks[2].id, tracks[3].id])
        XCTAssertEqual(
            catalog.radioPageRequests.map(\.continuation),
            [nil, "c1", "c2", "c3"]
        )

        // Advance to tracks[2] -> upcoming has [tracks[3]] -> follows at most 3 empty pages (c4, c5, c6).
        await finish(player, engine)
        await player.waitForRefill()
        XCTAssertEqual(
            catalog.radioPageRequests.map(\.continuation),
            [nil, "c1", "c2", "c3", "c4", "c5", "c6"]
        )
        XCTAssertEqual(player.upNext.map(\.track.id), [tracks[3].id])
    }

    func testRadioAutoplayReseedsWhenContinuationExhaustsAndFallsBackOnFailure() async {
        let catalog = FakeCatalog()
        // tracks[0] exhausts after a single track with continuation == nil.
        catalog.setRadioPage([tracks[1]], continuation: nil, for: tracks[0].id, cursor: nil)
        // Re-seeding from tracks[1] yields fresh tracks.
        catalog.setRadioPage([tracks[2], tracks[3]], continuation: "r1", for: tracks[1].id, cursor: nil)

        let (player, engine) = makeCatalogPlayer(catalog: catalog)
        player.play([tracks[0]])
        await settle(player)
        XCTAssertEqual(player.upNext.map(\.track.id), [tracks[1].id])

        await finish(player, engine)
        await player.waitForRefill()
        XCTAssertEqual(player.current?.id, tracks[1].id)
        XCTAssertEqual(player.upNext.map(\.track.id), [tracks[2].id, tracks[3].id])
        XCTAssertEqual(catalog.radioPageRequests.count, 2)
        XCTAssertEqual(catalog.radioPageRequests[0].trackID, tracks[0].id)
        XCTAssertEqual(catalog.radioPageRequests[1].trackID, tracks[1].id)
        XCTAssertNil(catalog.radioPageRequests[1].continuation)

        // When radio fails, fall back cleanly to the library snapshot pool.
        catalog.failure = .unreachable
        player.autoplayLibrarySnapshot = {
            AutoplayLibrarySnapshot(recommendedSongs: [self.tracks[12], self.tracks[13]])
        }
        player.play([tracks[9]])
        await settle(player)
        XCTAssertEqual(Set(player.upNext.map(\.track.id)), Set([tracks[12].id, tracks[13].id]))
    }

    func testLibraryAutoplayModeExcludesDuplicatesSpreadsArtistsAndReplenishes() async {
        let settings = Settings(directory: directory)
        settings.youtubeAutoplayMode = .library
        let catalog = FakeCatalog()
        let (player, _) = makeCatalogPlayer(catalog: catalog, settings: settings)
        XCTAssertEqual(player.autoplayMode, .library)

        // Build tracks across 3 distinct artists (4 per artist) plus duplicates/disliked/recent.
        func makeTrack(_ id: String, artist: String) -> Track {
            Track(id: id, title: id, artist: artist, durationMs: 180_000, source: .youtube(id))
        }
        let seed = makeTrack("seed-a", artist: "Alpha")
        let poolA = (1 ... 4).map { makeTrack("a-\($0)", artist: "Alpha") }
        let poolB = (1 ... 4).map { makeTrack("b-\($0)", artist: "Beta") }
        let poolC = (1 ... 4).map { makeTrack("c-\($0)", artist: "Gamma") }
        let disliked = makeTrack("bad-1", artist: "Delta")
        let recent = makeTrack("recent-1", artist: "Epsilon")

        player.isDisliked = { $0.id == disliked.id }
        player.autoplayLibrarySnapshot = {
            AutoplayLibrarySnapshot(
                recommendedSongs: poolA + poolB + [seed, disliked],
                likedSongs: poolC + [poolB[0]],
                savedSongs: [],
                recentHistory: [recent],
                historyPaused: false
            )
        }

        player.play([seed])
        await settle(player)
        let queued = player.upNext.map(\.track)
        XCTAssertEqual(queued.count, 6)
        XCTAssertEqual(Set(queued.map(\.id)).count, 6, "no duplicates in batch")
        XCTAssertFalse(queued.contains { $0.id == seed.id })
        XCTAssertFalse(queued.contains { $0.id == disliked.id })
        XCTAssertFalse(queued.contains { $0.id == recent.id })
        XCTAssertNotEqual(queued.first?.artist, seed.artist, "avoids repeating current artist immediately")
        for i in 1 ..< queued.count {
            XCTAssertNotEqual(queued[i].artist, queued[i - 1].artist, "avoids consecutive same-artist tracks")
        }

        // Empty in-memory snapshot triggers catalog replenishment.
        var replenishCalls = 0
        player.autoplayLibrarySnapshot = { AutoplayLibrarySnapshot() }
        player.autoplayLibraryReplenish = { tried in
            replenishCalls += 1
            guard !tried.contains("playlist:p1") else { return nil }
            return ("playlist:p1", [makeTrack("rep-1", artist: "Zeta"), makeTrack("rep-2", artist: "Eta")])
        }
        player.play([makeTrack("seed-z", artist: "Theta")])
        await settle(player)
        XCTAssertEqual(replenishCalls, 1)
        XCTAssertEqual(Set(player.upNext.map(\.track.id)), Set(["rep-1", "rep-2"]))
    }
}
