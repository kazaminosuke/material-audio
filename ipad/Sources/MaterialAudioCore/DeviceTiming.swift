// SPDX-License-Identifier: GPL-3.0-or-later
// On-device timing (Japanese HuBERT v4, MMS 300M), furigana/romaji readings, and kanji
// spelling check via the Rust `ipad/timing` library linked into `CSwiftifyCore`.
import CSwiftifyCore
import Foundation
#if os(iOS)
import os
#endif

public struct DeviceTimingRequest: Equatable, Sendable {
    public var modelPath: String
    /// The PC's name for the model, which tells the library how to run it.
    public var modelId: String
    /// Bytes the app must still be allowed to take; 0 asks nothing.
    public var freeMemory: Int64
    public var lines: [String]
    public var known: [Int]?
    public var threads: Int

    public init(modelPath: String, modelId: String = TimingModel.Spec.hubertJapanese.id,
                freeMemory: Int64 = 0, lines: [String], known: [Int]? = nil,
                threads: Int = DeviceTiming.defaultThreadCount()) {
        self.modelPath = modelPath
        self.modelId = modelId
        self.freeMemory = freeMemory
        self.lines = lines
        self.known = known
        self.threads = threads
    }
}

public struct DeviceTimingWord: Codable, Equatable, Sendable {
    public var at: Int
    public var length: Int
    public var start: Int
    public var end: Int

    public init(at: Int, length: Int, start: Int, end: Int) {
        self.at = at
        self.length = length
        self.start = start
        self.end = end
    }
}

public struct DeviceTimingLine: Codable, Equatable, Sendable {
    public var start: Int
    public var end: Int
    public var heard: Bool
    public var confidence: Double
    public var clarity: Double?
    public var words: [DeviceTimingWord]

    public init(start: Int, end: Int, heard: Bool, confidence: Double,
                clarity: Double? = nil, words: [DeviceTimingWord] = []) {
        self.start = start
        self.end = end
        self.heard = heard
        self.confidence = confidence
        self.clarity = clarity
        self.words = words
    }

    private enum CodingKeys: String, CodingKey {
        case start, end, heard, confidence, clarity, words
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = try c.decodeIfPresent(Int.self, forKey: .start) ?? 0
        end = try c.decodeIfPresent(Int.self, forKey: .end) ?? 0
        heard = try c.decodeIfPresent(Bool.self, forKey: .heard) ?? false
        confidence = try c.decodeIfPresent(Double.self, forKey: .confidence) ?? 0
        clarity = try c.decodeIfPresent(Double.self, forKey: .clarity)
        words = try c.decodeIfPresent([DeviceTimingWord].self, forKey: .words) ?? []
    }
}

public struct DeviceTimingOutput: Codable, Equatable, Sendable {
    public var lines: [DeviceTimingLine]
    public var confidence: Double
    public var anchored: Bool
    public var offset: Int
    public var agreement: Double
    public var backend: String

    public init(lines: [DeviceTimingLine], confidence: Double = 0, anchored: Bool = false,
                offset: Int = 0, agreement: Double = 0, backend: String = "rten-cpu") {
        self.lines = lines
        self.confidence = confidence
        self.anchored = anchored
        self.offset = offset
        self.agreement = agreement
        self.backend = backend
    }

    private enum CodingKeys: String, CodingKey {
        case lines, confidence, anchored, offset, agreement, backend
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lines = try c.decodeIfPresent([DeviceTimingLine].self, forKey: .lines) ?? []
        confidence = try c.decodeIfPresent(Double.self, forKey: .confidence) ?? 0
        anchored = try c.decodeIfPresent(Bool.self, forKey: .anchored) ?? false
        offset = try c.decodeIfPresent(Int.self, forKey: .offset) ?? 0
        agreement = try c.decodeIfPresent(Double.self, forKey: .agreement) ?? 0
        backend = try c.decodeIfPresent(String.self, forKey: .backend) ?? "rten-cpu"
    }
}

public struct SpellingChange: Codable, Equatable, Hashable, Sendable {
    public var line: Int
    public var text: String

    public init(line: Int, text: String) {
        self.line = line
        self.text = text
    }
}

public enum DeviceTimingError: Error, Equatable, Sendable {
    case cancelled
    case tooShort
    case tooLong
    case noWords
    case tooManyWords
    case memory
    case model(String)
    case request
    case invalidOutput
    case failed(String)

    public static func parse(_ reason: String) -> DeviceTimingError {
        switch reason {
        case "cancelled": return .cancelled
        case "too-short": return .tooShort
        case "too-long": return .tooLong
        case "no-words": return .noWords
        case "too-many-words": return .tooManyWords
        case "request": return .request
        default:
            if reason.hasPrefix("model") { return .model(reason) }
            return .failed(reason)
        }
    }

    /// Maps to PC helper error codes understood by `LyricsTools`.
    public var reasonCode: String {
        switch self {
        case .cancelled: return "cancelled"
        case .tooShort: return "too-short"
        case .tooLong: return "too-long"
        case .noWords: return "no-words"
        case .tooManyWords: return "too-many-words"
        case .memory: return "memory"
        case .model: return "model"
        case .request, .invalidOutput: return "helper"
        case let .failed(msg): return msg.isEmpty ? "helper" : msg
        }
    }
}

/// On-device timing, readings, and spelling engine (real Rust FFI or mock in tests).
public protocol DeviceTimingEngine: Sendable {
    func time(_ request: DeviceTimingRequest, pcm: Data,
              progress: @escaping @Sendable (Double) -> Void) async throws -> DeviceTimingOutput
    func readings(for lines: [String]) async throws -> [SongLyrics.Reading]
    func spelling(for lines: [String]) async throws -> [SpellingChange]
    func releaseModel()
}

private final class TimingProgressBox {
    let report: @Sendable (Double) -> Void
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
}

private func timingProgressTrampoline(_ context: UnsafeMutableRawPointer?, _ value: Float) {
    guard let context else { return }
    let box = Unmanaged<TimingProgressBox>.fromOpaque(context).takeUnretainedValue()
    box.report(min(max(Double(value), 0), 1))
}

/// Bridges Swift async tasks to `ipad/timing`'s C ABI (`swiftify_timing.h`).
/// Keeps a dedicated dictionary handle for readings/spelling and a reusable
/// model handle for timing; cancelling a task cancels the Rust run at
/// the next chunk boundary without blocking the cooperative thread pool.
public final class DeviceTiming: DeviceTimingEngine, @unchecked Sendable {
    private let lock = NSLock()
    private let audioQueue = DispatchQueue(label: "org.swiftify.materialaudio.timing.audio", qos: .utility)
    private let textQueue = DispatchQueue(label: "org.swiftify.materialaudio.timing.text", qos: .userInitiated)
    private var audioHandle: OpaquePointer?
    private var textHandle: OpaquePointer?
    /// How long an unused model or dictionary stays in memory. The PC's helper
    /// process ends after the same time (`kIdleMs` in src/ai/AiHelper.cpp).
    private let idle: TimeInterval
    /// Jobs done so far, each touched on its own queue only.
    private var audioJobs: UInt64 = 0
    private var textJobs: UInt64 = 0

    private let memoryLeft: @Sendable () -> Int64?
    #if canImport(Darwin)
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global())
    #endif

    public init(idle: TimeInterval = 45,
                memoryLeft: @escaping @Sendable () -> Int64? = { DeviceTiming.systemMemoryLeft() }) {
        self.idle = idle
        self.memoryLeft = memoryLeft
        #if canImport(Darwin)
        pressure.setEventHandler { [weak self] in self?.releaseMemory() }
        pressure.activate()
        #endif
    }

    /// What iPadOS still lets this app take before it ends it, and the music
    /// with it. Nil where that is not known.
    public static func systemMemoryLeft() -> Int64? {
        #if os(iOS)
        let left = os_proc_available_memory()
        return left > 0 ? Int64(left) : nil
        #else
        return nil
        #endif
    }

    deinit {
        #if canImport(Darwin)
        pressure.cancel()
        #endif
        // A queued job holds on to self, so nothing runs on the handles any
        // more. The last one may end here on its own queue: never wait for it.
        if let audioHandle { swiftify_timing_free(audioHandle) }
        if let textHandle { swiftify_timing_free(textHandle) }
    }

    public static func defaultThreadCount() -> Int {
        min(max(ProcessInfo.processInfo.activeProcessorCount / 2, 1), 3)
    }

    private func takeString(_ ptr: UnsafeMutablePointer<CChar>?) -> String {
        guard let ptr else { return "" }
        defer { swiftify_string_free(ptr) }
        return String(cString: ptr)
    }

    private func acquireAudioHandle() -> OpaquePointer? {
        lock.withLock {
            if let existing = audioHandle { return existing }
            let fresh = swiftify_timing_new()
            audioHandle = fresh
            return fresh
        }
    }

    private func acquireTextHandle() -> OpaquePointer? {
        lock.withLock {
            if let existing = textHandle { return existing }
            let fresh = swiftify_timing_new()
            textHandle = fresh
            return fresh
        }
    }

    public func releaseModel() {
        audioQueue.async { [self] in dropAudioHandle() }
    }

    /// The system runs out of memory: what no job uses goes now, the rest as
    /// its job ends.
    func releaseMemory() {
        releaseModel()
        textQueue.async { [self] in dropTextHandle() }
    }

    /// Whether the model or the dictionary is held in memory.
    var holdsMemory: Bool { lock.withLock { audioHandle != nil || textHandle != nil } }

    /// On `audioQueue`, where nothing else runs on the handle.
    private func dropAudioHandle() {
        if let handle = lock.withLock({ let h = audioHandle; audioHandle = nil; return h }) {
            swiftify_timing_free(handle)
        }
    }

    /// On `textQueue`, likewise.
    private func dropTextHandle() {
        if let handle = lock.withLock({ let h = textHandle; textHandle = nil; return h }) {
            swiftify_timing_free(handle)
        }
    }

    /// Lets the model go when no other song is timed for a while.
    private func audioJobEnded() {
        audioJobs &+= 1
        let last = audioJobs
        audioQueue.asyncAfter(deadline: .now() + idle) { [weak self] in
            guard let self, self.audioJobs == last else { return }
            self.dropAudioHandle()
        }
    }

    private func textJobEnded() {
        textJobs &+= 1
        let last = textJobs
        textQueue.asyncAfter(deadline: .now() + idle) { [weak self] in
            guard let self, self.textJobs == last else { return }
            self.dropTextHandle()
        }
    }

    public func time(_ request: DeviceTimingRequest, pcm: Data,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> DeviceTimingOutput {
        try Task.checkCancellation()
        guard pcm.count % 2 == 0 else { throw DeviceTimingError.tooShort }
        var body: [String: Any] = [
            "job": "timing",
            "model": request.modelPath,
            "modelId": request.modelId,
            "lines": request.lines,
            "threads": max(1, min(request.threads, 8)),
        ]
        if let known = request.known { body["known"] = known }
        let jsonData = try JSONSerialization.data(withJSONObject: body)
        let json = String(decoding: jsonData, as: UTF8.self)

        // Track the handle running this job so cancellation reaches it immediately.
        final class RunState: @unchecked Sendable {
            let lock = NSLock()
            var handle: OpaquePointer?
            var cancelled = false
        }
        let state = RunState()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                audioQueue.async { [self] in
                    let alreadyCancelled = state.lock.withLock { state.cancelled }
                    if alreadyCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    if request.freeMemory > 0 {
                        // the model of the last song first makes room for this one
                        dropAudioHandle()
                        if let left = memoryLeft(), left < request.freeMemory {
                            continuation.resume(throwing: DeviceTimingError.memory)
                            return
                        }
                    }
                    guard let handle = acquireAudioHandle() else {
                        continuation.resume(throwing: DeviceTimingError.failed("init"))
                        return
                    }
                    let cancelledDuringSetup = state.lock.withLock { () -> Bool in
                        if state.cancelled { return true }
                        state.handle = handle
                        return false
                    }
                    if cancelledDuringSetup {
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    defer { audioJobEnded() }

                    let box = TimingProgressBox(progress)
                    var ok = false
                    let sampleCount = pcm.count / 2
                    let rawPtr: UnsafeMutablePointer<CChar>? = withExtendedLifetime(box) {
                        let context = Unmanaged.passUnretained(box).toOpaque()
                        return json.withCString { cJson in
                            pcm.withUnsafeBytes { rawBytes in
                                guard sampleCount > 0, let base = rawBytes.baseAddress else {
                                    return swiftify_timing_run(handle, cJson, nil, 0,
                                                               timingProgressTrampoline, context, &ok)
                                }
                                let alignment = UInt(MemoryLayout<Int16>.alignment)
                                if UInt(bitPattern: base) % alignment == 0 {
                                    let samples = base.assumingMemoryBound(to: Int16.self)
                                    return swiftify_timing_run(handle, cJson, samples, sampleCount,
                                                               timingProgressTrampoline, context, &ok)
                                }
                                var aligned = [Int16](repeating: 0, count: sampleCount)
                                _ = aligned.withUnsafeMutableBytes { dst in
                                    rawBytes.copyBytes(to: dst, count: sampleCount * 2)
                                }
                                return aligned.withUnsafeBufferPointer { buf in
                                    swiftify_timing_run(handle, cJson, buf.baseAddress, sampleCount,
                                                        timingProgressTrampoline, context, &ok)
                                }
                            }
                        }
                    }
                    let reply = takeString(rawPtr)
                    let wasCancelled = state.lock.withLock { () -> Bool in
                        state.handle = nil
                        return state.cancelled
                    }
                    if wasCancelled {
                        // A cancelled handle refuses every future run; drop it now that run() returned.
                        lock.withLock {
                            if audioHandle == handle { audioHandle = nil }
                        }
                        swiftify_timing_free(handle)
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    if !ok {
                        let error = DeviceTimingError.parse(reply)
                        if error == .cancelled {
                            lock.withLock {
                                if audioHandle == handle { audioHandle = nil }
                            }
                            swiftify_timing_free(handle)
                            continuation.resume(throwing: CancellationError())
                        } else {
                            continuation.resume(throwing: error)
                        }
                        return
                    }
                    do {
                        let decoded = try JSONDecoder().decode(DeviceTimingOutput.self, from: Data(reply.utf8))
                        continuation.resume(returning: decoded)
                    } catch {
                        continuation.resume(throwing: DeviceTimingError.invalidOutput)
                    }
                }
            }
        } onCancel: {
            state.lock.withLock {
                state.cancelled = true
                if let active = state.handle {
                    // Hold `state.lock` across the lock-free atomic flag store so
                    // `audioQueue` cannot free `active` before `cancel` returns.
                    swiftify_timing_cancel(active)
                }
            }
        }
    }

    private func runTextJob(_ payload: [String: Any]) async throws -> Data {
        try Task.checkCancellation()
        let jsonData = try JSONSerialization.data(withJSONObject: payload)
        let json = String(decoding: jsonData, as: UTF8.self)

        final class TextCancelState: @unchecked Sendable {
            let lock = NSLock()
            var cancelled = false
        }
        let cancelState = TextCancelState()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                textQueue.async { [self] in
                    if cancelState.lock.withLock({ cancelState.cancelled }) {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    guard let handle = acquireTextHandle() else {
                        continuation.resume(throwing: DeviceTimingError.failed("init"))
                        return
                    }
                    defer { textJobEnded() }
                    var ok = false
                    let rawPtr = json.withCString { cJson in
                        swiftify_timing_run(handle, cJson, nil, 0, nil, nil, &ok)
                    }
                    let reply = takeString(rawPtr)
                    if cancelState.lock.withLock({ cancelState.cancelled }) {
                        continuation.resume(throwing: CancellationError())
                    } else if ok {
                        continuation.resume(returning: Data(reply.utf8))
                    } else {
                        continuation.resume(throwing: DeviceTimingError.parse(reply))
                    }
                }
            }
        } onCancel: {
            cancelState.lock.withLock { cancelState.cancelled = true }
        }
    }

    public func readings(for lines: [String]) async throws -> [SongLyrics.Reading] {
        guard !lines.isEmpty else { return [] }
        struct ReadingsReply: Decodable {
            struct Line: Decodable {
                let romaji: String
                let ruby: [SongLyrics.Ruby]
            }
            let lines: [Line]
        }
        let data = try await runTextJob(["job": "readings", "lines": lines])
        guard let decoded = try? JSONDecoder().decode(ReadingsReply.self, from: data) else {
            throw DeviceTimingError.invalidOutput
        }
        return decoded.lines.enumerated().map { index, line in
            // A line of another language needs no romaji (matching PC LyricsTools::runReadings).
            let romaji = index < lines.count && Lyrics.languageOf([lines[index]]) == "ja" ? line.romaji : ""
            return SongLyrics.Reading(romaji: romaji, ruby: line.ruby)
        }
    }

    public func spelling(for lines: [String]) async throws -> [SpellingChange] {
        guard !lines.isEmpty else { return [] }
        struct SpellingReply: Decodable {
            let changes: [SpellingChange]
        }
        let data = try await runTextJob(["job": "spelling", "lines": lines])
        guard let decoded = try? JSONDecoder().decode(SpellingReply.self, from: data) else {
            throw DeviceTimingError.invalidOutput
        }
        return decoded.changes
    }
}
