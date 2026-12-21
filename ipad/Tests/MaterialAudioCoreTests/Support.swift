// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

@MainActor
final class FakeEngine: PlaybackEngine {
    var loaded: [String] = []
    var playing = false
    var positionMs = 0
    var unreadable = Set<String>()
    var endHandlers: [() -> Void] = []

    func load(_ track: Track, onEnd: @escaping () -> Void) throws {
        if unreadable.contains(track.id) { throw CocoaError(.fileReadCorruptFile) }
        loaded.append(track.id)
        playing = false
        positionMs = 0
        endHandlers.append(onEnd)
    }
    func play() throws { playing = true }
    func pause() { playing = false }
    func seek(ms: Int) { positionMs = ms }
    func stop() { playing = false }
    func finish() { endHandlers.last?() }
}

struct FakeAligner: RemoteLyricsAligner {
    var handler: @Sendable (AlignRequest) async throws -> AlignResult
    func align(_ request: AlignRequest, endpoint: AlignEndpoint,
               progress: @escaping @Sendable (Double) -> Void) async throws -> AlignResult {
        progress(0.5)
        return try await handler(request)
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

@MainActor
struct Rig {
    let directory = temporaryDirectory()
    let catalog = DemoCatalog()
    let engine = FakeEngine()
    let model: AppModel

    init(aligner: FakeAligner = FakeAligner(handler: { timedReply($0) }), paired: Bool = true,
         directory: URL? = nil) {
        let endpoint: AlignEndpoint? = paired
            ? AlignEndpoint(host: "192.168.0.2", port: 24864, secret: Data(count: 16)) : nil
        model = AppModel(directory: directory ?? self.directory, catalog: catalog, engine: engine,
                         aligner: aligner, extractor: ShortExtractor(), endpoint: { endpoint },
                         queue: PlayQueue(randomSeed: 7))
    }

    var all: [Track] { catalog.albums.flatMap(\.tracks) }
}
