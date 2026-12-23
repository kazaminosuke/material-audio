// SPDX-License-Identifier: GPL-3.0-only
//
// Ported from MusicBeatSP, app/src/main/java/com/music/bitchord/playback/QueueShuffle.kt
// (`weightedShuffle`, `weightedScore`, `avoidIdentityShuffle`), revision
// 913376cadf35a66475d32f8af725bb85998a76f7, https://github.com/Kdroidwin/MusicBeatSP
// Copyright (C) MusicBeatSP contributors (Kdroidwin). Licensed under the GNU
// General Public License, version 3 only.
//
// Changed for Swiftify on 2026-12-10: rewritten in C++ over Swiftify's play
// counts (src/playback/WeightedShuffle.cpp). Changed on 2026-12-23: that
// rewritten in Swift, with the random numbers given by the caller.
import Foundation

enum WeightedShuffle {
    static func favouriteWeight(_ plays: TrackPlayStats, now: Date) -> Double {
        let frequency = min(1.4, log(Double(max(0, plays.count)) + 1) * 0.35)
        var recency = 0.0
        if let last = plays.lastPlayedAt {
            let age = max(0, now.timeIntervalSince(last))
            recency = 0.75 * exp(-age / (30 * 24 * 60 * 60))
        }
        return 1 + frequency + recency
    }

    /// The indices of `weights`, heavy ones likely first. `unit` gives numbers from 0 up to 1.
    static func order(_ weights: [Double], unit: () -> Double) -> [Int] {
        var keys: [(key: Double, index: Int)] = []
        keys.reserveCapacity(weights.count)
        for (index, weight) in weights.enumerated() {
            keys.append((-log(max(unit(), 1e-12)) / max(weight, 0.01), index))
        }
        keys.sort { $0.key < $1.key }
        return keys.map(\.index)
    }

    /// An order that changes nothing is turned by one.
    static func avoidingIdentity(_ order: [Int]) -> [Int] {
        guard order.count > 1, order.enumerated().allSatisfy({ $0.offset == $0.element }) else { return order }
        return Array(order.dropFirst()) + [order[0]]
    }
}
