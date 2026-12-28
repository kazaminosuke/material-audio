// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Colours taken from a cover, and how much of the cover each stands for
/// (fractions summing to 1; a colour derived to fill out the set stands for none).
public struct WeightedPalette: Hashable, Sendable {
    public var colors: [ColorValue]
    public var weights: [Double]
}

/// Five colours for the backdrop, the bars and the glows. The lead colour is
/// what the cover is mostly made of; the rest are the strongest colours unlike
/// everything already picked (src/artwork/ArtworkPalette.cpp).
public enum ArtworkPalette {
    public static let count = 5
    /// the longer side of the thumbnail the PC app takes them from
    public static let thumbnailPixels = 128
    // fine enough that a small, vivid detail survives as its own colour
    private static let gridSize = 32
    private static let minimumSeparation = 0.14

    private struct Pixel {
        var red = 0.0
        var green = 0.0
        var blue = 0.0

        var key: Int {
            Int((red * 5).rounded(.down)) << 16 | Int((green * 5).rounded(.down)) << 8 | Int((blue * 5).rounded(.down))
        }

        func score(chromaWeight: Double) -> Double {
            let luminance = red * 0.2126 + green * 0.7152 + blue * 0.0722
            let chroma = max(red, green, blue) - min(red, green, blue)
            let balancedExposure = max(0.15, 1 - abs(luminance - 0.55) * 1.6)
            return (0.3 + chroma * chromaWeight) * (0.45 + balancedExposure)
        }

        var clamped: Pixel {
            Pixel(red: min(max(red, 0), 1), green: min(max(green, 0), 1), blue: min(max(blue, 0), 1))
        }

        func mixed(with other: Pixel, _ amount: Double) -> Pixel {
            let t = min(max(amount, 0), 1)
            return Pixel(red: red + (other.red - red) * t, green: green + (other.green - green) * t,
                         blue: blue + (other.blue - blue) * t)
        }

        var adjustedForDisplay: Pixel {
            let base = clamped.color
            let (h, rawS, rawL) = base.hsl
            let isYellowGreen = h >= 45 && h <= 115

            var s = rawS
            var l = rawL
            if rawS < 0.06 {
                // Keep monochrome/neutral covers genuinely neutral without injecting false tint.
                l = min(max(rawL, 0.32), 0.78)
            } else {
                // Soft-compress vivid/neon saturation while gently preserving muted artwork hues.
                let maxS = isYellowGreen ? 0.68 : 0.78
                if rawS <= 0.58 {
                    s = min(0.58, rawS * 1.06)
                } else {
                    s = min(maxS, 0.58 + (rawS - 0.58) * ((maxS - 0.58) / 0.42))
                }
                let minL = isYellowGreen ? 0.40 : 0.34
                l = min(max(rawL, minL), 0.74)
            }

            // Guard Rec. 709 luminance so deep blues don't turn black-muddy and bright yellows don't wash out.
            var candidate = ColorValue(hue: h, saturation: s, lightness: l)
            let luma = candidate.luminance709
            if luma < 0.20 {
                l = min(0.56, l + (0.20 - luma) * 0.9)
                candidate = ColorValue(hue: h, saturation: s, lightness: l)
            } else if luma > 0.78 {
                l = max(0.42, l - (luma - 0.78) * 0.85)
                candidate = ColorValue(hue: h, saturation: s, lightness: l)
            }

            return Pixel(
                red: Double(candidate.red) / 65535.0,
                green: Double(candidate.green) / 65535.0,
                blue: Double(candidate.blue) / 65535.0
            ).clamped
        }

        func distance(to other: Pixel) -> Double {
            let r = red - other.red, g = green - other.green, b = blue - other.blue
            return ((r * r + g * g + b * b) / 3).squareRoot()
        }

        var color: ColorValue { ColorValue(red: Float(red), green: Float(green), blue: Float(blue)) }
    }

    private struct Bucket {
        var count = 0
        var red = 0.0
        var green = 0.0
        var blue = 0.0

        mutating func add(_ pixel: Pixel) {
            count += 1
            red += pixel.red
            green += pixel.green
            blue += pixel.blue
        }

        var average: Pixel {
            let divisor = Double(max(count, 1))
            return Pixel(red: red / divisor, green: green / divisor, blue: blue / divisor)
        }
    }

    private struct Candidate {
        var pixel: Pixel
        var key: Int
        var prominence: Double
        var score: Double

        /// How far it sits from the nearest colour already chosen, so a strong
        /// near-duplicate loses to a weaker, genuinely different one.
        func diversity(from picked: [Pixel]) -> Double {
            score * (0.35 + (picked.map { $0.distance(to: pixel) }.min() ?? 0) * 2.8)
        }
    }

    /// The palette of a cover's thumbnail: premultiplied RGBA, 8 bits a
    /// channel, row after row.
    public static func extract(rgba: [UInt8], width: Int, height: Int) -> WeightedPalette? {
        guard width > 0, height > 0, rgba.count >= width * height * 4 else { return nil }
        let grid = scaled(rgba, width: width, height: height)
        var buckets: [Int: Bucket] = [:]
        var samples: [Pixel] = []
        samples.reserveCapacity(gridSize * gridSize)
        for index in stride(from: 0, to: grid.count, by: 4) where grid[index + 3] > 127 {
            let pixel = Pixel(red: Double(grid[index]) / 255, green: Double(grid[index + 1]) / 255,
                              blue: Double(grid[index + 2]) / 255)
            buckets[pixel.key, default: Bucket()].add(pixel)
            samples.append(pixel)
        }
        guard !buckets.isEmpty else { return nil }

        // area counts with diminishing returns for the rest of the set, so a
        // large muted field cannot outweigh every accent on size alone
        let candidates = buckets.map { key, bucket -> Candidate in
            let pixel = bucket.average, count = Double(bucket.count)
            return Candidate(pixel: pixel, key: key, prominence: pixel.score(chromaWeight: 1.7) * count,
                             score: pixel.score(chromaWeight: 3) * count.squareRoot())
        }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.key < $1.key }
        // the lead colour is what the cover is mostly made of, so a small vivid
        // accent must not take its place
        guard let primary = candidates.max(by: { $0.prominence < $1.prominence }) else { return nil }
        var picked = [primary.pixel]
        // farthest-point selection: each pick is the strongest candidate that is
        // also unlike everything already chosen
        while picked.count < count {
            var next: Candidate?
            var best = -1.0
            for candidate in candidates
            where picked.allSatisfy({ $0.distance(to: candidate.pixel) >= minimumSeparation }) {
                let score = candidate.diversity(from: picked)
                if next == nil || score > best {
                    next = candidate
                    best = score
                }
            }
            guard let next else { break }
            picked.append(next.pixel)
        }

        // every sample counts toward the pick nearest it, which keeps a mostly
        // white cover reading as mostly white rather than as its one red accent
        var shares = [Double](repeating: 0, count: picked.count)
        for sample in samples {
            var nearest = 0
            for index in picked.indices.dropFirst()
            where picked[index].distance(to: sample) < picked[nearest].distance(to: sample) { nearest = index }
            shares[nearest] += 1
        }
        let total = max(shares.reduce(0, +), 1)

        // artwork that genuinely holds few colours still needs a full set, so
        // the remainder is derived from what was found rather than invented
        var palette = picked.map(\.adjustedForDisplay)
        var tint = 0.28
        while palette.count < count {
            let source = palette[palette.count % picked.count]
            let blend = palette.count % 2 == 0 ? Pixel(red: 1, green: 1, blue: 1) : Pixel()
            palette.append(source.mixed(with: blend, tint).adjustedForDisplay)
            tint = min(0.55, tint + 0.12)
        }
        return WeightedPalette(colors: palette.map(\.color),
                               weights: shares.map { $0 / total } + Array(repeating: 0, count: count - shares.count))
    }

    /// The thumbnail averaged down to the grid, in the 14-bit fixed point Qt's
    /// smooth scaling works in, so the averages come out as they do on the PC.
    static func scaled(_ pixels: [UInt8], width: Int, height: Int) -> [UInt8] {
        struct Step { var from: Int; var first: Int; var each: Int }
        func steps(_ side: Int) -> [Step] {
            guard side > gridSize else {
                return (0 ..< gridSize).map { Step(from: $0 * side / gridSize, first: 1 << 14, each: 1 << 14) }
            }
            let increment = side << 16 / gridSize
            let each = (gridSize << 14 + side - 1) / side
            return (0 ..< gridSize).map { index in
                let at = index * increment
                return Step(from: at >> 16, first: ((0x10000 - at & 0xffff) * each) >> 16, each: each)
            }
        }
        /// how much of each of `side` pixels from `step.from` on goes into one new pixel
        func shares(_ step: Step) -> [Int] {
            var shares = [step.first]
            var left = 1 << 14 - step.first
            while left > step.each {
                shares.append(step.each)
                left -= step.each
            }
            if left > 0 { shares.append(left) }
            return shares
        }
        let columns = steps(width).map { ($0.from, shares($0)) }
        let rows = steps(height).map { ($0.from, shares($0)) }
        var result = [UInt8](repeating: 0, count: gridSize * gridSize * 4)
        for (y, row) in rows.enumerated() {
            for (x, column) in columns.enumerated() {
                for channel in 0 ..< 4 {
                    var sum = 0
                    for (down, rowShare) in row.1.enumerated() {
                        let line = min(row.0 + down, height - 1) * width
                        var across = 0
                        for (right, share) in column.1.enumerated() {
                            across += Int(pixels[(line + min(column.0 + right, width - 1)) * 4 + channel]) * share
                        }
                        sum += (across >> 4) * rowShare
                    }
                    result[(y * gridSize + x) * 4 + channel] = UInt8(min(sum >> 24, 255))
                }
            }
        }
        return result
    }
}
