// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

final class TimingDeviceTests: XCTestCase {
    func testDeviceTimingErrorParsingAndReasonCodes() {
        XCTAssertEqual(DeviceTimingError.parse("cancelled"), .cancelled)
        XCTAssertEqual(DeviceTimingError.parse("too-short"), .tooShort)
        XCTAssertEqual(DeviceTimingError.parse("too-long"), .tooLong)
        XCTAssertEqual(DeviceTimingError.parse("no-words"), .noWords)
        XCTAssertEqual(DeviceTimingError.parse("too-many-words"), .tooManyWords)
        XCTAssertEqual(DeviceTimingError.parse("model: missing"), .model("model: missing"))
        XCTAssertEqual(DeviceTimingError.parse("model: missing").reasonCode, "model")
        XCTAssertEqual(DeviceTimingError.tooLong.reasonCode, "too-long")
        XCTAssertEqual(DeviceTimingError.tooShort.reasonCode, "too-short")
    }

    func testNativeFFIRejectsMissingModelAndTooShortPCM() async {
        let timing = DeviceTiming()
        let req = DeviceTimingRequest(modelPath: "/nonexistent/hubert.onnx", lines: ["君は空へ"], threads: 1)

        do {
            _ = try await timing.time(req, pcm: Data(count: 200), progress: { _ in })
            XCTFail("expected too-short error")
        } catch let error as DeviceTimingError {
            XCTAssertEqual(error, .tooShort)
        } catch {
            XCTFail("unexpected error: \(error)")
        }

        do {
            _ = try await timing.time(req, pcm: Data(count: 32_000), progress: { _ in })
            XCTFail("expected model error")
        } catch let error as DeviceTimingError {
            if case .model = error {
                // expected
            } else {
                XCTFail("expected .model error, got \(error)")
            }
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testModelIsNotLoadedWithoutTheMemoryForIt() async {
        let request = DeviceTimingRequest(modelPath: "/missing", modelId: "mms-300m",
                                          freeMemory: 900, lines: ["hello world"])
        for (left, expected) in [(Int64?.some(899), "memory"), (.some(900), "model"), (nil, "model")] {
            let engine = DeviceTiming(memoryLeft: { left })
            do {
                _ = try await engine.time(request, pcm: Data(count: 64_000)) { _ in }
                XCTFail("a missing model cannot run")
            } catch {
                XCTAssertEqual((error as? DeviceTimingError)?.reasonCode, expected)
            }
            if expected == "memory" { XCTAssertFalse(engine.holdsMemory) }
        }
    }

    func testNativeFFIReadingsAndSpelling() async throws {
        let timing = DeviceTiming()
        let readings = try await timing.readings(for: ["君は空へ", "夜空に輝く星", "Only English"])
        XCTAssertEqual(readings.count, 3)
        XCTAssertEqual(readings[0].romaji, "kimi wa sora e")
        XCTAssertFalse(readings[1].ruby.isEmpty)
        XCTAssertEqual(readings[2].romaji, "")

        let changes = try await timing.spelling(for: ["君を爱してる", "夢が叶うまで"])
        XCTAssertEqual(changes, [SpellingChange(line: 0, text: "君を愛してる")])
    }

    func testUnusedModelAndDictionaryLeaveMemory() async throws {
        let timing = DeviceTiming(idle: 0.2)
        _ = try await timing.readings(for: ["君は空へ"])
        XCTAssertTrue(timing.holdsMemory)
        for _ in 0 ..< 100 where timing.holdsMemory {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(timing.holdsMemory)
        // and come back when they are wanted again
        let again = try await timing.readings(for: ["君は空へ"])
        XCTAssertEqual(again.first?.romaji, "kimi wa sora e")
    }

    func testAMemoryWarningEmptiesMemoryAtOnce() async throws {
        let timing = DeviceTiming(idle: 600)
        _ = try await timing.readings(for: ["君は空へ"])
        XCTAssertTrue(timing.holdsMemory)
        timing.releaseMemory()
        // Queued behind it, a job finds its dictionary again.
        let again = try await timing.readings(for: ["君は空へ"])
        XCTAssertEqual(again.first?.romaji, "kimi wa sora e")
        timing.releaseMemory()
        for _ in 0 ..< 100 where timing.holdsMemory { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(timing.holdsMemory)
    }

    func testLastJobMayOutliveItsOwner() async throws {
        // Let go of while jobs run, so that the last one frees it on its own
        // queue: it must not wait for that queue.
        for _ in 0 ..< 20 {
            var timing: DeviceTiming? = DeviceTiming(idle: 0)
            timing?.releaseModel()
            let job = Task { [timing] in try await timing?.readings(for: ["夜空"]) }
            timing = nil
            _ = try await job.value
        }
    }
}
