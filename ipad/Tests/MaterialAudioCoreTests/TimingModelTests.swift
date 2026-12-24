// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import MaterialAudioCore

private final class MockModelDownloader: TimingModelDownloader, @unchecked Sendable {
    private let lock = NSLock()
    var calls: [(url: URL, resumeOffset: Int64, expectedSize: Int64)] = []
    var handler: @Sendable (URL, URL, Int64, Int64, @escaping @Sendable (Int64) -> Void) async throws -> Void

    init(handler: @escaping @Sendable (URL, URL, Int64, Int64, @escaping @Sendable (Int64) -> Void) async throws -> Void) {
        self.handler = handler
    }

    func download(from url: URL, to partURL: URL, resumeOffset: Int64, expectedSize: Int64,
                  progress: @escaping @Sendable (Int64) -> Void) async throws {
        lock.withLock { calls.append((url, resumeOffset, expectedSize)) }
        try await handler(url, partURL, resumeOffset, expectedSize, progress)
    }

    var recordedCalls: [(url: URL, resumeOffset: Int64, expectedSize: Int64)] {
        lock.withLock { calls }
    }
}

private func sha256Hex(_ data: Data) -> String {
    let digest = SHA256.hash(data: data)
    return digest.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
}

private func makeTempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ma-ai-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@MainActor
final class TimingModelTests: XCTestCase {
    func testHubertJapaneseSpecMatchesPCVerifiedMetadata() {
        let spec = TimingModel.Spec.hubertJapanese
        XCTAssertEqual(spec.id, "hubert-ja")
        XCTAssertEqual(spec.name, "Japanese HuBERT v4")
        XCTAssertEqual(spec.license, "Apache-2.0")
        XCTAssertEqual(spec.size, 121_989_701)
        XCTAssertEqual(spec.sha256, "bd1e2e2459528f1c33be0e8fef98754334dbbad9c4403322667e2feca3b8c177")
        XCTAssertEqual(spec.page.absoluteString,
                       "https://huggingface.co/mikasa0231/japanese-hubert-base-phoneme-ctc-v4-onnx")
        XCTAssertEqual(spec.downloadURL.absoluteString,
                       "https://huggingface.co/mikasa0231/japanese-hubert-base-phoneme-ctc-v4-onnx/resolve/1d6391f253afc3cb43c1acf527f3018bd8d01419/phoneme_ctc.onnx")
    }

    func testMmsSpecMatchesPCVerifiedMetadata() {
        let spec = TimingModel.Spec.mms300m
        XCTAssertEqual(spec.id, "mms-300m")
        XCTAssertEqual(spec.license, "CC BY-NC 4.0")
        XCTAssertEqual(spec.size, 356_289_622)
        XCTAssertEqual(spec.sha256, "bef3271b8f4496fd173da1d2392c4bc7d496e0245cf1e8700481f812795b4abe")
        XCTAssertEqual(spec.downloadURL.absoluteString,
                       "https://huggingface.co/romara-labs/mms-300m-1130-forced-aligner-ONNX/resolve/"
                           + "f515b917cf1f4f14d12a4768940cd8b4eb3e2119/model.q8.onnx")
        XCTAssertGreaterThan(spec.freeMemory, 704 * 1024 * 1024)
    }

    func testDownloadVerifiesSha256AndTransitionsToReady() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let payload = Data((0 ..< 4096).map { UInt8($0 & 0xFF) })
        let spec = TimingModel.Spec(
            id: "hubert-ja", name: "Japanese HuBERT v4", license: "Apache-2.0",
            repository: "mikasa0231/test", revision: "rev1", file: "phoneme_ctc.onnx",
            size: Int64(payload.count), sha256: sha256Hex(payload)
        )
        let downloader = MockModelDownloader { _, partURL, _, _, progress in
            progress(2048)
            try payload.write(to: partURL)
            progress(Int64(payload.count))
        }
        let model = TimingModel(directory: dir, spec: spec, downloader: downloader,
                                spareBytes: 0, availableSpace: { _ in 1_000_000 })
        XCTAssertEqual(model.state, .absent)
        XCTAssertFalse(model.isReady)

        var stateEvents = 0
        model.onStateChanged = { stateEvents += 1 }
        model.download()
        XCTAssertEqual(model.state, .downloading)
        await model.waitForWork()

        XCTAssertEqual(model.state, .ready)
        XCTAssertTrue(model.isReady)
        XCTAssertEqual(model.progress, 1)
        XCTAssertEqual(model.error, "")
        XCTAssertGreaterThanOrEqual(stateEvents, 3) // downloading -> checking -> ready
        XCTAssertEqual(try Data(contentsOf: model.path), payload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: model.partPath.path))

        // Re-initializing sees the verified file already on disk.
        let reloaded = TimingModel(directory: dir, spec: spec, downloader: downloader,
                                   spareBytes: 0, availableSpace: { _ in 1_000_000 })
        XCTAssertEqual(reloaded.state, .ready)
    }

    func testDamagedSha256RemovesPartAndReportsDamaged() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let payload = Data(repeating: 0xAA, count: 1024)
        let spec = TimingModel.Spec(
            id: "hubert-ja", name: "Test", license: "Apache-2.0",
            repository: "mikasa0231/test", revision: "rev1", file: "phoneme_ctc.onnx",
            size: Int64(payload.count), sha256: String(repeating: "0", count: 64)
        )
        let downloader = MockModelDownloader { _, partURL, _, _, _ in
            try payload.write(to: partURL)
        }
        let model = TimingModel(directory: dir, spec: spec, downloader: downloader,
                                spareBytes: 0, availableSpace: { _ in 1_000_000 })
        model.download()
        await model.waitForWork()

        XCTAssertEqual(model.state, .absent)
        XCTAssertEqual(model.error, "damaged")
        XCTAssertFalse(FileManager.default.fileExists(atPath: model.partPath.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: model.path.path))
    }

    func testResumeFromPartialFileAndRemoveCleansBothFiles() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let firstHalf = Data(repeating: 1, count: 512)
        let secondHalf = Data(repeating: 2, count: 512)
        let full = firstHalf + secondHalf
        let spec = TimingModel.Spec(
            id: "hubert-ja", name: "Test", license: "Apache-2.0",
            repository: "mikasa0231/test", revision: "rev1", file: "phoneme_ctc.onnx",
            size: Int64(full.count), sha256: sha256Hex(full)
        )
        let downloader = MockModelDownloader { _, partURL, offset, _, _ in
            XCTAssertEqual(offset, 512)
            let handle = try FileHandle(forWritingTo: partURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: secondHalf)
        }
        let model = TimingModel(directory: dir, spec: spec, downloader: downloader,
                                spareBytes: 0, availableSpace: { _ in 1_000_000 })
        try firstHalf.write(to: model.partPath)

        model.download()
        await model.waitForWork()
        XCTAssertEqual(model.state, .ready)
        XCTAssertEqual(downloader.recordedCalls.count, 1)
        XCTAssertEqual(downloader.recordedCalls[0].resumeOffset, 512)

        model.remove()
        XCTAssertEqual(model.state, .absent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: model.path.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: model.partPath.path))
    }

    func testCancelKeepsPartAndSpaceAndNetworkFailuresReportCorrectCodes() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let payload = Data(repeating: 3, count: 1024)
        let spec = TimingModel.Spec(
            id: "hubert-ja", name: "Test", license: "Apache-2.0",
            repository: "mikasa0231/test", revision: "rev1", file: "phoneme_ctc.onnx",
            size: Int64(payload.count), sha256: sha256Hex(payload)
        )

        // Insufficient space fails immediately without starting network download.
        let neverCalled = MockModelDownloader { _, _, _, _, _ in
            XCTFail("should not download without space")
        }
        let tight = TimingModel(directory: dir, spec: spec, downloader: neverCalled,
                                spareBytes: 1000, availableSpace: { _ in 500 })
        tight.download()
        XCTAssertEqual(tight.state, .absent)
        XCTAssertEqual(tight.error, "space")

        // Network failure reports "network".
        let failing = MockModelDownloader { _, _, _, _, _ in throw ModelDownloadError.network }
        let netModel = TimingModel(directory: dir, spec: spec, downloader: failing,
                                   spareBytes: 0, availableSpace: { _ in 1_000_000 })
        netModel.download()
        await netModel.waitForWork()
        XCTAssertEqual(netModel.state, .absent)
        XCTAssertEqual(netModel.error, "network")

        // Cancel during download keeps .part for later resume.
        let slow = MockModelDownloader { _, partURL, _, _, _ in
            try Data(repeating: 9, count: 256).write(to: partURL)
            try await Task.sleep(for: .seconds(5))
        }
        let cancelling = TimingModel(directory: dir, spec: spec, downloader: slow,
                                     spareBytes: 0, availableSpace: { _ in 1_000_000 })
        cancelling.download()
        try await Task.sleep(for: .milliseconds(30))
        cancelling.cancel()
        await cancelling.waitForWork()
        XCTAssertEqual(cancelling.state, .absent)
        XCTAssertEqual(cancelling.error, "")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cancelling.partPath.path))
    }
}
