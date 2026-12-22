// SPDX-License-Identifier: GPL-3.0-or-later
import CSwiftifyCore
import Foundation

/// The Rust core's audio engine: the same decoding, range reading and seeking
/// as on the PC, with Core Audio underneath on an iPad.
@MainActor
public final class CorePlaybackEngine: PlaybackEngine {
    private let bridge: CoreBridge
    private let file: (String) -> URL
    private var seeking: (target: Int, ticket: Int)?
    private var seekTicket = 0
    private var outputIsStale = false
    private var quality: UInt32 = 0

    public init(bridge: CoreBridge, musicDirectory: URL) {
        self.bridge = bridge
        file = { musicDirectory.appendingPathComponent($0) }
    }

    public func load(_ track: Track, startMs: Int) async throws {
        seeking = nil
        let quality = quality
        if outputIsStale || swiftify_core_audio_output_stalled(bridge.handle) {
            outputIsStale = false
            _ = try? await bridge.call { swiftify_core_restart_audio_output($0, $1) }
            // paused or skipped meanwhile
            try Task.checkCancellation()
        }
        do {
            switch track.source {
            case let .youtube(id):
                _ = try await bridge.call { swiftify_core_youtube_play($0, $1, "youtube:track:" + id, quality) }
            case let .file(name):
                let path = file(name).path
                _ = try await bridge.call { swiftify_core_play_file($0, $1, path) }
            }
        } catch let error as CoreError {
            throw Self.problem(error)
        }
        if startMs > 0 { seek(ms: startMs) }
    }

    static func problem(_ error: CoreError) -> PlaybackProblem {
        if error.isSuperseded { return .superseded }
        switch error.catalogError {
        case .unreachable: return .offline
        case .unavailable: return .unavailable
        case .refused: return .refused
        case .sessionExpired: return .signInRequired
        case .failed: return .failed
        }
    }

    public func pause() { _ = CoreBridge.take(swiftify_core_pause(bridge.handle)) }

    public func resume() throws { try CoreBridge.check(swiftify_core_play(bridge.handle)) }

    public func seek(ms: Int) {
        seekTicket += 1
        let ticket = seekTicket
        let target = max(0, min(ms, Int(Int32.max)))
        seeking = (target, ticket)
        Task { [weak self, bridge] in
            _ = try? await bridge.call { swiftify_core_seek_async($0, $1, UInt32(target)) }
            if self?.seeking?.ticket == ticket { self?.seeking = nil }
        }
    }

    public func stop() {
        seeking = nil
        pause()
    }

    public func status() -> EngineStatus {
        var clock = SwiftifyPlaybackClock()
        guard swiftify_core_playback_clock(bridge.handle, &clock) else { return EngineStatus(positionMs: 0) }
        var status = EngineStatus(positionMs: Int(clock.position_ms), durationMs: Int(clock.duration_ms))
        if let seeking {
            // the clock still shows where the song was
            status.positionMs = seeking.target
            return status
        }
        if clock.flags & UInt32(SWIFTIFY_CLOCK_REFUSED) != 0 {
            status.problem = .refused
        } else if clock.flags & UInt32(SWIFTIFY_CLOCK_INPUT_ERROR) != 0
                    || swiftify_core_audio_output_stalled(bridge.handle) {
            // a reload rebuilds a stalled output
            status.problem = .offline
        } else {
            status.ended = swiftify_core_take_end_of_track(bridge.handle)
        }
        return status
    }

    public func preload(_ track: Track?) {
        switch track?.source {
        case let .youtube(id): swiftify_core_youtube_preload_quality(bridge.handle, "youtube:track:" + id, quality)
        case let .file(name):
            swiftify_core_youtube_preload_quality(bridge.handle, nil, quality)
            swiftify_core_prepare_file(bridge.handle, file(name).path)
        case nil: swiftify_core_youtube_preload_quality(bridge.handle, nil, quality)
        }
    }

    public func qualityChanged(_ quality: AppSettings.Quality) { self.quality = quality.rawValue }

    /// The system took the output: build a new one before the next song.
    public func outputLost() { outputIsStale = true }
}
