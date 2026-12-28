// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import MediaPlayer
import UIKit

/// Keeps iOS and the player agreeing. The sound itself is the core's.
@MainActor
final class AudioController: NSObject {
    private let engine: CorePlaybackEngine
    private weak var model: AppModel?
    private var ticker: Task<Void, Never>?
    private var background = UIBackgroundTaskIdentifier.invalid
    private var published: (key: String, positionMs: Int, at: Date)?
    private var picture: (url: String?, image: UIImage?)?
    private var interruptedWhilePlaying = false
    /// iOS wanted the time for this load back
    private var expired = false
    /// Microphone song recognition currently owns the audio session.
    private(set) var isRecording = false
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
        interruptedWhilePlaying = false
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }

    /// Switches the audio session into `.record` / `.measurement` for transient
    /// microphone song recognition. Always pair with `endMicrophoneCapture()`.
    func beginMicrophoneCapture() throws {
        interruptedWhilePlaying = false
        isRecording = true
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: [])
            try session.setActive(true)
        } catch {
            isRecording = false
            activate()
            throw error
        }
    }

    /// Restores the `.playback` audio session after microphone capture ends.
    func endMicrophoneCapture() {
        guard isRecording else { return }
        isRecording = false
        activate()
    }

    func attach(_ model: AppModel) {
        self.model = model
        let commands = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (Player) -> Void) {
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
        on(commands.togglePlayPauseCommand) { $0.togglePlayback() }
        on(commands.nextTrackCommand) { $0.skipForward() }
        on(commands.previousTrackCommand) { $0.skipBackward() }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            guard event.positionTime.isFinite else { return .commandFailed }
            let ms = Int(min(max(0, event.positionTime), 1_000_000) * 1000)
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
        guard let model else { return nil }
        model.tick()
        let player = model.player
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
    private func publish(_ player: Player) {
        guard let track = player.current else {
            if published != nil { clearNowPlaying() }
            return
        }
        // The PC speaker owns the lock screen's silence while it plays.
        if published == nil && !player.playing { return }
        let playing = player.state == .playing
        let tempo = Double(model?.sound.tempo ?? 1.0)
        let image = picture(of: track)
        let key = "\(track.id)/\(track.title)/\(track.artist)/\(track.album)/\(track.artworkURL ?? "")/\(playing)/\(tempo)/\(player.durationMs)/\(image != nil)"
        if let last = published, last.key == key {
            let expected = last.positionMs + (playing ? Int(Date().timeIntervalSince(last.at) * 1000 * tempo) : 0)
            if abs(player.positionMs - expected) < 1500 { return }
        }
        published = (key, player.positionMs, Date())
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: Double(player.durationMs) / 1000,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(player.positionMs) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? tempo : 0.0,
        ]
        if let image { info[MPMediaItemPropertyArtwork] = Self.artwork(image) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// The cover once it has been loaded, which publishes it again.
    private func picture(of track: Track) -> UIImage? {
        if let picture, picture.url == track.artworkURL { return picture.image }
        picture = (track.artworkURL, nil)
        guard let url = track.artworkURL else { return nil }
        Task {
            let image = await ArtworkLoader.shared.image(url, pixels: 600)
            if picture?.url == url { picture?.image = image }
        }
        return nil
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
            if self.isRecording {
                self.interruptedWhilePlaying = false
                return
            }
            if began {
                // a second one may begin before the first has ended
                if player.playing { self.interruptedWhilePlaying = true }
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
                guard let self, !self.isRecording else { return }
                self.interruptedWhilePlaying = false
                self.model?.player.engineStopped()
            }
        }
    }

    @objc nonisolated private func servicesReset(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, let player = self.model?.player else { return }
            let playing = player.playing
            self.unload()
            // which sets the audio session up again
            if playing { player.resume() }
        }
    }
}
