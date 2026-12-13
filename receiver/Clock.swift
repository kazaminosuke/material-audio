// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Time values are in monotonic microseconds. A short, sliding minimum-delay
/// sample discards most asymmetric TCP stalls without assuming equal clocks.
struct LinkClock {
    private var samples = [(rtt: Int64, offset: Int64)]()
    private(set) var offset: Int64?
    private(set) var next: Int64?

    mutating func observe(sent: Int64, arrived: Int64, server: Int64) {
        guard sent >= 0, arrived >= sent, arrived - sent <= 250_000, server >= 0 else { return }
        let delay = arrived - sent
        samples.append((delay, sent + delay / 2 - server))
        if samples.count > 8 { samples.removeFirst() }
        offset = samples.min(by: { $0.rtt < $1.rtt })?.offset
    }

    mutating func flush() { next = nil }

    enum Action: Equatable {
        case discard, append, start(Int64)
    }

    /// Adjacent blocks are rendered sample-contiguously; after a gap/seek or
    /// enough clock drift, start from a newly measured presentation deadline.
    mutating func schedule(serverDue: Int64, now: Int64, outputLatency: Int64,
                           frames: Int, rate: Int) -> Action {
        guard let offset, (8_000...384_000).contains(rate), (1...512).contains(frames),
              (0...1_000_000).contains(outputLatency), now >= 0,
              serverDue >= 0, serverDue < Int64.max / 2,
              abs(offset) < Int64.max / 2 else { return .discard }
        let localDue = serverDue + offset - outputLatency
        guard localDue > now + 2_000, localDue - now <= 600_000 else { return .discard }
        let duration = (Int64(frames) * 1_000_000 + Int64(rate) / 2) / Int64(rate)
        if let next, next > now, abs(localDue - next) <= 18_000 {
            self.next = next + duration
            return .append
        }
        next = localDue + duration
        return .start(localDue)
    }
}

/// Network.framework can wait for a local-network grant on the same connection.
/// A system permission sheet is not a failed connection or an authentication timeout.
struct ConnectionWatch {
    enum Phase { case idle, connecting, permission, handshake, streaming }
    private(set) var phase = Phase.idle
    private(set) var generation: UInt64 = 0

    /// Only an actual TCP connect or handshake needs a deadline.
    mutating func enter(_ next: Phase) -> UInt64? {
        guard next != phase else { return nil }
        phase = next
        generation &+= 1
        return next == .connecting || next == .handshake ? generation : nil
    }
}

struct Invitation: Equatable, Sendable {
    let host: String
    let port: UInt16
    let secret: Data

    var address: String { "\(host):\(port)" }

    // The complete invitation is a credential. Only the Keychain receives
    // this serialization; views can display address but never the secret.
    var keychainValue: Data {
        let code = secret.map { String(format: "%02x", $0) }.joined()
        return Data("\(address)/\(code)".utf8)
    }

    // QR and Keychain data must be exactly the private IPv4 invitation.
    // Never pass untrusted payloads to a URL handler or name resolver.
    init?(payload: String) {
        guard payload.utf8.count <= 54, payload.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        self.init(payload)
    }

    init?(_ text: String) {
        guard text.utf8.count <= 128 else { return nil }
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].utf8.count == 32 else { return nil }
        let endpoint = parts[0].split(separator: ":", omittingEmptySubsequences: false)
        guard endpoint.count == 2, let value = UInt16(endpoint[1]), value > 0,
              String(value) == endpoint[1] else { return nil }
        let octets = endpoint[0].split(separator: ".", omittingEmptySubsequences: false)
        let ip = octets.compactMap { UInt8($0) }
        guard ip.count == 4, ip.map({ String($0) }).joined(separator: ".") == endpoint[0],
              ip[0] == 10 || (ip[0] == 172 && (16...31).contains(ip[1])) ||
              (ip[0] == 192 && ip[1] == 168) else { return nil }
        var key = Data()
        let hex = Array(parts[1].utf8)
        guard hex.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return nil }
        for start in stride(from: 0, to: 32, by: 2) {
            guard let byte = UInt8(String(decoding: hex[start ..< start + 2], as: UTF8.self), radix: 16) else { return nil }
            key.append(byte)
        }
        host = String(endpoint[0])
        port = value
        secret = key
    }
}

/// Consent applies only to the next explicitly started connection. A stale
/// retry, a different connection, or a rebuilt view must not save or restart it.
struct PairingIntent {
    private var launched = false
    private var pendingSave = false

    mutating func shouldRestoreOnLaunch() -> Bool {
        guard !launched else { return false }
        launched = true
        return true
    }

    mutating func begin(remember: Bool) {
        launched = true
        pendingSave = remember
    }

    mutating func consumeSaveAfterAuthentication() -> Bool {
        defer { pendingSave = false }
        return pendingSave
    }
}

extension Data {
    static func big(_ value: UInt64) -> Data {
        Swift.withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    func number<T: FixedWidthInteger>(_ type: T.Type, at index: Int = 0) -> T {
        withUnsafeBytes { T(bigEndian: $0.loadUnaligned(fromByteOffset: index, as: T.self)) }
    }
}
