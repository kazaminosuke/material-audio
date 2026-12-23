// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Network

/// How a connection attempt ended, whichever of the end and the wait for it
/// comes first. Only the first end counts. Touched only on the stream's queue.
private final class Outcome: @unchecked Sendable {
    private var result: Result<Void, Error>?
    private var continuation: CheckedContinuation<Void, Error>?

    func wait(_ continuation: CheckedContinuation<Void, Error>) {
        if let result { continuation.resume(with: result) } else { self.continuation = continuation }
    }

    func finish(_ result: Result<Void, Error>) {
        guard self.result == nil else { return }
        self.result = result
        continuation?.resume(with: result)
        continuation = nil
    }
}

/// A TCP connection to the paired PC on the local network.
final class NetworkStream: ByteStream, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "org.swiftify.materialaudio.pc")

    private init(_ connection: NWConnection) { self.connection = connection }

    static func open(host: String, port: UInt16) async throws -> NetworkStream {
        guard let ip = IPv4Address(host), let port = NWEndpoint.Port(rawValue: port) else {
            throw AlignError.unreachable
        }
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 7
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.prohibitedInterfaceTypes = [.cellular]
        let stream = NetworkStream(NWConnection(host: .ipv4(ip), port: port, using: parameters))
        try await stream.start()
        return stream
    }

    private func start() async throws {
        let outcome = Outcome()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: outcome.finish(.success(()))
            case .failed, .cancelled: outcome.finish(.failure(AlignError.unreachable))
            // The PC is there and does not listen: waiting will not change it.
            case .waiting(.posix(.ECONNREFUSED)): outcome.finish(.failure(AlignError.unreachable))
            default: break
            }
        }
        // Waiting for a route or permission is not for ever.
        queue.asyncAfter(deadline: .now() + 20) { outcome.finish(.failure(AlignError.unreachable)) }
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                    queue.async { [self] in
                        outcome.wait(done)
                        connection.start(queue: queue)
                    }
                }
            } onCancel: {
                queue.async { outcome.finish(.failure(CancellationError())) }
            }
        } catch {
            connection.cancel()
            throw error
        }
    }

    func read(exactly count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { done in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count, error == nil {
                    done.resume(returning: data)
                } else {
                    done.resume(throwing: AlignError.disconnected)
                }
            }
        }
    }

    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if error == nil { done.resume() } else { done.resume(throwing: AlignError.disconnected) }
            })
        }
    }

    func close() { connection.cancel() }
}
