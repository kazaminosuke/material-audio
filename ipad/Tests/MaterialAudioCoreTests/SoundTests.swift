// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

@MainActor
private final class FakeSoundOutput: SoundOutput {
    var freqs: [Double] = [60, 150, 400, 1000, 2400, 15_000]
    var preamp: Float = 0
    var equalizer: [Float] = []
    var shaping: (tempo: Float, pitch: Float, preserves: Bool) = (1, 0, true)
    var channelMix: (balance: Float, mono: Bool, swap: Bool, crossfeed: Int) = (0, false, false, 0)
    var vocalReduction: Float = 0
    var parametric: (preamp: Float, filters: [ParametricFilter]) = (0, [])

    func equalizerFrequencies() -> [Double] { freqs }
    func setPreampGain(_ gainDb: Float) { preamp = gainDb }
    func setEqualizer(_ gainsDb: [Float]) { equalizer = gainsDb }
    func setPlaybackShaping(tempo: Float, pitchSemitones: Float, preservesPitch: Bool) {
        shaping = (tempo, pitchSemitones, preservesPitch)
    }
    func setChannelMix(balance: Float, mono: Bool, swap: Bool, crossfeed: Int) {
        channelMix = (balance, mono, swap, crossfeed)
    }
    func setVocalReduction(_ strength: Float) { vocalReduction = strength }
    func setParametricEq(preampDb: Float, filters: [ParametricFilter]) {
        parametric = (preampDb, filters)
    }
}

@MainActor
final class SoundTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("sound-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testParametricEqParseAutoEqAndApoFormats() {
        let text = """
        # AutoEq headphones profile
        Preamp: -6.4 dB
        Filter 1: ON LSC Fc 105 Hz Gain 4.5 dB Q 0.70
        Filter 2: ON PK Fc 1,5 kHz Gain -3,2 dB Q 1,41
        Filter 3: OFF PK Fc 500 Hz Gain 8.0 dB Q 2.0
        Filter 4: ON PK Fc 2000 Hz Gain 0.0 dB Q 1.0
        Filter 5: ON HSC Fc 10 kHz Gain -2.0 dB Q 0.7
        Filter 6: ON LPQ Fc 18000 Hz Q 0.707
        Filter 7: ON HP Fc 25 Hz Q 0.8
        Filter 8: ON UNKNOWN Fc 500 Hz Gain 3 dB Q 1
        Filter 9: ON PK Fc 5 Hz Gain 3 dB Q 1
        """
        let profile = ParametricEq.parse(text)
        XCTAssertNil(profile.error)
        XCTAssertEqual(profile.preampDb, -6.4, accuracy: 0.001)
        XCTAssertEqual(profile.filters.count, 5)
        XCTAssertEqual(profile.filters[0], ParametricFilter(kind: .lowShelf, frequency: 105, gainDb: 4.5, q: 0.70))
        XCTAssertEqual(profile.filters[1], ParametricFilter(kind: .peaking, frequency: 1500, gainDb: -3.2, q: 1.41))
        XCTAssertEqual(profile.filters[2], ParametricFilter(kind: .highShelf, frequency: 10_000, gainDb: -2.0, q: 0.7))
        XCTAssertEqual(profile.filters[3], ParametricFilter(kind: .lowPass, frequency: 18_000, gainDb: 0, q: 0.707))
        XCTAssertEqual(profile.filters[4], ParametricFilter(kind: .highPass, frequency: 25, gainDb: 0, q: 0.8))
    }

    func testParametricEqErrorsAndClamping() {
        XCTAssertNotNil(ParametricEq.parse("Just random text").error)
        XCTAssertNotNil(ParametricEq.parse("Filter 1: OFF PK Fc 100 Hz Gain 4 dB Q 1\nFilter 2: ON PK Fc 100 Hz Gain 0 dB Q 1").error)

        let tooMany = (1 ... 33).map { "Filter \($0): ON PK Fc \(100 + $0 * 50) Hz Gain 1.5 dB Q 1.0" }.joined(separator: "\n")
        let overflow = ParametricEq.parse(tooMany)
        XCTAssertNotNil(overflow.error)
        XCTAssertEqual(overflow.filters.count, 32)

        let clamped = ParametricEq.parse("Preamp: 99 dB\nFilter 1: ON PEQ Fc 1000 Hz Gain -80 dB Q 99")
        XCTAssertNil(clamped.error)
        XCTAssertEqual(clamped.preampDb, 30.0)
        XCTAssertEqual(clamped.filters[0].gainDb, -30.0)
        XCTAssertEqual(clamped.filters[0].q, 20.0)
    }

    func testParametricEqSerializeRoundTrip() {
        let original = ParametricProfile(
            preampDb: -4.25,
            filters: [
                ParametricFilter(kind: .peaking, frequency: 120, gainDb: 3.5, q: 1.41),
                ParametricFilter(kind: .lowShelf, frequency: 80, gainDb: 2.0, q: 0.707),
                ParametricFilter(kind: .highShelf, frequency: 8500, gainDb: -1.5, q: 0.707),
                ParametricFilter(kind: .lowPass, frequency: 16_000, gainDb: 0, q: 0.707),
                ParametricFilter(kind: .highPass, frequency: 30, gainDb: 0, q: 0.8),
            ]
        )
        let text = ParametricEq.serialize(original)
        let reparsed = ParametricEq.parse(text)
        XCTAssertNil(reparsed.error)
        XCTAssertEqual(reparsed.preampDb, original.preampDb, accuracy: 0.01)
        XCTAssertEqual(reparsed.filters.count, original.filters.count)
        for (a, b) in zip(original.filters, reparsed.filters) {
            XCTAssertEqual(a.kind, b.kind)
            XCTAssertEqual(a.frequency, b.frequency, accuracy: 0.01)
            XCTAssertEqual(a.gainDb, b.gainDb, accuracy: 0.01)
            XCTAssertEqual(a.q, b.q, accuracy: 0.001)
        }
    }

    func testBandsPresetsGainsBypassAndNeutral() {
        let output = FakeSoundOutput()
        let sound = Sound(output: output, directory: directory)
        XCTAssertEqual(sound.frequencies, [60, 150, 400, 1000, 2400, 15_000])
        XCTAssertEqual(sound.bandLabels, ["60", "150", "400", "1k", "2k", "15k"])
        XCTAssertEqual(sound.presetNames.count, 22)
        XCTAssertEqual(sound.activePresetName, "Flat")
        XCTAssertTrue(sound.flat)
        XCTAssertTrue(sound.neutral)

        sound.applyPreset("Bass Booster")
        XCTAssertEqual(sound.activePresetName, "Bass Booster")
        XCTAssertEqual(sound.gains, [7, 5.5, 2.5, 0, 0, 0])
        XCTAssertEqual(output.equalizer, [7, 5.5, 2.5, 0, 0, 0])
        XCTAssertFalse(sound.flat)
        XCTAssertFalse(sound.neutral)

        // Disabling EQ zeroes core gains while preserving fader positions.
        sound.equalizerEnabled = false
        XCTAssertEqual(sound.gains, [7, 5.5, 2.5, 0, 0, 0])
        XCTAssertEqual(output.equalizer, [0, 0, 0, 0, 0, 0])

        sound.equalizerEnabled = true
        sound.setGain(0, 99)
        XCTAssertEqual(sound.gains[0], 12)
        sound.setGain(5, -99)
        XCTAssertEqual(sound.gains[5], -12)
        sound.setGain(99, 3) // out of bounds ignored

        sound.preampGain = 20
        XCTAssertEqual(sound.preampGain, 12)
        XCTAssertEqual(output.preamp, 12)
    }

    func testTempoPitchChannelMixKaraokeAndReset() {
        let output = FakeSoundOutput()
        let sound = Sound(output: output, directory: directory)

        sound.tempo = 1.5
        sound.pitch = 4
        XCTAssertEqual(output.shaping.tempo, 1.5)
        XCTAssertEqual(output.shaping.pitch, 4)
        XCTAssertTrue(output.shaping.preserves)

        // When preservesPitch is off, pitch sent to core is 0.
        sound.preservesPitch = false
        XCTAssertEqual(output.shaping.pitch, 0)
        XCTAssertFalse(output.shaping.preserves)

        sound.balance = 0.01 // snaps to center
        XCTAssertEqual(sound.balance, 0)
        sound.balance = -0.6
        sound.mono = true
        sound.swapChannels = true
        sound.crossfeed = 9
        XCTAssertEqual(sound.crossfeed, 3)
        XCTAssertEqual(output.channelMix.balance, -0.6, accuracy: 0.001)
        XCTAssertTrue(output.channelMix.mono)
        XCTAssertTrue(output.channelMix.swap)
        XCTAssertEqual(output.channelMix.crossfeed, 3)

        sound.karaoke = true
        sound.vocalReduction = 0.01 // clamped to 0.1
        XCTAssertEqual(sound.vocalReduction, 0.1, accuracy: 0.001)
        XCTAssertEqual(output.vocalReduction, 0.1, accuracy: 0.001)
        sound.karaoke = false
        XCTAssertEqual(output.vocalReduction, 0)

        sound.reset()
        XCTAssertEqual(sound.preampGain, 0)
        XCTAssertTrue(sound.flat)
        XCTAssertEqual(sound.tempo, 1)
        XCTAssertEqual(sound.pitch, 0)
    }

    func testSavedPresetsAndImportParametricEqFile() throws {
        let output = FakeSoundOutput()
        let sound = Sound(output: output, directory: directory)

        sound.setGain(1, 4.5)
        sound.savePreset("  Warm Room  ")
        XCTAssertTrue(sound.isSavedPreset("Warm Room"))
        XCTAssertFalse(sound.isSavedPreset("Flat"))
        XCTAssertEqual(sound.presetGains("Warm Room"), [0, 4.5, 0, 0, 0, 0])

        // Built-in presets cannot be deleted.
        sound.deletePreset("Flat")
        XCTAssertTrue(sound.presetNames.contains("Flat"))

        // Missing file returns localized error.
        let missing = directory.appendingPathComponent("missing.txt")
        XCTAssertNotNil(sound.importParametricEq(missing))

        // Too large file returns localized error.
        let huge = directory.appendingPathComponent("huge.txt")
        try Data(repeating: 0x41, count: ParametricEq.maxFileBytes + 1).write(to: huge)
        XCTAssertNotNil(sound.importParametricEq(huge))

        // Valid AutoEq file activates and persists.
        let valid = directory.appendingPathComponent("HD650.txt")
        try "Preamp: -5.5 dB\nFilter 1: ON PK Fc 100 Hz Gain 4.0 dB Q 1.2\n".write(to: valid, atomically: true, encoding: .utf8)
        XCTAssertNil(sound.importParametricEq(valid))
        XCTAssertEqual(sound.parametricName, "HD650")
        XCTAssertEqual(sound.parametricFilterCount, 1)
        XCTAssertTrue(sound.parametricEnabled)
        XCTAssertEqual(output.parametric.filters.count, 1)
        XCTAssertFalse(sound.neutral)

        sound.parametricEnabled = false
        XCTAssertTrue(output.parametric.filters.isEmpty)

        // Reload from disk preserves saved preset + parametric profile.
        let reloaded = Sound(output: FakeSoundOutput(), directory: directory)
        XCTAssertTrue(reloaded.isSavedPreset("Warm Room"))
        XCTAssertEqual(reloaded.parametricName, "HD650")
        XCTAssertEqual(reloaded.parametricFilterCount, 1)
        XCTAssertFalse(reloaded.parametricEnabled)

        reloaded.clearParametricEq()
        XCTAssertEqual(reloaded.parametricFilterCount, 0)
        XCTAssertEqual(reloaded.parametricName, "")
    }

    func testProfileLayerOverridesAndNotifiesEdits() {
        let output = FakeSoundOutput()
        let sound = Sound(output: output, directory: directory)
        sound.tempo = 1.0
        sound.setGain(0, 2.0)
        sound.equalizerEnabled = false

        var editedCount = 0
        var lastTempo: Double?
        sound.onLayerEdited = { editedCount += 1 }
        sound.onTempoChanged = { lastTempo = $0 }

        sound.setLayer(tempo: 1.25, gains: [5, 4, 3, 2, 1, 0])
        XCTAssertTrue(sound.tempoFromProfile)
        XCTAssertTrue(sound.equalizerFromProfile)
        XCTAssertTrue(sound.equalizerEnabled) // active while profile holds curve
        XCTAssertEqual(sound.tempo, 1.25)
        XCTAssertEqual(sound.gains, [5, 4, 3, 2, 1, 0])
        XCTAssertEqual(sound.ownGains, [2, 0, 0, 0, 0, 0])
        XCTAssertEqual(lastTempo, 1.25)

        // Editing while layered updates the layer, not own settings, and triggers onLayerEdited.
        sound.tempo = 1.35
        sound.setGain(0, 6.0)
        XCTAssertEqual(editedCount, 2)
        XCTAssertEqual(sound.layerTempo, 1.35)
        XCTAssertEqual(sound.layerGains?[0], 6.0)
        XCTAssertEqual(sound.ownGains[0], 2.0)

        // Lifting the layer restores the user's own settings.
        sound.setLayer(tempo: nil, gains: nil)
        XCTAssertFalse(sound.tempoFromProfile)
        XCTAssertFalse(sound.equalizerFromProfile)
        XCTAssertEqual(sound.tempo, 1.0)
        XCTAssertEqual(sound.gains, [2, 0, 0, 0, 0, 0])
        XCTAssertFalse(sound.equalizerEnabled)
    }
}
