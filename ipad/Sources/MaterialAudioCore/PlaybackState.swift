// SPDX-License-Identifier: GPL-3.0-or-later
// What played last, kept for the next launch (src/playback/PlaybackState.cpp).
import Foundation

extension PlayQueue {
    /// The queue as it is kept on disk: the songs by ID, each with its place.
    struct Saved: Codable, Equatable {
        struct Item: Codable, Equatable {
            var id: Int
            var track: String
            /// where it was in what was chosen, or -1 queued by hand,
            /// -2 played last, -3 found by autoplay
            var place: Int

            init(_ item: QueueItem) {
                id = item.id
                track = item.trackID
                place = switch item.origin {
                case let .context(index): index
                case .manual: -1
                case .appended: -2
                case .autoplay: -3
                }
            }

            var item: QueueItem? {
                let origin: QueueItem.Origin
                switch place {
                case 0...: origin = .context(place)
                case -1: origin = .manual
                case -2: origin = .appended
                case -3: origin = .autoplay
                default: return nil
                }
                return QueueItem(id: id, trackID: track, origin: origin)
            }
        }

        var current: Item
        var history: [Item]
        var upNext: [Item]
        var context: [Item]
        var shuffled: Bool
        var repeatMode: RepeatMode

        var trackIDs: Set<String> { Set(([current] + history + upNext + context).map(\.track)) }
    }

    static let savedLimit = 2000
    private static let savedHistory = 100

    /// nil with nothing playing. Of a list beyond all measure, what is around
    /// the current song.
    var saved: Saved? {
        guard let current else { return nil }
        var kept = chosen[...]
        if kept.count > Self.savedLimit {
            var place = 0
            for played in [current] + history.reversed() {
                if case let .context(index) = played.origin { place = index; break }
            }
            let around = kept.firstIndex { if case let .context(index) = $0.origin { index >= place } else { false } } ?? 0
            let from = min(max(0, around - Self.savedLimit / 2), kept.count - Self.savedLimit)
            kept = kept[from ..< from + Self.savedLimit]
        }
        return Saved(current: Saved.Item(current), history: history.suffix(Self.savedHistory).map(Saved.Item.init),
                     upNext: upNext.prefix(Self.savedLimit).map(Saved.Item.init), context: kept.map(Saved.Item.init),
                     shuffled: shuffled, repeatMode: repeatMode)
    }

    /// Takes up what was kept, less the songs nothing is known of. False where
    /// the current one is among them.
    mutating func restore(_ saved: Saved, known: Set<String>) -> Bool {
        let lists = [saved.history, saved.upNext, saved.context]
        guard lists.allSatisfy({ $0.count <= Self.savedLimit }), known.contains(saved.current.track),
              let current = saved.current.item else { return false }
        func items(_ list: [Saved.Item]) -> [QueueItem] {
            list.compactMap { known.contains($0.track) ? $0.item : nil }
        }
        takeUp(current: current, history: items(saved.history), upNext: items(saved.upNext), context: items(saved.context),
               shuffled: saved.shuffled, repeatMode: saved.repeatMode)
        return true
    }
}

/// The queue and its songs, written when they change.
struct PlaybackState: Codable {
    static let version = 1
    static let maximumBytes = 4 * 1024 * 1024

    var version = Self.version
    var queue: PlayQueue.Saved
    var tracks: [Track]
    var collection: String?
    var collectionName: String

    static func load(from url: URL) -> PlaybackState? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size <= maximumBytes,
              let state = loadJSON(PlaybackState.self, from: url), state.version == version else { return nil }
        return state
    }
}

/// How far the current song is, written every few seconds. It belongs to one
/// occurrence of a song, and says nothing of another.
struct PlaybackPosition: Codable, Equatable {
    var item: Int
    var track: String
    var positionMs: Int
    var durationMs: Int
}
