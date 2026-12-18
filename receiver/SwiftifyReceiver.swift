// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit
import AVFoundation
import AVKit
import CryptoKit
import Network
import Darwin

@main
struct SwiftifyReceiver: App {
    @StateObject private var receiver = Receiver()
    #if RECEIVER_ICONS
    @State private var iconName: String?
    #endif

    var body: some Scene {
        WindowGroup {
            ScrollView {
                VStack(spacing: 22) {
                    #if RECEIVER_ICONS
                    Image(iconName == AppIconPicker.pulse ? "PulsePreview" : "SleevePreview")
                        .resizable().frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityHidden(true)
                    #else
                    Image(systemName: "hifispeaker.2.fill").font(.system(size: 56))
                        .accessibilityHidden(true)
                    #endif
                    Text("Material Audio Receiver").font(.largeTitle.bold())
                    ReceiverStatusView(receiver: receiver)
                    PairingView(store: receiver.pairing, active: receiver.active,
                                connect: receiver.connect, disconnect: receiver.stop)
                    #if RECEIVER_ICONS
                    AppIconPicker(iconName: $iconName)
                    #endif
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 500)
                .padding(28)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

#if RECEIVER_ICONS
// Only the Xcode target declares alternate icons. Playgrounds and manual
// copies can still run without the asset catalog or application settings.
@MainActor
private struct AppIconPicker: View {
    static let pulse = "PulseDark"
    @Environment(\.scenePhase) private var phase
    @Binding var iconName: String?
    @State private var changing = false
    @State private var failed = false

    var body: some View {
        Group {
            if UIApplication.shared.supportsAlternateIcons {
                DisclosureGroup("App icon") {
                    VStack(spacing: 12) {
                        choice("Record sleeve (default)", preview: "SleevePreview", name: nil)
                        choice("Record pulse (dark)", preview: "PulsePreview", name: Self.pulse)
                        if failed {
                            Text("Could not change the icon. Please try again.")
                                .foregroundStyle(.red)
                        }
                    }
                    .disabled(changing || phase != .active)
                    .padding(.top, 8)
                }
            }
        }
        .task(id: phase) {
            // UIKit, not UserDefaults, owns the selection across app launches.
            if phase == .active { iconName = UIApplication.shared.alternateIconName }
        }
    }

    private func choice(_ title: LocalizedStringKey, preview: String, name: String?) -> some View {
        Button {
            guard !changing, phase == .active, UIApplication.shared.supportsAlternateIcons,
                  UIApplication.shared.alternateIconName != name else { return }
            changing = true
            failed = false
            Task { @MainActor in
                defer {
                    iconName = UIApplication.shared.alternateIconName
                    changing = false
                }
                do {
                    try await UIApplication.shared.setAlternateIconName(name)
                } catch {
                    failed = true
                }
            }
        } label: {
            HStack {
                Image(preview).resizable().frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                Text(title).multilineTextAlignment(.leading)
                Spacer()
                if iconName == name {
                    Image(systemName: "checkmark").accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .accessibilityAddTraits(iconName == name ? .isSelected : [])
    }
}
#endif

/// All graph mutations and Network callbacks run on the main queue.
/// The stream secret is never included in presentation state or errors.
private final class Receiver: NSObject, ObservableObject, @unchecked Sendable {
    let pairing = PairingStore()
    @Published private(set) var state = ReceiverState.disconnected
    @Published private(set) var active = false
    @Published private(set) var endpoint = ""
    @Published private(set) var reason: LocalizedStringKey?
    @Published private(set) var outputName = ""
    @Published private(set) var hold: OutputPolicy.Hold?
    @Published private(set) var outputFailed = false
    struct Timing: Equatable {
        let rttMS: Int64
        let queuedMS: Int64?
        let reserveMS: Int64
        let outputMS: Int64
        let driftMS: Int64?
        let residualMS: Int64
    }
    @Published private(set) var timing: Timing?
    private var refreshAfter: Int64 = 0
    private var outputLatency: Int64 = 0
    private var quantum: Int64 = 0
    private var invite: Invitation?
    private var link: NWConnection?
    private var serial: UInt64 = 0
    private var attempt: UInt64 = 0
    private var reconnect = ReconnectBudget()
    private var clock = LinkClock()
    private var cipher: SymmetricKey?
    private var proofPrefix = Data()
    private var nonce = Data()
    private var deadline: Int64 = 0
    private var watch = ConnectionWatch()
    private var sends = Set<UInt64>()
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private var audioFormat: AVAudioFormat?
    private var activity = PlaybackActivity()
    private var retryAudioAfter: Int64 = 0
    private var routeIDs = [String]()
    // Only a safety bit persists here. No output names, device IDs or credentials.
    private static let safetyKey = "requireExternalAudio"
    private var output = OutputPolicy(requiresExternal: UserDefaults.standard.bool(forKey: Receiver.safetyKey))

    override init() {
        super.init()
        engine.attach(player)
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification,
                     AVAudioSession.mediaServicesWereResetNotification, .AVAudioEngineConfigurationChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(audioChanged), name: name, object: nil)
        }
        refreshOutput()
    }

    private static func destination(_ route: AVAudioSessionRouteDescription) -> OutputPolicy.Destination {
        if route.outputs.isEmpty { return .unavailable }
        if route.outputs.contains(where: { $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver }) {
            return .builtIn
        }
        return .external
    }

    @objc private func audioChanged(_ notification: Notification) {
        let name = notification.name
        let interruption = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
            .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
        let options = AVAudioSession.InterruptionOptions(rawValue:
            notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
        let route = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
            .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
        let previous = notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
        let lostExternal = route == .oldDeviceUnavailable && previous.map(Self.destination) != .builtIn
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if name == AVAudioSession.mediaServicesWereResetNotification {
                self.engine = AVAudioEngine()
                self.player = AVAudioPlayerNode()
                self.engine.attach(self.player)
                self.audioFormat = nil
                self.flush()
                if self.active { self.output.interruption(began: false, shouldResume: false) }
            } else if let interruption, self.active {
                self.output.interruption(began: interruption == .began, shouldResume: options.contains(.shouldResume))
                self.resetAudio()
            } else if (name == .AVAudioEngineConfigurationChange && !self.engine.isRunning)
                        || route == .routeConfigurationChange || lostExternal {
                // Never tear down a graph on the engine's notification thread.
                self.resetAudio()
            }
            self.retryAudioAfter = 0
            self.refreshOutput(lostExternal: lostExternal)
        }
    }

    private func refreshOutput(lostExternal: Bool = false) {
        let route = AVAudioSession.sharedInstance().currentRoute
        let ids = route.outputs.map(\.uid)
        let changed = ids != routeIDs
        if changed {
            routeIDs = ids
            outputName = route.outputs.map(\.portName).joined(separator: ", ")
        }
        guard active else { return }
        let wasProtected = output.requiresExternal
        output.route(Self.destination(route), lostExternal: lostExternal)
        if !wasProtected && output.requiresExternal {
            UserDefaults.standard.set(true, forKey: Self.safetyKey)
        }
        if hold != output.hold { hold = output.hold }
        if audioFormat != nil && (changed || hold != nil) { resetAudio() }
    }

    func resume(allowSpeaker: Bool) {
        refreshOutput()
        output.resume(allowSpeaker: allowSpeaker)
        if !output.requiresExternal { UserDefaults.standard.set(false, forKey: Self.safetyKey) }
        retryAudioAfter = 0
        refreshOutput()
    }

    private var now: Int64 {
        Int64(AVAudioTime.seconds(forHostTime: mach_absolute_time()) * 1_000_000)
    }

    func connect(_ invitation: Invitation) {
        guard !active else { return }
        output.newSession()
        invite = invitation
        endpoint = "\(invitation.host):\(invitation.port)"
        reason = nil
        reconnect = ReconnectBudget()
        active = true
        refreshOutput()
        start()
    }

    func stop() {
        invite = nil
        active = false
        close()
        endpoint = ""
        state = .disconnected
        reason = "Disconnected on this iPad."
    }

    private func close() {
        attempt &+= 1
        link?.cancel()
        link = nil
        cipher = nil
        proofPrefix = Data()
        nonce = Data()
        serial = 0
        clock = LinkClock()
        _ = watch.enter(.idle)
        sends.removeAll()
        resetAudio()
        outputFailed = false
        retryAudioAfter = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func retry(_ cause: LocalizedStringKey? = nil) {
        let failedPhase = watch.phase
        close()
        guard active else { return }
        if let cause {
            reason = cause
        } else {
            switch failedPhase {
            case .handshake: reason = "Could not authenticate. Check the pairing code."
            case .streaming: reason = "The PC disconnected or Wi-Fi was interrupted."
            default: reason = "Cannot reach the PC. Check Wi-Fi and the address."
            }
        }
        guard let seconds = reconnect.retryDelay() else {
            active = false
            invite = nil
            state = .failed
            return
        }
        state = .reconnecting
        let ticket = attempt
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds)) { [weak self] in
            guard let self, self.attempt == ticket, self.active else { return }
            self.start()
        }
    }

    private func enter(_ phase: ConnectionWatch.Phase) {
        switch phase {
        case .idle: state = .disconnected
        case .connecting: state = reconnect.failures > 0 ? .reconnecting : .connecting
        case .permission:
            state = .failed
            reason = "Allow Local Network access for Material Audio Receiver in Settings to connect."
        case .handshake: state = .authenticating
        case .streaming:
            reason = nil
            state = .waiting
        }
        guard let generation = watch.enter(phase) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self] in
            guard let self, self.watch.generation == generation else { return }
            self.retry("The PC did not respond in time.")
        }
    }

    private func start() {
        guard let invite, let ip = IPv4Address(invite.host), let port = NWEndpoint.Port(rawValue: invite.port) else {
            stop()
            state = .failed
            reason = "Invalid PC address or port."
            return
        }
        attempt &+= 1
        let ticket = attempt
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .wifi
        let connection = NWConnection(host: .ipv4(ip), port: port, using: parameters)
        link = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, self.attempt == ticket else { return }
            switch state {
            case .waiting(_):
                // Keep the NWConnection alive while the system prompts. If
                // access is restored, the same connection can become ready.
                if case .localNetworkDenied? = self.link?.currentPath?.unsatisfiedReason {
                    self.enter(.permission)
                } else if self.watch.phase == .permission {
                    self.reason = nil
                    self.enter(.connecting)
                }
            case .preparing where self.watch.phase == .permission:
                // Permission was granted. A missing PC must now time out
                // normally, even if the connection never becomes ready.
                self.reason = nil
                self.enter(.connecting)
            case .ready:
                self.reason = nil
                self.enter(.handshake)
                self.read(20) { [weak self] hello in self?.begin(hello) }
            case .failed, .cancelled:
                self.retry()
            default: break
            }
        }
        enter(.connecting)
        connection.start(queue: .main)
    }

    private func read(_ length: Int, completion: @escaping @Sendable (Data) -> Void) {
        let ticket = attempt
        link?.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, ended, error in
            guard let self, self.attempt == ticket else { return }
            guard let data, data.count == length, error == nil, !ended else {
                self.retry()
                return
            }
            completion(data)
        }
    }

    private func begin(_ hello: Data) {
        guard let invite, hello.prefix(4) == Data("SS01".utf8) else { retry(); return }
        nonce = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let key = SymmetricKey(data: invite.secret)
        let derivation = Data("audio".utf8) + hello + nonce
        cipher = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: derivation, using: key)))
        proofPrefix = Data("ping".utf8) + hello
        deadline = now + 5_000_000
        ping()
        receiveRecord()
    }

    private func ping() {
        guard let invite, let link, now < deadline, sends.count < 6 else {
            retry("The PC did not respond in time.")
            return
        }
        let stamp = UInt64(now)
        sends.insert(stamp)
        var payload = nonce + Data.big(stamp)
        let auth = HMAC<SHA256>.authenticationCode(for: proofPrefix + payload, using: SymmetricKey(data: invite.secret))
        payload.append(contentsOf: auth)
        let ticket = attempt
        link.send(content: payload, completion: .contentProcessed { [weak self] error in
            guard let self, self.attempt == ticket, error != nil else { return }
            self.retry()
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.attempt == ticket else { return }
            self.ping()
        }
    }

    private func receiveRecord() {
        read(2) { [weak self] header in
            guard let self else { return }
            let size = Int(header.number(UInt16.self))
            guard (17...4125).contains(size) else { self.retry(); return }
            self.read(size) { [weak self] record in
                guard let self, let cipher = self.cipher, self.serial < UInt64.max else { return }
                do {
                    let iv = Data(repeating: 0, count: 4) + Data.big(self.serial)
                    let box = try AES.GCM.SealedBox(combined: iv + record)
                    let data = try AES.GCM.open(box, using: cipher)
                    self.serial += 1
                    try self.handle(data)
                    self.receiveRecord()
                } catch { self.retry("Invalid or unauthenticated audio stream.") }
            }
        }
    }

    private enum Failure: Error { case invalid }

    private func handle(_ data: Data) throws {
        switch data.first {
        case 83 where data.count == 17: // S
            let echoed = data.number(UInt64.self, at: 1)
            let server = data.number(UInt64.self, at: 9)
            guard sends.remove(echoed) != nil, server < UInt64(Int64.max / 2) else { throw Failure.invalid }
            deadline = now + 5_000_000
            clock.observe(sent: Int64(echoed), arrived: now, server: Int64(server))
            if watch.phase != .streaming, clock.offset != nil {
                enter(.streaming)
                if let invite { pairing.authenticated(invite) }
            }
            if watch.phase == .streaming { reconnect.authenticatedEcho(at: now) }
        case 70 where data.count == 1: // F
            flush()
        case 80 where data.count > 13 && (data.count - 13) % 8 == 0: // P
            guard watch.phase == .streaming else { return }
            try play(data)
        default: throw Failure.invalid
        }
    }

    private func flush() {
        if audioFormat != nil { player.stop() }
        clock.flush()
        activity = PlaybackActivity()
        if watch.phase == .streaming { state = .waiting }
        if timing != nil { timing = nil }
        refreshAfter = 0
    }

    private func resetAudio() {
        flush()
        engine.stop()
        audioFormat = nil
        outputLatency = 0
        quantum = 0
    }

    private func measureRoute() {
        let session = AVAudioSession.sharedInstance()
        outputLatency = LinkClock.latencyMicros(node: engine.outputNode.presentationLatency,
                                                session: session.outputLatency,
                                                pipeline: player.outputPresentationLatency)
        quantum = LinkClock.latencyMicros(node: 0, session: session.ioBufferDuration)
    }

    // Check actual render progress at UI cadence, not for every PCM packet.
    private func checkActivity() {
        guard let ticket = watch.requestRenderCheck(playing: player.isPlaying, state: state) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120)) { [weak self] in
            guard let self, self.watch.takeRenderCheck(ticket) else { return }
            let instant = self.now
            var rendering = false
            var observed = false
            if self.engine.isRunning, self.player.isPlaying, let time = self.player.lastRenderTime,
               let position = self.player.playerTime(forNodeTime: time), position.isSampleTimeValid,
               position.sampleTime >= 0 {
                rendering = true
                if time.isHostTimeValid,
                   let host = Int64(exactly: (AVAudioTime.seconds(forHostTime: time.hostTime) * 1_000_000).rounded()) {
                    self.clock.observeRender(host: host, position: position.sampleTime,
                                             rate: position.sampleRate, now: instant)
                    observed = self.clock.buffered != nil
                }
            }
            if self.engine.isRunning, self.audioFormat != nil {
                self.measureRoute()
                if instant >= self.refreshAfter, let rtt = self.clock.roundTrip,
                   let advance = self.clock.compensation {
                    let snapshot = Timing(rttMS: rtt / 1000,
                                          queuedMS: observed ? self.clock.buffered.map { $0 / 1000 } : nil,
                                          reserveMS: self.clock.reserve / 1000,
                                          outputMS: self.outputLatency / 1000,
                                          driftMS: observed ? self.clock.drift / 1000 : nil,
                                          residualMS: max(0, self.outputLatency - advance) / 1000)
                    if snapshot != self.timing { self.timing = snapshot }
                    self.refreshAfter = instant + 1_000_000
                }
            }
            let next = self.activity.state(at: instant, rendering: rendering)
            if self.state != next { self.state = next }
            self.checkActivity()
        }
    }

    private func prepareOutput(rate: Int) throws -> Bool {
        refreshOutput()
        guard (hold == nil || hold == .unavailable), now >= retryAudioAfter else { return false }
        if audioFormat?.sampleRate == Double(rate), engine.isRunning { return true }
        resetAudio()
        let session = AVAudioSession.sharedInstance()
        // Use the system media route (including A2DP), never force an output,
        // request a microphone, or opt into a low-bandwidth headset profile.
        try session.setCategory(.playback)
        try session.setActive(true)
        refreshOutput()
        guard hold == nil else {
            retryAudioAfter = now + 500_000
            return false
        }
        let hardware = engine.outputNode.outputFormat(forBus: 0)
        guard hardware.channelCount > 0, hardware.sampleRate > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2)
        else { throw Failure.invalid }
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        try engine.start()
        audioFormat = format
        measureRoute()
        if outputFailed { outputFailed = false }
        return true
    }

    private func play(_ data: Data) throws {
        let stamp = data.number(UInt64.self, at: 1)
        let rate = Int(data.number(UInt32.self, at: 9))
        let frames = (data.count - 13) / 8
        guard (8_000...384_000).contains(rate), stamp < UInt64(Int64.max / 2) else { throw Failure.invalid }
        let signal = PlaybackActivity.hasSignal(in: data.dropFirst(13))
        // A safety hold suppresses output, not authenticated reception.
        defer {
            if signal {
                activity.signal(at: now)
                if state == .waiting {
                    state = .receiving
                    checkActivity()
                }
            }
        }
        // Do not activate the session (or interrupt other apps) on idle PCM.
        if audioFormat == nil && !signal { return }
        do {
            guard try prepareOutput(rate: rate) else { return }
        } catch {
            // A transient DAC or Bluetooth reconfiguration isn't a bad pairing.
            resetAudio()
            outputFailed = true
            retryAudioAfter = now + 1_000_000
            return
        }
        guard let format = audioFormat,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channels = buffer.floatChannelData else { throw Failure.invalid }
        buffer.frameLength = AVAudioFrameCount(frames)
        data.withUnsafeBytes { raw in
            for i in 0 ..< (2 * frames) {
                let bits = raw.loadUnaligned(fromByteOffset: 13 + 4 * i, as: UInt32.self)
                let sample = Float(bitPattern: UInt32(littleEndian: bits))
                channels[i % 2][i / 2] = sample.isFinite ? sample : 0
            }
        }
        guard engine.isRunning else { return }
        let latency = outputLatency
        let current = now
        let previous = clock.next
        let action = clock.schedule(serverDue: Int64(stamp), now: current, outputLatency: latency,
                                    frames: frames, rate: rate, ioBuffer: quantum)
        guard action != .discard, action != .skip, let end = clock.next else { return }
        // Route notifications and engine configuration can race a network read.
        refreshOutput()
        guard hold == nil, engine.isRunning, audioFormat != nil else { return }
        let start: Int64
        switch action {
        case .discard, .skip: return
        case .bridge(let frame, let micros):
            start = micros
            let when = AVAudioTime(sampleTime: frame, atRate: Double(rate))
            player.scheduleBuffer(buffer, at: when, options: [], completionHandler: nil)
        case .append:
            guard let previous else { return }
            start = previous
            player.scheduleBuffer(buffer, completionHandler: nil)
        case .start(let micros):
            start = micros
            activity = PlaybackActivity()
            player.stop()
            player.scheduleBuffer(buffer, completionHandler: nil)
            guard engine.isRunning else { return }
            player.play(at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: Double(micros) / 1_000_000)))
        }
        if signal {
            activity.scheduled(from: start + latency, to: end + latency)
        }
    }
}

private extension ReceiverState {
    var title: LocalizedStringKey {
        switch self {
        case .disconnected: return "Not connected"
        case .connecting: return "Connecting…"
        case .authenticating: return "Authenticating…"
        case .waiting: return "Connected · Waiting for playback"
        case .receiving: return "Receiving audio"
        case .playing: return "Playing"
        case .reconnecting: return "Reconnecting…"
        case .failed: return "Connection error"
        }
    }
}

private struct OutputPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

private struct ReceiverStatusView: View {
    @ObservedObject var receiver: Receiver

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                switch receiver.state {
                case .connecting, .authenticating, .reconnecting: ProgressView()
                case .waiting: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .receiving: Image(systemName: "arrow.down.circle")
                case .playing: Image(systemName: "waveform").foregroundStyle(.green)
                case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                case .disconnected: Image(systemName: "wifi.slash")
                }
                Text(receiver.state.title).font(.headline)
            }
            if let reason = receiver.reason { Text(reason).foregroundStyle(.secondary) }
            if !receiver.endpoint.isEmpty {
                LabeledContent("PC") { Text(verbatim: receiver.endpoint).monospacedDigit() }
            }
            LabeledContent("Audio output") {
                if receiver.outputName.isEmpty {
                    Text("No output available")
                } else {
                    Text(verbatim: receiver.outputName)
                }
                OutputPicker().frame(width: 44, height: 44)
                    .accessibilityLabel("Choose audio output")
            }
            if receiver.active {
                switch receiver.hold {
                case .speaker:
                    Text("Playback paused to keep the iPad speaker silent. Reconnect headphones or resume here.")
                    Button("Play on the iPad speaker") { receiver.resume(allowSpeaker: true) }
                        .buttonStyle(.bordered)
                case .unavailable: Text("Waiting for an audio output.")
                case .interrupted, .resumeRequired:
                    Text("Audio interrupted by iPadOS.")
                    Button("Resume audio") { receiver.resume(allowSpeaker: false) }
                        .buttonStyle(.bordered)
                case nil:
                    if receiver.outputFailed {
                        Text("Audio output unavailable. Retrying…")
                    } else if let timing = receiver.timing, receiver.state == .playing {
                        if timing.residualMS > 0 {
                            LabeledContent("Estimated delay after correction") {
                                Text(verbatim: "\(timing.residualMS) ms").monospacedDigit()
                            }
                            .font(.footnote).foregroundStyle(.secondary)
                        }
                        DisclosureGroup("Playback timing") {
                            LabeledContent("Network round trip") { Text(verbatim: "\(timing.rttMS) ms") }
                            LabeledContent("Output latency estimate") { Text(verbatim: "\(timing.outputMS) ms") }
                            LabeledContent("Jitter reserve") { Text(verbatim: "\(timing.reserveMS) ms") }
                            if let queued = timing.queuedMS, let drift = timing.driftMS {
                                LabeledContent("Queued audio") { Text(verbatim: "\(queued) ms") }
                                LabeledContent("Render clock drift") { Text(verbatim: "\(drift) ms") }
                            }
                        }
                        .font(.footnote).monospacedDigit()
                    }
                }
            }
        }
    }
}
