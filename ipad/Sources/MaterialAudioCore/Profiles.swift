// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// Per-collection (album/playlist) playback overrides layered over `Settings` while it plays
/// (src/playback/PlaybackProfiles.h). `nil` fields follow `Settings`.
public struct Profile: Codable, Equatable, Hashable, Sendable {
    public var tempo: Double?
    public var gains: [Double]?
    public var curveName: String
    /// `nil` follows settings, `0` turns crossfade off, `1...12` is duration in seconds.
    public var crossfade: Int?
    /// `nil` follows settings, `false` off, `true` on.
    public var skipSilence: Bool?

    public init(tempo: Double? = nil, gains: [Double]? = nil, curveName: String = "",
                crossfade: Int? = nil, skipSilence: Bool? = nil) {
        self.tempo = tempo
        self.gains = gains
        self.curveName = curveName
        self.crossfade = crossfade
        self.skipSilence = skipSilence
    }

    /// True if at least one playback setting overrides `Settings`.
    public var hasOverrides: Bool {
        tempo != nil || gains != nil || crossfade != nil || skipSilence != nil
    }
}

/// Manages persisted per-collection playback profiles and applies the active collection's
/// profile over `Sound`, `Player` and silence skipping (src/playback/PlaybackProfiles).
@MainActor
@Observable
public final class Profiles {
    private static let maximumProfiles = 2_000
    private static let maximumNameLength = 200
    private static let maximumBands = 32

    private struct StoredEntry: Codable, Equatable {
        var name: String
        var profile: Profile
    }

    private var entries: [String: StoredEntry] = [:]
    private var activeCollection = ""

    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let sound: Sound
    @ObservationIgnored private let player: Player
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let applySkipSilence: (Bool) -> Void

    public init(
        settings: Settings,
        sound: Sound,
        player: Player,
        directory: URL? = nil,
        setSkipSilence: ((Bool) -> Void)? = nil
    ) {
        self.settings = settings
        self.sound = sound
        self.player = player
        self.fileURL = directory?.appendingPathComponent("profiles.json")
        self.applySkipSilence = setSkipSilence ?? { [weak player] enabled in
            player?.setSkipSilence(enabled)
        }
        load()
        player.onCollectionChange { [weak self] in self?.follow() }
        sound.onLayerEdited = { [weak self] in self?.keepEdit() }
        follow()
        observeSettings()
    }

    // MARK: Properties matching PlaybackProfiles.h & contract.md §4

    public var active: Bool { !activeCollection.isEmpty }

    public var activeName: String {
        let saved = entries[activeCollection]?.name ?? ""
        return saved.isEmpty ? player.playingCollectionName : saved
    }

    /// Effective silence skipping: active profile's choice, else `settings.skipSilence`.
    public var skipsSilence: Bool {
        entries[activeCollection]?.profile.skipSilence ?? settings.skipSilence
    }

    public var skipSilenceFromProfile: Bool {
        entries[activeCollection]?.profile.skipSilence != nil
    }

    public var crossfadeFromProfile: Bool {
        entries[activeCollection]?.profile.crossfade != nil
    }

    public var crossfades: Bool { player.crossfadeEnabled }

    // MARK: Actions

    public func profile(_ id: String) -> Profile? {
        entries[id]?.profile
    }

    public func hasProfile(_ id: String) -> Bool {
        entries[id] != nil
    }

    /// Name of a built-in or saved equalizer preset matching `gains`, else empty.
    public func matchedPresetName(for gains: [Double]) -> String {
        guard !gains.isEmpty else { return "" }
        for presetName in sound.presetNames {
            let preset = sound.presetGains(presetName)
            guard preset.count == gains.count else { continue }
            if zip(preset, gains).allSatisfy({ abs($0 - $1) < 0.25 }) {
                return presetName
            }
        }
        return ""
    }

    /// Concise summary of a collection's overrides for tooltips, empty when none.
    public func summary(_ id: String) -> String {
        guard let entry = entries[id]?.profile else { return "" }
        var parts: [String] = []
        if let tempo = entry.tempo {
            parts.append(String(format: "%.2f×", tempo))
        }
        if let gains = entry.gains {
            let preset = entry.curveName.isEmpty ? matchedPresetName(for: gains) : entry.curveName
            if !preset.isEmpty {
                parts.append(sound.isSavedPreset(preset) ? preset : tr(preset))
            } else {
                parts.append(tr("Equalizer"))
            }
        }
        if let crossfade = entry.crossfade {
            if crossfade == 0 {
                parts.append("\(tr("Crossfade")): \(tr("Off"))")
            } else {
                parts.append("\(tr("Crossfade")) \(crossfade)\(tr(" s"))")
            }
        }
        if let skipSilence = entry.skipSilence {
            parts.append("\(tr("Skip silence")): \(skipSilence ? tr("On") : tr("Off"))")
        }
        return parts.joined(separator: " · ")
    }

    /// Saves a collection's profile; one with no overrides clears it.
    public func setProfile(_ id: String, name: String, _ profile: Profile) {
        guard !id.isEmpty else { return }
        let cleaned = Self.sanitized(profile)
        guard cleaned.hasOverrides else {
            clearProfile(id)
            return
        }
        let cleanName = String(name.prefix(Self.maximumNameLength))
        let next = StoredEntry(name: cleanName, profile: cleaned)
        if entries[id] == next { return }
        if entries[id] == nil && entries.count >= Self.maximumProfiles { return }
        entries[id] = next
        save()
        if id == player.playingCollection {
            activeCollection = ""
            follow()
        }
    }

    public func clearProfile(_ id: String) {
        guard entries.removeValue(forKey: id) != nil else { return }
        save()
        if id == activeCollection { follow() }
    }

    /// Lays the playing collection's profile over `Sound`, `Player` and silence skipping, or lifts it.
    public func follow() {
        let playing = player.playingCollection ?? ""
        let stored = entries[playing]
        activeCollection = stored != nil ? playing : ""
        let profile = stored?.profile
        sound.setLayer(tempo: profile?.tempo, gains: profile?.gains)
        player.setCrossfadeOverride(profile?.crossfade)
        applySkipSilence(skipsSilence)
    }

    /// Re-applies settings-derived overrides synchronously (e.g. after `settings.skipSilence` changes).
    public func syncSettings() {
        follow()
    }

    private func keepEdit() {
        guard !activeCollection.isEmpty, var entry = entries[activeCollection] else { return }
        if let tempo = sound.layerTempo { entry.profile.tempo = tempo }
        if let gains = sound.layerGains {
            entry.profile.gains = gains
            entry.profile.curveName = sound.activePresetName
        }
        entries[activeCollection] = entry
        save()
    }

    private func observeSettings() {
        withObservationTracking {
            _ = settings.skipSilence
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.follow()
                self.observeSettings()
            }
        }
    }

    // MARK: Sanitization & Persistence

    private static func sanitized(_ raw: Profile) -> Profile {
        var clean = Profile()
        if let tempo = raw.tempo, tempo.isFinite {
            clean.tempo = min(max(tempo, Sound.minimumTempo), Sound.maximumTempo)
        }
        if let gains = raw.gains, !gains.isEmpty, gains.count <= maximumBands {
            clean.gains = gains.map { value in
                value.isFinite ? min(max(value, -Sound.maximumGain), Sound.maximumGain) : 0.0
            }
            clean.curveName = String(raw.curveName.prefix(maximumNameLength))
        }
        if let crossfade = raw.crossfade, crossfade >= 0 {
            clean.crossfade = min(crossfade, 12)
        }
        clean.skipSilence = raw.skipSilence
        return clean
    }

    private func load() {
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: StoredEntry].self, from: data) else { return }
        var loaded: [String: StoredEntry] = [:]
        for (id, entry) in decoded where !id.isEmpty && loaded.count < Self.maximumProfiles {
            let cleaned = Self.sanitized(entry.profile)
            guard cleaned.hasOverrides else { continue }
            loaded[id] = StoredEntry(name: String(entry.name.prefix(Self.maximumNameLength)), profile: cleaned)
        }
        entries = loaded
    }

    private func save() {
        guard let fileURL else { return }
        if entries.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(entries) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
