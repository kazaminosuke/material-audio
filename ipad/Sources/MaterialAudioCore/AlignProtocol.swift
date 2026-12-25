// SPDX-License-Identifier: GPL-3.0-or-later
//! The iPad's side of SA01 (spotify-core/src/ai_offload.rs): lyric timing on
//! the paired PC. Playback stays here; only the song's audio and words go.
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Where the PC listens, and the pairing secret. Never log it.
public struct AlignEndpoint: Equatable, Sendable {
    public var host: String
    public var port: UInt16
    public var secret: Data
    public init(host: String, port: UInt16, secret: Data) {
        self.host = host
        self.port = port
        self.secret = secret
    }
}

public struct AlignRequest: Sendable {
    public var title: String
    public var artist: String
    public var durationMs: Int
    public var lines: [String]
    /// each line's start, when the lyrics have line times
    public var known: [Int]?
    /// 16 kHz mono, little-endian 16-bit; empty when the PC can read the
    /// song itself from `uri`
    public var pcm: Data
    public var uri: String

    public init(title: String, artist: String, durationMs: Int, lines: [String], known: [Int]?,
                pcm: Data, uri: String = "") {
        self.title = title
        self.artist = artist
        self.durationMs = durationMs
        self.lines = lines
        self.known = known
        self.pcm = pcm
        self.uri = uri
    }

    public static let maxDurationMs = 15 * 60 * 1000
    public static let sampleRate = 16_000

    /// The request for a song's sung lines, or nil when the PC would refuse.
    public static func make(track: Track, lyrics: Lyrics, pcm: Data) -> AlignRequest? {
        let sung = lyrics.lines.filter(\.isSung)
        guard !sung.isEmpty, sung.count <= Lyrics.maxLines, lyrics.timing != .word,
              track.durationMs > 0, track.durationMs <= maxDurationMs,
              pcm.count % 2 == 0, pcm.count <= maxDurationMs / 1000 * sampleRate * 2,
              sung.allSatisfy({ $0.text.utf16.count <= 1024 }) else { return nil }
        var known: [Int]?
        if lyrics.timing == .line {
            let starts = sung.map(\.startMs)
            if zip(starts, starts.dropFirst()).allSatisfy({ $0 <= $1 }), starts.last! < track.durationMs {
                known = starts
            }
        }
        return AlignRequest(title: String(track.title.prefix(200)), artist: String(track.artist.prefix(200)),
                            durationMs: track.durationMs, lines: sung.map(\.text), known: known, pcm: pcm)
    }
}

public struct AlignResult: Equatable, Sendable {
    public var lyrics: Lyrics
    public var model: String
}

public enum AlignError: Error, Equatable, Sendable {
    case notPaired
    case unreachable
    case authentication
    case disconnected
    case invalidReply
    case timedOut
    /// the PC's word for why: "busy", "weak", "model", …
    case refused(String)
}

/// A connected, ordered byte stream. `close` unblocks pending reads.
public protocol ByteStream: Sendable {
    func read(exactly count: Int) async throws -> Data
    func write(_ data: Data) async throws
    func close()
}

/// One record direction: AES-256-GCM with a counting nonce.
struct RecordCipher {
    private let key: SymmetricKey
    private var sequence: UInt64 = 0

    init(secret: Data, label: String, hello: Data, nonce: Data) {
        let code = HMAC<SHA256>.authenticationCode(for: Data(label.utf8) + hello + nonce,
                                                   using: SymmetricKey(data: secret))
        key = SymmetricKey(data: Data(code))
    }

    private mutating func nextNonce() throws -> AES.GCM.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: sequence.bigEndian) { bytes.append(contentsOf: $0) }
        sequence += 1
        return try AES.GCM.Nonce(data: bytes)
    }

    mutating func seal(_ plain: Data) throws -> Data {
        let box = try AES.GCM.seal(plain, using: key, nonce: nextNonce())
        var out = Data()
        withUnsafeBytes(of: UInt32(box.ciphertext.count + box.tag.count).bigEndian) { out.append(contentsOf: $0) }
        out += box.ciphertext
        out += box.tag
        return out
    }

    mutating func open(_ record: Data) throws -> Data {
        guard record.count >= 16 else { throw AlignError.invalidReply }
        let box = try AES.GCM.SealedBox(nonce: nextNonce(), ciphertext: record.dropLast(16), tag: record.suffix(16))
        return try AES.GCM.open(box, using: key)
    }
}

private struct Reply: Decodable {
    struct Line: Decodable {
        struct Word: Decodable { let start, end, at, length: Int }
        let text: String
        let start, end: Int
        let rest: Bool
        let words: [Word]
    }
    let type: String
    let value: Double?
    let reason: String?
    let model: String?
    let lines: [Line]?
}

private struct Header: Encodable {
    let type = "align"
    let title, artist, uri: String
    let durationMs, samples: Int
    let lines: [String]
    let known: [Int]?
    /// The PC may say that it asks its person first. Older ones ignore this.
    let approval = true
}

public enum AlignSession {
    static let maxRecord = 4 * 1024 * 1024
    static let chunk = 32 * 1024
    /// What the PC takes in one record, less its tag and kind.
    static let maxRequest = 96 * 1024 - 17

    /// Check the reply against what was asked: a mix-up or a broken PC must
    /// not put other words or impossible times on screen.
    static func validated(_ lines: [LyricLine], for request: AlignRequest) throws -> Lyrics {
        let limit = request.durationMs + 2000
        var last = 0
        for line in lines {
            guard line.startMs >= last, line.endMs >= line.startMs, line.endMs <= limit,
                  line.words.allSatisfy({ $0.startMs >= 0 && $0.endMs >= $0.startMs && $0.endMs <= limit
                      && $0.length > 0 && (0 ... line.text.utf16.count).contains($0.at)
                      && $0.length <= line.text.utf16.count - $0.at })
            else { throw AlignError.invalidReply }
            last = line.startMs
        }
        guard lines.filter({ !$0.rest }).map(\.text).sorted() == request.lines.sorted() else {
            throw AlignError.invalidReply
        }
        return Lyrics(lines: lines, timing: lines.contains { $0.words.count > 1 } ? .word : .line)
    }

    /// Authenticate both ways, send the request, and wait for the timing.
    /// Cancelling the task closes the stream, which the PC takes as a cancel.
    public static func run(_ request: AlignRequest, secret: Data, stream: ByteStream,
                           waiting: @Sendable () -> Void = {},
                           progress: @Sendable (Double) -> Void) async throws -> AlignResult {
        try await withTaskCancellationHandler {
            do {
                return try await exchange(request, secret: secret, stream: stream,
                                          waiting: waiting, progress: progress)
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw error
            }
        } onCancel: {
            stream.close()
        }
    }

    /// Both directions of an authenticated connection.
    private static func open(secret: Data, stream: ByteStream) async throws
        -> (outgoing: RecordCipher, incoming: RecordCipher) {
        let hello = try await stream.read(exactly: 20)
        guard hello.prefix(4) == Data("SA01".utf8) else { throw AlignError.invalidReply }
        let nonce = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let master = SymmetricKey(data: secret)
        let proof = HMAC<SHA256>.authenticationCode(for: Data("ai-client".utf8) + hello + nonce, using: master)
        try await stream.write(nonce + Data(proof))
        let answer: Data
        do {
            answer = try await stream.read(exactly: 32)
        } catch {
            throw AlignError.authentication
        }
        guard HMAC<SHA256>.isValidAuthenticationCode(answer, authenticating: Data("ai-server".utf8) + hello + nonce,
                                                     using: master) else { throw AlignError.authentication }
        return (RecordCipher(secret: secret, label: "ai-c2s", hello: hello, nonce: nonce),
                RecordCipher(secret: secret, label: "ai-s2c", hello: hello, nonce: nonce))
    }

    /// The next message from the PC.
    private static func message(_ stream: ByteStream, _ incoming: inout RecordCipher) async throws -> Data {
        let size = try await stream.read(exactly: 4).reduce(0) { $0 << 8 | Int($1) }
        guard size >= 16, size <= maxRecord else { throw AlignError.invalidReply }
        let record = try await stream.read(exactly: size)
        guard let plain = try? incoming.open(record), plain.first == UInt8(ascii: "J") else {
            throw AlignError.invalidReply
        }
        return Data(plain.dropFirst())
    }

    /// Ask for the PC's YouTube Music sign-in, which it hands over only when
    /// its person allows it. `waiting` says that they are being asked.
    public static func fetchSession(secret: Data, stream: ByteStream,
                                    waiting: @Sendable () -> Void = {}) async throws -> YouTubeSession {
        struct Answer: Decodable {
            let type: String
            let reason: String?
            let session: YouTubeSession?
        }
        var (outgoing, incoming) = try await open(secret: secret, stream: stream)
        try await stream.write(outgoing.seal(Data(#"J{"type":"session","approval":true}"#.utf8)))
        while true {
            let received = try await message(stream, &incoming)
            guard let answer = try? JSONDecoder().decode(Answer.self, from: received) else {
                throw AlignError.invalidReply
            }
            switch answer.type {
            case "approval":
                waiting()
            case "error":
                throw AlignError.refused(answer.reason ?? "")
            case "result":
                guard let session = answer.session else { throw AlignError.invalidReply }
                return session
            default:
                throw AlignError.invalidReply
            }
        }
    }

    private static func exchange(_ request: AlignRequest, secret: Data, stream: ByteStream,
                                 waiting: @Sendable () -> Void,
                                 progress: @Sendable (Double) -> Void) async throws -> AlignResult {
        var (outgoing, incoming) = try await open(secret: secret, stream: stream)

        let header = Header(title: request.title, artist: request.artist, uri: request.uri,
                            durationMs: request.durationMs, samples: request.pcm.count / 2,
                            lines: request.lines, known: request.known)
        let body = try JSONEncoder().encode(header)
        guard body.count <= maxRequest else { throw AlignError.refused("unsupported") }
        try await stream.write(outgoing.seal(Data("J".utf8) + body))
        var offset = request.pcm.startIndex
        while offset < request.pcm.endIndex {
            try Task.checkCancellation()
            let end = min(offset + chunk, request.pcm.endIndex)
            try await stream.write(outgoing.seal(Data("P".utf8) + request.pcm[offset ..< end]))
            offset = end
        }

        while true {
            let received = try await message(stream, &incoming)
            guard let reply = try? JSONDecoder().decode(Reply.self, from: received) else {
                throw AlignError.invalidReply
            }
            switch reply.type {
            case "approval":
                waiting()
            case "progress":
                progress(max(0, min(1, reply.value ?? 0)))
            case "error":
                throw AlignError.refused(reply.reason ?? "aiFailed")
            case "result":
                let lines = (reply.lines ?? []).map { line in
                    LyricLine(startMs: line.start, endMs: line.end, text: line.text,
                              words: line.words.map { LyricWord(startMs: $0.start, endMs: $0.end, at: $0.at, length: $0.length) },
                              rest: line.rest)
                }
                return AlignResult(lyrics: try validated(lines, for: request), model: reply.model ?? "")
            default:
                throw AlignError.invalidReply
            }
        }
    }
}

/// Lyric timing somewhere else: the paired PC, or a stand-in in tests.
public protocol RemoteLyricsAligner: Sendable {
    /// `waiting` is called when the PC asks its person first.
    func align(_ request: AlignRequest, endpoint: AlignEndpoint, waiting: @escaping @Sendable () -> Void,
               progress: @escaping @Sendable (Double) -> Void) async throws -> AlignResult
    /// The PC's sign-in, when its person allows it.
    func session(endpoint: AlignEndpoint, waiting: @escaping @Sendable () -> Void) async throws -> YouTubeSession
}

extension RemoteLyricsAligner {
    public func align(_ request: AlignRequest, endpoint: AlignEndpoint,
                      progress: @escaping @Sendable (Double) -> Void) async throws -> AlignResult {
        try await align(request, endpoint: endpoint, waiting: {}, progress: progress)
    }
    public func session(endpoint: AlignEndpoint) async throws -> YouTubeSession {
        try await session(endpoint: endpoint, waiting: {})
    }
}

public struct PCLyricsAligner: RemoteLyricsAligner {
    public typealias Connect = @Sendable (String, UInt16) async throws -> ByteStream
    private let connect: Connect
    private let timeout: Duration
    /// The PC waits a minute and a half for its person's answer
    /// (src/audio/RemoteApproval.h), and gives its own then.
    private static let approval: Duration = .seconds(100)

    /// `timeout` is for lyric timing: ten minutes of work after that answer.
    public init(timeout: Duration = .seconds(700), connect: @escaping Connect) {
        self.connect = connect
        self.timeout = timeout
    }

    /// Connect, do one thing, close; given up on after `limit`.
    private func exchange<Value: Sendable>(
        _ endpoint: AlignEndpoint, within limit: Duration,
        _ work: @escaping @Sendable (ByteStream) async throws -> Value) async throws -> Value {
        try await withThrowingTaskGroup(of: Value?.self) { group in
            group.addTask {
                let stream = try await connect(endpoint.host, endpoint.port)
                defer { stream.close() }
                // a read under way does not notice cancellation by itself
                do {
                    return try await withTaskCancellationHandler {
                        try await work(stream)
                    } onCancel: {
                        stream.close()
                    }
                } catch {
                    // The stream closed for that is no trouble with the PC.
                    try Task.checkCancellation()
                    throw error
                }
            }
            group.addTask {
                try await Task.sleep(for: limit)
                return nil
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() ?? nil else { throw AlignError.timedOut }
            return result
        }
    }

    public func align(_ request: AlignRequest, endpoint: AlignEndpoint, waiting: @escaping @Sendable () -> Void,
                      progress: @escaping @Sendable (Double) -> Void) async throws -> AlignResult {
        try await exchange(endpoint, within: timeout) { stream in
            try await AlignSession.run(request, secret: endpoint.secret, stream: stream,
                                       waiting: waiting, progress: progress)
        }
    }

    public func session(endpoint: AlignEndpoint, waiting: @escaping @Sendable () -> Void) async throws -> YouTubeSession {
        // and the time to connect and to read the PC's keyring
        try await exchange(endpoint, within: Self.approval + .seconds(30)) { stream in
            try await AlignSession.fetchSession(secret: endpoint.secret, stream: stream, waiting: waiting)
        }
    }
}
