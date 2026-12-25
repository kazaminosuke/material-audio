// SPDX-License-Identifier: GPL-3.0-or-later
import CSwiftifyCore
import Foundation

/// The Rust core's audio engine: the same decoding, range reading, seeking,
/// crossfading and DSP as on the PC, with Core Audio underneath on an iPad.
@MainActor
public final class CorePlaybackEngine: PlaybackEngine {
    private let bridge: CoreBridge
    private let resolveFile: (Track) -> URL?
    private var seeking: (target: Int, ticket: Int)?
    private var seekTicket = 0
    private var loadTicket = 0
    private var outputIsStale = false
    /// A new output being made.
    private var restarting: Task<Void, Never>?
    private var quality: UInt32 = 0
    private var currentVolume: Float = 1.0

    public init(bridge: CoreBridge, musicDirectory: URL) {
        self.bridge = bridge
        self.resolveFile = { track in
            guard case let .file(name) = track.source else { return nil }
            return name.hasPrefix("/") ? URL(fileURLWithPath: name) : musicDirectory.appendingPathComponent(name)
        }
        applyCoreVolume(1.0)
    }

    public init(bridge: CoreBridge, fileURL: @escaping (Track) -> URL?) {
        self.bridge = bridge
        self.resolveFile = fileURL
        applyCoreVolume(1.0)
    }

    private func applyCoreVolume(_ volume: Float) {
        _ = CoreBridge.take(swiftify_core_set_volume(bridge.handle, volume))
    }

    public func setVolume(_ volume: Float) {
        let clamped = volume.isFinite ? min(max(volume, 0), 1) : currentVolume
        currentVolume = clamped
        applyCoreVolume(clamped)
    }

    public func load(_ track: Track, startMs: Int, crossfadeMs: Int = 0) async throws -> LoadedStreamInfo {
        seeking = nil
        loadTicket += 1
        let ticket = loadTicket
        let quality = quality
        if outputIsStale || swiftify_core_audio_output_stalled(bridge.handle) {
            outputIsStale = false
            restarting = Task { [bridge, restarting] in
                await restarting?.value
                _ = try? await bridge.begin { swiftify_core_restart_audio_output($0, $1) }.value
            }
        }
        // One begun for a song skipped since is waited for too: it stops
        // whatever plays when it runs.
        await restarting?.value
        // Paused or skipped meanwhile.
        try Task.checkCancellation()
        // The core starts a song at its beginning: that is not heard when the
        // song goes on from further in.
        let useCrossfade = crossfadeMs > 0 && startMs <= 0
        if startMs > 0 { applyCoreVolume(0) } else { applyCoreVolume(currentVolume) }
        do {
            var info = LoadedStreamInfo()
            switch track.source {
            case let .youtube(id):
                let uri = "youtube:track:" + id
                let payload: String
                if useCrossfade {
                    let fade = Self.position(crossfadeMs)
                    payload = try await ask { swiftify_core_youtube_crossfade($0, $1, uri, quality, fade) }
                } else {
                    payload = try await ask { swiftify_core_youtube_play($0, $1, uri, quality) }
                }
                info = Self.parseStreamFormat(payload)
            case .file:
                guard let url = resolveFile(track) else { throw PlaybackProblem.unavailable }
                let path = url.path
                if useCrossfade {
                    let fade = Self.position(crossfadeMs)
                    _ = try await ask { swiftify_core_crossfade_file($0, $1, path, fade) }
                } else {
                    _ = try await ask { swiftify_core_play_file($0, $1, path) }
                }
            }
            if startMs > 0 {
                let target = Self.position(startMs)
                _ = try await ask { swiftify_core_seek_async($0, $1, target) }
                if ticket == loadTicket { applyCoreVolume(currentVolume) }
            }
            return info
        } catch let error as CoreError {
            if ticket == loadTicket { applyCoreVolume(currentVolume) }
            throw Self.problem(error)
        }
    }

    /// Nothing else on the main actor, such as a pause, comes between the look
    /// at whether this is still wanted and the core having it.
    private func ask(_ start: (OpaquePointer, UInt64) -> Void) async throws -> String {
        try Task.checkCancellation()
        return try await bridge.begin(start).value
    }

    private static func position(_ ms: Int) -> UInt32 { UInt32(max(0, min(ms, Int(Int32.max)))) }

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

    /// Formats the YouTube Music stream descriptor JSON identically to PC
    /// `PlaybackController::updateStreamFormat`.
    static func parseStreamFormat(_ json: String) -> LoadedStreamInfo {
        guard !json.isEmpty,
              let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return LoadedStreamInfo()
        }
        let artworkURL = (object["artworkUrl"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        guard let codec = object["codec"] as? String, !codec.isEmpty else {
            return LoadedStreamInfo(format: "", artworkURL: artworkURL)
        }
        var parts = [codec]
        if let bitrate = (object["bitrate"] as? NSNumber)?.int64Value, bitrate > 0 {
            parts.append(tr("%1 kbps", (bitrate + 500) / 1000))
        }
        if let rate = (object["sampleRate"] as? NSNumber)?.int64Value, rate > 0 {
            let khz = Double(rate) / 1000.0
            let formatted = String(format: "%.3g", locale: Strings.locale, khz)
            parts.append(tr("%1 kHz", formatted))
        }
        if let itag = (object["itag"] as? NSNumber)?.int64Value, itag > 0 {
            parts.append("itag \(itag)")
        }
        if let loudness = (object["loudnessDb"] as? NSNumber)?.doubleValue, loudness.isFinite {
            let rounded = (loudness * 10.0).rounded() / 10.0
            let value = String(format: "%.1f", locale: Strings.locale, rounded)
            parts.append(tr("loudness %1 dB", rounded > 0 ? "+\(value)" : value))
        }
        return LoadedStreamInfo(format: parts.joined(separator: " · "), artworkURL: artworkURL)
    }

    public func pause() {
        let sought = seeking?.target
        _ = CoreBridge.take(swiftify_core_pause(bridge.handle))
        // That withdrew a seek under way, but not the wish for it.
        if let sought { seek(ms: sought) }
    }

    public func resume() throws { try CoreBridge.check(swiftify_core_play(bridge.handle)) }

    public func seek(ms: Int) {
        seekTicket += 1
        let ticket = seekTicket
        let target = Self.position(ms)
        seeking = (Int(target), ticket)
        let reply = bridge.begin { swiftify_core_seek_async($0, $1, target) }
        Task { [weak self] in
            _ = try? await reply.value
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
            // The clock still shows where the song was.
            status.positionMs = seeking.target
            return status
        }
        if clock.flags & UInt32(SWIFTIFY_CLOCK_LOCAL) == 0 {
            // A change of account or output took the song away.
            status.problem = .superseded
        } else if clock.flags & UInt32(SWIFTIFY_CLOCK_REFUSED) != 0 {
            status.problem = .refused
        } else if clock.flags & UInt32(SWIFTIFY_CLOCK_INPUT_ERROR) != 0
                    || swiftify_core_audio_output_stalled(bridge.handle) {
            // A reload rebuilds a stalled output.
            status.problem = .offline
        } else {
            status.ended = swiftify_core_take_end_of_track(bridge.handle)
        }
        return status
    }

    public func clockPositionMs() -> Double? {
        if let seeking { return Double(seeking.target) }
        var clock = SwiftifyPlaybackClock()
        guard swiftify_core_playback_clock(bridge.handle, &clock) else { return nil }
        return Double(clock.position_ms)
    }

    public func preload(_ track: Track?) {
        switch track?.source {
        case let .youtube(id):
            swiftify_core_youtube_preload_quality(bridge.handle, "youtube:track:" + id, quality)
        case .file:
            swiftify_core_youtube_preload_quality(bridge.handle, nil, quality)
            if let track, let path = resolveFile(track)?.path {
                swiftify_core_prepare_file(bridge.handle, path)
            }
        case nil:
            swiftify_core_youtube_preload_quality(bridge.handle, nil, quality)
        }
    }

    public func qualityChanged(_ quality: AudioQuality) { self.quality = quality.code }
    public func setSkipSilence(_ enabled: Bool) { bridge.setSkipSilence(enabled) }
    public func setAutomix(_ wanted: Bool) { bridge.setAutomix(wanted) }
    public func setVolumeNormalization(_ enabled: Bool) { bridge.setVolumeNormalization(enabled) }
    public func setReplayGain(preferAlbum: Bool, preampDb: Float, untaggedDb: Float) {
        bridge.setReplayGain(preferAlbum: preferAlbum, preampDb: preampDb, untaggedDb: untaggedDb)
    }
    public func lastSoundMs() -> Int { bridge.lastSoundMs() }
    public func setSpectrumEnabled(_ enabled: Bool) { bridge.setSpectrumEnabled(enabled) }
    public func spectrumLevels() -> [Float] { bridge.spectrumLevels() }

    /// The system took the output: build a new one before the next song.
    public func outputLost() { outputIsStale = true }
}
