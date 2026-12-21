// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import MediaPlayer
import Network
import UIKit

/// Local playback through AVAudioPlayer. Demo songs are rendered in memory.
@MainActor
final class DeviceAudioEngine: NSObject, PlaybackEngine, AVAudioPlayerDelegate {
    private let musicDirectory: URL
    private var player: AVAudioPlayer?
    private var onEnd: (() -> Void)?
    private weak var model: AppModel?
    private var ticker: Task<Void, Never>?

    init(musicDirectory: URL) {
        self.musicDirectory = musicDirectory
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification,
                           object: nil)
        center.addObserver(self, selector: #selector(routeChanged), name: AVAudioSession.routeChangeNotification,
                           object: nil)
    }

    func attach(_ model: AppModel) {
        self.model = model
        let commands = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (AppModel) -> Void) {
            command.addTarget { [weak self] _ in
                Task { @MainActor in
                    guard let model = self?.model else { return }
                    action(model)
                    self?.publish()
                }
                return .success
            }
        }
        on(commands.playCommand) { $0.player.resume() }
        on(commands.pauseCommand) { $0.player.pause() }
        on(commands.togglePlayPauseCommand) { $0.player.toggle() }
        on(commands.nextTrackCommand) { $0.player.next() }
        on(commands.previousTrackCommand) { $0.player.previous() }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let ms = Int(event.positionTime * 1000)
            Task { @MainActor in
                self?.model?.player.seek(ms: ms)
                self?.publish()
            }
            return .success
        }
    }

    /// The lock screen stops describing this iPad's song.
    func clearNowPlaying() { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }

    func load(_ track: Track, onEnd: @escaping () -> Void) throws {
        stop()
        let next: AVAudioPlayer
        switch track.source {
        case let .demo(seed):
            let rate = 22_050
            let samples = DemoSynth.samples(seed: seed, durationMs: track.durationMs, rate: rate)
            next = try AVAudioPlayer(data: DemoSynth.wave(samples, rate: rate))
        case let .file(name):
            next = try AVAudioPlayer(contentsOf: musicDirectory.appendingPathComponent(name))
        }
        next.delegate = self
        next.prepareToPlay()
        player = next
        self.onEnd = onEnd
    }

    func play() throws {
        guard let player else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback)
        try session.setActive(true)
        guard player.play() else { throw CocoaError(.fileReadUnknown) }
        startTicking()
        publish()
    }

    func pause() {
        player?.pause()
        ticker?.cancel()
        publish()
    }

    func seek(ms: Int) {
        guard let player else { return }
        player.currentTime = min(Double(ms) / 1000, max(0, player.duration - 0.05))
        publish()
    }

    func stop() {
        ticker?.cancel()
        player?.stop()
        player?.delegate = nil
        player = nil
        onEnd = nil
    }

    var positionMs: Int { Int((player?.currentTime ?? 0) * 1000) }

    private func startTicking() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.model?.player.tick()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    /// Lock screen and Control Center.
    private func publish() {
        Task { @MainActor [weak self] in
            guard let self, let track = self.model?.player.current, let player = self.player else { return }
            MPNowPlayingInfoCenter.default().nowPlayingInfo = [
                MPMediaItemPropertyTitle: track.title,
                MPMediaItemPropertyArtist: track.artist,
                MPMediaItemPropertyAlbumTitle: track.album,
                MPMediaItemPropertyPlaybackDuration: player.duration,
                MPNowPlayingInfoPropertyElapsedPlaybackTime: player.currentTime,
                MPNowPlayingInfoPropertyPlaybackRate: player.isPlaying ? 1.0 : 0.0,
            ]
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ finished: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(finished)
        Task { @MainActor [weak self] in
            // A finish that arrives after another song loaded is not ours.
            guard let self, let player = self.player, ObjectIdentifier(player) == id else { return }
            self.ticker?.cancel()
            self.onEnd?()
        }
    }

    @objc nonisolated private func interrupted(_ notification: Notification) {
        let began = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
            == AVAudioSession.InterruptionType.began.rawValue
        if began { Task { @MainActor [weak self] in self?.model?.player.engineStopped() } }
    }

    /// Unplugged headphones must not continue on the speaker.
    @objc nonisolated private func routeChanged(_ notification: Notification) {
        let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
            .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
        if reason == .oldDeviceUnavailable {
            Task { @MainActor [weak self] in self?.model?.player.engineStopped() }
        }
    }
}

/// Decodes a song to what the PC's models take: 16 kHz mono 16-bit.
struct DeviceAudioExtractor: AudioExtractor {
    func pcm16kMono(for track: Track, file: URL?) async throws -> Data {
        if case .demo = track.source { return try await DemoAudioExtractor().pcm16kMono(for: track, file: nil) }
        guard let file else { throw CocoaError(.fileNoSuchFile) }
        let asset = AVURLAsset(url: file)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: AlignRequest.sampleRate,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        let most = AlignRequest.maxDurationMs / 1000 * AlignRequest.sampleRate * 2
        var data = Data()
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var chunk = Data(count: CMBlockBufferGetDataLength(block))
            let status = chunk.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr, data.count + chunk.count <= most else {
                reader.cancelReading()
                throw CocoaError(.fileReadTooLarge)
            }
            data.append(chunk)
        }
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        return data
    }
}

/// The continuation of a connection attempt; touched only on its queue.
private final class Waiting: @unchecked Sendable {
    private var continuation: CheckedContinuation<Void, Error>?
    init(_ continuation: CheckedContinuation<Void, Error>) { self.continuation = continuation }
    var isWaiting: Bool { continuation != nil }
    func finish(_ result: Result<Void, Error>) {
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
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                let waiting = Waiting(done)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready: waiting.finish(.success(()))
                    case .failed, .cancelled: waiting.finish(.failure(AlignError.unreachable))
                    default: break
                    }
                }
                connection.start(queue: queue)
                // Waiting for a route or permission is not for ever.
                queue.asyncAfter(deadline: .now() + 20) { [connection] in
                    if waiting.isWaiting { connection.cancel() }
                }
            }
        } onCancel: {
            connection.cancel()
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

struct ImportedMetadata {
    var title: String?
    var artist: String?
    var album: String?
    var durationMs: Int
    var picture: Data?
}

func readMetadata(_ url: URL) async throws -> ImportedMetadata {
    let asset = AVURLAsset(url: url)
    let duration = try await asset.load(.duration)
    let items = try await asset.load(.commonMetadata)
    func string(_ key: AVMetadataKey) async -> String? {
        let found = AVMetadataItem.metadataItems(from: items, withKey: key, keySpace: .common).first
        return try? await found?.load(.stringValue)
    }
    let art = AVMetadataItem.metadataItems(from: items, withKey: AVMetadataKey.commonKeyArtwork, keySpace: .common)
    var picture = try? await art.first?.load(.dataValue)
    // Keep a sane size: it is drawn small.
    if let data = picture, data.count > 8 * 1024 * 1024 { picture = nil }
    let seconds = duration.seconds
    return ImportedMetadata(title: await string(.commonKeyTitle), artist: await string(.commonKeyArtist),
                            album: await string(.commonKeyAlbumName),
                            durationMs: seconds.isFinite && seconds > 0 ? Int(seconds * 1000) : 0,
                            picture: picture)
}

extension LibraryStore {
    /// The picture that came inside an imported file, kept beside it.
    func pictureURL(of track: Track) -> URL? { url(of: track)?.appendingPathExtension("picture") }

    /// Copy one chosen file in. Throws for what cannot be played.
    func bringIn(_ source: URL) async throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let found = try await readMetadata(source)
        _ = try AVAudioPlayer(contentsOf: source)
        let track = try importFile(at: source, title: found.title, artist: found.artist, album: found.album,
                                   durationMs: found.durationMs)
        if let picture = found.picture, UIImage(data: picture) != nil, let url = pictureURL(of: track) {
            try? picture.write(to: url, options: .atomic)
        }
    }
}
