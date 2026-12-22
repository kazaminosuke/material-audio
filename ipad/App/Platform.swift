// SPDX-License-Identifier: GPL-3.0-or-later
// What only iOS can do for the core: the audio session, the lock screen, the
// Keychain and the connection to the PC.
import AVFoundation
import MediaPlayer
import Network
import Security
import UIKit

/// Keeps iOS and the player agreeing. The sound itself is the core's.
@MainActor
final class AudioController: NSObject {
    private let engine: CorePlaybackEngine
    private weak var model: AppModel?
    private var ticker: Task<Void, Never>?
    private var background = UIBackgroundTaskIdentifier.invalid
    private var published: (key: String, positionMs: Int, at: Date)?
    private var interruptedWhilePlaying = false
    /// iOS wanted the time for this load back
    private var expired = false
    /// This iPad is the PC's speaker, whose sound and audio session are not
    /// this player's.
    var isSpeaker = false {
        didSet {
            guard isSpeaker, !oldValue else { return }
            interruptedWhilePlaying = false
            // the receiver sets the audio session up its own way, and ends it
            unload()
            clearNowPlaying()
        }
    }

    init(engine: CorePlaybackEngine) {
        self.engine = engine
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification,
                           object: nil)
        center.addObserver(self, selector: #selector(routeChanged), name: AVAudioSession.routeChangeNotification,
                           object: nil)
        center.addObserver(self, selector: #selector(servicesReset),
                           name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    }

    /// Before anything sounds: this is music, and goes on when the screen locks.
    func activate() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }

    func attach(_ model: AppModel) {
        self.model = model
        let commands = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlayerModel) -> Void) {
            command.addTarget { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.isSpeaker, let player = self.model?.player else { return }
                    action(player)
                }
                return .success
            }
        }
        on(commands.playCommand) { $0.resume() }
        on(commands.pauseCommand) { $0.pause() }
        on(commands.togglePlayPauseCommand) { $0.toggle() }
        on(commands.nextTrackCommand) { $0.next() }
        on(commands.previousTrackCommand) { $0.previous() }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let ms = Int(event.positionTime * 1000)
            Task { @MainActor in
                if let self, !self.isSpeaker { self.model?.player.seek(ms: ms) }
            }
            return .success
        }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = self?.tick() else { return }
                try? await Task.sleep(for: .milliseconds(wait))
            }
        }
    }

    /// Follow the player; the answer is how long until the next look.
    private func tick() -> Int? {
        guard let player = model?.player else { return nil }
        player.tick()
        // A song being fetched with the screen locked makes no sound yet: ask
        // iOS not to suspend the app in between.
        if player.state != .loading {
            endBackground()
            expired = false
        } else if background == .invalid && !expired {
            background = UIApplication.shared.beginBackgroundTask { [weak self] in
                // iOS calls this on the main thread, and ends an app that has
                // not given the time back when it returns.
                MainActor.assumeIsolated {
                    self?.expired = true
                    self?.endBackground()
                }
            }
        }
        publish(player)
        guard player.state == .playing else { return 200 }
        // nobody sees the position move in the background
        return UIApplication.shared.applicationState == .background ? 100 : 33
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    /// The lock screen stops describing this iPad's song.
    func clearNowPlaying() {
        published = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    /// Lock screen and Control Center, when the song, its state or its place
    /// changed by more than time passing would.
    private func publish(_ player: PlayerModel) {
        guard let track = player.current else {
            if published != nil { clearNowPlaying() }
            return
        }
        // The PC speaker owns the lock screen's silence while it plays.
        if published == nil && !player.isPlaying { return }
        let playing = player.state == .playing
        let picture = model?.picture(of: track)
        let image = picture.flatMap { Pictures.shared.cached($0) }
        let key = "\(track.id)/\(playing)/\(player.durationMs)/\(image != nil)"
        if let last = published, last.key == key {
            let expected = last.positionMs + (playing ? Int(Date().timeIntervalSince(last.at) * 1000) : 0)
            if abs(player.positionMs - expected) < 1500 { return }
        }
        published = (key, player.positionMs, Date())
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: Double(player.durationMs) / 1000,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(player.positionMs) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
        ]
        if let image {
            info[MPMediaItemPropertyArtwork] = Self.artwork(image)
        } else if let picture {
            Task { _ = await Pictures.shared.load(picture) }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// Media Player asks for the picture on a thread of its own, so what
    /// answers must not belong to the main one.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// The system stopped the output: keep the place, and load again from it
    /// with a new output when play is next pressed.
    private func unload() {
        guard let player = model?.player else { return }
        player.pause()
        engine.outputLost()
        player.outputChanged()
    }

    @objc nonisolated private func interrupted(_ notification: Notification) {
        let began = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
            == AVAudioSession.InterruptionType.began.rawValue
        let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        let shouldResume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
        Task { @MainActor [weak self] in
            guard let self, let player = self.model?.player else { return }
            if began {
                self.interruptedWhilePlaying = player.isPlaying
                self.unload()
            } else {
                let resume = self.interruptedWhilePlaying && shouldResume && player.state == .paused
                self.interruptedWhilePlaying = false
                if resume { player.resume() }
            }
        }
    }

    /// Unplugged headphones must not continue on the speaker.
    @objc nonisolated private func routeChanged(_ notification: Notification) {
        let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
            .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
        if reason == .oldDeviceUnavailable {
            Task { @MainActor [weak self] in
                self?.interruptedWhilePlaying = false
                self?.model?.player.engineStopped()
            }
        }
    }

    @objc nonisolated private func servicesReset(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, let player = self.model?.player else { return }
            let playing = player.isPlaying
            self.unload()
            // which sets the audio session up again
            if playing { player.resume() }
        }
    }
}

/// The YouTube Music session, in the Keychain of this iPad only.
struct KeychainSecrets: SecretStore {
    private enum Failure: Error { case unavailable }
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "org.swiftify.materialaudio.youtube",
         kSecAttrAccount as String: "session",
         kSecAttrSynchronizable as String: false]
    }

    func read() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Failure.unavailable }
        return data
    }

    func write(_ data: Data) throws {
        let fields: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data,
        ]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure.unavailable }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.unavailable }
    }
}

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
