// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

@MainActor
private final class FakeAnalysisSource: AnalysisSource {
    var requestedWaveform = false
    var requestedTempo = false
    var json: String?

    func setAnalysis(waveform: Bool, tempo: Bool) {
        requestedWaveform = waveform
        requestedTempo = tempo
    }

    func analysisJSON() -> String? { json }
}

@MainActor
final class AnalysisTests: XCTestCase {
    private var directory: URL!
    private var cacheDir: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("analysis-" + UUID().uuidString)
        cacheDir = directory.appendingPathComponent("peaks", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func snapshotJSON(
        generation: Int,
        bucketMs: Int = 50,
        peaks: [UInt8],
        bpm: Double?,
        complete: Bool,
        tempoComplete: Bool
    ) -> String {
        let b64 = Data(peaks).base64EncodedString()
        let bpmField = bpm.map { String($0) } ?? "null"
        return """
        {"generation":\(generation),"bucketMs":\(bucketMs),"peaks":"\(b64)","bpm":\(bpmField),"complete":\(complete),"tempoComplete":\(tempoComplete)}
        """
    }

    func testPollsSnapshotDecodesPeaksBpmAndRejectsStaleGeneration() {
        let settings = Settings(directory: directory)
        settings.waveform = true
        let source = FakeAnalysisSource()
        let analysis = Analysis(source: source, settings: settings, cacheDirectory: cacheDir, autoPoll: false)

        let track = Track(id: "yt1", title: "Song", artist: "Artist", durationMs: 2_000, source: .youtube("yt1"))
        source.json = snapshotJSON(generation: 5, peaks: [10, 20], bpm: 120, complete: true, tempoComplete: true)
        analysis.trackChanged(track)
        analysis.playbackChanged(playing: true)

        // Generation 5 is stale (captured before track loaded) -> rejected.
        analysis.poll()
        XCTAssertFalse(analysis.available)
        XCTAssertEqual(analysis.bpm, 0)

        // Generation 6 with 40 bars of 50 ms = 2000 ms fits track duration.
        let peaks = [UInt8](repeating: 140, count: 40)
        source.json = snapshotJSON(generation: 6, bucketMs: 50, peaks: peaks, bpm: 128.5, complete: true, tempoComplete: true)
        analysis.poll()
        XCTAssertTrue(analysis.available)
        XCTAssertTrue(analysis.complete)
        XCTAssertEqual(analysis.bucketMs, 50)
        XCTAssertEqual(analysis.peaks, peaks)
        XCTAssertEqual(analysis.bpm, 128.5, accuracy: 0.01)

        // The waveform, off at first, is only not shown; the tempo is worked out all the same.
        settings.waveform = false
        XCTAssertFalse(analysis.available)
        XCTAssertEqual(analysis.bpm, 128.5, accuracy: 0.01)
    }

    func testRejectsInvalidBucketMismatchedDurationAndAllZeroPeaks() {
        let settings = Settings(directory: directory)
        settings.waveform = true
        let source = FakeAnalysisSource()
        let analysis = Analysis(source: source, settings: settings, cacheDirectory: cacheDir, autoPoll: false)

        let track = Track(id: "yt2", title: "Long", artist: "A", durationMs: 120_000, source: .youtube("yt2"))
        analysis.trackChanged(track)
        analysis.playbackChanged(playing: true)

        // Invalid bucketMs (< 10)
        source.json = snapshotJSON(generation: 1, bucketMs: 5, peaks: [100], bpm: 110, complete: true, tempoComplete: true)
        analysis.poll()
        XCTAssertFalse(analysis.available)

        // Wrong duration (10 bars * 50ms = 500ms vs 120,000ms)
        source.json = snapshotJSON(generation: 2, bucketMs: 50, peaks: [UInt8](repeating: 100, count: 10),
                                   bpm: 110, complete: true, tempoComplete: true)
        analysis.poll()
        XCTAssertFalse(analysis.available)

        // All-zero peaks treated as empty
        source.json = snapshotJSON(generation: 3, bucketMs: 50, peaks: [UInt8](repeating: 0, count: 2400),
                                   bpm: 110, complete: false, tempoComplete: false)
        analysis.poll()
        XCTAssertFalse(analysis.available)
    }

    func testBinarySWP1CacheReloadsAndReportsKeptTempo() {
        let settings = Settings(directory: directory)
        settings.waveform = true
        let source = FakeAnalysisSource()
        let analysis = Analysis(source: source, settings: settings, cacheDirectory: cacheDir, autoPoll: false)

        let track = Track(id: "yt3", title: "Cached", artist: "Artist", durationMs: 1_000, source: .youtube("yt3"))
        let peaks: [UInt8] = (1 ... 20).map { UInt8($0 * 10) }

        analysis.trackChanged(track)
        analysis.playbackChanged(playing: true)
        source.json = snapshotJSON(generation: 1, bucketMs: 50, peaks: peaks, bpm: 132.0, complete: true, tempoComplete: true)
        analysis.poll()
        XCTAssertTrue(analysis.complete)

        // Static keptTempo reads binary SWP1 header directly.
        XCTAssertEqual(Analysis.keptTempo(cacheDirectory: cacheDir, for: track), 132.0, accuracy: 0.01)

        // New Analysis instance with empty core immediately restores complete waveform + BPM from disk.
        let freshSource = FakeAnalysisSource()
        let reloaded = Analysis(source: freshSource, settings: settings, cacheDirectory: cacheDir, autoPoll: false)
        reloaded.trackChanged(track)
        XCTAssertTrue(reloaded.available)
        XCTAssertTrue(reloaded.complete)
        XCTAssertEqual(reloaded.peaks, peaks)
        XCTAssertEqual(reloaded.bucketMs, 50)
        XCTAssertEqual(reloaded.bpm, 132.0, accuracy: 0.01)
    }

    func testRespectsSettingsAndAutomixTempoRequest() {
        let settings = Settings(directory: directory)
        settings.waveform = false
        settings.tempoAnalysis = false
        settings.crossfadeEnabled = true
        settings.automix = true
        let source = FakeAnalysisSource()
        let analysis = Analysis(source: source, settings: settings, cacheDirectory: cacheDir, autoPoll: false)

        XCTAssertFalse(source.requestedWaveform)
        XCTAssertTrue(source.requestedTempo) // automix + crossfade still requests tempo analysis

        settings.waveform = true
        settings.tempoAnalysis = true
        analysis.syncSettings()
        XCTAssertTrue(source.requestedWaveform)
        XCTAssertTrue(source.requestedTempo)

        let track = Track(id: "yt4", title: "T", artist: "A", durationMs: 1_000, source: .youtube("yt4"))
        analysis.trackChanged(track)
        analysis.playbackChanged(playing: true)
        source.json = snapshotJSON(generation: 1, bucketMs: 50, peaks: [UInt8](repeating: 80, count: 20),
                                   bpm: 118, complete: true, tempoComplete: true)
        analysis.poll()
        XCTAssertTrue(analysis.available)
        XCTAssertEqual(analysis.bpm, 118, accuracy: 0.01)

        // Turning settings off hides peaks and bpm immediately.
        settings.waveform = false
        settings.tempoAnalysis = false
        XCTAssertTrue(analysis.peaks.isEmpty)
        XCTAssertFalse(analysis.available)
        XCTAssertEqual(analysis.bpm, 0)
    }
}
