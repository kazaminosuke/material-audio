// SPDX-License-Identifier: GPL-3.0-or-later
import CoreText
import SwiftUI
import UIKit

/// Shaped multi-row CoreText layout for one lyric line, its furigana ruby runs,
/// and its word-timing sweep spans (src/render/LyricTextItem.cpp).
private final class LyricShapedLine: @unchecked Sendable {
    struct VisualRow {
        let ctLine: CTLine
        let textStart: Int
        let textEnd: Int
        let advanceBefore: CGFloat
        let advance: CGFloat
        let x: CGFloat
        let y: CGFloat
        let ascent: CGFloat
        let height: CGFloat
    }

    struct KanaRun {
        let ctLine: CTLine
        let x: CGFloat
        let y: CGFloat
        let ascent: CGFloat
        let rowIndex: Int
    }

    struct SweepRun {
        let beginMs: Double
        let endMs: Double
        let from: CGFloat
        let to: CGFloat
    }

    let rows: [VisualRow]
    let kana: [KanaRun]
    let runs: [SweepRun]
    let totalHeight: CGFloat
    let totalAdvance: CGFloat
    let softness: CGFloat
    let width: CGFloat

    /// How tall the kana are beside the words they sit over (LyricTextItem::RubyScale).
    static let rubyScale: CGFloat = 0.44
    static let edgeSteps = 7

    init(text: String, fontSize: CGFloat, weight: UIFont.Weight, alignment: HorizontalAlignment,
         ruby: [SongLyrics.Ruby], words: [LyricWord], width: CGFloat) {
        self.width = max(1, width)
        self.softness = fontSize * 0.8

        let mainFont = Self.resolveFont(size: fontSize, weight: weight)
        let smallFont = Self.resolveFont(size: max(1, (fontSize * Self.rubyScale).rounded()), weight: weight)
        let over: CGFloat = ruby.isEmpty ? 0 : ceil(smallFont.lineHeight * 0.9)

        guard !text.isEmpty, width > 0 else {
            self.rows = []
            self.kana = []
            self.runs = []
            self.totalHeight = 0
            self.totalAdvance = 0
            return
        }

        let nsText = text as NSString
        let utf16Count = nsText.length
        let attributed = NSAttributedString(string: text, attributes: [
            .font: mainFont,
            .foregroundColor: UIColor.white
        ])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)

        var builtRows: [VisualRow] = []
        var cursor = 0
        var y: CGFloat = 0
        var cumulativeAdvance: CGFloat = 0

        while cursor < utf16Count {
            var count = CTTypesetterSuggestLineBreak(typesetter, cursor, Double(self.width))
            if count <= 0 { count = 1 }
            // Split explicitly on embedded newlines if present.
            let lineRange = nsText.range(of: "\n", options: [], range: NSRange(location: cursor, length: count))
            if lineRange.location != NSNotFound {
                count = max(1, lineRange.location - cursor + 1)
            }
            let ctLine = CTTypesetterCreateLine(typesetter, CFRange(location: cursor, length: count))
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let rawAdvance = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading))
            let trailingWS = CGFloat(CTLineGetTrailingWhitespaceWidth(ctLine))
            let rowAdvance = max(0, rawAdvance - trailingWS)
            let rowHeight = ceil(max(mainFont.lineHeight, ascent + descent + max(0, leading)))

            y += over
            let rowX: CGFloat
            switch alignment {
            case .trailing: rowX = max(0, self.width - rowAdvance)
            case .center: rowX = max(0, (self.width - rowAdvance) / 2)
            default: rowX = 0
            }

            builtRows.append(VisualRow(
                ctLine: ctLine,
                textStart: cursor,
                textEnd: cursor + count,
                advanceBefore: cumulativeAdvance,
                advance: rowAdvance,
                x: rowX,
                y: y,
                ascent: ascent,
                height: rowHeight
            ))
            cumulativeAdvance += rowAdvance
            y += rowHeight
            cursor += count
        }

        var builtKana: [KanaRun] = []
        if over > 0 {
            for mark in ruby {
                let start = mark.at
                let end = mark.at + mark.length
                guard start >= 0, end > start, end <= utf16Count, !mark.kana.isEmpty else { continue }
                guard let rowIndex = builtRows.firstIndex(where: { start >= $0.textStart && start < $0.textEnd }) else {
                    continue
                }
                let row = builtRows[rowIndex]
                let clippedEnd = min(end, row.textEnd)
                let fromX = row.x + CTLineGetOffsetForStringIndex(row.ctLine, start, nil)
                let toX = row.x + CTLineGetOffsetForStringIndex(row.ctLine, clippedEnd, nil)
                let kanaAttr = NSAttributedString(string: mark.kana, attributes: [
                    .font: smallFont,
                    .foregroundColor: UIColor.white
                ])
                let kanaLine = CTLineCreateWithAttributedString(kanaAttr)
                var kAscent: CGFloat = 0
                var kDescent: CGFloat = 0
                var kLeading: CGFloat = 0
                let wide = CGFloat(CTLineGetTypographicBounds(kanaLine, &kAscent, &kDescent, &kLeading))
                let clampedX = min(max((fromX + toX - wide) / 2, 0), max(0, self.width - wide))
                builtKana.append(KanaRun(
                    ctLine: kanaLine,
                    x: clampedX,
                    y: row.y - over + 1,
                    ascent: kAscent,
                    rowIndex: rowIndex
                ))
            }
        }

        func advanceAt(_ offset: Int) -> CGFloat {
            guard let row = builtRows.first(where: { offset <= $0.textEnd }) ?? builtRows.last else { return 0 }
            if offset >= row.textEnd { return row.advanceBefore + row.advance }
            let localX = CTLineGetOffsetForStringIndex(row.ctLine, max(row.textStart, offset), nil)
            return row.advanceBefore + min(max(localX, 0), row.advance)
        }

        var builtRuns: [SweepRun] = []
        for word in words {
            guard word.endMs > word.startMs, word.at >= 0, word.length > 0,
                  word.at + word.length <= utf16Count else { continue }
            let from = advanceAt(word.at)
            let to = advanceAt(word.at + word.length)
            guard to > from else { continue }
            if let last = builtRuns.last,
               last.beginMs == Double(word.startMs),
               last.endMs == Double(word.endMs) {
                builtRuns[builtRuns.count - 1] = SweepRun(
                    beginMs: last.beginMs,
                    endMs: last.endMs,
                    from: last.from,
                    to: max(last.to, to)
                )
            } else {
                builtRuns.append(SweepRun(
                    beginMs: Double(word.startMs),
                    endMs: Double(word.endMs),
                    from: from,
                    to: to
                ))
            }
        }

        self.rows = builtRows
        self.kana = builtKana
        self.runs = builtRuns
        self.totalHeight = y
        self.totalAdvance = cumulativeAdvance
    }

    func sungAdvance(at positionMs: Double) -> CGFloat {
        guard !runs.isEmpty else { return 0 }
        var low = 0
        var high = runs.count
        while low < high {
            let mid = (low + high) / 2
            if runs[mid].beginMs <= positionMs {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low > 0 else { return 0 }
        let current = runs[low - 1]
        let span = max(1.0, current.endMs - current.beginMs)
        let progress = min(max((positionMs - current.beginMs) / span, 0), 1)
        return current.from + (current.to - current.from) * CGFloat(progress)
    }

    private static func resolveFont(size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let base = UIFont(name: "Google Sans Flex", size: size) ?? UIFont.systemFont(ofSize: size, weight: weight)
        let descriptor = base.fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight]
        ])
        return UIFont(descriptor: descriptor, size: size)
    }
}

/// Shared LRU cache of shaped lyric lines so Layout.sizeThatFits and Canvas share
/// the exact same CoreText shaping without re-shaping on 60 fps sweep frames.
private final class LyricShapeCache: @unchecked Sendable {
    static let shared = LyricShapeCache()

    struct Key: Hashable {
        let text: String
        let fontSizeTenths: Int
        let weightRaw: Int
        let alignmentTag: Int
        let widthHalfPt: Int
        let rubyKey: String
        let wordCount: Int
        let wordsHash: Int
    }

    private let lock = NSLock()
    private var entries: [Key: LyricShapedLine] = [:]
    private var order: [Key] = []
    private let limit = 256

    func shaped(text: String, fontSize: CGFloat, weight: Font.Weight, alignment: HorizontalAlignment,
                ruby: [SongLyrics.Ruby], words: [LyricWord], width: CGFloat) -> LyricShapedLine {
        let uiWeight = Self.uiWeight(weight)
        let alignTag = alignment == .trailing ? 2 : (alignment == .center ? 1 : 0)
        let rubySignature = ruby.isEmpty ? "" : ruby.map { "\($0.at):\($0.length):\($0.kana)" }.joined(separator: "|")
        var hasher = Hasher()
        for word in words {
            hasher.combine(word.at)
            hasher.combine(word.length)
            hasher.combine(word.startMs)
            hasher.combine(word.endMs)
        }
        let key = Key(
            text: text,
            fontSizeTenths: Int((fontSize * 10).rounded()),
            weightRaw: Int((uiWeight.rawValue * 1000).rounded()),
            alignmentTag: alignTag,
            widthHalfPt: max(1, Int((width * 2).rounded())),
            rubyKey: rubySignature,
            wordCount: words.count,
            wordsHash: hasher.finalize()
        )
        lock.lock()
        if let hit = entries[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        let created = LyricShapedLine(
            text: text,
            fontSize: fontSize,
            weight: uiWeight,
            alignment: alignment,
            ruby: ruby,
            words: words,
            width: width
        )
        lock.lock()
        if let hit = entries[key] {
            lock.unlock()
            return hit
        }
        entries[key] = created
        order.append(key)
        if order.count > limit {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
        lock.unlock()
        return created
    }

    private static func uiWeight(_ weight: Font.Weight) -> UIFont.Weight {
        switch weight {
        case .ultraLight: return .ultraLight
        case .thin: return .thin
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        default: return .bold
        }
    }
}

/// Deterministic height layout backed by CoreText shaping so LyricLineView never
/// jumps height on scroll.
private struct LyricMeasuredLayout: Layout {
    let text: String
    let fontSize: CGFloat
    let weight: Font.Weight
    let alignment: HorizontalAlignment
    let ruby: [SongLyrics.Ruby]
    let words: [LyricWord]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let targetWidth = max(1, proposal.width ?? 320)
        let shaped = LyricShapeCache.shared.shaped(
            text: text,
            fontSize: fontSize,
            weight: weight,
            alignment: alignment,
            ruby: ruby,
            words: words,
            width: targetWidth
        )
        return CGSize(width: targetWidth, height: max(1, shaped.totalHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }
}

/// One lyric text block with optional furigana ruby and single-line-isolated
/// 60 fps word-by-word karaoke sweep (qml/player/LyricText.qml).
struct LyricText: View {
    @Environment(AppModel.self) private var app
    @Environment(\.stillness) private var still

    var text: String
    var fontSize: CGFloat
    var weight: Font.Weight
    var alignment: HorizontalAlignment
    var color: Color
    var upcomingColor: Color
    var timedRow: Int
    var words: [LyricWord]
    var ruby: [SongLyrics.Ruby]
    var inViewport: Bool
    var background: Bool

    init(
        text: String,
        fontSize: CGFloat = 22,
        weight: Font.Weight = .bold,
        alignment: HorizontalAlignment = .leading,
        color: Color = .primary,
        upcomingColor: Color = .primary.opacity(0.44),
        timedRow: Int = -1,
        words: [LyricWord] = [],
        ruby: [SongLyrics.Ruby] = [],
        inViewport: Bool = true,
        background: Bool = false
    ) {
        self.text = text
        self.fontSize = fontSize
        self.weight = weight
        self.alignment = alignment
        self.color = color
        self.upcomingColor = upcomingColor
        self.timedRow = timedRow
        self.words = words
        self.ruby = ruby
        self.inViewport = inViewport
        self.background = background
    }

    private var wordHighlight: Bool { timedRow >= 0 && !words.isEmpty }
    private var clockRunning: Bool {
        wordHighlight && app.player.playing && inViewport && !still.performance
    }

    var body: some View {
        // Subscribe to observable position/offset only while paused (matching
        // LyricText.qml's `audioPosition`), so seeking while paused repaints
        // without invalidating views during 60 fps playback.
        let staticPosition: Double = wordHighlight && !clockRunning
            ? Double(app.player.positionMs - app.lyrics.offsetMs)
            : 0
        LyricMeasuredLayout(
            text: text,
            fontSize: fontSize,
            weight: weight,
            alignment: alignment,
            ruby: ruby,
            words: wordHighlight ? words : []
        ) {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !clockRunning)) { _ in
                let playhead = wordHighlight ? (clockRunning ? app.lyrics.playheadMs() : staticPosition) : 0
                LyricCanvas(
                    text: text,
                    fontSize: fontSize,
                    weight: weight,
                    alignment: alignment,
                    color: color,
                    upcomingColor: upcomingColor,
                    words: wordHighlight ? words : [],
                    ruby: ruby,
                    positionMs: playhead
                )
            }
        }
        .accessibilityLabel(text)
    }
}

/// A lyric line as it stands at one moment; with `words`, what is sung by then
/// is in `color` and the rest in `upcomingColor`.
struct LyricCanvas: View {
    var text: String
    var fontSize: CGFloat
    var weight: Font.Weight
    var alignment: HorizontalAlignment
    var color: Color
    var upcomingColor: Color
    var words: [LyricWord]
    var ruby: [SongLyrics.Ruby]
    var positionMs: Double

    /// The same line as tall as it wants to be, for the tests.
    var measured: some View {
        LyricMeasuredLayout(text: text, fontSize: fontSize, weight: weight, alignment: alignment,
                            ruby: ruby, words: words) { self }
    }

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let shaped = LyricShapeCache.shared.shaped(
                text: text,
                fontSize: fontSize,
                weight: weight,
                alignment: alignment,
                ruby: ruby,
                words: words,
                width: size.width
            )
            draw(shaped: shaped, positionMs: positionMs, in: &context, size: size)
        }
    }

    private func draw(shaped: LyricShapedLine, positionMs: Double, in context: inout GraphicsContext, size: CGSize) {
        guard !shaped.rows.isEmpty else { return }
        let timed = !shaped.runs.isEmpty
        let sungUI = UIColor(color)
        let upcomingUI = UIColor(upcomingColor)

        context.withCGContext { cg in
            cg.saveGState()
            cg.setAllowsAntialiasing(true)
            cg.setShouldAntialias(true)
            cg.setAllowsFontSmoothing(false)

            if !timed {
                drawAll(shaped: shaped, color: sungUI, in: cg)
                cg.restoreGState()
                return
            }

            // Base pass in upcoming color
            drawAll(shaped: shaped, color: upcomingUI, in: cg)

            // Swept pass row by row with a single smooth gradient transparency mask
            // (eliminating 7x glyph redraws and banding while matching LyricTextItem).
            let sung = shaped.sungAdvance(at: positionMs)
            guard sung > 0 else {
                cg.restoreGState()
                return
            }

            let maskSpace = CGColorSpaceCreateDeviceRGB()
            let maskColors = [
                UIColor(white: 1, alpha: 1).cgColor,
                UIColor(white: 1, alpha: 0).cgColor
            ] as CFArray
            let edgeGradient = CGGradient(colorsSpace: maskSpace, colors: maskColors, locations: [0, 1])

            for (rowIndex, row) in shaped.rows.enumerated() {
                let sungHere = min(max(sung - row.advanceBefore, 0), row.advance)
                guard sungHere > 0 else { continue }
                let top: CGFloat = rowIndex > 0
                    ? shaped.rows[rowIndex - 1].y + shaped.rows[rowIndex - 1].height
                    : 0
                let bandHeight = row.y + row.height - top
                let edge = min(shaped.softness, min(2 * sungHere, 2 * (row.advance - sungHere)))
                let fromX = row.x + sungHere - edge / 2
                let toX = row.x + sungHere + edge / 2

                if sungHere >= row.advance || edge <= 0.5 {
                    let clipW = sungHere >= row.advance ? size.width - row.x + 2 : max(0, sungHere) + 2
                    cg.saveGState()
                    cg.clip(to: CGRect(x: row.x - 2, y: top, width: clipW, height: bandHeight))
                    drawRow(rowIndex, shaped: shaped, color: sungUI, in: cg)
                    cg.restoreGState()
                } else {
                    let bandRect = CGRect(x: row.x - 2, y: top, width: max(0, toX - (row.x - 2)) + 1, height: bandHeight)
                    cg.saveGState()
                    cg.clip(to: bandRect)
                    cg.beginTransparencyLayer(in: bandRect, auxiliaryInfo: nil)
                    drawRow(rowIndex, shaped: shaped, color: sungUI, in: cg)
                    if let edgeGradient {
                        cg.setBlendMode(.destinationIn)
                        cg.drawLinearGradient(
                            edgeGradient,
                            start: CGPoint(x: fromX, y: top),
                            end: CGPoint(x: toX, y: top),
                            options: [.drawsBeforeStartLocation]
                        )
                    }
                    cg.endTransparencyLayer()
                    cg.restoreGState()
                }
            }
            cg.restoreGState()
        }
    }

    private func drawAll(shaped: LyricShapedLine, color: UIColor, in cg: CGContext) {
        for index in shaped.rows.indices {
            drawRow(index, shaped: shaped, color: color, in: cg)
        }
    }

    private func drawRow(_ rowIndex: Int, shaped: LyricShapedLine, color: UIColor, in cg: CGContext) {
        let row = shaped.rows[rowIndex]
        drawCTLine(row.ctLine, at: CGPoint(x: row.x, y: row.y + row.ascent), color: color, in: cg)
        for kana in shaped.kana where kana.rowIndex == rowIndex {
            drawCTLine(kana.ctLine, at: CGPoint(x: kana.x, y: kana.y + kana.ascent), color: color, in: cg)
        }
    }

    /// The context's y runs down, CoreText's up. Each line is drawn in a space
    /// of its own that is turned over about its baseline, so the glyphs stand
    /// upright and marks above it (dakuten, accents) stay above it.
    private func drawCTLine(_ ctLine: CTLine, at baselineOrigin: CGPoint, color: UIColor, in cg: CGContext) {
        let cgColor = color.cgColor

        cg.saveGState()
        defer { cg.restoreGState() }
        cg.translateBy(x: baselineOrigin.x, y: baselineOrigin.y)
        cg.scaleBy(x: 1, y: -1)
        cg.textMatrix = .identity
        cg.textPosition = .zero
        cg.setTextDrawingMode(.fill)
        cg.setFillColor(cgColor)

        for run in CTLineGetGlyphRuns(ctLine) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let value = attributes[kCTFontAttributeName as String] else { continue }
            let font = value as! CTFont
            if CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs) {
                // An emoji keeps its colours and takes only the transparency.
                cg.saveGState()
                cg.setAlpha(cgColor.alpha)
                CTRunDraw(run, cg, CFRange(location: 0, length: 0))
                cg.restoreGState()
                cg.textPosition = .zero
            } else {
                var glyphs = [CGGlyph](repeating: 0, count: count)
                var positions = [CGPoint](repeating: .zero, count: count)
                CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                // Unlike CGContext.showGlyphs with a CGFont, this keeps the
                // weight of a variable font.
                CTFontDrawGlyphs(font, glyphs, positions, count, cg)
            }
        }
    }
}
