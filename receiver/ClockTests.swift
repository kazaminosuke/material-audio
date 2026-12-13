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
