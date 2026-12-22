// SPDX-License-Identifier: GPL-3.0-or-later
// The Rust core and the reading of its replies.
import Foundation
import XCTest
import CSwiftifyCore
@testable import MaterialAudioCore

final class ReplyTests: XCTestCase {
    private func object(_ json: String) throws -> CoreReply.Object { try CoreReply.object(json) }

    func testSongsCardsAndShelves() throws {
        let song = """
        {"id":"abcdefgh123","name":"Song","artists":"A, B","durationMs":61000,"albumName":"Al","albumID":"MPREx",
         "artistItems":[{"id":"UCa","name":"A"}],"artworkURL":"https://i.ytimg.com/x","isPlayable":true}
        """
        let home = CoreReply.home(try object("""
        {"shelves":[{"title":"Mixed","subtitle":"","items":[
          {"kind":"song","song":\(song)},{"kind":"song","song":\(song)},
          {"kind":"album","id":"MPREy","name":"Record","artists":"A"},
          {"kind":"song","song":{"id":"zzzzzzzzzzz","name":"No","isPlayable":false}}]},
          {"title":"Empty","items":[]}],"continuation":"c"}
        """), offset: "")
        XCTAssertEqual(home.shelves.count, 1)
        XCTAssertEqual(home.shelves[0].items.count, 2)
        XCTAssertEqual(home.shelves[0].tracks[0].artistID, "UCa")
        XCTAssertEqual(home.shelves[0].tracks[0].videoID, "abcdefgh123")
        XCTAssertEqual(home.shelves[0].cards[0].title, "Record")
        XCTAssertEqual(home.continuation, "c")
    }

    func testAlbumArtistAndPlaylistPages() throws {
        let album = CoreReply.page(try object("""
        {"title":"T","artists":[{"name":"A"}],"year":"2024","items":[],"saved":true,"continuation":null}
        """), route: .album("x"))
        XCTAssertEqual(album.detail, "A · 2024")
        XCTAssertEqual(album.saved, true)
        XCTAssertNil(album.continuation)
        let artist = CoreReply.page(try object("""
        {"title":"N","subscribed":false,"items":[{"id":"a","name":"one"}],
         "videos":[{"id":"a","name":"one"},{"id":"b","name":"two"}],"albums":[{"id":"MPREz","name":"R"}]}
        """), route: .artist("x"))
        XCTAssertEqual(artist.tracks.map(\.id), ["a", "b"])
        XCTAssertEqual(artist.releases.map(\.kind), [.album])
        let list = CoreReply.page(try object("""
        {"title":"P","owned":true,"items":[{"id":"a","name":"one","playlistItemId":"SET1"}]}
        """), route: .playlist("PL1"))
        XCTAssertTrue(list.owned)
        XCTAssertEqual(list.itemIDs, ["a": "SET1"])
    }

    func testServiceAndExternalLyrics() {
        let timed = CoreReply.lyrics("""
        {"timed":true,"source":"S","lines":[{"text":"one","startMs":1500},{"text":"two","startMs":62000}]}
        """)!
        XCTAssertEqual(timed.text, "[00:01.500]one\n[01:02.000]two")
        XCTAssertEqual(Lyrics.parse(timed.text)?.timing, .line)
        XCTAssertNil(CoreReply.lyrics(#"{"timed":false,"lines":[]}"#))
        let synced = #"{"syncedLyrics":"[00:01.00]a","plainLyrics":"a","provider":"P"}"#
        XCTAssertEqual(CoreReply.externalLyrics(synced, durationMs: 60_000)?.text, "[00:01.00]a")
        let other = #"{"syncedLyrics":"[00:01.00]a","plainLyrics":"a","originalVersion":true}"#
        XCTAssertEqual(CoreReply.externalLyrics(other, durationMs: 60_000)?.text, "a")
        let long = #"{"syncedLyrics":"[09:00.00]a","plainLyrics":null}"#
        XCTAssertNil(CoreReply.externalLyrics(long, durationMs: 60_000))
    }

    func testTTMLWordsAndSkippedTranslations() {
        let text = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body><div>
          <p begin="00:01.000" end="00:03.000"><span begin="00:01.000" end="00:02.000">Hello</span> <span
             begin="2.0s" end="3.0s">there</span><span ttm:role="x-translation">こんにちは</span></p>
          <p begin="0:00:04.5" end="0:00:05.0">plain</p>
        </div></body></tt>
        """
        let lyrics = Lyrics.parse(text)!
        XCTAssertEqual(lyrics.timing, .word)
        XCTAssertEqual(lyrics.lines.map(\.text), ["Hello there", "plain"])
        XCTAssertEqual(lyrics.lines[0].words.map(\.at), [0, 6])
        XCTAssertEqual(lyrics.lines[0].words.map(\.startMs), [1000, 2000])
        XCTAssertEqual(lyrics.lines[1].startMs, 4500)
        XCTAssertNil(Lyrics.parse("<!DOCTYPE tt><tt></tt>"))
        XCTAssertNil(Lyrics.parse("<tt><body>"))
    }

    func testSessionComesOnlyFromASignedInYouTube() {
        func cookie(_ name: String, _ domain: String = ".youtube.com") -> BrowserCookie {
            BrowserCookie(name: name, value: "v", domain: domain)
        }
        let agent = "Mozilla/5.0 (Macintosh)"
        XCTAssertNil(YouTubeSession(browser: [cookie("SAPISID")], userAgent: agent))
        XCTAssertNil(YouTubeSession(browser: [cookie("SAPISID", ".google.com"), cookie("LOGIN_INFO")],
                                    userAgent: agent))
        let session = YouTubeSession(browser: [cookie("SAPISID"), cookie("LOGIN_INFO"), cookie("OTHER"),
                                               cookie("SID", "evilyoutube.com")], userAgent: agent)!
        XCTAssertEqual(Set(session.cookies.keys), ["SAPISID", "LOGIN_INFO"])
    }

    func testCoverAddressesAreResizedAndOnlySecureOnesFollowed() {
        XCTAssertEqual(artworkAddress("https://lh3.googleusercontent.com/abc=w60-h60-l90-rj")?.absoluteString,
                       "https://lh3.googleusercontent.com/abc=w544-h544-l90-rj")
        XCTAssertEqual(artworkAddress("//i.ytimg.com/vi/x/hq.jpg")?.scheme, "https")
        XCTAssertNil(artworkAddress("http://example.com/a.jpg"))
        XCTAssertNil(artworkAddress("file:///etc/passwd"))
    }

    func testRequestsForAccountChanges() {
        let move = YouTubeCatalog.request(for: .removeFromPlaylist(id: "PL1", videoID: "v", itemID: "s"))
        XCTAssertEqual(move["operation"] as? String, "playlistRemove")
        XCTAssertEqual(move["occurrence"] as? String, "s")
        XCTAssertEqual(YouTubeCatalog.request(for: .like(videoID: "v", false))["operation"] as? String, "unlike")
    }
}

@MainActor
final class AccountTests: XCTestCase {
    private let session = YouTubeSession(cookies: ["SAPISID": "x"], userAgent: "Test/1234567")

    func testSignInIsKeptRestoredAndRemoved() async throws {
        let rig = Rig()
        await rig.model.account.signIn(session)
        XCTAssertTrue(rig.model.account.isSignedIn)
        XCTAssertNotNil(try rig.secrets.read())
        let again = AccountModel(host: rig.session, catalog: rig.catalog, store: rig.secrets)
        await again.restore()
        XCTAssertEqual(again.info?.name, "Example Listener")
        await again.signOut()
        XCTAssertEqual(again.state, .signedOut)
        XCTAssertNil(try rig.secrets.read())
        XCTAssertEqual(rig.session.sessions.last, "")
    }

    func testThePCsSignInIsTakenAndKept() async throws {
        let rig = Rig()
        try await rig.model.signInFromPC()
        XCTAssertTrue(rig.model.account.isSignedIn)
        XCTAssertNotNil(try rig.secrets.read())
        let unpaired = Rig(paired: false)
        do {
            try await unpaired.model.signInFromPC()
            XCTFail("signed in")
        } catch {
            XCTAssertEqual(error as? AlignError, .notPaired)
        }
    }

    func testARefusedSignInIsNotKeptAndAnOfflineOneIs() async throws {
        let rig = Rig()
        rig.session.failure = .sessionExpired
        await rig.model.account.signIn(session)
        XCTAssertEqual(rig.model.account.state, .expired)
        XCTAssertNil(try rig.secrets.read())
        rig.session.failure = nil
        await rig.model.account.signIn(session)
        rig.session.failure = .unreachable
        await rig.model.account.restore()
        XCTAssertEqual(rig.model.account.state, .unreachable)
        XCTAssertNotNil(try rig.secrets.read())
    }
}

/// The real core, linked: what the app calls, without the network.
final class CoreBridgeTests: XCTestCase {
    func testCompletionsArriveAndErrorsAreNamed() async throws {
        let bridge = try XCTUnwrap(CoreBridge())
        do {
            _ = try await bridge.request(["operation": "nonsense"])
            XCTFail("accepted")
        } catch let error as CoreError {
            XCTAssertEqual(error.message, "Invalid YouTube Music request.")
        }
        do {
            try await bridge.setSession("{}")
            XCTFail("accepted")
        } catch is CoreError {}
        // signing out needs no network
        try await bridge.setSession("")
    }

    func testAFileIsHeardAsSpeechModelsTakeIt() async throws {
        let bridge = try XCTUnwrap(CoreBridge())
        let url = temporaryDirectory().appendingPathComponent("tone.wav")
        try wave(seconds: 1, rate: 44_100).write(to: url)
        let pcm = try await bridge.hear(url.path)
        XCTAssertEqual(pcm.count, 32_000, accuracy: 640)
        let tags = CoreBridge.take(swiftify_core_analysis(bridge.handle))
        XCTAssertNotNil(tags)
    }

    @MainActor
    func testAFileIsBroughtInAndWhatIsNotAudioIsRefused() async throws {
        let directory = temporaryDirectory()
        let song = directory.appendingPathComponent("tone.wav")
        try wave(seconds: 2, rate: 8000).write(to: song)
        let text = directory.appendingPathComponent("no.mp3")
        try Data("not audio".utf8).write(to: text)
        let library = LibraryStore(directory: directory.appendingPathComponent("app"))
        XCTAssertThrowsError(try library.bringIn(text))
        let track = try library.bringIn(song)
        XCTAssertEqual(track.title, "tone")
        XCTAssertEqual(track.durationMs, 2000, accuracy: 50)
        XCTAssertNil(LocalFiles.lyrics(of: try XCTUnwrap(library.url(of: track))))
        XCTAssertEqual(library.imports, [track])
    }

    /// YouTube Music itself, signed out: only when asked for.
    func testLiveCatalogueAndLyrics() async throws {
        guard ProcessInfo.processInfo.environment["SWIFTIFY_LIVE_YOUTUBE"] == "1" else {
            throw XCTSkip("set SWIFTIFY_LIVE_YOUTUBE=1 to use the network")
        }
        let catalog = YouTubeCatalog(bridge: try XCTUnwrap(CoreBridge()))
        let home = try await catalog.home(continuation: nil)
        XCTAssertFalse(home.shelves.isEmpty)
        let found = try await catalog.search("千本桜")
        XCTAssertFalse(found.tracks.isEmpty)
        let track = found.tracks[0]
        let radio = try await catalog.radio(after: track, excluding: [])
        XCTAssertFalse(radio.isEmpty)
        if let album = found.albums.first {
            let page = try await catalog.page(.album(album.id), continuation: nil)
            XCTAssertFalse(page.tracks.isEmpty)
        }
        if let artist = found.artists.first {
            let page = try await catalog.page(.artist(artist.id), continuation: nil)
            XCTAssertFalse(page.tracks.isEmpty && page.releases.isEmpty)
        }
        if let list = found.playlists.first {
            let page = try await catalog.page(.playlist(list.id), continuation: nil)
            XCTAssertFalse(page.tracks.isEmpty)
        }
        let base = await catalog.lyrics(for: track)
        let better = await catalog.betterLyrics(for: track, than: base)
        XCTAssertTrue(base != nil || better != nil)
        print("live: \(home.shelves.count) shelves, \(found.tracks.count) songs, lyrics "
              + "\(base?.source ?? "-") / \(better?.source ?? "-")")
    }
}

private func wave(seconds: Int, rate: Int) -> Data {
    var data = Data("RIFF".utf8)
    func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    let size = seconds * rate * 2
    add(UInt32(36 + size))
    data.append(Data("WAVEfmt ".utf8))
    add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(rate)); add(UInt32(rate * 2))
    add(UInt16(2)); add(UInt16(16))
    data.append(Data("data".utf8))
    add(UInt32(size))
    for i in 0 ..< seconds * rate { add(Int16(3000 * sin(Double(i) * 0.05))) }
    return data
}
