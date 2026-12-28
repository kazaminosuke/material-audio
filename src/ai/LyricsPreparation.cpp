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

#include "ai/AcousticLyrics.h"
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
#include <QScopeGuard>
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
    int monitored = 0;
    int monitoredReady = 0;
    bool hasUnmonitoredDiscrete = false;
    for (const QString &card : cards) {
        const auto device = drm.filePath(card + u"/device/"_s);
        const auto vendor = read(device + u"vendor"_s).trimmed().toLower();
        if (vendor.isEmpty()) continue;
        const auto busyRaw = read(device + u"gpu_busy_percent"_s).trimmed();
        const auto total = read(device + u"mem_info_vram_total"_s).trimmed().toLongLong();
        const auto used = read(device + u"mem_info_vram_used"_s).trimmed().toLongLong();
        if (!busyRaw.isEmpty() || total > 0) {
            ++monitored;
            const bool busy = !busyRaw.isEmpty() && busyRaw.toInt() >= 75;
            const bool lowVram = total >= 2LL * 1024 * 1024 * 1024 && used > 0
                && total - used < 2LL * 1024 * 1024 * 1024;
            if (!busy && !lowVram) ++monitoredReady;
        } else if (vendor == "0x10de") {
            // Discrete NVIDIA GPUs do not expose AMD DRM sysfs counters; a
            // busy/carved-out iGPU on another card must not block them.
            hasUnmonitoredDiscrete = true;
        }
    }
    if (monitored > 0 && monitoredReady == 0 && !hasUnmonitoredDiscrete) return false;
#else
    Q_UNUSED(useGpu);
#endif
    return true;
}

bool sungLine(const LyricLine &line)
{
    // Match the foreground path: punctuation and instrumental cues have no
    // sounds to align. Asking the model to hear them can reject a whole song.
    return !line.rest && std::any_of(line.words.cbegin(), line.words.cend(),
                                    [](QChar c) { return c.isLetterOrNumber(); });
}

/// Never infer from another recording, a manually kept edit, an annotated
/// duet, or word timings. Bound the input even for an unusually large file.
QByteArray keyFor(const Song &song, const Lyrics &lyrics, const QString &model, const QString &path, const QString &device,
                  const QString &refiner, int scope, quint64 generation)
{
    if ((!song.isLocalFile() && !song.isYoutubeMusic()) || song.durationMs <= 0 || song.durationMs > 900'000
        || (lyrics.originalVersion && lyrics.synchronized) || lyrics.lines.isEmpty() || lyrics.lines.size() > 512
        || (lyrics.synchronized && scope != Settings::IncludeLineTiming)) return {};

    QByteArray source;
    QDataStream stream(&source, QIODevice::WriteOnly);
    stream << song.uri << model << path << device << refiner << lyrics.provider << lyrics.language << lyrics.synchronized;
    if (song.isLocalFile()) {
        const QFileInfo file(song.localPath());
        if (QFileInfo::exists(Lyrics::editedPath(song.localPath()))) return {};
        stream << file.size() << file.lastModified().toMSecsSinceEpoch();
    }
    if (song.isYoutubeMusic()) stream << generation;
    int sung = 0;
    for (const auto &line : lyrics.lines) {
        if (line.timings.size() > 1 || !line.backgroundTimings.isEmpty() || !line.background.isEmpty()
            || line.alternate || line.words.size() > 1024) return {};
        if (!sungLine(line)) continue;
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
    return std::abs(from - to) <= std::min(2000, std::min(from, to) / 10);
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

/// Independent singing-boundary confirmation when TIFA accepted at least half
/// of the song's lines with strong acoustic similarity (common on Vocaloid/UTAU).
bool tifaSupportedUntimed(const QJsonObject &result, qsizetype rows)
{
    const auto tifa = result.value("tifa"_L1).toObject();
    const auto state = tifa.value("state"_L1).toString();
    if (tifa.isEmpty() || state == "unreliable"_L1 || state == "fallback"_L1) return false;
    if (result.value("confidence"_L1).toDouble() < 0.40) return false;
    const auto lines = result.value("lines"_L1).toArray();
    if (lines.size() != rows || rows <= 0) return false;
    qsizetype clear = 0;
    for (const auto &entry : lines) {
        const auto line = entry.toObject();
        const double clarity = line.value("clarity"_L1).toDouble(-1.0);
        if (line.value("heard"_L1).toBool() && std::isfinite(clarity) && clarity >= 0.48) ++clear;
    }
    const qsizetype req = rows < 3 ? rows : std::max<qsizetype>(2, (rows + 1) / 2);
    return clear >= req;
}

/// Weak free alignment pinned against both recording edges provides no
/// independent evidence of intro/outro timing (mirrors `tifa::suspect_clock`).
bool suspectUntimedClock(const QJsonObject &result, qsizetype rows, int duration)
{
    if (rows < 4 || duration <= 0 || tifaSupportedUntimed(result, rows)) return false;
    if (result.value("confidence"_L1).toDouble() >= 0.6) return false;
    const auto lines = result.value("lines"_L1).toArray();
    if (lines.size() != rows) return false;
    const int firstStart = lines.first().toObject().value("start"_L1).toInt(-1);
    const int lastEnd = lines.last().toObject().value("end"_L1).toInt(-1);
    return firstStart >= 0 && firstStart <= 120 && lastEnd >= 0 && duration - lastEnd <= 120;
}

/// A confidence score alone cannot establish that the recording matches.
/// Bounds and coverage for generation from untimed words. Existing line
/// times instead use the two-pass acoustic validation below.
bool plausibleUntimed(const Lyrics &lyrics, const QList<int> &rows, const QJsonObject &result, int duration)
{
    const auto lines = result.value("lines"_L1).toArray();
    if (lines.isEmpty() || lines.size() != rows.size()) return false;
    if (result.value("confidence"_L1).toDouble() < 0.5 && !tifaSupportedUntimed(result, rows.size()))
        return false;
    if (suspectUntimedClock(result, rows.size(), duration)) return false;
    int heard = 0, last = -1;
    for (qsizetype i = 0; i < rows.size(); ++i) {
        const auto line = lines.at(i).toObject();
        const int start = line.value("start"_L1).toInt(-1);
        const int end = line.value("end"_L1).toInt(-1);
        if (start < 0 || start <= last || start >= end || end > duration) return false;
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
    // Bound the wait even when the next song stalls while fetching audio.
    m_speechLease.setSingleShot(true);
    connect(&m_speechLease, &QTimer::timeout, m_helper, &AiHelper::releaseIdleSpeech);
    m_prepareLater.setSingleShot(true);
    connect(&m_prepareLater, &QTimer::timeout, this, &LyricsTools::prepareNext);
    connect(m_player, &PlaybackController::lyricsLookupsChanged, this, &LyricsTools::preparationChanged);
    m_handoff.setSingleShot(true);
    connect(&m_handoff, &QTimer::timeout, this, &LyricsTools::schedulePreparation);
    connect(m_player, &PlaybackController::currentSongChanged, this, [this] {
        m_handoff.stop();
        // Playback briefly clears its window and toggles playing off during
        // an advance. Carry only an already-running inference for a song
        // still ahead. No audio read is started or retained in this gap.
        if (m_preparing.isRunning() && m_preparingState == "inference"_L1) {
            auto next = m_player->lyricsWindow();
            if (m_player->hasSong()) next.prepend(m_player->currentSong());
            for (const auto &song : next) {
                if (song.uri != m_preparingUri || !closeDuration(song.durationMs, m_preparingDuration)) continue;
                for (const auto &entry : m_player->preparedLyrics()) {
                    if (entry.song.uri == song.uri && plan(song, entry.lyrics, false).key == m_preparingKey)
                        m_handoff.start(1000);
                }
            }
        }
        emit preparationChanged();
    });
    m_prepareWatchdog.setSingleShot(true);
    connect(&m_prepareWatchdog, &QTimer::timeout, this, [this] {
        if (!m_preparing.isRunning()) return;
        rememberFailure(m_preparingUri, m_preparingKey, m_preparingDuration, u"timeout"_s, true);
        stopPreparation();
        schedulePreparation();
    });
    for (const auto signal : {&PlaybackController::playingChanged, &PlaybackController::loadingChanged,
                              &PlaybackController::preparedLyricsChanged, &PlaybackController::lyricsDelayChanged})
        connect(m_player, signal, this, &LyricsTools::schedulePreparation);
    connect(this, &LyricsTools::jobChanged, this, &LyricsTools::schedulePreparation);
    connect(m_player, &PlaybackController::youtubeLyricsSessionChanged, this, [this] {
        if (m_preparingUri.startsWith("youtube:track:"_L1)) stopPreparation();
        m_attempts.removeIf([](auto it) { return it.key().startsWith("youtube:track:"_L1); });
        for (const auto &key : m_preparedTimings.keys()) {
            if (key.startsWith('Y')) m_preparedTimings.remove(key);
        }
        if (m_song.isYoutubeMusic()) {
            if (m_job == Timing) cancel();
            m_skipCurrent = false;
        }
    });
    connect(m_settings, &Settings::lyricsPreparationChanged, this, [this] {
        endSpeechBatch();
        // Do not kill an inference merely for a visibility or lookahead change.
        if (m_settings->automaticLyricsTiming() == Settings::NoTiming) stopPreparation();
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
            const auto *model = timingModelFor(lyrics, duration);
            return model && model->isReady() && target == timingTarget(model, &lyrics);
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
    connect(m_models, &AiModels::singingModelReady, this, [this] {
        m_attempts.removeIf([](auto it) { return it->failedSingingWorker; });
        schedulePreparation();
    });
    connect(m_player, &PlaybackController::durationChanged, this, [this] {
        // A measured length belongs only to the current recording. Neither
        // the next song nor an explicit user job is superseded by this tick.
        if (!m_player->hasLyrics()) return;
        const bool preparingHere = m_preparing.isRunning() && m_preparingUri == m_song.uri;
        if (preparingHere || m_automaticPreviewScope != Settings::NoTiming) {
            const auto &source = *m_player->sourceLyrics();
            Song current = m_song;
            current.durationMs = timingDuration();
            const auto *model = timingModelFor(source, current.durationMs);
            QByteArray key;
            if (model && model->isReady()) {
                const auto target = timingTarget(model, &source);
                key = keyFor(current, source, target.modelId, target.path, target.device, target.refiner,
                             m_settings->automaticLyricsTiming(), m_player->youtubeSessionGeneration());
            }
            if (preparingHere && (key != m_preparingKey || !closeDuration(m_preparingDuration, current.durationMs)))
                stopPreparation();
            if (m_automaticPreviewScope != Settings::NoTiming) {
                if (key != m_previewKey || !closeDuration(m_previewDuration, current.durationMs)
                    || !fitsRecording(*m_player->shownLyrics(), current.durationMs)) {
                    discard();
                    m_skipCurrent = false;
                } else if (!m_player->hasManualLyricsDelay(m_song)) {
                    // Keep the preview active, only resizing inferred silence.
                    Lyrics revised = *m_player->shownLyrics();
                    revised.markRests(quint32(current.durationMs));
                    m_player->previewLyrics(std::move(revised), PlaybackController::TimingOrigin::Automatic);
                }
            }
        }
        emit lyricsChanged();
        schedulePreparation();
    });
    for (auto *model : m_models->timing()) {
        connect(model, &AiModel::changed, this, [this, model] {
            if (model->modelId() == "hubert-ja"_L1 && model->isReady()) {
                m_attempts.removeIf([](auto it) {
                    return it->state == "weak"_L1 || it->state == "disagree"_L1;
                });
            }
            schedulePreparation();
        });
    }
}

void LyricsTools::endSpeechBatch()
{
    if (!m_speechLease.isActive()) return;
    m_speechLease.stop();
    m_helper->releaseIdleSpeech();
}

void LyricsTools::stopPreparation()
{
    endSpeechBatch();
    m_prepareLater.stop();
    m_handoff.stop();
    m_prepareWatchdog.stop();
    m_underLoad = false;
    m_preparingUri.clear();
    m_preparing.cancel();
}

LyricsTools::Plan LyricsTools::plan(const Song &song, const Lyrics &lyrics, bool current) const
{
    const auto scope = m_settings->automaticLyricsTiming();
    if (current && isPreviewing()) return {m_automaticPreviewScope ? u"applied"_s : u"manual"_s};
    if ((current && m_skipCurrent) || m_player->hasManualLyricsDelay(song))
        return {u"manual"_s};
    if (current && m_player->hasLocalLyrics()) return {u"saved"_s};
    if (song.isYoutubeMusic() && !m_player->canRequestLyricsFor(song)) return {u"offline"_s};
    // what was said in an episode has its times, and is no singing to follow
    if (song.isPodcastEpisode()) return {u"line"_s};
    if (lyrics.synchronized && scope != Settings::IncludeLineTiming) return {u"line"_s};
    if (song.durationMs <= 0 || song.durationMs > 900'000) return {u"duration"_s};
    if (lyrics.originalVersion && lyrics.synchronized) return {u"version"_s};
    if (lyrics.lines.size() > 512) return {u"size"_s};
    for (const auto &line : lyrics.lines) {
        if (line.timings.size() > 1) return {u"word"_s};
        if (!line.backgroundTimings.isEmpty() || !line.background.isEmpty() || line.alternate)
            return {u"duet"_s};
    }
    if (song.isLocalFile() && QFileInfo::exists(Lyrics::editedPath(song.localPath()))) return {u"saved"_s};
    const auto *model = timingModelFor(lyrics, song.durationMs);
    if (!model || !model->isReady()) return {u"model"_s};
    const auto target = timingTarget(model, &lyrics);
    const auto key = keyFor(song, lyrics, target.modelId, target.path, target.device, target.refiner, scope,
                            m_player->youtubeSessionGeneration());
    if (key.isEmpty()) return {u"size"_s};
    if (const auto *known = m_preparedTimings.object(key); known
        && closeDuration(known->durationMs, song.durationMs)
        && fitsRecording(known->lyrics,
                         (!current || m_player->durationMs() <= 0) ? std::max(song.durationMs, known->durationMs)
                                                                   : song.durationMs))
        return {u"ready"_s, key, target};
    if (m_preparing.isRunning() && m_preparingKey == key) return {m_preparingState, key, target};
    if (const auto it = m_attempts.constFind(song.uri);
        it != m_attempts.cend() && it->key == key && closeDuration(it->durationMs, song.durationMs)
        && !it->retry.hasExpired()) return {it->state, key, target};
    return {u"waiting"_s, key, target};
}

QVariantList LyricsTools::preparationStatus() const
{
    QVariantList list;
    if (m_settings->automaticLyricsTiming() == Settings::NoTiming || !m_player->hasSong()) return list;
    const auto add = [&](const Song &song, QString state) {
        if (state == "waiting"_L1) {
            if (m_player->lyricsPreparationSuspended()) state = u"hidden"_s;
            else if (!m_player->isPlaying()) state = u"paused"_s;
            else if (m_underLoad) state = u"busy"_s;
            else if (m_job != None || m_readingTask.isRunning() || m_spelling.isRunning()) state = u"foreground"_s;
        }
        list.append(QVariantMap{{u"song"_s, song.name}, {u"state"_s, state}});
    };
    Song current = m_player->currentSong();
    current.durationMs = timingDuration();
    if (m_player->lyricsRetrying()) add(current, u"lookupRetry"_s);
    else if (m_player->lyricsPending()) add(current, u"lyrics"_s);
    else if (m_player->lyricsRequestFailed()) add(current, u"lookupFailed"_s);
    else if (!m_player->shownLyrics()) add(current, m_player->lyricsAwaitPlay() ? u"waiting"_s : u"missing"_s);
    else add(current, plan(current, *m_player->shownLyrics(), true).state);
    using Lookup = PlaybackController::LyricsLookup;
    for (const auto &lookup : m_player->lyricsLookups()) {
        switch (lookup.state) {
        case Lookup::Waiting: add(lookup.song, u"waiting"_s); break;
        case Lookup::Fetching: add(lookup.song, u"lyrics"_s); break;
        case Lookup::Retrying: add(lookup.song, u"lookupRetry"_s); break;
        case Lookup::Missing: add(lookup.song, u"missing"_s); break;
        case Lookup::Failed: add(lookup.song, u"lookupFailed"_s); break;
        case Lookup::Saved: add(lookup.song, u"saved"_s); break;
        case Lookup::Ready:
            for (const auto &entry : m_player->preparedLyrics()) {
                if (entry.song.uri == lookup.song.uri) {
                    add(entry.song, plan(entry.song, entry.lyrics, false).state);
                    break;
                }
            }
            break;
        }
    }
    return list;
}

bool LyricsTools::previewPrepared()
{
    if (m_player->lyricsPending() || isPreviewing() || m_skipCurrent || m_job == Timing || !m_player->shownLyrics())
        return false;
    Song current = m_song;
    current.durationMs = timingDuration();
    const auto route = plan(current, *m_player->shownLyrics(), true);
    if (route.state != "ready"_L1) return false;
    const auto *known = m_preparedTimings.object(route.key);
    m_previewKey = route.key;
    m_previewDuration = known->durationMs;
    m_currentTarget = route.target;
    m_automaticPreviewScope = m_player->shownLyrics()->synchronized ? Settings::IncludeLineTiming : Settings::UntimedOnly;
    // isPreviewing() already excludes this overlay from preparation. If the
    // same song reloads, recheck the source and reapply a matching cache hit.
    m_delayBehindPreview = m_player->lyricsDelayMs();
    Lyrics preview = known->lyrics;
    if (known->durationMs != current.durationMs) preview.markRests(quint32(current.durationMs));
    m_player->previewLyrics(std::move(preview), PlaybackController::TimingOrigin::Automatic);
    return true;
}

void LyricsTools::schedulePreparation()
{
    const auto notify = qScopeGuard([this] { emit preparationChanged(); });
    if (m_player->lyricsPreparationSuspended() && m_job == None && m_player->isPlaying() && !m_player->isLoading()) {
        // Keep useful work already inside the helper. Its result still has
        // to match the current recording and source before it can be shown.
        if (!m_preparing.isRunning() || m_preparingState != "inference"_L1) stopPreparation();
        return;
    }
    const auto &window = m_player->preparedLyrics();
    m_attempts.removeIf([this, &window](auto it) {
        return it.key() != m_song.uri && std::none_of(window.cbegin(), window.cend(), [&](const auto &entry) {
            return entry.song.uri == it.key();
        });
    });
    if (m_settings->automaticLyricsTiming() == Settings::NoTiming || !isAvailable()
        || !m_player->isPlaying() || m_player->isLoading()) {
        if (m_handoff.isActive() && m_settings->automaticLyricsTiming() != Settings::NoTiming && isAvailable()) return;
        stopPreparation();
        return;
    }
    // An already-prepared preview doesn't need a helper or a second read.
    // In particular, don't hide it behind translations or readings on this play.
    if (previewPrepared()) return; // previewLyrics emits lyricsChanged and schedules the remaining window
    if (m_job != None || m_spelling.isRunning()) {
        stopPreparation();
        return;
    }
    const bool deferNewPreparation = m_readingTask.isRunning();
    if (deferNewPreparation && !m_handoff.isActive()
        && (!m_preparing.isRunning() || m_preparingState != "inference"_L1)) {
        stopPreparation();
        return;
    }
    if (m_preparing.isRunning()) {
        if (m_preparingUri == m_song.uri && !m_player->lyricsPending()
            && m_player->shownLyrics() && !isPreviewing() && !m_skipCurrent && !m_player->hasManualLyricsDelay(m_song)) {
            Song current = m_song;
            current.durationMs = timingDuration();
            m_handoff.stop();
            if (closeDuration(current.durationMs, m_preparingDuration)
                && plan(current, *m_player->shownLyrics(), true).key == m_preparingKey) return;
        }
        for (const auto &entry : window) {
            if (entry.song.uri != m_preparingUri) continue;
            m_handoff.stop();
            // A fresh provider response, manual offset, device or model may
            // supersede this work even when the URI is identical.
            if (closeDuration(entry.song.durationMs, m_preparingDuration)
                && plan(entry.song, entry.lyrics, false).key == m_preparingKey) return;
            break;
        }
        if (m_handoff.isActive()) return;
        // A hidden queue was dropped. Let the in-flight song finish while
        // its source is being looked up again, never start it a second time.
        if (m_preparingState == "inference"_L1) {
            for (const auto &lookup : m_player->lyricsLookups()) {
                if (lookup.song.uri == m_preparingUri && closeDuration(lookup.song.durationMs, m_preparingDuration)
                    && (lookup.state == PlaybackController::LyricsLookup::Waiting
                        || lookup.state == PlaybackController::LyricsLookup::Fetching)) return;
            }
        }
        stopPreparation();
    }
    if (deferNewPreparation) return;
    // Preserve both the short debounce and the 15 s resource backoff.
    if (!m_prepareLater.isActive()) m_prepareLater.start(400);
}

void LyricsTools::prepareNext()
{
    if (m_player->lyricsPreparationSuspended() || m_settings->automaticLyricsTiming() == Settings::NoTiming
        || !isAvailable() || !m_player->isPlaying()
        || m_player->isLoading() || m_job != None || m_preparing.isRunning()
        || m_readingTask.isRunning() || m_spelling.isRunning() || m_remote.isRunning()) return;
    m_underLoad = false;
    if (previewPrepared()) return;
    const auto trySong = [this](const Song &song, const Lyrics &lyrics, bool current) {
        const auto route = plan(song, lyrics, current);
        if (route.state != "waiting"_L1) return false;
        if (route.target.modelId != "hubert-ja"_L1) endSpeechBatch();
        m_preparingUri = song.uri;
        m_preparingTarget = route.target;
        m_preparingKey = route.key;
        m_preparingDuration = song.durationMs;
        m_preparingState = u"waiting"_s;
        detach(prepareTiming(song, lyrics, route.target, route.key, m_preparing.renew()));
        return true;
    };
    // A provisional foreground source may still be upgraded. Don't align
    // it or apply an old preview until that lookup has settled.
    if (!m_player->lyricsPending() && m_player->shownLyrics()) {
        Song current = m_song;
        current.durationMs = timingDuration();
        if (trySong(current, *m_player->shownLyrics(), true)) return;
    }
    for (const auto &entry : m_player->preparedLyrics()) {
        if (trySong(entry.song, entry.lyrics, false)) return;
    }
    endSpeechBatch();
}

QCoro::Task<LyricsTools::PreparationOutcome> LyricsTools::prepareWithTarget(
    Song song, Lyrics lyrics, TimingTarget target, QByteArray heard, QList<int> rows, QJsonArray words,
    QJsonArray known, int effectiveDuration, CancelToken token)
{
    const auto mode = song.uri == m_song.uri ? u"current"_s : u"ahead"_s;
    PreparationOutcome outcome;
    bool verifying = false;
    try {
        auto request = target.request();
        // Retain only the small HuBERT weights, and only when the next
        // eligible item is actually queued with the same routing decision.
        if (target.modelId == "hubert-ja"_L1) {
            for (const auto &entry : m_player->preparedLyrics()) {
                if (entry.song.uri == song.uri) continue;
                const auto next = plan(entry.song, entry.lyrics, false);
                if (next.state != "waiting"_L1) continue;
                if (next.target == target) request.insert(u"retainModel"_s, true);
                break;
            }
        }
        // Leave headroom for the actual player even on large hosts.
        request.insert(u"threads"_s, std::clamp(QThread::idealThreadCount() / 2, 1, 3));
        request.insert(u"lines"_s, words);
        request.insert(u"samples"_s, heard.size() / 2);
        if (lyrics.synchronized) request.insert(u"known"_s, known);
        m_preparingState = u"inference"_s;
        m_prepareWatchdog.start(120'000);
        emit preparationChanged();
        throwIfCancelled(token);
        const auto progress = [this, token](const QJsonObject &said) {
            if (isCancelled(token)) return;
            m_prepareWatchdog.start(120'000);
            if (m_remoteProgress && said.contains("progress"_L1)) m_remoteProgress(said.value("progress"_L1).toDouble());
        };
        // Keep one implicitly shared PCM buffer. Use the provider times as
        // a first-pass hint, and never fetch the song again for confirmation.
        QByteArray pcm = heard;
        const QJsonObject result = co_await m_helper->run(request, std::move(pcm), token, progress);
        throwIfCancelled(token);
        m_speechLease.stop();
        if (result.value("retainedModel"_L1).toBool()) m_speechLease.start(5'000);
        recordBackend(target, mode, result);
        throwIfCancelled(token);
        const auto unavailable = [](const TimingTarget &model, const QJsonObject &r) {
            const auto tifa = r.value("tifa"_L1).toObject();
            return !model.refiner.isEmpty() && (tifa.isEmpty() || tifa.value("state"_L1).toString() == "fallback"_L1);
        };
        const auto weak = [&rows, effectiveDuration](const QJsonObject &r) {
            return r.value("tifa"_L1).toObject().value("state"_L1).toString() == "unreliable"_L1
                || (r.value("confidence"_L1).toDouble() < 0.5 && !tifaSupportedUntimed(r, rows.size()))
                || suspectUntimedClock(r, rows.size(), effectiveDuration);
        };
        const bool deferredRefiner = lyrics.synchronized && !target.refiner.isEmpty()
            && result.value("tifa"_L1).toObject().isEmpty() && !result.value("anchored"_L1).toBool();
        if (unavailable(target, result) && !deferredRefiner) {
            // A failed refinement is not a successful coarse prediction.
            outcome.state = u"singingUnavailable"_s;
            outcome.transient = true;
        } else if (!lyrics.synchronized) {
            if (weak(result)) outcome.state = u"weak"_s;
            else if (plausibleUntimed(lyrics, rows, result, effectiveDuration)) {
                auto candidate = timed(lyrics, rows, result, quint32(effectiveDuration), false);
                if (candidate && fitsRecording(candidate->lyrics, effectiveDuration))
                    outcome.prepared = std::move(candidate->lyrics);
            }
        } else if (result.value("tifa"_L1).toObject().value("state"_L1).toString() == "unreliable"_L1) {
            outcome.state = u"weak"_s;
        } else {
            using Status = acousticLyrics::Status;
            auto candidate = acousticLyrics::assess(lyrics, rows, result, effectiveDuration);
            if (candidate.status == Status::CheckLargeMove) {
                const auto backend = result.value("backend"_L1).toString();
                const bool useGpuPass2 = target.device != "cpu"_L1
                    && (backend == "ggml-vulkan"_L1 || backend == "ggml-gpu"_L1);
                const bool readyAgain = co_await QtConcurrent::run(preparationGuard(useGpuPass2));
                throwIfCancelled(token);
                if (readyAgain) {
                    verifying = true;
                    // Run the same model once with the same hints on a shifted
                    // frame grid, then convert its answer to the original clock.
                    constexpr int shiftMs = 10, bytes = 160 * 2;
                    if (heard.size() <= bytes) throw AiError(u"too-short"_s);
                    QByteArray shiftedPcm = heard;
                    shiftedPcm.chop(bytes);
                    shiftedPcm.prepend(QByteArray(bytes, '\0'));
                    QJsonArray shifted;
                    for (const auto &time : known) shifted.append(time.toInt() + shiftMs);
                    request.insert(u"known"_s, shifted);
                    m_speechLease.stop();
                    m_prepareWatchdog.start(120'000);
                    const QJsonObject check = co_await m_helper->run(request, std::move(shiftedPcm), token, progress);
                    throwIfCancelled(token);
                    if (check.value("retainedModel"_L1).toBool()) m_speechLease.start(5'000);
                    recordBackend(target, mode, check);
                    if (check.value("tifa"_L1).toObject().value("state"_L1).toString() == "fallback"_L1) {
                        outcome.state = u"singingUnavailable"_s;
                    } else if (check.value("tifa"_L1).toObject().value("state"_L1).toString() == "unreliable"_L1) {
                        outcome.state = u"weak"_s;
                    } else {
                        // An empty helper result cannot authorize a large move.
                        candidate = acousticLyrics::assess(lyrics, rows, result, effectiveDuration,
                            check.isEmpty() ? QJsonObject{{u"lines"_s, QJsonArray{}}} : check, shiftMs);
                    }
                } else {
                    // A temporary resource spike between passes is not evidence
                    // against the song. Reuse the existing bounded retry budget.
                    outcome.state = u"resourceLimit"_s;
                    outcome.transient = true;
                }
            }
            switch (candidate.status) {
            case Status::Applied:
                if (fitsRecording(candidate.lyrics, effectiveDuration)) outcome.prepared = std::move(candidate.lyrics);
                break;
            case Status::CheckLargeMove: break; // confirmation deferred or unavailable
            case Status::Unchanged: outcome.state = u"unchanged"_s; break;
            case Status::Disagree: outcome.state = u"disagree"_s; break;
            case Status::Weak: outcome.state = u"weak"_s; break;
            }
        }
    } catch (const AiError &error) {
        outcome.transient = !verifying && error.reason() == "helper"_L1;
        if (error.reason() == "no-gpu"_L1) outcome.state = u"gpu"_s;
        else if (error.reason() == "gpu-load"_L1) outcome.state = u"gpuLoad"_s;
        else if (error.reason() == "too-short"_L1) outcome.state = u"audioFailed"_s;
        else if (error.reason() == "no-words"_L1 || error.reason() == "too-many-words"_L1) outcome.state = u"unsupported"_s;
        else outcome.state = u"aiFailed"_s;
    }
    co_return outcome;
}

QCoro::Task<LyricsTools::PreparationOutcome> LyricsTools::inferGuarded(
    Song song, Lyrics lyrics, TimingTarget target, QByteArray heard, int effectiveDuration, CancelToken token)
{
    QList<int> rows;
    QJsonArray words, known;
    for (qsizetype row = 0; row < lyrics.lines.size(); ++row) {
        const auto &line = lyrics.lines.at(row);
        if (!sungLine(line)) continue;
        rows.append(int(row));
        words.append(line.words);
        known.append(qint64(line.startTimeMs));
    }
    auto outcome = co_await prepareWithTarget(song, lyrics, target, heard, rows, words, known, effectiveDuration, token);
    // If w2v-BERT (+ TIFA) cannot align a Japanese track (common on high-pitched
    // or heavily processed Vocaloid singing), retry Stage 1 with installed CPU
    // HuBERT v4 (+ TIFA if ready) on the already-decoded PCM under identical safety gates.
    const bool primaryWasMusic = target.modelId == "w2v-bert-lyrics"_L1 || target.modelId == "tifa-ja-st"_L1;
    if (outcome.prepared.lines.isEmpty()
        && (outcome.state == "weak"_L1 || outcome.state == "disagree"_L1)
        && primaryWasMusic && m_models->device() != "gpu"_L1
        && m_models->supportsSingingRefiner(lyrics)) {
        if (readyModel("hubert-ja"_L1)) {
            const bool cpuReady = co_await QtConcurrent::run(preparationGuard(false));
            throwIfCancelled(token);
            // Re-check readiness and GPU pinning after the async headroom check.
            if (cpuReady && m_models->device() != "gpu"_L1) {
                if (auto *hubert = readyModel("hubert-ja"_L1)) {
                    const auto fallbackTarget = timingTarget(hubert, &lyrics);
                    auto fallback = co_await prepareWithTarget(
                        song, lyrics, fallbackTarget, heard, rows, words, known, effectiveDuration, token);
                    if (!fallback.prepared.lines.isEmpty() || fallback.state == "unchanged"_L1)
                        outcome = std::move(fallback);
                }
            }
        }
    }
    co_return outcome;
}

QCoro::Task<LyricsTools::RemoteTiming> LyricsTools::alignRemote(
    Song song, Lyrics lyrics, QByteArray heard, CancelToken token, std::function<void(double)> progress)
{
    RemoteTiming result;
    // The person at this computer comes first, and one request at a time.
    if (m_job != None || m_remote.isRunning()) {
        result.failure = u"busy"_s;
        co_return result;
    }
    if (!isAvailable()) {
        result.failure = u"unavailable"_s;
        co_return result;
    }
    // The same eligibility as lyrics of this computer's own: no overlong
    // song, and never over word timings someone already has.
    const bool sung = std::any_of(lyrics.lines.cbegin(), lyrics.lines.cend(), sungLine);
    const bool worded = std::any_of(lyrics.lines.cbegin(), lyrics.lines.cend(),
                                    [](const LyricLine &line) { return line.timings.size() > 1; });
    if (!sung || worded || lyrics.lines.size() > 512 || song.durationMs <= 0 || song.durationMs > 900'000) {
        result.failure = u"unsupported"_s;
        co_return result;
    }
    auto *model = timingModelFor(lyrics, song.durationMs);
    if (!model || !model->isReady()) {
        result.failure = u"model"_s;
        co_return result;
    }
    const auto target = timingTarget(model, &lyrics);
    stopPreparation();
    const auto own = m_remote.renew();
    const auto forward = std::make_shared<std::function<void()>>([own] { own->cancel(); });
    if (token) token->watch(forward);
    if (isCancelled(token)) own->cancel();
    m_remoteProgress = std::move(progress);
    PreparationOutcome outcome;
    try {
        if (heard.isEmpty()) {
            heard = co_await m_core->hear(song.uri, own);
            throwIfCancelled(own);
        }
        if (heard.isEmpty() || heard.size() % 2 || heard.size() / 32 > 900'000) throw AiError(u"too-short"_s);
        const bool ready = co_await QtConcurrent::run(preparationGuard(target.device != "cpu"_L1));
        throwIfCancelled(own);
        if (!ready) {
            outcome.state = u"busy"_s;
        } else {
            const int heardMs = int(heard.size() / 32);
            const int duration = closeDuration(song.durationMs, heardMs)
                ? std::max(song.durationMs, heardMs) : song.durationMs;
            outcome = co_await inferGuarded(song, lyrics, target, heard, duration, own);
        }
    } catch (const Cancelled &) {
        outcome.state = u"cancelled"_s;
    } catch (const AiError &error) {
        outcome.state = error.reason() == "too-short"_L1 ? u"audioFailed"_s : u"aiFailed"_s;
    } catch (const SpotifyError &) {
        outcome.state = u"audioFailed"_s;
    }
    if (!isCancelled(own)) m_prepareWatchdog.stop();
    m_remoteProgress = {};
    if (isCancelled(own)) outcome = {{}, u"cancelled"_s, false};
    m_remote.finish(own);
    if (!outcome.prepared.lines.isEmpty()) {
        result.lyrics = std::move(outcome.prepared);
        result.model = target.modelId;
    } else {
        result.failure = outcome.state;
    }
    schedulePreparation();
    co_return result;
}

QCoro::Task<> LyricsTools::prepareTiming(Song song, Lyrics lyrics, TimingTarget target, QByteArray key, CancelToken token)
{
    PreparationOutcome outcome;
    int preparedDuration = song.durationMs;
    try {
        const bool ready = co_await QtConcurrent::run(preparationGuard(target.device != "cpu"_L1));
        throwIfCancelled(token);
        if (!ready) {
            endSpeechBatch();
            m_preparing.finish(token);
            m_preparingUri.clear();
            m_underLoad = true;
            m_prepareLater.start(15'000);
            emit preparationChanged();
            co_return;
        }
        m_preparingState = u"audio"_s;
        m_prepareWatchdog.start(90'000);
        emit preparationChanged();
        throwIfCancelled(token);
        QByteArray heard = co_await m_core->hear(song.isLocalFile() ? song.localPath() : song.uri, token);
        throwIfCancelled(token);
        if (heard.isEmpty() || heard.size() % 2) throw AiError(u"too-short"_s);
        const int heardMs = int(std::min<qsizetype>(heard.size() / 32, 1'000'000));
        const bool liveCurrent = song.uri == m_song.uri && m_player->durationMs() > 0;
        const int effectiveDuration = (!liveCurrent && closeDuration(song.durationMs, heardMs))
            ? std::max(song.durationMs, heardMs) : song.durationMs;
        preparedDuration = effectiveDuration;
        outcome = co_await inferGuarded(song, lyrics, target, heard, effectiveDuration, token);
    } catch (const Cancelled &) {
        if (isCancelled(token)) co_return;
        outcome.state = u"audioFailed"_s;
    } catch (const AiError &error) {
        outcome.state = error.reason() == "too-short"_L1 ? u"audioFailed"_s : u"aiFailed"_s;
    } catch (const SpotifyError &error) {
        outcome.transient = PlaybackController::transientLyricsError(error);
        outcome.state = u"audioFailed"_s;
    }
    if (isCancelled(token)) co_return;
    m_prepareWatchdog.stop();
    m_handoff.stop();
    m_preparing.finish(token);
    m_preparingUri.clear();
    if (!outcome.prepared.lines.isEmpty()) {
        m_attempts.remove(song.uri);
        m_preparedTimings.insert(key, new PreparedTiming{preparedDuration, std::move(outcome.prepared)});
    } else {
        rememberFailure(song.uri, key, song.durationMs, outcome.state, outcome.transient);
    }
    schedulePreparation();
}

void LyricsTools::rememberFailure(const QString &uri, const QByteArray &key, int durationMs,
                                  QString state, bool transient)
{
    // Yield to other songs before one delayed retry. Timeouts and helper
    // errors share the same budget, even if the next attempt fails differently.
    const bool failedSingingWorker = state == "singingUnavailable"_L1;
    const auto previous = m_attempts.value(uri);
    const bool retry = transient && (previous.key != key || !closeDuration(previous.durationMs, durationMs));
    if (retry) {
        const bool audio = state == "audioFailed"_L1
            || (state == "timeout"_L1 && m_preparingState == "audio"_L1);
        if (state == "resourceLimit"_L1) state = u"busy"_s;
        else state = audio ? u"audioRetry"_s : u"aiRetry"_s;
        QTimer::singleShot(2'100, this, &LyricsTools::schedulePreparation);
    }
    const bool cooldown = !retry && (state == "resourceLimit"_L1 || state == "timeout"_L1);
    const auto expiry = retry ? QDeadlineTimer(2'000)
        : cooldown ? QDeadlineTimer(300'000)
        : QDeadlineTimer(QDeadlineTimer::Forever);
    m_attempts.insert(uri, {key, state, expiry, durationMs, failedSingingWorker});
}

} // namespace swiftify
