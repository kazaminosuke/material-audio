// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

/// Stands in for the core's store: it takes down what it is asked, and says
/// what a test has it say.
private final class FakeOffline: OfflineService, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [[String: Any]] = []
    private var _directory: String?
    private var status = "{}"
    private var list = "{}"
    private var revision = 0
    private var _lyrics: [String: String] = [:]
    var problem: String?

    var directory: String? { lock.withLock { _directory } }
    func requests(_ operation: String) -> [[String: Any]] {
        lock.withLock { _requests.filter { $0["operation"] as? String == operation } }
    }
    func setLyrics(_ reply: String, for id: String) { lock.withLock { _lyrics[id] = reply } }

    func tell(status: String, list: String) {
        lock.withLock {
            revision += 1
            self.status = status.replacingOccurrences(of: "REVISION", with: String(revision))
            self.list = list.replacingOccurrences(of: "REVISION", with: String(revision))
        }
    }

    func openOffline(_ directory: String) -> String? {
        lock.withLock { _directory = directory }
        return problem
    }

    func offline(_ json: String) -> Task<String, Error> {
        let request = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        lock.withLock { _requests.append(request) }
        return Task {
            switch request["operation"] as? String {
            case "watch":
                let seen = request["revision"] as? Int ?? 0
                while lock.withLock({ revision == seen }) { try await Task.sleep(for: .milliseconds(1)) }
                return lock.withLock { status }
            case "list": return lock.withLock { list }
            case "lyrics": return lock.withLock { _lyrics[request["id"] as? String ?? ""] ?? "{}" }
            default: return "{}"
            }
        }
    }
}

private final class CountingLyrics: LyricsProviderClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _asked = 0
    var reply: String?
    var asked: Int { lock.withLock { _asked } }
    init(_ reply: String?) { self.reply = reply }

    func youtubeLyrics(videoID: String) async throws -> String {
        lock.withLock { _asked += 1 }
        guard let reply else { throw URLError(.notConnectedToInternet) }
        return reply
    }
    func externalLyrics(query: ExternalLyricsQuery) async throws -> String { throw URLError(.notConnectedToInternet) }
    func lyricsCandidates(query: ExternalLyricsQuery) async throws -> String { "{}" }
}

@MainActor
final class OfflineTests: XCTestCase {
    private var directory: URL!
    private var core: FakeOffline!
    private var settings: Settings!
    private var history: PlayHistory!
    private var liked: [Track] = []

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ma-offline-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        core = FakeOffline()
        settings = Settings(directory: directory)
        history = PlayHistory(fileURL: nil)
        liked = []
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    private func makeOffline(open: Bool = true) -> Offline {
        let offline = Offline(service: core, settings: settings, history: history,
                              liked: { [weak self] in self?.liked ?? [] }, pause: {})
        if open { offline.open(directory.appendingPathComponent("offline")) }
        return offline
    }

    private func song(_ id: String, title: String = "Song", episode: Bool = false) -> Track {
        Track(id: id, title: title, artist: "Artist", album: "Album", durationMs: 180_000,
              artworkURL: "https://lh3.googleusercontent.com/\(id)=w120-h120", source: .youtube(id), isEpisode: episode)
    }

    private func json(_ track: Track) -> String { String(decoding: try! JSONEncoder().encode(track), as: UTF8.self) }

    private func eventually(_ what: String, _ holds: () -> Bool) async {
        for _ in 0 ..< 2000 where !holds() { try? await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(holds(), what)
    }

    private func config() -> [String: Any]? { core.requests("configure").last?["config"] as? [String: Any] }

    /// Two songs here, one of each kind, one on its way and one that failed.
    private func fill(_ offline: Offline) async {
        core.tell(status: """
        {"revision":REVISION,"listRevision":REVISION,"waitingFor":"","pinned":{"count":1,"bytes":4000000},
         "smart":{"count":1,"bytes":2500000},"jobs":[
         {"id":"way","pinned":true,"state":"running","error":"","received":250,"total":1000},
         {"id":"lost","pinned":true,"state":"failed","error":"refused","received":0,"total":0},
         {"id":"soon","pinned":false,"state":"waiting","error":"","received":0,"total":0}]}
        """, list: """
        {"listRevision":REVISION,"entries":[
         {"id":"mine","song":\(json(song("mine"))),"pinned":true,"bytes":4000000,"savedAt":2,"codec":"Opus","bitrate":251000,
          "artworkUrl":"https://lh3.googleusercontent.com/mine=w120-h120","artworkPath":"/covers/mine"},
         {"id":"often","song":\(json(song("often"))),"pinned":false,"bytes":2500000,"savedAt":1,"codec":"Opus","bitrate":130000}],
         "jobs":[{"id":"way","song":\(json(song("way"))),"pinned":true},{"id":"lost","song":\(json(song("lost"))),"pinned":true},
          {"id":"soon","song":\(json(song("soon"))),"pinned":false}]}
        """)
        await eventually("the core's word is taken") { offline.queued.count == 2 }
    }

    func testTheSettingsStartAsAskedAndReachTheCore() async throws {
        XCTAssertEqual(settings.offlineFormat, .opusBest)
        XCTAssertTrue(settings.offlineSmart)
        XCTAssertFalse(settings.offlineSmartLiked)
        XCTAssertEqual(settings.offlineSmartMegabytes, 1000, "1 GB to begin with")
        XCTAssertTrue(settings.offlineWifiOnly, "an iPad may be on a mobile connection")

        let offline = makeOffline()
        XCTAssertEqual(core.directory, directory.appendingPathComponent("offline").path)
        XCTAssertEqual(config()?["preset"] as? Int, 0)
        XCTAssertEqual(config()?["smartLimit"] as? Int, 1_000_000_000)
        XCTAssertEqual(config()?["network"] as? Bool, false, "not before the sign-in is settled")
        offline.setReady(true)
        XCTAssertEqual(config()?["network"] as? Bool, true)

        settings.offlineFormat = .small
        settings.offlinePodcastsSmall = true
        settings.offlineSmartMegabytes = 750
        offline.settingsChanged()
        XCTAssertEqual(config()?["preset"] as? Int, 3)
        XCTAssertEqual(config()?["podcastsSmall"] as? Bool, true)
        XCTAssertEqual(config()?["smartLimit"] as? Int, 750_000_000)
        let told = core.requests("configure").count
        offline.settingsChanged()
        XCTAssertEqual(core.requests("configure").count, told, "nothing new is not told again")

        settings.offlineSmartMegabytes = 1
        XCTAssertEqual(settings.offlineSmartMegabytes, Offline.minimumSmartMegabytes)
        settings.offlineFormat = .aac
        settings.offlineWifiOnly = false
        let again = Settings(directory: directory)
        XCTAssertEqual(again.offlineFormat, .aac)
        XCTAssertFalse(again.offlineWifiOnly)
        XCTAssertEqual(again.offlineSmartMegabytes, Offline.minimumSmartMegabytes)
    }

    func testAMeteredConnectionWaitsOnlyWhenAsked() {
        let offline = makeOffline()
        offline.setReady(true)
        offline.setNetwork(online: true, unmetered: false)
        XCTAssertEqual(config()?["network"] as? Bool, false)
        settings.offlineWifiOnly = false
        offline.settingsChanged()
        XCTAssertEqual(config()?["network"] as? Bool, true)
        offline.setNetwork(online: false, unmetered: true)
        XCTAssertEqual(config()?["network"] as? Bool, false)
    }

    func testACustomSizeIsRead() {
        XCTAssertEqual(Offline.megabytes("1.5", gigabytes: true), 1500)
        XCTAssertEqual(Offline.megabytes("１，５", gigabytes: true), 1500)
        XCTAssertEqual(Offline.megabytes(" 750 ", gigabytes: false), 750)
        XCTAssertEqual(Offline.megabytes("3", gigabytes: false), Offline.minimumSmartMegabytes)
        XCTAssertEqual(Offline.megabytes("1e300", gigabytes: true), Offline.maximumSmartMegabytes)
        for text in ["", "abc", "0", "-4", "nan", "inf"] { XCTAssertNil(Offline.megabytes(text, gigabytes: true), text) }
    }

    func testWithNoStoreNothingIsAsked() {
        core.problem = "newer"
        let offline = makeOffline()
        XCTAssertFalse(offline.available)
        XCTAssertFalse(offline.problem.isEmpty)
        XCTAssertFalse(offline.canKeep(song("a")))
        offline.setReady(true)
        offline.save(song("a"))
        offline.clearAll()
        XCTAssertTrue(core.requests("configure").isEmpty)
        XCTAssertTrue(core.requests("save").isEmpty)
        XCTAssertTrue(core.requests("clearAll").isEmpty)
    }

    func testSavingTellsTheSongAndNotWhereItWasFound() throws {
        let offline = makeOffline()
        var track = song("ep", title: "Episode", episode: true)
        track.playlistItemID = "item"
        track.historyToken = "token"
        offline.save(track)
        let body = try XCTUnwrap((core.requests("save").last?["songs"] as? [[String: Any]])?.first)
        XCTAssertEqual(body["id"] as? String, "ep")
        XCTAssertEqual(body["podcast"] as? Bool, true)
        XCTAssertEqual(body["durationMs"] as? Int, 180_000)
        XCTAssertEqual(body["artworkUrl"] as? String, track.artworkURL)
        let kept = try JSONDecoder().decode(Track.self, from: JSONSerialization.data(withJSONObject: XCTUnwrap(body["song"])))
        XCTAssertEqual(kept.title, "Episode")
        XCTAssertNil(kept.playlistItemID)
        XCTAssertNil(kept.historyToken)

        let asked = core.requests("save").count
        offline.save(Track(id: "file", title: "Local", artist: "", durationMs: 1000, source: .file(name: "/music/a.flac")))
        XCTAssertEqual(core.requests("save").count, asked, "a file is here already")
    }

    func testWhatTheCoreSaysIsShown() async {
        let offline = makeOffline()
        var covers: [String: String] = [:]
        offline.onCoversChanged = { covers = $0 }
        await fill(offline)

        XCTAssertEqual(offline.pinned.map(\.id), [song("mine").id])
        XCTAssertEqual(offline.smart.map(\.id), [song("often").id])
        XCTAssertEqual(offline.pinnedBytes, 4_000_000)
        XCTAssertEqual(offline.smartBytes, 2_500_000)
        XCTAssertEqual(offline.state(of: song("mine")), .pinned)
        XCTAssertEqual(offline.state(of: song("often")), .smart)
        XCTAssertEqual(offline.state(of: song("way")), .downloading)
        XCTAssertEqual(offline.state(of: song("lost")), .failed)
        XCTAssertEqual(offline.state(of: song("soon")), .none, "one that waits by itself is no news")
        XCTAssertEqual(offline.state(of: song("other")), .none)
        XCTAssertEqual(offline.progress(of: song("way")), 0.25)
        XCTAssertTrue(offline.details(of: song("mine")).contains("251"))
        XCTAssertFalse(offline.details(of: song("lost")).isEmpty)
        XCTAssertTrue(offline.busy)
        XCTAssertEqual(covers["https://lh3.googleusercontent.com/mine=w120-h120"], "/covers/mine")

        core.tell(status: #"{"revision":REVISION,"listRevision":REVISION,"jobs":[]}"#, list: #"{"listRevision":REVISION,"entries":[],"jobs":[]}"#)
        await eventually("what is gone is gone here too") { offline.pinned.isEmpty && offline.queued.isEmpty }
        XCTAssertEqual(offline.pinnedBytes, 0)
        XCTAssertTrue(covers.isEmpty)
    }

    func testAWholeListIsSavedPausedAndRemoved() async {
        let offline = makeOffline()
        await fill(offline)
        var gone = song("gone")
        gone.isPlayable = false
        let album = ["mine", "often", "way", "lost", "new", "new"].map { song($0) } + [gone]

        let summary = offline.summary(of: album)
        XCTAssertEqual(summary.kept, 1, "one that is here by itself may go again")
        XCTAssertEqual(summary.waiting, 1)
        XCTAssertEqual(summary.failed, 1)

        offline.save(album)
        let saved = (core.requests("save").last?["songs"] as? [[String: Any]])?.compactMap { $0["id"] as? String }
        XCTAssertEqual(saved, ["often", "way", "lost", "new"])
        offline.pause(album)
        XCTAssertEqual(core.requests("pause").last?["ids"] as? [String], ["mine", "often", "way", "lost"])
        offline.cancel()
        XCTAssertNil(core.requests("cancel").last?["ids"], "all of them")
        offline.remove(song("mine"))
        XCTAssertEqual(core.requests("remove").last?["ids"] as? [String], ["mine"])
    }

    func testSongsHeardAgainAreTheCandidates() async throws {
        let now = Date()
        for (id, days) in [("twice", 1.0), ("twice", 40.0), ("once", 1.0)] {
            history.record(song(id), startedAt: now.addingTimeInterval(-days * 86_400), listenedMs: 60_000)
        }
        for _ in 0 ..< 3 { history.record(song("talk", episode: true), startedAt: now, listenedMs: 60_000) }
        for _ in 0 ..< 3 { history.record(Track(id: "file", title: "Local", artist: "", durationMs: 90_000, source: .file(name: "/a.mp3")), startedAt: now, listenedMs: 60_000) }
        liked = [song("loved"), song("twice")]

        let offline = makeOffline()
        offline.setReady(true)
        await eventually("the songs are told") { !self.core.requests("heard").isEmpty }
        var songs = try XCTUnwrap(core.requests("heard").last?["songs"] as? [[String: Any]])
        XCTAssertEqual(songs.compactMap { $0["id"] as? String }, ["twice"], "one tried once is none")
        XCTAssertEqual(songs[0]["plays"] as? Int, 2)
        XCTAssertEqual(songs[0]["recentPlays"] as? Int, 1)

        settings.offlineSmartLiked = true
        let told = core.requests("heard").count
        offline.settingsChanged()
        await eventually("the liked ones too") { self.core.requests("heard").count > told }
        songs = try XCTUnwrap(core.requests("heard").last?["songs"] as? [[String: Any]])
        XCTAssertEqual(Set(songs.compactMap { $0["id"] as? String }), ["twice", "loved"])
        XCTAssertEqual(songs.first { $0["id"] as? String == "loved" }?["liked"] as? Bool, true)
    }

    // MARK: Lyrics

    private static let timed = #"{"timed":true,"source":"YouTube Music","lines":[{"text":"君の声","startMs":1000,"endMs":2000},{"text":"聞こえる","startMs":3000,"endMs":4000}]}"#

    private func lyricsReply(_ reply: String) throws -> String {
        let object: [String: Any] = ["reply": reply, "external": false, "durationMs": 180_000, "timed": true]
        return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    private func makeLyrics(_ provider: CountingLyrics, _ offline: Offline) -> SongLyrics {
        let store = LyricsStore(directory: directory.appendingPathComponent("lyrics"))
        return SongLyrics(settings: settings, store: store, providerClient: provider, offline: offline)
    }

    func testKeptLyricsNeedNoNetwork() async throws {
        let offline = makeOffline()
        core.setLyrics(try lyricsReply(Self.timed), for: "mine")
        let provider = CountingLyrics(nil)
        let lyrics = makeLyrics(provider, offline)
        lyrics.trackChanged(to: song("mine"), durationMs: 180_000)
        lyrics.playbackUpdated(positionMs: 0, durationMs: 180_000, playing: true, loading: false, upcoming: [])
        await lyrics.waitForLoad()
        await eventually("the kept ones are shown") { lyrics.has }
        XCTAssertEqual(provider.asked, 0)
    }

    func testLyricsFoundLaterAreKeptWithTheSong() async throws {
        let offline = makeOffline()
        let lyrics = makeLyrics(CountingLyrics(Self.timed), offline)
        lyrics.trackChanged(to: song("mine"), durationMs: 180_000)
        lyrics.playbackUpdated(positionMs: 0, durationMs: 180_000, playing: true, loading: false, upcoming: [])
        await lyrics.waitForLoad()
        await eventually("they are handed on") { !self.core.requests("keepLyrics").isEmpty }
        let kept = try XCTUnwrap(core.requests("keepLyrics").last)
        XCTAssertEqual(kept["id"] as? String, "mine")
        XCTAssertEqual((kept["lyrics"] as? [String: Any])?["reply"] as? String, Self.timed)
    }

    // MARK: Covers

    func testTheSameCoverInAnotherSizeIsKnown() {
        XCTAssertEqual(pictureOfCover("https://lh3.googleusercontent.com/abc=w120-h120"),
                       pictureOfCover("https://lh3.googleusercontent.com/abc=w544-h544-l90-rj"))
        XCTAssertEqual(pictureOfCover("https://i.ytimg.com/vi/a/hq720.jpg?a=b"), "https://i.ytimg.com/vi/a/hq720.jpg?a=b")
    }

    // MARK: The core itself

    func testTheCoreOpensAStoreAndAnswers() async throws {
        let bridge = try XCTUnwrap(CoreBridge())
        let offline = Offline(service: bridge, settings: settings, history: history, pause: {})
        offline.open(directory.appendingPathComponent("real"))
        XCTAssertTrue(offline.available)
        // no network is allowed: it waits, and is asked for by hand
        offline.save(song("dQw4w9WgXcQ"))
        await eventually("it waits its turn") { offline.queued.count == 1 }
        XCTAssertEqual(offline.state(of: song("dQw4w9WgXcQ")), .waiting)
        XCTAssertFalse(offline.waitingFor.isEmpty)
        offline.cancel()
        await eventually("and is given up") { offline.queued.isEmpty }
        XCTAssertEqual(CoreBridge()?.openOffline(directory.appendingPathComponent("real").path), "busy", "one process has it")
    }
}
