// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Time values are in monotonic microseconds. A short, sliding minimum-delay
/// sample discards most asymmetric TCP stalls without assuming equal clocks.
struct LinkClock {
    private var samples = [(rtt: Int64, offset: Int64)]()
    private(set) var offset: Int64?
    private(set) var roundTrip: Int64?
    private var networkMargin: Int64 = 0
    private(set) var next: Int64?

    mutating func observe(sent: Int64, arrived: Int64, server: Int64) {
        guard sent >= 0, arrived >= sent, arrived - sent <= 250_000, server >= 0 else { return }
        let delay = arrived - sent
        samples.append((delay, sent + delay / 2 - server))
        if samples.count > 8 { samples.removeFirst() }
        roundTrip = delay
        let sorted = samples.sorted { $0.rtt < $1.rtt }
        offset = sorted.first?.offset
        // A single stalled ping should not perturb a healthy media stream.
        if sorted.count >= 3 {
            networkMargin = min(30_000, sorted[sorted.count / 2].rtt - sorted[0].rtt)
        }
    }

    // iPad output devices share a finite sender lead. A wireless route can
    // report more latency than that entire lead. Reserve enough time to
    // enqueue safely rather than compensating beyond what we can schedule.
    private(set) var compensation: Int64?
    private var lateBlocks = 0
    private var shortfall = 0
    private var growing: (since: Int64, minimum: Int64)?
    private var arrival: (now: Int64, due: Int64, duration: Int64)?
    private var jitter: Int64 = 0
    private(set) var reserve: Int64 = 40_000
    private var pressureUntil: Int64 = 0
    private var anchor: Int64 = 0
    private var scheduled: Int64 = 0
    private var sampleRate: Int64 = 0
    private var render: (host: Int64, position: Int64, origin: Int64)?
    private(set) var buffered: Int64?
    private(set) var drift: Int64 = 0

    private mutating func clearTimeline() {
        scheduled = 0
        sampleRate = 0
        render = nil
        buffered = nil
        drift = 0
    }

    mutating func flush() {
        next = nil
        compensation = nil
        lateBlocks = 0
        shortfall = 0
        growing = nil
        arrival = nil
        jitter = 0
        reserve = 40_000
        pressureUntil = 0
        clearTimeline()
    }

    /// Derive deadlines from total frames, not the sum of rounded block times.
    /// At 48 kHz the latter adds 112.5 ms/hour for 512-frame packets.
    private func micros(_ count: Int64) -> Int64 {
        let whole = count / sampleRate
        return whole * 1_000_000 + ((count % sampleRate) * 1_000_000 + sampleRate / 2) / sampleRate
    }

    /// The node timestamp and player position must describe the same render
    /// cycle. Never substitute callback arrival time for the audio clock.
    mutating func observeRender(host: Int64, position: Int64, rate: Double, now: Int64) {
        buffered = nil
        guard next != nil, sampleRate > 0, rate == Double(sampleRate),
              host >= anchor, host < Int64.max / 2, now >= 0, now < Int64.max / 2,
              (-250_000...100_000).contains(host - now),
              (0...scheduled).contains(position) else { return }
        if let render, host <= render.host || position <= render.position { return }
        let phase = host - anchor - micros(position)
        guard abs(phase) <= 100_000 else { return }
        // Relative phase rejects a constant offset in a device's timestamps.
        // Filter noise instead of restarting a player for one late callback.
        let origin = render?.origin ?? phase
        drift += min(2_000, max(-2_000, (phase - origin - drift) / 4))
        render = (host, position, origin)
        let queued = max(0, micros(scheduled - position) + host - now)
        buffered = queued
        if queued < 12_000 { pressureUntil = now + 2_000_000 }
    }

    private mutating func updateReserve(now: Int64, due: Int64, duration: Int64, io: Int64) {
        if let last = arrival, now >= last.now {
            let interval = due - last.due
            // Ignore discontinuities (including manual trim steps) rather
            // than interpreting a new presentation deadline as Wi-Fi jitter.
            if interval > 0, abs(interval - last.duration) < 4_000 {
                let variation = min(80_000, abs((now - last.now) - interval))
                jitter += (variation - jitter) / 16
            } else if abs(interval - last.duration) >= 20_000 {
                jitter = 0
                shortfall = 0
            }
        }
        arrival = (now, due, duration)
        let quantum = io > 0 ? min(io, 40_000) : 20_000
        let floor: Int64 = now < pressureUntil ? 60_000 : 24_000
        reserve = min(96_000, max(floor, 2 * quantum + networkMargin + 3 * jitter))
    }

    /// These Apple measurements overlap, so never add them. Ignore values
    /// that can't be converted safely, even on a transiently invalid route.
    static func latencyMicros(node: Double, session: Double, pipeline: Double = 0) -> Int64 {
        func valid(_ seconds: Double) -> Double {
            seconds.isFinite && (0...10).contains(seconds) ? seconds : 0
        }
        return Int64((max(valid(node), valid(session), valid(pipeline)) * 1_000_000).rounded())
    }

    enum Action: Equatable {
        case discard, append, start(Int64)
        // Preserve the player's already-scheduled audio on a small realignment.
        case bridge(sampleTime: Int64, start: Int64)
        case skip
    }

    /// Adjacent blocks are rendered sample-contiguously; after a gap/seek or
    /// enough clock drift, start from a newly measured presentation deadline.
    mutating func schedule(serverDue: Int64, now: Int64, outputLatency: Int64,
                           frames: Int, rate: Int, ioBuffer: Int64 = 0) -> Action {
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
        let duration = (Int64(frames) * 1_000_000 + Int64(rate) / 2) / Int64(rate)
        updateReserve(now: now, due: serverDue, duration: duration, io: ioBuffer)
        let candidate = min(outputLatency, max(0, lead - reserve))
        // A reconnect or route restart may first see the *end* of a burst.
        // Start with at most the desktop's nominal 160 ms, then learn any
        // additional sustained lead (device buffer or positive manual trim).
        let initial = min(candidate, 160_000 - reserve)
        var advance = min(outputLatency, compensation ?? initial)
        // One PC callback may enqueue many 512-frame packets together.
        // The last packet in that burst has much more apparent lead than
        // the next callback's first packet. Raise the advance only to a
        // sustained minimum, never to a transient high-water mark.
        if candidate > advance + 20_000 {
            let since = growing?.since ?? now
            let minimum = min(growing?.minimum ?? candidate, candidate)
            growing = (since, minimum)
            if now - since >= 300_000 {
                advance = minimum
                growing = nil
            }
        } else {
            growing = nil
        }
        // Resist isolated arrivals in TCP bursts. After a sustained loss of
        // usable lead make room for the route and its measured jitter.
        shortfall = candidate + 20_000 < advance ? shortfall + 1 : 0
        if shortfall >= 12 {
            advance = candidate
            shortfall = 0
        }
        if lead <= advance + 2_000 {
            lateBlocks += 1
            guard lateBlocks >= 3 else { return .discard }
            advance = candidate
        }
        lateBlocks = 0
        compensation = advance
        let localDue = presentation - advance
        // Re-anchor at sustained render drift using the same deadline as the
        // PC and its lyrics. Do not resample, change pitch or stretch the PCM.
        if let last = render, now - last.host > 350_000 {
            render = nil
            buffered = nil
            drift = 0
        }
        if let next, sampleRate == Int64(rate), next > now {
            let delta = localDue - next - drift
            if abs(delta) <= 18_000 {
                scheduled += Int64(frames)
                self.next = anchor + micros(scheduled)
                return .append
            }
            // Stopping a player discards its *whole* queue. When we have a
            // recent render position and time to adjust a live queue, keep
            // it. Correct an early clock with a sample-timed boundary, or
            // a late one by letting the queue run while skipping a packet.
            // Fold phase into the current anchor, not the player frame count.
            if render != nil, abs(delta) <= 96_000,
               next + drift > now + min(40_000, max(4_000, ioBuffer)),
               delta > 0 || duration <= -delta + 18_000 {
                anchor += drift
                drift = 0
                if delta < 0 {
                    self.next = anchor + micros(scheduled)
                    return .skip
                }
                let frame = scheduled + (delta * sampleRate + 500_000) / 1_000_000
                let start = anchor + micros(frame)
                scheduled = frame + Int64(frames)
                self.next = anchor + micros(scheduled)
                return .bridge(sampleTime: frame, start: start)
            }
        }
        clearTimeline()
        anchor = localDue
        sampleRate = Int64(rate)
        scheduled = Int64(frames)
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
    private var renderCheckPending = false

    /// PCM packets can arrive far more often than the UI samples the device.
    /// Reserve one render check at a time, and none on an idle connection.
    mutating func requestRenderCheck(playing: Bool, state: ReceiverState) -> UInt64? {
        guard phase == .streaming, !renderCheckPending,
              playing || state == .receiving || state == .playing else { return nil }
        renderCheckPending = true
        return generation
    }

    mutating func takeRenderCheck(_ ticket: UInt64) -> Bool {
        guard renderCheckPending, generation == ticket else { return false }
        renderCheckPending = false
        return true
    }

    /// Only an actual TCP connect or handshake needs a deadline.
    mutating func enter(_ next: Phase) -> UInt64? {
        guard next != phase else { return nil }
        phase = next
        renderCheckPending = false
        generation &+= 1
        return next == .connecting || next == .handshake ? generation : nil
    }
}

/// One retry budget per explicit connection. A normal disconnect after a
/// healthy session should still get the full budget.
struct ReconnectBudget {
    private(set) var failures = 0
    private var firstEcho: Int64?

    mutating func authenticatedEcho(at now: Int64) {
        guard failures > 0 else { return }
        // One encrypted clock echo proves the pairing, not the stability of
        // the link. Keep exponential backoff across authenticate/drop cycles.
        if let firstEcho {
            if now - firstEcho >= 5_000_000 { failures = 0 }
        } else {
            firstEcho = now
        }
    }

    mutating func retryDelay() -> Int? {
        firstEcho = nil
        failures += 1
        guard failures < 12 else { return nil }
        return 1 << min(3, failures - 1)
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
