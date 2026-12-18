// SPDX-License-Identifier: GPL-3.0-or-later
// Run on Linux or macOS: swiftc Clock.swift ClockTests.swift -o clock-tests
import Foundation
@main struct Checks {
    static func main() {
        let key = String(repeating: "ab", count: 16)
        for bad in ["localhost", "0.0.0.0", "127.0.0.1", "172.32.0.1", "203.0.113.4", "192.168.1.2.", "192.168.1.01"] {
            precondition(Invitation("\(bad):55000/\(key)") == nil)
        }
        for addr in ["192.168.0.1", "10.0.0.1", "172.16.1.2", "172.31.255.254"] {
            precondition(Invitation("\(addr):55000/\(key)")?.secret == Data(repeating: 0xab, count: 16))
        }
        precondition(Invitation("192.168.1.2:0/\(key)") == nil)
        precondition(Invitation("192.168.1.2:2/x") == nil)
        let payload = "192.168.1.2:54321/0123456789abcdef0123456789abcdef"
        let pair = Invitation(payload: payload)!
        precondition(pair == Invitation(" \(payload)\n"))
        precondition(pair.address == "192.168.1.2:54321")
        precondition(pair.keychainValue == Data(payload.utf8))
        precondition(Invitation(payload: String(decoding: pair.keychainValue, as: UTF8.self)) == pair)
        precondition(Invitation(payload: "192.168.255.254:65535/\(key.uppercased())")?.secret == Data(repeating: 0xab, count: 16))
        for bad in ["https://\(payload)", " \(payload)", "\(payload)\n", "\(payload)\0", "\(payload)/",
                    "10.0.0.1:+80/\(key)", "10.0.0.1:080/\(key)", "10.0.0.1:65536/\(key)",
                    "10.0.0.1:80/\(key.dropLast())", "10.0.0.1:80/\(key.dropLast())g",
                    "10.0.0.1:80/\(key)01", "192.168.1.1@10.0.0.1:80/\(key)", "10.0.0.1:80/あ"] {
            precondition(Invitation(payload: bad) == nil)
        }
        var intent = PairingIntent()
        precondition(intent.shouldRestoreOnLaunch())
        precondition(!intent.shouldRestoreOnLaunch())
        precondition(!intent.consumeSaveAfterAuthentication()) // saved reconnect
        intent.begin(remember: true)
        intent.begin(remember: false) // cancel or try another code
        precondition(!intent.consumeSaveAfterAuthentication())
        intent.begin(remember: true)
        precondition(intent.consumeSaveAfterAuthentication())
        precondition(!intent.consumeSaveAfterAuthentication()) // Wi-Fi retry
        precondition(!intent.shouldRestoreOnLaunch()) // explicit disconnect
        precondition(Data.big(1034).number(UInt64.self) == 1034)
        var watch = ConnectionWatch()
        let initial = watch.enter(.connecting)
        precondition(initial != nil && initial == watch.generation)
        precondition(watch.enter(.permission) == nil && initial != watch.generation)
        precondition(watch.enter(.permission) == nil)
        let resumed = watch.enter(.connecting)
        precondition(resumed != nil && resumed != initial)
        let handshake = watch.enter(.handshake)
        precondition(handshake != nil && handshake != resumed)
        precondition(watch.enter(.streaming) == nil && handshake != watch.generation)
        precondition(watch.enter(.idle) == nil)
        let reconnect = watch.enter(.connecting)
        precondition(reconnect != nil && reconnect != resumed)
        precondition(watch.enter(.idle) == nil && reconnect != watch.generation)
        var clock = LinkClock()
        func act(_ time: Int64, _ now: Int64 = 2_000_000) -> LinkClock.Action {
            clock.schedule(serverDue: time, now: now, outputLatency: 10_000, frames: 480, rate: 48_000)
        }
        precondition(act(1_160_000) == .discard)
        clock.observe(sent: 1_999_000, arrived: 2_001_000, server: 1_000_000)
        clock.observe(sent: 2_005_000, arrived: 2_090_000, server: 1_007_000)
        precondition(clock.offset == 1_000_000)
        precondition(act(1_160_000) == .start(2_150_000))
        for i in 1...1000 {
            let tick = Int64(i) * 10_000
            let jitter = Int64(i % 5 - 2) * 2_000
            precondition(act(1_160_000 + tick + jitter, 2_000_000 + tick) == .append)
        }
        precondition(act(11_160_000, 12_300_000) == .discard)
        precondition(act(11_600_000, 12_450_000) == .start(12_590_000))
        clock.flush()
        precondition(act(11_610_000, 12_460_000) == .start(12_600_000))
        precondition(act(15_000_000, 12_500_000) == .discard)
        checkBluetooth()
        checkAdaptiveReserve()
        checkBatchedPCM()
        checkNetworkMargin()
        checkLongPlayout()
        checkRenderDrift()
        checkIdleRenderMonitoring()
        checkReconnectAfterBriefSessions()
        checkOutputSafety()
        checkPlaybackActivity()
        print("PASS: permission wait, handshake deadlines, invitation validation, endian roundtrip, clock outliers, 1000 jittered frames, delay, expiry, gap and flush")
    }

    static func checkBluetooth() {
        var clock = LinkClock()
        clock.observe(sent: 1_999_000, arrived: 2_001_000, server: 1_000_000)
        let latency = LinkClock.latencyMicros(node: 0.240, session: 0.225)
        precondition(latency == 240_000)
        precondition(LinkClock.latencyMicros(node: 0, session: 0.180) == 180_000)
        precondition(LinkClock.latencyMicros(node: .infinity, session: -2) == 0)
        precondition(LinkClock.latencyMicros(node: .nan, session: 0.004) == 4_000)
        func act(_ tick: Int64, arriving: Int64 = 0, trim: Int64 = 0, output: Int64? = nil) -> LinkClock.Action {
            clock.schedule(serverDue: 1_160_000 + tick + trim, now: 2_000_000 + tick + arriving,
                           outputLatency: output ?? latency, frames: 480, rate: 48_000)
        }
        // Previously every single packet was dropped on this route.
        precondition(act(0) == .start(2_040_000))
        precondition(clock.compensation == 120_000)
        for i in 1...1000 {
            precondition(act(Int64(i) * 10_000, arriving: Int64(i % 9) * 2_000) == .append)
        }
        precondition(act(10_010_000, arriving: 190_000) == .discard)
        precondition(act(10_020_000, trim: -80_000) == .discard)
        precondition(act(10_030_000, trim: -80_000) == .discard)
        precondition(act(10_040_000, trim: -80_000) == .start(12_080_000))
        precondition(clock.compensation == 40_000)
        clock.flush()
        precondition(clock.compensation == nil)
        precondition(act(10_050_000, output: 7_000) == .start(12_203_000))
        precondition(act(10_060_000, output: 10_000_001) == .discard)
        print("PASS: 1000 Bluetooth blocks, bounded latency, trim recovery, stale PCM, wired reroute")
    }

    static func checkAdaptiveReserve() {
        var clock = LinkClock()
        func connect() {
            clock.observe(sent: 1_999_000, arrived: 2_001_000, server: 1_000_000)
        }
        func block(_ i: Int, jitter: Int64 = 0, latency: Int64 = 240_000,
                   quantum: Int64 = 8_000) -> LinkClock.Action {
            let tick = Int64(i) * 10_000
            return clock.schedule(serverDue: 1_160_000 + tick, now: 2_000_000 + tick + jitter,
                                  outputLatency: latency, frames: 480, rate: 48_000, ioBuffer: quantum)
        }
        connect()
        precondition(clock.roundTrip == 2_000)
        clock.observe(sent: 2_000_000, arrived: 2_300_000, server: 1_000_000)
        precondition(clock.roundTrip == 2_000) // rejected stall
        precondition(LinkClock.latencyMicros(node: 0.090, session: 0.075, pipeline: 0.110) == 110_000)
        precondition(block(0) == .start(2_024_000))
        precondition(clock.reserve == 24_000 && clock.compensation == 136_000)
        for i in 1...4 { precondition(block(i) == .append) }
        clock.observeRender(host: 2_039_000, position: 720, rate: 48_000, now: 2_040_000)
        precondition(clock.buffered == 34_000 && clock.drift == 0)
        // A stale, non-monotonic or mismatched graph callback is not a measurement.
        clock.observeRender(host: 2_039_000, position: 720, rate: 48_000, now: 2_040_000)
        precondition(clock.buffered == nil)
        clock.observeRender(host: 2_041_000, position: 816, rate: 44_100, now: 2_041_000)
        precondition(clock.buffered == nil)
        clock.observeRender(host: 2_041_000, position: .max, rate: 48_000, now: 2_041_000)
        precondition(clock.buffered == nil)
        clock.observeRender(host: 2_041_000, position: 816, rate: 48_000, now: 3_041_000)
        precondition(clock.buffered == nil)
        clock.observeRender(host: 2_065_000, position: 1968, rate: 48_000, now: 2_066_000)
        precondition(clock.buffered == 8_000)
        precondition(block(5, jitter: 16_000) == .append)
        precondition(clock.reserve == 60_000)
        var changes = 0
        for i in 6...499 {
            // TCP bunches pairs of 10 ms blocks. A sustained larger output
            // quantum should increase safety margin, not restart each pair.
            let jitter: Int64 = i == 6 ? 9_000 : (i % 2 == 0 ? 0 : 9_000)
            let action = block(i, jitter: jitter, quantum: 24_000)
            precondition(action != .discard)
            if action != .append { changes += 1 }
            precondition((24_000...96_000).contains(clock.reserve))
        }
        precondition((1...3).contains(changes))
        let congested = clock.reserve
        precondition(congested > 70_000)
        for i in 500...699 { precondition(block(i) != .discard) }
        precondition(clock.reserve == 24_000 && (clock.compensation ?? 0) >= 116_000)
        clock.flush()
        precondition(clock.buffered == nil && clock.drift == 0 && clock.compensation == nil)
        precondition(clock.offset == 1_000_000) // route change, same transport
        precondition(block(700, latency: 7_000) == .start(9_153_000))
        clock = LinkClock() // reconnect: no former clock, buffer or compensation
        precondition(block(701) == .discard && clock.roundTrip == nil && clock.buffered == nil)
        connect()
        precondition(block(702, latency: 11_000) == .start(9_169_000))
        print("PASS: route and render pressure, jitter guard 24 → \(congested / 1000) → 24 ms, \(changes) congestion adjustment(s), reconnect")
    }

    static func checkBatchedPCM() {
        // A single desktop audio callback can deliver many consecutive
        // packets together. Never tune to the extra lead of its final block.
        for group in [1, 2, 4, 8, 16] {
            for latency: Int64 in [15_000, 100_000, 180_000, 250_000] {
                var clock = LinkClock()
                clock.observe(sent: 0, arrived: 8_000, server: 4_000)
                for i in 0..<3_000 {
                    let due = 1_160_000 + Int64(i) * 512_000_000 / 48_000
                    let now = 1_004_000 + Int64(i / group * group) * 512_000_000 / 48_000
                    let action = clock.schedule(serverDue: due, now: now, outputLatency: latency,
                                                frames: 512, rate: 48_000, ioBuffer: 5_333)
                    if i == 0 {
                        guard case .start = action else { preconditionFailure("missing start") }
                    } else {
                        precondition(action == .append)
                    }
                }
            }
        }
        // A reroute may start on the last packet of a burst. Never use
        // its inflated apparent lead as the next callback's deadline.
        var partial = LinkClock()
        partial.observe(sent: 0, arrived: 8_000, server: 4_000)
        _ = partial.schedule(serverDue: 1_234_666, now: 1_004_000, outputLatency: 250_000,
                             frames: 512, rate: 48_000, ioBuffer: 5_333)
        let first = partial.schedule(serverDue: 1_245_333, now: 1_089_333, outputLatency: 250_000,
                                     frames: 512, rate: 48_000, ioBuffer: 5_333)
        precondition(first == .append)
        print("PASS: 20 packet batch / output latency combinations, 60,000 blocks with no losses; mid-burst restart")
    }

    static func checkNetworkMargin() {
        var clock = LinkClock()
        for rtt: Int64 in [2_000, 90_000, 2_000] {
            clock.observe(sent: 2_000_000 - rtt / 2, arrived: 2_000_000 + rtt / 2, server: 1_000_000)
        }
        let first = clock.schedule(serverDue: 1_160_000, now: 2_000_000, outputLatency: 12_000,
                                   frames: 480, rate: 48_000, ioBuffer: 8_000)
        precondition(first == .start(2_148_000) && clock.reserve == 24_000)
        for i in 1...3 {
            let tick = Int64(i) * 1_000_000
            clock.observe(sent: 1_978_000 + tick, arrived: 2_022_000 + tick, server: 1_000_000 + tick)
        }
        let second = clock.schedule(serverDue: 1_170_000, now: 2_010_000, outputLatency: 12_000,
                                    frames: 480, rate: 48_000, ioBuffer: 8_000)
        precondition(second == .append && clock.reserve == 46_000)
        precondition(clock.roundTrip == 44_000 && clock.offset == 1_000_000)
        print("PASS: isolated RTT stall rejected, sustained RTT variation adds bounded jitter protection")
    }

    static func checkLongPlayout() {
        // A full simulated hour, no sleeps and no retained PCM.
        var clock = LinkClock()
        clock.observe(sent: 1_999_000, arrived: 2_001_000, server: 1_000_000)
        let count: Int64 = 48_000 * 3600 / 512
        for i in 0..<count {
            let tick = i * 512 * 1_000_000 / 48_000
            let action = clock.schedule(serverDue: 1_160_000 + tick, now: 2_000_000 + tick,
                                        outputLatency: 10_000, frames: 512, rate: 48_000, ioBuffer: 6_000)
            precondition(action == (i == 0 ? .start(2_150_000) : .append))
        }
        precondition(clock.next == 2_150_000 + 3_600_000_000)
        print("PASS: 1 h at 48 kHz, \(count) blocks: 0 µs accumulated frame-rounding error")
    }

    static func checkRenderDrift() {
        for ppm in [-180, 180] {
            var clock = LinkClock()
            clock.observe(sent: 1_999_000, arrived: 2_001_000, server: 1_000_000)
            var anchor: Int64 = 0
            var frame: Int64 = 0
            var bridges = 0
            var skips = 0
            var peak: Int64 = 0
            let scale = 1_000_000 + Int64(ppm)
            for i in 0..<30_000 {
                let tick = Int64(i) * 10_000
                let now = 2_000_000 + tick
                if anchor > 0 && now > anchor && i % 12 == 0 {
                    let position = (now - anchor) * 48_000 / scale
                    clock.observeRender(host: now, position: position, rate: 48_000, now: now)
                }
                let action = clock.schedule(serverDue: 1_160_000 + tick, now: now,
                                            outputLatency: 10_000, frames: 480, rate: 48_000)
                switch action {
                case .discard: preconditionFailure("valid packet dropped")
                case .start(let target):
                    precondition(i == 0, "drift must not clear an active queue")
                    anchor = target
                case .append: break
                case .bridge(let target, let start):
                    precondition(target > frame && start > now)
                    frame = target
                    bridges += 1
                case .skip:
                    skips += 1
                    continue
                }
                // Physical test clock is independent of the estimator. Measure
                // against the same ideal presentation time as the PC and lyrics.
                let actual = anchor + frame * scale / 48_000
                peak = max(peak, abs(actual - (2_150_000 + tick)))
                frame += 480
            }
            precondition(peak < 19_000)
            precondition(ppm < 0 ? (bridges == 2 && skips == 0) : (skips == 4 && bridges == 0))
            print("PASS: simulated 300 s, \(ppm) ppm, \(bridges) timed gaps, \(skips) skipped blocks, peak offset \(peak) µs")
        }
    }

    static func checkIdleRenderMonitoring() {
        var watch = ConnectionWatch()
        _ = watch.enter(.streaming)
        precondition(watch.requestRenderCheck(playing: false, state: .waiting) == nil)
        let first = watch.requestRenderCheck(playing: false, state: .receiving)!
        for _ in 0..<100 {
            precondition(watch.requestRenderCheck(playing: true, state: .playing) == nil)
        }
        _ = watch.enter(.idle)
        _ = watch.enter(.streaming)
        let afterReconnect = watch.requestRenderCheck(playing: true, state: .waiting)!
        precondition(!watch.takeRenderCheck(first)) // a previous link must not consume the new timer
        precondition(watch.takeRenderCheck(afterReconnect))
        precondition(!watch.takeRenderCheck(afterReconnect))
        precondition(watch.requestRenderCheck(playing: false, state: .waiting) == nil)
        print("PASS: idle graph sleeps; burst PCM schedules one check; stale reconnect timer ignored")
    }

    static func checkReconnectAfterBriefSessions() {
        var budget = ReconnectBudget()
        for (i, expected) in [1, 2, 4, 8, 8, 8, 8, 8, 8, 8, 8].enumerated() {
            // A peer on a flapping connection completes authentication, then
            // drops again after just one heartbeat each time.
            budget.authenticatedEcho(at: Int64(i) * 10_000_000)
            precondition(budget.retryDelay() == expected, "short-lived sessions reset backoff")
        }
        budget.authenticatedEcho(at: 120_000_000)
        precondition(budget.retryDelay() == nil)
        budget = ReconnectBudget() // an explicit user-initiated connection
        precondition(budget.retryDelay() == 1)
        for second in 0...5 { budget.authenticatedEcho(at: Int64(second) * 1_000_000) }
        precondition(budget.retryDelay() == 1, "a healthy session must restore the budget")
        print("PASS: bounded authenticated reconnects, exponential backoff, stable-session recovery")
    }

    static func checkOutputSafety() {
        var output = OutputPolicy()
        precondition(output.hold == .unavailable)
        output.route(.builtIn)
        precondition(output.hold == nil)
        output.route(.external)
        precondition(output.hold == nil && output.requiresExternal)
        output.route(.unavailable)
        output.route(.builtIn)
        precondition(output.hold == .speaker)
        output.interruption(began: true, shouldResume: false)
        precondition(output.hold == .speaker)
        output.resume(allowSpeaker: false)
        precondition(output.hold == .speaker)
        output.interruption(began: false, shouldResume: true)
        precondition(output.hold == .speaker)
        var restored = OutputPolicy(requiresExternal: output.requiresExternal)
        restored.route(.builtIn)
        precondition(restored.hold == .speaker)
        restored.route(.external)
        precondition(restored.hold == nil)
        restored.interruption(began: true, shouldResume: false)
        precondition(restored.hold == .interrupted)
        restored.resume(allowSpeaker: false) // orphaned interruption
        precondition(restored.hold == nil)
        restored.interruption(began: true, shouldResume: false)
        restored.newSession() // manual connection after retry exhaustion
        precondition(restored.hold == nil && restored.requiresExternal)
        restored.interruption(began: false, shouldResume: false)
        precondition(restored.hold == .resumeRequired)
        restored.route(.builtIn)
        restored.resume(allowSpeaker: false)
        precondition(restored.hold == .speaker)
        restored.resume(allowSpeaker: true)
        precondition(restored.hold == nil && !restored.requiresExternal)
        restored.route(.builtIn, lostExternal: true)
        precondition(restored.hold == .speaker)
        print("PASS: unplug, route gaps, interrupted/reconnected safety, saved hold and explicit resume")
    }

    static func checkPlaybackActivity() {
        let silence = Data([0, 0, 0, 0, 0, 0, 0, 128, 0, 0, 128, 127, 0, 0, 192, 127])
        precondition(!PlaybackActivity.hasSignal(in: silence)) // +0, -0, infinity, NaN
        let packet = Data(repeating: 0, count: 13) + silence + Data([0, 0, 0, 63])
        precondition(PlaybackActivity.hasSignal(in: packet.dropFirst(13)))
        var activity = PlaybackActivity()
        precondition(activity.state(at: 0, rendering: false) == .waiting)
        activity.signal(at: 1_000_000)
        precondition(activity.state(at: 1_000_000, rendering: false) == .receiving)
        activity.scheduled(from: 1_160_000, to: 1_170_000)
        precondition(activity.state(at: 1_159_999, rendering: true) == .receiving)
        precondition(activity.state(at: 1_160_000, rendering: false) == .receiving)
        precondition(activity.state(at: 1_160_000, rendering: true) == .playing)
        precondition(activity.state(at: 1_471_000, rendering: true) == .waiting)
        activity.signal(at: 2_000_000)
        activity.scheduled(from: 2_160_000, to: 2_170_000)
        precondition(activity.state(at: 2_000_000, rendering: true) == .receiving)
        precondition(activity.state(at: 2_165_000, rendering: true) == .playing)
        print("PASS: no PCM, receiving vs rendered, silence and resume")
    }
}
