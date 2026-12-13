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

    // iPad output devices share a finite sender lead. A wireless route can
    // report more latency than that entire lead. Advance by what fits instead
    // of rejecting every packet, reserving 40 ms for network/render jitter.
    private(set) var compensation: Int64?
    private var lateBlocks = 0

    mutating func flush() {
        next = nil
        compensation = nil
        lateBlocks = 0
    }

    /// These two Apple measurements overlap, so never add them. Ignore values
    /// that can't be converted safely, even on a transiently invalid route.
    static func latencyMicros(node: Double, session: Double) -> Int64 {
        func valid(_ seconds: Double) -> Double {
            seconds.isFinite && (0...10).contains(seconds) ? seconds : 0
        }
        return Int64((max(valid(node), valid(session)) * 1_000_000).rounded())
    }

    enum Action: Equatable {
        case discard, append, start(Int64)
    }

    /// Adjacent blocks are rendered sample-contiguously; after a gap/seek or
    /// enough clock drift, start from a newly measured presentation deadline.
    mutating func schedule(serverDue: Int64, now: Int64, outputLatency: Int64,
                           frames: Int, rate: Int) -> Action {
        guard let offset, (8_000...384_000).contains(rate), (1...512).contains(frames),
              (0...10_000_000).contains(outputLatency), now >= 0, now < Int64.max / 2,
              serverDue >= 0, serverDue < Int64.max / 2,
              offset > -Int64.max / 2, offset < Int64.max / 2 else { return .discard }
        let presentation = serverDue + offset
        // Never delay stale PCM to make it playable. Keep a stable advance
        // across packet jitter, adapting to a larger usable lead or a sustained
        // shortfall (e.g. the user reduced the desktop timing trim).
        guard presentation > now + 2_000, presentation - now <= 600_000 else { return .discard }
        let lead = presentation - now
        let candidate = min(outputLatency, max(0, lead - 40_000))
        var advance = min(outputLatency, compensation ?? candidate)
        if candidate > advance + 20_000 { advance = candidate }
        if lead <= advance + 2_000 {
            lateBlocks += 1
            guard lateBlocks >= 3 else { return .discard }
            advance = candidate
        }
        lateBlocks = 0
        compensation = advance
        let localDue = presentation - advance
        let duration = (Int64(frames) * 1_000_000 + Int64(rate) / 2) / Int64(rate)
        if let next, next > now, abs(localDue - next) <= 18_000 {
            self.next = next + duration
            return .append
        }
        next = localDue + duration
        return .start(localDue)
    }
}

/// Preserved across link retries. Once an external route has been in use,
/// neither a missing route, a late notification, nor an interruption ending
/// gives permission to send the stream to the built-in speaker.
struct OutputPolicy {
    enum Destination { case unavailable, builtIn, external }
    enum Hold { case unavailable, speaker, interrupted, resumeRequired }
    private(set) var destination = Destination.unavailable
    private(set) var requiresExternal: Bool
    private var interrupted = false
    private var needsResume = false

    init(requiresExternal: Bool = false) { self.requiresExternal = requiresExternal }

    var hold: Hold? {
        if destination == .builtIn && requiresExternal { return .speaker }
        if interrupted { return .interrupted }
        if destination == .unavailable { return .unavailable }
        if needsResume { return .resumeRequired }
        return nil
    }

    mutating func route(_ new: Destination, lostExternal: Bool = false) {
        destination = new
        if lostExternal || new == .external { requiresExternal = true }
    }

    mutating func interruption(began: Bool, shouldResume: Bool) {
        interrupted = began
        if !began && !shouldResume { needsResume = true }
    }

    mutating func newSession() {
        interrupted = false
        needsResume = false
    }

    mutating func resume(allowSpeaker: Bool) {
        // iPadOS may never deliver a matching end event. An explicit Resume
        // allows setActive to be retried, not an implicit speaker fallback.
        newSession()
        // A generic Resume button must not release an intervening unplug.
        if destination == .builtIn && allowSpeaker { requiresExternal = false }
    }
}

enum ReceiverState {
    case disconnected, connecting, authenticating, waiting, receiving, playing, reconnecting, failed
}

/// The sender may continue to send zero-filled PCM while paused. Report
/// playing only for non-silent audio reaching a running player's timeline.
struct PlaybackActivity {
    private var received: Int64?
    private var first: Int64?
    private var last: Int64?

    /// Inspect authenticated little-endian float32 PCM independently of the
    /// output graph. Signed zero and samples sanitized to silence don't count.
    static func hasSignal(in pcm: Data) -> Bool {
        guard pcm.count % 4 == 0 else { return false }
        return pcm.withUnsafeBytes { raw in
            for index in stride(from: 0, to: raw.count, by: 4) {
                let bits = raw.loadUnaligned(fromByteOffset: index, as: UInt32.self)
                let sample = Float(bitPattern: UInt32(littleEndian: bits))
                if sample.isFinite && sample != 0 { return true }
            }
            return false
        }
    }

    mutating func signal(at now: Int64) { received = now }

    mutating func scheduled(from start: Int64, to end: Int64) {
        if last == nil || start > (last ?? 0) + 300_000 { first = start }
        last = end
    }

    func state(at now: Int64, rendering: Bool) -> ReceiverState {
        if let first, let last, now <= last + 300_000 {
            return now >= first && rendering ? .playing : .receiving
        }
        if let received, now <= received + 300_000 { return .receiving }
        return .waiting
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
