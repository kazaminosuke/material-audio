// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

private final class StubPairingSource: PairingSource, @unchecked Sendable {
    private let lock = NSLock()
    private var _endpoint: AlignEndpoint?
    private var _readFailure: Error?
    private var _forgetFailure: Error?
    private var _forgetCount = 0

    var storedEndpoint: AlignEndpoint? {
        get { lock.withLock { _endpoint } }
        set { lock.withLock { _endpoint = newValue } }
    }
    var readFailure: Error? {
        get { lock.withLock { _readFailure } }
        set { lock.withLock { _readFailure = newValue } }
    }
    var forgetFailure: Error? {
        get { lock.withLock { _forgetFailure } }
        set { lock.withLock { _forgetFailure = newValue } }
    }
    var forgetCount: Int { lock.withLock { _forgetCount } }

    func endpoint() async throws -> AlignEndpoint? {
        if let error = readFailure { throw error }
        return storedEndpoint
    }

    func forget() async throws {
        if let error = forgetFailure { throw error }
        lock.withLock {
            _forgetCount += 1
            _endpoint = nil
        }
    }
}

private final class StubRemoteAligner: RemoteLyricsAligner, @unchecked Sendable {
    private let lock = NSLock()
    private var _sessionHandler: @Sendable (AlignEndpoint) async throws -> YouTubeSession = { _ in
        YouTubeSession(cookies: ["SAPISID": "from-pc", "LOGIN_INFO": "li"], userAgent: "Firefox/134.0 (PC)")
    }
    private var _sessionCalls = 0

    var sessionHandler: @Sendable (AlignEndpoint) async throws -> YouTubeSession {
        get { lock.withLock { _sessionHandler } }
        set { lock.withLock { _sessionHandler = newValue } }
    }
    private var _asksFirst = false
    var asksFirst: Bool {
        get { lock.withLock { _asksFirst } }
        set { lock.withLock { _asksFirst = newValue } }
    }
    var sessionCalls: Int { lock.withLock { _sessionCalls } }

    func align(_ request: AlignRequest, endpoint: AlignEndpoint, waiting: @escaping @Sendable () -> Void,
               progress: @escaping @Sendable (Double) -> Void) async throws -> AlignResult {
        throw AlignError.refused("unused")
    }

    func session(endpoint: AlignEndpoint, waiting: @escaping @Sendable () -> Void) async throws -> YouTubeSession {
        lock.withLock { _sessionCalls += 1 }
        if asksFirst { waiting() }
        return try await sessionHandler(endpoint)
    }
}

private final class LocalSessionHost: SessionHost, @unchecked Sendable {
    private let lock = NSLock()
    private var _failure: Error?
    var failure: Error? {
        get { lock.withLock { _failure } }
        set { lock.withLock { _failure = newValue } }
    }
    func setSession(_ json: String) async throws {
        if let failure, !json.isEmpty { throw failure }
    }
}

private final class LocalSecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    func read() throws -> Data? { lock.withLock { data } }
    func write(_ data: Data) throws { lock.withLock { self.data = data } }
    func delete() throws { lock.withLock { data = nil } }
}

/// A PC that never answers. Closing ends the read as a lost connection does.
private final class SilentStream: ByteStream, @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false
    private var waiting: CheckedContinuation<Data, Error>?
    var reading: Bool { lock.withLock { waiting != nil } }

    func read(exactly count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let ended = lock.withLock {
                if !closed { waiting = continuation }
                return closed
            }
            if ended { continuation.resume(throwing: AlignError.invalidReply) }
        }
    }
    func write(_ data: Data) async throws {}
    func close() {
        let pending = lock.withLock {
            closed = true
            defer { waiting = nil }
            return waiting
        }
        pending?.resume(throwing: AlignError.invalidReply)
    }
}

@MainActor
final class PCLinkTests: XCTestCase {
    private let sampleEndpoint = AlignEndpoint(host: "192.168.1.42", port: 24864, secret: Data((0 ..< 16).map { UInt8($0) }))

    private func makeFixture() -> (pc: PCLink, account: Account, host: LocalSessionHost,
                                   secrets: LocalSecretStore, pairing: StubPairingSource, aligner: StubRemoteAligner) {
        let host = LocalSessionHost()
        let secrets = LocalSecretStore()
        let account = Account(host: host, store: secrets) {
            AccountInfo(name: "PC Listener", handle: "@pclistener")
        }
        let pairing = StubPairingSource()
        let aligner = StubRemoteAligner()
        let pc = PCLink(account: account, aligner: aligner, pairing: pairing)
        return (pc, account, host, secrets, pairing, aligner)
    }

    func testRefreshAndEndpointExposePairedHostAndPreserveOnTransientReadFailure() async {
        let f = makeFixture()
        XCTAssertFalse(f.pc.paired)
        XCTAssertEqual(f.pc.name, "")
        let initialEndpoint = await f.pc.endpoint()
        XCTAssertNil(initialEndpoint)

        f.pairing.storedEndpoint = sampleEndpoint
        await f.pc.refresh()
        XCTAssertTrue(f.pc.paired)
        XCTAssertEqual(f.pc.name, "192.168.1.42")
        let exposed = await f.pc.endpoint()
        XCTAssertEqual(exposed, sampleEndpoint)

        // A transient Keychain error does not wipe the known PC name.
        f.pairing.readFailure = CocoaError(.fileReadNoPermission)
        await f.pc.refresh()
        XCTAssertTrue(f.pc.paired)
        XCTAssertEqual(f.pc.name, "192.168.1.42")

        // Removing the pairing clears name once readable again.
        f.pairing.readFailure = nil
        f.pairing.storedEndpoint = nil
        await f.pc.refresh()
        XCTAssertFalse(f.pc.paired)
        XCTAssertEqual(f.pc.name, "")
    }

    func testReceiveSignInSucceedsAndPreventsConcurrentDuplicates() async throws {
        let f = makeFixture()
        f.pairing.storedEndpoint = sampleEndpoint
        f.aligner.sessionHandler = { endpoint in
            XCTAssertEqual(endpoint, self.sampleEndpoint)
            try await Task.sleep(for: .milliseconds(40))
            return YouTubeSession(cookies: ["SAPISID": "pc-sapi", "LOGIN_INFO": "pc-li"], userAgent: "Firefox/134.0 (PC)")
        }

        let first = Task { await f.pc.receiveSignIn() }
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertTrue(f.pc.receiving)
        let concurrent = await f.pc.receiveSignIn()
        XCTAssertFalse(concurrent)

        let succeeded = await first.value
        XCTAssertTrue(succeeded)
        XCTAssertFalse(f.pc.receiving)
        XCTAssertEqual(f.pc.problem, "")
        XCTAssertEqual(f.pc.name, "192.168.1.42")
        XCTAssertTrue(f.account.isSignedIn)
        XCTAssertEqual(f.account.info?.name, "PC Listener")
        XCTAssertNotNil(try f.secrets.read())
        XCTAssertEqual(f.aligner.sessionCalls, 1)
    }

    func testReceiveSignInExplainsEveryErrorAndClearsOnCancel() async {
        let f = makeFixture()

        // Unpaired
        let unpairedOK = await f.pc.receiveSignIn()
        XCTAssertFalse(unpairedOK)
        XCTAssertFalse(f.pc.problem.isEmpty)
        XCTAssertEqual(f.pc.problem, PCLink.explanation(of: AlignError.notPaired))

        f.pairing.storedEndpoint = sampleEndpoint
        let errors: [AlignError] = [
            .unreachable,
            .authentication,
            .refused("denied"),
            .refused("noSignIn"),
            .refused("notArmed"),
            .refused("other"),
            .invalidReply,
            .timedOut,
            .disconnected,
        ]
        for err in errors {
            f.aligner.sessionHandler = { _ in throw err }
            let ok = await f.pc.receiveSignIn()
            XCTAssertFalse(ok, "\(err)")
            XCTAssertEqual(f.pc.problem, PCLink.explanation(of: err))
            XCTAssertFalse(f.pc.problem.isEmpty)
        }

        // What cannot be reached is named, with the port that was tried
        let reason = PCLink.explanation(of: AlignError.unreachable, port: 31_001)
        XCTAssertTrue(reason.contains("31001/tcp"), reason)
        XCTAssertTrue(PCLink.explanation(of: AlignError.unreachable).contains("24864/tcp"))
        f.pairing.storedEndpoint = AlignEndpoint(host: "192.168.1.42", port: 31_001, secret: sampleEndpoint.secret)
        f.aligner.sessionHandler = { _ in throw AlignError.unreachable }
        _ = await f.pc.receiveSignIn()
        XCTAssertEqual(f.pc.problem, reason)
        f.pairing.storedEndpoint = sampleEndpoint
        XCTAssertNotEqual(PCLink.explanation(of: AlignError.refused("denied")),
                          PCLink.explanation(of: AlignError.refused("other")))

        // Distinct explanations for notArmed vs generic refused
        XCTAssertNotEqual(
            PCLink.explanation(of: AlignError.refused("notArmed")),
            PCLink.explanation(of: AlignError.refused("other"))
        )

        // Keychain failure
        f.pairing.readFailure = CocoaError(.fileReadNoPermission)
        let keychainOK = await f.pc.receiveSignIn()
        XCTAssertFalse(keychainOK)
        XCTAssertEqual(f.pc.problem, PCLink.explanation(of: CocoaError(.fileReadNoPermission)))
        f.pairing.readFailure = nil

        // Cancellation leaves problem empty
        f.aligner.sessionHandler = { _ in throw CancellationError() }
        let cancelledOK = await f.pc.receiveSignIn()
        XCTAssertFalse(cancelledOK)
        XCTAssertEqual(f.pc.problem, "")

        // Account validation failure propagates account.problem
        f.aligner.sessionHandler = { _ in
            YouTubeSession(cookies: ["SAPISID": "pc-sapi", "LOGIN_INFO": "pc-li"], userAgent: "Firefox/134.0 (PC)")
        }
        f.host.failure = CatalogError.sessionExpired
        let expiredOK = await f.pc.receiveSignIn()
        XCTAssertFalse(expiredOK)
        XCTAssertEqual(f.account.state, .expired)
        XCTAssertEqual(f.pc.problem, f.account.problem)
        XCTAssertFalse(f.pc.problem.isEmpty)
    }

    func testTheWaitForThePCsPersonIsShownAndCanBeTakenBack() async throws {
        let f = makeFixture()
        f.pairing.storedEndpoint = sampleEndpoint
        f.aligner.asksFirst = true
        f.aligner.sessionHandler = { _ in
            try await Task.sleep(for: .seconds(30))
            throw AlignError.timedOut
        }
        let asking = Task { await f.pc.receiveSignIn() }
        for _ in 0 ..< 200 where !f.pc.awaitingApproval { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(f.pc.awaitingApproval)
        f.pc.cancelSignIn()
        let taken = await asking.value
        XCTAssertFalse(taken)
        XCTAssertFalse(f.pc.awaitingApproval)
        XCTAssertFalse(f.pc.receiving)
        XCTAssertEqual(f.pc.problem, "")
        XCTAssertFalse(f.account.isSignedIn)
        // the next one starts afresh
        f.aligner.sessionHandler = { _ in
            YouTubeSession(cookies: ["SAPISID": "pc-sapi", "LOGIN_INFO": "pc-li"], userAgent: "Firefox/134.0 (PC)")
        }
        let received = await f.pc.receiveSignIn()
        XCTAssertTrue(received)
        XCTAssertFalse(f.pc.awaitingApproval)
    }

    func testCancellingIsNeitherSuccessNorTrouble() async throws {
        let account = Account(host: LocalSessionHost(), store: LocalSecretStore()) { AccountInfo(name: "Before") }
        await account.signIn(YouTubeSession(cookies: ["SAPISID": "s", "LOGIN_INFO": "l"], userAgent: "Firefox/134.0"))
        XCTAssertTrue(account.isSignedIn)
        let stream = SilentStream()
        let pairing = StubPairingSource()
        pairing.storedEndpoint = sampleEndpoint
        let pc = PCLink(account: account, aligner: PCLyricsAligner { _, _ in stream }, pairing: pairing)
        let asking = Task { await pc.receiveSignIn() }
        for _ in 0 ..< 200 where !stream.reading { try await Task.sleep(for: .milliseconds(5)) }
        pc.cancelSignIn()
        let taken = await asking.value
        XCTAssertFalse(taken)
        XCTAssertEqual(pc.problem, "")
        XCTAssertTrue(account.isSignedIn)
    }

    func testForgetCallsWillForgetClearsPairingAndHandlesErrors() async {
        let f = makeFixture()
        f.pairing.storedEndpoint = sampleEndpoint
        await f.pc.refresh()
        XCTAssertTrue(f.pc.paired)

        var willForgetCalls = 0
        f.pc.willForget = { willForgetCalls += 1 }

        // Keychain delete failure keeps name and reports problem
        f.pairing.forgetFailure = CocoaError(.fileWriteNoPermission)
        await f.pc.forget().value
        XCTAssertEqual(willForgetCalls, 1)
        XCTAssertTrue(f.pc.paired)
        XCTAssertFalse(f.pc.problem.isEmpty)

        f.pc.clearProblem()
        XCTAssertEqual(f.pc.problem, "")

        // Successful forget clears name and pairing
        f.pairing.forgetFailure = nil
        await f.pc.forget().value
        XCTAssertEqual(willForgetCalls, 2)
        XCTAssertFalse(f.pc.paired)
        XCTAssertEqual(f.pc.name, "")
        XCTAssertEqual(f.pc.problem, "")
        XCTAssertEqual(f.pairing.forgetCount, 1)
    }

    func testSpeakerActiveTracking() {
        let f = makeFixture()
        XCTAssertFalse(f.pc.speakerActive)
        f.pc.setSpeakerActive(true)
        XCTAssertTrue(f.pc.speakerActive)
        f.pc.setSpeakerActive(false)
        XCTAssertFalse(f.pc.speakerActive)
    }
}
