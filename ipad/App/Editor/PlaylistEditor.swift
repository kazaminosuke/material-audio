// SPDX-License-Identifier: GPL-3.0-or-later
import PhotosUI
import SwiftUI
import UIKit

/// A new playlist, or the open one's details: a cover from the carousel (either
/// a photo framed in `CoverCropper` or one of ten designs drawn from the
/// playlist's own colours), then the name, description and visibility
/// (qml/editor/PlaylistEditor.qml).
struct PlaylistEditor: View {
    let creating: Bool
    let local: Bool
    let firstSong: Track?
    let playlist: Card?
    var onDismiss: (() -> Void)? = nil

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still

    private let tileEdge: CGFloat = 96
    private let designCount = 10

    @State private var name = ""
    @State private var nameFocused = true
    @State private var description = ""
    @State private var visibilityIndex = 0
    @State private var selectedDesign = -1
    @State private var pickedCover: Data?
    @State private var saving = false
    @State private var problem = ""
    @State private var paletteColors: [Color] = []
    @State private var saveButtonCenter: CGPoint = .zero

    @State private var photoItem: PhotosPickerItem?
    @State private var photoPickerPresented = false
    @State private var cropImage: UIImage?

    init(creating: Bool, local: Bool, first: Track? = nil, onDismiss: (() -> Void)? = nil) {
        self.creating = creating
        self.local = local
        self.firstSong = first
        self.playlist = nil
        self.onDismiss = onDismiss
    }

    init(editing playlist: Card, onDismiss: (() -> Void)? = nil) {
        self.creating = false
        self.local = playlist.isLocal
        self.firstSong = nil
        self.playlist = playlist
        self.onDismiss = onDismiss
    }

    private var youtubePlaylist: Bool { !local }
    private var nameIsEmpty: Bool { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var visibilityOptions: [PlaylistDraft.Visibility] { [.private, .unlisted, .public] }

    private func dismiss() {
        if let onDismiss { onDismiss() } else { ui.dialog = nil }
    }

    private func loadInitial() {
        if let playlist {
            name = playlist.title
            description = playlist.description
            // none chosen while the service has not said, and then none is saved
            visibilityIndex = playlist.visibility.flatMap { visibilityOptions.firstIndex(of: $0) } ?? -1
        } else {
            name = ""
            description = ""
            visibilityIndex = 0
        }
        selectedDesign = -1
        pickedCover = nil
        saving = false
        problem = ""
    }

    private func save() {
        guard !nameIsEmpty, !saving else { return }
        saving = true
        problem = ""

        var coverJPEG: Data?
        if !youtubePlaylist {
            if selectedDesign >= 0 {
                coverJPEG = PlaylistCoverDesigner.renderJPEG(
                    designIndex: selectedDesign,
                    title: name,
                    seeds: effectiveSeeds
                )
            } else if let pickedCover {
                coverJPEG = pickedCover
            }
        }

        let visibility = visibilityOptions.indices.contains(visibilityIndex)
            ? visibilityOptions[visibilityIndex]
            : nil
        let draft = PlaylistDraft(
            id: creating ? nil : playlist?.id,
            local: local,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            description: description,
            visibility: visibility,
            first: firstSong,
            coverJPEG: coverJPEG,
            removesCover: false
        )

        Task { @MainActor in
            let error = await app.library.save(draft)
            saving = false
            if let error, !error.isEmpty {
                problem = tr(error)
            } else {
                if saveButtonCenter != .zero {
                    ui.burst("playlist", at: saveButtonCenter)
                }
                dismiss()
            }
        }
    }

    private var effectiveSeeds: [Color] {
        paletteColors.isEmpty ? [colors.primary, colors.tertiary] : paletteColors
    }

    var body: some View {
        ZStack {
            StyledDialog(
                creating ? tr("New Playlist") : tr("Edit Playlist"),
                symbol: "queue_music",
                iconShape: "bun",
                width: 440,
                outsideCloses: false,
                onDismiss: dismiss
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    if !youtubePlaylist {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                // Tile 0: Photo picker
                                coverTile(selected: pickedCover != nil && selectedDesign < 0) {
                                    photoPickerPresented = true
                                } content: {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10, style: .circular)
                                            .fill(colors.surfaceContainerHighest)

                                        if let data = pickedCover, let uiImage = UIImage(data: data) {
                                            Image(uiImage: uiImage)
                                                .resizable()
                                                .aspectRatio(contentMode: .fill)
                                                .frame(width: tileEdge, height: tileEdge)
                                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .circular))
                                        } else {
                                            VStack(spacing: 5) {
                                                Symbol("add_photo_alternate", size: 24, color: colors.onSurfaceVariant)
                                                StyledText(
                                                    tr("Photo"),
                                                    size: Appearance.fontSize.smaller,
                                                    color: colors.onSurfaceVariant,
                                                    lines: 1
                                                )
                                            }
                                        }
                                    }
                                }
                                .help(tr("Choose a photo for the cover"))
                                .accessibilityLabel(tr("Choose a photo for the cover"))

                                // Tiles 1...10: procedural designs
                                ForEach(0 ..< designCount, id: \.self) { designIndex in
                                    coverTile(selected: selectedDesign == designIndex) {
                                        selectedDesign = designIndex
                                    } content: {
                                        PlaylistCoverPreview(
                                            designIndex: designIndex,
                                            title: name,
                                            seeds: effectiveSeeds
                                        )
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .circular))
                                    }
                                }
                            }
                            .overscrollStretch(horizontal: true)
                        }
                        .frame(height: tileEdge)
                    }

                    if !problem.isEmpty {
                        StyledText(
                            problem,
                            size: Appearance.fontSize.smaller,
                            color: colors.error,
                            lines: nil
                        )
                        .transition(.pageReveal(still))
                    }

                    OutlinedTextField(
                        text: $name,
                        placeholder: tr("Name"),
                        labelRises: true,
                        focus: $nameFocused,
                        accepted: save
                    )

                    OutlinedTextField(
                        text: $description,
                        placeholder: tr("Description"),
                        labelRises: true,
                        lines: 3 ... 6
                    )

                    if youtubePlaylist {
                        ConfigSelection(
                            text: tr("Visibility"),
                            enabled: !saving,
                            currentIndex: visibilityIndex,
                            segments: [
                                Segment(text: tr("Private")),
                                Segment(text: tr("Unlisted")),
                                Segment(text: tr("Public")),
                            ],
                            activated: { visibilityIndex = $0 }
                        )
                    }
                }
            } buttons: {
                TextButton(tr("Save"), busy: saving) {
                    save()
                }
                .disabled(nameIsEmpty || saving)
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear {
                                let f = geo.frame(in: UiState.space)
                                saveButtonCenter = CGPoint(x: f.midX, y: f.midY)
                            }
                            .onChange(of: geo.frame(in: UiState.space)) { _, f in
                                saveButtonCenter = CGPoint(x: f.midX, y: f.midY)
                            }
                    }
                )

                TextButton(tr("Cancel"), variant: .text) {
                    dismiss()
                }
            }

            if let image = cropImage {
                CoverCropper(
                    image: image,
                    onUse: { jpeg in
                        pickedCover = jpeg
                        selectedDesign = -1
                        cropImage = nil
                    },
                    onDismiss: { cropImage = nil }
                )
            }
        }
        .photosPicker(isPresented: $photoPickerPresented, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, newItem in
            guard let newItem else { return }
            Task { @MainActor in
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    problem = ""
                    cropImage = image
                } else {
                    problem = tr("That image could not be used as a cover.")
                }
                photoItem = nil
            }
        }
        .onAppear(perform: loadInitial)
        .task(id: playlist?.artworkURL) {
            guard !creating, let url = playlist?.artworkURL, !url.isEmpty else {
                paletteColors = []
                return
            }
            if let palette = await ArtworkPalette.colors(for: url) {
                paletteColors = palette.colors
            }
        }
    }

    private func coverTile<Content: View>(
        selected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        RippleButton(radius: 10, background: .clear, action: action) {
            content()
                .frame(width: tileEdge, height: tileEdge)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .circular)
                        .strokeBorder(colors.primary.opacity(selected ? 1 : 0), lineWidth: 3)
                        .animation(still.performance ? nil : .easeOut(duration: 0.2), value: selected)
                )
        }
        .frame(width: tileEdge, height: tileEdge)
    }
}

/// Renders one of the 10 PC procedural playlist cover designs
/// (src/artwork/PlaylistCovers.cpp: Pour, Sleeves, Waveform, Orbit, Split × dark/light).
private struct PlaylistCoverPreview: View {
    let designIndex: Int
    let title: String
    let seeds: [Color]

    var body: some View {
        Canvas { context, size in
            let edge = min(size.width, size.height)
            guard edge > 0 else { return }
            let design = PlaylistCoverDesigner.design(at: designIndex, seeds: seeds)
            PlaylistCoverDesigner.draw(design: design, title: title, edge: edge, into: &context)
        }
    }
}

private enum PlaylistCoverDesigner {
    enum Style: Int, CaseIterable { case pour, sleeves, waveform, orbit, split }

    struct Design {
        let style: Style
        let palette: [Color]
        let dark: Bool
        func color(_ index: Int) -> Color { palette[index % max(1, palette.count)] }
        var ground: Color { dark ? Color(red: 0.05, green: 0.05, blue: 0.06) : Color(red: 0.97, green: 0.96, blue: 0.94) }
        var ink: Color { dark ? .white : Color(red: 0.07, green: 0.07, blue: 0.08) }
    }

    static func design(at index: Int, seeds: [Color]) -> Design {
        let base = expandedPalette(seeds)
        let clamped = min(max(index, 0), 9)
        let style = Style(rawValue: clamped / 2) ?? .pour
        let dark = clamped % 2 == 0
        let offset = clamped % base.count
        let rotated = Array(base[offset...]) + Array(base[..<offset])
        return Design(style: style, palette: rotated, dark: dark)
    }

    static func expandedPalette(_ seeds: [Color]) -> [Color] {
        let given = seeds.isEmpty ? [Color(red: 0.11, green: 0.72, blue: 0.33), Color(red: 0.84, green: 0.14, blue: 0.42)] : seeds
        var palette = given
        var step = 0
        while palette.count < 5 {
            // turned from the colours it was given, not from the ones made here
            let source = given[step % given.count]
            palette.append(hueRotated(source, by: 0.13 * Double(step + 1)))
            step += 1
        }
        return palette
    }

    private static func hueRotated(_ color: Color, by amount: Double) -> Color {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        UIColor(color).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let newHue = (Double(h) + amount).truncatingRemainder(dividingBy: 1.0)
        let newSat = min(max(Double(s) * 1.08, 0.42), 1.0)
        let newBri = min(max(Double(b) * 1.04, 0.5), 0.96)
        return Color(hue: newHue < 0 ? newHue + 1 : newHue, saturation: newSat, brightness: newBri)
    }

    private static func titleSeed(_ title: String) -> Double {
        var sum: Int64 = 0
        for scalar in title.unicodeScalars {
            sum = (sum * 31 + Int64(scalar.value)) % 9973
        }
        return Double(sum) / 9973.0
    }

    static func draw(design: Design, title: String, edge: CGFloat, into context: inout GraphicsContext) {
        let rect = CGRect(x: 0, y: 0, width: edge, height: edge)
        context.fill(Path(rect), with: .color(design.ground))

        switch design.style {
        case .pour:
            context.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(colors: [design.color(0).opacity(design.dark ? 0.62 : 0.78), design.ground]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: edge, y: edge)
                )
            )
            let washes: [(Int, CGFloat, CGFloat, CGFloat)] = [
                (1, 0.24, 0.26, 0.66),
                (2, 0.80, 0.36, 0.52),
                (3, 0.58, 0.80, 0.58),
                (4, 0.12, 0.78, 0.40),
            ]
            for (cIdx, x, y, reach) in washes {
                let c = design.color(cIdx)
                context.fill(
                    Path(rect),
                    with: .radialGradient(
                        Gradient(stops: [
                            .init(color: c.opacity(0.92), location: 0),
                            .init(color: c.opacity(0.28), location: 0.5),
                            .init(color: c.opacity(0), location: 1),
                        ]),
                        center: CGPoint(x: x * edge, y: y * edge),
                        startRadius: 0,
                        endRadius: edge * reach
                    )
                )
            }

        case .sleeves:
            context.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(colors: [design.ground, design.color(0).opacity(design.dark ? 0.4 : 0.3)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: edge)
                )
            )
            let side = edge * 0.46
            for i in 0 ..< 3 {
                var sub = context
                sub.translateBy(x: edge / 2 + edge * (CGFloat(i) * 0.1 - 0.12), y: edge / 2 + edge * (0.06 - CGFloat(i) * 0.05))
                sub.rotate(by: .degrees(Double(i) * 8 - 8))
                let sleeve = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
                let c = design.color(i + 1)
                sub.fill(
                    Path(roundedRect: sleeve, cornerRadius: edge * 0.05),
                    with: .linearGradient(
                        Gradient(colors: [c, c.opacity(0.66)]),
                        startPoint: CGPoint(x: sleeve.minX, y: sleeve.minY),
                        endPoint: CGPoint(x: sleeve.maxX, y: sleeve.maxY)
                    )
                )
            }

        case .waveform:
            context.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(colors: [design.color(0).opacity(design.dark ? 0.3 : 0.24), design.ground]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: edge)
                )
            )
            let count = 15
            let seed = titleSeed(title)
            let barW = edge * 0.038
            let spacing = edge * 0.021
            let start = (edge - (CGFloat(count) * barW + CGFloat(count - 1) * spacing)) / 2
            let middle = edge / 2 - edge * 0.08
            var bars = Path()
            for i in 0 ..< count {
                let phase = Double(i) * 0.82 + seed * .pi * 2
                let fine = Double(i) * 2.37 + seed * .pi
                let level = (sin(phase) * 0.5 + 0.5) * 0.7 + (sin(fine) * 0.5 + 0.5) * 0.3
                let h = edge * CGFloat(0.12 + 0.5 * level)
                bars.addRoundedRect(
                    in: CGRect(x: start + CGFloat(i) * (barW + spacing), y: middle - h / 2, width: barW, height: h),
                    cornerSize: CGSize(width: barW / 2, height: barW / 2)
                )
            }
            context.fill(
                bars,
                with: .linearGradient(
                    Gradient(colors: [design.color(1), design.color(2), design.color(3)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: edge, y: 0)
                )
            )

        case .orbit:
            let centre = CGPoint(x: edge / 2, y: edge / 2 - edge * 0.07)
            context.fill(
                Path(rect),
                with: .radialGradient(
                    Gradient(colors: [design.color(0).opacity(design.dark ? 0.55 : 0.42), design.ground]),
                    center: centre,
                    startRadius: 0,
                    endRadius: edge * 0.72
                )
            )
            for ring in 0 ..< 4 {
                let line = edge * (0.052 - CGFloat(ring) * 0.009)
                let radius = edge * (0.26 + CGFloat(ring) * 0.19) / 2 - line / 2
                let circle = Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
                context.stroke(circle, with: .color(design.color(ring + 1).opacity(0.9)), lineWidth: line)
            }
            let arcRadius = edge * 0.45
            var arc = Path()
            arc.addArc(
                center: centre,
                radius: arcRadius,
                startAngle: .degrees(0.06 * 360 - 28),
                endAngle: .degrees(0.44 * 360 - 28),
                clockwise: false
            )
            context.stroke(
                arc,
                with: .color(design.ink.opacity(0.8)),
                style: StrokeStyle(lineWidth: edge * 0.018, lineCap: .round)
            )

        case .split:
            context.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(colors: [design.color(0), design.color(1)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: edge, y: edge)
                )
            )
            var cut = Path()
            cut.move(to: CGPoint(x: 0, y: edge * 0.92))
            cut.addLine(to: CGPoint(x: edge, y: edge * 0.24))
            cut.addLine(to: CGPoint(x: edge, y: edge))
            cut.addLine(to: CGPoint(x: 0, y: edge))
            cut.closeSubpath()
            context.fill(cut, with: .color(design.ground.opacity(design.dark ? 0.88 : 0.92)))

            var line = Path()
            line.move(to: CGPoint(x: 0, y: edge * 0.92))
            line.addLine(to: CGPoint(x: edge, y: edge * 0.24))
            context.stroke(line, with: .color(design.color(2)), lineWidth: edge * 0.035)

            let dotR = edge * 0.08
            context.fill(
                Path(ellipseIn: CGRect(x: edge * 0.74 - dotR, y: edge * 0.26 - dotR, width: dotR * 2, height: dotR * 2)),
                with: .color(design.color(3))
            )
        }

        // The title in at most two lines, as small as 0.45 of its size before
        // it is cut short, on a scrim as tall as it needs (titleBlock)
        let inset = edge * 0.075
        let width = edge - 2 * inset
        let displayTitle = title.isEmpty ? "Playlist" : title
        let endless: CGFloat = 100_000
        var step = 0
        var resolved = titleText(displayTitle, size: edge * 0.115, ink: design.ink, in: context)
        var twoLines: CGFloat = 0
        var textHeight: CGFloat = 0
        while true {
            twoLines = 2 * resolved.measure(in: CGSize(width: endless, height: endless)).height
            textHeight = resolved.measure(in: CGSize(width: width, height: endless)).height
            if textHeight <= twoLines + 1 || step >= 11 { break }
            step += 1
            let scale = 1 - 0.05 * CGFloat(step)
            resolved = titleText(displayTitle, size: edge * 0.115 * scale, ink: design.ink, in: context)
        }
        textHeight = min(textHeight, twoLines)
        let blockH = edge * 0.16 + textHeight + inset
        let top = edge - blockH
        context.fill(
            Path(CGRect(x: 0, y: top, width: edge, height: blockH)),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: design.ground.opacity(0), location: 0),
                    .init(color: design.ground.opacity(0.72), location: 0.5),
                    .init(color: design.ground.opacity(0.92), location: 1),
                ]),
                startPoint: CGPoint(x: 0, y: top),
                endPoint: CGPoint(x: 0, y: edge)
            )
        )
        context.draw(
            resolved,
            in: CGRect(x: inset, y: top + edge * 0.16, width: width, height: textHeight + 1)
        )
    }

    private static func titleText(
        _ title: String,
        size: CGFloat,
        ink: Color,
        in context: GraphicsContext
    ) -> GraphicsContext.ResolvedText {
        let font = Font.custom(Appearance.fontFamily, fixedSize: max(1, size.rounded())).weight(.black)
        return context.resolve(Text(title).font(font).foregroundStyle(ink))
    }

    @MainActor
    static func renderJPEG(designIndex: Int, title: String, seeds: [Color]) -> Data? {
        let edge: CGFloat = 640
        let renderer = ImageRenderer(
            content: PlaylistCoverPreview(designIndex: designIndex, title: title, seeds: seeds)
                .frame(width: edge, height: edge)
        )
        renderer.scale = 1
        return renderer.uiImage?.jpegData(compressionQuality: 0.86)
    }
}
