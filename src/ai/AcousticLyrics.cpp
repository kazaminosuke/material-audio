// SPDX-License-Identifier: GPL-3.0-or-later
#include "ai/AcousticLyrics.h"

#include <QBitArray>
#include <QJsonArray>
#include <algorithm>
#include <cmath>

using namespace Qt::StringLiterals;

namespace swiftify::acousticLyrics {
namespace {

// A forced path without onset latency compensation (HuBERT/MMS) locks on after
// the onset, so a later move needs stronger evidence than rescuing a late lyric.
// Latency-compensated w2v-BERT (-70 ms) and TIFA have near-zero onset bias.
constexpr int uncompensatedLeadMs = 105;
constexpr int uncompensatedLagMs = 45;
constexpr int compensatedLeadMs = 75;
constexpr int compensatedLagMs = 55;

// Single-pass strong acoustic bar (calibrated on HuBERT) vs moderate band
// (typical on 921-class w2v-BERT and synthetic Vocaloid/UTAU singing), which
// always requires same-model +10 ms frame-grid re-inference confirmation.
constexpr double kStrongConfidence = 0.76;
constexpr double kModerateConfidence = 0.58;
constexpr double kSpeechModerateConfidence = 0.52;
constexpr double kTifaModerateClarity = 0.45;
constexpr double kTifaModerateConfidence = 0.45;
constexpr double kTifaHighClarity = 0.65;
constexpr double kTifaHighClarityMinConf = 0.38;
constexpr double kTifaSupportClarity = 0.55;
constexpr double kTifaMeanConfidence = 0.48;
constexpr double kPass2HysteresisConfidence = 0.35;
constexpr int kPass2HysteresisTolMs = 60;

struct Evidence {
    int start = -1;
    double confidence = 0;
    double clarity = -1;
    bool baseOk = false;
    bool strong = false;
    bool moderate = false;
    bool valid() const { return strong || moderate; }
};

int unshift(int value, int shift)
{
    if (value < 0) return -1;
    // A line sung at 0 ms can clamp to 0 even after +10 ms grid shift.
    return value < shift ? 0 : value - shift;
}

QList<Evidence> evidence(const Lyrics &original, const QList<int> &rows, const QJsonObject &pass,
                         int duration, int shift, bool speechCtc)
{
    const auto lines = pass.value("lines"_L1).toArray();
    if (lines.size() != rows.size()) return {};
    const double minModConf = speechCtc ? kSpeechModerateConfidence : kModerateConfidence;
    QList<Evidence> result;
    result.reserve(rows.size());
    for (qsizetype i = 0; i < rows.size(); ++i) {
        const auto line = lines.at(i).toObject();
        const int start = unshift(line.value("start"_L1).toInt(-1), shift);
        const int end = unshift(line.value("end"_L1).toInt(-1), shift);
        const double confidence = line.value("confidence"_L1).toDouble();
        const double clarity = line.value("clarity"_L1).toDouble(-1.0);
        const bool hasClarity = std::isfinite(clarity) && clarity >= 0.0 && clarity <= 1.01;
        const auto &text = original.lines.at(rows.at(i)).words;
        QBitArray covered(text.size());
        int matched = 0, total = 0;
        // The acoustic score is averaged over matched tokens. A forced path
        // can sound very sure about a tiny fragment; count text coverage too.
        for (const auto &entry : line.value("words"_L1).toArray()) {
            const auto word = entry.toObject();
            const int at = word.value("at"_L1).toInt(-1);
            const int length = word.value("length"_L1).toInt();
            const int from = unshift(word.value("start"_L1).toInt(-1), shift);
            const int to = unshift(word.value("end"_L1).toInt(-1), shift);
            if (at < 0 || length <= 0 || at > text.size() || length > text.size() - at
                || from < start || from < 0 || from >= to || to > end) continue;
            covered.fill(true, at, at + length);
        }
        for (qsizetype at = 0; at < text.size(); ++at) {
            if (!text.at(at).isLetterOrNumber()) continue;
            ++total;
            if (covered.testBit(at)) ++matched;
        }
        const int minMatched = total <= 1 ? 1 : 2;
        const bool baseOk = line.value("heard"_L1).toBool() && start >= 0 && start < end
            && end <= duration && std::isfinite(confidence) && confidence <= 1.001
            && total > 0 && matched >= minMatched && matched * 4 >= total * 3;
        const bool strong = baseOk && confidence >= kStrongConfidence;
        const bool moderate = baseOk && !strong
            && (confidence >= minModConf
                || (hasClarity && clarity >= kTifaModerateClarity && confidence >= kTifaModerateConfidence)
                || (hasClarity && clarity >= kTifaHighClarity && confidence >= kTifaHighClarityMinConf));
        result.append(Evidence{start, confidence, hasClarity ? clarity : -1.0, baseOk, strong, moderate});
    }
    return result;
}

qsizetype needed(qsizetype rows)
{
    // Evidence from one stray word must not authenticate a whole song.
    return rows < 3 ? rows : std::max<qsizetype>(2, (rows + 1) / 2);
}

bool isWrapped(const Lyrics &source, const QList<int> &rows, const QList<int> &observed,
               const QList<Evidence> &primary, const QList<Evidence> &verified = {})
{
    const auto supported = std::count_if(observed.cbegin(), observed.cend(), [](int v) { return v >= 0; });
    if (supported <= 0) return false;
    QList<qint64> residuals;
    residuals.reserve(supported);
    int firstObs = -1, lastObs = -1;
    for (qsizetype i = 0; i < rows.size(); ++i) {
        if (observed.at(i) < 0) continue;
        if (firstObs < 0) firstObs = observed.at(i);
        lastObs = observed.at(i);
        residuals.append(qint64(observed.at(i)) - source.lines.at(rows.at(i)).startTimeMs);
    }
    const auto mid = residuals.begin() + residuals.size() / 2;
    std::nth_element(residuals.begin(), mid, residuals.end());
    const qint64 trend = *mid;
    // A wrapped lyric can match the neighbouring phrase while one end is
    // unsupported. That combination is ambiguous, unlike a plain offset.
    for (const int direction : {-1, 1}) {
        const qsizetype edge = direction < 0 ? 0 : observed.size() - 1;
        if (observed.at(edge) >= 0) continue;
        qsizetype adjacent = 0;
        QList<qint64> constErrs;
        QList<qint64> wrapErrs;
        for (qsizetype i = 0; i < rows.size(); ++i) {
            const qsizetype near = i + direction;
            if (observed.at(i) < 0 || near < 0 || near >= rows.size()) continue;
            const auto obs = qint64(observed.at(i));
            const auto distance = std::abs(obs - source.lines.at(rows.at(near)).startTimeMs);
            const auto same = std::abs(obs - source.lines.at(rows.at(i)).startTimeMs);
            constErrs.append(std::abs((obs - source.lines.at(rows.at(i)).startTimeMs) - trend));
            wrapErrs.append(distance);
            if (distance <= 160 && same > distance + 20) ++adjacent;
        }
        if (adjacent <= 0 || adjacent * 2 < supported) continue;
        // Only exempt an unsupported edge when it has independent TIFA singing
        // clarity on a tight uniform global shift (never via a weak un-refined
        // edge line that timing.rs may have anchored onto known[edge] + offset).
        if (primary.size() == rows.size() && !constErrs.isEmpty()) {
            std::sort(constErrs.begin(), constErrs.end());
            std::sort(wrapErrs.begin(), wrapErrs.end());
            const qint64 medConst = constErrs.at(constErrs.size() / 2);
            const qint64 maxConst = constErrs.last();
            const qint64 medWrap = wrapErrs.at(wrapErrs.size() / 2);
            const bool tightUniformShift = medConst <= medWrap && medConst <= 60 && maxConst <= 120;
            const auto &edgeEv = primary.at(edge);
            const bool edgeTifaOk = edgeEv.baseOk
                && edgeEv.clarity >= kTifaSupportClarity && edgeEv.confidence >= 0.35;
            const bool edgeOrdered = direction < 0 ? edgeEv.start < firstObs : edgeEv.start > lastObs;
            const qint64 edgeDelta = qint64(edgeEv.start) - source.lines.at(rows.at(edge)).startTimeMs;
            bool edgeExempt = tightUniformShift && edgeTifaOk && edgeOrdered
                && std::abs(edgeDelta - trend) <= 100;
            if (edgeExempt && !verified.isEmpty()) {
                if (verified.size() == rows.size()) {
                    const auto &vEv = verified.at(edge);
                    edgeExempt = vEv.baseOk && vEv.confidence >= 0.20
                        && std::abs(edgeEv.start - vEv.start) <= 100;
                } else {
                    edgeExempt = false;
                }
            }
            if (edgeExempt) continue;
        }
        return true;
    }
    return false;
}

// Moderate-confidence songs must show either a shared global offset (of any
// magnitude, never capped) or a smooth monotonic drift — not chaotic per-line
// jumps typical of forced alignment on an unrelated song.
bool coherentModerate(const Lyrics &source, const QList<int> &rows, const QList<int> &observed)
{
    QList<qint64> deltas;
    QList<qint64> srcStarts;
    for (qsizetype i = 0; i < rows.size(); ++i) {
        if (observed.at(i) < 0) continue;
        const auto s = qint64(source.lines.at(rows.at(i)).startTimeMs);
        deltas.append(qint64(observed.at(i)) - s);
        srcStarts.append(s);
    }
    if (deltas.size() < 2) return true;
    auto sorted = deltas;
    std::sort(sorted.begin(), sorted.end());
    const qint64 trend = sorted.size() % 2 == 0
        ? (sorted.at(sorted.size() / 2 - 1) + sorted.at(sorted.size() / 2)) / 2
        : sorted.at(sorted.size() / 2);

    const auto nearTrend = std::count_if(deltas.cbegin(), deltas.cend(),
        [trend](qint64 d) { return std::abs(d - trend) <= 300; });
    const qsizetype reqAgree = deltas.size() <= 2 ? deltas.size() : (deltas.size() * 2 + 2) / 3;
    if (nearTrend >= reqAgree) return true;

    if (deltas.size() >= 3) {
        const auto totalDrift = deltas.last() - deltas.first();
        if (std::abs(totalDrift) >= 350) {
            const bool positive = totalDrift > 0;
            qsizetype smoothSteps = 0;
            bool anyReversal = false;
            const qsizetype steps = deltas.size() - 1;
            for (qsizetype i = 1; i < deltas.size(); ++i) {
                const auto step = deltas.at(i) - deltas.at(i - 1);
                const auto gap = std::max<qint64>(1000, srcStarts.at(i) - srcStarts.at(i - 1));
                const auto maxStep = std::min<qint64>(1500, gap / 2 + 400);
                const bool sameDir = positive ? step >= -150 : step <= 150;
                if (!sameDir) anyReversal = true;
                if (sameDir && std::abs(step) <= maxStep) ++smoothSteps;
            }
            const qsizetype reqSmooth = steps <= 3 ? steps : (steps * 2 + 2) / 3;
            if (smoothSteps >= reqSmooth && !(steps <= 5 && anyReversal)) return true;
        }
    }
    return false;
}

// Even when every line clears the strong confidence bar (common on sharp
// acoustic models), large displacements must still form a coherent offset,
// smooth monotonic drift, or piecewise-constant MV section — never chaotic
// tens-of-seconds wrong-song jumps.
bool coherentStrong(const Lyrics &source, const QList<int> &rows, const QList<int> &observed)
{
    QList<qint64> deltas;
    QList<qint64> srcStarts;
    for (qsizetype i = 0; i < rows.size(); ++i) {
        if (observed.at(i) < 0) continue;
        const auto s = qint64(source.lines.at(rows.at(i)).startTimeMs);
        deltas.append(qint64(observed.at(i)) - s);
        srcStarts.append(s);
    }
    if (deltas.size() < 2) return true;
    if (deltas.size() == 2) {
        const auto step = std::abs(deltas.at(1) - deltas.at(0));
        const auto gap = std::max<qint64>(1000, srcStarts.at(1) - srcStarts.at(0));
        const auto maxStep = std::max<qint64>(450, std::min<qint64>(2500, gap * 3 / 4));
        return step <= maxStep;
    }
    if (coherentModerate(source, rows, observed)) return true;
    if (deltas.size() >= 4) {
        qsizetype stableSteps = 0;
        const qsizetype steps = deltas.size() - 1;
        for (qsizetype i = 1; i < deltas.size(); ++i) {
            if (std::abs(deltas.at(i) - deltas.at(i - 1)) <= 450) ++stableSteps;
        }
        if (stableSteps * 3 >= steps * 2) return true;
    }
    return false;
}

// An isolated offset at the edge of an elongated vowel is not enough. Look
// for a coherent displacement or for a locally large mistake among the rows
// that had acoustic evidence. These thresholds are not a global shift cap.
void dropUnstableMoves(const Lyrics &source, const QList<int> &rows,
                       const QList<int> &observed, QList<int> &moves,
                       int coherentNegMs, int coherentPosMs, int localMinMs)
{
    QList<qint64> residuals;
    for (qsizetype i = 0; i < rows.size(); ++i) {
        if (observed.at(i) >= 0)
            residuals.append(qint64(observed.at(i)) - source.lines.at(rows.at(i)).startTimeMs);
    }
    if (residuals.isEmpty()) return;
    const auto middle = residuals.begin() + residuals.size() / 2;
    std::nth_element(residuals.begin(), middle, residuals.end());
    const auto trend = *middle;
    const auto sameDirection = [trend](qint64 delta) { return trend < 0 ? delta < 0 : delta >= 0; };
    const auto votes = std::count_if(residuals.cbegin(), residuals.cend(), sameDirection);
    const bool coherent = (trend <= coherentNegMs || trend >= coherentPosMs) && votes * 3 >= residuals.size() * 2;
    for (qsizetype i = 0; i < moves.size(); ++i) {
        if (moves.at(i) < 0) continue;
        const auto delta = qint64(moves.at(i)) - source.lines.at(rows.at(i)).startTimeMs;
        const auto local = delta - trend;
        const bool preceded = i == 0 || observed.at(i - 1) >= 0;
        if ((coherent && sameDirection(delta)) ||
            (std::abs(delta) >= 60 && std::abs(local) >= localMinMs && (delta < 0) == (local < 0)
             && (delta < 0 || preceded))) continue;
        moves[i] = -1;
    }
}

// After Pass-2 confirmation succeeds on a coherent song, unconfirmed lines
// must not stay at the unshifted source clock (where a large offset collides
// with confirmed neighbours and triggers a domino revert in overlay()).
void propagateConfirmed(const Lyrics &source, const QList<int> &rows,
                        const QList<int> &observed, const QList<bool> &confirmedMove,
                        const QList<bool> &confirmedKeep, QList<int> &moves,
                        int leadMs, int lagMs, int durationMs)
{
    if (durationMs <= 0) return;
    const qsizetype n = rows.size();
    QList<qsizetype> anchors;
    QList<qint64> anchorDeltas;
    anchors.reserve(n);
    anchorDeltas.reserve(n);
    qsizetype movedCount = 0;
    for (qsizetype i = 0; i < n; ++i) {
        if (confirmedMove.at(i) && moves.at(i) >= 0) {
            ++movedCount;
            anchors.append(i);
            anchorDeltas.append(qint64(moves.at(i)) - source.lines.at(rows.at(i)).startTimeMs);
        } else if (confirmedKeep.at(i) && observed.at(i) >= 0) {
            anchors.append(i);
            anchorDeltas.append(qint64(observed.at(i)) - source.lines.at(rows.at(i)).startTimeMs);
        }
    }
    if (movedCount == 0 || anchors.size() < needed(n)) return;

    auto sorted = anchorDeltas;
    const auto mid = sorted.begin() + sorted.size() / 2;
    std::nth_element(sorted.begin(), mid, sorted.end());
    const qint64 trend = *mid;
    const auto nearTrend = std::count_if(anchorDeltas.cbegin(), anchorDeltas.cend(),
        [trend](qint64 d) { return std::abs(d - trend) <= 450; });
    const qsizetype reqAgree = anchorDeltas.size() <= 2 ? anchorDeltas.size()
                                                        : (anchorDeltas.size() * 2 + 2) / 3;
    const bool tightGlobal = nearTrend >= reqAgree;

    for (qsizetype i = 0; i < n; ++i) {
        if (confirmedMove.at(i) || confirmedKeep.at(i)) continue;
        qsizetype leftPos = -1, rightPos = -1;
        for (qsizetype a = 0; a < anchors.size(); ++a) {
            if (anchors.at(a) < i) leftPos = a;
            else if (anchors.at(a) > i) {
                rightPos = a;
                break;
            }
        }
        const qint64 srcI = qint64(source.lines.at(rows.at(i)).startTimeMs);
        bool hasEst = false;
        qint64 estDelta = 0;
        if (leftPos >= 0 && rightPos >= 0) {
            const qint64 srcL = qint64(source.lines.at(rows.at(anchors.at(leftPos))).startTimeMs);
            const qint64 srcR = qint64(source.lines.at(rows.at(anchors.at(rightPos))).startTimeMs);
            const qint64 dL = anchorDeltas.at(leftPos);
            const qint64 dR = anchorDeltas.at(rightPos);
            const qint64 span = srcR - srcL;
            if (span > 0) {
                estDelta = std::llround(double(dL) + double(dR - dL) * double(srcI - srcL) / double(span));
            } else {
                estDelta = (dL + dR) / 2;
            }
            hasEst = true;
        } else if (tightGlobal) {
            estDelta = trend;
            hasEst = true;
        } else if (anchors.size() >= 2) {
            const qsizetype a = leftPos < 0 ? 0 : anchors.size() - 2;
            const qsizetype b = a + 1;
            const qint64 srcA = qint64(source.lines.at(rows.at(anchors.at(a))).startTimeMs);
            const qint64 srcB = qint64(source.lines.at(rows.at(anchors.at(b))).startTimeMs);
            const qint64 span = srcB - srcA;
            if (span > 0) {
                const qint64 dA = anchorDeltas.at(a);
                const qint64 dB = anchorDeltas.at(b);
                double raw = double(dA) + double(dB - dA) * double(srcI - srcA) / double(span);
                const qint64 nearD = leftPos < 0 ? dA : dB;
                if ((nearD < 0 && raw > 0.0) || (nearD > 0 && raw < 0.0)) raw = 0.0;
                estDelta = std::llround(raw);
                hasEst = true;
            }
        }
        if (!hasEst || (estDelta >= -lagMs && estDelta <= leadMs)) continue;
        const qint64 cand = std::clamp<qint64>(srcI + estDelta, 0, std::max(0, durationMs - 1));
        const qint64 loBound = leftPos >= 0
            ? (confirmedMove.at(anchors.at(leftPos)) ? qint64(moves.at(anchors.at(leftPos)))
                                                     : qint64(source.lines.at(rows.at(anchors.at(leftPos))).startTimeMs))
            : qint64(-1);
        const qint64 hiBound = rightPos >= 0
            ? (confirmedMove.at(anchors.at(rightPos)) ? qint64(moves.at(anchors.at(rightPos)))
                                                      : qint64(source.lines.at(rows.at(anchors.at(rightPos))).startTimeMs))
            : qint64(durationMs);
        if (cand > loBound && cand < hiBound) moves[i] = int(cand);
    }
}

Correction overlay(const Lyrics &original, const QList<int> &rows, QList<int> starts,
                   const QList<bool> &confirmed, const QList<Evidence> &primaryEvidence,
                   const QJsonArray &primary, int durationMs)
{
    auto selected = original;
    // Choose a consistent subset. If two moved lines cross, prefer dropping
    // only the unconfirmed or lower-confidence side when that restores order;
    // never sort lyrics into a new text order.
    for (qsizetype pass = 0; pass < rows.size(); ++pass) {
        bool changed = false;
        for (qsizetype i = 1; i < rows.size(); ++i) {
            const auto left = starts.at(i - 1);
            const auto right = starts.at(i);
            if (left < 0 && right < 0) continue;
            const auto oldLeft = qint64(original.lines.at(rows.at(i - 1)).startTimeMs);
            const auto oldRight = qint64(original.lines.at(rows.at(i)).startTimeMs);
            if ((left >= 0 ? qint64(left) : oldLeft) < (right >= 0 ? qint64(right) : oldRight)) continue;
            if (left >= 0 && right >= 0) {
                const bool dropLeftFixes = oldLeft < qint64(right);
                const bool dropRightFixes = qint64(left) < oldRight;
                if (dropLeftFixes && !dropRightFixes) {
                    starts[i - 1] = -1;
                } else if (dropRightFixes && !dropLeftFixes) {
                    starts[i] = -1;
                } else if (dropLeftFixes && dropRightFixes) {
                    const bool leftConf = confirmed.at(i - 1);
                    const bool rightConf = confirmed.at(i);
                    if (leftConf != rightConf) {
                        if (leftConf) starts[i] = -1;
                        else starts[i - 1] = -1;
                    } else if (primaryEvidence.at(i - 1).confidence >= primaryEvidence.at(i).confidence) {
                        starts[i] = -1;
                    } else {
                        starts[i - 1] = -1;
                    }
                } else {
                    starts[i - 1] = starts[i] = -1;
                }
            } else {
                starts[i - 1] = starts[i] = -1;
            }
            changed = true;
        }
        if (!changed) break;
    }
    bool moved = false;
    for (qsizetype i = 0; i < rows.size(); ++i) {
        if (starts.at(i) < 0) continue;
        auto &line = selected.lines[rows.at(i)];
        if (line.timings.size() > 1 || !line.backgroundTimings.isEmpty() || line.alternate)
            return {};
        const auto start = starts.at(i);
        const auto delta = qint64(start) - line.startTimeMs;
        line.startTimeMs = quint32(start);
        line.endTimeMs = quint32(std::clamp(qint64(line.endTimeMs) + delta,
                                           qint64(start), qint64(durationMs)));
        // Keep the existing word highlighting when a line itself was
        // verified. Propagated lines shift cleanly without model word timings.
        QList<LyricWord> timings;
        if (confirmed.at(i)) {
            const auto acoustic = primary.at(i).toObject();
            const auto wordShift = qint64(start) - acoustic.value("start"_L1).toInt();
            const auto nextStart = i + 1 < rows.size()
                ? (starts.at(i + 1) >= 0 ? qint64(starts.at(i + 1)) : qint64(original.lines.at(rows.at(i + 1)).startTimeMs))
                : qint64(durationMs);
            const auto boundary = std::min(nextStart, qint64(durationMs));
            for (const auto &entry : acoustic.value("words"_L1).toArray()) {
                const auto word = entry.toObject();
                const int at = word.value("at"_L1).toInt(-1);
                const int length = word.value("length"_L1).toInt();
                const auto from = qint64(word.value("start"_L1).toInt(-1)) + wordShift;
                const auto to = qint64(word.value("end"_L1).toInt(-1)) + wordShift;
                if (at < 0 || length <= 0 || at > line.words.size() || length > line.words.size() - at
                    || from < start || from >= to || to > boundary
                    || (!timings.isEmpty() && from < timings.last().endTimeMs)) {
                    timings.clear();
                    break;
                }
                timings.append({quint32(from), quint32(to), at, length});
            }
        }
        if (!timings.isEmpty()) {
            line.timings = std::move(timings);
            line.endTimeMs = line.timings.last().endTimeMs;
            line.hasKnownEnd = true;
        } else {
            line.timings.clear();
        }
        moved = true;
    }
    if (!moved) return {Status::Unchanged, {}};
    selected.markRests(quint32(durationMs));
    return {Status::Applied, std::move(selected)};
}

} // namespace

Correction assess(const Lyrics &source, const QList<int> &rows, const QJsonObject &first,
                  int durationMs, const QJsonObject &check, int checkShiftMs)
{
    if (!source.synchronized || source.originalVersion || rows.isEmpty()) return {};
    const auto backend = first.value("backend"_L1).toString();
    const bool speechCtc = backend == "rten-cpu"_L1;
    const auto primary = evidence(source, rows, first, durationMs, 0, speechCtc);
    if (primary.size() != rows.size()) return {};
    const auto tifa = first.value("tifa"_L1).toObject();
    if (tifa.value("windows"_L1).toInt() > 0 && tifa.value("accepted"_L1).toInt() == 0) return {};
    const bool compensated = backend.startsWith("ggml-"_L1)
        || tifa.value("accepted"_L1).toInt() > 0;
    const int leadMs = compensated ? compensatedLeadMs : uncompensatedLeadMs;
    const int lagMs = compensated ? compensatedLagMs : uncompensatedLagMs;
    const int coherentNegMs = compensated ? -compensatedLagMs : -uncompensatedLagMs;
    const int coherentPosMs = compensated ? compensatedLeadMs : 120;

    QList<int> observed(rows.size(), -1), moves(rows.size(), -1);
    qsizetype supported = 0, strongSupported = 0, tifaSupported = 0;
    double confSum = 0.0;
    int previous = -1;
    for (qsizetype i = 0; i < rows.size(); ++i) {
        const auto &point = primary.at(i);
        if (std::isfinite(point.confidence)) confSum += point.confidence;
        if (!point.valid() || point.start <= previous) continue;
        previous = point.start;
        observed[i] = point.start;
        ++supported;
        if (point.strong) ++strongSupported;
        if (point.clarity >= kTifaSupportClarity) ++tifaSupported;
        const auto before = qint64(source.lines.at(rows.at(i)).startTimeMs);
        if (before < point.start - leadMs || before > point.start + lagMs) moves[i] = point.start;
    }
    const qsizetype req = needed(rows.size());
    if (supported < req) return {};
    if (isWrapped(source, rows, observed, primary)) return {Status::Disagree, {}};

    const bool songNeedsConfirm = strongSupported < req;
    const qsizetype reqConfirm = rows.size() <= 8 ? std::max(req, (rows.size() * 2 + 2) / 3) : req;
    const double meanConf = confSum / double(rows.size());
    const double defaultMinMean = speechCtc ? kSpeechModerateConfidence : kModerateConfidence;
    const double minMean = tifaSupported >= reqConfirm ? kTifaMeanConfidence : defaultMinMean;
    if (songNeedsConfirm && meanConf < minMean) return {};
    if (songNeedsConfirm && !coherentModerate(source, rows, observed)) return {Status::Disagree, {}};
    if (!songNeedsConfirm) {
        bool anyLargeObserved = false;
        for (qsizetype i = 0; i < rows.size(); ++i) {
            if (observed.at(i) >= 0
                && std::abs(qint64(observed.at(i)) - source.lines.at(rows.at(i)).startTimeMs) > 350) {
                anyLargeObserved = true;
                break;
            }
        }
        if (anyLargeObserved && !coherentStrong(source, rows, observed)) return {Status::Disagree, {}};
    }

    const int localMinMs = songNeedsConfirm ? 350 : 150;
    dropUnstableMoves(source, rows, observed, moves, coherentNegMs, coherentPosMs, localMinMs);
    QList<bool> confirmedKeep(rows.size(), false);
    for (qsizetype i = 0; i < rows.size(); ++i) {
        if (observed.at(i) >= 0 && moves.at(i) < 0) confirmedKeep[i] = true;
    }
    // This is a confirmation trigger, not a rejection threshold. Confirm large
    // moves (>350 ms) AND moderate-confidence synthetic/w2v-BERT moves via a
    // second pass on a +10 ms shifted frame grid before accepting.
    constexpr int largeMs = 350;
    const auto needsCheck = [&](qsizetype i) {
        if (moves.at(i) < 0) return false;
        const auto shift = std::abs(qint64(moves.at(i)) - source.lines.at(rows.at(i)).startTimeMs);
        return shift > largeMs || !primary.at(i).strong || songNeedsConfirm;
    };
    bool anyCheck = false;
    for (qsizetype i = 0; i < rows.size(); ++i) {
        if (needsCheck(i)) {
            anyCheck = true;
            break;
        }
    }
    if (anyCheck && check.isEmpty()) return {Status::CheckLargeMove, {}};

    if (!check.isEmpty()) {
        const auto checkTifa = check.value("tifa"_L1).toObject();
        if (checkTifa.value("windows"_L1).toInt() > 0 && checkTifa.value("accepted"_L1).toInt() == 0) return {};
    }
    const auto checkBackend = check.value("backend"_L1).toString();
    const bool checkSpeechCtc = checkBackend.isEmpty() ? speechCtc : (checkBackend == "rten-cpu"_L1);
    const auto verified = check.isEmpty() ? QList<Evidence>{}
                                          : evidence(source, rows, check, durationMs, checkShiftMs, checkSpeechCtc);
    // When Pass 1 already cleared the strong song bar (!songNeedsConfirm), allow
    // small Pass-2 frame-grid confidence dips down to 0.35 if timestamps agree
    // tightly (<= 60 ms). Never relax Pass-2 confidence on moderate songs.
    const auto pass2Ok = [&](qsizetype i, int refStart, int tolMs) {
        if (verified.size() != rows.size()) return false;
        const auto &v = verified.at(i);
        const int delta = std::abs(refStart - v.start);
        if (v.valid() && delta <= tolMs) return true;
        return !songNeedsConfirm && v.baseOk && v.confidence >= kPass2HysteresisConfidence
            && delta <= std::min(tolMs, kPass2HysteresisTolMs);
    };
    if (!check.isEmpty() && verified.size() == rows.size()) {
        QList<int> confirmed = observed;
        for (qsizetype i = 0; i < rows.size(); ++i) {
            if (confirmed.at(i) < 0) continue;
            if (!pass2Ok(i, confirmed.at(i), 100)) confirmed[i] = -1;
        }
        if (isWrapped(source, rows, confirmed, primary, verified)) return {Status::Disagree, {}};
    }
    if (songNeedsConfirm && anyCheck) {
        qsizetype consistent = 0;
        if (verified.size() == rows.size()) {
            for (qsizetype i = 0; i < rows.size(); ++i) {
                if (observed.at(i) >= 0 && verified.at(i).valid()
                    && std::abs(observed.at(i) - verified.at(i).start) <= 60) {
                    ++consistent;
                }
            }
        }
        if (consistent < reqConfirm) return {Status::Disagree, {}};
    }

    bool unconfirmed = false;
    for (qsizetype i = 0; i < rows.size(); ++i) {
        if (!needsCheck(i)) continue;
        const auto shift = std::abs(qint64(moves.at(i)) - source.lines.at(rows.at(i)).startTimeMs);
        const int tolerance = primary.at(i).strong && shift > largeMs ? 100 : 60;
        if (!pass2Ok(i, moves.at(i), tolerance)) {
            moves[i] = -1;
            unconfirmed = true;
        } else {
            moves[i] = (moves.at(i) + verified.at(i).start) / 2;
        }
    }
    QList<bool> confirmedMove(rows.size(), false);
    for (qsizetype i = 0; i < rows.size(); ++i) {
        if (moves.at(i) >= 0) confirmedMove[i] = true;
    }
    if (!check.isEmpty()) {
        propagateConfirmed(source, rows, observed, confirmedMove, confirmedKeep, moves, leadMs, lagMs, durationMs);
    }
    auto result = overlay(source, rows, std::move(moves), confirmedMove, primary,
                          first.value("lines"_L1).toArray(), durationMs);
    if (unconfirmed && result.status == Status::Unchanged) result.status = Status::Disagree;
    return result;
}

} // namespace swiftify::acousticLyrics
