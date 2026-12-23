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
}
