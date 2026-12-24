// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

final class TimingPolicyTests: XCTestCase {
    func testSupportsDeviceJapaneseScriptAndLanguageFiltering() {
        let jp = Lyrics(lines: [LyricLine(text: "夜空に輝く星")], synchronized: false)
        XCTAssertTrue(TimingPolicy.supportsDeviceJapanese(jp))

        let mixed = Lyrics(lines: [LyricLine(text: "君は Love きゃ 2026")], synchronized: false)
        XCTAssertTrue(TimingPolicy.supportsDeviceJapanese(mixed))

        let withGreek = Lyrics(lines: [LyricLine(text: "君とαの世界へ")], synchronized: false)
        XCTAssertTrue(TimingPolicy.supportsDeviceJapanese(withGreek))

        let english = Lyrics(lines: [LyricLine(text: "Hello world tonight")], synchronized: false)
        XCTAssertFalse(TimingPolicy.supportsDeviceJapanese(english))

        let chinese = Lyrics(lines: [LyricLine(text: "我爱你世界和平")], synchronized: false)
        XCTAssertFalse(TimingPolicy.supportsDeviceJapanese(chinese))

        let korean = Lyrics(lines: [LyricLine(text: "안녕 世界 は")], synchronized: false)
        XCTAssertFalse(TimingPolicy.supportsDeviceJapanese(korean))

        let wrongTag = Lyrics(lines: [LyricLine(text: "君は空へ")], synchronized: false, language: "en")
        XCTAssertFalse(TimingPolicy.supportsDeviceJapanese(wrongTag))

        let jaTag = Lyrics(lines: [LyricLine(text: "君は空へ")], synchronized: false, language: "ja-JP")
        XCTAssertTrue(TimingPolicy.supportsDeviceJapanese(jaTag))
    }

    func testSupportsDeviceLatinTakesLatinLettersOnly() {
        func latin(_ lines: LyricLine...) -> Bool {
            TimingPolicy.supportsDeviceLatin(Lyrics(lines: lines, synchronized: true))
        }
        XCTAssertTrue(latin(LyricLine(text: "Hello world, 2026!")))
        XCTAssertTrue(latin(LyricLine(text: "Où est l’été ?"), LyricLine(text: "straßen")))
        XCTAssertFalse(latin(LyricLine(text: "Hello"), LyricLine(text: "君は空へ")))
        XCTAssertFalse(latin(LyricLine(text: "Привет")))
        XCTAssertFalse(latin(LyricLine(text: "안녕 hello")))
        XCTAssertFalse(latin(LyricLine(text: "♪ 123")))
        XCTAssertFalse(latin())
    }

    func testApplyTimedUpdatesLinesWordsAndRests() {
        let source = Lyrics(lines: [
            LyricLine(startMs: 1000, endMs: 3000, text: "君は空"),
            LyricLine(startMs: 12_000, endMs: 15_000, text: "夢を見る"),
        ], synchronized: true, language: "ja", provider: "LRCLIB")

        let output = DeviceTimingOutput(lines: [
            DeviceTimingLine(start: 1500, end: 3200, heard: true, confidence: 0.9, words: [
                DeviceTimingWord(at: 0, length: 2, start: 1500, end: 2300),
                DeviceTimingWord(at: 2, length: 1, start: 2300, end: 3200),
            ]),
            DeviceTimingLine(start: 12_500, end: 14_500, heard: true, confidence: 0.9, words: [
                DeviceTimingWord(at: 0, length: 2, start: 12_500, end: 13_500),
                DeviceTimingWord(at: 2, length: 2, start: 13_500, end: 14_500),
            ]),
        ], confidence: 0.9, anchored: true, offset: 500, backend: "rten-cpu")

        let applied = TimingPolicy.applyTimed(lyrics: source, rows: [0, 1], result: output,
                                              durationMs: 25_000, correcting: true)!
        XCTAssertEqual(applied.byMs, 500)
        XCTAssertEqual(applied.worded, 2)
        XCTAssertTrue(applied.isAnyBetter)
        XCTAssertEqual(applied.lyrics.timing, .word)
        XCTAssertTrue(applied.lyrics.lines.contains(where: \.rest)) // rest inserted in 3200..12500 gap
    }

    func testPlausibleUntimedAndSuspectClock() {
        let source = Lyrics(lines: [
            LyricLine(text: "一行目"),
            LyricLine(text: "二行目"),
            LyricLine(text: "三行目"),
            LyricLine(text: "四行目"),
        ], synchronized: false)

        let pinnedWeak = DeviceTimingOutput(lines: [
            DeviceTimingLine(start: 50, end: 2000, heard: true, confidence: 0.55),
            DeviceTimingLine(start: 3000, end: 5000, heard: true, confidence: 0.55),
            DeviceTimingLine(start: 6000, end: 8000, heard: true, confidence: 0.55),
            DeviceTimingLine(start: 8500, end: 9950, heard: true, confidence: 0.55),
        ], confidence: 0.55)
        XCTAssertTrue(TimingPolicy.suspectUntimedClock(pinnedWeak, rows: 4, durationMs: 10_000))
        XCTAssertFalse(TimingPolicy.plausibleUntimed(lyrics: source, rows: [0, 1, 2, 3],
                                                     result: pinnedWeak, durationMs: 10_000))

        let clean = DeviceTimingOutput(lines: [
            DeviceTimingLine(start: 1000, end: 2500, heard: true, confidence: 0.85),
            DeviceTimingLine(start: 3000, end: 4500, heard: true, confidence: 0.85),
            DeviceTimingLine(start: 5000, end: 6500, heard: true, confidence: 0.85),
            DeviceTimingLine(start: 7000, end: 8500, heard: true, confidence: 0.85),
        ], confidence: 0.85)
        XCTAssertTrue(TimingPolicy.plausibleUntimed(lyrics: source, rows: [0, 1, 2, 3],
                                                    result: clean, durationMs: 10_000))
    }

    func testAssessGuidedTriggersPass2ForLargeMoveAndAcceptsConfirmedShift() {
        let source = Lyrics(lines: [
            LyricLine(startMs: 1000, endMs: 3000, text: "あいうえ"),
            LyricLine(startMs: 4000, endMs: 6000, text: "かきくけ"),
            LyricLine(startMs: 7000, endMs: 9000, text: "さしすせ"),
            LyricLine(startMs: 10_000, endMs: 12_000, text: "たちつて"),
        ], synchronized: true)

        func makePass(shift: Int, offset: Int) -> DeviceTimingOutput {
            let lines = source.lines.map { line -> DeviceTimingLine in
                let s = line.startMs + offset + shift
                let e = line.endMs + offset + shift
                return DeviceTimingLine(start: s, end: e, heard: true, confidence: 0.85, words: [
                    DeviceTimingWord(at: 0, length: 2, start: s, end: s + 800),
                    DeviceTimingWord(at: 2, length: 2, start: s + 800, end: e),
                ])
            }
            return DeviceTimingOutput(lines: lines, confidence: 0.85, anchored: true, backend: "rten-cpu")
        }

        // Uniform +600 ms shift exceeds 350 ms threshold -> requires Pass 2.
        let pass1 = makePass(shift: 0, offset: 600)
        let firstAssessment = TimingPolicy.assessGuided(source: source, rows: [0, 1, 2, 3],
                                                        first: pass1, durationMs: 20_000)
        XCTAssertEqual(firstAssessment.status, .checkLargeMove)

        // Confirming with +10 ms shifted Pass 2 accepts the shift.
        let pass2 = makePass(shift: 10, offset: 600)
        let confirmed = TimingPolicy.assessGuided(source: source, rows: [0, 1, 2, 3],
                                                  first: pass1, durationMs: 20_000,
                                                  check: pass2, checkShiftMs: 10)
        XCTAssertEqual(confirmed.status, .applied)
        XCTAssertEqual(confirmed.lyrics?.lines.first?.startMs, 1600)

        // Disagreeing Pass 2 rejects the move.
        let badPass2 = makePass(shift: 10, offset: 1200)
        let rejected = TimingPolicy.assessGuided(source: source, rows: [0, 1, 2, 3],
                                                 first: pass1, durationMs: 20_000,
                                                 check: badPass2, checkShiftMs: 10)
        XCTAssertEqual(rejected.status, .disagree)
    }
}
