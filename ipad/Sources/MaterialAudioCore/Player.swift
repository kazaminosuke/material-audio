// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// Why a song is not sounding.
public enum PlaybackProblem: Error, Equatable, Sendable {
    /// a newer request took over; nothing to report
    /// (from an engine still asked for the song: the core let go of it itself)
    case superseded
    /// this song cannot be had
    case unavailable
    /// the service refused to send it
    case refused
    /// only a signed-in account is given the rest
    case signInRequired
    case offline
    case failed
}

public struct EngineStatus: Equatable, Sendable {
    public var positionMs: Int
    /// 0 when not known
    public var durationMs: Int
    public var ended: Bool
    /// what stopped the sound, if something did
    public var problem: PlaybackProblem?
    public init(positionMs: Int, durationMs: Int = 0, ended: Bool = false, problem: PlaybackProblem? = nil) {
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.ended = ended
        self.problem = problem
    }
}

/// One audio output.
@MainActor
public protocol PlaybackEngine: AnyObject {
    /// Read the song and start sounding from `startMs`. Throws a
    /// `PlaybackProblem`. A pause, stop or load made meanwhile supersedes it.
    func load(_ track: Track, startMs: Int) async throws
    func pause()
    func resume() throws
    func seek(ms: Int)
    func stop()
    /// Asked many times a second while a song is loaded.
    func status() -> EngineStatus
    /// Warm the song that plays next; nil cancels.
    func preload(_ track: Track?)
    func qualityChanged(_ quality: AppSettings.Quality)
}

/// The playback state machine: the queue and the engine, kept agreeing.
@MainActor
@Observable
public final class PlayerModel {
    public enum State: Equatable, Sendable { case idle, loading, playing, paused, failed }

    public private(set) var state = State.idle
    public private(set) var problem: PlaybackProblem?
    public private(set) var current: Track?
    public private(set) var positionMs = 0
    public private(set) var durationMs = 0
    public private(set) var queue: PlayQueue
    /// Go on with similar songs when everything chosen has played.
    public var autoplay = true { didSet { if autoplay { refill() } } }

    /// Seconds waited before each new try at a song the network cut off.
    static let retryDelays = [2, 4, 8, 16]

    @ObservationIgnored private let engine: PlaybackEngine
    @ObservationIgnored private let catalog: CatalogService
    @ObservationIgnored private let sleep: @Sendable (Int) async throws -> Void
    /// every song the queue may name
    @ObservationIgnored private var known: [String: Track] = [:]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loaded = false
    /// it played to its end while paused: the next one is due
    @ObservationIgnored private var finished = false
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var retries = 0
    @ObservationIgnored private var soundingSince: Date?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var filling: Task<Void, Never>?
    @ObservationIgnored public var willStartAudio: () -> Void = {}
    @ObservationIgnored public var didChangeTrack: () -> Void = {}
    @ObservationIgnored public var isSignedIn: () -> Bool = { false }

    public init(engine: PlaybackEngine, catalog: CatalogService, queue: PlayQueue = PlayQueue(),
                sleep: @escaping @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.engine = engine
        self.catalog = catalog
        self.queue = queue
        self.sleep = sleep
    }

    /// Playing, or about to.
    public var isPlaying: Bool { state == .playing || state == .loading }

    public func track(_ id: String) -> Track? { known[id] }

    private func remember(_ tracks: [Track]) {
        for track in tracks { known[track.id] = track }
    }

    public func play(_ tracks: [Track], at index: Int = 0, shuffle: Bool? = nil) {
        guard !tracks.isEmpty else { return }
        remember(tracks)
        failures = 0
        queue.start(tracks.map(\.id), at: index, shuffle: shuffle)
        loadCurrent(autoplaying: true)
    }

    /// Make the queue's current item the player's song.
    private func loadCurrent(autoplaying: Bool) {
        abandon()
        positionMs = 0
        retries = 0
        problem = nil
        guard let item = queue.current, let track = known[item.trackID] else {
            current = nil
            durationMs = 0
            state = .idle
            didChangeTrack()
            return
        }
        current = track
        durationMs = track.durationMs
        didChangeTrack()
        if autoplaying { start() } else { state = .paused }
        refill()
    }

    /// Withdraw whatever is loading or sounding.
    private func abandon() {
        generation += 1
        loading?.cancel()
        loading = nil
        loaded = false
        finished = false
        soundingSince = nil
        engine.stop()
    }

    /// Load the current song and let it sound from `positionMs`.
    private func start(after delay: Int = 0) {
        guard let track = current else { return }
        generation += 1
        let ticket = generation
        loading?.cancel()
        loaded = false
        problem = nil
        state = .loading
        loading = Task { [weak self, engine, sleep] in
            do {
                if delay > 0 { try await sleep(delay) }
                guard let self, self.generation == ticket else { return }
                self.willStartAudio()
                let from = self.positionMs
                try await engine.load(track, startMs: from)
                guard self.generation == ticket else { return }
                self.loaded = true
                self.state = .playing
                self.failures = 0
                self.soundingSince = Date()
                // a seek made while loading
                if self.positionMs != from { engine.seek(ms: self.positionMs) }
                self.preloadNext()
            } catch {
                guard let self, self.generation == ticket, !(error is CancellationError) else { return }
                self.stopped(by: error as? PlaybackProblem ?? .failed)
            }
        }
    }

    private func stopped(by found: PlaybackProblem) {
        switch found {
        case .superseded where retries < Self.retryDelays.count, .signInRequired where retries == 0:
            // Another account or output replaced the one the song came through.
            retries += 1
            start()
            return
        case .superseded:
            problem = .failed
        case .offline where retries < Self.retryDelays.count:
            retries += 1
            engine.stop()
            start(after: Self.retryDelays[retries - 1])
            return
        case .unavailable:
            failures += 1
            // Skip past a song that cannot be had, but never round and round.
            if failures < 3 && queue.advance(natural: false) != nil {
                loadCurrent(autoplaying: true)
                return
            }
            problem = found
        case .refused:
            // Without an account the service stops early. That is its rule.
            problem = isSignedIn() ? .refused : .signInRequired
        default:
            problem = found
        }
        generation += 1
        loaded = false
        engine.pause()
        state = .failed
    }

    private func preloadNext() {
        let next = queue.manual.first ?? queue.upcoming.first
        engine.preload(queue.repeatMode == .one ? nil : next.flatMap { known[$0.trackID] })
    }

    private func ended() {
        if queue.advance(natural: true) != nil {
            loadCurrent(autoplaying: true)
        } else {
            abandon()
            positionMs = 0
            waitForMore()
        }
    }

    /// Everything has played: go on with similar songs once they are known.
    /// They may be on their way, or could not be had when they were asked for.
    private func waitForMore() {
        state = .paused
        refill()
        guard filling != nil else { return }
        state = .loading
        let ticket = generation
        loading = Task { [weak self] in
            while let self, self.generation == ticket, let filling = self.filling { await filling.value }
            guard let self, self.generation == ticket else { return }
            if self.queue.advance(natural: true) != nil {
                self.loadCurrent(autoplaying: true)
            } else {
                self.state = .paused
            }
        }
    }

    public func toggle() {
        switch state {
        case .playing, .loading: pause()
        case .paused, .failed: resume()
        case .idle: break
        }
    }

    public func retry() {
        guard current != nil else { return }
        retries = 0
        failures = 0
        start()
    }

    public func pause() {
        // This may find that the song just ended, or broke, and load again.
        if state == .playing { tick() }
        switch state {
        case .playing:
            engine.pause()
            state = .paused
        case .loading:
            abandon()
            state = .paused
        default:
            break
        }
    }

    /// Play, or try again after a failure.
    public func resume() {
        if state == .failed { return retry() }
        guard state == .paused else { return }
        if finished { return ended() }
        guard loaded else { return start() }
        willStartAudio()
        do {
            try engine.resume()
            state = .playing
            soundingSince = Date()
        } catch {
            start()
        }
    }

    public func seek(ms: Int) {
        guard current != nil, state != .failed else { return }
        positionMs = max(0, durationMs > 0 ? min(ms, durationMs) : ms)
        finished = false
        if loaded { engine.seek(ms: positionMs) }
    }

    public func next() {
        failures = 0
        if queue.advance(natural: false) != nil { loadCurrent(autoplaying: true) }
    }

    /// Back to the start of the song, or, near its start, to the one before.
    public func previous() {
        failures = 0
        tick()
        if positionMs > 3000 || queue.history.isEmpty {
            seek(ms: 0)
        } else if queue.back() != nil {
            loadCurrent(autoplaying: state != .paused)
        }
    }

    public func setShuffle(_ on: Bool) {
        queue.setShuffle(on)
        if loaded { preloadNext() }
    }

    public func cycleRepeat() {
        let modes = RepeatMode.allCases
        queue.repeatMode = modes[(modes.firstIndex(of: queue.repeatMode)! + 1) % modes.count]
        if loaded { preloadNext() }
    }

    public func playNext(_ track: Track) { enqueue(track) { $0.playNext(track.id) } }
    public func addToQueue(_ track: Track) { enqueue(track) { $0.addToQueue(track.id) } }

    private func enqueue(_ track: Track, _ change: (inout PlayQueue) -> Void) {
        remember([track])
        change(&queue)
        // Nothing playing: what was asked for is shown, paused until pressed.
        if current == nil && queue.advance(natural: false) != nil {
            loadCurrent(autoplaying: false)
        } else if loaded {
            preloadNext()
        }
    }

    public func jump(to id: Int) {
        if queue.jump(to: id) != nil {
            failures = 0
            loadCurrent(autoplaying: true)
        }
    }

    public func remove(_ id: Int) { queue.remove(id); changed() }
    public func moveManual(from: IndexSet, to: Int) { queue.moveManual(from: from, to: to); changed() }
    public func moveUpcoming(from: IndexSet, to: Int) { queue.moveUpcoming(from: from, to: to); changed() }
    public func clearManual() { queue.clearManual(); changed() }

    private func changed() {
        refill()
        if loaded { preloadNext() }
    }

    public func purge(_ track: String) {
        let wasCurrent = current?.id == track
        queue.purge(track)
        guard wasCurrent else { return }
        _ = queue.advance(natural: false)
        loadCurrent(autoplaying: false)
    }

    /// Follow the engine: the position, the end of a song and what broke.
    public func tick() {
        guard loaded, state == .playing || state == .paused else { return }
        let status = engine.status()
        if status.problem == .superseded {
            // nothing is loaded there any more, so its position says nothing
            loaded = false
            if state == .playing { stopped(by: .superseded) }
            return
        }
        if status.durationMs > 0 && durationMs == 0 { durationMs = status.durationMs }
        let position = max(0, durationMs > 0 ? min(status.positionMs, durationMs) : status.positionMs)
        // what shows it is not told when nothing moved
        if position != positionMs { positionMs = position }
        if let problem = status.problem {
            loaded = false
            if state == .playing { stopped(by: problem) }
        } else if status.ended {
            if state == .playing { ended() } else { finished = true }
        } else if let since = soundingSince, Date().timeIntervalSince(since) > 15 {
            retries = 0
            soundingSince = nil
        }
    }

    /// An interruption or a lost output stopped the engine underneath us.
    public func engineStopped() {
        if isPlaying { pause() }
    }

    /// The audio output was rebuilt: what was loaded is gone.
    public func outputChanged() {
        guard loaded || state == .loading else { return }
        let resume = isPlaying
        tick()
        abandon()
        state = .paused
        if resume { start() }
    }

    private func refill() {
        guard autoplay, filling == nil, queue.repeatMode == .off, queue.upcoming.count < 2,
              let current, current.videoID != nil else { return }
        let heard = Set((queue.history + queue.upcoming + queue.manual).map(\.trackID) + [current.id])
        filling = Task { [weak self, catalog] in
            let more = (try? await catalog.radio(after: current, excluding: heard)) ?? []
            guard let self else { return }
            self.filling = nil
            // Something else was chosen meanwhile: these would not go with it.
            guard self.current?.id == current.id else { return self.refill() }
            guard self.autoplay, self.queue.repeatMode == .off, self.queue.upcoming.count < 2 else { return }
            let queued = Set((self.queue.upcoming + self.queue.manual).map(\.trackID))
            let fresh = more.filter { !queued.contains($0.id) }
            self.remember(fresh)
            self.queue.extend(fresh.map(\.id))
            if self.loaded { self.preloadNext() }
        }
    }

    public func waitForRefill() async { await filling?.value }
    public func waitForLoad() async {
        // a retry replaces the task being waited for
        while state == .loading, let task = loading { await task.value }
    }
}
