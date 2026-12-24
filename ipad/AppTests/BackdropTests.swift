// SPDX-License-Identifier: GPL-3.0-or-later
import Metal
import XCTest
@testable import MaterialAudio

/// The immersive player's backdrop against the PC's own shaders. The frames it
/// is held to were drawn by shaders/liquid_backdrop.frag, backdrop_blur.frag
/// and backdrop_composite.frag with Mesa's llvmpipe at 320 x 240, and are kept
/// as the average colours of 16 x 12 cells.
final class BackdropTests: XCTestCase {
    private let palette: [SIMD4<Float>] = [
        [0.85, 0.2, 0.3, 1], [0.15, 0.35, 0.8, 1], [0.9, 0.7, 0.2, 1], [0.2, 0.7, 0.5, 1], [0.6, 0.25, 0.75, 1],
    ]

    private func cells(_ scene: BackdropScene) throws -> [Double] {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let renderer = try BackdropRenderer(device: device)
        let width = 320, height = 240
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: BackdropRenderer.format, width: width, height: height, mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        let target = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        var drawing: MTLCommandBuffer?
        renderer.render(scene, to: target) { drawing = $0 }
        try XCTUnwrap(drawing).waitUntilCompleted()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        var sums = [Double](repeating: 0, count: 16 * 12 * 3)
        for y in 0 ..< height {
            for x in 0 ..< width {
                let cell = (y / 20) * 16 + x / 20
                for channel in 0 ..< 3 {
                    sums[cell * 3 + channel] += Double(pixels[(y * width + x) * 4 + 2 - channel]) / 400
                }
            }
        }
        return sums
    }

    private func check(_ scene: BackdropScene, against reference: String, line: UInt = #line) throws {
        let wanted = try XCTUnwrap(Data(base64Encoded: reference)).map(Double.init)
        let drawn = try cells(scene)
        XCTAssertEqual(drawn.count, wanted.count, line: line)
        let worst = zip(drawn, wanted).map { abs($0 - $1) }.max() ?? 255
        XCTAssertLessThan(worst, 4, "of 255, in any cell and colour", line: line)
        XCTAssertGreaterThan(wanted.max() ?? 0, 60, "the frame shows something", line: line)
    }

    func testStillFieldIsThePCs() throws {
        try check(BackdropScene(size: [320, 240], blur: 16, time: 37, colors: palette), against: """
        KwoQOQ4XOREdNRMjMxQnMBUqLRYuMBYsNhUnNhUnLBctIxkyHBk1FRk3EhczDxEkPRAZURUjUBgsSBs1RR05RR47Qx49Rh48TB03\
        Sh44PCFALyNIJyNMHiNOGSFKFBk2PxUkWRotWxwyUh87TyFAUiA+VR89WB86XB44WR85TCJCQSRJOSVNLyZSIiZSFh0/QRkrWx41\
        YR84XCA9VyJBWCJBXSA9YSA7YSA7XiE9VCNDTSRISyRJQSZOLihUGiFETRcnZx40ZiE8XyNCWSRGViVIWCVGWSVFViZHVCdITihN\
        SShRSShSQSlWMCtbHCNJVxckcx4xcSE6ZyRCYSZHWSlLVixLUy1MTS9RSTBURDFZPy9eOjBiMzNmKjNlHChOVRYkch4wdiA0cyE3\
        bSI7YidBWi1EVS9GTjBMQjNUNzddMzVjLjVoKThqJzhkHitKTRQhZxssbxwuchwtbh0wYCI4VSg9VCg9UClBQC5MLzZYKTZeJjRi\
        IjVjIjRcHChCRBIeXBgoZBkpahgoZxoqWCAzTCQ6TSM6RyQ/NSpLJjBVIzFYIi5ZHi1aHSxUGCI8PA8ZURQiWRYjXhYjXRclUxor\
        SR4yQx43OCFAKiVJIihOIydOJCVMISRMHSJHFho1MQwURBAaShIdSxMfSxQiSBUlRBcoPBguMRs2Kh06JR49JB09JRs7JBo5Hxk3\
        FhQqHwgNKwsSLgwULA0YLA4aLA8bKw8cKBAeJREhIREkHRImGxImGhElGxAjFxAiEA0b
        """)
    }

    func testFieldMovedByTheMusicIsThePCs() throws {
        try check(BackdropScene(size: [320, 240], blur: 6, time: 212.5, energy: [0.4, 0.6, 0.3, 0.5], lead: 0.7,
                                colors: palette), against: """
        GBcuFiI7GyU9GSVDHyRBICNAFilHHi1CIi8/HC9BGS1CGilDJh06Ihs6Ex4/GRYvKh40KylCHy1QJDJPLjNMKypPIi5WKzNQOD9C\
        Jj1MITFVJS1TQR8+LCJJKCJHJhs4KC0+OTtBKDFVKDBWJTdXKS5ZKC1bKi5aNkBKJzpVKS1bRCdIRiJGMiZRNStIJyhAJC9LITFh\
        JS5jLy9bKjNcKjNdMS1bKzNcMDRXPCtTQChSQClSNCxaJDRiLjpVLzRBKjVNMTldQCtYLDBlIzJrLDRhLDVgLTdfPS5ZPi5YLjZj\
        JzpnJThpJzdmIjdnITJUNTtLSUdPTytTSipXKjNtKDZtJzhtITxvKzlrKDxtJjtvLjhqLTZrKTxqJzpnKi5ULyxRTkdITy1QYSRF\
        QixbNDBjKTNsMTZlKTZqJjhtIDZzKTprJjptIj9nI0FgLTVLKiZLSUJBSylHXCA+VyFBVSJCMSpcSyRJLzBcJTViIy5lJDNjITdh\
        HT5dHENVHjRIJyg/NThDOyRIRyBBSh8/VR03QiFFQiFFIitbIy1ZOCRMRCNCOi1DHjlQGzxKGzQ+HSI6Kis/KCRIOB8/QB07Rhw3\
        SBw1RB04NSFCOSBARxw3WBgpSB8xNCg3GzNAFS80HRYvHxw6NBgwNBk0OBkzOhkzQhktUBUkURUjTxUlQhguThUjRhcmKCE0FSs2\
        EikqGQ8fFhQrJRIkIhMpJxMoKhMnNhIgOhEdPRAbPhAaORAdNhAdMREfIRUlEiAnDh4e
        """)
    }
}
