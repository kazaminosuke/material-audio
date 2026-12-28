// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import MaterialAudioCore

private final class ToolsStubProvider: LyricsProviderClient, @unchecked Sendable {
    private let lock = NSLock()
    var youtube: [String: String] = [:]
    var translationCalls: [([String], String, String)] = []
    var translateHandler: (@Sendable ([String], String, String) async throws -> [String])?

    func youtubeLyrics(videoID: String) async throws -> String {
        guard let text = youtube[videoID] else { throw URLError(.resourceUnavailable) }
        return text
    }
    func externalLyrics(query: ExternalLyricsQuery) async throws -> String { throw URLError(.resourceUnavailable) }
    func lyricsCandidates(query: ExternalLyricsQuery) async throws -> String { #"{"items":[],"unreachable":[]}"# }
    func translateLyrics(lines: [String], targetLanguage: String, sourceLanguage: String) async throws -> [String] {
        let handler = lock.withLock { () -> (@Sendable ([String], String, String) async throws -> [String])? in
            translationCalls.append((lines, targetLanguage, sourceLanguage))
            return translateHandler
        }
        if let handler {
            return try await handler(lines, targetLanguage, sourceLanguage)
        }
        return lines.map { "\(targetLanguage):\($0)" }
    }

    var recordedTranslationCalls: [([String], String, String)] {
        lock.withLock { translationCalls }
    }
}

private final class MockDeviceEngine: DeviceTimingEngine, @unchecked Sendable {
    private let lock = NSLock()
    var timingCalls: [DeviceTimingRequest] = []
    var timeHandler: @Sendable (DeviceTimingRequest, Data, @escaping @Sendable (Double) -> Void) async throws -> DeviceTimingOutput
    var readingsHandler: @Sendable ([String]) async throws -> [SongLyrics.Reading]
    var spellingHandler: @Sendable ([String]) async throws -> [SpellingChange]

    init(time: @escaping @Sendable (DeviceTimingRequest, Data, @escaping @Sendable (Double) -> Void) async throws -> DeviceTimingOutput = { req, _, progress in
             progress(0.5)
             let lines = req.lines.enumerated().map { i, text in
                 let s = 1500 + i * 3000
                 return DeviceTimingLine(start: s, end: s + 2000, heard: true, confidence: 0.9, words: [
                     DeviceTimingWord(at: 0, length: max(1, text.utf16.count), start: s, end: s + 2000),
                 ])
             }
             return DeviceTimingOutput(lines: lines, confidence: 0.9, anchored: true, offset: 500, backend: "rten-cpu")
         },
         readings: @escaping @Sendable ([String]) async throws -> [SongLyrics.Reading] = { lines in
             lines.map { _ in SongLyrics.Reading(romaji: "kimi wa sora e", ruby: [SongLyrics.Ruby(at: 0, length: 1, kana: "きみ")]) }
         },
         spelling: @escaping @Sendable ([String]) async throws -> [SpellingChange] = { _ in [] }) {
        self.timeHandler = time
        self.readingsHandler = readings
        self.spellingHandler = spelling
    }

    func time(_ request: DeviceTimingRequest, pcm: Data,
              progress: @escaping @Sendable (Double) -> Void) async throws -> DeviceTimingOutput {
        lock.withLock { timingCalls.append(request) }
        return try await timeHandler(request, pcm, progress)
    }
    func readings(for lines: [String]) async throws -> [SongLyrics.Reading] { try await readingsHandler(lines) }
    func spelling(for lines: [String]) async throws -> [SpellingChange] { try await spellingHandler(lines) }
    func releaseModel() {}

    var recordedTimingCalls: [DeviceTimingRequest] { lock.withLock { timingCalls } }
}

private final class MockRemoteAligner: RemoteLyricsAligner, @unchecked Sendable {
    private let lock = NSLock()
    var calls: [AlignRequest] = []
    var handler: @Sendable (AlignRequest) async throws -> AlignResult

    init(handler: @escaping @Sendable (AlignRequest) async throws -> AlignResult = { req in
        let lines = req.lines.enumerated().map { i, text in
            let s = 2000 + i * 2500
            return LyricLine(startMs: s, endMs: s + 1800, text: text, words: [
                LyricWord(startMs: s, endMs: s + 900, at: 0, length: 1),
                LyricWord(startMs: s + 900, endMs: s + 1800, at: 1, length: max(1, text.utf16.count - 1)),
            ], hasKnownEnd: true)
        }
        return AlignResult(lyrics: Lyrics(lines: lines, synchronized: true), model: "w2v-bert-lyrics")
    }) {
        self.handler = handler
    }

    func align(_ request: AlignRequest, endpoint: AlignEndpoint, waiting: @escaping @Sendable () -> Void,
               progress: @escaping @Sendable (Double) -> Void) async throws -> AlignResult {
        lock.withLock { calls.append(request) }
        progress(0.5)
        return try await handler(request)
    }

    func session(endpoint: AlignEndpoint, waiting: @escaping @Sendable () -> Void) async throws -> YouTubeSession {
        YouTubeSession(cookies: [:], userAgent: "Test")
    }

    var recordedCalls: [AlignRequest] { lock.withLock { calls } }
}

private func makeToolsTempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ma-tools-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@MainActor
private func makeReadyLatinModel(in dir: URL) -> TimingModel {
    let spec = TimingModel.Spec(id: "mms-300m", name: "MMS 300M", license: "CC BY-NC 4.0",
                                repository: "romara-labs/test", revision: "rev", file: "model.q8.onnx",
                                size: 64, sha256: "", freeMemory: 900)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? Data(count: 64).write(to: dir.appendingPathComponent("mms-300m.onnx"))
    return TimingModel(directory: dir, spec: spec, spareBytes: 0, availableSpace: { _ in 1_000_000 })
}

@MainActor
private func makeReadyModel(in dir: URL) -> TimingModel {
    let payload = Data(repeating: 0x55, count: 64)
    let digest = SHA256.hash(data: payload).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    let spec = TimingModel.Spec(id: "hubert-ja", name: "Japanese HuBERT v4", license: "Apache-2.0",
                                repository: "mikasa0231/test", revision: "rev", file: "phoneme_ctc.onnx",
                                size: Int64(payload.count), sha256: digest)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? payload.write(to: dir.appendingPathComponent("hubert-ja.onnx"))
    return TimingModel(directory: dir, spec: spec, spareBytes: 0, availableSpace: { _ in 1_000_000 })
}

@MainActor
final class LyricsToolsTests: XCTestCase {
    func testModeRoutingDevicePCAndAutomatic() async {
        let dir = makeToolsTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = Settings(directory: dir)
        settings.externalLyricsEnabled = false
        let store = LyricsStore(directory: dir.appendingPathComponent("Lyrics", isDirectory: true))
        let provider = ToolsStubProvider()
        provider.youtube["jp"] = #"{"source":"YTM","timed":false,"lines":[{"text":"君は空を見上げた"}]}"#
        provider.youtube["en"] = #"{"source":"YTM","timed":false,"lines":[{"text":"Hello world tonight"}]}"#

        let songLyrics = SongLyrics(settings: settings, store: store, providerClient: provider)
        let absentModel = TimingModel(directory: dir.appendingPathComponent("Models", isDirectory: true),
                                      spareBytes: 0, availableSpace: { _ in 1_000_000 })
        var pcPaired = false
        let endpoint = AlignEndpoint(host: "192.168.1.5", port: 24864, secret: Data(count: 16))
        let tools = LyricsTools(
            lyrics: songLyrics, settings: settings, timingModel: absentModel,
            deviceTiming: MockDeviceEngine(), pcAligner: MockRemoteAligner(),
            audioSource: ClosureTimingAudioSource { _, _ in Data(count: 64_000) },
            isPCPaired: { pcPaired },
            pcEndpoint: { pcPaired ? endpoint : nil },
            prepareDebounceMs: 0
        )

        let jpTrack = Track(id: "jp", title: "JP", artist: "A", durationMs: 30_000, source: .youtube("jp"))
        let enTrack = Track(id: "en", title: "EN", artist: "B", durationMs: 30_000, source: .youtube("en"))

        // Japanese song, automatic, neither ready -> nil place with problem, but inline
        // on-device HuBERT download is offered (canTime == true, timingAbstained == false).
        songLyrics.trackChanged(to: jpTrack, durationMs: 30_000)
        await songLyrics.waitForLoad()
        XCTAssertTrue(tools.japanese)
        XCTAssertNil(tools.place)
        XCTAssertTrue(tools.canTime)
        XCTAssertFalse(tools.timingAbstained)
        XCTAssertFalse(tools.placeProblem.isEmpty)

        // Switching to .pc while unpaired reflects immediately without calling settingsChanged()
        // and abstains cleanly (no inline on-device download offer for PC-only mode).
        settings.lyricsTimingPlace = .pc
        XCTAssertNil(tools.place)
        XCTAssertFalse(tools.canTime)
        XCTAssertTrue(tools.timingAbstained)
        XCTAssertFalse(tools.placeProblem.isEmpty)

        // Pair PC -> automatic falls back to .pc.
        settings.lyricsTimingPlace = .automatic
        pcPaired = true
        tools.pcLinkChanged()
        XCTAssertEqual(tools.place, .pc)
        XCTAssertTrue(tools.canTime)
        XCTAssertFalse(tools.timingAbstained)

        // Forced .device with absent model on JP song -> nil place, inline download offer active.
        settings.lyricsTimingPlace = .device
        XCTAssertNil(tools.place)
        XCTAssertTrue(tools.canTime)
        XCTAssertFalse(tools.timingAbstained)

        // With ready HuBERT model: Japanese -> .device, English -> nil (.device) or .pc (.automatic).
        let readyModel = makeReadyModel(in: dir.appendingPathComponent("ReadyModels", isDirectory: true))
        let toolsWithModel = LyricsTools(
            lyrics: songLyrics, settings: settings, timingModel: readyModel,
            deviceTiming: MockDeviceEngine(), pcAligner: MockRemoteAligner(),
            audioSource: ClosureTimingAudioSource { _, _ in Data(count: 64_000) },
            isPCPaired: { pcPaired },
            pcEndpoint: { pcPaired ? endpoint : nil },
            prepareDebounceMs: 0
        )
        settings.lyricsTimingPlace = .automatic
        XCTAssertEqual(toolsWithModel.place, .device)

        songLyrics.trackChanged(to: enTrack, durationMs: 30_000)
        await songLyrics.waitForLoad()
        XCTAssertFalse(toolsWithModel.japanese)
        XCTAssertEqual(toolsWithModel.place, .pc)

        // English song forced to .device -> abstains cleanly.
        settings.lyricsTimingPlace = .device
        XCTAssertNil(toolsWithModel.place)
        XCTAssertFalse(toolsWithModel.canTime)
        XCTAssertTrue(toolsWithModel.timingAbstained)
        XCTAssertFalse(toolsWithModel.placeProblem.isEmpty)

        settings.lyricsTimingPlace = .pc
        pcPaired = false
        toolsWithModel.settingsChanged()
        XCTAssertNil(toolsWithModel.place)
        XCTAssertFalse(toolsWithModel.canTime)
        XCTAssertTrue(toolsWithModel.timingAbstained)
        XCTAssertFalse(toolsWithModel.placeProblem.isEmpty)
    }

    /// MMS is used only when turned on, only for Latin letters and only to
    /// correct times that are there already.
    func testLatinModelOnlyCorrectsAndOnlyWhenTurnedOn() async {
        let dir = makeToolsTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = Settings(directory: dir)
        settings.externalLyricsEnabled = false
        let store = LyricsStore(directory: dir.appendingPathComponent("Lyrics", isDirectory: true))
        let provider = ToolsStubProvider()
        provider.youtube["timed"] = #"{"source":"YTM","timed":true,"lines":[{"startMs":1000,"endMs":3000,"text":"Hello world"},{"startMs":4000,"endMs":6000,"text":"tonight we sing"}]}"#
        provider.youtube["plain"] = #"{"source":"YTM","timed":false,"lines":[{"text":"Hello world tonight"}]}"#
        provider.youtube["jp"] = #"{"source":"YTM","timed":true,"lines":[{"startMs":1000,"endMs":3000,"text":"君は空へ"}]}"#

        let songLyrics = SongLyrics(settings: settings, store: store, providerClient: provider)
        let models = dir.appendingPathComponent("Models", isDirectory: true)
        let latin = makeReadyLatinModel(in: models)
        let device = MockDeviceEngine()
        var pcPaired = false
        let endpoint = AlignEndpoint(host: "192.168.1.5", port: 24864, secret: Data(count: 16))
        let tools = LyricsTools(
            lyrics: songLyrics, settings: settings, timingModel: makeReadyModel(in: models),
            latinTimingModel: latin, deviceTiming: device, pcAligner: MockRemoteAligner(),
            audioSource: ClosureTimingAudioSource { _, _ in Data(count: 64_000) },
            isPCPaired: { pcPaired },
            pcEndpoint: { pcPaired ? endpoint : nil },
            prepareDebounceMs: 0
        )
        func play(_ id: String) async {
            songLyrics.trackChanged(to: Track(id: id, title: id, artist: "A", durationMs: 20_000, source: .youtube(id)),
                                    durationMs: 20_000)
            await songLyrics.waitForLoad()
        }

        // There, but not asked for.
        await play("timed")
        XCTAssertNil(tools.place)
        XCTAssertTrue(tools.placeProblem.contains("MMS 300M"))
        pcPaired = true
        tools.pcLinkChanged()
        XCTAssertEqual(tools.place, .pc)

        settings.latinTimingModel = true
        tools.settingsChanged()
        XCTAssertEqual(tools.place, .device)
        XCTAssertEqual(tools.deviceModelName, "MMS 300M")
        tools.timeLyrics()
        await tools.waitForWork()
        XCTAssertEqual(device.recordedTimingCalls.count, 1)
        XCTAssertEqual(device.recordedTimingCalls.last?.modelId, "mms-300m")
        XCTAssertEqual(device.recordedTimingCalls.last?.modelPath, latin.path.path)
        XCTAssertEqual(device.recordedTimingCalls.last?.freeMemory, 900)
        XCTAssertEqual(device.recordedTimingCalls.last?.known, [1000, 4000])
        XCTAssertEqual(tools.timingBackend?.model, "mms-300m")
        tools.discard()

        // From scratch is for the PC, and for nobody without one.
        XCTAssertTrue(tools.canTimeAnew)
        tools.timeAnew()
        await tools.waitForWork()
        XCTAssertEqual(tools.timingBackend?.place, .pc)
        XCTAssertEqual(device.recordedTimingCalls.count, 1)
        tools.discard()
        pcPaired = false
        tools.pcLinkChanged()
        XCTAssertFalse(tools.canTimeAnew)
        XCTAssertTrue(tools.canTime)

        await play("plain")
        XCTAssertNil(tools.place)
        XCTAssertFalse(tools.canTime)

        // Japanese stays with its own model.
        await play("jp")
        XCTAssertEqual(tools.place, .device)
        XCTAssertEqual(tools.deviceModelName, "Japanese HuBERT v4")
        XCTAssertTrue(tools.canTimeAnew)
    }

    func testManualTimingPreviewKeepDiscardAndUndoOnDeviceAndPC() async {
        let dir = makeToolsTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = Settings(directory: dir)
        settings.externalLyricsEnabled = false
        let store = LyricsStore(directory: dir.appendingPathComponent("Lyrics", isDirectory: true))
        let provider = ToolsStubProvider()
        provider.youtube["jp"] = #"{"source":"YTM","timed":true,"lines":[{"startMs":1000,"endMs":3000,"text":"君は空へ"},{"startMs":4000,"endMs":6000,"text":"夢を見る"}]}"#

        let songLyrics = SongLyrics(settings: settings, store: store, providerClient: provider)
        let model = makeReadyModel(in: dir.appendingPathComponent("Models", isDirectory: true))
        let device = MockDeviceEngine()
        let remote = MockRemoteAligner()
        let endpoint = AlignEndpoint(host: "192.168.1.5", port: 24864, secret: Data(count: 16))
        let tools = LyricsTools(
            lyrics: songLyrics, settings: settings, timingModel: model,
            deviceTiming: device, pcAligner: remote,
            audioSource: ClosureTimingAudioSource { _, _ in Data(count: 64_000) },
            isPCPaired: { true },
            pcEndpoint: { endpoint },
            prepareDebounceMs: 0
        )

        let track = Track(id: "jp", title: "JP", artist: "A", durationMs: 20_000, source: .youtube("jp"))
        songLyrics.trackChanged(to: track, durationMs: 20_000)
        await songLyrics.waitForLoad()

        // 1. On-device manual timing -> preview -> discard restores original.
        settings.lyricsTimingPlace = .device
        tools.settingsChanged()
        tools.timeLyrics()
        await tools.waitForWork()

        XCTAssertEqual(tools.job, .none)
        XCTAssertEqual(tools.error, "")
        XCTAssertTrue(tools.previewing)
        XCTAssertTrue(tools.manualPreview)
        XCTAssertEqual(tools.lastPlace, .device)
        XCTAssertEqual(device.recordedTimingCalls.count, 1)
        XCTAssertEqual(songLyrics.lines.first?.startMs, 1500)

        tools.discard()
        XCTAssertFalse(tools.previewing)
        XCTAssertNil(tools.lastPlace)
        XCTAssertEqual(songLyrics.lines.first?.startMs, 1000)

        // 2. PC SA01 manual timeAnew -> preview -> keep -> undo restores prior lyrics.
        settings.lyricsTimingPlace = .pc
        tools.settingsChanged()
        tools.timeAnew()
        await tools.waitForWork()

        XCTAssertTrue(tools.manualPreview)
        XCTAssertEqual(tools.lastPlace, .pc)
        XCTAssertEqual(remote.recordedCalls.count, 1)
        XCTAssertNil(remote.recordedCalls[0].known)

        tools.keep()
        await songLyrics.waitForLoad()
        XCTAssertFalse(tools.previewing)
        XCTAssertTrue(tools.canUndo)
        XCTAssertTrue(songLyrics.hasLocal)
        XCTAssertEqual(songLyrics.lines.first?.startMs, 2000)

        tools.undo()
        await songLyrics.waitForLoad()
        XCTAssertFalse(tools.canUndo)
        XCTAssertFalse(songLyrics.hasLocal)
        XCTAssertEqual(songLyrics.lines.first?.startMs, 1000)
    }

    func testReadingsAndSpellingCheckAndApplyCorrections() async {
        let dir = makeToolsTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = Settings(directory: dir)
        settings.externalLyricsEnabled = false
        let store = LyricsStore(directory: dir.appendingPathComponent("Lyrics", isDirectory: true))
        let provider = ToolsStubProvider()
        provider.youtube["jp"] = #"{"source":"YTM","timed":true,"lines":[{"startMs":1000,"endMs":3000,"text":"君を爱してる"},{"startMs":4000,"endMs":6000,"text":"君を爱してる"}]}"#

        let songLyrics = SongLyrics(settings: settings, store: store, providerClient: provider)
        let model = makeReadyModel(in: dir.appendingPathComponent("Models", isDirectory: true))
        let engine = MockDeviceEngine(spelling: { lines in
            lines.enumerated().map { SpellingChange(line: $0.offset, text: "君を愛してる") }
        })
        let tools = LyricsTools(
            lyrics: songLyrics, settings: settings, timingModel: model,
            deviceTiming: engine, pcAligner: MockRemoteAligner(),
            audioSource: ClosureTimingAudioSource { _, _ in Data(count: 64_000) },
            isPCPaired: { false }, pcEndpoint: { nil },
            prepareDebounceMs: 0
        )

        let track = Track(id: "jp", title: "JP", artist: "A", durationMs: 20_000, source: .youtube("jp"))
        songLyrics.trackChanged(to: track, durationMs: 20_000)
        await songLyrics.waitForLoad()

        // Readings trigger once viewed and reading != .off.
        tools.reading = .furigana
        tools.setViewed("panel", true)
        await tools.waitForWork()
        XCTAssertEqual(songLyrics.readings.count, songLyrics.lines.count)
        XCTAssertEqual(songLyrics.readings[0].ruby.first?.kana, "きみ")

        tools.reading = .off
        XCTAssertTrue(songLyrics.readings.isEmpty)

        // Spelling check deduplicates identical pairs in `corrections` while keeping full `correctionCount`.
        tools.checkSpelling()
        await tools.waitForWork()
        XCTAssertEqual(tools.corrections.count, 1)
        XCTAssertEqual(tools.corrections[0].before, "君を爱してる")
        XCTAssertEqual(tools.corrections[0].after, "君を愛してる")
        XCTAssertEqual(tools.correctionCount, 2)

        tools.applyCorrections()
        await songLyrics.waitForLoad()
        XCTAssertEqual(songLyrics.lines.filter { !$0.rest }.map(\.text), ["君を愛してる", "君を愛してる"])
        XCTAssertTrue(tools.corrections.isEmpty)
        XCTAssertTrue(tools.canUndo)
    }

    func testAutomaticBackgroundPreparationAppliesSilentPreview() async {
        let dir = makeToolsTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = Settings(directory: dir)
        settings.externalLyricsEnabled = false
        settings.lyricsTimingMode = .always
        settings.lyricsTimingScope = .untimedOnly
        settings.lyricsTimingPlace = .device

        let store = LyricsStore(directory: dir.appendingPathComponent("Lyrics", isDirectory: true))
        let provider = ToolsStubProvider()
        provider.youtube["jp"] = #"{"source":"YTM","timed":false,"lines":[{"text":"君は空へ"},{"text":"星が光る"}]}"#

        let songLyrics = SongLyrics(settings: settings, store: store, providerClient: provider)
        let model = makeReadyModel(in: dir.appendingPathComponent("Models", isDirectory: true))
        let tools = LyricsTools(
            lyrics: songLyrics, settings: settings, timingModel: model,
            deviceTiming: MockDeviceEngine(), pcAligner: MockRemoteAligner(),
            audioSource: ClosureTimingAudioSource { _, _ in Data(count: 64_000) },
            isPCPaired: { false }, pcEndpoint: { nil },
            prepareDebounceMs: 0
        )

        let track = Track(id: "jp", title: "JP", artist: "A", durationMs: 20_000, source: .youtube("jp"))
        songLyrics.trackChanged(to: track, durationMs: 20_000)
        await songLyrics.waitForLoad()
        songLyrics.playbackUpdated(positionMs: 1000, durationMs: 20_000, playing: true, loading: false)
        await tools.waitForWork()

        XCTAssertTrue(tools.previewing)
        XCTAssertFalse(tools.manualPreview) // automatic preview stays quiet
        XCTAssertEqual(tools.lastPlace, .device)
        XCTAssertEqual(tools.preparationStatus.first?.state, "applied")
    }

    func testNothingIsTimedAheadOnThisIPadInTheBackground() async {
        let dir = makeToolsTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = Settings(directory: dir)
        settings.externalLyricsEnabled = false
        settings.lyricsTimingMode = .always
        settings.lyricsTimingScope = .untimedOnly
        settings.lyricsTimingPlace = .device

        let store = LyricsStore(directory: dir.appendingPathComponent("Lyrics", isDirectory: true))
        let provider = ToolsStubProvider()
        provider.youtube["jp"] = #"{"source":"YTM","timed":false,"lines":[{"text":"君は空へ"},{"text":"星が光る"}]}"#
        let songLyrics = SongLyrics(settings: settings, store: store, providerClient: provider)
        let device = MockDeviceEngine()
        let tools = LyricsTools(
            lyrics: songLyrics, settings: settings,
            timingModel: makeReadyModel(in: dir.appendingPathComponent("Models", isDirectory: true)),
            deviceTiming: device, pcAligner: MockRemoteAligner(),
            audioSource: ClosureTimingAudioSource { _, _ in Data(count: 64_000) },
            isPCPaired: { false }, pcEndpoint: { nil },
            prepareDebounceMs: 0
        )
        tools.setInBackground(true)

        let track = Track(id: "jp", title: "JP", artist: "A", durationMs: 20_000, source: .youtube("jp"))
        songLyrics.trackChanged(to: track, durationMs: 20_000)
        await songLyrics.waitForLoad()
        songLyrics.playbackUpdated(positionMs: 1000, durationMs: 20_000, playing: true, loading: false)
        await tools.waitForWork()
        XCTAssertTrue(device.recordedTimingCalls.isEmpty)
        XCTAssertFalse(tools.previewing)

        tools.setInBackground(false)
        await tools.waitForWork()
        XCTAssertEqual(device.recordedTimingCalls.count, 1)
        XCTAssertTrue(tools.previewing)
    }

    func testPCFindingNothingToCorrectIsNoError() async {
        let dir = makeToolsTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = Settings(directory: dir)
        settings.externalLyricsEnabled = false
        settings.lyricsTimingPlace = .pc
        let store = LyricsStore(directory: dir.appendingPathComponent("Lyrics", isDirectory: true))
        let provider = ToolsStubProvider()
        provider.youtube["en"] = #"{"source":"YTM","timed":true,"lines":[{"startMs":1000,"endMs":3000,"text":"Hello world"}]}"#
        let songLyrics = SongLyrics(settings: settings, store: store, providerClient: provider)
        let endpoint = AlignEndpoint(host: "192.168.1.5", port: 24864, secret: Data(count: 16))
        let tools = LyricsTools(
            lyrics: songLyrics, settings: settings,
            timingModel: TimingModel(directory: dir.appendingPathComponent("Models", isDirectory: true)),
            deviceTiming: MockDeviceEngine(),
            pcAligner: MockRemoteAligner { _ in throw AlignError.refused("unchanged") },
            audioSource: ClosureTimingAudioSource { _, _ in Data(count: 64_000) },
            isPCPaired: { true }, pcEndpoint: { endpoint },
            prepareDebounceMs: 0
        )
        let track = Track(id: "en", title: "EN", artist: "A", durationMs: 20_000, source: .youtube("en"))
        songLyrics.trackChanged(to: track, durationMs: 20_000)
        await songLyrics.waitForLoad()
        tools.timeLyrics()
        await tools.waitForWork()
        XCTAssertEqual(tools.error, "")
        XCTAssertFalse(tools.outcome.isEmpty)
    }

    func testAPCThatSaysNoIsExplainedAndNotAskedForTheNextSong() async throws {
        let dir = makeToolsTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = Settings(directory: dir)
        settings.externalLyricsEnabled = false
        settings.lyricsTimingMode = .always
        settings.lyricsTimingScope = .untimedOnly
        settings.lyricsTimingPlace = .pc
        let provider = ToolsStubProvider()
        for id in ["a", "b"] {
            provider.youtube[id] = #"{"source":"YTM","timed":false,"lines":[{"text":"Hello world"}]}"#
        }
        let songLyrics = SongLyrics(settings: settings,
                                    store: LyricsStore(directory: dir.appendingPathComponent("Lyrics", isDirectory: true)),
                                    providerClient: provider)
        let endpoint = AlignEndpoint(host: "192.168.1.5", port: 31_001, secret: Data(count: 16))
        let aligner = MockRemoteAligner { _ in throw AlignError.refused("denied") }
        let tools = LyricsTools(
            lyrics: songLyrics, settings: settings,
            timingModel: TimingModel(directory: dir.appendingPathComponent("Models", isDirectory: true)),
            deviceTiming: MockDeviceEngine(), pcAligner: aligner,
            audioSource: ClosureTimingAudioSource { _, _ in Data(count: 64_000) },
            isPCPaired: { true }, pcEndpoint: { endpoint },
            prepareDebounceMs: 0
        )
        for id in ["a", "b"] {
            songLyrics.trackChanged(to: Track(id: id, title: id, artist: "A", durationMs: 20_000, source: .youtube(id)),
                                    durationMs: 20_000)
            await songLyrics.waitForLoad()
            songLyrics.playbackUpdated(positionMs: 1000, durationMs: 20_000, playing: true, loading: false)
            await tools.waitForWork()
            XCTAssertEqual(tools.preparationStatus.first?.state, "denied")
        }
        XCTAssertEqual(aligner.calls.count, 1)
        // asked for by hand, it is asked again, and says why it was not done
        tools.timeLyrics()
        await tools.waitForWork()
        XCTAssertEqual(aligner.calls.count, 2)
        XCTAssertEqual(tools.error, LyricsTools.alignErrorMessage(.refused("denied")))
        aligner.handler = { _ in throw AlignError.unreachable }
        tools.timeLyrics()
        await tools.waitForWork()
        XCTAssertTrue(tools.error.contains("31001/tcp"), tools.error)
        XCTAssertFalse(tools.awaitingApproval)
    }

    func testOnlineTranslationCachesSkipsSameLanguageAndHandlesErrors() async {
        let dir = makeToolsTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = Settings(directory: dir)
        settings.externalLyricsEnabled = false
        let store = LyricsStore(directory: dir.appendingPathComponent("Lyrics", isDirectory: true))
        let cacheDir = dir.appendingPathComponent("Translations", isDirectory: true)
        let provider = ToolsStubProvider()
        provider.youtube["en"] = #"{"source":"YTM","timed":true,"lines":[{"startMs":1000,"endMs":3000,"text":"You and I"},{"startMs":4000,"endMs":6000,"text":"the night is young"}]}"#

        let songLyrics = SongLyrics(settings: settings, store: store, providerClient: provider)
        let tools = LyricsTools(
            lyrics: songLyrics,
            settings: settings,
            timingModel: TimingModel(directory: dir.appendingPathComponent("Models", isDirectory: true)),
            deviceTiming: MockDeviceEngine(),
            pcAligner: MockRemoteAligner(),
            audioSource: ClosureTimingAudioSource { _, _ in Data(count: 64_000) },
            isPCPaired: { false },
            pcEndpoint: { nil },
            providerClient: provider,
            translationCacheDirectory: cacheDir,
            prepareDebounceMs: 0
        )
        tools.setAppLanguage("en-US")
        XCTAssertEqual(tools.translationLanguage, "en")
        XCTAssertEqual(LyricsTools.languages.count, 11)

        let track = Track(id: "en", title: "EN", artist: "Artist", durationMs: 20_000, source: .youtube("en"))
        songLyrics.trackChanged(to: track, durationMs: 20_000)
        await songLyrics.waitForLoad()

        // Unseen lyrics do not trigger network translation.
        tools.translationLanguage = "ja"
        tools.showsTranslation = true
        await tools.waitForWork()
        XCTAssertTrue(provider.recordedTranslationCalls.isEmpty)
        XCTAssertTrue(songLyrics.translations.isEmpty)

        // Marking viewed triggers translation and populates SongLyrics.translations.
        tools.setViewed("panel", true)
        await tools.waitForWork()
        XCTAssertEqual(provider.recordedTranslationCalls.count, 1)
        XCTAssertEqual(provider.recordedTranslationCalls[0].0, ["You and I", "the night is young"])
        XCTAssertEqual(provider.recordedTranslationCalls[0].1, "ja")
        XCTAssertEqual(provider.recordedTranslationCalls[0].2, "en")
        // Lyrics.markRests() adds a trailing rest cue for the 20 s track; it stays untranslated ("")
        XCTAssertEqual(songLyrics.translations, ["ja:You and I", "ja:the night is young", ""])
        XCTAssertEqual(tools.job, .none)
        XCTAssertTrue(tools.error.isEmpty)

        // Turning off clears translations; turning back on while unseen reads from SHA-256 disk cache.
        tools.showsTranslation = false
        XCTAssertTrue(songLyrics.translations.isEmpty)
        tools.setViewed("panel", false)
        tools.showsTranslation = true
        XCTAssertEqual(songLyrics.translations, ["ja:You and I", "ja:the night is young", ""])
        XCTAssertEqual(provider.recordedTranslationCalls.count, 1)

        // Switching target to the lyrics' own language skips translation cleanly.
        tools.translationLanguage = "en"
        XCTAssertTrue(tools.alreadyTranslated)
        XCTAssertTrue(songLyrics.translations.isEmpty)
        XCTAssertEqual(provider.recordedTranslationCalls.count, 1)

        // Failure is reported once without retry loops when re-viewing.
        provider.translateHandler = { _, _, _ in throw URLError(.notConnectedToInternet) }
        tools.setViewed("panel", true)
        tools.translationLanguage = "de"
        await tools.waitForWork()
        XCTAssertEqual(provider.recordedTranslationCalls.count, 2)
        XCTAssertFalse(tools.error.isEmpty)
        tools.dismiss()
        tools.setViewed("panel", false)
        tools.setViewed("panel", true)
        await tools.waitForWork()
        XCTAssertEqual(provider.recordedTranslationCalls.count, 2)
        XCTAssertTrue(tools.error.isEmpty)
    }
}
