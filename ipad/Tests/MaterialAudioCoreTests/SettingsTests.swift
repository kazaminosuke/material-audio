// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

@MainActor
final class SettingsTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    private func write(_ json: String) throws {
        try Data(json.utf8).write(to: directory.appendingPathComponent("settings.json"))
    }

    func testKeepsChangesAndLimits() {
        let settings = Settings(directory: directory)
        settings.volume = 3
        XCTAssertEqual(settings.volume, 1)
        settings.crossfadeDurationSeconds = -4
        settings.shuffleMode = .spread
        settings.language = "ja"
        settings.lyricsTimingPlace = .device
        settings.latinTimingModel = true
        settings.historyPausedUntil = -1
        settings.songCacheMegabytes = 500
        settings.debuggingEnabled = true
        settings.moveExternalLyricsProvider("amll", by: -1)
        settings.setExternalLyricsProvider("vocadb", enabled: false)
        let again = Settings(directory: directory)
        XCTAssertEqual(again.crossfadeDurationSeconds, 1)
        XCTAssertEqual(again.shuffleMode, .spread)
        XCTAssertEqual(again.language, "ja")
        XCTAssertEqual(again.lyricsTimingPlace, .device)
        XCTAssertTrue(again.latinTimingModel)
        XCTAssertEqual(again.externalLyricsOrder.prefix(2), ["amll", "lyricsplus"])
        XCTAssertFalse(again.externalLyricsEnabledProviders.contains("vocadb"))
        XCTAssertFalse(again.isExternalLyricsProviderEnabled("vocadb"))
        XCTAssertTrue(again.activeExternalLyricsProviders.contains("amll"))
        XCTAssertFalse(again.activeExternalLyricsProviders.contains("vocadb"))
        XCTAssertTrue(again.anyVisualizerEnabled)
        XCTAssertEqual(again.historyPausedUntil, -1)
        XCTAssertEqual(again.songCacheMegabytes, 500)
        XCTAssertTrue(again.debuggingEnabled)
        XCTAssertEqual(again.volume, 1)
        again.resetExternalLyricsProviders()
        XCTAssertEqual(Settings(directory: directory).externalLyricsOrder, Settings.lyricsProviders)
    }

    func testResetIsANewAppAndIsKept() {
        let settings = Settings(directory: directory)
        XCTAssertFalse(settings.waveform)
        settings.language = "ja"
        settings.waveform = true
        settings.backdropBlur = 40
        settings.themeMode = .dark
        settings.externalLyricsOrder = Settings.lyricsProviders.reversed()
        settings.historyPausedUntil = -1
        settings.reset()
        for one in [settings, Settings(directory: directory)] {
            XCTAssertEqual(one.language, "")
            XCTAssertFalse(one.waveform)
            XCTAssertEqual(one.backdropBlur, 16)
            XCTAssertEqual(one.themeMode, .system)
            XCTAssertEqual(one.externalLyricsOrder, Settings.lyricsProviders)
            XCTAssertEqual(one.historyPausedUntil, -1, "a pause is no setting")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["settings.json"])
    }

    func testReadsTheEarlierAppsChoicesAndIgnoresNonsense() throws {
        try write(#"{"appearance":"dark","autoplay":false,"quality":2,"lyricsMode":"lines","externalLyrics":false,"#
            + #""automaticPCTiming":true,"backdropBlur":900,"shuffleMode":"nonsense","volume":"loud","#
            + #""externalLyricsOrder":["qqmusic","gone","qqmusic"]}"#)
        let settings = Settings(directory: directory)
        XCTAssertEqual(settings.themeMode, .dark)
        XCTAssertFalse(settings.youtubeAutoplay)
        XCTAssertEqual(settings.youtubeAudioQuality, .low)
        XCTAssertFalse(settings.wordLyrics)
        XCTAssertFalse(settings.externalLyricsEnabled)
        XCTAssertEqual(settings.lyricsTimingMode, .always)
        XCTAssertEqual(settings.backdropBlur, 60)
        XCTAssertEqual(settings.shuffleMode, .random)
        XCTAssertEqual(settings.volume, 1)
        XCTAssertEqual(settings.externalLyricsOrder.first, "qqmusic")
        XCTAssertEqual(settings.externalLyricsOrder.count, Settings.lyricsProviders.count)
    }

    func testTranslatesWithThePCsKeys() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../translations/ja.json").standardized
        defer { Strings.use(language: "en", catalogues: []) }
        XCTAssertEqual(tr("%n songs", n: 3), "3 songs")
        XCTAssertEqual(tr("No Results for “%1”", "50% %2"), "No Results for “50% %2”")
        Strings.use(language: "ja", catalogues: [root])
        XCTAssertEqual(tr("%n songs", n: 1200), "1,200 曲")
        XCTAssertNotEqual(tr("No Results for “%1”", "x"), "No Results for “x”")
        XCTAssertEqual(tr("A text nobody has written"), "A text nobody has written")
    }
}
