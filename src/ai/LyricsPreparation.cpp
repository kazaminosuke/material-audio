/*
 * Swiftify, a spotify player for desktop
 * Copyright (C) 2026  shred0s
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

#include "ai/LyricsTools.h"

#include "ai/AiHelper.h"
#include "ai/AiModels.h"
#include "app/Settings.h"
#include "core/PlaybackCore.h"
#include "playback/PlaybackController.h"

#include <QCoroFuture>
#include <QCryptographicHash>
#include <QDataStream>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QThread>
#include <QtConcurrent>

#include <algorithm>
#include <cmath>

using namespace Qt::StringLiterals;

namespace swiftify {

namespace {

/// Sample just before starting a job, off the UI thread. Never wake or
/// initialize a GPU to ask it about its load. Not all drivers expose sysfs
/// counters: on those we still limit work to one inference and check the host.
bool hasHeadroom(bool useGpu)
{
#ifdef Q_OS_LINUX
    const auto read = [](const QString &path) {
        QFile file(path);
        return file.open(QIODevice::ReadOnly) ? file.read(8192) : QByteArray{};
    };
    const auto load = read(u"/proc/loadavg"_s).split(' ').value(0).toDouble();
    if (load > 0.8 * std::max(QThread::idealThreadCount(), 1)) return false;
    for (const auto &line : read(u"/proc/meminfo"_s).split('\n')) {
        if (line.startsWith("MemAvailable:") && line.simplified().split(' ').value(1).toLongLong() < 4 * 1024 * 1024)
            return false;
    }
    if (!useGpu) return true;
    const QDir drm(u"/sys/class/drm"_s);
    const auto cards = drm.entryList({u"card[0-9]"_s, u"card[0-9][0-9]"_s}, QDir::Dirs);
    for (const QString &card : cards) {
        const auto device = drm.filePath(card + u"/device/"_s);
        if (read(device + u"gpu_busy_percent"_s).trimmed().toInt() >= 75) return false;
        const auto total = read(device + u"mem_info_vram_total"_s).trimmed().toLongLong();
        const auto used = read(device + u"mem_info_vram_used"_s).trimmed().toLongLong();
        if (total > 0 && used > 0 && total - used < 2LL * 1024 * 1024 * 1024) return false;
    }
#else
    Q_UNUSED(useGpu);
#endif
    return true;
}

/// Never infer from another recording, a manually kept edit, an annotated
/// duet, or word timings. Bound the input even for an unusually large file.
QByteArray keyFor(const Song &song, const Lyrics &lyrics, const QString &model, const QString &path, const QString &device,
                  int scope, quint64 generation)
{
    if ((!song.isLocalFile() && !song.isYoutubeMusic()) || song.durationMs <= 0 || song.durationMs > 900'000
        || lyrics.originalVersion || lyrics.lines.isEmpty() || lyrics.lines.size() > 512
        || (lyrics.synchronized && scope != Settings::IncludeLineTiming)) return {};

    QByteArray source;
    QDataStream stream(&source, QIODevice::WriteOnly);
    stream << song.uri << model << path << device << lyrics.provider << lyrics.language << lyrics.synchronized;
    if (song.isLocalFile()) {
        const QFileInfo file(song.localPath());
        if (QFileInfo::exists(Lyrics::editedPath(song.localPath()))) return {};
        stream << file.size() << file.lastModified().toMSecsSinceEpoch();
    }
    if (song.isYoutubeMusic()) stream << generation;
    int sung = 0;
    for (const auto &line : lyrics.lines) {
        if (line.rest || line.words.trimmed().isEmpty()) continue;
        if (!line.timings.isEmpty() || !line.backgroundTimings.isEmpty() || !line.background.isEmpty()
            || line.alternate || line.words.size() > 1024) return {};
        stream << line.words << line.startTimeMs << line.endTimeMs << line.hasKnownEnd;
        if (source.size() > 64 * 1024) return {};
        ++sung;
    }
    if (!sung) return {};
    return QByteArray(1, song.isYoutubeMusic() ? 'Y' : 'L') + QCryptographicHash::hash(source, QCryptographicHash::Sha256);
}

// Catalogue lengths may be rounded to seconds. Compare against the original
// observation, not the preceding clock tick, so the tolerance cannot drift.
bool closeDuration(int from, int to)
{
    if (from <= 0 || to <= 0) return false;
    return std::abs(from - to) <= std::min(1000, std::min(from, to) / 10);
}

bool fitsRecording(const Lyrics &lyrics, int duration)
{
    if (duration <= 0) return false;
    for (const auto &line : lyrics.lines) {
        // Synthetic rests are derived from the duration, not model output.
        if (line.rest) continue;
        if (line.startTimeMs >= quint32(duration) || line.endTimeMs > quint32(duration)) return false;
        for (const auto &word : line.timings) {
            if (word.startTimeMs >= quint32(duration) || word.endTimeMs > quint32(duration)) return false;
        }
    }
    return true;
}

/// A confidence score alone cannot establish that the recording matches.
/// Reject missing evidence, collapsed or out-of-bounds times, and corrections
/// that disagree with the original clock. The result is still only a preview.
bool plausible(const Lyrics &lyrics, const QList<int> &rows, const QJsonObject &result, int duration)
{
    const auto lines = result.value("lines"_L1).toArray();
    if (lines.isEmpty() || lines.size() != rows.size() || result.value("confidence"_L1).toDouble() < 0.5)
        return false;
    if (lyrics.synchronized && (!result.value("anchored"_L1).toBool()
        || result.value("agreement"_L1).toDouble() < 0.75
        || std::abs(result.value("offset"_L1).toDouble()) > 1200)) return false;
    int heard = 0, last = -1;
    for (qsizetype i = 0; i < rows.size(); ++i) {
        const auto line = lines.at(i).toObject();
        const int start = line.value("start"_L1).toInt(-1);
        const int end = line.value("end"_L1).toInt(-1);
        if (start < 0 || start <= last || start >= end || end > duration) return false;
        if (lyrics.synchronized && std::abs(qint64(start) - lyrics.lines.at(rows.at(i)).startTimeMs) > 1500) return false;
        last = start;
        if (line.value("heard"_L1).toBool()) ++heard;
        const auto words = line.value("words"_L1).toArray();
        if (words.size() > lyrics.lines.at(rows.at(i)).words.size()) return false;
        for (const auto &value : words) {
            const auto word = value.toObject();
            const int from = word.value("start"_L1).toInt(-1);
            const int until = word.value("end"_L1).toInt(-1);
            if (from < 0 || from >= until || until > duration) return false;
        }
    }
    return heard * 4 >= rows.size() * 3;
}

} // namespace

std::function<bool()> LyricsTools::preparationGuard(bool useGpu) const
{
    return [useGpu] { return hasHeadroom(useGpu); };
}

void LyricsTools::watchPreparation()
{
    m_prepareLater.setSingleShot(true);
    connect(&m_prepareLater, &QTimer::timeout, this, &LyricsTools::prepareNext);
    for (const auto signal : {&PlaybackController::playingChanged, &PlaybackController::loadingChanged,
                              &PlaybackController::preparedLyricsChanged, &PlaybackController::lyricsDelayChanged})
        connect(m_player, signal, this, &LyricsTools::schedulePreparation);
    connect(this, &LyricsTools::jobChanged, this, &LyricsTools::schedulePreparation);
    connect(m_player, &PlaybackController::youtubeLyricsSessionChanged, this, [this] {
        if (m_preparingUri.startsWith("youtube:track:"_L1)) stopPreparation();
        for (const auto &key : m_preparedTimings.keys()) {
            if (key.startsWith('Y')) m_preparedTimings.remove(key);
        }
        if (m_song.isYoutubeMusic()) {
            if (m_job == Timing) cancel();
            m_skipCurrent = false;
        }
    });
    connect(m_settings, &Settings::lyricsPreparationChanged, this, [this] {
        stopPreparation();
        if (m_automaticPreviewScope > m_settings->automaticLyricsTiming()) {
            discard();
            m_skipCurrent = false; // settings changed; not a manual rejection
        }
        schedulePreparation();
    });
    const auto selectionChanged = [this] {
        // earChanged reports changes to the entire pool. An unrelated file
        // arriving or leaving cannot invalidate a song's actual routing.
        const auto matches = [this](const TimingTarget &target, const Lyrics &lyrics, int duration) {
            const auto *model = m_models->timingFor(lyrics, duration);
            return model && model->isReady() && target == timingTarget(model);
        };
        const auto currentMatches = [this, &matches](const TimingTarget &target) {
            const auto &source = m_player->sourceLyrics();
            return source && matches(target, *source, timingDuration());
        };
        if (m_preparing.isRunning()) {
            const auto &window = m_player->preparedLyrics();
            const bool unchanged = m_preparingUri == m_song.uri ? currentMatches(m_preparingTarget)
                : std::any_of(window.cbegin(), window.cend(), [this, &matches](const auto &entry) {
                    return entry.song.uri == m_preparingUri
                        && matches(m_preparingTarget, entry.lyrics, entry.song.durationMs);
                });
            if (!unchanged) stopPreparation();
        }
        if ((m_job == Timing || m_automaticPreviewScope != Settings::NoTiming) && !currentMatches(m_currentTarget)) {
            if (m_job == Timing) cancel();
            if (m_automaticPreviewScope != Settings::NoTiming) {
                discard();
                m_skipCurrent = false;
            }
        }
        emit lyricsChanged();
        schedulePreparation();
    };
    connect(m_models, &AiModels::deviceChanged, this, selectionChanged);
    connect(m_models, &AiModels::earChanged, this, selectionChanged);
    connect(m_player, &PlaybackController::durationChanged, this, [this] {
        // A measured length belongs only to the current recording. Neither
        // the next song nor an explicit user job is superseded by this tick.
        if (!m_player->hasLyrics()) return;
        const bool preparingHere = m_preparing.isRunning() && m_preparingUri == m_song.uri;
        if (preparingHere || m_automaticPreviewScope != Settings::NoTiming) {
            const auto &source = *m_player->sourceLyrics();
            Song current = m_song;
            current.durationMs = timingDuration();
            const auto *model = m_models->timingFor(source, current.durationMs);
            QByteArray key;
            if (model && model->isReady()) {
                const auto target = timingTarget(model);
                key = keyFor(current, source, target.modelId, target.path, target.device,
                             m_settings->automaticLyricsTiming(), m_player->youtubeSessionGeneration());
            }
            if (preparingHere && (key != m_preparingKey || !closeDuration(m_preparingDuration, current.durationMs)))
                stopPreparation();
            if (m_automaticPreviewScope != Settings::NoTiming) {
                if (key != m_previewKey || !closeDuration(m_previewDuration, current.durationMs)
                    || !fitsRecording(*m_player->shownLyrics(), current.durationMs)) {
                    discard();
                    m_skipCurrent = false;
                } else if (m_player->lyricsDelayMs() == 0) {
                    // Keep the preview active, only resizing inferred silence.
                    Lyrics revised = *m_player->shownLyrics();
                    revised.markRests(quint32(current.durationMs));
                    m_player->previewLyrics(std::move(revised));
                }
            }
        }
        emit lyricsChanged();
        schedulePreparation();
    });
    for (auto *model : m_models->timing()) connect(model, &AiModel::changed, this, &LyricsTools::schedulePreparation);
}

void LyricsTools::stopPreparation()
{
    m_prepareLater.stop();
    m_preparingUri.clear();
    m_preparing.cancel();
}

void LyricsTools::schedulePreparation()
{
    if (m_settings->automaticLyricsTiming() == Settings::NoTiming || !isAvailable()
        || !m_player->isPlaying() || m_player->isLoading() || m_player->lyricsPending()
        || m_job != None || m_readingTask.isRunning() || m_spelling.isRunning()) {
        stopPreparation();
        return;
    }
    if (m_preparing.isRunning()) {
        if (m_preparingUri == m_song.uri && !isPreviewing() && !m_skipCurrent && !m_player->lyricsDelayMs()) return;
        const auto &window = m_player->preparedLyrics();
        if (std::any_of(window.cbegin(), window.cend(), [this](const auto &entry) {
                return entry.song.uri == m_preparingUri;
            })) return;
        stopPreparation();
    }
    // Let playback and visible text settle after a seek, skip or queue edit.
    m_prepareLater.start(400);
}

void LyricsTools::prepareNext()
{
    const auto scope = m_settings->automaticLyricsTiming();
    if (scope == Settings::NoTiming || !isAvailable() || !m_player->isPlaying()
        || m_player->isLoading() || m_player->lyricsPending() || m_job != None || m_preparing.isRunning()) return;
    const auto trySong = [this, scope](const Song &song, const Lyrics &lyrics, bool current) {
        if (song.isYoutubeMusic() && !m_player->canRequestLyricsFor(song)) return false;
        const auto *selected = m_models->timingFor(lyrics, song.durationMs);
        if (!selected || !selected->isReady()) return false;
        const auto target = timingTarget(selected);
        const auto key = keyFor(song, lyrics, target.modelId, target.path, target.device, scope,
                                m_player->youtubeSessionGeneration());
        if (key.isEmpty()) return false;
        if (const auto *known = m_preparedTimings.object(key); known &&
            (known->durationMs == song.durationMs || (!known->lyrics.lines.isEmpty()
                && closeDuration(known->durationMs, song.durationMs) && fitsRecording(known->lyrics, song.durationMs)))) {
            if (!current || known->lyrics.lines.isEmpty()) return false;
            m_previewKey = key;
            m_previewDuration = known->durationMs;
            m_currentTarget = target;
            m_automaticPreviewScope = lyrics.synchronized ? Settings::IncludeLineTiming : Settings::UntimedOnly;
            m_skipCurrent = true;
            m_delayBehindPreview = m_player->lyricsDelayMs();
            Lyrics preview = known->lyrics;
            if (known->durationMs != song.durationMs) preview.markRests(quint32(song.durationMs));
            m_player->previewLyrics(std::move(preview));
            return true;
        }
        m_preparingUri = song.uri;
        m_preparingTarget = target;
        m_preparingKey = key;
        m_preparingDuration = song.durationMs;
        detach(prepareTiming(song, lyrics, target, key, m_preparing.renew()));
        return true;
    };
    if (!m_skipCurrent && !isPreviewing() && !m_player->hasLocalLyrics() && m_player->lyricsDelayMs() == 0
        && m_player->shownLyrics()) {
        Song current = m_song;
        current.durationMs = timingDuration();
        if (trySong(current, *m_player->shownLyrics(), true)) return;
    }
    for (const auto &entry : m_player->preparedLyrics()) {
        if (trySong(entry.song, entry.lyrics, false)) return;
    }
}

QCoro::Task<> LyricsTools::prepareTiming(Song song, Lyrics lyrics, TimingTarget target, QByteArray key, CancelToken token)
{
    Lyrics prepared;
    try {
        const bool ready = co_await QtConcurrent::run(preparationGuard(target.device != "cpu"_L1));
        throwIfCancelled(token);
        if (!ready) {
            m_preparing.finish(token);
            m_prepareLater.start(15'000);
            co_return;
        }
        QByteArray heard = co_await m_core->hear(song.isLocalFile() ? song.localPath() : song.uri, token);
        throwIfCancelled(token);
        QList<int> rows;
        QJsonArray words, known;
        for (qsizetype row = 0; row < lyrics.lines.size(); ++row) {
            const auto &line = lyrics.lines.at(row);
            if (line.rest || line.words.trimmed().isEmpty()) continue;
            rows.append(int(row));
            words.append(line.words);
            known.append(qint64(line.startTimeMs));
        }
        auto request = target.request();
        request.insert(u"lines"_s, words);
        request.insert(u"samples"_s, heard.size() / 2);
        if (lyrics.synchronized) request.insert(u"known"_s, known);
        const QJsonObject result = co_await m_helper->run(request, std::move(heard), token);
        throwIfCancelled(token);
        if (plausible(lyrics, rows, result, song.durationMs)) {
            auto candidate = timed(lyrics, rows, result, quint32(song.durationMs), lyrics.synchronized);
            if (candidate && (!lyrics.synchronized || candidate->isAnyBetter())
                && fitsRecording(candidate->lyrics, song.durationMs)) prepared = std::move(candidate->lyrics);
        }
    } catch (const Cancelled &) {
        if (isCancelled(token)) co_return;
    } catch (const AiError &) {
        // No prompt, no retries and no changes to the displayed source on failure.
    } catch (const SpotifyError &) {
    }
    if (isCancelled(token)) co_return;
    m_preparing.finish(token);
    m_preparingUri.clear();
    // Keep failures too. A new recording, source, edit or model has a different
    // key. Re-select the current input before any preview is applied.
    m_preparedTimings.insert(key, new PreparedTiming{song.durationMs, std::move(prepared)});
    schedulePreparation();
}

} // namespace swiftify
