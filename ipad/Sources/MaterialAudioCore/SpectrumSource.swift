// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The analyser's 48 bands as every visualizer on the screen reads them, and
/// the clock of the pulse shown while a song loads (src/render/SpectrumSource).
/// Views ask it as they draw; it has no timer of its own.
@MainActor
final class SpectrumSource {
    static let shared = SpectrumSource()
    static let bands = 48
    /// A pass of the loading pulse and the rest after it: 1.25 s of sweep and a
    /// short wait for bars, a quicker run down a ring's sides and a longer one.
    static let loadingCycle = 1.6

    private(set) var levels = [Float](repeating: 0, count: bands)
    private var polledAt = -Double.infinity
    private var loadingSince: Double?

    /// Takes the bands as they are at `time`. However many views draw a frame,
    /// the analyser is asked once for it.
    func poll(at time: Double, read: () -> [Float]) {
        guard abs(time - polledAt) > 0.004 else { return }
        polledAt = time
        publish(read())
    }

    /// Takes a new set of bands, made sane.
    func publish(_ next: [Float]) {
        for band in 0 ..< Self.bands {
            let raw = band < next.count ? next[band] : 0
            levels[band] = raw.isFinite ? min(max(raw, 0), 1) : 0
        }
    }

    /// How far the loading pulse is through its cycle, 0 to 1; nil while nothing
    /// loads.
    func loadingPhase(at time: Double, loading: Bool) -> Float? {
        guard loading else { loadingSince = nil; return nil }
        let start = loadingSince ?? time
        loadingSince = start
        return Float(max(0, time - start).truncatingRemainder(dividingBy: Self.loadingCycle) / Self.loadingCycle)
    }

    /// Means of the bands over the backdrop's five ranges: sub-bass, bass, upper
    /// bass, vocal and lead.
    var energies: [Float] {
        [(0, 4), (4, 9), (9, 15), (15, 32), (32, 46)].map { from, to in
            levels[from ..< to].reduce(0, +) / Float(to - from)
        }
    }
}
