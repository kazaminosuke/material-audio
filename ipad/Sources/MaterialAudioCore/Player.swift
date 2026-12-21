// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// One audio output. `onEnd` is called once, when the loaded song has played
/// to its end; never after another load or stop.
@MainActor
public protocol PlaybackEngine: AnyObject {
    func load(_ track: Track, onEnd: @escaping () -> Void) throws
    func play() throws
    func pause()
    func seek(ms: Int)
    func stop()
    var positionMs: Int { get }
}

/// The playback state machine: the queue and the engine, kept agreeing.
@MainActor
@Observable
public final class PlayerModel {
    public enum State: Equatable, Sendable { case idle, playing, paused, failed }

    public private(set) var state = State.idle
    public private(set) var current: Track?
    public private(set) var positionMs = 0
    public private(set) var queue: PlayQueue
    /// Go on with similar songs when everything chosen has played.
    public var autoplay = true { didSet { if autoplay { refill() } } }

    @ObservationIgnored private let engine: PlaybackEngine
    @ObservationIgnored private let catalog: CatalogService
    @ObservationIgnored private let resolve: (String) -> Track?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var filling: Task<Void, Never>?
    @ObservationIgnored public var willStartAudio: () -> Void = {}
    @ObservationIgnored public var didChangeTrack: () -> Void = {}

    public init(engine: PlaybackEngine, catalog: CatalogService, queue: PlayQueue = PlayQueue(),
                resolve: @escaping (String) -> Track?) {
        self.engine = engine
        self.catalog = catalog
        self.queue = queue
        self.resolve = resolve
    }

    public var durationMs: Int { current?.durationMs ?? 0 }
    public var isPlaying: Bool { state == .playing }

    public func play(_ tracks: [Track], at index: Int = 0, shuffle: Bool? = nil) {
        guard !tracks.isEmpty else { return }
        failures = 0
        queue.start(tracks.map(\.id), at: index, shuffle: shuffle)
        loadCurrent(autoplaying: true)
    }

    private func loadCurrent(autoplaying: Bool) {
        generation += 1
        let ticket = generation
        positionMs = 0
        guard let item = queue.current, let track = resolve(item.trackID) else {
            engine.stop()
            current = nil
            state = .idle
            didChangeTrack()
            return
        }
        current = track
        didChangeTrack()
        do {
            try engine.load(track) { [weak self] in
                guard let self, self.generation == ticket else { return }
                self.ended()
            }
            if autoplaying {
                willStartAudio()
                try engine.play()
                state = .playing
            } else {
                state = .paused
            }
            failures = 0
        } catch {
            state = .failed
            failures += 1
            // Skip past a song that cannot be read, but never round and round.
            if autoplaying && failures < 3 && queue.advance(natural: false) != nil {
                loadCurrent(autoplaying: true)
                return
            }
        }
        refill()
    }

    private func ended() {
        if queue.advance(natural: true) != nil {
            loadCurrent(autoplaying: true)
        } else {
            engine.pause()
            engine.seek(ms: 0)
            positionMs = 0
            state = .paused
        }
    }

    public func toggle() {
        switch state {
        case .playing: pause()
        case .paused: resume()
        case .failed: loadCurrent(autoplaying: true)
        case .idle: break
        }
    }

    public func pause() {
        guard state == .playing else { return }
        tick()
        engine.pause()
        state = .paused
    }

    public func resume() {
        guard state == .paused else { return }
        willStartAudio()
        do {
            try engine.play()
            state = .playing
        } catch {
            state = .failed
        }
    }

    public func seek(ms: Int) {
        guard current != nil, state != .failed else { return }
        positionMs = max(0, min(ms, durationMs))
        engine.seek(ms: positionMs)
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

    public func setShuffle(_ on: Bool) { queue.setShuffle(on) }

    public func cycleRepeat() {
        let modes = RepeatMode.allCases
        queue.repeatMode = modes[(modes.firstIndex(of: queue.repeatMode)! + 1) % modes.count]
    }

    public func playNext(_ track: Track) { enqueue { $0.playNext(track.id) } }
    public func addToQueue(_ track: Track) { enqueue { $0.addToQueue(track.id) } }

    private func enqueue(_ change: (inout PlayQueue) -> Void) {
        change(&queue)
        // Nothing playing: what was asked for starts, paused until pressed.
        if current == nil && queue.advance(natural: false) != nil { loadCurrent(autoplaying: false) }
    }

    public func jump(to id: Int) {
        if queue.jump(to: id) != nil {
            failures = 0
            loadCurrent(autoplaying: true)
        }
    }

    public func remove(_ id: Int) { queue.remove(id); refill() }
    public func moveManual(from: IndexSet, to: Int) { queue.moveManual(from: from, to: to) }
    public func moveUpcoming(from: IndexSet, to: Int) { queue.moveUpcoming(from: from, to: to) }
    public func clearManual() { queue.clearManual() }

    public func purge(_ track: String) {
        let wasCurrent = current?.id == track
        queue.purge(track)
        guard wasCurrent else { return }
        _ = queue.advance(natural: false)
        loadCurrent(autoplaying: false)
    }

    public func tick() {
        guard state == .playing || state == .paused else { return }
        positionMs = max(0, min(engine.positionMs, durationMs))
    }

    /// An interruption or a lost output stopped the engine underneath us.
    public func engineStopped() {
        if state == .playing { pause() }
    }

    private func refill() {
        guard autoplay, filling == nil, queue.repeatMode == .off, queue.upcoming.count < 2,
              let current else { return }
        let heard = Set((queue.history + queue.upcoming + queue.manual).map(\.trackID) + [current.id])
        filling = Task { [weak self, catalog] in
            let more = (try? await catalog.radio(after: current, excluding: heard)) ?? []
            guard let self else { return }
            self.filling = nil
            if self.autoplay && self.queue.upcoming.count < 2 { self.queue.extend(more.map(\.id)) }
        }
    }

    public func waitForRefill() async { await filling?.value }
}
