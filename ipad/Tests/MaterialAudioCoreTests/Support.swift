// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

@MainActor
final class SupportFakeEngine: PlaybackEngine {
    var loaded: [String] = []
    var starts: [Int] = []
    var preloaded: String?
    var quality = AudioQuality.auto
    var playing = false
    var positionMs = 0
    var durationMs = 180_000
    var ended = false
    var broken: PlaybackProblem?
    var refusing: [String: PlaybackProblem] = [:]
    var failuresAhead: [PlaybackProblem] = []
    var volume: Float = 1.0
    var skipSilence = false
    var automix = false
    var normalizeVolume = false
    var spectrumEnabled = false
    private var generation = 0

    func load(_ track: Track, startMs: Int, crossfadeMs: Int) async throws -> LoadedStreamInfo {
        generation += 1
        let ticket = generation
        guard ticket == generation else { throw PlaybackProblem.superseded }
        if !failuresAhead.isEmpty { throw failuresAhead.removeFirst() }
        if let problem = refusing[track.id] { throw problem }
        loaded.append(track.id)
        starts.append(startMs)
        positionMs = startMs
        durationMs = track.durationMs > 0 ? track.durationMs : 180_000
        ended = false
        broken = nil
        playing = true
        return LoadedStreamInfo(format: "Opus 160 kbps", artworkURL: track.artworkURL)
    }

    func pause() { generation += 1; playing = false }
    func resume() throws { playing = true }
    func seek(ms: Int) { positionMs = ms }
    func stop() { pause() }
    func status() -> EngineStatus {
        EngineStatus(positionMs: positionMs, durationMs: durationMs, ended: ended, problem: broken)
    }
    func clockPositionMs() -> Double? { Double(positionMs) }
    func preload(_ track: Track?) { preloaded = track?.id }
    func qualityChanged(_ quality: AudioQuality) { self.quality = quality }
    func setVolume(_ volume: Float) { self.volume = volume }
    func setSkipSilence(_ enabled: Bool) { skipSilence = enabled }
    func setAutomix(_ wanted: Bool) { automix = wanted }
    func setVolumeNormalization(_ enabled: Bool) { normalizeVolume = enabled }
    func setReplayGain(preferAlbum: Bool, preampDb: Float, untaggedDb: Float) {}
    func lastSoundMs() -> Int { 0 }
    func setSpectrumEnabled(_ enabled: Bool) { spectrumEnabled = enabled }
    func spectrumLevels() -> [Float] { Array(repeating: 0, count: 48) }
}

final class SupportFakeSession: SessionHost, @unchecked Sendable {
    private let lock = NSLock()
    private var _sessions: [String] = []
    private var _failure: CatalogError?
    var sessions: [String] { lock.withLock { _sessions } }
    var failure: CatalogError? {
        get { lock.withLock { _failure } }
        set { lock.withLock { _failure = newValue } }
    }
    func setSession(_ json: String) async throws {
        if let failure, !json.isEmpty { throw failure }
        lock.withLock { _sessions.append(json) }
    }
}

final class SupportMemorySecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    func read() throws -> Data? { lock.withLock { data } }
    func write(_ data: Data) throws { lock.withLock { self.data = data } }
    func delete() throws { lock.withLock { data = nil } }
}

final class SupportMemoryPairing: PairingSource, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: AlignEndpoint?
    init(_ endpoint: AlignEndpoint? = nil) { self.stored = endpoint }
    func set(_ endpoint: AlignEndpoint?) { lock.withLock { stored = endpoint } }
    func endpoint() async throws -> AlignEndpoint? { lock.withLock { stored } }
    func forget() async throws { lock.withLock { stored = nil } }
}

struct SupportFakeAligner: RemoteLyricsAligner {
    func align(_ request: AlignRequest, endpoint: AlignEndpoint, waiting: @escaping @Sendable () -> Void,
               progress: @escaping @Sendable (Double) -> Void) async throws -> AlignResult {
        progress(1.0)
        let lines = request.lines.enumerated().map { index, text in
            LyricLine(startMs: 1000 + index * 1000, endMs: 1900 + index * 1000, text: text)
        }
        return AlignResult(lyrics: Lyrics(lines: lines, timing: .line), model: "fake")
    }
    func session(endpoint: AlignEndpoint, waiting: @escaping @Sendable () -> Void) async throws -> YouTubeSession {
        YouTubeSession(cookies: ["SAPISID": "from-pc"], userAgent: "Test/1234567")
    }
}

struct SupportFakeAudioSource: TimingAudioSource {
    func pcm16kMono(for track: Track, file: URL?) async throws -> Data { Data(count: 320) }
}

final class SupportFakeAnalysisSource: AnalysisSource {
    func setAnalysis(waveform: Bool, tempo: Bool) {}
    func analysisJSON() -> String? { nil }
}

struct SupportFakeLyricsProvider: LyricsProviderClient {
    func youtubeLyrics(videoID: String) async throws -> String {
        #"{"timed":false,"source":"YouTube Music","lines":[{"text":"君の声"},{"text":"聞こえる"}]}"#
    }
    func externalLyrics(query: ExternalLyricsQuery) async throws -> String { #"{}"# }
    func lyricsCandidates(query: ExternalLyricsQuery) async throws -> String { #"{"candidates":[]}"# }
}

@MainActor
final class AppModelIntegrationTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ma-app-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeModel(paired: Bool = true) -> (AppModel, SupportFakeEngine, FakeCatalog, SupportMemoryPairing) {
        let catalog = FakeCatalog()
        let engine = SupportFakeEngine()
        let session = SupportFakeSession()
        let secrets = SupportMemorySecrets()
        let pairing = SupportMemoryPairing(
            paired ? AlignEndpoint(host: "192.168.0.2", port: 24864, secret: Data(count: 16)) : nil
        )
        let model = AppModel(
            directory: directory,
            catalog: catalog,
            engine: engine,
            analysisSource: SupportFakeAnalysisSource(),
            lyricsProvider: SupportFakeLyricsProvider(),
            session: session,
            secrets: secrets,
            aligner: SupportFakeAligner(),
            pairing: pairing,
            audioSource: SupportFakeAudioSource(),
            queue: PlayQueue(randomSeed: 7),
            searchDelayMs: 0,
            suggestionDelayMs: 0,
            autoPollAnalysis: false,
            autoTickSleepTimer: false,
            retrySleep: { _ in await Task.yield() }
        )
        return (model, engine, catalog, pairing)
    }

    func testStartWiresPairingAndLoadsHome() async {
        let (model, _, catalog, _) = makeModel(paired: true)
        await model.start()
        XCTAssertTrue(model.pc.paired)
        XCTAssertEqual(model.pc.name, "192.168.0.2")
        XCTAssertFalse(model.library.signedIn)

        guard let track = catalog.albums.first?.tracks.first else {
            return XCTFail("expected fake catalog tracks")
        }
        model.player.play([track])
        await model.player.waitForLoad()
        await model.lyrics.waitForLoad()
        XCTAssertTrue(model.lyrics.has)
        XCTAssertEqual(model.lyricsTools.place, .pc)
    }

    func testPlaybackWiresListenRecordingToStatsAndHonorsHistoryPause() async {
        let (model, engine, catalog, _) = makeModel(paired: false)
        guard let track = catalog.albums.first?.tracks.first else {
            return XCTFail("expected fake catalog tracks")
        }
        model.player.play([track])
        await model.player.waitForLoad()
        XCTAssertEqual(model.player.current?.id, track.id)

        // Record a listen directly via the player callback and verify Stats receives it.
        model.player.onListen?(Listen(track: track, startedAt: Date(), listenedMs: 45_000, context: "album:a1"))
        XCTAssertEqual(model.stats.historyCount, 1)

        // Pausing history blocks further recording.
        model.historyPause.pauseFor(minutes: 30)
        model.player.onListen?(Listen(track: track, startedAt: Date(), listenedMs: 45_000, context: "album:a1"))
        XCTAssertEqual(model.stats.historyCount, 1)

        // Tempo changes on Sound propagate to Player without throwing.
        model.sound.tempo = 1.25
        engine.positionMs = 5_000
        model.tick()
        XCTAssertEqual(model.player.positionMs, 5_000)
    }

    func testSignOutPausesYouTubePlayback() async {
        let (model, _, catalog, _) = makeModel(paired: false)
        await model.account.signIn(YouTubeSession(cookies: ["SAPISID": "ok"], userAgent: "Test/1234567"))
        XCTAssertTrue(model.account.isSignedIn)
        XCTAssertTrue(model.library.signedIn)

        guard let track = catalog.albums.first?.tracks.first else {
            return XCTFail("expected fake catalog tracks")
        }
        model.player.play([track])
        await model.player.waitForLoad()
        XCTAssertTrue(model.player.playing)

        await model.account.signOut()
        XCTAssertFalse(model.account.isSignedIn)
        XCTAssertFalse(model.library.signedIn)
        XCTAssertEqual(model.player.state, .paused)
    }
}
