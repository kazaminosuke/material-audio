// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import XCTest
@testable import MaterialAudio

/// What a lyric line leaves on the screen, by its pixels.
@MainActor
final class LyricDrawingTests: XCTestCase {
    private struct Picture {
        let width: Int
        let height: Int
        let pixels: [UInt8]

        subscript(x: Int, y: Int) -> (red: Int, green: Int, blue: Int, alpha: Int) {
            let at = (y * width + x) * 4
            return (Int(pixels[at]), Int(pixels[at + 1]), Int(pixels[at + 2]), Int(pixels[at + 3]))
        }

        /// how many pixels in the rows and columns pass
        func count(x: Range<Int>? = nil, y: Range<Int>? = nil,
                   where passes: ((red: Int, green: Int, blue: Int, alpha: Int)) -> Bool = { $0.alpha > 100 }) -> Int {
            var total = 0
            for row in y ?? 0 ..< height {
                for column in x ?? 0 ..< width where passes(self[column, row]) { total += 1 }
            }
            return total
        }

        var inkedRows: [Int] { (0 ..< height).filter { count(y: $0 ..< $0 + 1) > 0 } }
        var inkedColumns: [Int] { (0 ..< width).filter { count(x: $0 ..< $0 + 1) > 0 } }
    }

    private func draw(_ text: String, width: CGFloat = 500, alignment: HorizontalAlignment = .leading,
                      words: [LyricWord] = [], ruby: [SongLyrics.Ruby] = [], at position: Double = 0) throws -> Picture {
        let line = LyricCanvas(text: text, fontSize: 40, weight: .bold, alignment: alignment,
                               color: Color(.sRGB, red: 1, green: 0, blue: 0), upcomingColor: Color(.sRGB, red: 0, green: 0, blue: 1),
                               words: words, ruby: ruby, positionMs: position)
        return try render(line.measured.frame(width: width))
    }

    private func render(_ view: some View) throws -> Picture {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Picture(width: image.width, height: image.height, pixels: pixels)
    }

    func testAPlainLineIsWhollyThere() throws {
        let picture = try draw("The quick brown fox")
        XCTAssertGreaterThan(picture.count(), 2500, "the glyphs are drawn, not a trace of them")
        let columns = picture.inkedColumns
        XCTAssertLessThan(try XCTUnwrap(columns.first), 8)
        XCTAssertGreaterThan(try XCTUnwrap(columns.last), 300)
        // upright: the bar of a T is above its stem
        let letter = try draw("T")
        let rows = letter.inkedRows
        let top = try XCTUnwrap(rows.first), bottom = try XCTUnwrap(rows.last)
        XCTAssertGreaterThan(letter.count(y: top ..< top + 4), letter.count(y: bottom - 3 ..< bottom + 1) * 2)
    }

    func testItIsTheSameTextSwiftUIWouldDraw() throws {
        for text in ["Hello world", "君の名前を呼ぶ", "ガギグゲゴ パピプペポ"] {
            let drawn = try draw(text)
            let usual = try render(Text(text).styledFont(size: 40, weight: .bold)
                .foregroundStyle(Color(.sRGB, red: 1, green: 0, blue: 0)).fixedSize())
            XCTAssertEqual(Double(drawn.count()), Double(usual.count()), accuracy: Double(usual.count()) * 0.15, text)
            let ours = drawn.inkedRows, theirs = usual.inkedRows
            XCTAssertEqual(Double(ours.count), Double(theirs.count), accuracy: 3, text)
        }
    }

    func testALongLineBreaksAndEveryRowIsDrawn() throws {
        let text = "君の名前を呼ぶたびに胸の奥で何かが光る 夜明けまで歩こう"
        let wide = try draw(text, width: 1600), narrow = try draw(text, width: 300)
        XCTAssertGreaterThan(narrow.height, wide.height * 3)
        XCTAssertEqual(Double(narrow.count()), Double(wide.count()), accuracy: Double(wide.count()) * 0.05)
        // the lines stand apart, and none leaves the picture
        let rows = Set(narrow.inkedRows)
        let gaps = (1 ..< narrow.height).filter { rows.contains($0 - 1) && !rows.contains($0) }.count
        XCTAssertGreaterThanOrEqual(gaps, 3)
        let split = try draw("上の行\n下の行", width: 1600)
        XCTAssertGreaterThanOrEqual(split.height, wide.height * 2)
        XCTAssertGreaterThan(split.count(y: 0 ..< split.height / 2), 300)
        XCTAssertGreaterThan(split.count(y: split.height / 2 ..< split.height), 300)
    }

    func testAlignment() throws {
        let left = try draw("右", alignment: .leading), right = try draw("右", alignment: .trailing)
        XCTAssertLessThan(try XCTUnwrap(left.inkedColumns.last), 60)
        XCTAssertGreaterThan(try XCTUnwrap(right.inkedColumns.first), 440)
    }

    func testReadingsStandOverTheirWords() throws {
        let text = "夜明けの空"
        let plain = try draw(text)
        let read = try draw(text, ruby: [.init(at: 0, length: 3, kana: "よあけ"), .init(at: 4, length: 1, kana: "そら")])
        let over = read.height - plain.height
        XCTAssertGreaterThan(over, 10)
        XCTAssertGreaterThan(read.count(x: 0 ..< 120, y: 0 ..< over), 60, "よあけ")
        XCTAssertGreaterThan(read.count(x: 155 ..< 205, y: 0 ..< over), 40, "そら")
        XCTAssertEqual(read.count(x: 125 ..< 150, y: 0 ..< over - 2), 0, "nothing over の")
        XCTAssertEqual(Double(read.count(y: over ..< read.height)), Double(plain.count()), accuracy: Double(plain.count()) * 0.05)
    }

    func testRomajiAndTranslationAreDrawn() throws {
        let red = Color(.sRGB, red: 1, green: 0, blue: 0)
        let romaji = try render(LyricNotes(romaji: "yoake no sora", size: 24, color: red).frame(width: 400))
        XCTAssertGreaterThan(romaji.count { $0.alpha > 100 && $0.red > 100 }, 500)
        let both = try render(LyricNotes(romaji: "yoake no sora", translation: "the sky at dawn", size: 24, color: red).frame(width: 400))
        XCTAssertGreaterThan(both.height, romaji.height + 20)
        XCTAssertGreaterThan(both.count(y: romaji.height + 2 ..< both.height), 500)
    }

    func testTheHighlightRunsAlongTheWords() throws {
        let text = "あいうえお"
        let words = (0 ..< 5).map { LyricWord(startMs: $0 * 1000, endMs: ($0 + 1) * 1000, at: $0, length: 1) }
        let isSung = { (pixel: (red: Int, green: Int, blue: Int, alpha: Int)) in pixel.alpha > 100 && pixel.red > pixel.blue }
        let isComing = { (pixel: (red: Int, green: Int, blue: Int, alpha: Int)) in pixel.alpha > 100 && pixel.blue > pixel.red }
        let before = try draw(text, words: words, at: -10)
        XCTAssertEqual(before.count(where: isSung), 0)
        XCTAssertGreaterThan(before.count(where: isComing), 1000, "what is to come is readable")
        let middle = try draw(text, words: words, at: 2500)
        XCTAssertGreaterThan(middle.count(x: 0 ..< 80, where: isSung), 300)
        XCTAssertEqual(middle.count(x: 0 ..< 80, where: isComing), 0)
        XCTAssertGreaterThan(middle.count(x: 120 ..< 200, where: isComing), 300)
        XCTAssertEqual(middle.count(x: 122 ..< 200, where: isSung), 0)
        let after = try draw(text, words: words, at: 6000)
        XCTAssertEqual(after.count(where: isComing), 0)
        XCTAssertEqual(Double(after.count(where: isSung)), Double(before.count(where: isComing)), accuracy: Double(before.count(where: isComing)) * 0.12)
    }

    func testTheHighlightCrossesALineBreak() throws {
        let text = "いちにさんしごろくしちはちきゅうじゅう"
        let half = (text as NSString).length / 2
        let words = [LyricWord(startMs: 0, endMs: 1000, at: 0, length: half),
                     LyricWord(startMs: 1000, endMs: 2000, at: half, length: (text as NSString).length - half)]
        let picture = try draw(text, width: 420, words: words, at: 1000)
        XCTAssertGreaterThan(picture.count(y: 0 ..< picture.height / 3) { $0.alpha > 100 && $0.red > $0.blue }, 400)
        XCTAssertGreaterThan(picture.count(y: picture.height * 2 / 3 ..< picture.height) { $0.alpha > 100 && $0.blue > $0.red }, 200)
    }

    func testEmojiKeepTheirColours() throws {
        let picture = try draw("🍀 歌")
        XCTAssertGreaterThan(picture.count { $0.alpha > 100 && $0.green > $0.red + 30 }, 200)
        XCTAssertGreaterThan(picture.count { $0.alpha > 100 && $0.red > 200 && $0.green < 40 }, 150)
    }
}
