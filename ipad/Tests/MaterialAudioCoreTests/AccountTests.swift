// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

private final class StubSessionHost: SessionHost, @unchecked Sendable {
    private let lock = NSLock()
    private var _sessions: [String] = []
    private var _failure: Error?

    var sessions: [String] { lock.withLock { _sessions } }
    var failure: Error? {
        get { lock.withLock { _failure } }
        set { lock.withLock { _failure = newValue } }
    }

    func setSession(_ json: String) async throws {
        if let failure, !json.isEmpty { throw failure }
        lock.withLock { _sessions.append(json) }
    }
}

private final class StubSecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var _failing = false

    var failing: Bool {
        get { lock.withLock { _failing } }
        set { lock.withLock { _failing = newValue } }
    }

    private func check() throws {
        if failing { throw CocoaError(.fileReadNoPermission) }
    }

    func read() throws -> Data? {
        try check()
        return lock.withLock { data }
    }

    func write(_ data: Data) throws {
        try check()
        lock.withLock { self.data = data }
    }

    func delete() throws {
        lock.withLock { data = nil }
    }
}

private final class StubAccountLookup: @unchecked Sendable {
    private let lock = NSLock()
    private var _handler: @Sendable () async throws -> AccountInfo = {
        AccountInfo(name: "Example Listener", handle: "@example", artworkURL: "https://lh3.googleusercontent.com/a=w60")
    }

    var handler: @Sendable () async throws -> AccountInfo {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    func call() async throws -> AccountInfo {
        try await handler()
    }
}

@MainActor
final class AccountTests: XCTestCase {
    private let validSession = YouTubeSession(
        cookies: ["SAPISID": "sapi-token", "LOGIN_INFO": "login-token"],
        userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)"
    )

    func testYouTubeSessionFromBrowserCookies() {
        func cookie(_ name: String, _ value: String = "v", _ domain: String = ".youtube.com") -> BrowserCookie {
            BrowserCookie(name: name, value: value, domain: domain)
        }
        let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)"

        // Missing LOGIN_INFO or missing SAPISID/__Secure-3PAPISID
        XCTAssertNil(YouTubeSession(browser: [cookie("SAPISID")], userAgent: agent))
        XCTAssertNil(YouTubeSession(browser: [cookie("LOGIN_INFO")], userAgent: agent))
        // Untrusted domains ignored
        XCTAssertNil(YouTubeSession(browser: [cookie("SAPISID", "v", ".google.com"), cookie("LOGIN_INFO")], userAgent: agent))
        XCTAssertNil(YouTubeSession(browser: [cookie("SAPISID", "v", "evilyoutube.com"), cookie("LOGIN_INFO")], userAgent: agent))
        // Empty cookie value rejected
        XCTAssertNil(YouTubeSession(browser: [cookie("SAPISID", ""), cookie("LOGIN_INFO", "ok")], userAgent: agent))
        // User-Agent length bounds enforced
        XCTAssertNil(YouTubeSession(browser: [cookie("SAPISID"), cookie("LOGIN_INFO")], userAgent: "short"))
        XCTAssertNil(YouTubeSession(browser: [cookie("SAPISID"), cookie("LOGIN_INFO")], userAgent: String(repeating: "a", count: 251)))

        // Accepts __Secure-3PAPISID in place of SAPISID and handles uppercase domains
        let secure3P = YouTubeSession(
            browser: [cookie("__Secure-3PAPISID", "s3p", ".YOUTUBE.COM"), cookie("LOGIN_INFO", "li", "MUSIC.YOUTUBE.COM")],
            userAgent: agent
        )
        XCTAssertNotNil(secure3P)
        XCTAssertEqual(secure3P?.cookies["__Secure-3PAPISID"], "s3p")
        XCTAssertEqual(secure3P?.cookies["LOGIN_INFO"], "li")

        // Filters unknown cookies & untrusted domains, prefers music.youtube.com over .youtube.com
        let merged = YouTubeSession(
            browser: [
                cookie("SAPISID", "root", ".youtube.com"),
                cookie("SAPISID", "music", "music.youtube.com"),
                cookie("LOGIN_INFO", "li", ".youtube.com"),
                cookie("UNKNOWN_COOKIE", "x", ".youtube.com"),
                cookie("SID", "bad", "evilyoutube.com"),
            ],
            userAgent: agent
        )
        XCTAssertEqual(merged?.cookies, ["SAPISID": "music", "LOGIN_INFO": "li"])
    }

    func testWebViewIsNamedAsTheBrowserYouTubeMusicAccepts() {
        let cookies = [
            BrowserCookie(name: "SAPISID", value: "v", domain: ".youtube.com"),
            BrowserCookie(name: "LOGIN_INFO", value: "v", domain: ".youtube.com"),
        ]
        func kept(_ agent: String) -> String? { YouTubeSession(browser: cookies, userAgent: agent)?.userAgent }

        // What a WKWebView calls itself in desktop mode gets the "not supported" page.
        let bare = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)"
        XCTAssertEqual(kept(bare), bare + " Version/18.5 Safari/605.1.15")
        // A browser's own name stays as it is.
        let safari = bare + " Version/26.0 Safari/605.1.15"
        XCTAssertEqual(kept(safari), safari)
        let mobile = "Mozilla/5.0 (iPad; CPU OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"
        XCTAssertEqual(kept(mobile), mobile)
        let firefox = "Mozilla/5.0 (X11; Linux x86_64; rv:134.0) Gecko/20100101 Firefox/134.0"
        XCTAssertEqual(kept(firefox), firefox)
    }

    func testSignInIsKeptRestoredAndSignedOut() async throws {
        let host = StubSessionHost()
        let secrets = StubSecretStore()
        let lookup = StubAccountLookup()
        let account = Account(host: host, store: secrets) { try await lookup.call() }

        var events: [String] = []
        account.didChange = { events.append("didChange:\(account.isSignedIn)") }
        account.willSignOut = { events.append("willSignOut:\(account.isSignedIn)") }

        await account.signIn(validSession)
        XCTAssertTrue(account.isSignedIn)
        XCTAssertEqual(account.info?.name, "Example Listener")
        XCTAssertEqual(account.info?.handle, "@example")
        XCTAssertEqual(account.problem, "")
        XCTAssertNotNil(try secrets.read())
        XCTAssertEqual(events, ["didChange:true"])

        // Restore in a fresh Account instance
        let restored = Account(host: host, store: secrets) { try await lookup.call() }
        await restored.restore()
        XCTAssertTrue(restored.isSignedIn)
        XCTAssertEqual(restored.info?.name, "Example Listener")

        await account.signOut()
        XCTAssertEqual(account.state, .signedOut)
        XCTAssertFalse(account.isSignedIn)
        XCTAssertNil(account.info)
        XCTAssertEqual(account.problem, "")
        XCTAssertNil(try secrets.read())
        XCTAssertEqual(host.sessions.last, "")
        XCTAssertEqual(events, ["didChange:true", "willSignOut:true", "didChange:false"])
    }

    func testExpiredAndRefusedSessionsAreNotSavedAndClearCore() async throws {
        let host = StubSessionHost()
        let secrets = StubSecretStore()
        let lookup = StubAccountLookup()
        let account = Account(host: host, store: secrets) { try await lookup.call() }

        // Expired session during setSession (via CoreError mapping)
        host.failure = CoreError("YouTube Music did not confirm the supplied signed-in session.")
        await account.signIn(validSession)
        XCTAssertEqual(account.state, .expired)
        XCTAssertFalse(account.problem.isEmpty)
        XCTAssertNil(try secrets.read())

        // Core took session, lookup refused -> core cleared, state .failed
        host.failure = nil
        lookup.handler = { throw CatalogError.refused }
        await account.signIn(validSession)
        XCTAssertEqual(account.state, .failed)
        XCTAssertFalse(account.problem.isEmpty)
        XCTAssertEqual(host.sessions.last, "")
        XCTAssertNil(try secrets.read())

        // Keychain write failure -> core cleared, state .failed
        lookup.handler = { AccountInfo(name: "Listener") }
        secrets.failing = true
        await account.signIn(validSession)
        XCTAssertEqual(account.state, .failed)
        XCTAssertEqual(host.sessions.last, "")

        // Saved session later expires -> core cleared, state .expired, Keychain kept until explicit signOut
        secrets.failing = false
        await account.signIn(validSession)
        XCTAssertTrue(account.isSignedIn)
        lookup.handler = { throw CatalogError.sessionExpired }
        await account.restore()
        XCTAssertEqual(account.state, .expired)
        XCTAssertEqual(host.sessions.last, "")
        XCTAssertNotNil(try secrets.read())
    }

    func testAFailedSwitchTellsThatTheAccountIsGone() async throws {
        let lookup = StubAccountLookup()
        let account = Account(host: StubSessionHost(), store: StubSecretStore()) { try await lookup.call() }
        var told: [Bool] = []
        account.didChange = { [weak account] in told.append(account?.isSignedIn ?? false) }
        await account.signIn(validSession)
        lookup.handler = { throw CatalogError.sessionExpired }
        await account.signIn(validSession)
        XCTAssertEqual(account.state, .expired)
        XCTAssertEqual(told, [true, false])
        await account.signIn(validSession)
        XCTAssertEqual(told, [true, false])
    }

    func testOfflineSignInKeepsUnsavedSessionAndRetriesSuccessfully() async throws {
        let host = StubSessionHost()
        let secrets = StubSecretStore()
        let lookup = StubAccountLookup()
        let account = Account(host: host, store: secrets) { try await lookup.call() }

        host.failure = CatalogError.unreachable
        await account.signIn(validSession)
        XCTAssertEqual(account.state, .unreachable)
        XCTAssertFalse(account.problem.isEmpty)
        XCTAssertNil(try secrets.read())

        host.failure = nil
        await account.retry()
        XCTAssertTrue(account.isSignedIn)
        XCTAssertEqual(account.problem, "")
        XCTAssertNotNil(try secrets.read())
    }

    func testLockedKeychainRestoreIsUnreachableAndRecoversOnRetry() async throws {
        let host = StubSessionHost()
        let secrets = StubSecretStore()
        let lookup = StubAccountLookup()

        let initial = Account(host: host, store: secrets) { try await lookup.call() }
        await initial.signIn(validSession)
        XCTAssertTrue(initial.isSignedIn)

        let relaunched = Account(host: host, store: secrets) { try await lookup.call() }
        secrets.failing = true
        await relaunched.restore()
        XCTAssertEqual(relaunched.state, .unreachable)

        secrets.failing = false
        await relaunched.retry()
        XCTAssertTrue(relaunched.isSignedIn)
        XCTAssertEqual(relaunched.info?.name, "Example Listener")
    }

    func testEmptyOrCorruptedKeychainRestoresAsSignedOut() async throws {
        let host = StubSessionHost()
        let secrets = StubSecretStore()
        let lookup = StubAccountLookup()
        let account = Account(host: host, store: secrets) { try await lookup.call() }

        await account.restore()
        XCTAssertEqual(account.state, .signedOut)

        try secrets.write(Data("not-json".utf8))
        await account.restore()
        XCTAssertEqual(account.state, .signedOut)
    }

    func testSignOutCancelsInFlightSignInAndNewerSignInWins() async throws {
        let host = StubSessionHost()
        let secrets = StubSecretStore()
        let lookup = StubAccountLookup()
        let account = Account(host: host, store: secrets) { try await lookup.call() }

        lookup.handler = {
            try await Task.sleep(for: .milliseconds(60))
            return AccountInfo(name: "Late Listener")
        }
        let inFlight = Task { await account.signIn(validSession) }
        try await Task.sleep(for: .milliseconds(10))
        await account.signOut()
        await inFlight.value
        XCTAssertEqual(account.state, .signedOut)
        XCTAssertNil(try secrets.read())

        // Newer sign-in supersedes an older slower one
        let first = Task { await account.signIn(validSession) }
        try await Task.sleep(for: .milliseconds(10))
        lookup.handler = { AccountInfo(name: "Fresh Listener") }
        await account.signIn(validSession)
        await first.value
        XCTAssertEqual(account.info?.name, "Fresh Listener")
    }
}
