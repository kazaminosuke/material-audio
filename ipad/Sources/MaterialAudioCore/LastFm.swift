// SPDX-License-Identifier: GPL-3.0-or-later
import CSwiftifyCore
import Foundation
import Observation

/// Runs one operation of spotify-core's lastfm.rs, which the PC app shares.
/// Fails with a `CoreError` whose message is one word for what went wrong.
public protocol LastFmService: Sendable {
    func lastFm(_ json: String) async throws -> String
}

extension CoreBridge: LastFmService {
    /// Never log what is passed here or what comes back.
    public func lastFm(_ json: String) async throws -> String {
        try await call { swiftify_core_lastfm_request($0, $1, json) }
    }
}

/// What a person's Last.fm account has heard, wherever it was.
public struct LastFmStats: Decodable, Equatable, Sendable {
    public struct Ranked: Decodable, Equatable, Sendable {
        public var name: String
        /// empty for an artist
        public var artist: String
        public var plays: Int
        public var url: String
    }

    public struct Heard: Decodable, Equatable, Sendable {
        public var name: String
        public var artist: String
        public var album: String
        /// seconds since 1970; 0 while it plays
        public var at: Double
        public var playing: Bool
        public var url: String
    }

    public var name: String
    public var url: String
    public var period: String
    public var total: Int
    /// in the period; nil when the profile hides it
    public var plays: Int?
    public var artistCount: Int
    public var albumCount: Int
    public var trackCount: Int
    /// seconds since 1970, or 0
    public var since: Double
    public var artists: [Ranked]
    public var albums: [Ranked]
    public var tracks: [Ranked]
    public var recent: [Heard]
    public var recentHidden: Bool
}

public enum LastFmPeriod: String, CaseIterable, Sendable {
    case week = "7day", month = "1month", quarter = "3month", half = "6month", year = "12month", overall
}

/// The person's own Last.fm account, through an API account of their own
/// (src/stats/LastFm.cpp): signing in, scrobbling what plays on this iPad, and
/// its statistics.
///
/// The API key, shared secret and session are in the Keychain and in memory,
/// and nowhere else.
@MainActor
@Observable
public final class LastFm {
    private struct Kept: Codable {
        var apiKey: String
        var secret: String
        var name: String
        var sessionKey: String
    }

    private struct Sent: Decodable {
        var pending: Int
        var problem: String?
        var retryAfter: Int?
    }

    /// A song longer than 30 seconds counts once half of it, or four minutes,
    /// were heard: Last.fm's rules.
    nonisolated public static func neededMs(durationMs: Int) -> Int? {
        durationMs > 30_000 ? min(durationMs / 2, 240_000) : nil
    }

    public private(set) var configured = false
    public private(set) var connected = false
    /// signed in, but Last.fm no longer takes it
    public private(set) var needsReconnect = false
    /// waiting for the person to allow it on last.fm
    public private(set) var connecting = false
    public private(set) var userName = ""
    /// plays still to be sent
    public private(set) var pending = 0
    /// What is wrong, in words; empty when nothing is.
    public var problem: String { Self.explained(problemCode) }

    public private(set) var period = LastFmPeriod.week
    public private(set) var stats: LastFmStats?
    public private(set) var statsLoading = false
    public var statsProblem: String { Self.explained(statsProblemCode) }

    private var problemCode = ""
    private var statsProblemCode = ""

    @ObservationIgnored private let service: LastFmService?
    @ObservationIgnored private let secrets: SecretStore?
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let directory: URL
    /// what plays now, as far as it was heard
    @ObservationIgnored private let listening: () -> Listen?
    /// not while history is paused, or while this iPad plays for the PC, which
    /// scrobbles itself
    @ObservationIgnored private let holdsBack: () -> Bool
    @ObservationIgnored private let durationMs: () -> Int
    @ObservationIgnored private let sleep: @Sendable (Int) async throws -> Void

    @ObservationIgnored private var kept: Kept?
    /// the core has been given the account
    @ObservationIgnored private var given = false
    /// counts up when the account changes or signing in is given up
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var statsTurn = 0
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    /// one after the other, so that a scrobble never overtakes its account
    @ObservationIgnored private var sending: Task<Void, Never>?

    private struct Following {
        var trackID: String
        var startedAt: Date
        /// heard before this began to count
        var before = 0
        var since: Date
        var told = false
        var counted = false
    }
    @ObservationIgnored private var following: Following?

    /// Without a service or a secret store there is no Last.fm.
    public var available: Bool { service != nil && secrets != nil }

    public init(
        service: LastFmService?,
        secrets: SecretStore?,
        settings: Settings,
        directory: URL,
        listening: @escaping () -> Listen? = { nil },
        durationMs: @escaping () -> Int = { 0 },
        holdsBack: @escaping () -> Bool = { false },
        sleep: @escaping @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.service = service
        self.secrets = secrets
        self.settings = settings
        self.directory = directory
        self.listening = listening
        self.durationMs = durationMs
        self.holdsBack = holdsBack
        self.sleep = sleep
    }

    deinit {
        connectTask?.cancel()
        retryTask?.cancel()
    }

    // MARK: Talking to the core

    private func run(_ request: [String: Any]) async throws -> Data {
        if !given, let kept {
            let asked = turn
            try await give(kept)
            guard asked == turn else { throw CancellationError() }
            given = true
        }
        return try await send(request)
    }

    private func give(_ account: Kept) async throws {
        _ = try await send([
            "operation": "configure", "apiKey": account.apiKey, "secret": account.secret,
            "name": account.name, "sessionKey": account.sessionKey, "directory": directory.path,
        ])
    }

    private func send(_ request: [String: Any]) async throws -> Data {
        guard let service else { throw CoreError("notConfigured") }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        return Data(try await service.lastFm(json).utf8)
    }

    private func code(_ error: Error) -> String { (error as? CoreError)?.message ?? "service" }

    // MARK: Keys and signing in

    /// The saved account, at launch.
    public func restore() async {
        guard available, let secrets else { return }
        let asked = turn
        let read = await Task.detached { Result { try secrets.read() } }.value
        guard asked == turn else { return }
        switch read {
        case .failure:
            problemCode = "keyring"
        case let .success(data):
            guard let data, let found = try? JSONDecoder().decode(Kept.self, from: data) else { return }
            use(found)
            if connected { await sendPending() }
        }
    }

    private func use(_ account: Kept?) {
        turn += 1
        connectTask?.cancel()
        connectTask = nil
        retryTask?.cancel()
        connecting = false
        needsReconnect = false
        kept = account
        given = false
        configured = account != nil
        connected = !(account?.sessionKey ?? "").isEmpty
        userName = account?.name ?? ""
        pending = 0
        problemCode = ""
        following = nil
        statsTurn += 1
        stats = nil
        statsLoading = false
        statsProblemCode = ""
    }

    private func keep() {
        do {
            if let kept { try secrets?.write(JSONEncoder().encode(kept)) } else { try secrets?.delete() }
        } catch {
            // It works until the app closes, but the person has to know.
            problemCode = "keyring"
        }
    }

    /// Keeps the person's API key and shared secret. Others than before also
    /// end the session, which belongs to them.
    public func saveKeys(apiKey: String, secret: String) async {
        let apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard available, !apiKey.isEmpty, !secret.isEmpty,
              apiKey != kept?.apiKey || secret != kept?.secret else { return }
        let account = Kept(apiKey: apiKey, secret: secret, name: "", sessionKey: "")
        let asked = turn
        problemCode = ""
        do {
            // What the core will not take leaves everything as it was.
            try await give(account)
        } catch {
            problemCode = code(error)
            return
        }
        guard asked == turn else {
            given = false
            return
        }
        use(account)
        keep()
    }

    /// Asks for a token, has `open` show last.fm's page to the person, and
    /// waits until they allowed it there.
    public func connect(open: @escaping @MainActor (URL) -> Void) {
        guard configured, !connecting else { return }
        turn += 1
        connecting = true
        problemCode = ""
        connectTask = Task { [weak self, turn] in await self?.askForAccount(turn, open: open) }
    }

    public func cancelConnect() {
        guard connecting else { return }
        turn += 1
        connectTask?.cancel()
        connectTask = nil
        connecting = false
    }

    /// For tests: until signing in has come to an end.
    func waitForConnect() async { await connectTask?.value }

    private struct Token: Decodable { var token: String; var url: String }
    private struct Session: Decodable { var name: String; var sessionKey: String }

    private func askForAccount(_ asked: Int, open: @MainActor (URL) -> Void) async {
        var failure = "tokenExpired"
        do {
            let token = try JSONDecoder().decode(Token.self, from: try await run(["operation": "token"]))
            guard asked == turn, let url = URL(string: token.url) else { return }
            open(url)
            for _ in 0 ..< 180 {
                try await sleep(5)
                guard asked == turn else { return }
                do {
                    let data = try await run(["operation": "session", "token": token.token])
                    let session = try JSONDecoder().decode(Session.self, from: data)
                    guard asked == turn, var account = kept else { return }
                    account.name = session.name
                    account.sessionKey = session.sessionKey
                    use(account)
                    keep()
                    await sendPending()
                    return
                } catch let error as CoreError {
                    // not allowed yet, or not reached just now
                    if ["notAuthorized", "network", "service", "rateLimited"].contains(error.message) { continue }
                    failure = error.message
                    break
                }
            }
        } catch is CancellationError {
            return
        } catch {
            failure = code(error)
        }
        guard asked == turn else { return }
        connecting = false
        problemCode = failure
    }

    /// Forgets the session and what was still to be sent; `keys` too.
    public func disconnect(keys: Bool = false) async {
        guard configured else { return }
        var account = keys ? nil : kept
        account?.name = ""
        account?.sessionKey = ""
        use(account)
        keep()
        _ = try? await send(["operation": "disconnect", "directory": directory.path])
    }

    nonisolated static func explained(_ code: String) -> String {
        switch code {
        case "": return ""
        case "keyring": return tr("Could not access this iPad's Keychain. Try again.")
        case "invalidKey": return tr("Last.fm did not accept the API key or shared secret. Check both.")
        case "invalidSession":
            return tr("Last.fm no longer accepts this sign-in. Connect again. Plays are kept until then.")
        case "tokenExpired": return tr("It was not allowed on last.fm in time. Try again.")
        case "rateLimited": return tr("Last.fm asks to wait a while. Try again later.")
        case "private": return tr("This is hidden by your privacy settings on Last.fm.")
        case "network": return tr("Could not reach Last.fm. Check your connection.")
        default: return tr("Last.fm is not working right now. Try again later.")
        }
    }

    // MARK: Scrobbling

    /// Looks at what plays. Called with every tick of the player, and with
    /// `finished` as a song ends.
    public func follow(finished: Listen? = nil) {
        guard connected, settings.lastFmScrobbling, !holdsBack(),
              let listen = finished ?? listening(), let song = Self.described(listen.track) else {
            // what is heard from now on starts at nothing
            if finished == nil { following = nil }
            return
        }
        var state: Following
        if let known = following, known.trackID == listen.track.id, known.startedAt == listen.startedAt {
            state = known
        } else {
            // A song that ended without ever being followed was held back.
            guard finished == nil else { return }
            // Followed from its beginning, unless it had been held back.
            let fresh = listen.listenedMs < 2_000
            state = Following(trackID: listen.track.id, startedAt: listen.startedAt,
                              before: fresh ? 0 : listen.listenedMs, since: fresh ? listen.startedAt : Date())
        }
        let heard = listen.listenedMs - state.before
        // The stream knows its length better, but only of the song that still plays.
        let length = listen.track.durationMs > 0 ? listen.track.durationMs : finished == nil ? durationMs() : 0
        var request = song
        request["duration"] = length / 1000
        if !state.told, heard >= 2_000, finished == nil {
            state.told = true
            request["operation"] = "nowPlaying"
            submit(request, counts: false)
        }
        if !state.counted, let needed = Self.neededMs(durationMs: length), heard >= needed {
            state.counted = true
            request["operation"] = "scrobble"
            request["timestamp"] = Int(state.since.timeIntervalSince1970)
            submit(request, counts: true)
        }
        following = state
    }

    /// Last.fm knows a song by one artist: the first, where they are told
    /// apart. A file without tags has none to go by.
    private static func described(_ track: Track) -> [String: Any]? {
        let first = track.artists.first?.title.trimmingCharacters(in: .whitespaces) ?? ""
        let artist = first.isEmpty ? track.artist.trimmingCharacters(in: .whitespaces) : first
        let title = track.title.trimmingCharacters(in: .whitespaces)
        guard !artist.isEmpty, !title.isEmpty, artist != "Unknown Artist", artist != tr("Unknown Artist") else { return nil }
        return ["artist": artist, "track": title, "album": track.album.trimmingCharacters(in: .whitespaces)]
    }

    private func submit(_ request: [String: Any], counts: Bool) {
        let asked = turn
        // Only text goes to the other task: a dictionary of Any may not.
        guard let data = try? JSONSerialization.data(withJSONObject: request) else { return }
        let before = sending
        sending = Task { [weak self] in
            await before?.value
            await self?.deliver(data, turn: asked, counts: counts)
        }
    }

    /// For tests: until all that was handed over has been answered.
    func waitForSending() async { await sending?.value }

    private func deliver(_ data: Data, turn asked: Int, counts: Bool) async {
        guard asked == turn, let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        do {
            let answer = try await run(request)
            if counts, asked == turn { took(answer) }
        } catch {
            guard asked == turn else { return }
            failed(code(error))
        }
    }

    /// Being offline is no problem to show: the plays wait.
    private func failed(_ code: String) {
        guard code == "invalidSession" || code == "invalidKey" else { return }
        if code == "invalidSession" { needsReconnect = true }
        problemCode = code
    }

    /// What lastfm.rs said of a send, and when it wants to be asked again.
    private func took(_ data: Data) {
        guard let answer = try? JSONDecoder().decode(Sent.self, from: data) else { return }
        pending = answer.pending
        problemCode = ""
        failed(answer.problem ?? "")
        retryTask?.cancel()
        retryTask = nil
        guard let wait = answer.retryAfter, wait > 0 else { return }
        retryTask = Task { [weak self, sleep] in
            guard (try? await sleep(min(wait, 86_400))) != nil, !Task.isCancelled else { return }
            await self?.sendPending()
        }
    }

    /// Sends what is waiting now.
    public func sendPending() async {
        guard connected else { return }
        let asked = turn
        if let answer = try? await run(["operation": "flush"]), asked == turn { took(answer) }
    }

    // MARK: Statistics

    public func choose(_ period: LastFmPeriod) async {
        guard period != self.period else { return }
        self.period = period
        await loadStats()
    }

    /// Asks for the statistics of the chosen period. What was asked within the
    /// last two minutes is not asked again unless `fresh`.
    public func loadStats(fresh: Bool = false) async {
        guard connected else { return }
        statsTurn += 1
        let asked = statsTurn
        statsLoading = true
        statsProblemCode = ""
        do {
            let data = try await run(["operation": "stats", "period": period.rawValue, "fresh": fresh])
            let found = try JSONDecoder().decode(LastFmStats.self, from: data)
            guard asked == statsTurn else { return }
            stats = found
        } catch {
            guard asked == statsTurn else { return }
            statsProblemCode = code(error)
        }
        statsLoading = false
    }
}
