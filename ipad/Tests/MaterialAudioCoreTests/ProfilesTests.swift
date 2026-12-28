// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

@MainActor
private final class ProfilesTestEngine: PlaybackEngine {
    var skipSilence = false
    func load(_ track: Track, startMs: Int, crossfadeMs: Int) async throws -> LoadedStreamInfo { LoadedStreamInfo() }
    func pause() {}
    func resume() throws {}
    func seek(ms: Int) {}
    func stop() {}
    func status() -> EngineStatus { EngineStatus(positionMs: 0) }
    func preload(_ track: Track?) {}
    func qualityChanged(_ quality: AudioQuality) {}
    func setSkipSilence(_ enabled: Bool) { skipSilence = enabled }
}

@MainActor
final class ProfilesTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("profiles-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeTrack(_ id: String) -> Track {
        Track(id: id, title: "Song \(id)", artist: "Artist", album: "Album", durationMs: 180_000, source: .youtube(id))
    }

    func testSetGetClearAndSanitization() {
        let settings = Settings(directory: directory)
        let sound = Sound(directory: directory)
        let engine = ProfilesTestEngine()
        let player = Player(engine: engine, settings: settings, directory: directory, autoTickSleepTimer: false)
        let profiles = Profiles(settings: settings, sound: sound, player: player, directory: directory)

        XCTAssertFalse(profiles.active)
        XCTAssertFalse(profiles.hasProfile("album:1"))
        XCTAssertNil(profiles.profile("album:1"))

        // Out-of-range values are clamped.
        profiles.setProfile(
            "album:1",
            name: "Night Drive",
            Profile(tempo: 5.0, gains: [20, -20, 0, 1, 2, 3], curveName: "Custom", crossfade: 99, skipSilence: true)
        )
        XCTAssertTrue(profiles.hasProfile("album:1"))
        let saved = profiles.profile("album:1")
        XCTAssertEqual(saved?.tempo, 2.0)
        XCTAssertEqual(saved?.gains, [12, -12, 0, 1, 2, 3])
        XCTAssertEqual(saved?.crossfade, 12)
        XCTAssertEqual(saved?.skipSilence, true)

        // Setting a profile with no overrides removes it.
        profiles.setProfile("album:1", name: "Night Drive", Profile())
        XCTAssertFalse(profiles.hasProfile("album:1"))
    }

    func testFollowAppliesLiftsAndPersistsLiveSoundEdits() async {
        let settings = Settings(directory: directory)
        settings.crossfadeEnabled = false
        settings.skipSilence = false
        let sound = Sound(directory: directory)
        sound.tempo = 1.0
        sound.setGain(0, 1.0)
        let engine = ProfilesTestEngine()
        let player = Player(engine: engine, settings: settings, directory: directory, autoTickSleepTimer: false)
        let profiles = Profiles(settings: settings, sound: sound, player: player, directory: directory)

        profiles.setProfile(
            "playlist:focus",
            name: "Focus Mix",
            Profile(tempo: 1.15, gains: [3, 2, 1, 0, -1, -2], curveName: "", crossfade: 6, skipSilence: true)
        )

        // Playing the collection activates its profile.
        player.play([makeTrack("a")], from: PlayContext(id: "playlist:focus", name: "Focus Mix"))
        await player.waitForLoad()

        XCTAssertTrue(profiles.active)
        XCTAssertEqual(profiles.activeName, "Focus Mix")
        XCTAssertTrue(profiles.skipSilenceFromProfile)
        XCTAssertTrue(profiles.skipsSilence)
        XCTAssertTrue(engine.skipSilence)
        XCTAssertTrue(profiles.crossfadeFromProfile)
        XCTAssertTrue(profiles.crossfades)
        XCTAssertEqual(player.crossfadeSeconds, 6)
        XCTAssertEqual(sound.tempo, 1.15, accuracy: 0.001)
        XCTAssertEqual(sound.gains, [3, 2, 1, 0, -1, -2])

        // Live edits in Sound are persisted back into the active profile.
        sound.tempo = 1.25
        sound.setGain(0, 5.0)
        XCTAssertEqual(profiles.profile("playlist:focus")?.tempo, 1.25)
        XCTAssertEqual(profiles.profile("playlist:focus")?.gains?[0], 5.0)

        // Switching to a standalone song lifts the profile and restores settings.
        player.playSong(makeTrack("b"))
        await player.waitForLoad()
        XCTAssertFalse(profiles.active)
        XCTAssertFalse(profiles.skipSilenceFromProfile)
        XCTAssertFalse(profiles.skipsSilence)
        XCTAssertFalse(engine.skipSilence)
        XCTAssertFalse(profiles.crossfadeFromProfile)
        XCTAssertFalse(profiles.crossfades)
        XCTAssertEqual(sound.tempo, 1.0, accuracy: 0.001)
        XCTAssertEqual(sound.gains[0], 1.0, accuracy: 0.001)

        // Reloading from disk keeps the live-edited profile.
        let reloaded = Profiles(settings: settings, sound: sound, player: player, directory: directory)
        XCTAssertTrue(reloaded.hasProfile("playlist:focus"))
        XCTAssertEqual(reloaded.profile("playlist:focus")?.tempo, 1.25)
        XCTAssertEqual(reloaded.profile("playlist:focus")?.gains?[0], 5.0)

        // Clearing an active profile immediately lifts it.
        player.play([makeTrack("a")], from: PlayContext(id: "playlist:focus", name: "Focus Mix"))
        XCTAssertTrue(reloaded.active)
        reloaded.clearProfile("playlist:focus")
        XCTAssertFalse(reloaded.active)
        XCTAssertEqual(sound.tempo, 1.0, accuracy: 0.001)
    }

    func testSkipSilenceFollowsSettingsWhenNotOverridden() {
        let settings = Settings(directory: directory)
        let sound = Sound(directory: directory)
        let engine = ProfilesTestEngine()
        let player = Player(engine: engine, settings: settings, directory: directory, autoTickSleepTimer: false)
        let profiles = Profiles(settings: settings, sound: sound, player: player, directory: directory)

        XCTAssertFalse(profiles.skipsSilence)
        settings.skipSilence = true
        profiles.syncSettings()
        XCTAssertTrue(profiles.skipsSilence)
        XCTAssertTrue(engine.skipSilence)
    }

    func testCurveNameSanitizationPresetMatchingAndSummary() async {
        let settings = Settings(directory: directory)
        let sound = Sound(directory: directory)
        let engine = ProfilesTestEngine()
        let player = Player(engine: engine, settings: settings, directory: directory, autoTickSleepTimer: false)
        let profiles = Profiles(settings: settings, sound: sound, player: player, directory: directory)

        let rockGains = sound.presetGains("Rock")
        XCTAssertFalse(rockGains.isEmpty)
        XCTAssertEqual(profiles.matchedPresetName(for: rockGains), "Rock")
        XCTAssertEqual(profiles.matchedPresetName(for: [1.0, -1.0, 2.0, -2.0, 3.0, -3.0]), "")

        // curveName is stripped when gains are not set
        profiles.setProfile("playlist:tempo", name: "Tempo", Profile(tempo: 1.2, curveName: "Rock"))
        XCTAssertEqual(profiles.profile("playlist:tempo")?.curveName, "")

        // curveName persists with gains and summary reflects overrides
        profiles.setProfile(
            "playlist:rock",
            name: "Rock List",
            Profile(tempo: 1.25, gains: rockGains, curveName: "Rock", crossfade: 4, skipSilence: true)
        )
        XCTAssertEqual(profiles.profile("playlist:rock")?.curveName, "Rock")
        let summary = profiles.summary("playlist:rock")
        XCTAssertTrue(summary.contains("1.25×"))
        XCTAssertTrue(summary.contains("4"))

        // live preset change updates curveName; custom band edit clears it
        player.play([makeTrack("r")], from: PlayContext(id: "playlist:rock", name: "Rock List"))
        await player.waitForLoad()
        sound.applyPreset("Jazz")
        XCTAssertEqual(profiles.profile("playlist:rock")?.curveName, "Jazz")
        sound.setGain(0, -11.5)
        XCTAssertEqual(profiles.profile("playlist:rock")?.curveName, "")
    }
}
