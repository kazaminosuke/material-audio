// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

@MainActor
final class FakeEngine: PlaybackEngine {
    var loaded: [String] = []
    var starts: [Int] = []
    var preloaded: String?
    var quality = AppSettings.Quality.automatic
    var playing = false
    var positionMs = 0
    var ended = false
    var broken: PlaybackProblem?
    /// by track ID: what loading it says
    var refusing: [String: PlaybackProblem] = [:]
    /// taken one per load before anything else
    var failuresAhead: [PlaybackProblem] = []
    var loadDelayMs = 0
    private var generation = 0

    func load(_ track: Track, startMs: Int) async throws {
        generation += 1
        let ticket = generation
        if loadDelayMs > 0 { try await Task.sleep(for: .milliseconds(loadDelayMs)) }
        guard ticket == generation else { throw PlaybackProblem.superseded }
        if !failuresAhead.isEmpty { throw failuresAhead.removeFirst() }
        if let problem = refusing[track.id] { throw problem }
        loaded.append(track.id)
        starts.append(startMs)
        positionMs = startMs
        ended = false
        broken = nil
        playing = true
    }
    func pause() { generation += 1; playing = false }
    func resume() throws { playing = true }
    func seek(ms: Int) { positionMs = ms }
    func stop() { pause() }
    func status() -> EngineStatus {
        EngineStatus(positionMs: positionMs, ended: ended, problem: broken)
    }
    func preload(_ track: Track?) { preloaded = track?.id }
    func qualityChanged(_ quality: AppSettings.Quality) { self.quality = quality }
}

final class FakeSession: SessionHost, @unchecked Sendable {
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

final class MemorySecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var _failing = false
    /// The Keychain refuses, as before the first unlock.
    var failing: Bool {
        get { lock.withLock { _failing } }
        set { lock.withLock { _failing = newValue } }
    }
    private func check() throws { if failing { throw CocoaError(.fileReadNoPermission) } }
    func read() throws -> Data? { try check(); return lock.withLock { data } }
    func write(_ data: Data) throws { try check(); lock.withLock { self.data = data } }
    func delete() throws { lock.withLock { data = nil } }
}

struct FakeAligner: RemoteLyricsAligner {
    var handler: @Sendable (AlignRequest) async throws -> AlignResult
    func align(_ request: AlignRequest, endpoint: AlignEndpoint,
               progress: @escaping @Sendable (Double) -> Void) async throws -> AlignResult {
        progress(0.5)
        return try await handler(request)
    }
    func session(endpoint: AlignEndpoint) async throws -> YouTubeSession {
        YouTubeSession(cookies: ["SAPISID": "from-pc"], userAgent: "Test/1234567")
    }
}

struct ShortExtractor: AudioExtractor {
    func pcm16kMono(for track: Track, file: URL?) async throws -> Data { Data(count: 320) }
}

/// Words timed one second apart, as a PC would answer.
func timedReply(_ request: AlignRequest) -> AlignResult {
    let lines = request.lines.enumerated().map { index, text in
        LyricLine(startMs: 1000 + index * 1000, endMs: 1900 + index * 1000, text: text,
                  words: [LyricWord(startMs: 1000 + index * 1000, endMs: 1500 + index * 1000, at: 0, length: 1),
                          LyricWord(startMs: 1500 + index * 1000, endMs: 1900 + index * 1000, at: 1, length: 1)])
    }
    return AlignResult(lyrics: Lyrics(lines: lines, timing: .word), model: "fake")
}

func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ma-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Let the player run its load and everything it set off.
@MainActor
func settle(_ rig: Rig) async {
    await rig.model.player.waitForLoad()
    await rig.model.waitForLyrics()
    await rig.model.player.waitForRefill()
}

/// Make the song playing end, as the engine would report it.
@MainActor
func finish(_ rig: Rig) async {
    rig.engine.ended = true
    rig.model.player.tick()
    await rig.model.player.waitForLoad()
}

@MainActor
struct Rig {
    let directory = temporaryDirectory()
    let catalog = FakeCatalog()
    let engine = FakeEngine()
    let session = FakeSession()
    let secrets: MemorySecrets
    let model: AppModel

    init(aligner: FakeAligner = FakeAligner(handler: { timedReply($0) }), paired: Bool = true,
         directory: URL? = nil, secrets: MemorySecrets = MemorySecrets()) {
        self.secrets = secrets
        let endpoint: AlignEndpoint? = paired
            ? AlignEndpoint(host: "192.168.0.2", port: 24864, secret: Data(count: 16)) : nil
        model = AppModel(directory: directory ?? self.directory, catalog: catalog, engine: engine,
                         session: session, secrets: secrets, aligner: aligner, extractor: ShortExtractor(),
                         endpoint: { endpoint }, queue: PlayQueue(randomSeed: 7), searchDelayMs: 0,
                         retrySleep: { _ in await Task.yield() })
    }

    var all: [Track] { catalog.albums.flatMap(\.tracks) }
}
