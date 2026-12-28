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
        settings.youtubeAutoplayMode = .library
        settings.playerBarControlsSide = .right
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
        XCTAssertEqual(again.youtubeAutoplayMode, .library)
        XCTAssertEqual(again.playerBarControlsSide, .right)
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
        settings.youtubeAutoplayMode = .library
        settings.playerBarControlsSide = .right
        settings.externalLyricsOrder = Settings.lyricsProviders.reversed()
        settings.historyPausedUntil = -1
        settings.reset()
        for one in [settings, Settings(directory: directory)] {
            XCTAssertEqual(one.language, "")
            XCTAssertFalse(one.waveform)
            XCTAssertEqual(one.backdropBlur, 16)
            XCTAssertEqual(one.themeMode, .system)
            XCTAssertEqual(one.youtubeAutoplayMode, .radio)
            XCTAssertEqual(one.playerBarControlsSide, .left)
            XCTAssertEqual(one.externalLyricsOrder, Settings.lyricsProviders)
            XCTAssertEqual(one.historyPausedUntil, -1, "a pause is no setting")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["settings.json"])
    }

    func testReadsTheEarlierAppsChoicesAndIgnoresNonsense() throws {
        try write(#"{"appearance":"dark","autoplay":false,"quality":2,"lyricsMode":"lines","externalLyrics":false,"#
            + #""automaticPCTiming":true,"backdropBlur":900,"shuffleMode":"nonsense","youtubeAutoplayMode":"bogus","#
            + #""volume":"loud","externalLyricsOrder":["qqmusic","gone","qqmusic"]}"#)
        let settings = Settings(directory: directory)
        XCTAssertEqual(settings.themeMode, .dark)
        XCTAssertFalse(settings.youtubeAutoplay)
        XCTAssertEqual(settings.youtubeAudioQuality, .low)
        XCTAssertFalse(settings.wordLyrics)
        XCTAssertFalse(settings.externalLyricsEnabled)
        XCTAssertEqual(settings.lyricsTimingMode, .always)
        XCTAssertEqual(settings.backdropBlur, 60)
        XCTAssertEqual(settings.shuffleMode, .random)
        XCTAssertEqual(settings.youtubeAutoplayMode, .radio)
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

    func testAllLyricsProvidersEnabledByDefaultAndMigratedSafely() throws {
        let optIn = ["genius", "utaten", "utanet", "jlyric"]
        let fresh = Settings(directory: directory)
        XCTAssertEqual(Settings.usualLyricsProviders.count, 16)
        XCTAssertEqual(Settings.lyricsProviders, Settings.usualLyricsProviders + optIn)
        XCTAssertEqual(fresh.activeExternalLyricsProviders, Settings.usualLyricsProviders)
        XCTAssertEqual(fresh.externalLyricsOrder, Settings.lyricsProviders)
        XCTAssertTrue(fresh.externalLyricsEnabledProviders.contains("portato"))
        XCTAssertTrue(fresh.externalLyricsEnabledProviders.contains("mytyping"))
        for id in optIn {
            XCTAssertFalse(Settings.usualLyricsProviders.contains(id))
            XCTAssertFalse(fresh.isExternalLyricsProviderEnabled(id))
            XCTAssertFalse(fresh.activeExternalLyricsProviders.contains(id))
            XCTAssertTrue(fresh.externalLyricsOrder.contains(id))
        }
        let betterIdx = try XCTUnwrap(Settings.lyricsProviders.firstIndex(of: "betterlyrics"))
        let portatoIdx = try XCTUnwrap(Settings.lyricsProviders.firstIndex(of: "portato"))
        let unisonIdx = try XCTUnwrap(Settings.lyricsProviders.firstIndex(of: "unison"))
        let vocadbIdx = try XCTUnwrap(Settings.lyricsProviders.firstIndex(of: "vocadb"))
        let mytypingIdx = try XCTUnwrap(Settings.lyricsProviders.firstIndex(of: "mytyping"))
        let followIdx = try XCTUnwrap(Settings.lyricsProviders.firstIndex(of: "followlyrics"))
        let geniusIdx = try XCTUnwrap(Settings.lyricsProviders.firstIndex(of: "genius"))
        XCTAssertEqual(portatoIdx, betterIdx + 1)
        XCTAssertLessThan(unisonIdx, vocadbIdx)
        XCTAssertEqual(mytypingIdx, vocadbIdx + 1)
        XCTAssertLessThan(mytypingIdx, followIdx)
        XCTAssertLessThan(followIdx, geniusIdx)

        // Legacy v2 default config migrates once to the 16 default-ON providers without auto-enabling opt-in sources
        try write(#"{"externalLyricsOrder":["lyricsplus","amll","petitlyrics","kugou","netease","lrclib","qqmusic","vocadb","paxsenix","followlyrics"],"#
            + #""externalLyricsEnabledProviders":["lyricsplus","amll","petitlyrics","kugou","netease","lrclib","qqmusic","vocadb"]}"#)
        let migrated = Settings(directory: directory)
        XCTAssertEqual(migrated.activeExternalLyricsProviders, Settings.usualLyricsProviders)
        for id in optIn {
            XCTAssertFalse(migrated.isExternalLyricsProviderEnabled(id))
        }
        migrated.setExternalLyricsProvider("followlyrics", enabled: false)
        migrated.setExternalLyricsProvider("genius", enabled: true)
        let afterToggle = Settings(directory: directory)
        XCTAssertFalse(afterToggle.isExternalLyricsProviderEnabled("followlyrics"))
        XCTAssertTrue(afterToggle.isExternalLyricsProviderEnabled("genius"))
        XCTAssertFalse(afterToggle.isExternalLyricsProviderEnabled("utaten"))

        // Legacy v3 config keeps user opt-outs and appends the 4 opt-in providers unchecked
        let v3Order = Settings.usualLyricsProviders
        let v3Enabled = v3Order.filter { $0 != "followlyrics" }
        let v3Data = try JSONSerialization.data(withJSONObject: [
            "externalLyricsSources": 3,
            "externalLyricsOrder": v3Order,
            "externalLyricsEnabledProviders": v3Enabled,
        ])
        try v3Data.write(to: directory.appendingPathComponent("settings.json"))
        let fromV3 = Settings(directory: directory)
        XCTAssertEqual(fromV3.activeExternalLyricsProviders, v3Enabled)
        XCTAssertEqual(fromV3.externalLyricsOrder, Settings.lyricsProviders)
        for id in optIn {
            XCTAssertFalse(fromV3.isExternalLyricsProviderEnabled(id))
        }

        // YouTube's captions were a source of songs' lyrics: left out as the file is read
        for version in [0, 3, 4] {
            let data = try JSONSerialization.data(withJSONObject: [
                "externalLyricsSources": version,
                "externalLyricsOrder": ["youtube_captions"] + v3Order,
                "externalLyricsEnabledProviders": ["lrclib", "youtube_captions"],
            ] as [String: Any])
            try data.write(to: directory.appendingPathComponent("settings.json"))
            let read = Settings(directory: directory)
            XCTAssertFalse(read.externalLyricsOrder.contains("youtube_captions"))
            XCTAssertEqual(read.activeExternalLyricsProviders, ["lrclib"])
        }

        // Custom user selection and order are preserved while newly added providers stay visible
        try write(#"{"externalLyricsOrder":["lrclib","petitlyrics"],"externalLyricsEnabledProviders":["lrclib","petitlyrics"]}"#)
        let custom = Settings(directory: directory)
        XCTAssertEqual(custom.activeExternalLyricsProviders, ["lrclib", "petitlyrics"])
        XCTAssertTrue(custom.externalLyricsOrder.contains("portato"))
        XCTAssertTrue(custom.externalLyricsOrder.contains("mytyping"))
        for id in optIn {
            XCTAssertTrue(custom.externalLyricsOrder.contains(id))
            XCTAssertFalse(custom.isExternalLyricsProviderEnabled(id))
        }

        // Translation preferences persist and reset cleanly
        custom.lyricsTranslation = true
        custom.lyricsTranslationLanguage = "ja"
        let reopened = Settings(directory: directory)
        XCTAssertTrue(reopened.lyricsTranslation)
        XCTAssertEqual(reopened.lyricsTranslationLanguage, "ja")
        reopened.reset()
        XCTAssertFalse(reopened.lyricsTranslation)
        XCTAssertEqual(reopened.lyricsTranslationLanguage, "")
    }
}
