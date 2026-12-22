// SPDX-License-Identifier: GPL-3.0-or-later
import CoreImage
import UIKit

/// Covers from files and from the service, decoded once and kept small.
final class Pictures: @unchecked Sendable {
    /// The longest side kept, in pixels.
    enum Size: CGFloat { case row = 160, full = 900 }

    static let shared = Pictures()
    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession

    private init() {
        memory.totalCostLimit = 48 * 1024 * 1024
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 100 << 20)
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: configuration)
    }

    private func key(_ url: URL, _ size: Size) -> NSString { "\(Int(size.rawValue)) \(url.absoluteString)" as NSString }

    func cached(_ url: URL, _ size: Size = .full) -> UIImage? { memory.object(forKey: key(url, size)) }

    func load(_ url: URL, _ wanted: Size = .full) async -> UIImage? {
        if let found = cached(url, wanted) { return found }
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
        let scale = min(1, wanted.rawValue / max(1, largest))
        let size = CGSize(width: full.size.width * scale, height: full.size.height * scale)
        // decoded here, not on the main thread when it is first drawn
        let image = (scale < 1 ? await full.byPreparingThumbnail(ofSize: size)
            : await full.byPreparingForDisplay()) ?? full
        memory.setObject(image, forKey: key(url, wanted), cost: Int(image.size.width * image.size.height) * 4)
        return image
    }
}

private let colorContext = CIContext(options: [.workingColorSpace: NSNull()])

/// The dominant tint of a picture, for the colours around it.
func averageColor(of picture: UIImage) -> RGB? {
    guard let image = CIImage(image: picture),
          let filter = CIFilter(name: "CIAreaAverage", parameters: [
              kCIInputImageKey: image, kCIInputExtentKey: CIVector(cgRect: image.extent)]),
          let output = filter.outputImage else { return nil }
    var pixel = [UInt8](repeating: 0, count: 4)
    colorContext.render(
        output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
        format: .RGBA8, colorSpace: nil)
    return RGB(Double(pixel[0]) / 255, Double(pixel[1]) / 255, Double(pixel[2]) / 255)
}
