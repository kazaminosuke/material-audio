// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Provider of waveform/tempo analysis snapshots (typically `CoreBridge`).
@MainActor
public protocol AnalysisSource: AnyObject {
    func setAnalysis(waveform: Bool, tempo: Bool)
    func analysisJSON() -> String?
}

extension CoreBridge: AnalysisSource {}

/// Waveform peaks and BPM of the playing song, polled from the Rust core and cached on disk
/// for YouTube Music tracks once heard through (1:1 port of PC `src/playback/SongAnalysis`).
@MainActor
@Observable
public final class Analysis {
    private static let magic: [UInt8] = [0x53, 0x57, 0x50, 0x31] // "SWP1"
    private static let headerBytes = 4 + 2 + 4
    /// Three hours of 50 ms bars, plus margin.
    private static let maxPeaks = 220_000
    /// Waveforms kept on disk, oldest evicted first.
    private static let maxKept = 2_000

    /// One byte per bar of `bucketMs`: 0 = unheard, 1...255 = -48 dBFS to full scale.
    public var peaks: [UInt8] { settings.waveform ? storedPeaks : [] }
    public private(set) var bucketMs = 50
    /// Beats per minute of the recording, or 0 while unknown.
    public var bpm: Double { settings.tempoAnalysis ? storedBpm : 0 }
    /// Some of the waveform is known.
    public var available: Bool { !peaks.isEmpty }
    public private(set) var complete = false

    private var storedPeaks: [UInt8] = []
    private var storedBpm = 0.0

    @ObservationIgnored private weak var player: Player?
    @ObservationIgnored private let source: AnalysisSource
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let cacheDirectory: URL?
    @ObservationIgnored private let autoPoll: Bool
    @ObservationIgnored private var currentTrack: Track?
    @ObservationIgnored private var isPlaying = false
    @ObservationIgnored private var staleGeneration: Int64 = -1
    @ObservationIgnored private var tempoKnown = false
    @ObservationIgnored private var saves = 0
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    public init(
        player: Player? = nil,
        source: AnalysisSource,
        settings: Settings,
        cacheDirectory: URL? = nil,
        autoPoll: Bool = true
    ) {
        self.player = player
        self.source = source
        self.settings = settings
        self.cacheDirectory = cacheDirectory
        self.autoPoll = autoPoll
        askCore()
        if let player {
            player.onTrackChange { [weak self, weak player] in
                guard let self, let player else { return }
                self.isPlaying = player.playing
                self.trackChanged(player.current)
            }
            player.onPlayingChange { [weak self, weak player] in
                guard let self, let player else { return }
                self.playbackChanged(playing: player.playing)
            }
            isPlaying = player.playing
            trackChanged(player.current)
        }
        observeSettings()
    }

    deinit {
        pollTask?.cancel()
    }

    /// Reads the cached BPM for a YouTube Music song that was previously heard to completion.
    /// Returns 0 when unknown.
    public static func keptTempo(cacheDirectory: URL?, for track: Track) -> Double {
        guard let url = cacheURL(cacheDirectory: cacheDirectory, track: track),
              let handle = try? FileHandle(forReadingFrom: url) else { return 0 }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: headerBytes),
              header.count == headerBytes else { return 0 }
        let bytes = Array(header)
        guard Array(bytes[0 ..< 4]) == magic else { return 0 }
        let bits = UInt32(bytes[6]) | (UInt32(bytes[7]) << 8) | (UInt32(bytes[8]) << 16) | (UInt32(bytes[9]) << 24)
        let bpm = Double(Float32(bitPattern: bits))
        return bpm.isFinite && bpm > 0 && bpm < 400 ? bpm : 0
    }

    public func trackChanged(_ track: Track?) {
        if track?.id == currentTrack?.id && track?.source == currentTrack?.source {
            currentTrack = track
            return
        }
        currentTrack = track
        if let before = readSnapshot() {
            staleGeneration = before.generation
        } else {
            staleGeneration = -1
        }
        show(peaks: [], bucketMs: 50, bpm: 0, complete: false, tempoKnown: false)
        if track != nil && isWanted { _ = loadCache() }
        follow()
    }

    public func playbackChanged(playing: Bool) {
        isPlaying = playing
        follow()
    }

    public func syncSettings() {
        askCore()
        if currentTrack != nil && isWanted && !complete { _ = loadCache() }
        follow()
    }

    /// Reads what the core knows right now (also driven every second while active).
    public func poll() {
        let wasComplete = complete
        let knewTempo = tempoKnown
        if currentTrack != nil && isWanted && !isDone,
           let snapshot = readSnapshot(),
           accept(snapshot),
           (complete && !wasComplete) || (tempoKnown && !knewTempo) {
            saveCache()
        }
        follow()
    }

    // MARK: Snapshot decoding

    private struct Snapshot {
        var generation: Int64
        var bucketMs: Int
        var peaks: [UInt8]
        var bpm: Double
        var complete: Bool
        var tempoComplete: Bool
    }

    private var isWanted: Bool { settings.waveform || settings.tempoAnalysis }
    private var isDone: Bool { complete && (tempoKnown || !settings.tempoAnalysis) }

    private func askCore() {
        let automix = settings.automix && (player?.crossfadeEnabled ?? settings.crossfadeEnabled)
        source.setAnalysis(waveform: settings.waveform, tempo: settings.tempoAnalysis || automix)
    }

    private func readSnapshot() -> Snapshot? {
        guard let json = source.analysisJSON(), !json.isEmpty,
              let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let generation = (object["generation"] as? NSNumber)?.int64Value ?? 0
        let bucketMs = (object["bucketMs"] as? NSNumber)?.intValue ?? 0
        let peaksBase64 = object["peaks"] as? String ?? ""
        let peaks = Data(base64Encoded: peaksBase64).map { Array($0) } ?? []
        let bpm = (object["bpm"] as? NSNumber)?.doubleValue ?? 0
        let complete = (object["complete"] as? NSNumber)?.boolValue ?? false
        let tempoComplete = (object["tempoComplete"] as? NSNumber)?.boolValue ?? false
        return Snapshot(
            generation: generation,
            bucketMs: bucketMs,
            peaks: peaks,
            bpm: bpm,
            complete: complete,
            tempoComplete: tempoComplete
        )
    }

    private func accept(_ snapshot: Snapshot) -> Bool {
        guard snapshot.generation > staleGeneration else { return false }
        guard snapshot.bucketMs >= 10, snapshot.bucketMs <= 1000 else { return false }
        guard snapshot.peaks.count <= Self.maxPeaks else { return false }
        let trackDuration = max(currentTrack?.durationMs ?? 0, player?.durationMs ?? 0)
        guard Self.fitsSong(peakCount: snapshot.peaks.count, bucketMs: snapshot.bucketMs, durationMs: trackDuration) else {
            return false
        }
        var peaks = snapshot.peaks
        if peaks.allSatisfy({ $0 == 0 }) { peaks = [] }
        var isComplete = !peaks.isEmpty && snapshot.complete
        var hasTempo = isComplete && snapshot.tempoComplete
        var nextBpm = snapshot.bpm
        if !nextBpm.isFinite || nextBpm <= 0 || nextBpm >= 400 { nextBpm = 0 }
        if tempoKnown {
            nextBpm = storedBpm
            hasTempo = true
        }
        if complete {
            peaks = storedPeaks
            isComplete = true
        }
        show(peaks: peaks, bucketMs: complete ? bucketMs : snapshot.bucketMs, bpm: nextBpm,
             complete: isComplete, tempoKnown: hasTempo)
        return true
    }

    private func show(peaks: [UInt8], bucketMs: Int, bpm: Double, complete: Bool, tempoKnown: Bool) {
        self.tempoKnown = tempoKnown
        if peaks == storedPeaks && bucketMs == self.bucketMs && bpm == storedBpm && complete == self.complete {
            return
        }
        storedPeaks = peaks
        self.bucketMs = bucketMs
        storedBpm = bpm
        self.complete = complete
    }

    private func follow() {
        let active = (currentTrack?.isLocalFile ?? false) || isPlaying
        let wanted = currentTrack != nil && isWanted && !isDone && active
        if wanted {
            guard autoPoll, pollTask == nil else { return }
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let self else { return }
                    self.poll()
                }
            }
        } else {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    private func observeSettings() {
        withObservationTracking {
            _ = settings.waveform
            _ = settings.tempoAnalysis
            _ = settings.automix
            _ = settings.crossfadeEnabled
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncSettings()
                self.observeSettings()
            }
        }
    }

    private static func fitsSong(peakCount: Int, bucketMs: Int, durationMs: Int) -> Bool {
        if durationMs <= 0 || peakCount == 0 { return true }
        let span = Int64(peakCount) * Int64(bucketMs)
        let duration = Int64(durationMs)
        return abs(span - duration) <= max(3_000, duration * 3 / 100)
    }

    // MARK: Binary SWP1 cache (exact parity with PC SongAnalysis.cpp)

    private static func cacheURL(cacheDirectory: URL?, track: Track?) -> URL? {
        guard let cacheDirectory, let videoID = track?.videoID, !videoID.isEmpty else { return nil }
        let uri = "youtube:track:" + videoID
        let digest = SHA256.hash(data: Data(uri.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return cacheDirectory.appendingPathComponent(hex + ".peaks")
    }

    private func loadCache() -> Bool {
        guard let url = Self.cacheURL(cacheDirectory: cacheDirectory, track: currentTrack),
              let data = try? Data(contentsOf: url),
              data.count > Self.headerBytes,
              data.count <= Self.headerBytes + Self.maxPeaks else { return false }
        let bytes = Array(data)
        guard Array(bytes[0 ..< 4]) == Self.magic else { return false }
        let bucket = Int(UInt16(bytes[4]) | (UInt16(bytes[5]) << 8))
        let bits = UInt32(bytes[6]) | (UInt32(bytes[7]) << 8) | (UInt32(bytes[8]) << 16) | (UInt32(bytes[9]) << 24)
        let bpmFloat = Float32(bitPattern: bits)
        let bpmValue = Double(bpmFloat)
        let peaks = Array(bytes[Self.headerBytes...])
        let knownTempo = bpmValue >= 0
        let trackDuration = max(currentTrack?.durationMs ?? 0, player?.durationMs ?? 0)
        guard bucket >= 10, bucket <= 1000, bpmValue.isFinite, bpmValue < 400,
              Self.fitsSong(peakCount: peaks.count, bucketMs: bucket, durationMs: trackDuration),
              !peaks.contains(0) else { return false }
        show(peaks: peaks, bucketMs: bucket, bpm: max(bpmValue, 0.0), complete: true, tempoKnown: knownTempo)
        return true
    }

    private func saveCache() {
        guard let cacheDirectory, complete,
              let url = Self.cacheURL(cacheDirectory: cacheDirectory, track: currentTrack) else { return }
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        var data = Data(capacity: Self.headerBytes + storedPeaks.count)
        data.append(contentsOf: Self.magic)
        var bucketLE = UInt16(clamping: bucketMs).littleEndian
        withUnsafeBytes(of: &bucketLE) { data.append(contentsOf: $0) }
        let bpmFloat: Float32 = tempoKnown ? Float32(storedBpm) : -1.0
        var bitsLE = bpmFloat.bitPattern.littleEndian
        withUnsafeBytes(of: &bitsLE) { data.append(contentsOf: $0) }
        data.append(contentsOf: storedPeaks)
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        saves += 1
        guard saves % 25 == 1 else { return }
        evictOldestCacheFiles(in: cacheDirectory)
    }

    private func evictOldestCacheFiles(in directory: URL) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let peakFiles = urls.filter { $0.pathExtension == "peaks" }
        guard peakFiles.count > Self.maxKept else { return }
        let sorted = peakFiles.sorted { a, b in
            let dateA = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let dateB = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return dateA > dateB
        }
        for stale in sorted.dropFirst(Self.maxKept) {
            try? FileManager.default.removeItem(at: stale)
        }
    }
}
