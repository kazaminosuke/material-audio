// SPDX-License-Identifier: GPL-3.0-or-later
import CSwiftifyCore
import Foundation

public struct CoreError: Error, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }

    public var isSuperseded: Bool { message == "the request was replaced by a newer one" }

    /// The core answers in fixed sentences; this is what each means here.
    public var catalogError: CatalogError {
        switch message {
        case "Could not communicate with YouTube Music.",
             "Could not seek within the YouTube Music stream.": return .unreachable
        case "This song cannot be played.", "This item is unavailable on YouTube Music.": return .unavailable
        case "YouTube Music refused this request.", "YouTube Music stopped sending this song.": return .refused
        case "YouTube Music did not confirm the supplied signed-in session.": return .sessionExpired
        default:
            // The core tells the reason too. Both pass by themselves.
            if message.hasPrefix("YouTube Music returned HTTP 5")
                || message.hasPrefix("temporary audio fetch failure: ") { return .unreachable }
            return .failed
        }
    }
}

/// The Rust core. Its calls return at once; each result arrives as a numbered
/// completion, which is matched here to whoever is waiting for it.
public final class CoreBridge: @unchecked Sendable {
    let handle: OpaquePointer
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "org.swiftify.materialaudio.core")
    private var nextID: UInt64 = 0
    private var waiting: [UInt64: CheckedContinuation<String, Error>] = [:]

    public init?() {
        guard let handle = swiftify_core_new() else { return nil }
        self.handle = handle
        swiftify_core_set_completion_callback(handle, { context in
            guard let context else { return }
            let bridge = Unmanaged<CoreBridge>.fromOpaque(context).takeUnretainedValue()
            bridge.queue.async { [weak bridge] in bridge?.drain() }
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    deinit {
        // Waits for a callback under way, so none sees a freed object.
        swiftify_core_set_completion_callback(handle, nil, nil)
        swiftify_core_free(handle)
    }

    private func drain() {
        var id: UInt64 = 0
        var ok = false
        var payload: UnsafeMutablePointer<CChar>?
        while swiftify_core_take_completion(handle, &id, &ok, &payload) {
            let text = Self.take(payload) ?? ""
            payload = nil
            let continuation = lock.withLock { waiting.removeValue(forKey: id) }
            if ok { continuation?.resume(returning: text) } else { continuation?.resume(throwing: CoreError(text)) }
        }
    }

    /// Copy a string the core handed out and give it back.
    static func take(_ value: UnsafeMutablePointer<CChar>?) -> String? {
        guard let value else { return nil }
        defer { swiftify_string_free(value) }
        return String(cString: value)
    }

    /// Throw what a synchronous call said went wrong.
    static func check(_ value: UnsafeMutablePointer<CChar>?) throws {
        if let message = take(value) { throw CoreError(message) }
    }

    /// Run an asynchronous call. Cancelling withdraws reads the core can stop.
    /// On the caller's actor: hopping off it, a pause made after a load could
    /// reach the core before it.
    func call(isolation: isolated (any Actor)? = #isolation,
              _ start: (OpaquePointer, UInt64) -> Void) async throws -> String {
        try Task.checkCancellation()
        let id = lock.withLock { () -> UInt64 in
            nextID += 1
            return nextID
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { waiting[id] = continuation }
                start(handle, id)
                // cancelled before the core knew the request: say it again
                if Task.isCancelled { swiftify_core_youtube_cancel_request(handle, id) }
            }
        } onCancel: {
            swiftify_core_youtube_cancel_request(handle, id)
        }
    }

    public func request(_ body: [String: Any]) async throws -> String {
        let data = try JSONSerialization.data(withJSONObject: body)
        let json = String(decoding: data, as: UTF8.self)
        return try await call { swiftify_core_youtube_request($0, $1, json) }
    }

    /// An empty session signs out. Never log what is passed here.
    public func setSession(_ json: String) async throws {
        _ = try await call { swiftify_core_youtube_set_session($0, $1, json) }
    }

    public func setLocale(_ language: String) { swiftify_core_youtube_set_locale(handle, language) }

    /// A song as the PC's models take it: 16 kHz mono 16-bit little-endian.
    public func hear(_ song: String) async throws -> Data {
        let base64 = try await call { swiftify_core_hear($0, $1, song) }
        guard let data = Data(base64Encoded: base64) else { throw CoreError("unreadable audio") }
        return data
    }

    // MARK: DSP, Analysis & Spectrum

    public static func equalizerFrequencies() -> [Double] {
        var buffer = [Float](repeating: 0, count: 16)
        let count = buffer.withUnsafeMutableBufferPointer { ptr in
            swiftify_equalizer_frequencies(ptr.baseAddress, ptr.count)
        }
        guard count > 0 else { return [60, 150, 400, 1000, 2400, 15_000] }
        return buffer.prefix(Int(count)).map(Double.init)
    }

    public func setPreampGain(_ gainDb: Float) {
        _ = Self.take(swiftify_core_set_preamp_gain(handle, gainDb))
    }

    public func setEqualizer(_ gainsDb: [Float]) {
        guard !gainsDb.isEmpty else { return }
        gainsDb.withUnsafeBufferPointer { ptr in
            _ = Self.take(swiftify_core_set_equalizer(handle, ptr.baseAddress, ptr.count))
        }
    }

    public func setPlaybackShaping(tempo: Float, pitchSemitones: Float, preservesPitch: Bool) {
        _ = Self.take(swiftify_core_set_playback_shaping(handle, tempo, pitchSemitones, preservesPitch))
    }

    public func setChannelMix(balance: Float, mono: Bool, swap: Bool, crossfeed: Int) {
        let clamped = UInt32(min(max(crossfeed, 0), 3))
        _ = Self.take(swiftify_core_set_channel_mix(handle, balance, mono, swap, clamped))
    }

    public func setVocalReduction(_ strength: Float) {
        _ = Self.take(swiftify_core_set_vocal_reduction(handle, strength))
    }

    public func setParametricEq(preampDb: Float, filters: [ParametricFilter]) {
        if filters.isEmpty {
            _ = Self.take(swiftify_core_set_parametric_eq(handle, preampDb, nil, 0))
            return
        }
        var bands: [Float] = []
        bands.reserveCapacity(filters.count * 4)
        for filter in filters {
            bands.append(Float(filter.kind.rawValue))
            bands.append(Float(filter.frequency))
            bands.append(Float(filter.gainDb))
            bands.append(Float(filter.q))
        }
        bands.withUnsafeBufferPointer { ptr in
            _ = Self.take(swiftify_core_set_parametric_eq(handle, preampDb, ptr.baseAddress, filters.count))
        }
    }

    public func setSkipSilence(_ enabled: Bool) {
        _ = Self.take(swiftify_core_set_skip_silence(handle, enabled))
    }

    public func setAutomix(_ wanted: Bool) {
        _ = Self.take(swiftify_core_set_automix(handle, wanted))
    }

    public func setVolumeNormalization(_ enabled: Bool) {
        _ = Self.take(swiftify_core_set_volume_normalization(handle, enabled))
    }

    public func setReplayGain(preferAlbum: Bool, preampDb: Float, untaggedDb: Float) {
        _ = Self.take(swiftify_core_set_replay_gain(handle, preferAlbum, preampDb, untaggedDb))
    }

    public func setAnalysis(waveform: Bool, tempo: Bool) {
        _ = Self.take(swiftify_core_set_analysis(handle, waveform, tempo))
    }

    public func analysisJSON() -> String? {
        Self.take(swiftify_core_analysis(handle))
    }

    public func lastSoundMs() -> Int {
        Int(min(swiftify_core_last_sound_ms(handle), UInt64(Int.max)))
    }

    public func setSpectrumEnabled(_ enabled: Bool) {
        swiftify_core_set_spectrum_enabled(handle, enabled)
    }

    public func spectrumLevels() -> [Float] {
        var buffer = [Float](repeating: 0, count: 48)
        let written = buffer.withUnsafeMutableBufferPointer { ptr in
            swiftify_core_spectrum_levels(handle, ptr.baseAddress, ptr.count)
        }
        for i in 0 ..< min(Int(written), buffer.count) {
            let v = buffer[i]
            buffer[i] = v.isFinite ? min(max(v, 0), 1) : 0
        }
        return buffer
    }
}
