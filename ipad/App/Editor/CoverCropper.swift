// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// Framing a picked photo as a square: drag to move it, pinch or slide to zoom,
/// and the photo always covers the square. What it shows is the crop that gets
/// encoded, measured by the same arithmetic (qml/editor/CoverCropper.qml).
struct CoverCropper: View {
    let image: UIImage
    let onUse: (Data) -> Void
    let onDismiss: () -> Void

    init(image: UIImage, onUse: @escaping (Data) -> Void, onDismiss: @escaping () -> Void) {
        self.image = image
        self.onUse = onUse
        self.onDismiss = onDismiss
    }

    @Environment(\.scheme) private var colors: MaterialScheme

    private let viewport: CGFloat = 380
    private let maximumZoom: Double = 6
    private let maximumCoverBytes = 256 * 1024
    private let exportEdge: CGFloat = 640

    @State private var zoom: Double = 1
    @State private var committedZoom: Double = 1
    @State private var offset: CGSize = .zero
    @State private var committedOffset: CGSize = .zero

    private var imageSize: CGSize {
        let size = image.size
        return CGSize(width: max(1, size.width), height: max(1, size.height))
    }

    private func displayScale(for zoom: Double) -> CGFloat {
        let fill = viewport / max(1, min(imageSize.width, imageSize.height))
        return fill * CGFloat(zoom)
    }

    private func clamped(_ proposed: CGSize, zoom: Double) -> CGSize {
        let unit = displayScale(for: zoom)
        let limitX = max(0, (imageSize.width * unit - viewport) / 2)
        let limitY = max(0, (imageSize.height * unit - viewport) / 2)
        return CGSize(
            width: min(max(proposed.width, -limitX), limitX),
            height: min(max(proposed.height, -limitY), limitY)
        )
    }

    private func cropRect() -> CGRect {
        let unit = displayScale(for: zoom)
        let side = viewport / unit
        return CGRect(
            x: imageSize.width / 2 - (viewport / 2 + offset.width) / unit,
            y: imageSize.height / 2 - (viewport / 2 + offset.height) / unit,
            width: side,
            height: side
        )
    }

    private func zoomTo(_ value: Double) {
        zoom = min(maximumZoom, max(1, value))
        offset = clamped(offset, zoom: zoom)
    }

    private func settle() {
        committedZoom = zoom
        committedOffset = offset
    }

    private func encodeCroppedJPEG() -> Data? {
        let crop = cropRect()
        let rendererFormat = UIGraphicsImageRendererFormat()
        rendererFormat.scale = 1
        rendererFormat.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: exportEdge, height: exportEdge), format: rendererFormat)
        let rendered = renderer.image { _ in
            let scaleX = exportEdge / max(1, crop.width)
            let scaleY = exportEdge / max(1, crop.height)
            let drawRect = CGRect(
                x: -crop.origin.x * scaleX,
                y: -crop.origin.y * scaleY,
                width: imageSize.width * scaleX,
                height: imageSize.height * scaleY
            )
            image.draw(in: drawRect)
        }
        for quality in [0.85, 0.70, 0.55, 0.40] {
            if let data = rendered.jpegData(compressionQuality: quality), data.count <= maximumCoverBytes {
                return data
            }
        }
        return rendered.jpegData(compressionQuality: 0.40)
    }

    private func use() {
        if let jpeg = encodeCroppedJPEG(), !jpeg.isEmpty {
            onUse(jpeg)
        }
        onDismiss()
    }

    var body: some View {
        StyledDialog(
            tr("Adjust Cover"),
            symbol: "crop",
            iconShape: "square",
            width: viewport + 48,
            outsideCloses: false,
            onDismiss: onDismiss
        ) {
            VStack(spacing: 12) {
                let unit = displayScale(for: zoom)
                ZStack {
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: imageSize.width * unit, height: imageSize.height * unit)
                        .offset(x: offset.width, y: offset.height)
                }
                .frame(width: viewport, height: viewport)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .circular))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            offset = clamped(
                                CGSize(
                                    width: committedOffset.width + value.translation.width,
                                    height: committedOffset.height + value.translation.height
                                ),
                                zoom: zoom
                            )
                        }
                        .onEnded { _ in settle() }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { scale in
                            zoomTo(committedZoom * Double(scale))
                        }
                        .onEnded { _ in settle() }
                )

                HStack(spacing: 8) {
                    Symbol("zoom_out", size: 20, color: colors.onSurfaceVariant)

                    StyledSlider(
                        value: zoom,
                        in: 1 ... maximumZoom,
                        trackThickness: 10,
                        label: tr("Adjust Cover"),
                        ended: { settle() },
                        moved: { value in
                            zoomTo(value)
                            settle()
                        }
                    )

                    Symbol("zoom_in", size: 20, color: colors.onSurfaceVariant)
                }
                .frame(width: viewport)
            }
            .frame(maxWidth: .infinity)
        } buttons: {
            TextButton(tr("Use")) {
                use()
            }
            TextButton(tr("Cancel"), variant: .text) {
                onDismiss()
            }
        }
    }
}
