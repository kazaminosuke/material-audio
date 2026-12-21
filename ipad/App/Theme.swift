// SPDX-License-Identifier: GPL-3.0-or-later
import CoreImage
import SwiftUI
import UIKit

extension Color {
    init(_ rgb: RGB) { self.init(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b) }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette(seed: RGB(0.40, 0.31, 0.64), dark: false)
}

private struct ReducedMotionKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
    /// The system's setting or the app's own.
    var calm: Bool {
        get { self[ReducedMotionKey.self] }
        set { self[ReducedMotionKey.self] = newValue }
    }
}

extension Motion {
    func animation(_ calm: Bool) -> Animation {
        .interpolatingSpring(stiffness: stiffness, damping: damping(reduced: calm))
    }
}

/// A song's picture, or a drawing decided by its album.
struct Artwork: View {
    var seed: UInt64
    var picture: URL?
    var corner: CGFloat = 12

    var body: some View {
        GeometryReader { space in
            if let image = picture.flatMap({ UIImage(contentsOfFile: $0.path) }) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: space.size.width, height: space.size.height)
            } else {
                Canvas { context, size in
                    let hue = Double(seed % 360) * .pi / 180
                    let all = CGRect(origin: .zero, size: size)
                    context.fill(Path(all), with: .linearGradient(
                        Gradient(colors: [Color(RGB.tone(35, hue: hue, chroma: 0.11)),
                                          Color(RGB.tone(68, hue: hue + 0.9, chroma: 0.12))]),
                        startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
                    var bits = seed
                    for index in 0 ..< 3 {
                        let x = Double(bits % 100) / 100, y = Double((bits >> 8) % 100) / 100
                        let r = (0.18 + Double((bits >> 16) % 30) / 100) * size.width
                        let shade = Color(RGB.tone(78 + Double(index) * 6, hue: hue - Double(index), chroma: 0.09))
                        let circle = CGRect(x: x * size.width - r, y: y * size.height - r, width: 2 * r, height: 2 * r)
                        if index == 1 {
                            context.stroke(Path(ellipseIn: circle), with: .color(shade.opacity(0.7)),
                                           lineWidth: max(1, size.width / 30))
                        } else {
                            context.fill(Path(ellipseIn: circle), with: .color(shade.opacity(0.5)))
                        }
                        bits >>= 21
                    }
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// The dominant tint of a picture, for the colours around it.
func averageColor(of url: URL) -> RGB? {
    guard let image = CIImage(contentsOf: url),
          let filter = CIFilter(name: "CIAreaAverage", parameters: [
              kCIInputImageKey: image, kCIInputExtentKey: CIVector(cgRect: image.extent)]),
          let output = filter.outputImage else { return nil }
    var pixel = [UInt8](repeating: 0, count: 4)
    CIContext(options: [.workingColorSpace: NSNull()]).render(
        output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
        format: .RGBA8, colorSpace: nil)
    return RGB(Double(pixel[0]) / 255, Double(pixel[1]) / 255, Double(pixel[2]) / 255)
}

/// Round when paused, a rounded square while playing: M3E's morphing control.
struct PlayButton: View {
    var playing: Bool
    var size: CGFloat
    var action: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.calm) private var calm

    var body: some View {
        Button(action: action) {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.38, weight: .bold))
                .contentTransition(.opacity)
                .foregroundStyle(Color(palette.onPrimary))
                .frame(width: size, height: size)
                .background(Color(palette.primary),
                            in: RoundedRectangle(cornerRadius: playing ? size * 0.28 : size / 2, style: .continuous))
        }
        .buttonStyle(Pressable())
        .animation(Motion.fastSpatial.animation(calm), value: playing)
        .accessibilityLabel(playing ? Text("Pause") : Text("Play"))
        .keyboardShortcut(.space, modifiers: [])
    }
}

/// A press gives way a little and springs back.
struct Pressable: ButtonStyle {
    @Environment(\.calm) private var calm
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !calm ? 0.93 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(Motion.fastSpatial.animation(calm), value: configuration.isPressed)
    }
}

struct IconButton: View {
    var symbol: String
    var label: LocalizedStringKey
    var selected = false
    var action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 44, height: 44)
                .foregroundStyle(Color(selected ? palette.onSecondaryContainer : palette.onSurfaceVariant))
                .background(selected ? Color(palette.secondaryContainer) : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(Pressable())
        .hoverEffect()
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct Chip: View {
    var title: LocalizedStringKey
    var symbol: String
    var action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16).frame(minHeight: 40)
                .foregroundStyle(Color(palette.onSecondaryContainer))
                .background(Color(palette.secondaryContainer), in: Capsule())
        }
        .buttonStyle(Pressable())
    }
}

/// Empty, failed and loading states look alike everywhere.
struct Notice: View {
    var symbol: String
    var title: LocalizedStringKey
    var detail: LocalizedStringKey?
    var retry: (() -> Void)?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 44)).accessibilityHidden(true)
            Text(title).font(.headline)
            if let detail { Text(detail).font(.subheadline).multilineTextAlignment(.center) }
            if let retry { Chip(title: "Try again", symbol: "arrow.clockwise", action: retry) }
        }
        .foregroundStyle(Color(palette.onSurfaceVariant))
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}
