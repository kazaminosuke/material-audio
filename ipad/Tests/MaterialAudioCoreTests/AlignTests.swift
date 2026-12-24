// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif
@testable import MaterialAudioCore

/// Blocking sockets are enough for loopback tests; the app uses NWConnection.
final class SocketStream: ByteStream, @unchecked Sendable {
    private let fd: Int32
    init(host: String, port: UInt16) throws {
        #if canImport(Glibc)
        fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr(host)
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if status != 0 { throw AlignError.unreachable }
        var limit = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    }
    deinit { _ = Foundation.close(fd) }

    func read(exactly count: Int) async throws -> Data {
        try await Task.detached { [fd] in
            var data = Data(count: count)
            var filled = 0
            while filled < count {
                let n = data.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + filled, count - filled, 0) }
                if n <= 0 { throw AlignError.disconnected }
                filled += n
            }
            return data
        }.value
    }

    func write(_ data: Data) async throws {
        var sent = 0
        while sent < data.count {
            let n = data.withUnsafeBytes { send(fd, $0.baseAddress! + sent, data.count - sent, 0) }
            if n <= 0 { throw AlignError.disconnected }
            sent += n
        }
    }

    func close() { shutdown(fd, Int32(2)) }
}

final class AlignTests: XCTestCase {
    private let secret = Data((0 ..< 16).map { UInt8($0) })

    private func hex(_ data: Data) -> String {
        data.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }

    /// The same vectors as spotify-core's `known_answer_vectors`.
    func testKeysAndRecordsAgreeWithThePC() throws {
        let hello = Data("SA01".utf8) + Data(repeating: 1, count: 16)
        let nonce = Data(repeating: 2, count: 16)
        let proof = HMAC<SHA256>.authenticationCode(for: Data("ai-client".utf8) + hello + nonce,
                                                    using: SymmetricKey(data: secret))
        XCTAssertEqual(hex(Data(proof)), "c1f1614bc2ac378f22261cfc4dcb48a3da7d9eb31aaf13baa5abf5d740024b8e")
        var cipher = RecordCipher(secret: secret, label: "ai-c2s", hello: hello, nonce: nonce)
        let record = try cipher.seal(Data("J{\"type\":\"ping\"}".utf8))
        XCTAssertEqual(hex(record.dropFirst(4)), "a64c27362318670313605b071b36bdac5849176368462c437d4e1db42ebcd5db")
    }

    func testRequestsMatchWhatThePCAccepts() {
        let track = FakeCatalog().albums[0].tracks[1]
        let lines = Lyrics.parse("[00:01.00]a\n[00:02.00]\n[00:03.00]b", durationMs: track.durationMs)!
        let request = AlignRequest.make(track: track, lyrics: lines, pcm: Data(count: 4))!
        XCTAssertEqual(request.lines, ["a", "b"])
        XCTAssertEqual(request.known, [1000, 3000])
        XCTAssertNil(AlignRequest.make(track: track, lyrics: Lyrics.parse("a")!, pcm: Data(count: 3)))
        XCTAssertNil(AlignRequest.make(track: track, lyrics: lines, pcm: Data(count: 901 * 32_000)))
        let worded = Lyrics.parse("[00:01.00]<00:01.00>a <00:02.00>b")!
        XCTAssertNil(AlignRequest.make(track: track, lyrics: worded, pcm: Data()))
        XCTAssertNil(AlignRequest.make(track: track, lyrics: Lyrics.parse("a")!, pcm: Data())!.known)
    }

    func testRepliesThatDoNotFitTheRequestAreRefused() throws {
        let request = AlignRequest(title: "", artist: "", durationMs: 10_000, lines: ["ab", "cd"], known: nil,
                                   pcm: Data())
        let good = [LyricLine(startMs: 1, endMs: 2, text: "cd"), LyricLine(startMs: 3, endMs: 4, text: "ab"),
                    LyricLine(startMs: 4, endMs: 9, text: "", rest: true)]
        XCTAssertEqual(try AlignSession.validated(good, for: request).timing, .line)
        let bad: [[LyricLine]] = [
            [good[0]],
            [good[1], good[0]],
            [good[0], LyricLine(startMs: 3, endMs: 2, text: "ab")],
            [good[0], LyricLine(startMs: 3, endMs: 13_000, text: "ab")],
            [good[0], LyricLine(startMs: 3, endMs: 4, text: "ab",
                                words: [LyricWord(startMs: 3, endMs: 4, at: 1, length: 2)])],
            [good[0], LyricLine(startMs: 3, endMs: 4, text: "zz")],
        ]
        for lines in bad {
            XCTAssertThrowsError(try AlignSession.validated(lines, for: request))
        }
    }

    /// Against the real PC transport; see tools/ipad-loopback.sh.
    func testLoopbackWithThePCTransport() async throws {
        guard let address = ProcessInfo.processInfo.environment["SA01_ADDRESS"] else {
            throw XCTSkip("run through tools/ipad-loopback.sh")
        }
        let parts = address.split(separator: ":")
        let endpoint = AlignEndpoint(host: String(parts[0]), port: UInt16(parts[1])!, secret: secret)
        let aligner = PCLyricsAligner(timeout: .seconds(30)) { try SocketStream(host: $0, port: $1) }
        func request(_ first: String, pcm: Data = Data(repeating: 7, count: 100_000)) -> AlignRequest {
            AlignRequest(title: "t", artist: "a", durationMs: 60_000, lines: [first, "二行目"], known: nil, pcm: pcm)
        }

        let asked = Counter()
        let session = try await aligner.session(endpoint: endpoint) { asked.add() }
        XCTAssertEqual(asked.value, 1)
        XCTAssertEqual(session.cookies["SAPISID"], "loopback")
        XCTAssertEqual(session.userAgent, "Loopback/1.0 (test)")

        // its person is asked every time, and may say no
        await assertFails(.refused("denied")) { _ = try await aligner.session(endpoint: endpoint) }
        // or not answer, until this is taken back
        let waiting = Counter()
        let unanswered = Task { try await aligner.session(endpoint: endpoint) { waiting.add() } }
        for _ in 0 ..< 200 where waiting.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(waiting.value, 1)
        unanswered.cancel()
        do {
            _ = try await unanswered.value
            XCTFail("cancelled request finished")
        } catch {}
        try await Task.sleep(for: .milliseconds(200))
        let stranger = AlignEndpoint(host: endpoint.host, port: endpoint.port, secret: Data(count: 16))
        await assertFails(.authentication) { _ = try await aligner.session(endpoint: stranger) }
        // too long for one record: refused here, before anything is sent
        await assertFails(.refused("unsupported")) {
            _ = try await aligner.align(request(String(repeating: "あ", count: 40_000)), endpoint: endpoint) { _ in }
        }
        // the PC hangs up in the middle, and is there again for the next
        await assertFails(.disconnected) {
            _ = try await aligner.align(request("drop"), endpoint: endpoint) { _ in }
        }
        let impatient = PCLyricsAligner(timeout: .milliseconds(300)) { try SocketStream(host: $0, port: $1) }
        await assertFails(.timedOut) {
            _ = try await impatient.align(request("hang"), endpoint: endpoint) { _ in }
        }

        let progress = Counter()
        let result = try await aligner.align(request("一行目"), endpoint: endpoint, waiting: { asked.add() },
                                             progress: { _ in progress.add() })
        XCTAssertEqual(asked.value, 2)
        XCTAssertEqual(result.model, "loopback")
        XCTAssertEqual(result.lyrics.timing, .line)
        // the last audio byte arrived
        XCTAssertEqual(result.lyrics.lines.map(\.startMs), [101, 201])
        XCTAssertEqual(progress.value, 1)

        await assertFails(.refused("weak")) {
            _ = try await aligner.align(request("refuse"), endpoint: endpoint) { _ in }
        }
        var wrong = endpoint
        wrong.secret = Data(count: 16)
        await assertFails(.authentication) {
            _ = try await aligner.align(request("x"), endpoint: wrong) { _ in }
        }

        let hanging = Task { try await aligner.align(request("hang"), endpoint: endpoint) { _ in } }
        try await Task.sleep(for: .milliseconds(500))
        hanging.cancel()
        do {
            _ = try await hanging.value
            XCTFail("cancelled request finished")
        } catch is CancellationError {}
        try await Task.sleep(for: .milliseconds(300))
        // the PC saw exactly those two withdrawals, the lost connection and the
        // one that took too long
        await assertFails(.refused("cancelled=4")) {
            _ = try await aligner.align(request("stop"), endpoint: endpoint) { _ in }
        }
    }

    private func assertFails(_ expected: AlignError, _ work: () async throws -> Void,
                             line: UInt = #line) async {
        do {
            try await work()
            XCTFail("expected \(expected)", line: line)
        } catch {
            XCTAssertEqual(error as? AlignError, expected, line: line)
        }
    }
}
