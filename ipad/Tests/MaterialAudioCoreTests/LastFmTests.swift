// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

/// Stands in for lastfm.rs: answers what a test laid out, and keeps what it
/// was asked.
private final class FakeLastFmService: LastFmService, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [[String: String]] = []
    private var answers: [String: [String]] = [:]

    /// The last answer of an operation stays. "!word" fails with it.
    func answer(_ operation: String, _ given: String...) { lock.withLock { answers[operation] = given } }

    func lastFm(_ json: String) async throws -> String {
        let request = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] ?? [:]
        let given: String = lock.withLock {
            asked.append(request.mapValues { "\($0)" })
            let operation = request["operation"] as? String ?? ""
            guard var waiting = answers[operation], let first = waiting.first else { return "{}" }
            if waiting.count > 1 { waiting.removeFirst() }
            answers[operation] = waiting
            return first
        }
        if given.hasPrefix("!") { throw CoreError(String(given.dropFirst())) }
        return given
    }

    var operations: [String] { lock.withLock { asked.compactMap { $0["operation"] } } }
    func last(_ operation: String) -> [String: String]? {
        lock.withLock { asked.last { $0["operation"] == operation } }
    }
    func count(_ operation: String) -> Int { operations.filter { $0 == operation }.count }
}

private final class LockedSecrets: SecretStore {
    struct Locked: Error {}
    func read() throws -> Data? { throw Locked() }
    func write(_: Data) throws { throw Locked() }
    func delete() throws { throw Locked() }
}

@MainActor
final class LastFmTests: XCTestCase {
    private var directory: URL!
    private var service: FakeLastFmService!
    private var secrets: SupportMemorySecrets!
    private var settings: Settings!
    private var listen: Listen?
    private var heldBack = false

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ma-lastfm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        service = FakeLastFmService()
        secrets = SupportMemorySecrets()
        settings = Settings(directory: directory)
        listen = nil
        heldBack = false
        service.answer("token", #"{"token":"t","url":"https://www.last.fm/api/auth/?api_key=key&token=t"}"#)
        service.answer("session", #"{"name":"listener","sessionKey":"session-key"}"#)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func make(_ store: SecretStore? = nil) -> LastFm {
        LastFm(
            service: service, secrets: store ?? secrets, settings: settings, directory: directory,
            listening: { [weak self] in self?.listen },
            durationMs: { 200_000 },
            holdsBack: { [weak self] in self?.heldBack ?? false },
            sleep: { seconds in
                // the wait between two sends is the test's to end
                if seconds > 5 { try await Task.sleep(for: .seconds(600)) }
                await Task.yield()
            }
        )
    }

    private func connected() async -> LastFm {
        let lastFm = make()
        await lastFm.saveKeys(apiKey: "key", secret: "secret")
        lastFm.connect { _ in }
        await lastFm.waitForConnect()
        XCTAssertTrue(lastFm.connected)
        return lastFm
    }

    private func track(_ id: String = "youtube:track:a", durationMs: Int = 200_000, artist: String = "X, Y") -> Track {
        Track(id: id, title: "A", artist: artist, album: "B", durationMs: durationMs, source: .youtube("a"),
              artists: artist.isEmpty || artist == "Unknown Artist" ? [] : [Card(kind: .artist, id: "x", title: "X")])
    }

    func testASongCountsAfterHalfOfItOrFourMinutes() {
        XCTAssertNil(LastFm.neededMs(durationMs: 0))
        XCTAssertNil(LastFm.neededMs(durationMs: 30_000))
        XCTAssertEqual(LastFm.neededMs(durationMs: 31_000), 15_500)
        XCTAssertEqual(LastFm.neededMs(durationMs: 3_600_000), 240_000)
    }

    func testAnAccountIsConnectedKeptAndForgotten() async throws {
        let lastFm = make()
        await lastFm.restore()
        XCTAssertFalse(lastFm.configured)
        lastFm.connect { _ in XCTFail("nothing to connect with") }
        XCTAssertTrue(service.operations.isEmpty)

        service.answer("session", "!notAuthorized", "!network", #"{"name":"listener","sessionKey":"session-key"}"#)
        await lastFm.saveKeys(apiKey: " key ", secret: "secret\n")
        XCTAssertTrue(lastFm.configured)
        XCTAssertFalse(lastFm.connected)
        var opened: URL?
        lastFm.connect { opened = $0 }
        XCTAssertTrue(lastFm.connecting)
        await lastFm.waitForConnect()
        XCTAssertEqual(opened?.host(), "www.last.fm")
        XCTAssertTrue(lastFm.connected)
        XCTAssertFalse(lastFm.connecting)
        XCTAssertEqual(lastFm.userName, "listener")
        XCTAssertEqual(service.count("session"), 3)
        XCTAssertEqual(service.last("configure")?["sessionKey"], "session-key")
        XCTAssertEqual(service.last("configure")?["apiKey"], "key")
        XCTAssertEqual(service.last("configure")?["directory"], directory.path)

        // nothing secret is in the settings
        let written = (try? String(contentsOf: directory.appendingPathComponent("settings.json"), encoding: .utf8)) ?? ""
        XCTAssertFalse(written.contains("session-key"))

        // started again
        let next = make()
        await next.restore()
        XCTAssertTrue(next.connected)
        XCTAssertEqual(next.userName, "listener")

        await next.disconnect()
        XCTAssertTrue(next.configured)
        XCTAssertFalse(next.connected)
        XCTAssertEqual(service.operations.last, "disconnect")
        XCTAssertFalse(String(decoding: try XCTUnwrap(secrets.read()), as: UTF8.self).contains("session-key"))
        await next.disconnect(keys: true)
        XCTAssertFalse(next.configured)
        XCTAssertNil(try secrets.read())
    }

    func testKeysTheCoreWillNotTakeLeaveTheAccountAlone() async throws {
        let lastFm = await connected()
        let before = try secrets.read()
        service.answer("configure", "!invalidKey")
        await lastFm.saveKeys(apiKey: "not a key", secret: "secret")
        XCTAssertEqual(lastFm.problem, LastFm.explained("invalidKey"))
        XCTAssertTrue(lastFm.connected)
        XCTAssertEqual(try secrets.read(), before)
    }

    func testSigningInExplainsItselfAndCanBeGivenUp() async {
        let lastFm = make()
        await lastFm.saveKeys(apiKey: "key", secret: "wrong")
        service.answer("token", "!invalidKey")
        lastFm.connect { _ in XCTFail("no page without a token") }
        await lastFm.waitForConnect()
        XCTAssertFalse(lastFm.connecting)
        XCTAssertTrue(lastFm.problem.contains("API key"))

        service.answer("token", #"{"token":"t","url":"https://www.last.fm/"}"#)
        service.answer("session", "!notAuthorized")
        lastFm.connect { _ in }
        await lastFm.waitForConnect()
        XCTAssertEqual(lastFm.problem, LastFm.explained("tokenExpired"))

        lastFm.connect { _ in }
        lastFm.cancelConnect()
        XCTAssertFalse(lastFm.connecting)
        XCTAssertFalse(lastFm.connected)

        let locked = make(LockedSecrets())
        await locked.restore()
        XCTAssertEqual(locked.problem, LastFm.explained("keyring"))
    }

    func testASongIsAnnouncedAndThenScrobbledOnce() async {
        let lastFm = await connected()
        let startedAt = Date(timeIntervalSince1970: 1_800_000_000)
        service.answer("scrobble", #"{"pending":1,"problem":"network","retryAfter":30}"#)

        for heard in [0, 1_900] {
            listen = Listen(track: track(), startedAt: startedAt, listenedMs: heard)
            lastFm.follow()
        }
        await lastFm.waitForSending()
        XCTAssertEqual(service.count("nowPlaying"), 0)
        for heard in [2_100, 50_000, 99_999] {
            listen?.listenedMs = heard
            lastFm.follow()
        }
        await lastFm.waitForSending()
        XCTAssertEqual(service.count("nowPlaying"), 1)
        XCTAssertEqual(service.last("nowPlaying")?["artist"], "X")
        XCTAssertEqual(service.count("scrobble"), 0)
        listen?.listenedMs = 100_000
        lastFm.follow()
        listen?.listenedMs = 150_000
        lastFm.follow()
        lastFm.follow(finished: listen)
        await lastFm.waitForSending()
        XCTAssertEqual(service.count("scrobble"), 1)
        XCTAssertEqual(service.last("scrobble")?["timestamp"], "1800000000")
        XCTAssertEqual(service.last("scrobble")?["duration"], "200")
        XCTAssertEqual(lastFm.pending, 1)
        // being offline is no fault to show
        XCTAssertEqual(lastFm.problem, "")

        // the same song again is a play of its own, and one that ends between
        // two looks still counts
        listen = Listen(track: track(), startedAt: startedAt.addingTimeInterval(200), listenedMs: 0)
        lastFm.follow()
        listen?.listenedMs = 180_000
        lastFm.follow(finished: listen)
        service.answer("scrobble", #"{"pending":0}"#)
        await lastFm.waitForSending()
        XCTAssertEqual(service.count("scrobble"), 2)
    }

    func testWhatIsHeldBackIsNeverSent() async {
        let lastFm = await connected()
        let startedAt = Date(timeIntervalSince1970: 1_800_000_000)
        // history paused, or playing for the PC
        heldBack = true
        listen = Listen(track: track(), startedAt: startedAt, listenedMs: 150_000)
        lastFm.follow()
        lastFm.follow(finished: listen)
        // let go halfway: what was heard before does not count
        heldBack = false
        lastFm.follow()
        listen?.listenedMs = 180_000
        lastFm.follow()
        await lastFm.waitForSending()
        XCTAssertEqual(service.count("scrobble"), 0)

        settings.lastFmScrobbling = false
        listen = Listen(track: track(), startedAt: startedAt.addingTimeInterval(500), listenedMs: 150_000)
        lastFm.follow()
        settings.lastFmScrobbling = true
        // no artist to go by, and one too short
        for song in [track(artist: "Unknown Artist"), track(artist: ""), track(durationMs: 20_000)] {
            listen = Listen(track: song, startedAt: startedAt.addingTimeInterval(900), listenedMs: 0)
            lastFm.follow()
            listen?.listenedMs = 190_000
            lastFm.follow()
        }
        await lastFm.waitForSending()
        XCTAssertEqual(service.count("scrobble"), 0)
    }

    func testASessionThatEndedAsksForAnother() async {
        let lastFm = await connected()
        service.answer("scrobble", #"{"pending":1,"problem":"invalidSession"}"#)
        listen = Listen(track: track(), startedAt: Date(), listenedMs: 0)
        lastFm.follow()
        listen?.listenedMs = 120_000
        lastFm.follow()
        await lastFm.waitForSending()
        XCTAssertTrue(lastFm.needsReconnect)
        XCTAssertEqual(lastFm.pending, 1)
        XCTAssertEqual(lastFm.problem, LastFm.explained("invalidSession"))
        service.answer("flush", #"{"pending":0,"accepted":1}"#)
        lastFm.connect { _ in }
        await lastFm.waitForConnect()
        XCTAssertFalse(lastFm.needsReconnect)
        XCTAssertEqual(lastFm.pending, 0)
        XCTAssertEqual(lastFm.problem, "")
    }

    func testStatisticsAreReadAsTheCoreGivesThem() async {
        let lastFm = await connected()
        service.answer("stats", """
        {"name":"listener","url":"https://www.last.fm/user/listener","period":"7day","total":1234,"plays":null,
         "artistCount":3,"albumCount":4,"trackCount":5,"since":1500000000,
         "artists":[{"name":"X","artist":"","plays":7,"url":"https://www.last.fm/music/X"}],"albums":[],
         "tracks":[{"name":"A","artist":"X","plays":7,"url":""}],
         "recent":[{"name":"A","artist":"X","album":"B","at":0,"playing":true,"url":""}],"recentHidden":true}
        """)
        await lastFm.loadStats()
        XCTAssertEqual(lastFm.stats?.total, 1234)
        XCTAssertNil(lastFm.stats?.plays)
        XCTAssertEqual(lastFm.stats?.recent.first?.playing, true)
        XCTAssertFalse(lastFm.statsLoading)
        service.answer("stats", "!private")
        await lastFm.choose(.overall)
        XCTAssertEqual(service.last("stats")?["period"], "overall")
        XCTAssertEqual(lastFm.statsProblem, LastFm.explained("private"))
        XCTAssertEqual(lastFm.stats?.total, 1234)
    }

    /// The whole way: the core refuses what it was not configured for, in the
    /// one word the app goes by. Nothing is sent anywhere.
    func testTheCoreAnswersInWords() async throws {
        let bridge = try XCTUnwrap(CoreBridge())
        do {
            _ = try await bridge.lastFm(#"{"operation":"token"}"#)
            XCTFail("expected a refusal")
        } catch let error as CoreError {
            XCTAssertEqual(error.message, "notConfigured")
        }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: [
            "operation": "configure", "apiKey": "0123456789abcdef", "secret": "fedcba9876543210", "name": "", "sessionKey": "",
            "directory": directory.path,
        ]), as: UTF8.self)
        let answer = try await bridge.lastFm(json)
        XCTAssertTrue(answer.contains(#""connected":false"#), answer)
    }
}
