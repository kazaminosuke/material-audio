// SPDX-License-Identifier: GPL-3.0-or-later
// The real Rust core bridge, DSP/spectrum/analysis FFI, and playback engine.
import Foundation
import XCTest
import CSwiftifyCore
@testable import MaterialAudioCore

final class CoreBridgeTests: XCTestCase {
    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("core-" + UUID().uuidString)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testCompletionsArriveAndErrorsAreNamed() async throws {
        let bridge = try XCTUnwrap(CoreBridge())
        do {
            _ = try await bridge.request(["operation": "nonsense"])
            XCTFail("accepted")
        } catch let error as CoreError {
            XCTAssertEqual(error.message, "Invalid YouTube Music request.")
        }
        do {
            try await bridge.setSession("{}")
            XCTFail("accepted")
        } catch is CoreError {}
        // Signing out needs no network.
        try await bridge.setSession("")
    }

    func testServerTroubleIsWorthAnotherTry() {
        for message in ["YouTube Music returned HTTP 503.", "temporary audio fetch failure: CDN returned HTTP 503"] {
            XCTAssertEqual(CoreError(message).catalogError, .unreachable, message)
        }
        XCTAssertEqual(CoreError("YouTube Music returned HTTP 404.").catalogError, .failed)
    }

    /// What the player asks of the core and tells it directly must arrive in
    /// the order it happened: nothing comes between asking and the core having it.
    @MainActor
    func testTheCoreHasAJobBeforeAnythingElseHappens() async throws {
        let bridge = try XCTUnwrap(CoreBridge())
        for _ in 0 ..< 200 {
            var order: [String] = []
            let load = Task { @MainActor in
                order.append("asked")
                _ = try? await bridge.begin { handle, id in
                    order.append("load")
                    swiftify_core_youtube_request(handle, id, "{}")
                }.value
                order.append("answered")
            }
            await Task { @MainActor in order.append("pause") }.value
            await load.value
            let asked = try XCTUnwrap(order.firstIndex(of: "asked"))
            XCTAssertEqual(order[asked + 1], "load", "\(order)")
            XCTAssertEqual(order.last { $0 != "pause" }, "answered")
        }
    }

    /// The core may be done before anyone waits.
    func testAnAnswerWaitsForWhoeverAsked() async throws {
        let bridge = try XCTUnwrap(CoreBridge())
        let reply = bridge.begin { swiftify_core_youtube_request($0, $1, "{}") }
        try await Task.sleep(for: .milliseconds(200))
        do {
            _ = try await reply.value
            XCTFail("accepted")
        } catch let error as CoreError {
            XCTAssertEqual(error.message, "Invalid YouTube Music request.")
        }
    }

    /// Skipping and leaving pages cancel at any moment, before the core knows
    /// the request too: every wait ends, once.
    func testCancelledRequestsAlwaysReturn() async throws {
        let bridge = try XCTUnwrap(CoreBridge())
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("tone.wav")
        try wave(seconds: 1, rate: 44_100).write(to: url)
        await withTaskGroup(of: Void.self) { group in
            for index in 0 ..< 200 {
                group.addTask {
                    let task = Task { try await bridge.hear(url.path) }
                    if index % 3 > 0 { try? await Task.sleep(for: .microseconds(index * 20)) }
                    task.cancel()
                    _ = await task.result
                }
            }
        }
        let pcm = try await bridge.hear(url.path)
        XCTAssertFalse(pcm.isEmpty)
    }

    func testDSPAnalysisAndSpectrumBridgeCalls() throws {
        let bridge = try XCTUnwrap(CoreBridge())
        let freqs = CoreBridge.equalizerFrequencies()
        XCTAssertEqual(freqs.count, 6)
        XCTAssertEqual(freqs[0], 60, accuracy: 0.1)

        bridge.setPreampGain(-2.5)
        bridge.setEqualizer([3, 2, 0, -1, 1, 2])
        bridge.setPlaybackShaping(tempo: 1.1, pitchSemitones: 2, preservesPitch: true)
        bridge.setChannelMix(balance: -0.25, mono: false, swap: true, crossfeed: 1)
        bridge.setVocalReduction(0.5)
        bridge.setParametricEq(preampDb: -3.0, filters: [
            ParametricFilter(kind: .peaking, frequency: 1000, gainDb: -2.0, q: 1.4),
            ParametricFilter(kind: .lowShelf, frequency: 100, gainDb: 3.0, q: 0.7),
        ])
        bridge.setParametricEq(preampDb: 0, filters: [])
        bridge.setSkipSilence(true)
        bridge.setAutomix(true)
        bridge.setVolumeNormalization(true)
        bridge.setReplayGain(preferAlbum: true, preampDb: -2, untaggedDb: -4)
        bridge.setAnalysis(waveform: true, tempo: true)

        let analysis = try XCTUnwrap(bridge.analysisJSON())
        XCTAssertTrue(analysis.contains("bucketMs"))

        bridge.setSpectrumEnabled(true)
        let levels = bridge.spectrumLevels()
        XCTAssertEqual(levels.count, 48)
        XCTAssertTrue(levels.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
        bridge.setSpectrumEnabled(false)
    }

    @MainActor
    func testParseStreamFormatMatchesPCFormatting() {
        let json = """
        {"codec":"Opus","bitrate":135400,"sampleRate":48000,"itag":251,"loudnessDb":-7.24,"artworkUrl":"https://lh3.googleusercontent.com/art=w1200"}
        """
        let info = CorePlaybackEngine.parseStreamFormat(json)
        XCTAssertEqual(info.artworkURL, "https://lh3.googleusercontent.com/art=w1200")
        XCTAssertTrue(info.format.contains("Opus"))
        XCTAssertTrue(info.format.contains("135 kbps"))
        XCTAssertTrue(info.format.contains("48 kHz"))
        XCTAssertTrue(info.format.contains("itag 251"))
        XCTAssertTrue(info.format.contains("-7.2"))

        let empty = CorePlaybackEngine.parseStreamFormat("{}")
        XCTAssertEqual(empty.format, "")
        XCTAssertNil(empty.artworkURL)
    }

    /// Without an output device this cannot run, as in CI.
    @MainActor
    func testTheRealEngineResumesInPlaceAndForgetsWhatWasStopped() async throws {
        guard ProcessInfo.processInfo.environment["SWIFTIFY_TEST_OUTPUT"] == "1" else {
            throw XCTSkip("set SWIFTIFY_TEST_OUTPUT=1 where there is an audio output")
        }
        let bridge = try XCTUnwrap(CoreBridge())
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        try wave(seconds: 20, rate: 44_100).write(to: directory.appendingPathComponent("tone.wav"))
        let engine = CorePlaybackEngine(bridge: bridge, musicDirectory: directory)
        let track = Track(id: "f", title: "", artist: "", album: "", albumID: "", durationMs: 20_000,
                          source: .file(name: "tone.wav"))
        _ = try await engine.load(track, startMs: 7000)
        XCTAssertNil(engine.status().problem)
        XCTAssertEqual(engine.status().positionMs, 7000, accuracy: 400)
        engine.seek(ms: 12_000)
        engine.pause()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(engine.status().positionMs, 12_000, accuracy: 400)
        try engine.resume()
        // The output taken away, and songs skipped while a new one is made.
        engine.outputLost()
        let first = Task { try await engine.load(track, startMs: 0) }
        await Task.yield()
        first.cancel()
        _ = try await engine.load(track, startMs: 3000)
        _ = await first.result
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(engine.status().problem)
        XCTAssertGreaterThan(engine.status().positionMs, 2900)
        // What a change of account does to a song from the service.
        _ = try await bridge.call { swiftify_core_restart_audio_output($0, $1) }
        XCTAssertEqual(engine.status().problem, .superseded)
    }

    func testAFileIsHeardAsSpeechModelsTakeIt() async throws {
        let bridge = try XCTUnwrap(CoreBridge())
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("tone.wav")
        try wave(seconds: 1, rate: 44_100).write(to: url)
        let pcm = try await bridge.hear(url.path)
        XCTAssertEqual(pcm.count, 32_000, accuracy: 640)
        let tags = CoreBridge.take(swiftify_core_analysis(bridge.handle))
        XCTAssertNotNil(tags)
    }
}

private func wave(seconds: Int, rate: Int) -> Data {
    var data = Data("RIFF".utf8)
    func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    let size = seconds * rate * 2
    add(UInt32(36 + size))
    data.append(Data("WAVEfmt ".utf8))
    add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(rate)); add(UInt32(rate * 2))
    add(UInt16(2)); add(UInt16(16))
    data.append(Data("data".utf8))
    add(UInt32(size))
    for i in 0 ..< seconds * rate { add(Int16(3000 * sin(Double(i) * 0.05))) }
    return data
}
