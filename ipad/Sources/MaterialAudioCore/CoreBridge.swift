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

/// What the core will say to a job it was given. It may say so before anyone
/// waits for it.
final class CoreJob: @unchecked Sendable {
    let id: UInt64
    private let bridge: CoreBridge
    private let lock = NSLock()
    private var result: Result<String, Error>?
    private var continuation: CheckedContinuation<String, Error>?

    fileprivate init(bridge: CoreBridge, id: UInt64) {
        self.bridge = bridge
        self.id = id
    }

    fileprivate func arrived(_ result: Result<String, Error>) {
        let continuation = lock.withLock {
            self.result = result
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(with: result)
    }

    /// To be waited for once. Cancelling withdraws reads the core can stop.
    var value: String {
        get async throws {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let result = lock.withLock {
                        if self.result == nil { self.continuation = continuation }
                        return self.result
                    }
                    if let result { continuation.resume(with: result) }
                }
            } onCancel: {
                swiftify_core_youtube_cancel_request(bridge.handle, id)
            }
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
    private var waiting: [UInt64: CoreJob] = [:]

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
            let reply = lock.withLock { waiting.removeValue(forKey: id) }
            reply?.arrived(ok ? .success(text) : .failure(CoreError(text)))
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

    /// Give the core an asynchronous job. It has it when this returns: what is
    /// told to the core afterwards comes after it.
    func begin(_ start: (OpaquePointer, UInt64) -> Void) -> CoreJob {
        let reply = lock.withLock { () -> CoreJob in
            nextID += 1
            let reply = CoreJob(bridge: self, id: nextID)
            waiting[nextID] = reply
            return reply
        }
        start(handle, reply.id)
        return reply
    }

    /// Run an asynchronous call. Cancelling withdraws reads the core can stop.
    /// It may leave the caller's actor before the core knows of it: where the
    /// order of calls matters, `begin` is the one to use.
    func call(_ start: (OpaquePointer, UInt64) -> Void) async throws -> String {
        try Task.checkCancellation()
        return try await begin(start).value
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

    /// Result returned by `recognizeAudio(samples:sampleRate:locale:)`.
    public struct RecognitionResult: Codable, Equatable, Sendable {
        public var matched: Bool
        public var title: String
        public var artist: String
        public var coverUrl: String
        public var shareUrl: String
        public var query: String
        public var retryMs: Int?

        public init(
            matched: Bool = false,
            title: String = "",
            artist: String = "",
            coverUrl: String = "",
            shareUrl: String = "",
            query: String = "",
            retryMs: Int? = nil
        ) {
            self.matched = matched
            self.title = title
            self.artist = artist
            self.coverUrl = coverUrl
            self.shareUrl = shareUrl
            self.query = query
            self.retryMs = retryMs
        }
    }

    /// Identifies a song from transient mono `Float` microphone PCM using a
    /// Shazam-compatible fingerprint. Task cancellation cancels the core request.
    public func recognizeAudio(
        samples: [Float],
        sampleRate: UInt32,
        locale: String
    ) async throws -> RecognitionResult {
        let json = try await call { core, id in
            samples.withUnsafeBufferPointer { ptr in
                swiftify_core_recognize_audio(core, id, ptr.baseAddress, ptr.count, sampleRate, locale)
            }
        }
        guard let data = json.data(using: .utf8) else {
            throw CoreError("unreadable recognition response")
        }
        return try JSONDecoder().decode(RecognitionResult.self, from: data)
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
