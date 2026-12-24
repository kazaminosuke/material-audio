// SPDX-License-Identifier: GPL-3.0-or-later
// Port of PC `TimingModelPolicy.cpp`, `AcousticLyrics.cpp`, `LyricsTools::timed`,
// and `LyricsPreparation.cpp` acceptance gates for on-device Japanese HuBERT v4.
import Foundation

public enum TimingPolicy {
    public static let maxDurationMs = 15 * 60 * 1000
    public static let minDurationMs = 1_000
    public static let sureConfidence = 0.5
    public static let unnoticedMs = 60
    public static let noticedMs = 120

    // MARK: Language & script eligibility (TimingModelPolicy.cpp)

    static func isJapaneseOrUnknownTag(_ language: String) -> Bool {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        let tag = trimmed.split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
        return tag.isEmpty || tag == "ja" || tag == "jpn" || tag == "und"
    }

    static func isIgnoredMark(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x30FC, // ー
             0xFF70, // ｰ
             0x3006, // 〆
             0xFF9E, // ﾞ
             0xFF9F, // ﾟ
             0x3033, // 〳
             0x3034, // 〴
             0x3035, // 〵
             0x02BC, // ʼ
             0x02D0: // ː
            return true
        default:
            return false
        }
    }

    /// Whether `lyrics` is Japanese (including mixed Japanese-English via HuBERT v4's
    /// CMUDict two-path phoneme lookup) and can be timed on-device with Japanese HuBERT v4.
    public static func supportsDeviceJapanese(_ lyrics: Lyrics) -> Bool {
        guard isJapaneseOrUnknownTag(lyrics.language) else { return false }
        var kana = false
        var jpLetters = 0
        var greek = 0
        for line in lyrics.lines where !line.rest {
            for unit in line.text.utf16 {
                guard Letters.isLetter(unit), !isIgnoredMark(unit) else { continue }
                switch Letters.script(unit) {
                case .hiragana, .katakana:
                    kana = true
                    jpLetters += 1
                case .han:
                    jpLetters += 1
                case .latin:
                    // Mixed Japanese-English lyrics are handled by HuBERT v4 + CMUDict.
                    break
                case .greek:
                    greek += 1
                default:
                    return false
                }
            }
        }
        let okGreek = greek == 0 || (jpLetters >= 3 && greek * 3 <= jpLetters)
        return kana && okGreek
    }

    /// Whether every letter sung in `lyrics` is Latin, which is what MMS 300M
    /// spells songs with. That it may only correct times already there is for
    /// the caller: from scratch it put lines of whole songs half a minute off.
    public static func supportsDeviceLatin(_ lyrics: Lyrics) -> Bool {
        var latin = false
        for line in lyrics.lines where !line.rest {
            for unit in line.text.utf16 where Letters.isLetter(unit) && !isIgnoredMark(unit) {
                guard Letters.script(unit) == .latin else { return false }
                latin = true
            }
        }
        return latin
    }

    // MARK: Duration & bounds helpers (LyricsPreparation.cpp)

    public static func closeDuration(_ from: Int, _ to: Int) -> Bool {
        guard from > 0, to > 0 else { return false }
        return abs(from - to) <= min(2000, min(from, to) / 10)
    }

    public static func fitsRecording(_ lyrics: Lyrics, durationMs: Int) -> Bool {
        guard durationMs > 0 else { return false }
        for line in lyrics.lines where !line.rest {
            if line.startMs < 0 || line.startMs >= durationMs || line.endMs > durationMs { return false }
            for word in line.words {
                if word.startMs < 0 || word.startMs >= durationMs || word.endMs > durationMs { return false }
            }
        }
        return true
    }

    /// Weak free alignment pinned against both recording edges provides no
    /// independent evidence of intro/outro timing.
    public static func suspectUntimedClock(_ result: DeviceTimingOutput, rows: Int, durationMs: Int) -> Bool {
        guard rows >= 4, durationMs > 0, result.confidence < 0.6, result.lines.count == rows else { return false }
        let firstStart = result.lines.first!.start
        let lastEnd = result.lines.last!.end
        return firstStart >= 0 && firstStart <= 120 && lastEnd >= 0 && durationMs - lastEnd <= 120
    }

    public static func plausibleUntimed(lyrics: Lyrics, rows: [Int], result: DeviceTimingOutput,
                                        durationMs: Int) -> Bool {
        guard !result.lines.isEmpty, result.lines.count == rows.count else { return false }
        if result.confidence < sureConfidence { return false }
        if suspectUntimedClock(result, rows: rows.count, durationMs: durationMs) { return false }
        var heard = 0
        var last = -1
        for i in rows.indices {
            let line = result.lines[i]
            if line.start < 0 || line.start <= last || line.start >= line.end || line.end > durationMs {
                return false
            }
            last = line.start
            if line.heard { heard += 1 }
            let textCount = lyrics.lines[rows[i]].text.utf16.count
            if line.words.count > textCount { return false }
            for word in line.words {
                if word.start < 0 || word.start >= word.end || word.end > durationMs { return false }
            }
        }
        return heard * 4 >= rows.count * 3
    }

    // MARK: Applying manual timing (LyricsTools::timed)

    public struct TimedResult: Equatable, Sendable {
        public var lyrics: Lyrics
        public var byMs: Int
        public var moved: Int
        public var worded: Int

        public var isAnyBetter: Bool {
            abs(byMs) >= TimingPolicy.unnoticedMs || moved > 0 || worded > 0
        }
    }

    private static func later(_ time: Int, by delta: Int) -> Int {
        max(0, time + delta)
    }

    private static func shiftWords(_ words: inout [LyricWord], by delta: Int) {
        for i in words.indices {
            words[i].startMs = later(words[i].startMs, by: delta)
            if words[i].endMs > 0 { words[i].endMs = later(words[i].endMs, by: delta) }
        }
    }

    /// Exact port of PC `LyricsTools::timed`.
    public static func applyTimed(lyrics: Lyrics, rows: [Int], result: DeviceTimingOutput,
                                  durationMs: Int, correcting: Bool) -> TimedResult? {
        guard !result.lines.isEmpty, result.lines.count == rows.count else { return nil }
        var better = TimedResult(
            lyrics: Lyrics(lines: [], synchronized: true, language: lyrics.language,
                           provider: lyrics.provider, originalVersion: lyrics.originalVersion),
            byMs: correcting ? result.offset : 0,
            moved: 0,
            worded: 0
        )
        var last = 0
        for index in rows.indices {
            let row = rows[index]
            guard lyrics.lines.indices.contains(row) else { return nil }
            var line = lyrics.lines[row]
            let times = result.lines[index]
            let textLen = line.text.utf16.count
            var words: [LyricWord] = []
            words.reserveCapacity(times.words.count)
            for w in times.words {
                guard w.at >= 0, w.length > 0, w.at + w.length <= textLen else { return nil }
                words.append(LyricWord(startMs: max(0, w.start), endMs: max(0, w.end), at: w.at, length: w.length))
            }
            var start = max(0, times.start)
            if !correcting { start = max(last, start) }
            last = start
            let by = start - line.startMs
            if correcting && abs(by - better.byMs) >= noticedMs { better.moved += 1 }
            shiftWords(&line.backgroundWords, by: by)
            line.startMs = start
            if correcting && !line.words.isEmpty {
                shiftWords(&line.words, by: by)
                line.endMs = max(start, later(line.endMs, by: by))
            } else if !words.isEmpty {
                if correcting { better.worded += 1 }
                line.words = words
                line.endMs = max(start, max(0, times.end))
                line.hasKnownEnd = true
            } else {
                line.words.removeAll()
                line.endMs = max(start, later(line.endMs, by: by))
                line.hasKnownEnd = line.hasKnownEnd && correcting
            }
            better.lyrics.lines.append(line)
        }
        let indexed = better.lyrics.lines.enumerated().sorted { a, b in
            if a.element.startMs != b.element.startMs { return a.element.startMs < b.element.startMs }
            return a.offset < b.offset
        }
        better.lyrics.lines = indexed.map(\.element)
        better.lyrics.markRests(durationMs: max(0, durationMs))
        return better
    }

    // MARK: Guided acoustic assessment (AcousticLyrics.cpp)

    public enum AcousticStatus: Equatable, Sendable {
        case weak, checkLargeMove, disagree, unchanged, applied
    }

    public struct AcousticAssessment: Equatable, Sendable {
        public var status: AcousticStatus
        public var lyrics: Lyrics?
        public init(status: AcousticStatus = .weak, lyrics: Lyrics? = nil) {
            self.status = status
            self.lyrics = lyrics
        }
    }

    private struct Evidence {
        var start: Int = -1
        var confidence: Double = 0
        var clarity: Double = -1
        var baseOk = false
        var strong = false
        var moderate = false
        var valid: Bool { strong || moderate }
    }

    private static let uncompensatedLeadMs = 105
    private static let uncompensatedLagMs = 45
    private static let compensatedLeadMs = 75
    private static let compensatedLagMs = 55
    private static let strongConfidence = 0.76
    private static let moderateConfidence = 0.58
    private static let speechModerateConfidence = 0.52
    private static let pass2HysteresisConfidence = 0.35
    private static let pass2HysteresisTolMs = 60

    private static func unshift(_ value: Int, shift: Int) -> Int {
        if value < 0 { return -1 }
        return value < shift ? 0 : value - shift
    }

    private static func buildEvidence(original: Lyrics, rows: [Int], pass: DeviceTimingOutput,
                                      duration: Int, shift: Int, speechCtc: Bool) -> [Evidence] {
        guard pass.lines.count == rows.count else { return [] }
        let minModConf = speechCtc ? speechModerateConfidence : moderateConfidence
        var result: [Evidence] = []
        result.reserveCapacity(rows.count)
        for i in rows.indices {
            let line = pass.lines[i]
            let start = unshift(line.start, shift: shift)
            let end = unshift(line.end, shift: shift)
            let confidence = line.confidence
            let clarity = line.clarity ?? -1.0
            let units = Array(original.lines[rows[i]].text.utf16)
            var covered = [Bool](repeating: false, count: units.count)
            for word in line.words {
                let from = unshift(word.start, shift: shift)
                let to = unshift(word.end, shift: shift)
                guard word.at >= 0, word.length > 0, word.at <= units.count, word.length <= units.count - word.at,
                      from >= start, from >= 0, from < to, to <= end else { continue }
                for pos in word.at ..< (word.at + word.length) { covered[pos] = true }
            }
            var matched = 0, total = 0
            for pos in units.indices where Letters.isLetterOrNumber(units[pos]) {
                total += 1
                if covered[pos] { matched += 1 }
            }
            let minMatched = total <= 1 ? 1 : 2
            let baseOk = line.heard && start >= 0 && start < end && end <= duration
                && confidence.isFinite && confidence <= 1.001
                && total > 0 && matched >= minMatched && matched * 4 >= total * 3
            let strong = baseOk && confidence >= strongConfidence
            let moderate = baseOk && !strong && confidence >= minModConf
            result.append(Evidence(start: start, confidence: confidence, clarity: clarity,
                                   baseOk: baseOk, strong: strong, moderate: moderate))
        }
        return result
    }

    private static func needed(_ rows: Int) -> Int {
        rows < 3 ? rows : max(2, (rows + 1) / 2)
    }

    private static func median(_ values: [Int]) -> Int {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    private static func isWrapped(source: Lyrics, rows: [Int], observed: [Int]) -> Bool {
        let supported = observed.filter { $0 >= 0 }.count
        guard supported > 0 else { return false }
        for direction in [-1, 1] {
            let edge = direction < 0 ? 0 : observed.count - 1
            if observed[edge] >= 0 { continue }
            var adjacent = 0
            for i in rows.indices {
                let near = i + direction
                guard observed[i] >= 0, rows.indices.contains(near) else { continue }
                let obs = observed[i]
                let distance = abs(obs - source.lines[rows[near]].startMs)
                let same = abs(obs - source.lines[rows[i]].startMs)
                if distance <= 160 && same > distance + 20 { adjacent += 1 }
            }
            if adjacent > 0 && adjacent * 2 >= supported { return true }
        }
        return false
    }

    private static func coherentModerate(source: Lyrics, rows: [Int], observed: [Int]) -> Bool {
        var deltas: [Int] = []
        var srcStarts: [Int] = []
        for i in rows.indices where observed[i] >= 0 {
            let s = source.lines[rows[i]].startMs
            deltas.append(observed[i] - s)
            srcStarts.append(s)
        }
        if deltas.count < 2 { return true }
        let sorted = deltas.sorted()
        let trend = sorted.count % 2 == 0
            ? (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
            : sorted[sorted.count / 2]
        let nearTrend = deltas.filter { abs($0 - trend) <= 300 }.count
        let reqAgree = deltas.count <= 2 ? deltas.count : (deltas.count * 2 + 2) / 3
        if nearTrend >= reqAgree { return true }

        if deltas.count >= 3 {
            let totalDrift = deltas.last! - deltas.first!
            if abs(totalDrift) >= 350 {
                let positive = totalDrift > 0
                var smoothSteps = 0
                var anyReversal = false
                let steps = deltas.count - 1
                for i in 1 ..< deltas.count {
                    let step = deltas[i] - deltas[i - 1]
                    let gap = max(1000, srcStarts[i] - srcStarts[i - 1])
                    let maxStep = min(1500, gap / 2 + 400)
                    let sameDir = positive ? step >= -150 : step <= 150
                    if !sameDir { anyReversal = true }
                    if sameDir && abs(step) <= maxStep { smoothSteps += 1 }
                }
                let reqSmooth = steps <= 3 ? steps : (steps * 2 + 2) / 3
                if smoothSteps >= reqSmooth && !(steps <= 5 && anyReversal) { return true }
            }
        }
        return false
    }

    private static func coherentStrong(source: Lyrics, rows: [Int], observed: [Int]) -> Bool {
        var deltas: [Int] = []
        var srcStarts: [Int] = []
        for i in rows.indices where observed[i] >= 0 {
            let s = source.lines[rows[i]].startMs
            deltas.append(observed[i] - s)
            srcStarts.append(s)
        }
        if deltas.count < 2 { return true }
        if deltas.count == 2 {
            let step = abs(deltas[1] - deltas[0])
            let gap = max(1000, srcStarts[1] - srcStarts[0])
            let maxStep = max(450, min(2500, gap * 3 / 4))
            return step <= maxStep
        }
        if coherentModerate(source: source, rows: rows, observed: observed) { return true }
        if deltas.count >= 4 {
            let steps = deltas.count - 1
            let stableSteps = (1 ..< deltas.count).filter { abs(deltas[$0] - deltas[$0 - 1]) <= 450 }.count
            if stableSteps * 3 >= steps * 2 { return true }
        }
        return false
    }

    private static func dropUnstableMoves(source: Lyrics, rows: [Int], observed: [Int], moves: inout [Int],
                                          coherentNegMs: Int, coherentPosMs: Int, localMinMs: Int) {
        let residuals = rows.indices.compactMap { i -> Int? in
            observed[i] >= 0 ? observed[i] - source.lines[rows[i]].startMs : nil
        }
        guard !residuals.isEmpty else { return }
        let trend = median(residuals)
        func sameDirection(_ delta: Int) -> Bool { trend < 0 ? delta < 0 : delta >= 0 }
        let votes = residuals.filter(sameDirection).count
        let coherent = (trend <= coherentNegMs || trend >= coherentPosMs) && votes * 3 >= residuals.count * 2
        for i in moves.indices where moves[i] >= 0 {
            let delta = moves[i] - source.lines[rows[i]].startMs
            let local = delta - trend
            let preceded = i == 0 || observed[i - 1] >= 0
            if (coherent && sameDirection(delta))
                || (abs(delta) >= 60 && abs(local) >= localMinMs && (delta < 0) == (local < 0)
                    && (delta < 0 || preceded)) {
                continue
            }
            moves[i] = -1
        }
    }

    private static func propagateConfirmed(source: Lyrics, rows: [Int], observed: [Int],
                                           confirmedMove: [Bool], confirmedKeep: [Bool],
                                           moves: inout [Int], leadMs: Int, lagMs: Int, durationMs: Int) {
        guard durationMs > 0 else { return }
        let n = rows.count
        var anchors: [Int] = []
        var anchorDeltas: [Int] = []
        var movedCount = 0
        for i in 0 ..< n {
            if confirmedMove[i] && moves[i] >= 0 {
                movedCount += 1
                anchors.append(i)
                anchorDeltas.append(moves[i] - source.lines[rows[i]].startMs)
            } else if confirmedKeep[i] && observed[i] >= 0 {
                anchors.append(i)
                anchorDeltas.append(observed[i] - source.lines[rows[i]].startMs)
            }
        }
        guard movedCount > 0, anchors.count >= needed(n) else { return }
        let trend = median(anchorDeltas)
        let nearTrend = anchorDeltas.filter { abs($0 - trend) <= 450 }.count
        let reqAgree = anchorDeltas.count <= 2 ? anchorDeltas.count : (anchorDeltas.count * 2 + 2) / 3
        let tightGlobal = nearTrend >= reqAgree

        for i in 0 ..< n where !confirmedMove[i] && !confirmedKeep[i] {
            var leftPos = -1, rightPos = -1
            for a in anchors.indices {
                if anchors[a] < i { leftPos = a }
                else if anchors[a] > i { rightPos = a; break }
            }
            let srcI = source.lines[rows[i]].startMs
            var estDelta: Int?
            if leftPos >= 0 && rightPos >= 0 {
                let srcL = source.lines[rows[anchors[leftPos]]].startMs
                let srcR = source.lines[rows[anchors[rightPos]]].startMs
                let dL = anchorDeltas[leftPos], dR = anchorDeltas[rightPos]
                let span = srcR - srcL
                estDelta = span > 0
                    ? Int((Double(dL) + Double(dR - dL) * Double(srcI - srcL) / Double(span)).rounded())
                    : (dL + dR) / 2
            } else if tightGlobal {
                estDelta = trend
            } else if anchors.count >= 2 {
                let a = leftPos < 0 ? 0 : anchors.count - 2
                let b = a + 1
                let srcA = source.lines[rows[anchors[a]]].startMs
                let srcB = source.lines[rows[anchors[b]]].startMs
                let span = srcB - srcA
                if span > 0 {
                    let dA = anchorDeltas[a], dB = anchorDeltas[b]
                    var raw = Double(dA) + Double(dB - dA) * Double(srcI - srcA) / Double(span)
                    let nearD = leftPos < 0 ? dA : dB
                    if (nearD < 0 && raw > 0) || (nearD > 0 && raw < 0) { raw = 0 }
                    estDelta = Int(raw.rounded())
                }
            }
            guard let estDelta, estDelta < -lagMs || estDelta > leadMs else { continue }
            let cand = min(max(srcI + estDelta, 0), max(0, durationMs - 1))
            let loBound = leftPos >= 0
                ? (confirmedMove[anchors[leftPos]] ? moves[anchors[leftPos]] : source.lines[rows[anchors[leftPos]]].startMs)
                : -1
            let hiBound = rightPos >= 0
                ? (confirmedMove[anchors[rightPos]] ? moves[anchors[rightPos]] : source.lines[rows[anchors[rightPos]]].startMs)
                : durationMs
            if cand > loBound && cand < hiBound { moves[i] = cand }
        }
    }

    private static func overlay(original: Lyrics, rows: [Int], starts initialStarts: [Int],
                                confirmed: [Bool], primaryEvidence: [Evidence],
                                primary: [DeviceTimingLine], durationMs: Int) -> AcousticAssessment {
        var starts = initialStarts
        var selected = original
        for _ in rows.indices {
            var changed = false
            for i in 1 ..< rows.count {
                let left = starts[i - 1], right = starts[i]
                if left < 0 && right < 0 { continue }
                let oldLeft = original.lines[rows[i - 1]].startMs
                let oldRight = original.lines[rows[i]].startMs
                if (left >= 0 ? left : oldLeft) < (right >= 0 ? right : oldRight) { continue }
                if left >= 0 && right >= 0 {
                    let dropLeftFixes = oldLeft < right
                    let dropRightFixes = left < oldRight
                    if dropLeftFixes && !dropRightFixes {
                        starts[i - 1] = -1
                    } else if dropRightFixes && !dropLeftFixes {
                        starts[i] = -1
                    } else if dropLeftFixes && dropRightFixes {
                        if confirmed[i - 1] != confirmed[i] {
                            if confirmed[i - 1] { starts[i] = -1 } else { starts[i - 1] = -1 }
                        } else if primaryEvidence[i - 1].confidence >= primaryEvidence[i].confidence {
                            starts[i] = -1
                        } else {
                            starts[i - 1] = -1
                        }
                    } else {
                        starts[i - 1] = -1
                        starts[i] = -1
                    }
                } else {
                    starts[i - 1] = -1
                    starts[i] = -1
                }
                changed = true
            }
            if !changed { break }
        }

        var moved = false
        for i in rows.indices where starts[i] >= 0 {
            let row = rows[i]
            var line = selected.lines[row]
            if line.words.count > 1 || !line.backgroundWords.isEmpty || line.alternate {
                return AcousticAssessment(status: .weak)
            }
            let start = starts[i]
            let delta = start - line.startMs
            line.startMs = start
            line.endMs = min(max(line.endMs + delta, start), durationMs)
            var timings: [LyricWord] = []
            if confirmed[i] {
                let acoustic = primary[i]
                let wordShift = start - acoustic.start
                let nextStart = i + 1 < rows.count
                    ? (starts[i + 1] >= 0 ? starts[i + 1] : original.lines[rows[i + 1]].startMs)
                    : durationMs
                let boundary = min(nextStart, durationMs)
                let textLen = line.text.utf16.count
                for w in acoustic.words {
                    let from = w.start + wordShift
                    let to = w.end + wordShift
                    if w.at < 0 || w.length <= 0 || w.at > textLen || w.length > textLen - w.at
                        || from < start || from >= to || to > boundary
                        || (!timings.isEmpty && from < timings.last!.endMs) {
                        timings.removeAll()
                        break
                    }
                    timings.append(LyricWord(startMs: from, endMs: to, at: w.at, length: w.length))
                }
            }
            if !timings.isEmpty {
                line.words = timings
                line.endMs = timings.last!.endMs
                line.hasKnownEnd = true
            } else {
                line.words.removeAll()
            }
            selected.lines[row] = line
            moved = true
        }
        guard moved else { return AcousticAssessment(status: .unchanged) }
        selected.markRests(durationMs: max(0, durationMs))
        return AcousticAssessment(status: .applied, lyrics: selected)
    }

    /// Exact port of PC `acousticLyrics::assess` for guided line-timed alignment.
    public static func assessGuided(source: Lyrics, rows: [Int], first: DeviceTimingOutput,
                                    durationMs: Int, check: DeviceTimingOutput? = nil,
                                    checkShiftMs: Int = 0) -> AcousticAssessment {
        guard source.synchronized, !source.originalVersion, !rows.isEmpty else {
            return AcousticAssessment(status: .weak)
        }
        let speechCtc = first.backend == "rten-cpu"
        let primary = buildEvidence(original: source, rows: rows, pass: first,
                                    duration: durationMs, shift: 0, speechCtc: speechCtc)
        guard primary.count == rows.count else { return AcousticAssessment(status: .weak) }

        let compensated = first.backend.hasPrefix("ggml-")
        let leadMs = compensated ? compensatedLeadMs : uncompensatedLeadMs
        let lagMs = compensated ? compensatedLagMs : uncompensatedLagMs
        let coherentNegMs = compensated ? -compensatedLagMs : -uncompensatedLagMs
        let coherentPosMs = compensated ? compensatedLeadMs : 120

        var observed = [Int](repeating: -1, count: rows.count)
        var moves = [Int](repeating: -1, count: rows.count)
        var supported = 0, strongSupported = 0
        var confSum = 0.0
        var previous = -1
        for i in rows.indices {
            let point = primary[i]
            if point.confidence.isFinite { confSum += point.confidence }
            guard point.valid, point.start > previous else { continue }
            previous = point.start
            observed[i] = point.start
            supported += 1
            if point.strong { strongSupported += 1 }
            let before = source.lines[rows[i]].startMs
            if before < point.start - leadMs || before > point.start + lagMs {
                moves[i] = point.start
            }
        }
        let req = needed(rows.count)
        guard supported >= req else { return AcousticAssessment(status: .weak) }
        if isWrapped(source: source, rows: rows, observed: observed) {
            return AcousticAssessment(status: .disagree)
        }

        let songNeedsConfirm = strongSupported < req
        let reqConfirm = rows.count <= 8 ? max(req, (rows.count * 2 + 2) / 3) : req
        let meanConf = confSum / Double(rows.count)
        let minMean = speechCtc ? speechModerateConfidence : moderateConfidence
        if songNeedsConfirm && meanConf < minMean { return AcousticAssessment(status: .weak) }
        if songNeedsConfirm && !coherentModerate(source: source, rows: rows, observed: observed) {
            return AcousticAssessment(status: .disagree)
        }
        if !songNeedsConfirm {
            let anyLarge = rows.indices.contains {
                observed[$0] >= 0 && abs(observed[$0] - source.lines[rows[$0]].startMs) > 350
            }
            if anyLarge && !coherentStrong(source: source, rows: rows, observed: observed) {
                return AcousticAssessment(status: .disagree)
            }
        }

        let localMinMs = songNeedsConfirm ? 350 : 150
        dropUnstableMoves(source: source, rows: rows, observed: observed, moves: &moves,
                          coherentNegMs: coherentNegMs, coherentPosMs: coherentPosMs, localMinMs: localMinMs)
        let confirmedKeep = rows.indices.map { observed[$0] >= 0 && moves[$0] < 0 }

        let largeMs = 350
        func needsCheck(_ i: Int) -> Bool {
            guard moves[i] >= 0 else { return false }
            let shift = abs(moves[i] - source.lines[rows[i]].startMs)
            return shift > largeMs || !primary[i].strong || songNeedsConfirm
        }
        let anyCheck = rows.indices.contains(where: needsCheck)
        if anyCheck && check == nil {
            return AcousticAssessment(status: .checkLargeMove)
        }

        let verified: [Evidence]
        if let check {
            let checkSpeechCtc = check.backend.isEmpty ? speechCtc : (check.backend == "rten-cpu")
            verified = buildEvidence(original: source, rows: rows, pass: check,
                                     duration: durationMs, shift: checkShiftMs, speechCtc: checkSpeechCtc)
        } else {
            verified = []
        }

        func pass2Ok(_ i: Int, refStart: Int, tolMs: Int) -> Bool {
            guard verified.count == rows.count else { return false }
            let v = verified[i]
            let delta = abs(refStart - v.start)
            if v.valid && delta <= tolMs { return true }
            return !songNeedsConfirm && v.baseOk && v.confidence >= pass2HysteresisConfidence
                && delta <= min(tolMs, pass2HysteresisTolMs)
        }

        if check != nil && verified.count == rows.count {
            var confirmed = observed
            for i in rows.indices where confirmed[i] >= 0 {
                if !pass2Ok(i, refStart: confirmed[i], tolMs: 100) { confirmed[i] = -1 }
            }
            if isWrapped(source: source, rows: rows, observed: confirmed) {
                return AcousticAssessment(status: .disagree)
            }
        }

        if songNeedsConfirm && anyCheck {
            var consistent = 0
            if verified.count == rows.count {
                for i in rows.indices {
                    if observed[i] >= 0 && verified[i].valid && abs(observed[i] - verified[i].start) <= 60 {
                        consistent += 1
                    }
                }
            }
            if consistent < reqConfirm { return AcousticAssessment(status: .disagree) }
        }

        var unconfirmed = false
        for i in rows.indices where needsCheck(i) {
            let shift = abs(moves[i] - source.lines[rows[i]].startMs)
            let tol = primary[i].strong && shift > largeMs ? 100 : 60
            if !pass2Ok(i, refStart: moves[i], tolMs: tol) {
                moves[i] = -1
                unconfirmed = true
            } else {
                moves[i] = (moves[i] + verified[i].start) / 2
            }
        }

        let confirmedMove = moves.map { $0 >= 0 }
        if check != nil {
            propagateConfirmed(source: source, rows: rows, observed: observed,
                               confirmedMove: confirmedMove, confirmedKeep: confirmedKeep,
                               moves: &moves, leadMs: leadMs, lagMs: lagMs, durationMs: durationMs)
        }
        var result = overlay(original: source, rows: rows, starts: moves, confirmed: confirmedMove,
                             primaryEvidence: primary, primary: first.lines, durationMs: durationMs)
        if unconfirmed && result.status == .unchanged {
            result.status = .disagree
        }
        return result
    }
}
