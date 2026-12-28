// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Foundation
import Observation

/// Transient in-memory microphone song recognition on iPad using `AVAudioEngine`
/// and the shared Rust Shazam-compatible fingerprint engine. Captured PCM is
/// strictly RAM-only (bounded to 12 s) and wiped immediately when listening ends.
@MainActor
@Observable
final class MicrophoneRecognizer {
    enum RecognitionState: Equatable {
        case idle
        case listening
        case matching
        case matched(CoreBridge.RecognitionResult)
        case noMatch
        case permissionDenied
        case error(String)

        var isActive: Bool {
            switch self {
            case .listening, .matching: return true
            default: return false
            }
        }
    }

    static let maxDurationSeconds: Double = 12
    private static let totalSteps = 4
    private static let stepIntervalSeconds = 3

    private(set) var state: RecognitionState = .idle
    private(set) var level: Double = 0
    private(set) var elapsedSeconds: Double = 0

    @ObservationIgnored private let bridge: CoreBridge
    @ObservationIgnored private let player: Player
    @ObservationIgnored private let audio: AudioController
    @ObservationIgnored private let localeProvider: () -> String

    @ObservationIgnored private var sessionEngine: CaptureSession?
    @ObservationIgnored private var workflowTask: Task<Void, Never>?
    @ObservationIgnored private var lookupTask: Task<Void, Never>?
    @ObservationIgnored private var progressTask: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0

    init(
        bridge: CoreBridge,
        player: Player,
        audio: AudioController,
        locale: @escaping () -> String
    ) {
        self.bridge = bridge
        self.player = player
        self.audio = audio
        self.localeProvider = locale
    }

    deinit {
        workflowTask?.cancel()
        lookupTask?.cancel()
        progressTask?.cancel()
        sessionEngine?.stopAndClear()
    }

    func start() {
        cancelInternal(resetState: false)
        generation &+= 1
        let runGeneration = generation
        level = 0
        elapsedSeconds = 0

        // Pause active playback before opening the microphone so our own output
        // never masks external music.
        if player.playing || player.state == .loading {
            player.pause()
        }

        state = .listening

        workflowTask = Task { [weak self] in
            await self?.runWorkflow(generation: runGeneration)
        }
    }

    func cancel() {
        cancelInternal(resetState: true)
    }

    func reset() {
        cancelInternal(resetState: false)
        state = .idle
    }

    private func cancelInternal(resetState: Bool) {
        generation &+= 1
        workflowTask?.cancel()
        workflowTask = nil
        lookupTask?.cancel()
        lookupTask = nil
        progressTask?.cancel()
        progressTask = nil
        stopCaptureSession()
        if level != 0 { level = 0 }
        if resetState && state.isActive {
            state = .idle
        }
    }

    private func stopCaptureSession() {
        if let session = sessionEngine {
            session.stopAndClear()
            sessionEngine = nil
        }
        audio.endMicrophoneCapture()
    }

    private func runWorkflow(generation runGeneration: UInt64) async {
        // 1. Check / request microphone permission (iOS 17+ AVAudioApplication).
        let granted: Bool
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            granted = true
        case .denied:
            granted = false
        case .undetermined:
            granted = await AVAudioApplication.requestRecordPermission()
        @unknown default:
            granted = false
        }

        guard !Task.isCancelled, runGeneration == generation else { return }
        guard granted else {
            stopCaptureSession()
            state = .permissionDenied
            return
        }

        // 2. Switch audio session cleanly into `.record` / `.measurement`.
        do {
            try audio.beginMicrophoneCapture()
        } catch {
            guard runGeneration == generation else { return }
            stopCaptureSession()
            state = .error(error.localizedDescription)
            return
        }

        // 3. Start transient RAM-only AVAudioEngine tap.
        let session = CaptureSession(maxSeconds: Int(Self.maxDurationSeconds))
        do {
            try session.start { [weak self] newLevel in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == runGeneration, self.state.isActive else { return }
                    self.level = newLevel
                }
            }
        } catch {
            guard runGeneration == generation else { return }
            session.stopAndClear()
            audio.endMicrophoneCapture()
            state = .error(error.localizedDescription)
            return
        }
        sessionEngine = session

        let startedAt = Date()
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, self.generation == runGeneration, self.state.isActive else {
                    return
                }
                let elapsed = min(Self.maxDurationSeconds, Date().timeIntervalSince(startedAt))
                self.elapsedSeconds = elapsed
            }
        }

        // 4. Progressive lookups at 3 s, 6 s, 9 s, 12 s, cancelling any still-in-flight prior request.
        for step in 1 ... Self.totalSteps {
            do {
                try await Task.sleep(for: .seconds(Self.stepIntervalSeconds))
            } catch {
                return
            }
            guard !Task.isCancelled, runGeneration == generation, state.isActive else { return }

            let snapshot = session.snapshot()
            let isFinal = (step == Self.totalSteps)

            if isFinal {
                elapsedSeconds = Self.maxDurationSeconds
                progressTask?.cancel()
                progressTask = nil
                stopCaptureSession()
                level = 0
            }

            if snapshot.samples.isEmpty {
                if isFinal {
                    state = .noMatch
                }
                continue
            }

            state = .matching
            lookupTask?.cancel()
            let locale = localeProvider()
            lookupTask = Task { [weak self] in
                await self?.performLookup(
                    samples: snapshot.samples,
                    sampleRate: snapshot.sampleRate,
                    locale: locale,
                    isFinal: isFinal,
                    generation: runGeneration
                )
            }
        }
    }

    private func performLookup(
        samples: [Float],
        sampleRate: UInt32,
        locale: String,
        isFinal: Bool,
        generation runGeneration: UInt64
    ) async {
        do {
            let result = try await bridge.recognizeAudio(
                samples: samples,
                sampleRate: sampleRate,
                locale: locale
            )
            guard !Task.isCancelled, runGeneration == generation else { return }

            if result.matched && !result.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                workflowTask?.cancel()
                workflowTask = nil
                progressTask?.cancel()
                progressTask = nil
                stopCaptureSession()
                level = 0
                state = .matched(result)
                return
            }

            if isFinal {
                stopCaptureSession()
                level = 0
                state = .noMatch
            } else if state.isActive {
                state = .listening
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, runGeneration == generation else { return }
            workflowTask?.cancel()
            workflowTask = nil
            progressTask?.cancel()
            progressTask = nil
            stopCaptureSession()
            level = 0
            let message = (error as? CoreError)?.message ?? error.localizedDescription
            state = .error(message)
        }
    }
}

/// Lock-protected transient RAM-only audio tap wrapper around `AVAudioEngine`.
private final class CaptureSession: @unchecked Sendable {
    private let lock = NSLock()
    private let engine = AVAudioEngine()
    private let maxSeconds: Int
    private var samples: [Float] = []
    private var sampleRate: UInt32 = 16_000
    private var maxSamples: Int = 16_000 * 12
    private var tapInstalled = false
    private var lastLevelDispatch: TimeInterval = 0

    init(maxSeconds: Int) {
        self.maxSeconds = max(1, maxSeconds)
    }

    func start(onLevel: @escaping @Sendable (Double) -> Void) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate >= 8_000, format.channelCount >= 1 else {
            throw CoreError("No microphone input is available.")
        }

        let rate = UInt32(format.sampleRate.rounded())
        let cap = Int(rate) * maxSeconds
        lock.withLock {
            sampleRate = rate
            maxSamples = cap
            samples.removeAll(keepingCapacity: false)
            samples.reserveCapacity(min(cap, Int(rate) * 4))
            lastLevelDispatch = 0
        }

        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            let maybeLevel = self.ingest(buffer)
            if let level = maybeLevel {
                onLevel(level)
            }
        }
        tapInstalled = true

        engine.prepare()
        do {
            try engine.start()
        } catch {
            stopAndClear()
            throw error
        }
    }

    func snapshot() -> (samples: [Float], sampleRate: UInt32) {
        lock.withLock {
            (samples, sampleRate)
        }
    }

    func stopAndClear() {
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if engine.isRunning {
            engine.stop()
        }
        engine.reset()
        lock.withLock {
            samples.removeAll(keepingCapacity: false)
        }
    }

    private func ingest(_ buffer: AVAudioPCMBuffer) -> Double? {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let channelData = buffer.floatChannelData else { return nil }
        let channels = max(1, Int(buffer.format.channelCount))
        let invChannels = 1.0 / Float(channels)

        var mono = [Float]()
        mono.reserveCapacity(frames)
        var sumSq: Double = 0
        var validCount = 0

        for frame in 0 ..< frames {
            var acc: Float = 0
            for ch in 0 ..< channels {
                let s = channelData[ch][frame]
                if s.isFinite { acc += s }
            }
            let value = acc * invChannels
            mono.append(value)
            let clamped = min(1.0, max(-1.0, Double(value)))
            sumSq += clamped * clamped
            validCount += 1
        }

        let level: Double
        if validCount > 0 {
            let rms = sqrt(sumSq / Double(validCount))
            level = min(1.0, max(0.0, sqrt(rms) * 1.35))
        } else {
            level = 0
        }

        let now = ProcessInfo.processInfo.systemUptime
        var shouldEmit = false
        lock.withLock {
            let incoming = min(mono.count, maxSamples)
            let slice = mono.suffix(incoming)
            if samples.count + incoming > maxSamples {
                samples.removeFirst(samples.count + incoming - maxSamples)
            }
            samples.append(contentsOf: slice)
            if now - lastLevelDispatch >= 0.05 {
                lastLevelDispatch = now
                shouldEmit = true
            }
        }
        return shouldEmit ? level : nil
    }
}
