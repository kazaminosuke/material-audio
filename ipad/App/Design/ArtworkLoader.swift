// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import SwiftUI
#if canImport(UIKit)
import ImageIO
import UIKit
#endif

#if canImport(UIKit)
/// Decoded & cached cover art loader, palette extractor, and procedural record
/// sleeve fallback matching `src/artwork/ArtworkCache.cpp`, `ArtworkColors.cpp`,
/// and `PlaylistCovers.cpp`.
@MainActor
final class ArtworkLoader {
    static let shared = ArtworkLoader()

    private let session: URLSession
    private let encodedCache = NSCache<NSString, NSData>()
    private let decodedCache = NSCache<NSString, UIImage>()
    private var decodedKeysByURL: [String: Set<String>] = [:]
    private let fallbackCache = NSCache<NSString, UIImage>()
    private var paletteCache: [String: WeightedPalette] = [:]
    private var paletteOrder: [String] = []
    private var logoMetricsCache: [String: ArtistLogoMetrics] = [:]
    private var logoMetricsOrder: [String] = []
    private var pendingImages: [String: Task<UIImage?, Never>] = [:]
    private var pendingData: [String: Task<Data?, Never>] = [:]
    private var pendingPalettes: [String: Task<WeightedPalette?, Never>] = [:]
    private var pendingLogoMetrics: [String: Task<ArtistLogoMetrics?, Never>] = [:]

    private var savedCovers: [String: String] = [:]
    private var savedPictures: [String: String] = [:]

    private static let maxRemoteBytes = 8 * 1024 * 1024

    private init() {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(
            memoryCapacity: 8 * 1024 * 1024,
            diskCapacity: 200 * 1024 * 1024,
            diskPath: "artwork"
        )
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        config.httpMaximumConnectionsPerHost = 6
        self.session = URLSession(configuration: config)
        encodedCache.totalCostLimit = 8 * 1024 * 1024
        decodedCache.totalCostLimit = 32 * 1024 * 1024
        fallbackCache.countLimit = 64
    }

    /// Size rounded up to 32 px, matching `ArtworkCache::bucket`.
    static func bucket(_ pixels: Int) -> Int {
        let clamped = min(max(pixels, 1), 2048)
        return ((clamped + 31) / 32) * 32
    }

    func cachedImage(_ url: String, pixels: Int) -> UIImage? {
        guard !url.isEmpty else { return nil }
        let key = "\(Self.bucket(pixels)):\(url)" as NSString
        return decodedCache.object(forKey: key)
    }

    func cachedPalette(_ url: String) -> (primary: Color, secondary: Color, colors: [Color])? {
        guard let weighted = paletteCache[url] else { return nil }
        return Self.colorTuple(from: weighted)
    }

    func image(_ url: String, pixels: Int) async -> UIImage? {
        guard !url.isEmpty else { return nil }
        let size = Self.bucket(pixels)
        let key = "\(size):\(url)"
        if let hit = decodedCache.object(forKey: key as NSString) {
            return hit
        }
        if let inflight = pendingImages[key] {
            return await inflight.value
        }
        let task = Task<UIImage?, Never> { [weak self] in
            guard let self else { return nil }
            guard let data = await self.fetchBytes(url) else { return nil }
            let image = await Task.detached(priority: .userInitiated) {
                Self.decodeThumbnail(data: data, maxPixels: size)
            }.value
            if let image {
                let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
                self.decodedCache.setObject(image, forKey: key as NSString, cost: max(1, cost))
                self.decodedKeysByURL[url, default: []].insert(key)
            }
            return image
        }
        pendingImages[key] = task
        let result = await task.value
        pendingImages.removeValue(forKey: key)
        return result
    }

    func weightedPalette(_ url: String) async -> WeightedPalette? {
        guard !url.isEmpty else { return nil }
        if let hit = paletteCache[url] {
            return hit
        }
        if let inflight = pendingPalettes[url] {
            return await inflight.value
        }
        let task = Task<WeightedPalette?, Never> { [weak self] in
            guard let self else { return nil }
            guard let img = await self.image(url, pixels: ArtworkPalette.thumbnailPixels) else { return nil }
            let extracted = await Task.detached(priority: .userInitiated) {
                Self.extractPalette(from: img)
            }.value
            if let extracted {
                self.rememberPalette(extracted, for: url)
            }
            return extracted
        }
        pendingPalettes[url] = task
        let result = await task.value
        pendingPalettes.removeValue(forKey: url)
        return result
    }

    func palette(_ url: String) async -> (primary: Color, secondary: Color, colors: [Color])? {
        guard let weighted = await weightedPalette(url) else { return nil }
        return Self.colorTuple(from: weighted)
    }

    func logoMetrics(_ url: String) async -> ArtistLogoMetrics? {
        guard !url.isEmpty else { return nil }
        if let hit = logoMetricsCache[url] {
            return hit
        }
        if let inflight = pendingLogoMetrics[url] {
            return await inflight.value
        }
        let task = Task<ArtistLogoMetrics?, Never> { [weak self] in
            guard let self else { return nil }
            guard let img = await self.image(url, pixels: 256) else { return nil }
            let analyzed = await Task.detached(priority: .userInitiated) {
                Self.extractLogoMetrics(from: img)
            }.value
            if let analyzed {
                self.rememberLogoMetrics(analyzed, for: url)
            }
            return analyzed
        }
        pendingLogoMetrics[url] = task
        let result = await task.value
        pendingLogoMetrics.removeValue(forKey: url)
        return result
    }

    func invalidate(_ url: String) {
        encodedCache.removeObject(forKey: url as NSString)
        if let decodedKeys = decodedKeysByURL.removeValue(forKey: url) {
            for key in decodedKeys {
                decodedCache.removeObject(forKey: key as NSString)
            }
        }
        paletteCache.removeValue(forKey: url)
        paletteOrder.removeAll { $0 == url }
        logoMetricsCache.removeValue(forKey: url)
        logoMetricsOrder.removeAll { $0 == url }
        if let parsed = URL(string: url) {
            session.configuration.urlCache?.removeCachedResponse(for: URLRequest(url: parsed))
        }
    }

    /// Procedural record sleeve fallback matching `PlaylistCovers.cpp`'s `covers::fallback`.
    func fallbackCover(key: String, dark: Bool, pixels: Int) -> UIImage {
        let edge = max(32, Self.bucket(pixels))
        let cacheKey = "\(dark ? "d" : "l"):\(edge):\(key)" as NSString
        if let cached = fallbackCache.object(forKey: cacheKey) {
            return cached
        }
        let image = Self.renderFallbackCover(key: key, dark: dark, edge: edge)
        fallbackCache.setObject(image, forKey: cacheKey)
        return image
    }

    // MARK: - Internals

    private func rememberPalette(_ palette: WeightedPalette, for url: String) {
        if paletteCache[url] == nil {
            paletteOrder.append(url)
            if paletteOrder.count > 256, let oldest = paletteOrder.first {
                paletteOrder.removeFirst()
                paletteCache.removeValue(forKey: oldest)
            }
        }
        paletteCache[url] = palette
    }

    private func rememberLogoMetrics(_ metrics: ArtistLogoMetrics, for url: String) {
        if logoMetricsCache[url] == nil {
            logoMetricsOrder.append(url)
            if logoMetricsOrder.count > 128, let oldest = logoMetricsOrder.first {
                logoMetricsOrder.removeFirst()
                logoMetricsCache.removeValue(forKey: oldest)
            }
        }
        logoMetricsCache[url] = metrics
    }

    private static func colorTuple(from weighted: WeightedPalette) -> (primary: Color, secondary: Color, colors: [Color]) {
        let colors = weighted.colors.map(Color.init)
        let primary = colors.first ?? ArtworkPalette.defaultPrimary
        let secondary = colors.dropFirst().first ?? ArtworkPalette.defaultSecondary
        return (primary, secondary, colors)
    }

    /// The covers kept with offline songs, by the address each came from.
    func setSaved(_ covers: [String: String]) {
        savedCovers = covers
        savedPictures = Dictionary(covers.map { (pictureOfCover($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    /// The same picture, whatever size it was asked for in.
    private func savedCover(_ url: String) async -> Data? {
        guard let file = savedPictures[pictureOfCover(url)] else { return nil }
        return await Self.readFile(file)
    }

    private static func readFile(_ path: String) async -> Data? {
        await Task.detached(priority: .userInitiated) { try? Data(contentsOf: URL(fileURLWithPath: path)) }.value
    }

    private func fetchBytes(_ raw: String) async -> Data? {
        if let cached = encodedCache.object(forKey: raw as NSString) {
            return cached as Data
        }
        if let inflight = pendingData[raw] {
            return await inflight.value
        }
        let task = Task<Data?, Never> { [weak self] in
            guard let self else { return nil }
            let data: Data?
            if let file = self.savedCovers[raw], let kept = await Self.readFile(file) {
                data = kept
            } else if raw.hasPrefix("data:") {
                data = Self.decodeDataURI(raw)
            } else if raw.hasPrefix("/") {
                let path = raw
                data = await Task.detached(priority: .userInitiated) {
                    try? Data(contentsOf: URL(fileURLWithPath: path))
                }.value
            } else if let url = URL(string: raw), url.isFileURL {
                data = await Task.detached(priority: .userInitiated) {
                    try? Data(contentsOf: url)
                }.value
            } else if let url = URL(string: raw), Self.allowsRemote(url) {
                var request = URLRequest(url: url)
                request.cachePolicy = .returnCacheDataElseLoad
                request.timeoutInterval = 15
                // Wikimedia answers a client that does not name itself with 403
                request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
                do {
                    let (bytes, response) = try await self.session.data(for: request)
                    let ok = (response as? HTTPURLResponse).map { (200 ..< 300).contains($0.statusCode) } ?? true
                    data = (ok && bytes.count <= Self.maxRemoteBytes) ? bytes : nil
                } catch {
                    // with no network, the cover kept with an offline song
                    data = await self.savedCover(raw)
                }
            } else {
                data = nil
            }
            if let data, !data.isEmpty, data.count <= 8 * 1024 * 1024 {
                self.encodedCache.setObject(data as NSData, forKey: raw as NSString, cost: data.count)
            }
            return data
        }
        pendingData[raw] = task
        let result = await task.value
        pendingData.removeValue(forKey: raw)
        return result
    }

    private static func decodeDataURI(_ raw: String) -> Data? {
        guard let comma = raw.firstIndex(of: ",") else { return nil }
        let header = raw[..<comma]
        let payload = String(raw[raw.index(after: comma)...])
        if header.contains(";base64") {
            return Data(base64Encoded: payload)
        }
        return payload.removingPercentEncoding?.data(using: .utf8)
    }

    private static let userAgent = "Swiftify/iPad (https://github.com/swiftify-org/swiftify) MaterialAudio"

    private static func allowsRemote(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(), url.user == nil,
              (url.port ?? 443) == 443, url.absoluteString.utf8.count <= 4096 else { return false }
        let suffixes = [".ytimg.com", ".ggpht.com", ".googleusercontent.com", ".scdn.co", ".spotifycdn.com",
                        ".mzstatic.com"]
        let exact = [
            "ytimg.com", "ggpht.com", "googleusercontent.com",
            "upload.wikimedia.org", "thumb.wikimedia.org",
            "r2.theaudiodb.com", "www.theaudiodb.com", "assets.fanart.tv",
        ]
        return exact.contains(host) || suffixes.contains { host.hasSuffix($0) }
    }

    private nonisolated static func decodeThumbnail(data: Data, maxPixels: Int) -> UIImage? {
        let cfData = data as CFData
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(cfData, options as CFDictionary) else {
            return UIImage(data: data)
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(16, maxPixels),
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
            return UIImage(cgImage: cg)
        }
        if let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return UIImage(cgImage: cg)
        }
        return nil
    }

    private nonisolated static func extractPalette(from image: UIImage) -> WeightedPalette? {
        guard let cg = image.cgImage else { return nil }
        let w = min(cg.width, ArtworkPalette.thumbnailPixels)
        let h = min(cg.height, ArtworkPalette.thumbnailPixels)
        guard w > 0, h > 0 else { return nil }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ArtworkPalette.extract(rgba: rgba, width: w, height: h)
    }

    private nonisolated static func extractLogoMetrics(from image: UIImage) -> ArtistLogoMetrics? {
        guard let cg = image.cgImage, cg.width > 0, cg.height > 0 else { return nil }
        let origAspect = Double(cg.width) / Double(cg.height)
        let scale = min(1.0, 256.0 / Double(max(cg.width, cg.height)))
        let w = max(1, Int((Double(cg.width) * scale).rounded()))
        let h = max(1, Int((Double(cg.height) * scale).rounded()))
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ArtistInfoParser.analyzeLogo(
            rgba: rgba,
            width: w,
            height: h,
            originalAspect: origAspect,
            premultiplied: true
        )
    }

    private nonisolated static func renderFallbackCover(key: String, dark: Bool, edge: Int) -> UIImage {
        var seed: UInt32 = 2_166_136_261
        for byte in key.utf8 {
            seed = (seed ^ UInt32(byte)) &* 16_777_619
        }
        struct Sleeve {
            let darkGround: UInt32
            let lightGround: UInt32
            let shape: UInt32
            let ribbon: UInt32
            let accent: UInt32
        }
        let sleeves: [Sleeve] = [
            Sleeve(darkGround: 0xff42_313e, lightGround: 0xfff0_dfdf, shape: 0xffdc_9988, ribbon: 0xfff4_ddae, accent: 0xffa6_bcaa),
            Sleeve(darkGround: 0xff29_3f39, lightGround: 0xffe2_e8d8, shape: 0xffb3_c9a0, ribbon: 0xffe8_b28f, accent: 0xfff4_e7c6),
            Sleeve(darkGround: 0xff55_3c32, lightGround: 0xfff2_e2ce, shape: 0xffe7_ae76, ribbon: 0xffa6_bdc9, accent: 0xfff4_dec1),
            Sleeve(darkGround: 0xff30_3e54, lightGround: 0xffe1_e7ef, shape: 0xffb1_badb, ribbon: 0xffea_d69a, accent: 0xffd6_9583),
            Sleeve(darkGround: 0xff49_432e, lightGround: 0xffee_e7d5, shape: 0xffd8_c27c, ribbon: 0xffc9_a1aa, accent: 0xfff4_e4c2),
            Sleeve(darkGround: 0xff45_3849, lightGround: 0xffea_e0eb, shape: 0xffc3_acd1, ribbon: 0xffa6_c7b8, accent: 0xffee_d29d),
        ]
        func uiColor(_ argb: UInt32, lighter factor: CGFloat = 1) -> UIColor {
            let r = min(1, CGFloat((argb >> 16) & 0xff) / 255 * factor)
            let g = min(1, CGFloat((argb >> 8) & 0xff) / 255 * factor)
            let b = min(1, CGFloat(argb & 0xff) / 255 * factor)
            return UIColor(red: r, green: g, blue: b, alpha: 1)
        }

        let sleeve = sleeves[Int(seed % 6)]
        let composition = Int((seed >> 8) % 6)
        let baseARGB = dark ? sleeve.darkGround : sleeve.lightGround
        let base = uiColor(baseARGB)
        let baseLight = uiColor(baseARGB, lighter: dark ? 1.08 : 1.02)
        let shapeColor = uiColor(sleeve.shape)
        let ribbonColor = uiColor(sleeve.ribbon)
        let accentColor = uiColor(sleeve.accent)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: edge, height: edge), format: format)
        return renderer.image { context in
            let cg = context.cgContext
            cg.scaleBy(x: CGFloat(edge) / 256.0, y: CGFloat(edge) / 256.0)
            let cs = CGColorSpaceCreateDeviceRGB()
            if let gradient = CGGradient(colorsSpace: cs, colors: [baseLight.cgColor, base.cgColor] as CFArray, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 256, y: 256), options: [])
            } else {
                base.setFill()
                cg.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            }

            let centres: [CGPoint] = [
                CGPoint(x: 170, y: 102), CGPoint(x: 89, y: 173), CGPoint(x: 180, y: 177),
                CGPoint(x: 83, y: 90), CGPoint(x: 172, y: 136), CGPoint(x: 113, y: 170),
            ]
            let centre = centres[composition]
            let phase = Double((seed >> 16) % 360) * .pi / 180
            let bloom = CGMutablePath()
            if composition == 2 || composition == 4 {
                bloom.addEllipse(in: CGRect(x: centre.x - 119, y: centre.y - 119, width: 238, height: 238))
            } else {
                let petals = Double(composition == 1 ? 8 : 10)
                for step in 0 ... 360 {
                    let angle = Double(step) * .pi / 180
                    let radius = 108 + 10 * cos(petals * angle + phase)
                    let pt = CGPoint(x: centre.x + cos(angle) * radius, y: centre.y + sin(angle) * radius)
                    if step == 0 { bloom.move(to: pt) } else { bloom.addLine(to: pt) }
                }
                bloom.closeSubpath()
            }

            cg.saveGState()
            cg.translateBy(x: 0, y: 3)
            cg.addPath(bloom)
            UIColor(red: 0x16 / 255, green: 0x12 / 255, blue: 0x1b / 255, alpha: dark ? 0.16 : 0.08).setFill()
            cg.fillPath()
            cg.restoreGState()

            cg.addPath(bloom)
            shapeColor.setFill()
            cg.fillPath()

            let curve = CGMutablePath()
            switch composition {
            case 0:
                curve.move(to: CGPoint(x: -30, y: 173))
                curve.addCurve(to: CGPoint(x: 285, y: 160), control1: CGPoint(x: 67, y: 61), control2: CGPoint(x: 128, y: 292))
            case 1:
                curve.move(to: CGPoint(x: 49, y: -30))
                curve.addCurve(to: CGPoint(x: 277, y: 189), control1: CGPoint(x: 236, y: 22), control2: CGPoint(x: 17, y: 152))
            case 2:
                curve.move(to: CGPoint(x: -28, y: 77))
                curve.addCurve(to: CGPoint(x: 286, y: 191), control1: CGPoint(x: 151, y: -3), control2: CGPoint(x: 16, y: 266))
            case 3:
                curve.move(to: CGPoint(x: -28, y: 199))
                curve.addCurve(to: CGPoint(x: 277, y: 66), control1: CGPoint(x: 200, y: 258), control2: CGPoint(x: 78, y: -32))
            case 4:
                curve.addEllipse(in: CGRect(x: 172 - 76, y: 136 - 76, width: 152, height: 152))
            default:
                curve.move(to: CGPoint(x: -26, y: 118))
                curve.addCurve(to: CGPoint(x: 285, y: 78), control1: CGPoint(x: 88, y: 231), control2: CGPoint(x: 154, y: -26))
            }
            cg.addPath(curve)
            cg.setStrokeColor(ribbonColor.cgColor)
            cg.setLineWidth(composition == 4 ? 29 : 37)
            cg.setLineCap(.round)
            cg.strokePath()

            if composition == 2 || composition == 4 {
                let r: CGFloat = composition == 4 ? 30 : 17
                base.setFill()
                cg.fillEllipse(in: CGRect(x: centre.x - r, y: centre.y - r, width: r * 2, height: r * 2))
            }
            let accents: [CGPoint] = [
                CGPoint(x: 39, y: 45), CGPoint(x: 210, y: 47), CGPoint(x: 42, y: 210),
                CGPoint(x: 211, y: 212), CGPoint(x: 39, y: 49), CGPoint(x: 211, y: 211),
            ]
            let dot = accents[composition]
            accentColor.setFill()
            cg.fillEllipse(in: CGRect(x: dot.x - 7, y: dot.y - 7, width: 14, height: 14))
        }
    }
}

extension ArtworkPalette {
    static let defaultPrimary = Color(ColorValue(0xffff_3d8a))
    static let defaultSecondary = Color(ColorValue(0xffd6_246c))

    @MainActor
    static func colors(for url: String) async -> (primary: Color, secondary: Color, colors: [Color])? {
        await ArtworkLoader.shared.palette(url)
    }
}
#endif
