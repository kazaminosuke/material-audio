// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public enum RepeatMode: String, Codable, Sendable, CaseIterable { case off, all, one }

public struct QueueItem: Identifiable, Hashable, Sendable {
    public enum Origin: Hashable, Sendable { case context(Int), manual, autoplay }
    public let id: Int
    public let trackID: String
    public var origin: Origin
}

/// What plays now, what played, what was asked for by hand and what follows.
/// Songs asked for by hand go before the rest of what was chosen, and are
/// untouched by shuffle.
public struct PlayQueue: Sendable {
    public private(set) var current: QueueItem?
    public private(set) var history: [QueueItem] = []
    public private(set) var manual: [QueueItem] = []
    public private(set) var upcoming: [QueueItem] = []
    private var context: [QueueItem] = []
    public private(set) var shuffled = false
    public var repeatMode = RepeatMode.off
    private var nextID = 0
    private var random: UInt64

    public init(randomSeed: UInt64 = UInt64.random(in: 1 ... .max)) {
        random = randomSeed | 1
    }

    private mutating func item(_ track: String, _ origin: QueueItem.Origin) -> QueueItem {
        nextID += 1
        return QueueItem(id: nextID, trackID: track, origin: origin)
    }

    private mutating func shuffle(_ items: [QueueItem]) -> [QueueItem] {
        var out = items
        for i in stride(from: out.count - 1, to: 0, by: -1) {
            // xorshift64: reproducible in tests, plenty for a playlist.
            random ^= random << 13
            random ^= random >> 7
            random ^= random << 17
            out.swapAt(i, Int(random % UInt64(i + 1)))
        }
        return out
    }

    /// Play `tracks` from `start`. Songs queued by hand stay queued.
    public mutating func start(_ tracks: [String], at start: Int, shuffle wantShuffle: Bool? = nil) {
        if let wantShuffle { shuffled = wantShuffle }
        guard !tracks.isEmpty else { return }
        context = []
        for (index, track) in tracks.enumerated() { context.append(item(track, .context(index))) }
        let first = max(0, min(start, tracks.count - 1))
        if let current { history.append(current) }
        current = context[first]
        if shuffled {
            upcoming = shuffle(context.filter { $0.id != context[first].id })
        } else {
            upcoming = Array(context.dropFirst(first + 1))
        }
        trimHistory()
    }

    private mutating func trimHistory() {
        if history.count > 200 { history.removeFirst(history.count - 200) }
    }

    /// The next item, made current. `natural` is a song ending by itself,
    /// which repeat-one repeats; a person asking for the next does not.
    /// nil leaves the current song in place: there is nothing further.
    public mutating func advance(natural: Bool) -> QueueItem? {
        if natural && repeatMode == .one { return current }
        if manual.isEmpty && upcoming.isEmpty && repeatMode == .all && !context.isEmpty {
            // new items: the same songs are still in the history, and going
            // back brings those into this list
            for played in shuffled ? shuffle(context) : context {
                upcoming.append(item(played.trackID, played.origin))
            }
        }
        let next: QueueItem
        if !manual.isEmpty {
            next = manual.removeFirst()
        } else if !upcoming.isEmpty {
            next = upcoming.removeFirst()
        } else {
            return nil
        }
        if let current { history.append(current) }
        current = next
        trimHistory()
        return next
    }

    /// Step back through what played, keeping what was current as the next.
    public mutating func back() -> QueueItem? {
        guard let last = history.popLast() else { return nil }
        if let current {
            if current.origin == .manual { manual.insert(current, at: 0) } else { upcoming.insert(current, at: 0) }
        }
        current = last
        return last
    }

    public mutating func setShuffle(_ on: Bool) {
        guard on != shuffled else { return }
        shuffled = on
        let extra = upcoming.filter { $0.origin == .autoplay }
        let chosen = upcoming.filter { $0.origin != .autoplay }
        if on {
            upcoming = shuffle(chosen) + extra
            return
        }
        // Back to the chosen order, from where playback has got to.
        var position = -1
        for played in ([current].compactMap { $0 } + history.reversed()) {
            if case let .context(index) = played.origin { position = index; break }
        }
        upcoming = context.dropFirst(position + 1) + extra
    }

    public mutating func playNext(_ track: String) { manual.insert(item(track, .manual), at: 0) }
    public mutating func addToQueue(_ track: String) { manual.append(item(track, .manual)) }

    public mutating func extend(_ tracks: [String]) {
        for track in tracks { upcoming.append(item(track, .autoplay)) }
    }

    public mutating func remove(_ id: Int) {
        manual.removeAll { $0.id == id }
        upcoming.removeAll { $0.id == id }
    }

    public mutating func moveManual(from source: IndexSet, to destination: Int) {
        move(&manual, source, destination)
    }

    public mutating func moveUpcoming(from source: IndexSet, to destination: Int) {
        move(&upcoming, source, destination)
    }

    private func move(_ list: inout [QueueItem], _ source: IndexSet, _ destination: Int) {
        let valid = source.filter { list.indices.contains($0) }
        guard !valid.isEmpty, (0...list.count).contains(destination) else { return }
        let moved = valid.map { list[$0] }
        let before = valid.filter { $0 < destination }.count
        for index in valid.reversed() { list.remove(at: index) }
        list.insert(contentsOf: moved, at: destination - before)
    }

    public mutating func clearManual() { manual = [] }

    /// Play a queued item now; what was before it in its list is skipped.
    public mutating func jump(to id: Int) -> QueueItem? {
        if let i = manual.firstIndex(where: { $0.id == id }) {
            let target = manual[i]
            manual.removeFirst(i + 1)
            if let current { history.append(current) }
            current = target
        } else if let i = upcoming.firstIndex(where: { $0.id == id }) {
            let target = upcoming[i]
            history.append(contentsOf: [current].compactMap { $0 })
            history.append(contentsOf: upcoming.prefix(i))
            upcoming.removeFirst(i + 1)
            current = target
        } else {
            return nil
        }
        trimHistory()
        return current
    }

    /// Forget a song that no longer exists (a deleted file).
    public mutating func purge(_ track: String) {
        history.removeAll { $0.trackID == track }
        manual.removeAll { $0.trackID == track }
        upcoming.removeAll { $0.trackID == track }
        context.removeAll { $0.trackID == track }
        if current?.trackID == track { current = nil }
    }
}
