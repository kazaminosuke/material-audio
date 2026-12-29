// SPDX-License-Identifier: GPL-3.0-or-later
// The songs kept on this iPad to be played offline, as src/library/OfflineStore.cpp
// has them on the PC: the core fetches and keeps them (spotify-core/src/offline),
// and this tells it what to keep and when it may use the network.
import CSwiftifyCore
import Foundation
import Observation

/// The part of the core that keeps songs offline.
public protocol OfflineService: Sendable {
    /// Keeps them in `directory` from now on: nil, or a word for what is in the way.
    func openOffline(_ directory: String) -> String?
    /// Carries out one operation. They are carried out in the order of the calls.
    func offline(_ json: String) -> Task<String, Error>
}

extension CoreBridge: OfflineService {
    public func openOffline(_ directory: String) -> String? {
        Self.take(swiftify_core_offline_open(handle, directory))
    }

    public func offline(_ json: String) -> Task<String, Error> {
        // the core has it before anything else is asked of it
        let job = begin { swiftify_core_offline_request($0, $1, json) }
        return Task { try await job.value }
    }
}

/// The format songs are kept offline in, wanted first; the core's codes.
public enum OfflineFormat: String, CaseIterable, Codable, Sendable {
    case opusBest, opusBalanced, aac, small

    var code: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

@MainActor
@Observable
public final class Offline {
    public enum State: Equatable, Sendable {
        case none, waiting, downloading, paused, failed, smart, pinned

        /// It is here, by hand or by itself.
        public var isHere: Bool { self == .smart || self == .pinned }
    }

    /// How a whole list stands.
    public struct Summary: Equatable, Sendable {
        public var total = 0
        public var kept = 0
        public var waiting = 0
        public var paused = 0
        public var failed = 0
        /// 0 to 1
        public var progress = 0.0
        public init() {}
    }

    struct Entry: Equatable {
        var track: Track
        var pinned: Bool
        var bytes: Int
        var savedAt: Int
        var format: String
    }

    struct Job: Equatable {
        var state: State
        var pinned: Bool
        var error: String
    }

    /// There is a store, whatever is in it.
    public private(set) var available = false
    public private(set) var pinned: [Track] = []
    public private(set) var smart: [Track] = []
    /// Those asked for that are not here yet, or could not be had.
    public private(set) var queued: [Track] = []
    public private(set) var pinnedBytes = 0
    public private(set) var smartBytes = 0
    /// The file of every kept cover, by the address it came from.
    @ObservationIgnored public private(set) var covers: [String: String] = [:]

    private var entries: [String: Entry] = [:]
    private var jobs: [String: Job] = [:]
    /// Apart from the rest, so that only what shows it is drawn again.
    private var received: [String: Double] = [:]
    private var openProblem = ""
    private var waitingWord = ""
    private var online = true
    private var unmetered = true

    /// The covers there are changed.
    @ObservationIgnored public var onCoversChanged: (([String: String]) -> Void)?

    @ObservationIgnored private let service: OfflineService?
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let history: PlayHistory
    @ObservationIgnored private let liked: @MainActor () -> [Track]
    @ObservationIgnored private let reportError: @MainActor (String) -> Void
    @ObservationIgnored private let pause: @Sendable () async throws -> Void
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var config: Data?
    @ObservationIgnored private var listRevision = -1
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var hearing: Task<Void, Never>?

    public static let minimumSmartMegabytes = 50
    public static let maximumSmartMegabytes = 1_000_000
    /// More than any limit holds are never needed.
    private static let mostLiked = 500
    private static let recentDays = 14.0

    /// `liked` gives the liked songs, the latest first. `pause` lets several
    /// plays or settings be told to the core at once.
    public init(service: OfflineService?, settings: Settings, history: PlayHistory,
                liked: @escaping @MainActor () -> [Track] = { [] },
                reportError: @escaping @MainActor (String) -> Void = { _ in },
                pause: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(3)) }) {
        self.service = service
        self.settings = settings
        self.history = history
        self.liked = liked
        self.reportError = reportError
        self.pause = pause
    }

    deinit {
        following?.cancel()
        hearing?.cancel()
    }

    // MARK: Setting up

    /// Keeps them in `directory` from now on, and plays what is there already.
    public func open(_ directory: URL) {
        guard let service, following == nil else { return }
        // The songs can be had again: they have no place in a backup.
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)

        openProblem = service.openOffline(directory.path) ?? ""
        available = openProblem.isEmpty
        guard available else { return }
        configure()
        following = Task { [weak self, service] in await Self.follow(service) { self } }
    }

    /// The sign-in is settled, and downloads get what the account may have.
    public func setReady(_ ready: Bool) {
        guard self.ready != ready else { return }
        self.ready = ready
        configure()
        listeningChanged()
    }

    /// `unmetered` is Wi-Fi, a cable, or anything else not paid for by use.
    public func setNetwork(online: Bool, unmetered: Bool) {
        if self.online != online { self.online = online }
        if self.unmetered != unmetered { self.unmetered = unmetered }
        configure()
    }

    /// One of the settings it goes by is another.
    public func settingsChanged() {
        configure()
        listeningChanged()
    }

    /// Tells the core about the songs heard again and again, soon.
    public func listeningChanged() {
        guard available else { return }
        hearing?.cancel()
        hearing = Task { [weak self, pause] in
            guard (try? await pause()) != nil, !Task.isCancelled else { return }
            self?.hear()
        }
    }

    private func configure() {
        guard available else { return }
        let next: [String: Any] = [
            "preset": settings.offlineFormat.code,
            "podcastsSmall": settings.offlinePodcastsSmall,
            "smart": settings.offlineSmart,
            "smartLiked": settings.offlineSmartLiked,
            "smartLimit": settings.offlineSmartMegabytes * 1_000_000,
            "network": ready && online && (unmetered || !settings.offlineWifiOnly),
            "lyricProviders": settings.externalLyricsEnabled ? settings.activeExternalLyricsProviders : [],
            "wordLyrics": settings.wordLyrics,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: next, options: [.sortedKeys]), config != data else { return }
        config = data
        ask("configure", ["config": next])
    }

    private func hear() {
        guard available, settings.offlineSmart else { return }
        struct Heard {
            var track: Track
            var plays = 0
            var recent = 0
            var last = 0
            var liked = false
        }
        var heard: [String: Heard] = [:]
        let lately = Date().addingTimeInterval(-Self.recentDays * 86_400)
        for record in history.records where canKeep(record.track) && !record.track.isPodcastEpisode {
            var song = heard[record.track.id] ?? Heard(track: record.track)
            song.plays += 1
            if record.startedAt >= lately { song.recent += 1 }
            let at = Int(record.startedAt.timeIntervalSince1970 * 1000)
            if at >= song.last {
                song.last = at
                song.track = record.track
            }
            heard[record.track.id] = song
        }
        // A song tried once is none of these.
        heard = heard.filter { $0.value.plays >= 2 }
        if settings.offlineSmartLiked {
            for track in liked().prefix(Self.mostLiked) where canKeep(track) && !track.isPodcastEpisode {
                heard[track.id, default: Heard(track: track)].liked = true
            }
        }
        ask("heard", ["songs": heard.values.compactMap { song -> [String: Any]? in
            guard var body = Self.body(of: song.track) else { return nil }
            body["plays"] = song.plays
            body["recentPlays"] = song.recent
            body["lastPlayedAt"] = song.last
            body["liked"] = song.liked
            return body
        }])
    }

    // MARK: What there is

    /// Why there is no store, as a sentence.
    public var problem: String {
        switch openProblem {
        case "": ""
        case "newer": tr("The offline songs were kept by a newer version of the app.")
        default: tr("Songs can't be kept offline here.")
        }
    }

    /// What the queue waits for, as a sentence; empty while it is at work.
    public var waitingFor: String {
        switch waitingWord {
        case "": return ""
        case "service": return tr("YouTube Music asked for a pause. It goes on by itself.")
        default:
            if !online { return tr("Waiting for a connection") }
            if !unmetered && settings.offlineWifiOnly { return tr("Waiting for Wi-Fi") }
            return tr("Waiting for YouTube Music")
        }
    }

    /// Something is being fetched right now.
    public var busy: Bool { jobs.values.contains { $0.state == .downloading } }

    /// Whether songs like this one can be kept at all.
    public func canKeep(_ track: Track) -> Bool { available && track.videoID != nil }

    public func state(of track: Track) -> State {
        guard let id = track.videoID else { return .none }
        if let entry = entries[id] { return entry.pinned ? .pinned : .smart }
        // One kept by itself is no news before it is on its way.
        guard let job = jobs[id], job.pinned || job.state == .downloading else { return .none }
        return job.state
    }

    /// How much of it is here, 0 to 1.
    public func progress(of track: Track) -> Double {
        guard let id = track.videoID else { return 0 }
        return entries[id] != nil ? 1 : received[id] ?? 0
    }

    /// What became of it: its format and size, or what went wrong.
    public func details(of track: Track) -> String {
        guard let id = track.videoID else { return "" }
        if let entry = entries[id] { return entry.format + " · " + fileSizeText(Double(entry.bytes)) }
        guard let job = jobs[id] else { return "" }
        switch job.state {
        case .waiting: return tr("Waiting")
        case .paused: return tr("Paused")
        case .downloading: return tr("Downloading")
        case .failed: break
        case .none, .smart, .pinned: return ""
        }
        switch job.error {
        case "network": return tr("The connection was lost")
        case "refused": return tr("YouTube Music refused it")
        case "unavailable": return tr("Not available")
        case "storage": return tr("Could not write to the disk")
        default: return tr("Could not be downloaded")
        }
    }

    public func summary(of tracks: [Track]) -> Summary {
        var summary = Summary()
        var done = 0.0
        var seen = Set<String>()
        for track in tracks where canKeep(track) {
            guard let id = track.videoID, seen.insert(id).inserted else { continue }
            summary.total += 1
            if entries[id]?.pinned == true {
                summary.kept += 1
                done += 1
            } else if let job = jobs[id], job.pinned {
                switch job.state {
                case .paused: summary.paused += 1
                case .failed: summary.failed += 1
                default: summary.waiting += 1
                }
                done += received[id] ?? 0
            }
        }
        summary.progress = summary.total > 0 ? done / Double(summary.total) : 0
        return summary
    }

    /// The limit a person wrote, within what it may be; nil for what is no size.
    public static func megabytes(_ text: String, gigabytes: Bool) -> Int? {
        // a comma is a decimal point to many, and Japanese keyboards have wide digits
        let plain = text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let value = Double(plain), value.isFinite, value > 0 else { return nil }
        let megabytes = min((gigabytes ? value * 1000 : value).rounded(), Double(maximumSmartMegabytes))
        return max(Int(megabytes), minimumSmartMegabytes)
    }

    // MARK: Keeping and taking away

    public func save(_ track: Track) { save([track]) }

    /// Those of them that are not kept by hand yet.
    public func save(_ tracks: [Track]) {
        var seen = Set<String>()
        let songs = tracks.filter { track in
            guard canKeep(track), let id = track.videoID, entries[id]?.pinned != true else { return false }
            return (tracks.count == 1 || track.isPlayable) && seen.insert(id).inserted
        }
        if !songs.isEmpty { ask("save", ["songs": songs.compactMap(Self.body)]) }
    }

    public func remove(_ track: Track) {
        if canKeep(track), let id = track.videoID { ask("remove", ["ids": [id]]) }
    }

    public func remove(_ tracks: [Track]) { ask("remove", about: tracks) }
    /// Of those still on their way; of every one, given nil.
    public func pause(_ tracks: [Track]? = nil) { ask("pause", about: tracks) }
    public func resume(_ tracks: [Track]? = nil) { ask("resume", about: tracks) }
    public func cancel(_ tracks: [Track]? = nil) { ask("cancel", about: tracks) }
    public func clearSmart() { ask("clearSmart") }
    public func clearAll() { ask("clearAll") }

    private func ask(_ operation: String, about tracks: [Track]?) {
        guard let tracks else { return ask(operation) }
        let ids = tracks.compactMap(\.videoID).filter { entries[$0] != nil || jobs[$0] != nil }
        if !ids.isEmpty { ask(operation, ["ids": ids]) }
    }

    private func ask(_ operation: String, _ body: [String: Any] = [:]) {
        guard available, let service, let json = Self.json(body, operation) else { return }
        let reply = service.offline(json)
        Task { [weak self] in
            do {
                _ = try await reply.value
            } catch let error as CoreError where error.message == "storage" {
                self?.reportError(tr("The offline songs could not be written to the disk."))
            } catch is CoreError {
                self?.reportError(tr("The offline songs could not be changed."))
            } catch {}
        }
    }

    private static func json(_ body: [String: Any], _ operation: String) -> String? {
        var body = body
        body["operation"] = operation
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func body(of track: Track) -> [String: Any]? {
        guard let id = track.videoID else { return nil }
        // What names it in a playlist or a history of the account is not the song's.
        var song = track
        song.playlistItemID = nil
        song.historyToken = nil
        guard let data = try? JSONEncoder().encode(song),
              let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        var body: [String: Any] = [
            "id": id, "title": track.title, "artist": track.artist, "album": track.album,
            "durationMs": max(0, track.durationMs), "podcast": track.isPodcastEpisode, "song": object,
        ]
        if let artwork = track.artworkURL, artwork.hasPrefix("https://") { body["artworkUrl"] = artwork }
        return body
    }

    // MARK: Lyrics

    /// The lyrics kept with a song, as they came from their source.
    public struct KeptLyrics: Equatable, Sendable {
        public var reply: String
        public var fromExternal: Bool
        public var durationMs: Int
        public init(reply: String, fromExternal: Bool, durationMs: Int) {
            self.reply = reply
            self.fromExternal = fromExternal
            self.durationMs = durationMs
        }
    }

    public func lyrics(of track: Track) async -> KeptLyrics? {
        guard canKeep(track), let id = track.videoID, let service, let json = Self.json(["id": id], "lyrics"),
              let reply = try? await service.offline(json).value,
              let object = Self.object(reply), let text = object["reply"] as? String, !text.isEmpty else { return nil }
        return KeptLyrics(reply: text, fromExternal: object["external"] as? Bool ?? false,
                          durationMs: object["durationMs"] as? Int ?? 0)
    }

    /// Adds lyrics found later to a song that is kept; does nothing for others.
    public func keep(_ lyrics: KeptLyrics, of track: Track) {
        guard canKeep(track), let id = track.videoID else { return }
        ask("keepLyrics", ["id": id, "lyrics": [
            "reply": lyrics.reply, "external": lyrics.fromExternal, "durationMs": lyrics.durationMs,
        ] as [String: Any]])
    }

    // MARK: What the core says

    /// Holds the model only while there is something to tell it.
    private static func follow(_ service: OfflineService, _ owner: @escaping @MainActor () -> Offline?) async {
        var seen = 0
        while !Task.isCancelled {
            guard let watch = json(["revision": seen], "watch"),
                  let reply = try? await service.offline(watch).value, !Task.isCancelled,
                  let status = object(reply), let revision = status["revision"] as? Int else { return }
            seen = revision
            guard let model = owner() else { return }
            if status["listRevision"] as? Int != model.listRevision {
                guard let ask = json([:], "list"), let list = try? await service.offline(ask).value,
                      let found = object(list) else { return }
                model.take(list: found)
            }
            model.take(status: status)
        }
    }

    private static func object(_ json: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }

    private static func track(_ value: Any?) -> Track? {
        guard let value = value as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return try? JSONDecoder().decode(Track.self, from: data)
    }

    private func take(list: [String: Any]) {
        listRevision = list["listRevision"] as? Int ?? -1
        var found: [String: Entry] = [:]
        var files: [String: String] = [:]
        for row in list["entries"] as? [[String: Any]] ?? [] {
            guard let id = row["id"] as? String, let track = entries[id]?.track ?? Self.track(row["song"]) else { continue }
            let bitrate = (row["bitrate"] as? NSNumber)?.doubleValue ?? 0
            found[id] = Entry(
                track: track, pinned: row["pinned"] as? Bool ?? false, bytes: row["bytes"] as? Int ?? 0,
                savedAt: row["savedAt"] as? Int ?? 0,
                format: (row["codec"] as? String ?? "") + " " + tr("%1 kbps", Int((bitrate / 1000).rounded()))
            )
            if let url = row["artworkUrl"] as? String, let path = row["artworkPath"] as? String { files[url] = path }
        }
        if entries != found { entries = found }
        let newest = found.values.sorted { ($0.savedAt, $0.track.id) > ($1.savedAt, $1.track.id) }
        let mine = newest.filter(\.pinned).map(\.track)
        let others = newest.filter { !$0.pinned }.map(\.track)
        let coming = (list["jobs"] as? [[String: Any]] ?? []).filter { $0["pinned"] as? Bool ?? false }.compactMap { Self.track($0["song"]) }
        if pinned != mine { pinned = mine }
        if smart != others { smart = others }
        if queued != coming { queued = coming }
        if covers != files {
            covers = files
            onCoversChanged?(files)
        }
    }

    private func take(status: [String: Any]) {
        var found: [String: Job] = [:]
        var progress: [String: Double] = [:]
        for row in status["jobs"] as? [[String: Any]] ?? [] {
            guard let id = row["id"] as? String else { continue }
            let state: State = switch row["state"] as? String {
            case "running": .downloading
            case "paused": .paused
            case "failed": .failed
            default: .waiting
            }
            found[id] = Job(state: state, pinned: row["pinned"] as? Bool ?? false, error: row["error"] as? String ?? "")
            let total = (row["total"] as? NSNumber)?.doubleValue ?? 0
            if total > 0 { progress[id] = min(max((row["received"] as? NSNumber)?.doubleValue ?? 0, 0) / total, 1) }
        }
        func bytes(_ which: String) -> Int { (status[which] as? [String: Any])?["bytes"] as? Int ?? 0 }
        if jobs != found { jobs = found }
        if received != progress { received = progress }
        let word = status["waitingFor"] as? String ?? ""
        if waitingWord != word { waitingWord = word }
        if pinnedBytes != bytes("pinned") { pinnedBytes = bytes("pinned") }
        if smartBytes != bytes("smart") { smartBytes = bytes("smart") }
    }
}

/// A file's size in decimal units, with one decimal place below 100.
public func fileSizeText(_ bytes: Double) -> String {
    guard bytes > 0 else { return tr("Zero KB") }
    if bytes < 1000 { return String(Int(bytes.rounded())) + tr(" bytes") }
    let units = [tr("KB"), tr("MB"), tr("GB"), tr("TB")]
    var value = bytes / 1000
    var unit = 0
    while value >= 1000 && unit < units.count - 1 {
        value /= 1000
        unit += 1
    }
    return (value >= 100 ? String(Int(value.rounded())) : String(format: "%.1f", value)) + " " + units[unit]
}

/// A cover's address without the size asked for, which Google's image hosts
/// put after the last "=".
public func pictureOfCover(_ url: String) -> String {
    guard let host = URL(string: url)?.host?.lowercased(),
          host.hasSuffix("googleusercontent.com") || host.hasSuffix("ggpht.com"),
          let size = url.lastIndex(of: "="), let slash = url.lastIndex(of: "/"), size > slash else { return url }
    return String(url[..<size])
}
