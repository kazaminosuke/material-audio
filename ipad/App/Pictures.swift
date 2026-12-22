// SPDX-License-Identifier: GPL-3.0-or-later
import CoreImage
import UIKit

/// Covers from files and from the service, decoded once and kept small.
final class Pictures: @unchecked Sendable {
    static let shared = Pictures()
    private let memory = NSCache<NSURL, UIImage>()
    private let session: URLSession

    private init() {
        memory.totalCostLimit = 48 * 1024 * 1024
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 100 << 20)
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: configuration)
    }

    func cached(_ url: URL) -> UIImage? { memory.object(forKey: url as NSURL) }

    func load(_ url: URL) async -> UIImage? {
        if let found = cached(url) { return found }
        let data: Data?
        if url.isFileURL {
            data = try? Data(contentsOf: url)
        } else if url.scheme == "https" {
            let answer = try? await session.data(from: url)
            data = (answer?.1 as? HTTPURLResponse)?.statusCode == 200 ? answer?.0 : nil
        } else {
            data = nil
        }
        guard let data, data.count <= 8 * 1024 * 1024, let full = UIImage(data: data) else { return nil }
        let largest = max(full.size.width, full.size.height)
        let scale = min(1, 900 / max(1, largest))
        let size = CGSize(width: full.size.width * scale, height: full.size.height * scale)
        let image = scale < 1 ? await full.byPreparingThumbnail(ofSize: size) ?? full : full
        memory.setObject(image, forKey: url as NSURL, cost: Int(image.size.width * image.size.height) * 4)
        return image
    }
}

/// The dominant tint of a picture, for the colours around it.
func averageColor(of picture: UIImage) -> RGB? {
    guard let image = CIImage(image: picture),
          let filter = CIFilter(name: "CIAreaAverage", parameters: [
              kCIInputImageKey: image, kCIInputExtentKey: CIVector(cgRect: image.extent)]),
          let output = filter.outputImage else { return nil }
    var pixel = [UInt8](repeating: 0, count: 4)
    CIContext(options: [.workingColorSpace: NSNull()]).render(
        output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
        format: .RGBA8, colorSpace: nil)
    return RGB(Double(pixel[0]) / 255, Double(pixel[1]) / 255, Double(pixel[2]) / 255)
}
