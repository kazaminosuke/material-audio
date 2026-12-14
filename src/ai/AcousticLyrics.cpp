// SPDX-License-Identifier: GPL-3.0-or-later
#include "ai/AcousticLyrics.h"

#include <QBitArray>
#include <QJsonArray>
#include <algorithm>
#include <cmath>

using namespace Qt::StringLiterals;

namespace swiftify::acousticLyrics {
namespace {

// A forced path normally locks on after the onset. A later correction
// needs stronger evidence than rescuing a lyric already shown late.
constexpr int onsetLeadMs = 105;
constexpr int onsetLagMs = 45;

struct Evidence {
    int start = -1;
    double confidence = 0;
    bool valid = false;
};

QList<Evidence> evidence(const Lyrics &original, const QList<int> &rows, const QJsonObject &pass,
                         int duration, int shift)
{
    const auto lines = pass.value("lines"_L1).toArray();
    if (lines.size() != rows.size()) return {};
    QList<Evidence> result;
    result.reserve(rows.size());
    for (qsizetype i = 0; i < rows.size(); ++i) {
        const auto line = lines.at(i).toObject();
        const int start = line.value("start"_L1).toInt(-1) - shift;
        const int end = line.value("end"_L1).toInt(-1) - shift;
        const double confidence = line.value("confidence"_L1).toDouble();
        const auto &text = original.lines.at(rows.at(i)).words;
        QBitArray covered(text.size());
        int matched = 0, total = 0;
        // The acoustic score is averaged over matched tokens. A forced path
        // can sound very sure about a tiny fragment; count text coverage too.
        for (const auto &entry : line.value("words"_L1).toArray()) {
            const auto word = entry.toObject();
            const int at = word.value("at"_L1).toInt(-1);
            const int length = word.value("length"_L1).toInt();
            const int from = word.value("start"_L1).toInt(-1) - shift;
            const int to = word.value("end"_L1).toInt(-1) - shift;
            if (at < 0 || length <= 0 || at > text.size() || length > text.size() - at
                || from < start || from < 0 || from >= to || to > end) continue;
            covered.fill(true, at, at + length);
        }
        for (qsizetype at = 0; at < text.size(); ++at) {
            if (!text.at(at).isLetterOrNumber()) continue;
            ++total;
            if (covered.testBit(at)) ++matched;
        }
        result.append(Evidence{start, confidence, line.value("heard"_L1).toBool() && start >= 0
            && start < end && end <= duration && std::isfinite(confidence) && confidence <= 1.001
            && confidence >= 0.76 && matched >= 2 && matched * 4 >= total * 3});
    }
    return result;
}

qsizetype needed(qsizetype rows)
{
    // Evidence from one stray word must not authenticate a whole song.
    return rows < 3 ? rows : std::max<qsizetype>(2, (rows + 1) / 2);
}

// An isolated offset at the edge of an elongated vowel is not enough. Look
// for a coherent displacement or for a locally large mistake among the rows
// that had acoustic evidence. These thresholds are not a global shift cap.
void dropUnstableMoves(const Lyrics &source, const QList<int> &rows,
                       const QList<int> &observed, QList<int> &moves)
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
    const bool coherent = (trend <= -45 || trend >= 120) && votes * 3 >= residuals.size() * 2;
    for (qsizetype i = 0; i < moves.size(); ++i) {
        if (moves.at(i) < 0) continue;
        const auto delta = qint64(moves.at(i)) - source.lines.at(rows.at(i)).startTimeMs;
        const auto local = delta - trend;
        const bool preceded = i == 0 || observed.at(i - 1) >= 0;
        if ((coherent && sameDirection(delta)) ||
            (std::abs(delta) >= 60 && std::abs(local) >= 150 && (delta < 0) == (local < 0)
             && (delta < 0 || preceded))) continue;
        moves[i] = -1;
    }
}

Correction overlay(const Lyrics &original, const QList<int> &rows, QList<int> starts,
                   const QJsonArray &primary, int durationMs)
{
    auto selected = original;
    // Choose a consistent subset. If moving a line crosses an untouched
    // neighbour, try leaving it at source time; never sort lyrics into a new
    // text order. Runs of jointly confirmed lines can still move together.
    for (qsizetype pass = 0; pass < rows.size(); ++pass) {
        bool changed = false;
        for (qsizetype i = 1; i < rows.size(); ++i) {
            const auto left = starts.at(i - 1);
            const auto right = starts.at(i);
            if (left < 0 && right < 0) continue;
            const auto oldLeft = original.lines.at(rows.at(i - 1)).startTimeMs;
            const auto oldRight = original.lines.at(rows.at(i)).startTimeMs;
            if ((left >= 0 ? qint64(left) : oldLeft) < (right >= 0 ? qint64(right) : oldRight)) continue;
            starts[i - 1] = starts[i] = -1;
            changed = true;
        }
        if (!changed) break;
    }
    bool moved = false;
    for (qsizetype i = 0; i < rows.size(); ++i) {
        if (starts.at(i) < 0) continue;
        auto &line = selected.lines[rows.at(i)];
        if (!line.timings.isEmpty() || !line.backgroundTimings.isEmpty() || line.alternate)
            return {};
        const auto start = starts.at(i);
        const auto delta = qint64(start) - line.startTimeMs;
        line.startTimeMs = quint32(start);
        line.endTimeMs = quint32(std::clamp(qint64(line.endTimeMs) + delta,
                                           qint64(start), qint64(durationMs)));
        // Keep the existing word highlighting when a line itself was
        // verified. If a second pass adjusted its start, move the first
        // pass's words by the same small delta, never across the next line.
        const auto acoustic = primary.at(i).toObject();
        const auto wordShift = qint64(start) - acoustic.value("start"_L1).toInt();
        const auto nextStart = i + 1 < rows.size()
            ? (starts.at(i + 1) >= 0 ? qint64(starts.at(i + 1)) : qint64(original.lines.at(rows.at(i + 1)).startTimeMs))
            : qint64(durationMs);
        const auto boundary = std::min(nextStart, qint64(durationMs));
        QList<LyricWord> timings;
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
        if (!timings.isEmpty()) {
            line.timings = std::move(timings);
            line.endTimeMs = line.timings.last().endTimeMs;
            line.hasKnownEnd = true;
        }
        moved = true;
    }
    if (!moved) return {Status::Unchanged, {}};
    // Remove stale synthetic rests before reconstructing them from the
    // updated lines; their previous positions are not acoustic evidence.
    selected.lines.removeIf([](const LyricLine &line) { return line.rest; });
    selected.markRests(quint32(durationMs));
    return {Status::Applied, std::move(selected)};
}

} // namespace

Correction assess(const Lyrics &source, const QList<int> &rows, const QJsonObject &first,
                  int durationMs, const QJsonObject &check, int checkShiftMs)
{
    if (!source.synchronized || source.originalVersion || rows.isEmpty()) return {};
    const auto primary = evidence(source, rows, first, durationMs, 0);
    if (primary.size() != rows.size()) return {};
    QList<int> observed(rows.size(), -1), moves(rows.size(), -1);
    qsizetype supported = 0;
    int previous = -1;
    for (qsizetype i = 0; i < rows.size(); ++i) {
        const auto &point = primary.at(i);
        if (!point.valid || point.start <= previous) continue;
        previous = point.start;
        observed[i] = point.start;
        ++supported;
        const auto before = qint64(source.lines.at(rows.at(i)).startTimeMs);
        if (before < point.start - onsetLeadMs || before > point.start + onsetLagMs) moves[i] = point.start;
    }
    if (supported < needed(rows.size())) return {};

    // A wrapped lyric can match the neighbouring phrase while one end is
    // unsupported. That combination is ambiguous, unlike a plain offset.
    for (const int direction : {-1, 1}) {
        if (observed.at(direction < 0 ? 0 : observed.size() - 1) >= 0) continue;
        qsizetype adjacent = 0;
        for (qsizetype i = 0; i < rows.size(); ++i) {
            const qsizetype near = i + direction;
            if (observed.at(i) < 0 || near < 0 || near >= rows.size()) continue;
            const auto distance = std::abs(qint64(observed.at(i)) - source.lines.at(rows.at(near)).startTimeMs);
            const auto same = std::abs(qint64(observed.at(i)) - source.lines.at(rows.at(i)).startTimeMs);
            if (distance <= 160 && same > distance + 20) ++adjacent;
        }
        if (adjacent > 0 && adjacent * 2 >= supported) return {Status::Disagree, {}};
    }

    dropUnstableMoves(source, rows, observed, moves);
    // This is a confirmation trigger, not a rejection threshold.
    constexpr int largeMs = 350;
    const auto verified = check.isEmpty() ? QList<Evidence>{}
                                          : evidence(source, rows, check, durationMs, checkShiftMs);
    bool unconfirmed = false;
    for (qsizetype i = 0; i < rows.size(); ++i) {
        if (moves.at(i) < 0 || std::abs(qint64(moves.at(i)) - source.lines.at(rows.at(i)).startTimeMs) <= largeMs)
            continue;
        if (check.isEmpty()) return {Status::CheckLargeMove, {}};
        if (verified.size() != rows.size() || !verified.at(i).valid
            || std::abs(moves.at(i) - verified.at(i).start) > 100) {
            moves[i] = -1;
            unconfirmed = true;
        } else {
            moves[i] = (moves.at(i) + verified.at(i).start) / 2;
        }
    }
    auto result = overlay(source, rows, std::move(moves), first.value("lines"_L1).toArray(), durationMs);
    if (unconfirmed && result.status == Status::Unchanged) result.status = Status::Disagree;
    return result;
}

} // namespace swiftify::acousticLyrics
