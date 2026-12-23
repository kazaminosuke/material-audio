// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// A named 6-band equalizer curve, built in or saved by the user (src/audio/AudioShaping.h).
public struct EqualizerPreset: Equatable, Hashable, Codable, Sendable {
    public var name: String
    public var gains: [Double]

    public init(name: String, gains: [Double]) {
        self.name = name
        self.gains = gains
    }

    /// Close enough to count as the same curve (faders move in 0.5 dB steps).
    public func matches(_ other: [Double]) -> Bool {
        guard other.count == gains.count else { return false }
        for (a, b) in zip(gains, other) where abs(a - b) >= 0.25 { return false }
        return true
    }

    public static let builtIn: [EqualizerPreset] = [
        EqualizerPreset(name: "Flat", gains: [0, 0, 0, 0, 0, 0]),
        EqualizerPreset(name: "Bass Booster", gains: [7, 5.5, 2.5, 0, 0, 0]),
        EqualizerPreset(name: "Bass Reducer", gains: [-7, -5.5, -2.5, 0, 0, 0]),
        EqualizerPreset(name: "Treble Booster", gains: [0, 0, 0, 2.5, 5, 7]),
        EqualizerPreset(name: "Treble Reducer", gains: [0, 0, 0, -2.5, -5, -7]),
        EqualizerPreset(name: "Vocal Booster", gains: [-2.5, -3, 2.5, 5, 3.5, -1.5]),
        EqualizerPreset(name: "Acoustic", gains: [4.5, 3.5, 1.5, 2, 3, 3.5]),
        EqualizerPreset(name: "Classical", gains: [4.5, 3.5, 2, 0, -1.5, 3]),
        EqualizerPreset(name: "Dance", gains: [6, 4.5, 1, -1, 2, 3.5]),
        EqualizerPreset(name: "Deep", gains: [6, 4, 1.5, 1, -2, -4.5]),
        EqualizerPreset(name: "Electronic", gains: [5, 3.5, -0.5, 1, 2, 5]),
        EqualizerPreset(name: "Hip-Hop", gains: [6, 4.5, 1.5, 1.5, -1, 2]),
        EqualizerPreset(name: "Jazz", gains: [4, 3, 1, 2, 2, 3]),
        EqualizerPreset(name: "Latin", gains: [5, 2.5, 0, 0, 2.5, 5]),
        EqualizerPreset(name: "Loudness", gains: [6.5, 4, 0, 1, -2.5, 5]),
        EqualizerPreset(name: "Lounge", gains: [-3, 0.5, 2.5, 3, 1, -1.5]),
        EqualizerPreset(name: "Piano", gains: [3, 1.5, 0, 2, 3, 3]),
        EqualizerPreset(name: "Pop", gains: [-1.5, 1, 3.5, 3.5, 1, -1.5]),
        EqualizerPreset(name: "R&B", gains: [5, 5.5, 2, -1.5, 2, 3.5]),
        EqualizerPreset(name: "Rock", gains: [5, 3.5, 1, -1, 2.5, 4.5]),
        EqualizerPreset(name: "Small Speakers", gains: [5.5, 4, 2, 0, -1, -3]),
        EqualizerPreset(name: "Spoken Word", gains: [-3, -1, 3, 4.5, 3, 0]),
    ]
}

/// DSP sink receiving equalizer, tempo/pitch, channel mix, vocal reduction and parametric EQ.
@MainActor
public protocol SoundOutput: AnyObject {
    func equalizerFrequencies() -> [Double]
    func setPreampGain(_ gainDb: Float)
    func setEqualizer(_ gainsDb: [Float])
    func setPlaybackShaping(tempo: Float, pitchSemitones: Float, preservesPitch: Bool)
    func setChannelMix(balance: Float, mono: Bool, swap: Bool, crossfeed: Int)
    func setVocalReduction(_ strength: Float)
    func setParametricEq(preampDb: Float, filters: [ParametricFilter])
}

extension CoreBridge: SoundOutput {
    public func equalizerFrequencies() -> [Double] { Self.equalizerFrequencies() }
}

/// Equalizer, tempo/pitch, channel mix, karaoke and AutoEq parametric EQ
/// (1:1 port of PC `src/audio/AudioShaping.h`).
@MainActor
@Observable
public final class Sound {
    public static let maximumGain = 12.0
    public static let minimumTempo = 0.5
    public static let maximumTempo = 2.0
    public static let maximumPitch = 12.0
    public static let defaultFrequencies: [Double] = [60, 150, 400, 1000, 2400, 15_000]

    public let frequencies: [Double]
    public var bandLabels: [String] {
        frequencies.map { frequency in
            frequency >= 1000
                ? "\(Int((frequency / 1000.0).rounded()))k"
                : "\(Int(frequency.rounded()))"
        }
    }

    /// Active equalizer gains: the playing collection profile's curve if set, else the user's own.
    public var gains: [Double] { layerGains ?? ownGains }
    /// The user's own curve, underneath any collection profile layer.
    public private(set) var ownGains: [Double]
    public private(set) var layerTempo: Double?
    public private(set) var layerGains: [Double]?
    public private(set) var parametricName = ""

    private var ownEqualizerEnabled = true
    private var ownTempo = 1.0
    private var storedPreampGain = 0.0
    private var storedPitch = 0.0
    private var storedPreservesPitch = true
    private var storedBalance = 0.0
    private var storedMono = false
    private var storedSwapChannels = false
    private var storedCrossfeed = 0
    private var storedKaraoke = false
    private var storedVocalReduction = 1.0
    private var storedParametricEnabled = true
    private var parametric = ParametricProfile()
    private var savedPresets: [EqualizerPreset] = []

    @ObservationIgnored private var parametricText = ""
    @ObservationIgnored private let output: SoundOutput?
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored public var onLayerEdited: (() -> Void)?
    @ObservationIgnored public var onTempoChanged: ((Double) -> Void)?

    public init(output: SoundOutput? = nil, directory: URL? = nil) {
        self.output = output
        self.fileURL = directory?.appendingPathComponent("sound.json")
        let freqs = output?.equalizerFrequencies() ?? Self.defaultFrequencies
        self.frequencies = freqs.isEmpty ? Self.defaultFrequencies : freqs
        self.ownGains = Array(repeating: 0.0, count: self.frequencies.count)
        load()
        apply()
    }

    // MARK: Properties matching AudioShaping.h

    public var preampGain: Double {
        get { storedPreampGain }
        set {
            guard newValue.isFinite else { return }
            let clamped = min(max(newValue, -Self.maximumGain), Self.maximumGain)
            guard abs(clamped - storedPreampGain) >= 0.001 else { return }
            storedPreampGain = clamped
            save()
            applyPreamp()
        }
    }

    public var equalizerEnabled: Bool {
        get { layerGains != nil || ownEqualizerEnabled }
        set {
            // A profile's curve stays active while its collection plays.
            guard layerGains == nil, ownEqualizerEnabled != newValue else { return }
            ownEqualizerEnabled = newValue
            save()
            applyEqualizer()
        }
    }

    public var tempo: Double {
        get { layerTempo ?? ownTempo }
        set {
            let clamped = Self.bounded(newValue, Self.minimumTempo, Self.maximumTempo, fallback: tempo)
            if let currentLayer = layerTempo {
                guard clamped != currentLayer else { return }
                layerTempo = clamped
                applyShaping()
                onTempoChanged?(clamped)
                onLayerEdited?()
                return
            }
            guard clamped != ownTempo else { return }
            ownTempo = clamped
            save()
            applyShaping()
            onTempoChanged?(clamped)
        }
    }

    public var pitch: Double {
        get { storedPitch }
        set {
            let clamped = Self.bounded(newValue, -Self.maximumPitch, Self.maximumPitch, fallback: storedPitch)
            guard clamped != storedPitch else { return }
            storedPitch = clamped
            save()
            applyShaping()
        }
    }

    public var preservesPitch: Bool {
        get { storedPreservesPitch }
        set {
            guard storedPreservesPitch != newValue else { return }
            storedPreservesPitch = newValue
            save()
            applyShaping()
        }
    }

    public var presetNames: [String] { allPresets().map(\.name) }

    public var activePresetName: String {
        let current = gains
        return allPresets().first { $0.matches(current) }?.name ?? ""
    }

    public var flat: Bool {
        gains.allSatisfy { abs($0) < 0.05 }
    }

    public var neutral: Bool {
        flat
            && abs(storedPreampGain) < 0.01
            && abs(tempo - 1.0) < 0.001
            && abs(storedPitch) < 0.001
            && abs(storedBalance) < 0.001
            && !storedMono
            && !storedSwapChannels
            && storedCrossfeed == 0
            && !storedKaraoke
            && (parametric.filters.isEmpty || !storedParametricEnabled)
    }

    public var balance: Double {
        get { storedBalance }
        set {
            var clamped = Self.bounded(newValue, -1.0, 1.0, fallback: storedBalance)
            if abs(clamped) < 0.02 { clamped = 0 }
            guard clamped != storedBalance else { return }
            storedBalance = clamped
            save()
            applyChannelMix()
        }
    }

    public var mono: Bool {
        get { storedMono }
        set {
            guard storedMono != newValue else { return }
            storedMono = newValue
            save()
            applyChannelMix()
        }
    }

    public var swapChannels: Bool {
        get { storedSwapChannels }
        set {
            guard storedSwapChannels != newValue else { return }
            storedSwapChannels = newValue
            save()
            applyChannelMix()
        }
    }

    public var karaoke: Bool {
        get { storedKaraoke }
        set {
            guard storedKaraoke != newValue else { return }
            storedKaraoke = newValue
            save()
            applyKaraoke()
        }
    }

    public var vocalReduction: Double {
        get { storedVocalReduction }
        set {
            let clamped = Self.bounded(newValue, 0.1, 1.0, fallback: storedVocalReduction)
            guard clamped != storedVocalReduction else { return }
            storedVocalReduction = clamped
            save()
            applyKaraoke()
        }
    }

    public var crossfeed: Int {
        get { storedCrossfeed }
        set {
            let clamped = min(max(newValue, 0), 3)
            guard clamped != storedCrossfeed else { return }
            storedCrossfeed = clamped
            save()
            applyChannelMix()
        }
    }

    public var parametricFilterCount: Int { parametric.filters.count }

    public var parametricEnabled: Bool {
        get { storedParametricEnabled }
        set {
            guard storedParametricEnabled != newValue else { return }
            storedParametricEnabled = newValue
            save()
            applyParametric()
        }
    }

    public var tempoFromProfile: Bool { layerTempo != nil }
    public var equalizerFromProfile: Bool { layerGains != nil }

    // MARK: Actions matching AudioShaping.h

    /// Reads an Equalizer APO / AutoEq parametric profile and activates it.
    /// Returns `nil` on success, or a localized error message.
    public func importParametricEq(_ url: URL) -> String? {
        #if os(iOS) || os(macOS)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #endif
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile != false else {
            // Fall back to direct read check in case resourceValues is partial on virtual paths.
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                return tr("The file could not be opened.")
            }
            return readAndImportParametric(url)
        }
        if let size = values.fileSize, size > ParametricEq.maxFileBytes {
            return tr("The file is too large for an equalizer profile.")
        }
        return readAndImportParametric(url)
    }

    private func readAndImportParametric(_ url: URL) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return tr("The file could not be opened.")
        }
        if size.intValue > ParametricEq.maxFileBytes {
            return tr("The file is too large for an equalizer profile.")
        }
        guard let data = try? Data(contentsOf: url) else {
            return tr("The file could not be opened.")
        }
        if data.count > ParametricEq.maxFileBytes {
            return tr("The file is too large for an equalizer profile.")
        }
        let text = String(decoding: data, as: UTF8.self)
        return importParametricEq(text: text, name: url.deletingPathExtension().lastPathComponent)
    }

    /// Parses and activates a parametric profile from raw text. Returns `nil` on success, else an error.
    public func importParametricEq(text: String, name: String) -> String? {
        let parsed = ParametricEq.parse(text)
        if let error = parsed.error { return error }
        parametric = parsed
        parametricText = text
        parametricName = name
        storedParametricEnabled = true
        save()
        applyParametric()
        return nil
    }

    public func clearParametricEq() {
        guard !parametric.filters.isEmpty || !parametricName.isEmpty else { return }
        parametric = ParametricProfile()
        parametricText = ""
        parametricName = ""
        save()
        applyParametric()
    }

    public func setGain(_ band: Int, _ gain: Double) {
        guard ownGains.indices.contains(band), gain.isFinite else { return }
        var updated = gains
        updated[band] = min(max(gain, -Self.maximumGain), Self.maximumGain)
        setGains(updated)
    }

    public func applyPreset(_ name: String) {
        guard let preset = allPresets().first(where: { $0.name == name }) else { return }
        setGains(preset.gains)
    }

    public func presetGains(_ name: String) -> [Double] {
        allPresets().first(where: { $0.name == name })?.gains ?? []
    }

    public func savePreset(_ rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        savedPresets.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        savedPresets.append(EqualizerPreset(name: name, gains: gains))
        savedPresets.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        save()
    }

    public func deletePreset(_ name: String) {
        let before = savedPresets.count
        savedPresets.removeAll { $0.name == name }
        guard savedPresets.count != before else { return }
        save()
    }

    public func isSavedPreset(_ name: String) -> Bool {
        savedPresets.contains { $0.name == name }
    }

    public func reset() {
        preampGain = 0.0
        setGains(Array(repeating: 0.0, count: frequencies.count))
        tempo = 1.0
        pitch = 0.0
    }

    /// Applies a collection playback profile's speed and equalizer curve over the user's own.
    public func setLayer(tempo newTempo: Double?, gains newGains: [Double]?) {
        let cleanedTempo = newTempo.map { Self.bounded($0, Self.minimumTempo, Self.maximumTempo, fallback: 1.0) }
        let cleanedGains: [Double]? = newGains.map { raw in
            var resized = raw
            if resized.count < frequencies.count {
                resized.append(contentsOf: repeatElement(0.0, count: frequencies.count - resized.count))
            } else if resized.count > frequencies.count {
                resized = Array(resized.prefix(frequencies.count))
            }
            return resized.map { Self.bounded($0, -Self.maximumGain, Self.maximumGain, fallback: 0.0) }
        }
        guard cleanedTempo != layerTempo || cleanedGains != layerGains else { return }
        let tempoMoved = tempo != (cleanedTempo ?? ownTempo)
        let gainsMoved = gains != (cleanedGains ?? ownGains) || (layerGains != nil) != (cleanedGains != nil)
        layerTempo = cleanedTempo
        layerGains = cleanedGains
        if tempoMoved {
            applyShaping()
            onTempoChanged?(tempo)
        }
        if gainsMoved {
            applyEqualizer()
        }
    }

    /// Re-sends every DSP parameter to the audio core.
    public func apply() {
        applyPreamp()
        applyEqualizer()
        applyShaping()
        applyChannelMix()
        applyKaraoke()
        applyParametric()
    }

    // MARK: Private helpers

    private func setGains(_ updated: [Double]) {
        guard updated.count == frequencies.count else { return }
        if let currentLayer = layerGains {
            guard updated != currentLayer else { return }
            layerGains = updated
            applyEqualizer()
            onLayerEdited?()
            return
        }
        guard updated != ownGains else { return }
        ownGains = updated
        save()
        applyEqualizer()
    }

    private func allPresets() -> [EqualizerPreset] {
        EqualizerPreset.builtIn.filter { $0.gains.count == frequencies.count } + savedPresets
    }

    private func applyPreamp() {
        output?.setPreampGain(Float(storedPreampGain))
    }

    private func applyEqualizer() {
        let active = equalizerEnabled
        let values = gains.map { active ? Float($0) : 0.0 }
        output?.setEqualizer(values)
    }

    private func applyShaping() {
        output?.setPlaybackShaping(
            tempo: Float(tempo),
            pitchSemitones: storedPreservesPitch ? Float(storedPitch) : 0.0,
            preservesPitch: storedPreservesPitch
        )
    }

    private func applyChannelMix() {
        output?.setChannelMix(
            balance: Float(storedBalance),
            mono: storedMono,
            swap: storedSwapChannels,
            crossfeed: storedCrossfeed
        )
    }

    private func applyKaraoke() {
        output?.setVocalReduction(storedKaraoke ? Float(storedVocalReduction) : 0.0)
    }

    private func applyParametric() {
        output?.setParametricEq(
            preampDb: Float(parametric.preampDb),
            filters: storedParametricEnabled ? parametric.filters : []
        )
    }

    private static func bounded(_ value: Double, _ low: Double, _ high: Double, fallback: Double) -> Double {
        value.isFinite ? min(max(value, low), high) : fallback
    }

    // MARK: Persistence

    private struct StoredState: Codable {
        var gains: [Double]?
        var preampGain: Double?
        var equalizerEnabled: Bool?
        var tempo: Double?
        var pitch: Double?
        var preservesPitch: Bool?
        var balance: Double?
        var mono: Bool?
        var swapChannels: Bool?
        var crossfeed: Int?
        var karaoke: Bool?
        var vocalReduction: Double?
        var parametricText: String?
        var parametricName: String?
        var parametricEnabled: Bool?
        var savedPresets: [EqualizerPreset]?
    }

    private func load() {
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL),
              let state = try? JSONDecoder().decode(StoredState.self, from: data) else { return }
        if let storedGains = state.gains, storedGains.count == frequencies.count {
            ownGains = storedGains.map { Self.bounded($0, -Self.maximumGain, Self.maximumGain, fallback: 0.0) }
        }
        if let v = state.preampGain { storedPreampGain = Self.bounded(v, -Self.maximumGain, Self.maximumGain, fallback: 0.0) }
        if let v = state.equalizerEnabled { ownEqualizerEnabled = v }
        if let v = state.tempo { ownTempo = Self.bounded(v, Self.minimumTempo, Self.maximumTempo, fallback: 1.0) }
        if let v = state.pitch { storedPitch = Self.bounded(v, -Self.maximumPitch, Self.maximumPitch, fallback: 0.0) }
        if let v = state.preservesPitch { storedPreservesPitch = v }
        if let v = state.balance { storedBalance = Self.bounded(v, -1.0, 1.0, fallback: 0.0) }
        if let v = state.mono { storedMono = v }
        if let v = state.swapChannels { storedSwapChannels = v }
        if let v = state.crossfeed { storedCrossfeed = min(max(v, 0), 3) }
        if let v = state.karaoke { storedKaraoke = v }
        if let v = state.vocalReduction { storedVocalReduction = Self.bounded(v, 0.1, 1.0, fallback: 1.0) }
        if let v = state.parametricEnabled { storedParametricEnabled = v }
        if let text = state.parametricText, !text.isEmpty {
            let parsed = ParametricEq.parse(text)
            if parsed.error == nil {
                parametric = parsed
                parametricText = text
                parametricName = state.parametricName ?? ""
            }
        }
        if let presets = state.savedPresets {
            savedPresets = presets.compactMap { preset in
                guard !preset.name.isEmpty, preset.gains.count == frequencies.count else { return nil }
                let clamped = preset.gains.map { Self.bounded($0, -Self.maximumGain, Self.maximumGain, fallback: 0.0) }
                return EqualizerPreset(name: preset.name, gains: clamped)
            }
        }
    }

    private func save() {
        guard let fileURL else { return }
        let state = StoredState(
            gains: ownGains,
            preampGain: storedPreampGain,
            equalizerEnabled: ownEqualizerEnabled,
            tempo: ownTempo,
            pitch: storedPitch,
            preservesPitch: storedPreservesPitch,
            balance: storedBalance,
            mono: storedMono,
            swapChannels: storedSwapChannels,
            crossfeed: storedCrossfeed,
            karaoke: storedKaraoke,
            vocalReduction: storedVocalReduction,
            parametricText: parametricText.isEmpty ? nil : parametricText,
            parametricName: parametricName.isEmpty ? nil : parametricName,
            parametricEnabled: storedParametricEnabled,
            savedPresets: savedPresets
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(state) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
