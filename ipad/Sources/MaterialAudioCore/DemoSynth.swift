// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Renders a demonstration song: a soft chord bed with a plucked melody,
/// decided entirely by the seed.
public enum DemoSynth {
    public static func samples(seed: UInt64, durationMs: Int, rate: Int) -> [Int16] {
        let count = max(0, durationMs) * rate / 1000
        var out = [Int16](repeating: 0, count: count)
        guard count > 0 else { return out }
        let roots = [48, 50, 53, 55, 57]
        let root = roots[Int(seed % UInt64(roots.count))]
        let progression = (seed >> 8) % 2 == 0 ? [0, 9, 5, 7] : [0, 5, 9, 7]
        let scale = [0, 2, 4, 7, 9, 12, 14, 16]
        let beat = 60.0 / Double(84 + Int((seed >> 16) % 36))
        let fade = Double(rate) * 1.5
        func frequency(_ note: Int) -> Double { 440 * pow(2, Double(note - 69) / 12) }
        for i in 0 ..< count {
            let t = Double(i) / Double(rate)
            let step = Int(t / beat)
            let chord = root + progression[step / 4 % 4]
            let minor = progression[step / 4 % 4] == 9
            let tau = 2 * Double.pi * t
            var pad = sin(tau * frequency(chord)) + sin(tau * frequency(chord + (minor ? 3 : 4)))
            pad += sin(tau * frequency(chord + 7))
            let note = root + 12 + scale[Int((seed >> (UInt64(step % 13) * 4)) &+ UInt64(step / 8)) % scale.count]
            let into = t - Double(step) * beat
            let pluck = sin(tau * frequency(note)) * exp(-into * 6)
            let envelope = min(1, Double(i) / fade, Double(count - i) / fade)
            out[i] = Int16(max(-1, min(1, (pad * 0.07 + pluck * 0.22) * envelope)) * 32_000)
        }
        return out
    }

    /// A RIFF/WAVE file of 16-bit mono samples.
    public static func wave(_ samples: [Int16], rate: Int) -> Data {
        var data = Data()
        data.reserveCapacity(44 + samples.count * 2)
        func text(_ value: String) { data.append(contentsOf: value.utf8) }
        func u32(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ value: Int) { withUnsafeBytes(of: UInt16(value).littleEndian) { data.append(contentsOf: $0) } }
        text("RIFF"); u32(36 + samples.count * 2); text("WAVE")
        text("fmt "); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        text("data"); u32(samples.count * 2)
        data.append(littleEndian(samples))
        return data
    }

    public static func littleEndian(_ samples: [Int16]) -> Data {
        samples.map(\.littleEndian).withUnsafeBytes { Data($0) }
    }
}
