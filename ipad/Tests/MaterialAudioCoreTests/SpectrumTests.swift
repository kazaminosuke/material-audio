// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import MaterialAudioCore

/// The PC's tests of its visualizers (tests/tst_spectrum.cpp) against the iPad's.
final class SpectrumTests: XCTestCase {
    private let full = [Float](repeating: 1, count: 48)

    func testANarrowPeakSurvivesReduction() {
        for count in [24, 32] {
            for source in 0 ..< 48 {
                var levels = [Float](repeating: 0, count: 48)
                levels[source] = 1
                let mapped = SpectrumShaping.bassExpanded(levels, perSide: count)
                XCTAssertEqual(mapped.count, count)
                XCTAssertGreaterThanOrEqual(mapped.max()!, 0.5, "band \(source) vanished at \(count) bars")
            }
        }
        XCTAssertEqual(SpectrumShaping.bassExpanded([], perSide: 24), [])
        XCTAssertEqual(SpectrumShaping.bassExpanded([0.25, 0.5], perSide: 1), [0.25])
    }

    func testTheCompactMeterMixesRmsAndPeak() {
        var levels = [Float](repeating: 0, count: 48)
        levels[0] = 1
        let meter = SpectrumShaping.compact(levels, count: 6)
        XCTAssertEqual(meter.count, 6)
        XCTAssertEqual(meter[0], Float(1.0 / 8).squareRoot() * 0.72 + 0.28, accuracy: 1e-5)
        XCTAssertEqual(meter[1], 0)
    }

    func testTheLoadingPulseSweepsAcrossThenWaits() {
        let start = SpectrumShaping.loadingPulse(count: 48, phase: 0.1)
        let end = SpectrumShaping.loadingPulse(count: 48, phase: 0.9)
        XCTAssertGreaterThan(start.first!, start.last!)
        XCTAssertGreaterThan(end.last!, end.first!)
        XCTAssertGreaterThanOrEqual(start.min()!, 0.06 - 1e-6)
        XCTAssertLessThan(SpectrumShaping.loadingPulse(count: 48, phase: 0.9, rest: 0.22).max()!, 0.07)
        XCTAssertGreaterThan(SpectrumShaping.loadingPulse(count: 48, phase: 0.4, rest: 0.22).max()!, 0.8)
    }

    func testARingPulsesDownBothSidesThenWaits() {
        let bars = 72
        func peak(_ levels: [Float]) -> Int { levels.prefix(bars / 2).enumerated().max { $0.element < $1.element }!.offset }
        let early = SpectrumShaping.ringLoadingPulse(count: bars, phase: 0.1, rest: 0.45)
        XCTAssertEqual(early.count, bars)
        for index in 0 ..< bars / 2 { XCTAssertEqual(early[index], early[bars - 1 - index], accuracy: 1e-6) }
        let later = SpectrumShaping.ringLoadingPulse(count: bars, phase: 0.4, rest: 0.45)
        XCTAssertGreaterThan(peak(later), peak(early))
        XCTAssertGreaterThan(later.max()!, 0.8)
        XCTAssertLessThan(SpectrumShaping.ringLoadingPulse(count: bars, phase: 0.8, rest: 0.45).max()!, 0.07)
        XCTAssertEqual(SpectrumShaping.ringLoadingPulse(count: 5, phase: 0.3, rest: 0).count, 5)
    }

    func testBarsEaseUpThenRestWhenPaused() {
        let bars = SpectrumBars()
        let style = SpectrumStyle.of(.immersive)
        var time = 0.0
        func run(_ frames: Int, _ bands: [Float], active: Bool = true, style: SpectrumStyle = style) {
            for _ in 0 ..< frames {
                time += 1.0 / 60
                bars.step(to: time, style: style, active: active, bands: bands, loadingPhase: nil)
            }
        }
        run(1, [Float](repeating: 0, count: 48))
        XCTAssertEqual(bars.levels.count, 48)
        run(12, full)
        // full scale everywhere, the bass reaching the top
        XCTAssertEqual(bars.levels[0], 1, accuracy: 0.01)
        let ramp = (0 ..< 48).map { Float($0) / 47 }
        run(40, ramp)
        for index in 0 ..< 48 { XCTAssertEqual(bars.levels[index], bars.levels[47 - index], accuracy: 0.001) }
        // a continuous band keeps its bars, bass on the left
        let continuous = SpectrumStyle.of(.immersive, continuous: true)
        run(40, ramp, style: continuous)
        XCTAssertEqual(bars.levels.count, 48)
        XCTAssertLessThan(bars.levels.first!, bars.levels.last!)
        // garbage stays finite
        run(1, [.nan, .infinity, -1, 2])
        XCTAssertTrue(bars.levels.allSatisfy(\.isFinite))
        // paused bars fall, come to rest within the time a view goes on for, and stay there
        run(20, full)
        XCTAssertEqual(bars.opacity, 1)
        run(1, full, active: false)
        XCTAssertTrue(bars.isMoving, "paused bars fall rather than freeze")
        run(Int(SpectrumBars.settling * 60) - 1, full, active: false)
        XCTAssertFalse(bars.wantsFrames)
        XCTAssertEqual(bars.opacity, 0.4, accuracy: 1e-6)
        let resting = bars.levels
        run(5, full, active: false)
        XCTAssertEqual(bars.levels, resting)
        run(1, full)
        XCTAssertTrue(bars.isMoving)
        XCTAssertTrue(bars.wantsFrames)
    }

    func testAMomentDrawnTwiceIsTheSame() {
        let bars = SpectrumBars()
        let style = SpectrumStyle.of(.compact)
        bars.step(to: 1, style: style, active: true, bands: [Float](repeating: 0, count: 48), loadingPhase: nil)
        bars.step(to: 1.02, style: style, active: true, bands: full, loadingPhase: nil)
        let levels = bars.levels
        bars.step(to: 1.02, style: style, active: true, bands: full, loadingPhase: nil)
        XCTAssertEqual(bars.levels, levels)
    }

    func testOneThatAppearsPausedStartsDim() {
        let bars = SpectrumBars()
        bars.step(to: 1, style: .of(.compact), active: false, bands: full, loadingPhase: nil)
        XCTAssertEqual(bars.opacity, 0.45)
        XCTAssertFalse(bars.wantsFrames)
        // and while a song loads it is lit, by the pulse
        bars.step(to: 2, style: .of(.compact), active: false, bands: full, loadingPhase: 0.4)
        XCTAssertTrue(bars.wantsFrames)
        bars.step(to: 2.5, style: .of(.compact), active: false, bands: full, loadingPhase: 0.4)
        XCTAssertEqual(bars.opacity, 1, accuracy: 1e-6)
    }

    func testARowFillsItsWidth() {
        let bars = SpectrumBars()
        bars.step(to: 1, style: .of(.immersive), active: true, bands: full, loadingPhase: nil)
        let row = bars.row(width: 900, height: 150)
        XCTAssertEqual(row.count, 48)
        XCTAssertEqual(row[0].x, 0)
        XCTAssertEqual(row[0].width, (900 - 2.5 * 47) / 48, accuracy: 1e-4)
        XCTAssertEqual(row[47].x + row[47].width, 900, accuracy: 1e-3)
        XCTAssertEqual(row[0].height, 150, accuracy: 0.01)
        // away from the bass a bar keeps a little back
        XCTAssertEqual(row[23].height, 150 * 0.88, accuracy: 0.01)
        let outline = bars.rowOutline(width: 900, height: 150)
        XCTAssertEqual(outline.count, 49 * 8 + 1)
        XCTAssertEqual(outline.first!.x, 0)
        XCTAssertEqual(outline.last!.x, 900)
        XCTAssertTrue(outline.allSatisfy { $0.y >= -8 && $0.y <= 150 })
        // squeezed, the gaps go before the bars do
        XCTAssertEqual(bars.row(width: 60, height: 10)[1].x, 1 + 12.0 / 47, accuracy: 1e-9)
    }

    func testARingStandsRoundItsCover() {
        let bars = SpectrumBars()
        bars.step(to: 1, style: .of(.ring), active: true, bands: full, loadingPhase: nil)
        let ring = bars.ring(edge: 400)
        XCTAssertEqual(ring.lengths.count, 72)
        XCTAssertEqual(ring.foot, 400 / 2 * 0.66 * 0.8, accuracy: 1e-6)
        XCTAssertEqual(ring.foot + ring.lengths[0], 200, accuracy: 0.01)
        // the top sits between the first bar and the last, its twin
        XCTAssertEqual(ring.angle(0) + ring.angle(71), .pi, accuracy: 1e-9)
        let outline = bars.ringOutline(edge: 400)
        XCTAssertEqual(outline.count, 72 * 8 + 1)
        XCTAssertEqual(outline.first!, outline.last!, accuracy: 1e-9)
        XCTAssertLessThan(outline.max()!, 212)
    }

    func testTheStylesAreThePcs() {
        XCTAssertEqual(SpectrumStyle.of(.compact, height: 34).minimumHeight, 4)
        XCTAssertEqual(SpectrumStyle.of(.compact, height: 13).minimumHeight, 2.6, accuracy: 1e-5)
        XCTAssertEqual(SpectrumStyle.of(.ring).barCount, 72)
        XCTAssertEqual(SpectrumStyle.of(.equalizer).barCount, 40)
        XCTAssertEqual(SpectrumStyle.of(.immersive, sensitivity: 1.5).levelScale, 1.68, accuracy: 1e-5)
        let wave = SpectrumStyle.of(.immersive, wave: true)
        XCTAssertTrue(wave.drawsHalo)
        XCTAssertFalse(wave.drawsBars)
        XCTAssertFalse(SpectrumStyle.of(.compact, wave: true).drawsHalo)
        XCTAssertFalse(SpectrumStyle.of(.equalizer, wave: true).drawsHalo)
        XCTAssertEqual(SpectrumStyle.of(.immersive).gradient(at: 0), 0)
        XCTAssertEqual(SpectrumStyle.of(.immersive).gradient(at: 47), 0)
        XCTAssertEqual(SpectrumStyle.of(.equalizer).gradient(at: 39), 1)
    }

    @MainActor
    func testTheAnalyserIsAskedOnceAFrame() {
        let source = SpectrumSource()
        var asked = 0
        func read() -> [Float] { asked += 1; return [0.5, .nan, 3, -1] }
        source.poll(at: 10, read: read)
        source.poll(at: 10, read: read)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(source.levels.prefix(5), [0.5, 0, 1, 0, 0])
        XCTAssertEqual(source.levels.count, 48)
        source.poll(at: 10 + 1.0 / 120, read: read)
        XCTAssertEqual(asked, 2)
        source.publish((0 ..< 48).map { $0 < 4 ? 1 : $0 >= 32 ? 0.5 : 0 })
        XCTAssertEqual(source.energies, [1, 0, 0, 0, 0.5])
    }

    @MainActor
    func testTheLoadingPulseStartsWithTheSong() {
        let source = SpectrumSource()
        XCTAssertNil(source.loadingPhase(at: 5, loading: false))
        XCTAssertEqual(source.loadingPhase(at: 6, loading: true), 0)
        XCTAssertEqual(source.loadingPhase(at: 6.8, loading: true)!, 0.5, accuracy: 1e-5)
        XCTAssertEqual(source.loadingPhase(at: 8, loading: true)!, 0.25, accuracy: 1e-5)
        XCTAssertNil(source.loadingPhase(at: 9, loading: false))
        XCTAssertEqual(source.loadingPhase(at: 10, loading: true), 0)
    }

    func testTheWaveformTakesTheLoudestUnderEachBar() {
        // four steps of 50 ms: silence, loud, not heard yet, half
        let peaks: [UInt8] = [1, 255, 0, 128]
        XCTAssertEqual(SpectrumWaveform.bars(peaks: peaks, bucketMs: 50, durationMs: 0, count: 4),
                       [0, 1, -1, (127.0 / 254) * (127.0 / 254)])
        XCTAssertEqual(SpectrumWaveform.bars(peaks: peaks, bucketMs: 50, durationMs: 0, count: 2), [1, 0.25])
        // the rest of a song that is only half heard is still to come
        XCTAssertEqual(SpectrumWaveform.bars(peaks: peaks, bucketMs: 50, durationMs: 400, count: 4), [1, 0.25, -1, -1])
        XCTAssertEqual(SpectrumWaveform.bars(peaks: [], bucketMs: 50, durationMs: 400, count: 4), [])
    }
}
