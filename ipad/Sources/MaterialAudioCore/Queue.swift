// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public enum RepeatMode: String, Codable, Sendable, CaseIterable { case off, all, one }

public struct QueueItem: Identifiable, Hashable, Sendable {
    public enum Origin: Hashable, Sendable {
        case context(Int)
        case manual
        case appended
        case autoplay
    }

    public let id: Int
    public let trackID: String
    public var origin: Origin

    public var isManual: Bool { origin == .manual }

    public init(id: Int, trackID: String, origin: Origin) {
        self.id = id
        self.trackID = trackID
        self.origin = origin
    }
}

/// Play count and last-played time for Favourites shuffle weighting.
public struct TrackPlayStats: Equatable, Hashable, Sendable {
    public var count: Int
    public var lastPlayedAt: Date?

    public init(count: Int = 0, lastPlayedAt: Date? = nil) {
        self.count = count
        self.lastPlayedAt = lastPlayedAt
    }
}

/// Artist and album metadata for Spread Artists shuffle.
public struct ShuffleTrackInfo: Equatable, Hashable, Sendable {
    public var trackID: String
    public var artist: String
    public var album: String

    public init(trackID: String, artist: String = "", album: String = "") {
        self.trackID = trackID
        self.artist = artist
        self.album = album
    }
}

/// What plays now, what played, and what follows in exact play order.
/// Manually queued songs start ahead of the rest, keep their manual flag even if
/// dragged among ordinary tracks, and are never shuffled into the collection.
public struct PlayQueue: Sendable {
    public private(set) var current: QueueItem?
    public private(set) var history: [QueueItem] = []
    /// Unified upcoming queue in exact play order (manual + context/appended + autoplay).
    public private(set) var upNext: [QueueItem] = []
    private var context: [QueueItem] = []
    /// What was chosen to play, in its own order.
    var chosen: [QueueItem] { context }
    /// How many songs one lap of repeat-all has.
    var lapCount: Int { context.count }
    public private(set) var shuffled = false
    public var repeatMode = RepeatMode.off
    private var nextID = 0
    private var random: UInt64

    /// Manually queued items still in `upNext`, in play order.
    public var manual: [QueueItem] { upNext.filter(\.isManual) }
    /// Non-manual items still in `upNext`, in play order.
    public var upcoming: [QueueItem] { upNext.filter { !$0.isManual } }
    public var manualCount: Int { upNext.reduce(0) { $0 + ($1.isManual ? 1 : 0) } }

    public init(randomSeed: UInt64 = UInt64.random(in: 1 ... .max)) {
        // Scramble small seeds via SplitMix64 so the first xorshift64 output has full 64-bit entropy.
        var z = randomSeed &+ 0x9e37_79b9_7f4a_7c15
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        z ^= z >> 31
        random = z == 0 ? 1 : z
    }

    /// Everything as it was at an earlier launch.
    mutating func takeUp(current: QueueItem, history: [QueueItem], upNext: [QueueItem], context: [QueueItem],
                         shuffled: Bool, repeatMode: RepeatMode) {
        self.current = current
        self.history = history
        self.upNext = upNext
        self.context = context
        self.shuffled = shuffled
        self.repeatMode = repeatMode
        nextID = max(nextID, ([current] + history + upNext + context).map(\.id).max() ?? 0)
    }

    public func isManuallyQueued(_ id: Int) -> Bool {
        upNext.contains { $0.id == id && $0.isManual }
    }

    private mutating func item(_ track: String, _ origin: QueueItem.Origin) -> QueueItem {
        nextID += 1
        return QueueItem(id: nextID, trackID: track, origin: origin)
    }

    private mutating func nextRandom() -> UInt64 {
        // xorshift64: reproducible in tests, plenty for a playlist.
        random ^= random << 13
        random ^= random >> 7
        random ^= random << 17
        return random
    }

    private mutating func nextUnitDouble() -> Double {
        Double(nextRandom() >> 11) / Double(UInt64(1) << 53)
    }

    /// First credited artist (folded), or `"album:<album>"` when uncredited.
    public static func spreadKey(artist: String, album: String) -> String {
        var first = artist
        for separator in [", ", " & ", " feat. ", " ft. ", "、"] {
            if let range = first.range(of: separator, options: .caseInsensitive), range.lowerBound > first.startIndex {
                first = String(first[..<range.lowerBound])
            }
        }
        let cleaned = first.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        return cleaned.isEmpty ? "album:" + album.lowercased() : cleaned
    }

    private mutating func shuffle(
        _ items: [QueueItem],
        mode: ShuffleMode = .random,
        trackInfo: [String: ShuffleTrackInfo] = [:],
        playStats: [String: TrackPlayStats] = [:],
        now: Date = Date()
    ) -> [QueueItem] {
        guard items.count > 1 else { return items }
        var order: [Int]
        switch mode {
        case .random:
            order = Array(items.indices)
            for i in stride(from: order.count - 1, to: 0, by: -1) {
                order.swapAt(i, Int(nextRandom() % UInt64(i + 1)))
            }
        case .favourites:
            let weights = items.map {
                WeightedShuffle.favouriteWeight(playStats[$0.trackID] ?? TrackPlayStats(), now: now)
            }
            order = WeightedShuffle.order(weights) { nextUnitDouble() }
        case .spread:
            var groups: [String: [Int]] = [:]
            var keys: [String] = []
            for (index, entry) in items.enumerated() {
                let info = trackInfo[entry.trackID]
                let key = Self.spreadKey(artist: info?.artist ?? "", album: info?.album ?? "")
                if groups[key] == nil { keys.append(key) }
                groups[key, default: []].append(index)
            }
            var placed: [(position: Double, index: Int)] = []
            placed.reserveCapacity(items.count)
            for key in keys {
                var group = groups[key] ?? []
                for i in stride(from: group.count - 1, to: 0, by: -1) {
                    group.swapAt(i, Int(nextRandom() % UInt64(i + 1)))
                }
                let step = 1.0 / Double(group.count)
                let start = nextUnitDouble() * step
                for (at, index) in group.enumerated() {
                    let nudge = (nextUnitDouble() - 0.5) * 0.2 * step
                    placed.append((start + Double(at) * step + nudge, index))
                }
            }
            placed.sort { $0.position < $1.position }
            order = placed.map(\.index)
        }
        // Never produce the identity permutation for 2+ items.
        return WeightedShuffle.avoidingIdentity(order).map { items[$0] }
    }

    /// Play `tracks` from `start`. Songs queued by hand stay queued right after `current`.
    public mutating func start(
        _ tracks: [String],
        at start: Int,
        shuffle wantShuffle: Bool? = nil,
        mode: ShuffleMode = .random,
        trackInfo: [String: ShuffleTrackInfo] = [:],
        playStats: [String: TrackPlayStats] = [:],
        now: Date = Date()
    ) {
        if let wantShuffle { shuffled = wantShuffle }
        guard !tracks.isEmpty else { return }
        let keptManual = upNext.filter(\.isManual)
        context = []
        for (index, track) in tracks.enumerated() { context.append(item(track, .context(index))) }
        let first = max(0, min(start, tracks.count - 1))
        if let current { history.append(current) }
        current = context[first]
        let rest: [QueueItem]
        if shuffled {
            rest = shuffle(context.filter { $0.id != context[first].id }, mode: mode, trackInfo: trackInfo,
                           playStats: playStats, now: now)
        } else {
            rest = Array(context.dropFirst(first + 1))
        }
        upNext = keptManual + rest
        trimHistory()
    }

    private mutating func trimHistory() {
        if history.count > 200 { history.removeFirst(history.count - 200) }
    }

    /// The next item, made current. `natural` is a song ending by itself,
    /// which repeat-one repeats; a person asking for the next does not.
    /// nil leaves the current song in place: there is nothing further.
    /// One that was never `heard`, as it cannot be played, is no history.
    public mutating func advance(
        natural: Bool,
        heard: Bool = true,
        mode: ShuffleMode = .random,
        trackInfo: [String: ShuffleTrackInfo] = [:],
        playStats: [String: TrackPlayStats] = [:],
        now: Date = Date()
    ) -> QueueItem? {
        if natural && repeatMode == .one { return current }
        if upNext.isEmpty && repeatMode == .all && !context.isEmpty {
            let repeated = shuffled
                ? shuffle(context, mode: mode, trackInfo: trackInfo, playStats: playStats, now: now)
                : context
            for played in repeated {
                upNext.append(item(played.trackID, played.origin))
            }
        }
        guard !upNext.isEmpty else { return nil }
        let next = upNext.removeFirst()
        if heard, let current { history.append(current) }
        current = next
        trimHistory()
        return next
    }

    /// Step back through what played, keeping what was current as the next,
    /// if it was `heard`.
    public mutating func back(heard: Bool = true) -> QueueItem? {
        guard let last = history.popLast() else { return nil }
        if heard, let current { upNext.insert(current, at: 0) }
        current = last
        return last
    }

    public mutating func setShuffle(
        _ on: Bool,
        mode: ShuffleMode = .random,
        trackInfo: [String: ShuffleTrackInfo] = [:],
        playStats: [String: TrackPlayStats] = [:],
        now: Date = Date()
    ) {
        guard on != shuffled else { return }
        shuffled = on
        let keptManual = upNext.filter(\.isManual)
        let extra = upNext.filter { $0.origin == .autoplay }
        let chosen = upNext.filter { !$0.isManual && $0.origin != .autoplay }
        if on {
            upNext = keptManual + shuffle(chosen, mode: mode, trackInfo: trackInfo, playStats: playStats, now: now)
                + extra
            return
        }
        // Back to the chosen order, from where playback has got to.
        var position = -1
        for played in ([current].compactMap { $0 } + history.reversed()) {
            if case let .context(index) = played.origin { position = index; break }
        }
        let appended = chosen.filter { $0.origin == .appended }
        // Songs removed or deleted since have left gaps in the places.
        let rest = context.filter { if case let .context(index) = $0.origin { index > position } else { false } }
        upNext = keptManual + rest + appended + extra
    }

    /// Turns shuffle on (if off) and produces a fresh shuffled order for upcoming non-manual tracks.
    public mutating func reshuffle(
        mode: ShuffleMode = .random,
        trackInfo: [String: ShuffleTrackInfo] = [:],
        playStats: [String: TrackPlayStats] = [:],
        now: Date = Date()
    ) {
        guard current != nil || !upNext.isEmpty || !context.isEmpty else { return }
        shuffled = true
        let keptManual = upNext.filter(\.isManual)
        let extra = upNext.filter { $0.origin == .autoplay }
        let pool: [QueueItem]
        if !context.isEmpty {
            // on a later lap the same place has another ID
            let playing = current?.origin
            let appended = upNext.filter { $0.origin == .appended }
            pool = context.filter { $0.origin != playing } + appended
        } else {
            pool = upNext.filter { !$0.isManual && $0.origin != .autoplay }
        }
        upNext = keptManual + shuffle(pool, mode: mode, trackInfo: trackInfo, playStats: playStats, now: now) + extra
    }

    /// Remove an earlier pending manual or autoplay entry for `track` when re-queued.
    private mutating func dropPendingDuplicate(_ track: String) {
        upNext.removeAll { $0.trackID == track && ($0.origin == .manual || $0.origin == .autoplay) }
    }

    public mutating func playNext(_ track: String) {
        dropPendingDuplicate(track)
        upNext.insert(item(track, .manual), at: 0)
    }

    public mutating func addToQueue(_ track: String) {
        dropPendingDuplicate(track)
        var pos = 0
        while pos < upNext.count && upNext[pos].isManual { pos += 1 }
        upNext.insert(item(track, .manual), at: pos)
    }

    /// Queues after all manual and collection songs, before autoplay suggestions.
    public mutating func playLast(_ track: String) {
        dropPendingDuplicate(track)
        var pos = 0
        while pos < upNext.count && upNext[pos].origin != .autoplay { pos += 1 }
        upNext.insert(item(track, .appended), at: pos)
    }

    public mutating func extend(_ tracks: [String]) {
        for track in tracks { upNext.append(item(track, .autoplay)) }
    }

    public mutating func discardAutoplay() {
        upNext.removeAll { $0.origin == .autoplay }
    }

    public mutating func remove(_ id: Int) {
        guard let index = upNext.firstIndex(where: { $0.id == id }) else { return }
        let removed = upNext.remove(at: index)
        // It must not return with the chosen order or the next lap.
        if case .context = removed.origin { context.removeAll { $0.origin == removed.origin } }
    }

    public func canMove(_ id: Int, by delta: Int) -> Bool {
        guard delta == -1 || delta == 1,
              let index = upNext.firstIndex(where: { $0.id == id }) else { return false }
        return upNext.indices.contains(index + delta)
    }

    public mutating func move(_ id: Int, by delta: Int) {
        guard canMove(id, by: delta),
              let index = upNext.firstIndex(where: { $0.id == id }) else { return }
        if upNext[index].origin == .autoplay { upNext[index].origin = .appended }
        upNext.swapAt(index, index + delta)
    }

    public func canMove(_ id: Int, to target: Int) -> Bool {
        guard target >= 0, !upNext.isEmpty,
              let index = upNext.firstIndex(where: { $0.id == id }) else { return false }
        let clamped = min(target, upNext.count - 1)
        return clamped != index
    }

    public mutating func move(_ id: Int, to target: Int) {
        guard canMove(id, to: target),
              let index = upNext.firstIndex(where: { $0.id == id }) else { return }
        let clamped = min(max(target, 0), upNext.count - 1)
        var entry = upNext.remove(at: index)
        if entry.origin == .autoplay { entry.origin = .appended }
        upNext.insert(entry, at: clamped)
    }

    public mutating func moveManual(from source: IndexSet, to destination: Int) {
        let positions = upNext.indices.filter { upNext[$0].isManual }
        var list = positions.map { upNext[$0] }
        Self.move(&list, source, destination)
        for (slot, index) in positions.enumerated() { upNext[index] = list[slot] }
    }

    public mutating func moveUpcoming(from source: IndexSet, to destination: Int) {
        let positions = upNext.indices.filter { !upNext[$0].isManual }
        var list = positions.map { upNext[$0] }
        Self.move(&list, source, destination)
        for (slot, index) in positions.enumerated() { upNext[index] = list[slot] }
    }

    private static func move(_ list: inout [QueueItem], _ source: IndexSet, _ destination: Int) {
        let valid = source.filter { list.indices.contains($0) }
        guard !valid.isEmpty, (0 ... list.count).contains(destination) else { return }
        let moved = valid.map { list[$0] }
        let before = valid.filter { $0 < destination }.count
        for index in valid.reversed() { list.remove(at: index) }
        list.insert(contentsOf: moved, at: destination - before)
    }

    public mutating func clearManual() {
        upNext.removeAll { $0.isManual }
    }

    /// Play a queued item now. Jumping to a non-manual song skips earlier non-manual items
    /// into history while preserving pending manual requests ahead of what follows.
    public mutating func jump(to id: Int) -> QueueItem? {
        guard let index = upNext.firstIndex(where: { $0.id == id }) else { return nil }
        let target = upNext[index]
        if target.isManual {
            if let current { history.append(current) }
            let earlierNonManual = upNext[..<index].filter { !$0.isManual }
            history.append(contentsOf: earlierNonManual)
            upNext.removeFirst(index + 1)
            current = target
        } else {
            let keptManual = upNext.filter(\.isManual)
            let skipped = upNext[..<index].filter { !$0.isManual }
            let after = upNext[(index + 1)...].filter { !$0.isManual }
            if let current { history.append(current) }
            history.append(contentsOf: skipped)
            upNext = keptManual + after
            current = target
        }
        trimHistory()
        return current
    }

    /// Forget a song that no longer exists (a deleted file).
    public mutating func purge(_ track: String) {
        history.removeAll { $0.trackID == track }
        upNext.removeAll { $0.trackID == track }
        context.removeAll { $0.trackID == track }
        if current?.trackID == track { current = nil }
    }
}
