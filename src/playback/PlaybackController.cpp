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

#include "playback/PlaybackController.h"

#include "app/ErrorCenter.h"
#include "app/Paths.h"
#include "app/Settings.h"
#include "core/BoundedRead.h"
#include "core/PlaybackCore.h"
#include "spotify/SpotifySession.h"
#include "playback/PlaybackState.h"

#include <QCoreApplication>
#include <QCryptographicHash>
#include <QJsonDocument>
#include <QUrl>
#include <QJsonArray>
#include <QFileInfo>
#include <QFile>
#include <QDir>
#include <QHash>
#include <QJsonObject>
#include <QLocale>
#include <QLoggingCategory>
#include <QPointer>
#include <QQmlEngine>
#include <QRandomGenerator>
#include <QSaveFile>
#include <QSet>

#include <QCoroFuture>
#include <QCoroTimer>
#include <QtConcurrent>

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <iterator>
#include <utility>

namespace swiftify {

Q_LOGGING_CATEGORY(lcPlayer, "swiftify.player");

namespace {

PlaybackController *s_instance = nullptr;

/// Operation category from http_audio::describe_fetch_error; details stay in the log.
constexpr QLatin1StringView kTemporaryAudioFetch{"temporary audio fetch failure: "};
/// the core's word for a stream cut off by a refusal (local_seek in lib.rs)
const QString kStreamRefused = QStringLiteral("YouTube Music stopped sending this song.");
const QString kCatchphrase = QStringLiteral("i mean i guess bro");
const QString kNoCaptions = QStringLiteral("This episode has no captions.");
const QString kVolumeKey = QStringLiteral("playerVolume");
const QString kVolumeBeforeMuteKey = QStringLiteral("playerVolumeBeforeMute");
const QString kLyricsDelayKey = QStringLiteral("lyricsDelayMs");
constexpr int kLyricsDelayLimitMs = 10'000;
constexpr qsizetype kLyricsCacheBytes = 8 * 1024 * 1024;
// Charge at least 1/64 of the budget per entry so short lyrics keep the
// previous count limit as longer word-timed documents consume their own cost.
constexpr qsizetype kLyricsCacheMinimumEntryBytes = kLyricsCacheBytes / 64;

QString trackLyricsDelayKey(const Song &song)
{
    const auto id = QCryptographicHash::hash(song.uri.toUtf8(), QCryptographicHash::Sha256).toHex();
    return QStringLiteral("trackLyricsDelayMs/") + QString::fromLatin1(id);
}

/// how long lyrics that were found are taken as the best there are: those
/// with less to them might be bettered sooner
std::chrono::seconds lyricsFreshness(const std::optional<Lyrics> &lyrics)
{
    using std::chrono::days;
    if (!lyrics) return std::chrono::hours(12);
    if (!lyrics->synchronized) return days(2);
    const bool byWord = std::any_of(lyrics->lines.cbegin(), lyrics->lines.cend(),
                                    [](const LyricLine &line) { return line.timings.size() > 1; });
    return byWord ? days(60) : days(7);
}

/// the files a song's own lyrics can be in, beside `base`
QStringList lyricsFiles(const QString &base)
{
    if (base.isEmpty()) return {};
    const QFileInfo info(base);
    QStringList files;
    for (const char *suffix : {".swiftify.ttml", ".lrc", ".ttml"}) {
        files.append(info.dir().filePath(info.completeBaseName() + QLatin1StringView(suffix)));
    }
    return files;
}

qsizetype lyricsStorageBytes(const Lyrics &lyrics)
{
    qsizetype bytes = sizeof(Lyrics)
        + lyrics.lines.capacity() * sizeof(LyricLine)
        + (lyrics.language.capacity() + lyrics.provider.capacity()) * sizeof(QChar);
    for (const auto &line : lyrics.lines) {
        bytes += (line.words.capacity() + line.background.capacity()) * sizeof(QChar)
            + (line.timings.capacity() + line.backgroundTimings.capacity()) * sizeof(LyricWord);
    }
    return bytes;
}

const QString kPlaybackStateKey = QStringLiteral("lastPlaybackState");

/// a restart is offered after this much of a song has played
constexpr quint32 kRestartThresholdMs = 3'000;
/// how much sooner a crossfade into a YouTube Music song starts, for the
/// stream to open while the last song still plays
constexpr quint32 kCrossfadeStreamLeadMs = 1'500;

/// songs that will not load are passed over until there are this many of them
/// in a row: a queue that fills itself might have no end of them
constexpr int kMostSkippedInARow = 20;

/// one album for crossfading: the same release, or for files without one,
/// the same album name and artists
bool sameAlbum(const Song &a, const Song &b)
{
    if (!a.albumUri.isEmpty() && !b.albumUri.isEmpty()) return a.albumUri == b.albumUri;
    if (!a.albumId.isEmpty() && !b.albumId.isEmpty()) return a.albumId == b.albumId;
    return !a.albumName.isEmpty() && a.albumName.compare(b.albumName, Qt::CaseInsensitive) == 0
        && a.artists.compare(b.artists, Qt::CaseInsensitive) == 0;
}

} // namespace

PlaybackController::PlaybackController(PlaybackCore *core, SpotifySession *session, Settings *settings,
                                       ErrorCenter *errors, QObject *parent, bool youtubeMusic)
    : QObject(parent)
    , m_core(core)
    , m_session(session)
    , m_settings(settings)
    , m_errors(errors)
    , m_youtubeMusic(youtubeMusic)
    , m_upNext(new SongListModel(this))
    , m_previouslyPlayed(new SongListModel(this))
    , m_lyricsModel(new LyricsModel(this))
    , m_lyricsCache(kLyricsCacheBytes)
{
    if (!s_instance) {
        s_instance = this;
    }

    m_lyricsPriority.setSingleShot(true);
    connect(&m_lyricsPriority, &QTimer::timeout, this, &PlaybackController::prefetchNextLyrics);
    m_pollTimer.setInterval(250);
    connect(&m_pollTimer, &QTimer::timeout, this, &PlaybackController::pollPlayback);
    m_lyricBoundary.setSingleShot(true);
    m_lyricBoundary.setTimerType(Qt::PreciseTimer);
    connect(&m_lyricBoundary, &QTimer::timeout, this, [this] {
        if (!m_currentSong || !m_playing || !m_localClock || m_loading || m_seekRequest.isRunning()) return;
        const auto clock = m_core->playbackClock();
        // The regular playback poll owns clock changes, seek recovery and
        // output stalls. This timer can only advance the active local clock.
        if (!clock.local || clock.revision != m_clockRevision) return;
        if (clock.positionMs <= m_livePositionMs) {
            if (m_lyricBoundaryRetries < 2) {
                ++m_lyricBoundaryRetries;
                m_lyricBoundary.start(2);
            }
            return;
        }
        m_lyricBoundaryRetries = 0;
        setLivePosition(clock.positionMs);
    });
    m_ytHistoryTimer.setSingleShot(true);
    connect(&m_ytHistoryTimer, &QTimer::timeout, this, &PlaybackController::triggerYoutubeHistoryReport);
    m_networkRetryTimer.setSingleShot(true);
    connect(&m_networkRetryTimer, &QTimer::timeout, this, [this] {
        emit streamFormatChanged();
        if (m_currentSong && m_currentSong->isYoutubeMusic() && !m_playing) resume();
    });
    const auto applyQuality = [this] {
        const QString quality = m_settings->youtubeAudioQuality();
        m_core->setYoutubeAudioQuality(quality == QLatin1StringView("aac") ? 1 : quality == QLatin1StringView("low") ? 2 : 0);
    };
    applyQuality();
    connect(m_settings, &Settings::youtubeAudioQualityChanged, this, [this, applyQuality] {
        applyQuality();
        if (m_youtubeMusic && !m_youtubePreload.isEmpty()) {
            m_youtubePreload.clear();
            preloadNextTrack();
        }
    });
    m_sleepTimer.setInterval(250);
    connect(&m_sleepTimer, &QTimer::timeout, this, &PlaybackController::sleepTimerTick);

    // std::clamp passes NaN, which a damaged file can hold and the core refuses
    const auto storedLevel = [this](const QString &key, double fallback, double low) {
        const double value = m_settings->value(key, fallback).toDouble();
        return std::isfinite(value) ? std::clamp(value, low, 1.0) : fallback;
    };
    const double storedVolume = storedLevel(kVolumeKey, 0.75, 0.0);
    m_volume = storedVolume;
    m_volumeBeforeMute = storedLevel(kVolumeBeforeMuteKey, storedVolume > 0.01 ? storedVolume : 0.75, 0.01);
    try {
        m_core->setVolume(float(m_volume));
    } catch (const SpotifyError &) {
    }

    const auto updateVisualizers = [this] {
        m_visualizersEnabled = m_settings->anyVisualizerEnabled();
        updatePlaybackWorkers();
    };
    m_visualizersEnabled = m_settings->anyVisualizerEnabled();
    connect(m_settings, &Settings::crossfadeEnabledChanged, this, [this] { preloadNextTrack(); });
    const auto setAutomix = [this] {
        try {
            m_core->setAutomix(m_settings->automix());
        } catch (const SpotifyError &) {
        }
        preloadNextTrack();
    };
    connect(m_settings, &Settings::automixChanged, this, setAutomix);
    if (m_settings->automix()) {
        setAutomix();
    }
    connect(m_settings, &Settings::lyricsGlobalOffsetMsChanged, this, [this] {
        emit lyricsDelayChanged();
        updateActiveLyricLine();
    });
    connect(m_settings, &Settings::visualizersEnabledChanged, this, updateVisualizers);
    connect(m_settings, &Settings::playerBarVisualizerChanged, this, updateVisualizers);
    connect(m_settings, &Settings::trackListVisualizerChanged, this, updateVisualizers);
    connect(m_settings, &Settings::immersiveVisualizerChanged, this, updateVisualizers);
    connect(m_settings, &Settings::lyricsPreparationChanged, this, &PlaybackController::prefetchNextLyrics);
    for (const auto signal : {&PlaybackController::repeatModeChanged, &PlaybackController::loopChanged,
                              &PlaybackController::sleepTimerChanged, &PlaybackController::queueChanged,
                              &PlaybackController::playingChanged}) {
        connect(this, signal, this, &PlaybackController::prefetchNextLyrics);
    }
    const auto reloadExternalLyrics = [this] {
        cancelLyricsPrefetch();
        if (m_currentSong && (m_currentSong->isYoutubeMusic() || m_currentSong->isLocalFile()) && !hasLocalLyrics()
            && (m_lyricsRequest.isRunning() || !m_lyrics || !m_lyrics->synchronized || m_lyricsFromExternal)) {
            loadLyrics(*m_currentSong);
        } else {
            prefetchNextLyrics();
        }
    };
    connect(m_settings, &Settings::externalLyricsEnabledChanged, this, reloadExternalLyrics);
    connect(m_settings, &Settings::externalLyricsProvidersChanged, this, reloadExternalLyrics);
    connect(m_settings, &Settings::externalLyricsForFilesChanged, this, reloadExternalLyrics);
    connect(m_settings, &Settings::wordLyricsChanged, this, [this] {
        cancelLyricsPrefetch();
        if (m_currentSong && m_currentSong->isYoutubeMusic() && !hasLocalLyrics()) loadLyrics(*m_currentSong);
        else prefetchNextLyrics();
    });
    connect(m_session, &SpotifySession::playbackConnected, this, [this] {
        try {
            m_core->setVolume(float(m_volume));
        } catch (const SpotifyError &) {
        }
    });
    connect(m_session, &SpotifySession::loggedOut, this, &PlaybackController::reset);

    restorePlaybackState();
    restoreLyricsDelay();
    m_checkpointTimer.setInterval(5000);
    connect(&m_checkpointTimer, &QTimer::timeout, this, &PlaybackController::savePlaybackState);
    m_saveTimer.setSingleShot(true);
    m_saveTimer.setInterval(150);
    connect(&m_saveTimer, &QTimer::timeout, this, &PlaybackController::savePlaybackState);
    connect(this, &PlaybackController::currentSongChanged, this, &PlaybackController::schedulePlaybackSave);
    connect(this, &PlaybackController::queueChanged, this, &PlaybackController::schedulePlaybackSave);
    // the songs a song-count timer waits for follow the queue as it changes
    connect(this, &PlaybackController::queueChanged, this, &PlaybackController::updateSleepAhead);
    connect(this, &PlaybackController::currentSongChanged, this, &PlaybackController::updateSleepAhead);
    connect(this, &PlaybackController::repeatModeChanged, this, &PlaybackController::updateSleepAhead);
    connect(this, &PlaybackController::shuffleChanged, this, &PlaybackController::schedulePlaybackSave);
    connect(m_settings, &Settings::historyPausedUntilChanged, this, &PlaybackController::updateYoutubeHistoryTimer);
    connect(m_settings, &Settings::youtubeHistoryChanged, this, &PlaybackController::updateYoutubeHistoryTimer);
    // another kind of shuffle reorders what is still to come
    connect(m_settings, &Settings::shuffleModeChanged, this, [this] {
        if (!m_shuffle || m_queue.size() < 2) return;
        rebuildShuffledQueue(m_currentSong);
        queueDidChange();
    });
    connect(this, &PlaybackController::repeatModeChanged, this, &PlaybackController::schedulePlaybackSave);
    connect(this, &PlaybackController::playingChanged, this, [this] {
        if (m_playing) m_checkpointTimer.start();
        else m_checkpointTimer.stop();
        schedulePlaybackSave();
    });
    connect(QCoreApplication::instance(), &QCoreApplication::aboutToQuit, this, &PlaybackController::savePlaybackState);
    connect(m_core, &PlaybackCore::remoteTrackStarted, this, &PlaybackController::adoptRemoteSong);
    connect(m_core, &PlaybackCore::remotePlayingChanged, this, &PlaybackController::followRemotePlaying);
    connect(m_core, &PlaybackCore::remoteVolumeChanged, this, &PlaybackController::followRemoteVolume);
}

PlaybackController::~PlaybackController()
{
    savePlaybackState();
    m_playbackRequest.cancel();
    m_seekRequest.cancel();
    m_lyricsRequest.cancel();
    cancelLyricsPrefetch();
    if (s_instance == this) {
        s_instance = nullptr;
    }
}

QString PlaybackController::playbackStateKey() const
{
    if (m_youtubeMusic) return QStringLiteral("youtubePlaybackStateV1");
    return m_session->isEnabled() ? kPlaybackStateKey : QStringLiteral("localPlaybackStateV1");
}

void PlaybackController::restorePlaybackState()
{
    auto serialized = m_settings->value(playbackStateKey());
    if (!serialized.isValid() && m_youtubeMusic) serialized = m_settings->value(QStringLiteral("localPlaybackStateV1"));
    if (!serialized.isValid() && !m_session->isEnabled()) serialized = m_settings->value(kPlaybackStateKey);
    const auto state = playbackstate::decode(serialized.toByteArray());
    if (!state) return;
    const Song &current = state->queue.at(state->currentIndex);
    const auto supported = [this](const Song &song) {
        return song.isLocalFile() || (song.isYoutubeMusic() ? m_youtubeMusic : m_session->isEnabled());
    };
    if (!supported(current)) return;
    m_queue = state->queue;
    m_shuffledQueue = state->shuffled;
    m_history = state->history;
    m_suggestions = state->suggestions;
    m_manual = state->manual;
    m_radioQueue = state->radio;
    const auto unsupported = [&](const Song &song) {
        if (supported(song)) return false;
        m_manual.remove(song.instanceId);
        m_suggestions.remove(song.instanceId);
        return true;
    };
    m_queue.removeIf(unsupported);
    m_shuffledQueue.removeIf(unsupported);
    m_history.removeIf(unsupported);
    m_shuffle = state->shuffle;
    m_repeatMode = RepeatMode(state->repeat);
    m_currentSong = current;
    m_currentArtworkUrl = current.artworkUrl;
    m_livePositionMs = m_publishedPositionMs = state->positionMs;
    m_durationMs = state->durationMs;
    m_resumePositionMs = state->positionMs;
    m_playbackNeedsLoad = true;
    m_restoredPlayback = true;
    // No core load, network call, preloading or sound on launch.
    if (m_currentSong->isLocalFile()) loadLyrics(*m_currentSong);
    m_upNext->setSongs(upNextSongs());
    m_previouslyPlayed->setSongs(previouslyPlayedSongs());
}

void PlaybackController::schedulePlaybackSave()
{
    if (!m_saveTimer.isActive()) m_saveTimer.start();
}

namespace {
const QString kLongSongPositionsKey = QStringLiteral("longSongPositions");
constexpr qint64 kLongSongMs = 15 * 60 * 1000;
/// less than this in, and the song starts over as it would anyway
constexpr qint64 kLongSongResumeMinMs = 30'000;
/// this close to the end, and the song counts as heard through
constexpr qint64 kLongSongEndMarginMs = 10'000;
constexpr qsizetype kLongSongEntries = 100;

QString longSongKey(const Song &song)
{
    return QString::fromLatin1(QCryptographicHash::hash(song.uri.toUtf8(), QCryptographicHash::Sha256).toHex().left(32));
}
} // namespace

void PlaybackController::rememberLongSongPosition(const Song &song, quint32 positionMs, quint32 durationMs)
{
    const qint64 duration = std::max<qint64>(durationMs, song.durationMs);
    const bool isPodcast = m_playingCollection.startsWith(QLatin1StringView("podcast:"))
        || song.isPodcastEpisode();
    if (!m_settings->resumeLongSongs() || (!isPodcast && duration < kLongSongMs)
        || duration < kLongSongResumeMinMs + kLongSongEndMarginMs
        || song.uri.isEmpty() || song.uri == QLatin1StringView(kLoadingTestUri)) {
        return;
    }
    if (positionMs < kLongSongResumeMinMs || qint64(positionMs) >= duration - kLongSongEndMarginMs) {
        forgetLongSongPosition(song);
        return;
    }
    QJsonObject positions = QJsonDocument::fromJson(m_settings->value(kLongSongPositionsKey).toByteArray()).object();
    const QString key = longSongKey(song);
    const QJsonArray previous = positions.value(key).toArray();
    // the periodic save writes only a move worth the disk
    if (previous.size() == 2 && std::abs(previous.at(0).toInteger() - qint64(positionMs)) < 5'000) {
        return;
    }
    positions.insert(key, QJsonArray {qint64(positionMs), QDateTime::currentSecsSinceEpoch()});
    while (positions.size() > kLongSongEntries) {
        auto oldest = positions.begin();
        for (auto entry = positions.begin(); entry != positions.end(); ++entry) {
            if (entry.value().toArray().at(1).toInteger() < oldest.value().toArray().at(1).toInteger()) oldest = entry;
        }
        positions.erase(oldest);
    }
    m_settings->setValue(kLongSongPositionsKey, QJsonDocument(positions).toJson(QJsonDocument::Compact));
}

quint32 PlaybackController::longSongResumePosition(const Song &song) const
{
    const bool isPodcast = m_playingCollection.startsWith(QLatin1StringView("podcast:"))
        || song.isPodcastEpisode();
    if (!m_settings->resumeLongSongs() || (!isPodcast && song.durationMs < kLongSongMs)) {
        return 0;
    }
    const QJsonObject positions =
        QJsonDocument::fromJson(m_settings->value(kLongSongPositionsKey).toByteArray()).object();
    const qint64 position = positions.value(longSongKey(song)).toArray().at(0).toInteger();
    const qint64 knownDuration = song.durationMs;
    if (position < kLongSongResumeMinMs
        || (knownDuration > 0 && position >= knownDuration - kLongSongEndMarginMs)) {
        return 0;
    }
    return quint32(position);
}

int PlaybackController::resumePositionMs(const Song &song) const
{
    return int(longSongResumePosition(song));
}

void PlaybackController::forgetLongSongPosition(const Song &song)
{
    const QVariant stored = m_settings->value(kLongSongPositionsKey);
    if (!stored.isValid()) return;
    QJsonObject positions = QJsonDocument::fromJson(stored.toByteArray()).object();
    positions.remove(longSongKey(song));
    if (positions.isEmpty()) {
        m_settings->remove(kLongSongPositionsKey);
    } else {
        m_settings->setValue(kLongSongPositionsKey, QJsonDocument(positions).toJson(QJsonDocument::Compact));
    }
}

bool PlaybackController::playingWholeAlbum(const Song &song) const
{
    if (m_shuffle || song.albumName.isEmpty() || m_queue.size() < 2) {
        return false;
    }
    return std::all_of(m_queue.cbegin(), m_queue.cend(), [&](const Song &item) {
        return item.albumName == song.albumName && item.albumUri == song.albumUri && item.isLocalFile();
    });
}

void PlaybackController::applyReplayGain(const Song &song)
{
    const QString mode = m_settings->replayGainMode();
    const bool preferAlbum = mode == QLatin1StringView("album")
        || (mode == QLatin1StringView("auto") && playingWholeAlbum(song));
    try {
        m_core->setReplayGain(preferAlbum, float(m_settings->replayGainPreampDb()),
                              float(m_settings->replayGainUntaggedDb()));
    } catch (const SpotifyError &error) {
        qCWarning(lcPlayer) << "ReplayGain was not applied:" << error.message();
    }
}

void PlaybackController::savePlaybackState()
{
    if (m_currentSong && !m_playbackNeedsLoad) {
        rememberLongSongPosition(*m_currentSong, m_livePositionMs, m_durationMs);
    }
    if (!m_currentSong) {
        if (m_settings->contains(playbackStateKey())) {
            m_settings->remove(playbackStateKey());
            m_settings->sync();
        }
        return;
    }
    const QByteArray state = playbackstate::encode(m_queue, m_shuffledQueue, m_history, *m_currentSong,
        m_livePositionMs, m_durationMs, m_shuffle, int(m_repeatMode), m_suggestions, m_radioQueue, m_manual);
    // Debug loading tests and unsupported URIs must not replace a real song.
    if (state.isEmpty() || state == m_settings->value(playbackStateKey()).toByteArray()) return;
    m_settings->setValue(playbackStateKey(), state);
    m_settings->sync();
}

PlaybackController *PlaybackController::instance()
{
    return s_instance;
}

PlaybackController *PlaybackController::create(QQmlEngine *, QJSEngine *)
{
    QJSEngine::setObjectOwnership(s_instance, QJSEngine::CppOwnership);
    return s_instance;
}

void PlaybackController::reportError(const QString &context, const QString &message)
{
    qCWarning(lcPlayer).noquote() << context << ':' << message;
    if (message.startsWith(kTemporaryAudioFetch)) {
        // Keep the diagnostic HTTP/I/O detail in the log, not in the UI.
        m_errors->show(tr("The audio input stopped responding."));
        return;
    }
    // without an account YouTube Music sends the first minute or so of some songs
    m_errors->show(message == kStreamRefused && !m_youtubeSignedIn
                       ? tr("YouTube Music stopped sending this song. Connecting your account may let it play on.")
                       : message);
}

void PlaybackController::setStatus(const QString &status)
{
    m_session->setStatus(status);
}

void PlaybackController::adoptRemoteSong(const Song &song)
{
    // a resume of ours still running would play over it
    cancelPlaybackRequest();
    if (m_currentSong && !m_currentSong->isSameInstance(song)) {
        m_history.append(*m_currentSong);
    }
    m_remote = true;
    m_crossfadeStarted = false;
    m_playbackNeedsLoad = false;
    // a song restored from the last run, waiting for play, is not what plays
    m_restoredPlayback = false;
    m_resumePositionMs = 0;
    // what comes next is up to whoever started it; swiftify's own up next
    // would only be wrong about it
    ++m_queueRevision;
    m_suggestions.clear();
    m_manual.clear();
    m_radioQueue = false;
    ++m_playInstanceSerial;
    m_youtubeHistoryRecorded = false;
    m_youtubeHistoryInFlight = false;
    m_youtubeHeardMs = 0;
    m_ytHeardElapsed.invalidate();
    m_ytHistoryTimer.stop();
    m_lyricsCache.clear();
    m_lyricsRequest.cancel();
    clearLyrics(true);
    m_resumeQueueAtTail = false;
    m_queue = {song};
    m_shuffledQueue = {song};
    setCurrentSong(song);
    setLoading(false);
    setLivePosition(m_core->playbackPositionMs());
    setDuration(quint32(std::max(song.durationMs, 0)));
    loadLyrics(song);
    queueDidChange();
    setStatus(QStringLiteral("Playing"));
    setPlaying(true);
    syncMediaSession();
}

void PlaybackController::followRemotePlaying(bool playing)
{
    // a song of ours still loading says nothing of anyone else's choice
    if (!m_currentSong || playing == m_playing || m_playbackRequest.isRunning()) {
        return;
    }
    setStatus(playing ? QStringLiteral("Playing") : QStringLiteral("Paused"));
    setPlaying(playing);
    syncMediaSession();
}

void PlaybackController::followRemoteVolume(float volume)
{
    const double clamped = std::clamp(double(volume), 0.0, 1.0);
    if (std::abs(clamped - m_volume) < 0.005) {
        return;
    }
    m_volume = clamped;
    m_settings->setValue(kVolumeKey, clamped);
    if (clamped > 0.01) {
        m_volumeBeforeMute = clamped;
        m_settings->setValue(kVolumeBeforeMuteKey, clamped);
    }
    emit volumeChanged();
}

// --- state ---------------------------------------------------------------------------

void PlaybackController::setCurrentSong(const std::optional<Song> &song, quint32 crossfadeMs)
{
    m_seekRequest.cancel();
    const bool changed = song.has_value() != m_currentSong.has_value()
        || (song && m_currentSong && !song->isSameInstance(*m_currentSong));
    m_currentSong = song;
    const QUrl nextArt = song ? song->artworkUrl : QUrl();
    const bool artChanged = m_currentArtworkUrl != nextArt;
    m_currentArtworkUrl = nextArt;
    restoreLyricsDelay();
    m_crossfadeMs = crossfadeMs;
    m_crossfadeDeadline.setRemainingTime(qint64(crossfadeMs));
    if (changed) {
        clearLoop();
        emit currentSongChanged();
    }
    if (changed || artChanged) {
        emit currentArtworkChanged();
    }
}

int PlaybackController::crossfadeRemainingMs() const
{
    return m_crossfadeMs > 0 ? int(m_crossfadeDeadline.remainingTime()) : 0;
}

void PlaybackController::setPlaying(bool playing)
{
    if (m_playing == playing) {
        return;
    }
    m_playing = playing;
    scheduleLyricBoundary(qint64(m_livePositionMs) - lyricsOffsetMs(), m_activeLyricIndex);
    emit playingChanged();
    updatePlaybackWorkers();
    updateYoutubeHistoryTimer();
    if (m_playing) {
        preloadNextTrack();
    } else {
        cancelLyricsPrefetch();
    }
}

void PlaybackController::setLoading(bool loading)
{
    if (m_loading != loading) {
        m_loading = loading;
        scheduleLyricBoundary(qint64(m_livePositionMs) - lyricsOffsetMs(), m_activeLyricIndex);
        emit loadingChanged();
        updateYoutubeHistoryTimer();
    }
}

void PlaybackController::setLivePosition(quint32 positionMs)
{
    const bool couldRestart = m_livePositionMs > kRestartThresholdMs;
    const bool liveChanged = m_livePositionMs != positionMs;
    if (liveChanged) {
        m_lyricBoundaryRetries = 0;
    }
    m_livePositionMs = positionMs;
    updateActiveLyricLine();
    if (liveChanged) {
        emit livePositionChanged();
    }
    // the clock and the bar only show whole seconds' worth of change. going
    // backwards is a seek or a new song, and always shows at once.
    if (positionMs / 1000 != m_publishedPositionMs / 1000 || positionMs < m_publishedPositionMs) {
        m_publishedPositionMs = positionMs;
        emit positionChanged();
    }
    if (couldRestart != (positionMs > kRestartThresholdMs)) {
        emit queueChanged();
    }
}

void PlaybackController::setDuration(quint32 durationMs)
{
    if (m_durationMs != durationMs) {
        m_durationMs = durationMs;
        emit durationChanged();
    }
    if (durationMs > 0 && m_lyricsAwaitingDuration && m_currentSong && m_currentSong->isYoutubeMusic()
        && !m_loadingLyrics && (!m_lyrics || !m_lyrics->synchronized) && !hasLocalLyrics()
        && m_settings->externalLyricsEnabled()) {
        m_lyricsAwaitingDuration = false;
        if (m_currentSong->durationMs <= 0) {
            m_currentSong->durationMs = int(durationMs);
        }
        loadLyrics(*m_currentSong);
    }
}

// --- queue ---------------------------------------------------------------------------

const QList<Song> &PlaybackController::activeQueue() const
{
    return m_shuffle && !m_shuffledQueue.isEmpty() ? m_shuffledQueue : m_queue;
}

int PlaybackController::currentQueueIndex() const
{
    if (!m_currentSong) {
        return -1;
    }
    const QList<Song> &queue = activeQueue();
    for (qsizetype index = 0; index < queue.size(); ++index) {
        if (queue.at(index).isSameInstance(*m_currentSong)) {
            return int(index);
        }
    }
    return -1;
}

QList<Song> PlaybackController::upNextSongs() const
{
    const QList<Song> &queue = activeQueue();
    const int index = currentQueueIndex();
    if (index < 0) {
        return queue;
    }
    return queue.mid(index + 1);
}

QList<Song> PlaybackController::previouslyPlayedSongs() const
{
    // shuffle keeps its own history, because the queue order no longer describes it
    if (m_shuffle) {
        return m_history;
    }
    const int index = currentQueueIndex();
    return index < 0 ? QList<Song> {} : activeQueue().mid(0, index);
}

std::optional<Song> PlaybackController::playableFrom(int index, int direction, bool allowWrap) const
{
    const QList<Song> &queue = activeQueue();
    for (qsizetype step = 1; step <= queue.size(); ++step) {
        qsizetype row = index + step * direction;
        if (row < 0 || row >= queue.size()) {
            if (!allowWrap) {
                break;
            }
            row = (row + queue.size()) % queue.size();
        }
        // Manual tracks play once, not once per loop of the playlist.
        if (direction > 0 && row <= index && isManuallyQueued(queue.at(row))) continue;
        if (queue.at(row).isPlayable) {
            return queue.at(row);
        }
    }
    return std::nullopt;
}

std::optional<Song> PlaybackController::nextQueueSong(bool allowWrap) const
{
    return playableFrom(m_currentSong ? currentQueueIndex() : -1, 1, allowWrap);
}

std::optional<Song> PlaybackController::upcomingSong() const
{
    return nextQueueSong(m_repeatMode == RepeatMode::All);
}

std::optional<Song> PlaybackController::precedingSong() const
{
    if (m_shuffle) {
        const auto found = std::find_if(m_history.crbegin(), m_history.crend(),
                                        [](const Song &song) { return song.isPlayable; });
        return found == m_history.crend() ? std::nullopt : std::optional(*found);
    }
    const int index = currentQueueIndex();
    if (index < 0) {
        return std::nullopt;
    }
    return playableFrom(index, -1, m_repeatMode == RepeatMode::All);
}

bool PlaybackController::canSkipBackward() const
{
    return m_currentSong && (m_livePositionMs > kRestartThresholdMs || canSelectPreviousSong());
}

bool PlaybackController::canSelectPreviousSong() const
{
    return m_currentSong && (m_remote || precedingSong().has_value());
}

bool PlaybackController::canSkipForward() const
{
    if (m_remote && m_currentSong) {
        return true;
    }
    const QList<Song> &queue = activeQueue();
    const int index = currentQueueIndex();
    if (!m_currentSong || queue.isEmpty() || index < 0) {
        return false;
    }
    return nextQueueSong(m_repeatMode == RepeatMode::All).has_value();
}

void PlaybackController::rebuildShuffledQueue(const std::optional<Song> &startingWith)
{
    QList<Song> remaining = shuffledSongs(m_queue);
    if (!m_suggestions.isEmpty()) {
        std::stable_partition(remaining.begin(), remaining.end(),
                              [this](const Song &item) { return !m_suggestions.contains(item.instanceId); });
    }
    if (startingWith) {
        const auto found = std::find_if(remaining.begin(), remaining.end(),
                                         [&](const Song &song) { return song.isSameInstance(*startingWith); });
        if (found != remaining.end()) {
            const Song first = *found;
            remaining.erase(found);
            remaining.prepend(first);
        }
    }
    m_shuffledQueue = remaining;
    if (startingWith && !m_manual.isEmpty()) anchorManual(*startingWith, pendingManual());
}

QList<Song> PlaybackController::shuffledSongs(const QList<Song> &songs) const
{
    const shuffle::Mode mode = shuffle::modeFromName(m_settings->shuffleMode());
    const shuffle::PlayCounts plays = mode == shuffle::Mode::Favourites && m_playCounts ? m_playCounts() : shuffle::PlayCounts();
    return shuffle::shuffled(songs, mode, plays, QDateTime::currentMSecsSinceEpoch(), *QRandomGenerator::global());
}

void PlaybackController::refreshSongDetails(const QList<Song> &fresh)
{
    QHash<QString, const Song *> byUri;
    for (const Song &song : fresh) {
        byUri.insert(song.uri, &song);
    }
    const auto update = [&](Song &song) {
        const Song *found = song.isLocalFile() ? byUri.value(song.uri) : nullptr;
        if (!found
            || (found->name == song.name && found->artists == song.artists && found->albumName == song.albumName
                && found->artworkUrl == song.artworkUrl && found->durationMs == song.durationMs)) {
            return false;
        }
        const quint64 instance = song.instanceId;
        song = *found;
        song.instanceId = instance;
        return true;
    };
    bool queueChanged = false;
    for (QList<Song> *songs : {&m_queue, &m_shuffledQueue, &m_history}) {
        for (Song &song : *songs) {
            queueChanged = update(song) || queueChanged;
        }
    }
    if (queueChanged) {
        queueDidChange();
    }
    if (m_currentSong && update(*m_currentSong)) {
        const bool artChanged = m_currentArtworkUrl != m_currentSong->artworkUrl;
        m_currentArtworkUrl = m_currentSong->artworkUrl;
        emit currentSongChanged();
        if (artChanged) {
            emit currentArtworkChanged();
        }
        syncMediaSession();
    }
}

void PlaybackController::finishQueueEdit()
{
    m_resumeQueueAtTail = false;
    emit queueEdited();
    queueDidChange();
    syncMediaSession();
}

void PlaybackController::queueDidChange()
{
    m_upNext->setSongs(upNextSongs());
    m_previouslyPlayed->setSongs(previouslyPlayedSongs());
    emit queueChanged();
    preloadNextTrack();
}

void PlaybackController::preloadNextTrack()
{
    const std::optional<Song> next = m_repeatMode == RepeatMode::One ? m_currentSong : upcomingSong();
    if (m_playing && next && next->isLocalFile() && next->uri != m_preparedFile && m_settings->automix()
        && crossfadeEnabled()) {
        m_preparedFile = next->uri;
        m_core->prepareFile(next->localPath());
    } else if (!next || !next->isLocalFile()) {
        m_preparedFile.clear();
    }
    if (m_youtubeMusic) {
        if (!m_playing) return;
        const QString uri = next && next->isYoutubeMusic() ? next->uri : QString{};
        if (uri != m_youtubePreload) {
            m_youtubePreload = uri;
            m_core->preloadYoutubeTrack(uri);
        }
        prefetchNextLyrics();
        return;
    }
    if (!m_playing || !m_currentSong || m_currentSong->isLocalFile()
        || !next || next->isLocalFile()) {
        return;
    }
    try {
        m_core->preloadTrack(next->uri, crossfadeEnabled());
    } catch (const SpotifyError &error) {
        qCDebug(lcPlayer) << "Could not preload the next track:" << error.message();
    }
}

void PlaybackController::syncMediaSession()
{
    emit mediaStateChanged();
}

// --- starting songs -------------------------------------------------------------------------

void PlaybackController::play(const Song &song, const QList<Song> &queue, bool fromSearch)
{
    beginPlayback(song, queue, fromSearch);
}

void PlaybackController::setPlayingCollection(const SongListModel *model)
{
    const QString collection = model ? model->collection() : QString();
    const QString name = model ? model->collectionName() : QString();
    if (collection == m_playingCollection && name == m_playingCollectionName) return;
    m_playingCollection = collection;
    m_playingCollectionName = name;
    emit playingCollectionChanged();
}

void PlaybackController::setCrossfadeOverride(int seconds)
{
    seconds = std::clamp(seconds, -1, 12);
    if (seconds == m_crossfadeOverride) return;
    m_crossfadeOverride = seconds;
    preloadNextTrack();
}

bool PlaybackController::crossfadeEnabled() const
{
    return m_crossfadeOverride < 0 ? m_settings->crossfadeEnabled() : m_crossfadeOverride > 0;
}

int PlaybackController::crossfadeSeconds() const
{
    return m_crossfadeOverride > 0 ? m_crossfadeOverride : m_settings->crossfadeDurationSeconds();
}

void PlaybackController::playFromModel(SongListModel *model, int index, bool fromSearch)
{
    if (!model || index < 0 || index >= model->count()) {
        return;
    }
    beginPlayback(model->songs().at(index), model->songs(), fromSearch, 0, QueueMode::Keep, fromSearch ? nullptr : model);
}

void PlaybackController::shufflePlay(SongListModel *model)
{
    if (!model || model->count() == 0) {
        return;
    }
    const int index = int(QRandomGenerator::global()->bounded(model->count()));
    beginPlayback(model->songs().at(index), model->songs(), false, 0, QueueMode::Shuffle, model);
}

void PlaybackController::playInOrder(SongListModel *model)
{
    if (!model || model->count() == 0) {
        return;
    }
    beginPlayback(model->songs().at(0), model->songs(), false, 0, QueueMode::InOrder, model);
}

void PlaybackController::playSong(const Song &song)
{
    beginPlayback(song, {song}, false);
}

void PlaybackController::playLoadingTest()
{
    Song song;
    song.name = QStringLiteral("Loading Test");
    song.artists = QStringLiteral("Material Audio");
    song.albumName = QStringLiteral("Debugging");
    song.uri = QString::fromLatin1(kLoadingTestUri);
    song.durationMs = 180'000;
    beginPlayback(song, {song}, false);
}

void PlaybackController::playFrom(const Song &song, int positionMs)
{
    if (m_currentSong && m_currentSong->uri == song.uri && !m_playbackNeedsLoad && !m_loading) {
        seek(positionMs);
        if (!m_playing) resume();
        return;
    }
    beginPlayback(song, {song}, false, quint32(std::max(0, positionMs)));
}

void PlaybackController::playRadio(const QList<Song> &tracks)
{
    if (tracks.isEmpty()) return;
    beginPlayback(tracks.first(), tracks, false, 0, QueueMode::Radio);
}

void PlaybackController::beginPlayback(const Song &song, const QList<Song> &queue, bool fromSearch,
                                       quint32 initialPositionMs, QueueMode mode, const SongListModel *collection)
{
    const bool shuffle = mode == QueueMode::Shuffle || (mode != QueueMode::InOrder && m_shuffle);
    const auto selected = std::find(queue.cbegin(), queue.cend(), song);
    const bool inQueue = selected != queue.cend();
    if (song.isYoutubeMusic() && !song.isPlayable) {
        // A live station may still be visible in a playlist or a direct link.
        // With no playable successor, do not replace an already playing queue.
        const auto first = shuffle || m_repeatMode == RepeatMode::All ? queue.cbegin() : selected;
        if (!inQueue || std::none_of(first, queue.cend(), [](const Song &item) { return item.isPlayable; })) {
            m_errors->show(tr("This song cannot be played."));
            return;
        }
    }
    // Carry requests, not the previous playlist or its recommended tracks.
    auto pending = pendingManual();
    if (!pending.isEmpty()) {
        // A model can itself contain an earlier queue snapshot.
        QSet<quint64> ids;
        for (const auto &item : queue) ids.insert(item.instanceId);
        ids.insert(song.instanceId);
        for (auto &item : pending) {
            if (ids.contains(item.instanceId)) item = item.freshInstance();
        }
    }
    m_manual.clear();
    setPlayingCollection(collection);
    ++m_queueRevision;
    m_suggestions.clear();
    m_radioQueue = mode == QueueMode::Radio;
    const bool orderChanged = m_shuffle != shuffle;
    m_shuffle = shuffle;
    m_queue = inQueue ? queue : QList<Song> {song};
    m_history.clear();
    if (m_shuffle) {
        rebuildShuffledQueue(song);
    } else {
        m_shuffledQueue.clear();
    }
    if (orderChanged) emit shuffleChanged();
    if (!song.isPlayable) {
        const QList<Song> &active = activeQueue();
        const auto at = std::find_if(active.begin(), active.end(),
                                     [&](const Song &item) { return item.isSameInstance(song); });
        if (const auto next = playableFrom(int(at - active.begin()), 1, m_repeatMode == RepeatMode::All)) {
            anchorManual(*next, pending);
            startPlayback(*next, false, fromSearch);
            return;
        }
    }
    anchorManual(song, pending);
    startPlayback(song, false, fromSearch, 0, initialPositionMs);
}

int PlaybackController::manualQueueCount() const
{
    if (m_manual.isEmpty() || m_remote) return 0;
    const auto &upcoming = m_upNext->songs();
    return int(std::count_if(upcoming.cbegin(), upcoming.cend(),
                             [this](const Song &song) { return isManuallyQueued(song); }));
}

QList<Song> PlaybackController::pendingManual() const
{
    // m_upNext is the last published play order, also while reshuffling.
    QList<Song> pending;
    if (!m_manual.isEmpty() && !m_remote) {
        for (const Song &song : m_upNext->songs()) {
            if (isManuallyQueued(song) && song.isPlayable) pending.append(song);
        }
    }
    return pending;
}

void PlaybackController::anchorManual(const Song &anchor, const QList<Song> &pending, bool keepPlayed)
{
    if (m_manual.isEmpty() && pending.isEmpty()) return;
    // Never shuffle requests into the album or revive requests already heard.
    // The same pending occurrences go into both orders, even when jumping to
    // another playlist row or switching shuffle off during a manual track.
    QSet<quint64> moving;
    for (const auto &song : pending) moving.insert(song.instanceId);
    QSet<quint64> detach = keepPlayed ? moving : m_manual;
    detach.remove(anchor.instanceId);
    const auto detached = [&](const Song &song) { return detach.contains(song.instanceId); };
    const auto rebase = [&](QList<Song> &order) {
        order.removeIf(detached);
        const auto at = order.indexOf(anchor);
        if (at < 0 || pending.isEmpty()) return;
        auto tail = order.mid(at + 1);
        order.resize(at + 1);
        order.append(pending);
        order.append(tail);
    };
    rebase(m_queue);
    if (m_shuffle) rebase(m_shuffledQueue);
    m_history.removeIf(detached);
    m_manual.subtract(detach);
    m_manual.unite(moving);
}

void PlaybackController::playNext(const Song &song)
{
    enqueue(song, QueuePosition::Next);
}

void PlaybackController::addToQueue(const Song &song)
{
    enqueue(song, QueuePosition::Manual);
}

void PlaybackController::playLast(const Song &song)
{
    enqueue(song, QueuePosition::Last);
}

void PlaybackController::enqueue(Song song, QueuePosition position)
{
    if (!song.isPlayable) {
        m_errors->show(tr("This song cannot be played."));
        return;
    }
    if (!m_currentSong || currentQueueIndex() < 0) {
        beginPlayback(song, {song}, false);
        return;
    }
    if (m_remote) return;

    // Repeated taps update a pending request. Never erase the playing row,
    // earlier occurrences or matching songs from the underlying playlist.
    QSet<quint64> replaced;
    const bool last = position == QueuePosition::Last;
    for (const Song &item : m_upNext->songs()) {
        if (item.uri != song.uri) continue;
        if (isManuallyQueued(item) || m_suggestions.contains(item.instanceId)
            || (last && item.isSameInstance(song))) replaced.insert(item.instanceId);
    }
    removeOccurrences(replaced);
    // The very same library object can become part of another playlist later.
    if (!last || m_queue.contains(song)) song = song.freshInstance();
    song.playlistItemId.clear();
    song.historyToken.clear();
    if (!last) m_manual.insert(song.instanceId);
    const auto insert = [&](QList<Song> &order) {
        const qsizetype current = order.indexOf(*m_currentSong);
        if (current < 0) return;
        auto pos = current + 1;
        if (last) {
            // Keep the fork's explicit Play Last: after the playlist, before autoplay.
            while (pos < order.size() && !m_suggestions.contains(order.at(pos).instanceId)) ++pos;
        } else if (position == QueuePosition::Manual) {
            while (pos < order.size() && isManuallyQueued(order.at(pos))) ++pos;
        }
        order.insert(pos, song);
    };
    insert(m_queue);
    if (m_shuffle) insert(m_shuffledQueue);
    finishQueueEdit();
}

void PlaybackController::clearManualQueue()
{
    if (m_remote || m_manual.isEmpty()) return;
    QSet<quint64> remove;
    for (const Song &song : m_upNext->songs()) {
        if (isManuallyQueued(song)) remove.insert(song.instanceId);
    }
    if (remove.isEmpty()) return;
    removeOccurrences(remove);
    finishQueueEdit();
}

qsizetype PlaybackController::upcomingQueueIndex(const Song &song) const
{
    const int current = currentQueueIndex();
    if (current < 0 || m_remote) return -1;
    const auto &queue = activeQueue();
    const auto at = std::find_if(queue.cbegin() + current + 1, queue.cend(), [&song](const Song &item) {
        return item.isSameInstance(song);
    });
    return at == queue.cend() ? -1 : at - queue.cbegin();
}

bool PlaybackController::canMoveQueuedSong(const Song &song, int direction) const
{
    if (direction != -1 && direction != 1) return false;
    const qsizetype at = upcomingQueueIndex(song);
    if (at < 0) return false;
    const qsizetype destination = at + direction;
    return destination > currentQueueIndex() && destination < activeQueue().size();
}

void PlaybackController::moveQueuedSong(const Song &song, int direction)
{
    if (!canMoveQueuedSong(song, direction)) return;
    const qsizetype at = upcomingQueueIndex(song);
    // Edits to the visible shuffled order keep the original order intact.
    auto &queue = m_shuffle && !m_shuffledQueue.isEmpty() ? m_shuffledQueue : m_queue;
    m_suggestions.remove(song.instanceId);
    queue.move(at, at + direction);
    finishQueueEdit();
}

bool PlaybackController::canMoveQueuedSongTo(const Song &song, int upcomingIndex) const
{
    const int current = currentQueueIndex();
    if (current < 0 || m_remote || upcomingIndex < 0) return false;
    const qsizetype at = upcomingQueueIndex(song);
    if (at < 0) return false;
    const qsizetype clamped = std::clamp<qsizetype>(current + 1 + qsizetype(upcomingIndex),
                                                    current + 1, activeQueue().size() - 1);
    return clamped != at;
}

void PlaybackController::moveQueuedSongTo(const Song &song, int upcomingIndex)
{
    if (!canMoveQueuedSongTo(song, upcomingIndex)) return;
    const int current = currentQueueIndex();
    const qsizetype at = upcomingQueueIndex(song);
    auto &queue = m_shuffle && !m_shuffledQueue.isEmpty() ? m_shuffledQueue : m_queue;
    const qsizetype target = std::clamp<qsizetype>(current + 1 + qsizetype(upcomingIndex),
                                                   current + 1, queue.size() - 1);
    if (target == at) return;
    m_suggestions.remove(song.instanceId);
    queue.move(at, target);
    finishQueueEdit();
}

void PlaybackController::removeQueuedSong(const Song &song)
{
    if (upcomingQueueIndex(song) < 0) return;
    removeOccurrences({song.instanceId});
    finishQueueEdit();
}

void PlaybackController::removeOccurrences(const QSet<quint64> &ids)
{
    if (ids.isEmpty()) return;
    const auto remove = [&ids](const Song &item) { return ids.contains(item.instanceId); };
    m_suggestions.subtract(ids);
    m_manual.subtract(ids);
    m_queue.removeIf(remove);
    m_shuffledQueue.removeIf(remove);
    m_history.removeIf(remove);
}

void PlaybackController::discardUpcomingSuggestions()
{
    if (m_suggestions.isEmpty()) return;
    QSet<quint64> remove;
    for (const Song &item : upNextSongs()) {
        if (m_suggestions.contains(item.instanceId)) remove.insert(item.instanceId);
    }
    if (remove.isEmpty()) return;
    removeOccurrences(remove);
    queueDidChange();
    syncMediaSession();
}

void PlaybackController::appendQueueTracks(quint64 queueRevision, const QList<Song> &tracks)
{
    if (queueRevision != m_queueRevision || m_remote || currentQueueIndex() < 0) {
        return;
    }
    QSet<QString> queued;
    for (const Song &song : std::as_const(m_queue)) {
        queued.insert(song.uri);
    }
    QList<Song> additions;
    for (const Song &song : tracks) {
        if (song.isPlayable && !queued.contains(song.uri)) {
            queued.insert(song.uri);
            additions.append(song);
        }
    }
    if (additions.isEmpty()) {
        return;
    }
    if (!m_radioQueue) {
        // Keep a rolling window of past suggestions, never trimming the user's own queue.
        QSet<quint64> expired;
        const auto &order = activeQueue();
        for (int i = currentQueueIndex() - 32; i >= 0; --i) {
            if (m_suggestions.contains(order.at(i).instanceId)) expired.insert(order.at(i).instanceId);
        }
        removeOccurrences(expired);
        for (const Song &item : additions) m_suggestions.insert(item.instanceId);
    }
    m_queue.append(additions);
    // Autoplay has already spread the artists out, even in shuffled playback.
    if (m_shuffle) m_shuffledQueue.append(m_radioQueue ? shuffledSongs(additions) : additions);
    if (m_resumeQueueAtTail && m_repeatMode == RepeatMode::Off) {
        if (const auto next = nextQueueSong(false)) {
            startPlayback(*next);
            return;
        }
    }
    queueDidChange();
    syncMediaSession();
}

void PlaybackController::playFromQueue(Song song)
{
    const auto matches = [&](const Song &item) { return item.isSameInstance(song); };
    const QList<Song> &queue = activeQueue();
    const bool known = std::any_of(queue.begin(), queue.end(), matches)
        || std::any_of(m_history.begin(), m_history.end(), matches);
    if (!known) {
        return;
    }
    if (song.isYoutubeMusic() && !song.isPlayable) {
        m_errors->show(tr("This song cannot be played."));
        return;
    }
    // jumping back to a played song takes it out of the history it came from,
    // so stepping back afterwards does not land on it twice.
    const auto inHistory = std::find_if(m_history.begin(), m_history.end(), matches);
    if (inHistory != m_history.end()) {
        m_history.erase(inHistory, m_history.end());
    }
    if (!m_manual.isEmpty() && !isManuallyQueued(song)) {
        anchorManual(song, pendingManual(), queue.indexOf(song) > currentQueueIndex());
    }
    startPlayback(song);
}

void PlaybackController::startPlayback(Song song, bool recordHistory, bool fromSearch,
                                       quint32 crossfadeDurationMs, quint32 initialPositionMs, StartMode mode)
{
    m_resumeQueueAtTail = false;
    const bool anotherSong = !m_currentSong || !m_currentSong->isSameInstance(song);
    if (anotherSong && !m_manual.isEmpty() && m_repeatMode == RepeatMode::All
        && !m_steppingBack && !isManuallyQueued(song) && activeQueue().indexOf(song) < currentQueueIndex()
        && pendingManual().isEmpty()) {
        // The playlist looped. Do not replay one-shot requests on the next lap.
        anchorManual(song, {});
    }
    if (anotherSong && m_currentSong && !m_playbackNeedsLoad) {
        rememberLongSongPosition(*m_currentSong, m_livePositionMs, m_durationMs);
    }
    bool resumedLongSong = false;
    if (anotherSong && initialPositionMs == 0 && crossfadeDurationMs == 0) {
        initialPositionMs = longSongResumePosition(song);
        resumedLongSong = initialPositionMs > 0;
    }
    // An explicit start takes ownership even when it retries the same song.
    // Otherwise the old backoff can start a second load over this one.
    if (m_networkRetryTimer.isActive()) {
        m_networkRetryTimer.stop();
        emit streamFormatChanged();
    }
    if (anotherSong) {
        m_networkRetries = 0;
        setStreamFormat({});
    }
    // playing a song here takes over from whatever started one elsewhere
    m_remote = false;
    if (recordHistory && m_currentSong && anotherSong && activeQueue().contains(*m_currentSong)) {
        m_history.append(*m_currentSong);
    }

    const CancelToken token = m_playbackRequest.renew();
    const bool steppingBack = std::exchange(m_steppingBack, false);
    m_crossfadeStarted = crossfadeDurationMs > 0;
    const quint64 crossfadeSerial = ++m_crossfadeSerial;
    ++m_playInstanceSerial;
    m_youtubeHistoryRecorded = false;
    m_youtubeHistoryInFlight = false;
    m_youtubeHeardMs = 0;
    m_ytHeardElapsed.invalidate();
    m_ytHistoryTimer.stop();
    m_playbackNeedsLoad = true;
    const bool parked = mode == StartMode::Park;
    m_restoredPlayback = parked; // same seek-before-first-load semantics as a restored queue
    m_resumePositionMs = initialPositionMs;
    // the same occurrence loaded again (a retry, a reload after a lost device)
    // keeps the lyrics it already has
    const bool sameOccurrence = m_currentSong && m_currentSong->isSameInstance(song) && (m_lyrics || m_loadingLyrics);
    if (!sameOccurrence) {
        m_lyricsRequest.cancel();
        clearLyrics(true);
    }
    setCurrentSong(song, crossfadeDurationMs);
    setPlaying(false);
    setLoading(!parked);
    if (parked) setStatus(QStringLiteral("Paused"));
    setLivePosition(initialPositionMs);
    setDuration(parked || initialPositionMs > 0 ? quint32(std::max(0, song.durationMs)) : 0);
    if (!sameOccurrence) loadLyrics(song);
    queueDidChange();
    syncMediaSession();

    if (parked) {
        m_playbackRequest.finish(token);
        return;
    }
    detach(runStartPlayback(song, token, fromSearch, steppingBack, crossfadeDurationMs, initialPositionMs));
    if (resumedLongSong) {
        emit longSongResumed(int(initialPositionMs));
    }
    if (crossfadeDurationMs > 0) {
        QTimer::singleShot(int(crossfadeDurationMs + 100), this, [this, crossfadeSerial] {
            if (crossfadeSerial == m_crossfadeSerial) {
                m_crossfadeStarted = false;
                preloadNextTrack();
            }
        });
    }
}

QCoro::Task<> PlaybackController::runStartPlayback(Song song, CancelToken token, bool fromSearch, bool steppingBack,
                                                    quint32 crossfadeDurationMs, quint32 initialPositionMs)
{
    const QPointer<PlaybackController> owner(this);
    QString failure;
    bool unavailable = false;
    bool cancelled = false;
    try {
        setStatus(QStringLiteral("Loading"));
        m_errors->clear();
        if (song.uri == QLatin1StringView(kLoadingTestUri)) {
            // the debugging song: loading, and nothing else, until withdrawn.
            // what played before stops, as a real song taking over would
            m_core->pause();
            while (!isCancelled(token) && isCurrent(song)) {
                co_await QCoro::sleepFor(std::chrono::milliseconds(250));
                if (!owner) co_return;
            }
            throw Cancelled();
        }
        // the tap goes on before librespot starts filling its output queue, so
        // the first spectrum frame lines up with what reaches the speakers.
        m_core->setSpectrumEnabled(m_visualizersEnabled && m_presentationActive);

        if (m_audioOutputNeedsRestart || m_core->audioOutputStalled()) {
            // whatever took the audio device left our output inert. a new song
            // would load onto it and play silently.
            co_await m_core->restartAudioOutput();
            if (!owner) co_return;
            throwIfCancelled(token);
            m_audioOutputNeedsRestart = false;
        }

        if (song.isLocalFile()) {
            applyReplayGain(song);
            // the core gives up on a request that something newer replaced:
            // another song, or the session reconnecting. this song is still
            // the one wanted, unless the request was withdrawn
            bool retry = false;
            try {
                if (crossfadeDurationMs > 0) {
                    co_await m_core->crossfadeFile(song.localPath(), crossfadeDurationMs);
                } else {
                    co_await m_core->playFile(song.localPath());
                }
            } catch (const SpotifyError &error) {
                if (error.kind() != SpotifyError::Kind::Superseded) {
                    throw;
                }
                retry = true;
            }
            if (!owner) co_return;
            if (retry) {
                throwIfCancelled(token);
                co_await m_core->playFile(song.localPath());
                if (!owner) co_return;
            }
        } else if (song.isYoutubeMusic()) {
            m_youtubePreload.clear();
            if (crossfadeDurationMs > 0) {
                co_await m_core->crossfadeTrack(song.uri, crossfadeDurationMs);
            } else {
                co_await m_core->playTrack(song.uri);
            }
            if (!owner) co_return;
        } else {
            co_await m_session->ensureFreshPlaybackConnection();
            if (!owner) co_return;
            // another song may have been chosen while the connection was
            // checked. starting this one now would play it under that one,
            // or in its place
            throwIfCancelled(token);
            bool retry = false;
            bool fallbackFromCrossfade = false;
            try {
                if (crossfadeDurationMs > 0) {
                    try {
                        co_await m_core->crossfadeTrack(song.uri, crossfadeDurationMs);
                    } catch (const SpotifyError &error) {
                        if (!owner) co_return;
                        if (error.kind() == SpotifyError::Kind::Superseded) {
                            throw;
                        }
                        qCDebug(lcPlayer) << "Crossfade could not start; loading normally:" << error.message();
                        throwIfCancelled(token);
                        fallbackFromCrossfade = true;
                    }
                } else {
                    co_await m_core->playTrack(song.uri);
                }
            } catch (const SpotifyError &) {
                retry = true;
            }
            if (!owner) co_return;
            if (fallbackFromCrossfade && !retry) {
                try {
                    co_await m_core->playTrack(song.uri);
                } catch (const SpotifyError &) {
                    retry = true;
                }
                if (!owner) co_return;
            }
            if (retry) {
                throwIfCancelled(token);
                co_await m_session->ensureFreshPlaybackConnection(true);
                if (!owner) co_return;
                throwIfCancelled(token);
                co_await m_core->playTrack(song.uri);
                if (!owner) co_return;
            }
        }
        throwIfCancelled(token);
        if (!isCurrent(song)) throw Cancelled();
        if (initialPositionMs > 0) {
            co_await m_core->seekAsync(initialPositionMs);
            if (!owner) co_return;
            throwIfCancelled(token);
        }
    } catch (const Cancelled &) {
        // a logout replaced the core or the session under this request.
        cancelled = true;
    } catch (const SpotifyError &error) {
        failure = error.message();
        unavailable = error.kind() == SpotifyError::Kind::Unavailable;
    }

    // A core completion can arrive after this controller has shut down.
    if (!owner) co_return;
    const bool withdrawn = cancelled || isCancelled(token) || !isCurrent(song);
    if (withdrawn) {
        // the core started the song anyway, because nobody told it the request
        // had been withdrawn.
        silenceWithdrawnPlayback();
    } else if (unavailable && skipUnavailable(song, steppingBack, crossfadeDurationMs)) {
        // the next song is loading in its place
    } else if (!failure.isNull()) {
        // a load that timed out here is still running in the core, and would
        // start the song whenever it finally arrived.
        try {
            m_core->pause();
        } catch (const SpotifyError &) {
        }
        m_core->setSpectrumEnabled(false);
        setStatus(m_session->isConnected() ? QStringLiteral("Connected") : QStringLiteral("Disconnected"));
        setLoading(false);
        setPlaying(false);
        syncMediaSession();
        const bool transient = song.isYoutubeMusic()
            && (failure.contains(QLatin1StringView("Could not communicate with YouTube Music"))
                || failure.contains(QLatin1StringView("returned HTTP 5"))
                || failure.startsWith(kTemporaryAudioFetch));
        if (transient) {
            m_playbackNeedsLoad = true;
            m_resumePositionMs = initialPositionMs;
        }
        if (!transient || !scheduleNetworkRetry(tr("Could not reach YouTube Music. Retrying…"))) {
            reportError(QStringLiteral("Playing %1").arg(song.uri), failure);
        }
    } else {
        m_skippedInARow = 0;
        updateStreamFormat(song);
        setStatus(QStringLiteral("Playing"));
        m_playbackNeedsLoad = false;
        m_resumePositionMs = 0;
        if (song.isLocalFile() || song.isYoutubeMusic()) {
            const auto clock = m_core->playbackClock();
            if (clock.local) syncPositionAndDuration(clock);
        }
        setLoading(false);
        setPlaying(true);
        if (fromSearch) {
            emit playedFromSearch(song);
        }
        syncMediaSession();
    }
    m_playbackRequest.finish(token);
}

void PlaybackController::togglePlayback()
{
    if (!m_currentSong) {
        return;
    }
    if (m_playing) {
        pause();
    } else {
        resume();
    }
}

void PlaybackController::pause()
{
    const bool sampleAfterPause = m_playing && m_localClock && !m_playbackNeedsLoad;
    m_resumeQueueAtTail = false;
    if (m_networkRetryTimer.isActive()) {
        m_networkRetryTimer.stop();
        emit streamFormatChanged();
    }
    emit pauseRequested();
    // a play request may still be loading. withdrawing it stops its
    // completion from undoing this pause.
    cancelPlaybackRequest();
    setLoading(false);
    if (m_currentSong) {
        setStatus(QStringLiteral("Paused"));
    }
    setPlaying(false);
    if (m_youtubeMusic && !m_youtubePreload.isEmpty()) {
        m_youtubePreload.clear();
        m_core->preloadYoutubeTrack({});
    }
    syncMediaSession();
    try {
        m_core->pause();
        if (sampleAfterPause) {
            const auto clock = m_core->playbackClock();
            if (clock.local && clock.revision == m_clockRevision) syncPositionAndDuration(clock);
        }
    } catch (const SpotifyError &error) {
        qCInfo(lcPlayer).noquote() << "pausing playback:" << error.message();
    }
}

void PlaybackController::resume()
{
    if (!m_currentSong || m_playbackRequest.isRunning()) {
        return;
    }
    // pause may have withdrawn the load before this song reached the core, or
    // the song has finished and there is nothing left to resume.
    if (m_playbackNeedsLoad) {
        const quint32 position = m_durationMs > 0 && m_resumePositionMs >= m_durationMs ? 0 : m_resumePositionMs;
        startPlayback(*m_currentSong, false, false, 0, position);
        return;
    }
    detach(runResume(m_playbackRequest.renew()));
}

QCoro::Task<> PlaybackController::runResume(CancelToken token)
{
    if (m_audioOutputNeedsRestart || m_core->audioOutputStalled()) {
        const QPointer<PlaybackController> owner(this);
        m_audioOutputNeedsRestart = true;
        co_await restartAudioOutput(token);
        if (owner) m_playbackRequest.finish(token);
        co_return;
    }
    try {
        m_core->play();
        setStatus(QStringLiteral("Playing"));
        setPlaying(true);
        syncMediaSession();
    } catch (const SpotifyError &error) {
        if (!isCancelled(token)) {
            reportError(QStringLiteral("Resuming playback"), error.message());
        }
    }
    m_playbackRequest.finish(token);
}

void PlaybackController::cancelPlaybackRequest()
{
    m_playbackRequest.cancel();
    m_seekRequest.cancel();
}

void PlaybackController::silenceWithdrawnPlayback()
{
    if (m_playing || m_playbackRequest.isRunning()) {
        return;
    }
    try {
        m_core->pause();
    } catch (const SpotifyError &) {
    }
}

void PlaybackController::invalidateAudioOutput()
{
    const bool hadIntent = hasPlaybackIntent();
    m_resumeQueueAtTail = false;
    if (m_networkRetryTimer.isActive()) {
        m_networkRetryTimer.stop();
        emit streamFormatChanged();
    }
    cancelPlaybackRequest();
    m_audioOutputNeedsRestart = true;
    // whatever stopped the device may also have dropped the spotify session.
    m_session->markPlaybackConnectionSuspect();
    const bool wasLoading = m_loading;
    setLoading(false);
    if (!m_playing && !wasLoading && !hadIntent) {
        return;
    }
    if (!m_playing && m_currentSong && !m_playbackNeedsLoad) {
        m_playbackNeedsLoad = true;
        m_resumePositionMs = m_livePositionMs;
    }
    setPlaying(false);
    if (m_currentSong) {
        setStatus(QStringLiteral("Paused"));
    }
    // the core is still convinced it is playing, and its own clock would keep
    // running. stop it, so a later resume starts from a known state.
    try {
        m_core->pause();
    } catch (const SpotifyError &) {
    }
    syncMediaSession();
}

void PlaybackController::prepareForSleep()
{
    m_resumeQueueAtTail = false;
    // Withdraw pending starts too: a load completion or a reconnect timer
    // delivered after wake must not restart sound without a new Play.
    if (hasPlaybackIntent()) {
        pause();
    }
    m_session->markPlaybackConnectionSuspect();
}

void PlaybackController::setPlaybackTempo(double tempo)
{
    const double clamped = std::isfinite(tempo) ? std::clamp(tempo, 0.5, 2.0) : 1.0;
    if (qFuzzyCompare(m_playbackTempo, clamped)) {
        return;
    }
    m_playbackTempo = clamped;
    scheduleLyricBoundary(qint64(m_livePositionMs) - lyricsOffsetMs(), m_activeLyricIndex);
}

QCoro::Task<> PlaybackController::restartAudioOutput(CancelToken token)
{
    if (!m_currentSong) {
        m_audioOutputNeedsRestart = false;
        co_return;
    }
    const QPointer<PlaybackController> owner(this);
    const Song song = *m_currentSong;
    const quint32 position = m_livePositionMs;
    QString failure;
    try {
        setStatus(QStringLiteral("Loading"));
        co_await m_core->restartAudioOutput();
        if (!owner) co_return;
        throwIfCancelled(token);
        m_audioOutputNeedsRestart = false;
        // The old audio output was torn down. If reloading fails below, the next
        // Play must reload from `position` instead of calling core->play() on an
        // empty output.
        m_playbackNeedsLoad = true;
        m_resumePositionMs = position;

        if (song.isLocalFile()) {
            applyReplayGain(song);
            co_await m_core->playFile(song.localPath());
        } else if (song.isYoutubeMusic()) {
            co_await m_core->playTrack(song.uri);
        } else {
            // reconnect now instead of waiting for a dead session to time out
            co_await m_session->ensureFreshPlaybackConnection(true);
            if (!owner) co_return;
            throwIfCancelled(token);
            co_await m_core->playTrack(song.uri);
        }
        if (!owner) co_return;
        throwIfCancelled(token);
        if (!isCurrent(song)) {
            co_return;
        }
        if (position > 0) {
            co_await m_core->seekAsync(position);
            if (!owner) co_return;
            throwIfCancelled(token);
            if (!isCurrent(song)) {
                co_return;
            }
        }
        m_playbackNeedsLoad = false;
        m_resumePositionMs = 0;
        updateStreamFormat(song);
        if (song.isLocalFile() || song.isYoutubeMusic()) {
            const auto clock = m_core->playbackClock();
            if (clock.local) syncPositionAndDuration(clock);
        }
        setStatus(QStringLiteral("Playing"));
        setPlaying(true);
        m_errors->clear();
        syncMediaSession();
        co_return;
    } catch (const Cancelled &) {
        if (owner) silenceWithdrawnPlayback();
        co_return;
    } catch (const SpotifyError &error) {
        failure = error.message();
    }

    if (!owner) co_return;
    if (isCancelled(token)) {
        silenceWithdrawnPlayback();
        co_return;
    }
    if (!isCurrent(song)) {
        co_return;
    }
    try {
        m_core->pause();
    } catch (const SpotifyError &) {
    }
    setPlaying(false);
    setStatus(m_session->isConnected() ? QStringLiteral("Connected") : QStringLiteral("Disconnected"));
    reportError(QStringLiteral("Restarting the audio output"), failure);
    syncMediaSession();
}

// --- skipping, seeking, volume ------------------------------------------------------------

void PlaybackController::skipBackward()
{
    if (m_remote && m_core->skipRemote(false)) {
        return;
    }
    // a finished song has nothing left in the core to rewind.
    if (m_livePositionMs > kRestartThresholdMs && !m_playbackNeedsLoad) {
        seek(0);
        return;
    }
    stepBack();
}

void PlaybackController::skipToPreviousSong()
{
    if (m_remote && m_core->skipRemote(false)) {
        return;
    }
    stepBack();
}

bool PlaybackController::stepBack(StartMode mode)
{
    const std::optional<Song> previous = precedingSong();
    if (!previous) {
        return false;
    }
    if (m_shuffle) {
        // the history goes back to it, along with the unplayable songs after it
        const auto at = std::find_if(m_history.crbegin(), m_history.crend(),
                                     [&](const Song &song) { return song.isSameInstance(*previous); });
        m_history.erase(std::prev(at.base()), m_history.cend());
    }
    m_steppingBack = true;
    startPlayback(*previous, false, false, 0, 0, mode);
    return true;
}

bool PlaybackController::skipUnavailable(const Song &song, bool steppingBack, quint32 crossfadeDurationMs)
{
    // every occurrence of it, so the queue never stops on it again
    bool marked = false;
    for (QList<Song> *songs : {&m_queue, &m_shuffledQueue, &m_history}) {
        for (Song &item : *songs) {
            if (item.uri == song.uri && item.isPlayable) {
                item.isPlayable = false;
                marked = true;
            }
        }
    }
    if (marked) {
        queueDidChange();
    }
    if (++m_skippedInARow >= kMostSkippedInARow) {
        m_skippedInARow = 0;
        return false;
    }
    if (steppingBack && stepBack()) {
        return true;
    }
    const std::optional<Song> next = nextQueueSong(m_repeatMode == RepeatMode::All);
    if (!next) {
        m_skippedInARow = 0;
        // a radio that is still being filled goes on from here
        m_resumeQueueAtTail = true;
        return false;
    }
    // left out of the history, as it never played. what it was to fade into
    // is still playing, and fades into the next instead
    startPlayback(*next, false, false, crossfadeDurationMs);
    return true;
}

void PlaybackController::skipForward()
{
    if (m_remote && m_core->skipRemote(true)) {
        return;
    }
    selectNext(StartMode::Play);
}

void PlaybackController::selectNext(StartMode mode)
{
    if (const auto next = nextQueueSong(m_repeatMode == RepeatMode::All)) {
        startPlayback(*next, true, false, 0, 0, mode);
    }
}

void PlaybackController::skipFromMediaSession(bool forward)
{
    if (!m_currentSong) return;
    if (m_remote && m_core->skipRemote(forward)) return;
    const auto mode = hasPlaybackIntent() ? StartMode::Play : StartMode::Park;
    if (forward) {
        selectNext(mode);
    } else {
        stepBack(mode);
    }
}

void PlaybackController::seek(int requestedMs)
{
    // until this song has loaded, or once it has finished, the core holds
    // something else: the previous song, or nothing it can resume.
    if (m_playbackNeedsLoad && !m_restoredPlayback) {
        return;
    }
    quint32 positionMs = quint32(std::max(requestedMs, 0));
    if (m_durationMs > 0) {
        positionMs = std::min(positionMs, m_durationMs);
    }
    if (m_restoredPlayback) {
        m_resumePositionMs = positionMs;
        setLivePosition(positionMs);
        emit seeked();
        schedulePlaybackSave();
        syncMediaSession();
        return;
    }
    detach(runSeek(positionMs, m_seekRequest.renew()));
}

QCoro::Task<> PlaybackController::runSeek(quint32 positionMs, CancelToken token)
{
    const QPointer<PlaybackController> owner(this);
    try {
        co_await m_core->seekAsync(positionMs);
        if (!owner || isCancelled(token)) {
            co_return;
        }
        const auto clock = m_core->playbackClock();
        m_seekRequest.finish(token);
        if (clock.local) {
            syncPositionAndDuration(clock);
            scheduleLyricBoundary(qint64(m_livePositionMs) - lyricsOffsetMs(), m_activeLyricIndex);
        } else {
            // Clear any end event from before a streaming seek. The local
            // renderer scopes EOF to its current source and clock revision.
            m_core->takeEndOfTrack();
            setLivePosition(positionMs);
            if (m_playing) {
                m_core->play();
            } else if (!m_playbackRequest.isRunning()) {
                m_core->pause();
            }
        }
        emit seeked();
        if (!owner) co_return;
        syncMediaSession();
        schedulePlaybackSave();
    } catch (const Cancelled &) {
        if (!owner || isCancelled(token)) {
            co_return;
        }
    } catch (const SpotifyError &error) {
        if (!owner || isCancelled(token)) {
            co_return;
        }
        if (error.kind() != SpotifyError::Kind::Superseded) {
            reportError(QStringLiteral("Seeking playback"), error.message());
        }
    }
    if (!owner) co_return;
    m_seekRequest.finish(token);
}

void PlaybackController::seekBy(int offsetMs)
{
    if (!m_currentSong || m_durationMs == 0) {
        return;
    }
    const qint64 destination = std::clamp<qint64>(qint64(m_livePositionMs) + offsetMs, 0, m_durationMs);
    seek(int(destination));
}

void PlaybackController::setVolume(double requested)
{
    if (!std::isfinite(requested)) {
        return;
    }
    const double volume = std::clamp(requested, 0.0, 1.0);
    if (volume == m_volume) {
        return;
    }
    try {
        m_core->setVolume(float(volume));
    } catch (const SpotifyError &error) {
        reportError(QStringLiteral("Changing volume"), error.message());
        return;
    }
    m_volume = volume;
    m_settings->setValue(kVolumeKey, volume);
    if (volume > 0.01) {
        m_volumeBeforeMute = volume;
        m_settings->setValue(kVolumeBeforeMuteKey, volume);
    }
    emit volumeChanged();
}

void PlaybackController::adjustVolume(double delta)
{
    setVolume(m_volume + delta);
}

void PlaybackController::toggleMute()
{
    setVolume(m_volume > 0.01 ? 0.0 : m_volumeBeforeMute);
}

void PlaybackController::toggleShuffle()
{
    m_shuffle = !m_shuffle;
    m_history.clear();
    if (m_shuffle) {
        rebuildShuffledQueue(m_currentSong);
    } else {
        if (m_currentSong && !m_manual.isEmpty()) anchorManual(*m_currentSong, pendingManual());
        m_shuffledQueue.clear();
    }
    emit shuffleChanged();
    finishQueueEdit();
}

void PlaybackController::reshuffle() {
    if (m_queue.isEmpty()) {
        return;
    }
    if (!m_shuffle) {
        m_shuffle = true;
        emit shuffleChanged();
    }
    m_history.clear();
    rebuildShuffledQueue(m_currentSong);
    finishQueueEdit();
}

void PlaybackController::cycleRepeatMode()
{
    m_resumeQueueAtTail = false;
    switch (m_repeatMode) {
    case RepeatMode::Off: m_repeatMode = RepeatMode::All; break;
    case RepeatMode::All: m_repeatMode = RepeatMode::One; break;
    case RepeatMode::One: m_repeatMode = RepeatMode::Off; break;
    }
    emit repeatModeChanged();
    emit queueChanged();
    preloadNextTrack();
    syncMediaSession();
}

// --- the playing song ---------------------------------------------------------------------

void PlaybackController::updatePlaybackWorkers()
{
    if (m_playing && m_currentSong) {
        if (!m_pollTimer.isActive()) {
            m_pollTimer.start();
        }
    } else {
        m_pollTimer.stop();
    }

    const bool analyse = m_visualizersEnabled && m_playing && m_presentationActive;
    m_core->setSpectrumEnabled(analyse);
    const bool pulseVisible = isLoadingPulseVisible();
    if (m_analysisActive != analyse || m_loadingPulseWasVisible != pulseVisible) {
        m_analysisActive = analyse;
        m_loadingPulseWasVisible = pulseVisible;
        emit analysisActiveChanged();
    }
}

void PlaybackController::setVisualizerPresentationActive(bool active)
{
    if (m_presentationActive == active) {
        return;
    }
    m_presentationActive = active;
    updatePlaybackWorkers();
}

void PlaybackController::pollPlayback()
{
    if (!m_currentSong) {
        m_pollTimer.stop();
        return;
    }
    const auto clock = m_core->playbackClock();
    syncPositionAndDuration(clock);
    if (m_playing && clock.inputError) {
        const quint32 position = m_livePositionMs;
        pause();
        m_playbackNeedsLoad = true;
        m_resumePositionMs = position;
        // refused, the stream's address may only have expired, so it is asked
        // for once more and then left alone
        const bool again = !clock.refused || m_networkRetries == 0;
        if (!again) {
            m_networkRetries = 0;
        }
        if (!again || !scheduleNetworkRetry(tr("The connection to YouTube Music dropped. Reconnecting…"))) {
            reportError(tr("Playing music"), clock.refused ? kStreamRefused : tr("The audio input stopped responding."));
        }
        return;
    }
    if (m_networkRetries > 0 && m_playing && m_livePositionMs > m_networkRetryPositionMs + 15'000) {
        // played on well past the point it dropped: the next drop starts over
        m_networkRetries = 0;
    }
    if (isLoopActive() && m_playing && !m_seekRequest.isRunning() && m_livePositionMs >= quint32(m_loopEndMs)) {
        seek(m_loopStartMs);
        return;
    }
    if (m_playing && !m_crossfadeStarted && !m_sleepAtSongEnd && !isLoopActive() && crossfadeEnabled() && m_currentSong
        && m_durationMs > 0 && !m_seekRequest.isRunning()) {
        std::optional<Song> next;
        bool recordHistory = true;
        if (m_repeatMode == RepeatMode::One) {
            next = m_currentSong;
            recordHistory = false;
        } else {
            next = upcomingSong();
        }
        if (next && crossfades(*m_currentSong, *next)) {
            quint32 duration = quint32(crossfadeSeconds() * 1000);
            duration = std::min(duration, m_durationMs / 2);
            if (next->durationMs > 0) {
                duration = std::min(duration, quint32(next->durationMs) / 2);
            }
            // a YouTube Music song takes a moment to open; the core fades out
            // over what is left once it starts
            const quint32 lead = next->isYoutubeMusic() ? kCrossfadeStreamLeadMs : 0;
            qint64 end = m_durationMs;
            if (m_settings->automix() && qint64(m_livePositionMs) >= end / 2) {
                // a song that ends in silence, or all but, is over before it
                if (m_lastSoundSerial != m_playInstanceSerial) {
                    m_lastSoundMs = m_core->lastSoundMs();
                    if (m_lastSoundMs > 0) m_lastSoundSerial = m_playInstanceSerial;
                }
                if (m_lastSoundSerial == m_playInstanceSerial && m_lastSoundMs > end / 2) {
                    end = std::min(end, m_lastSoundMs);
                }
            }
            if (duration >= 500 && qint64(m_livePositionMs) >= end - duration - lead) {
                startPlayback(*next, recordHistory, false, duration);
                return;
            }
        }
    }
    if (!m_seekRequest.isRunning() && m_core->takeEndOfTrack() && (m_localClock || isPlaybackAtEnd())) {
        handleEndOfTrack();
    }
    stopIfAudioOutputStalled();
}

bool PlaybackController::crossfades(const Song &from, const Song &to) const
{
    // files and YouTube Music share one output, Spotify plays on its own pair
    // of players: a song crossfades into another on the same side
    const auto native = [](const Song &song) { return song.isLocalFile() || song.isYoutubeMusic(); };
    if (native(from) != native(to)) return false;
    // an album played through runs each song into the next, as Strawberry's
    // "no crossfade within an album" has it
    return m_settings->crossfadeWithinAlbums() || from.isSameInstance(to) || !sameAlbum(from, to);
}

void PlaybackController::syncPositionAndDuration(const PlaybackClock &clock)
{
    const quint32 position = clock.positionMs;
    const bool changedClock = m_localClock != clock.local || m_clockRevision != clock.revision;
    if (m_localClock != clock.local) {
        m_pollTimer.setInterval(clock.local ? 33 : 250);
    }
    m_clockRevision = clock.revision;
    m_localClock = clock.local;
    if (position != m_livePositionMs) {
        setLivePosition(position);
    }
    setDuration(clock.durationMs);
    if (changedClock || std::abs(qint64(position) - qint64(m_lastSyncedMediaPosition)) >= 1000) {
        m_lastSyncedMediaPosition = position;
        syncMediaSession();
    }
}

void PlaybackController::stopIfAudioOutputStalled()
{
    // the device stopped taking what the core hands it: headphones pulled out,
    // a bluetooth device that left. rebuilding the output unasked would start
    // the song on whatever is now the default, usually the speaker the person
    // just walked away from.
    if (m_playing && m_core->audioOutputStalled()) {
        invalidateAudioOutput();
    }
}

bool PlaybackController::isPlaybackAtEnd() const
{
    // the core only clears its end-of-track flag on the offline seek path, so
    // a stale one can survive a seek. a genuine end reports a position at the
    // duration on both paths.
    return m_durationMs == 0 || qint64(m_livePositionMs) + 2000 >= qint64(m_durationMs);
}

void PlaybackController::setStreamFormat(const QString &format)
{
    if (m_streamFormat == format) return;
    m_streamFormat = format;
    emit streamFormatChanged();
}

void PlaybackController::updateStreamFormat(const Song &song)
{
    if (!song.isYoutubeMusic()) {
        setStreamFormat({});
        return;
    }
    const QJsonObject format = m_core->youtubeStreamFormat();
    const QUrl hiRes(format.value(QStringLiteral("artworkUrl")).toString());
    if (hiRes.isValid() && hiRes != m_currentArtworkUrl && m_currentSong && m_currentSong->isSameInstance(song)) {
        m_currentArtworkUrl = hiRes;
        m_currentSong->artworkUrl = hiRes;
        emit currentArtworkChanged();
        syncMediaSession();
    }
    const QString codec = format.value(QStringLiteral("codec")).toString();
    if (codec.isEmpty()) {
        setStreamFormat({});
        return;
    }
    QStringList parts {codec};
    const qint64 bitrate = format.value(QStringLiteral("bitrate")).toInteger();
    if (bitrate > 0) parts.append(tr("%1 kbps").arg((bitrate + 500) / 1000));
    const qint64 rate = format.value(QStringLiteral("sampleRate")).toInteger();
    if (rate > 0) parts.append(tr("%1 kHz").arg(QLocale().toString(double(rate) / 1000.0, 'g', 3)));
    const qint64 itag = format.value(QStringLiteral("itag")).toInteger();
    if (itag > 0) parts.append(QStringLiteral("itag %1").arg(itag));
    // the service's measurement that volume normalisation follows
    const QJsonValue loudness = format.value(QStringLiteral("loudnessDb"));
    if (loudness.isDouble() && std::isfinite(loudness.toDouble())) {
        const double db = std::round(loudness.toDouble() * 10.0) / 10.0;
        const QString value = QLocale().toString(db, 'f', 1);
        parts.append(tr("loudness %1 dB").arg(db > 0 ? u'+' + value : value));
    }
    setStreamFormat(parts.join(QStringLiteral(" · ")));
}

bool PlaybackController::scheduleNetworkRetry(const QString &reason)
{
    if (!m_currentSong || !m_currentSong->isYoutubeMusic() || m_networkRetries >= 4) {
        m_networkRetries = 0;
        return false;
    }
    if (m_networkRetries == 0) m_errors->show(reason);
    m_networkRetryPositionMs = m_resumePositionMs;
    m_networkRetryTimer.start(2000 << m_networkRetries);
    ++m_networkRetries;
    setStatus(QStringLiteral("Reconnecting"));
    emit streamFormatChanged();
    return true;
}

void PlaybackController::handleEndOfTrack()
{
    if (!m_currentSong) {
        return;
    }
    // heard through: played again, it starts from the beginning
    forgetLongSongPosition(*m_currentSong);
    if (isLoopActive() && !m_sleepAtSongEnd) {
        // the section ends past where the poll could catch it: the song ran
        // out first, and loads again from the section's start
        startPlayback(*m_currentSong, false, false, 0, quint32(m_loopStartMs));
        return;
    }
    const bool stoppingForSleep = m_sleepAtSongEnd;
    if (m_sleepAtSongEnd && m_sleepSongsLeft > 1) {
        // one of the songs the timer waits for has ended; the queue goes on
        --m_sleepSongsLeft;
        const auto next = m_repeatMode == RepeatMode::One ? std::optional<Song>(*m_currentSong)
                                                          : nextQueueSong(m_repeatMode == RepeatMode::All);
        if (next) {
            startPlayback(*next, m_repeatMode != RepeatMode::One);
            updateSleepAhead();
            emit sleepTimerChanged();
            return;
        }
        // the queue ran out before the count did
        endSleepTimer(false);
    } else if (m_sleepAtSongEnd) {
        // the sleep timer was waiting for this: the next song is cued parked
        // (never loaded or started) so play carries on from it. repeating one song stops.
        const auto next = m_repeatMode == RepeatMode::One ? std::nullopt
                                                          : nextQueueSong(m_repeatMode == RepeatMode::All);
        endSleepTimer(false);
        if (next) {
            try {
                m_core->pause();
            } catch (const SpotifyError &) {
            }
            emit pauseRequested();
            startPlayback(*next, true, false, 0, 0, StartMode::Park);
            return;
        }
    } else if (m_repeatMode == RepeatMode::One) {
        startPlayback(*m_currentSong, false);
        return;
    } else if (const auto next = nextQueueSong(m_repeatMode == RepeatMode::All)) {
        startPlayback(*next);
        return;
    }
    // the queue is over, and the core is told so too: the offline output never
    // paused itself, and would play whatever it was handed next. neither
    // output can resume from the end, so play starts the song over.
    try {
        m_core->pause();
    } catch (const SpotifyError &) {
    }
    // An outstanding page must not undo a sleep timer at the end of the queue.
    if (stoppingForSleep) emit pauseRequested();
    m_resumeQueueAtTail = m_playing && !stoppingForSleep;
    m_playbackNeedsLoad = true;
    setPlaying(false);
    setStatus(QStringLiteral("Finished"));
    syncMediaSession();
}

// --- lyrics -------------------------------------------------------------------------

bool PlaybackController::transientLyricsError(const SpotifyError &error)
{
    // RustCore reports service errors as Core. Retry only positively identified
    // transport errors, never authentication, refusal, unavailability or 429.
    return error.kind() == SpotifyError::Kind::Core
        && (error.message().contains(QLatin1StringView("Could not communicate with YouTube Music"))
            || error.message().contains(QLatin1StringView("returned HTTP 5")));
}

void PlaybackController::clearLyrics(bool loading)
{
    m_lyricsRetrying = false;
    m_lyricsRequestFailed = false;
    if (!m_lyrics && m_lyricsMessage.isEmpty() && m_loadingLyrics == loading) return;
    m_lyrics.reset();
    if (std::exchange(m_lyricsBehindPreview, std::nullopt)) restoreLyricsDelay();
    m_lyricsFromExternal = false;
    m_lyricsAwaitingDuration = false;
    m_lyricsMessage.clear();
    m_loadingLyrics = loading;
    m_lyricsModel->setLines({});
    updateActiveLyricLine();
    emit lyricsChanged();
}

void PlaybackController::loadLyrics(const Song &song)
{
    cancelLyricsPrefetch();
    const CancelToken token = m_lyricsRequest.renew();
    // Give the foreground lookup a head start. Once playback is stable a
    // stalled provider must not prevent the rest of the window from starting.
    m_lyricsPriority.start(1500);
    clearLyrics(true);
    detach(runLoadLyrics(song, token));
}

bool PlaybackController::canRequestLyricsFor(const Song &song) const
{
    // --local-only disables both services. Spotify mode is online too, but
    // must not cause a YouTube track to be looked up or heard.
    if (song.isYoutubeMusic()) return m_youtubeMusic;
    return m_session->isEnabled() || (m_youtubeMusic && song.isLocalFile());
}

QStringList PlaybackController::lyricProvidersFor(const Song &song) const
{
    // an episode has its video's captions, and no song's lyrics
    if (song.isPodcastEpisode() || !canRequestLyricsFor(song) || !m_settings->externalLyricsEnabled()
        || (song.isLocalFile() && !m_settings->externalLyricsForFiles())) return {};
    return m_settings->activeExternalLyricsProviders();
}

QCoro::Task<PlaybackController::YoutubeLyrics> PlaybackController::fetchYoutubeLyrics(
    Song song, int durationMs, QStringList providers, CancelToken token, bool useCurrentDuration,
    std::function<void(const YoutubeLyrics &)> early)
{
    const QPointer<PlaybackController> owner(this);
    YoutubeLyrics found;
    if (!canRequestLyricsFor(song)) co_return found;
    const QString id = song.isYoutubeMusic() ? song.spotifyId() : QString();
    if (!id.isEmpty()) {
        try {
            const QJsonObject query{{QStringLiteral("operation"), song.isPodcastEpisode() ? QStringLiteral("captions")
                                                                                          : QStringLiteral("lyrics")},
                                    {QStringLiteral("id"), id}};
            const QString response = co_await m_core->youtubeRequest(
                QString::fromUtf8(QJsonDocument(query).toJson(QJsonDocument::Compact)), token);
            if (!owner) co_return {};
            throwIfCancelled(token);
            found.reply = response.toUtf8();
            found.lyrics = Lyrics::fromYoutubeMusic(found.reply);
        } catch (const SpotifyError &error) {
            found.retryable = (found.settled || found.retryable) && transientLyricsError(error);
            found.settled = false;
        }
    }
    if (!owner) co_return {};
    throwIfCancelled(token);
    found.durationMs = durationMs > 0 || !useCurrentDuration ? durationMs : int(m_durationMs);
    const bool timed = found.lyrics && found.lyrics->synchronized;
    if (!providers.isEmpty() && (!timed || m_settings->wordLyrics())
        && !song.name.trimmed().isEmpty() && !song.artists.trimmed().isEmpty()
        && (found.durationMs > 0 || (!id.isEmpty() && !timed))) {
        QJsonObject fallback{{QStringLiteral("operation"), QStringLiteral("fallback_lyrics")},
                             {QStringLiteral("title"), song.name},
                             {QStringLiteral("artist"), song.artists},
                             {QStringLiteral("album"), song.albumName},
                             {QStringLiteral("durationMs"), found.durationMs},
                             {QStringLiteral("providers"), QJsonArray::fromStringList(providers)}};
        if (!id.isEmpty()) fallback.insert(QStringLiteral("videoId"), id);
        if (found.lyrics) {
            // what others have is held up to these
            fallback.insert(QStringLiteral("known"), QJsonDocument::fromJson(found.reply).object());
            if (timed && early) {
                early(found);
                if (!owner) co_return {};
                // A display callback can revoke the provider preference.
                throwIfCancelled(token);
            }
        }
        try {
            const QString alternate = co_await m_core->youtubeRequest(
                QString::fromUtf8(QJsonDocument(fallback).toJson(QJsonDocument::Compact)), token);
            if (!owner) co_return {};
            throwIfCancelled(token);
            QByteArray reply = alternate.toUtf8();
            if (auto parsed = Lyrics::fromLrclib(reply, found.durationMs);
                parsed && (!found.lyrics || parsed->synchronized)) {
                found.lyrics = std::move(parsed);
                found.reply = std::move(reply);
                found.fromExternal = true;
            }
        } catch (const SpotifyError &error) {
            found.retryable = (found.settled || found.retryable) && transientLyricsError(error);
            found.settled = false;
        }
    }
    if (!owner) co_return {};
    throwIfCancelled(token);
    co_return found;
}

QString PlaybackController::lyricsKey(const Song &song, const QStringList &providers, int durationMs) const
{
    if (song.isPodcastEpisode()) return song.uri + QLatin1StringView("|captions");
    return song.uri + QLatin1Char('|')
        + (m_settings->externalLyricsEnabled() ? QLatin1Char('1') : QLatin1Char('0'))
        + (m_settings->wordLyrics() ? QLatin1Char('w') : QLatin1Char('-'))
        + QLatin1Char('|') + providers.join(QLatin1Char(','))
        + QLatin1Char('|') + QString::number(durationMs);
}

QCoro::Task<PlaybackController::YoutubeLyrics> PlaybackController::offlineLyrics(Song song, QStringList providers)
{
    YoutubeLyrics found;
    if (!m_youtubeMusic || !song.isYoutubeMusic()) co_return found;
    const QPointer<PlaybackController> owner(this);
    QJsonObject kept;
    try {
        kept = QJsonDocument::fromJson(co_await m_core->offlineRequest(
            QJsonDocument(QJsonObject {{QStringLiteral("operation"), QStringLiteral("lyrics")},
                                       {QStringLiteral("id"), song.spotifyId()}}).toJson(QJsonDocument::Compact))).object();
    } catch (const Cancelled &) {
    } catch (const SpotifyError &) {
    }
    if (!owner) co_return found;
    found.reply = kept.value(QLatin1StringView("reply")).toString().toUtf8();
    if (found.reply.isEmpty()) co_return found;
    found.fromExternal = kept.value(QLatin1StringView("external")).toBool();
    // those of other sources only show while these are wanted
    if (found.fromExternal && providers.isEmpty()) co_return YoutubeLyrics {};
    found.durationMs = song.durationMs > 0 ? song.durationMs : kept.value(QLatin1StringView("durationMs")).toInt();
    found.lyrics = found.fromExternal ? Lyrics::fromLrclib(found.reply, found.durationMs)
                                      : Lyrics::fromYoutubeMusic(found.reply);
    co_return found;
}

QCoro::Task<> PlaybackController::keepLyricsOffline(Song song, YoutubeLyrics found)
{
    if (!m_youtubeMusic || !song.isYoutubeMusic() || !found.lyrics || found.lyrics->lines.isEmpty()) co_return;
    const QJsonObject request {
        {QStringLiteral("operation"), QStringLiteral("keepLyrics")},
        {QStringLiteral("id"), song.spotifyId()},
        {QStringLiteral("lyrics"), QJsonObject {{QStringLiteral("reply"), QString::fromUtf8(found.reply)},
                                                {QStringLiteral("external"), found.fromExternal},
                                                {QStringLiteral("durationMs"), found.durationMs}}},
    };
    try {
        // does nothing for a song that is not kept
        co_await m_core->offlineRequest(QJsonDocument(request).toJson(QJsonDocument::Compact));
    } catch (const Cancelled &) {
    } catch (const SpotifyError &) {
    }
}

void PlaybackController::rememberYoutubeLyrics(const QString &key, const Song &song, const YoutubeLyrics &found)
{
    // A partial reply may be useful for display, but isn't a settled source.
    // Don't let it prevent the next lookup from seeking a better one.
    if (!found.settled) return;
    if (!found.lyrics || found.lyrics->lines.isEmpty()) {
        // a song without any isn't asked about each time it is played
        m_lyricsStore.store(key, song, {"{}", true, found.durationMs});
        return;
    }
    const qsizetype bytes = lyricsStorageBytes(*found.lyrics) + key.capacity() * sizeof(QChar);
    const qsizetype cost = std::max(kLyricsCacheMinimumEntryBytes, bytes);
    if (cost <= m_lyricsCache.maxCost()) {
        auto *kept = new YoutubeLyrics(found);
        kept->reply.clear();
        m_lyricsCache.insert(key, kept, cost);
    }
    m_lyricsStore.store(key, song, {found.reply, found.fromExternal, found.durationMs});
}

std::optional<PlaybackController::YoutubeLyrics> PlaybackController::rememberedLyrics(const QString &key,
                                                                                    int durationMs)
{
    if (const auto *cached = m_lyricsCache.object(key)) return *cached;
    const auto stored = m_lyricsStore.load(key, key.section(QLatin1Char('|'), 0, 0));
    if (!stored) return std::nullopt;
    YoutubeLyrics found {stored->fromExternal ? Lyrics::fromLrclib(stored->reply, durationMs)
                                              : Lyrics::fromYoutubeMusic(stored->reply),
                         stored->durationMs, stored->fromExternal, {}};
    if (stored->age > lyricsFreshness(found.lyrics)) return std::nullopt;
    return found;
}

void PlaybackController::cancelLyricsPrefetch()
{
    m_lyricsPrefetchKeys.clear();
    m_lyricsPrefetchRequest.cancel();
    const bool hadLyrics = !m_preparedLyrics.isEmpty();
    const bool hadLookups = !m_lyricsLookups.isEmpty();
    m_preparedLyrics.clear();
    m_lyricsLookups.clear();
    if (hadLyrics) emit preparedLyricsChanged();
    if (hadLookups) emit lyricsLookupsChanged();
}

void PlaybackController::setLyricsViewed(bool viewed)
{
    if (std::exchange(m_lyricsViewed, viewed) == viewed) return;
    if (m_settings->lyricsTimingMode() == Settings::TimingVisible) prefetchNextLyrics();
}

bool PlaybackController::lyricsPreparationSuspended() const
{
    return !m_lyricsViewed && m_settings->lyricsTimingMode() == Settings::TimingVisible;
}

QList<Song> PlaybackController::lyricsWindow() const
{
    const bool automatic = m_settings->automaticLyricsTiming() != Settings::NoTiming;
    const int count = m_settings->lyricsLookahead();
    int untilSleep = m_sleepAtSongEnd ? m_sleepSongsLeft - 1 : -1;
    if (untilSleep == 0) return {};
    if (count <= 0 || !m_currentSong || isLoopActive() || m_repeatMode == RepeatMode::One
        || (!automatic && (!m_currentSong->isYoutubeMusic() || !m_settings->externalLyricsEnabled()
                           || m_settings->activeExternalLyricsProviders().isEmpty()))) return {};

    // Window in actual play order, including shuffle, skipping disabled rows.
    // Never wrap more than once or start two requests for the same recording.
    const auto &queue = activeQueue();
    const int start = currentQueueIndex() + 1;
    QList<Song> window;
    QSet<QString> seen{m_currentSong->uri};
    for (qsizetype step = 0; step < queue.size() && window.size() < count; ++step) {
        if (start + step >= queue.size() && m_repeatMode != RepeatMode::All) break;
        const auto &song = queue.at((start + step) % queue.size());
        if (!song.isPlayable || (start + step >= queue.size() && isManuallyQueued(song))) continue;
        // Repeated recordings share lyrics but still count as separate plays.
        if (untilSleep == 0) break;
        if (untilSleep > 0) --untilSleep;
        if (song.durationMs <= 0 || seen.contains(song.uri) || song.isPodcastEpisode()
            || !((m_youtubeMusic && song.isYoutubeMusic()) || (automatic && song.isLocalFile()))) continue;
        seen.insert(song.uri);
        window.append(song);
    }
    return window;
}

void PlaybackController::prefetchNextLyrics()
{
    const bool automatic = m_settings->automaticLyricsTiming() != Settings::NoTiming;
    if (lyricsPreparationSuspended() || !m_playing || m_loading
        || (lyricsPending() && (!automatic || m_lyricsPriority.isActive()))) {
        cancelLyricsPrefetch();
        return;
    }
    auto window = lyricsWindow();
    QStringList keys;
    for (const auto &song : std::as_const(window)) keys.append(song.uri + u'|' + QString::number(song.durationMs));
    // Turning timing on/off changes the purpose of a lookup even if the
    // external-lyrics window stays the same. A visibility change need not.
    if (keys == m_lyricsPrefetchKeys && (keys.isEmpty() || automatic == !m_lyricsLookups.isEmpty())) return;
    if (window.isEmpty()) {
        cancelLyricsPrefetch();
        return;
    }
    const bool modeChanged = !m_lyricsPrefetchKeys.isEmpty() && automatic != !m_lyricsLookups.isEmpty();
    if (modeChanged || m_lyricsPrefetchKeys.isEmpty()) {
        cancelLyricsPrefetch();
        m_lyricsPrefetchKeys = keys;
        if (automatic) {
            for (const auto &song : std::as_const(window)) m_lyricsLookups.append({song});
            emit lyricsLookupsChanged();
        }
        detach(runPrefetchLyrics(std::move(window), m_lyricsPrefetchRequest.renew()));
        return;
    }
    // Preserve already-resolved entries that stay in the sliding window while
    // dropping out-of-window entries immediately to release memory.
    m_lyricsPrefetchRequest.cancel();
    QHash<QString, PreparedLyrics> keptPrepared;
    for (auto &entry : m_preparedLyrics) {
        const QString key = entry.song.uri + u'|' + QString::number(entry.song.durationMs);
        keptPrepared.insert(key, std::move(entry));
    }
    QHash<QString, LyricsLookup::State> keptLookupStates;
    for (const auto &lookup : std::as_const(m_lyricsLookups)) {
        const QString key = lookup.song.uri + u'|' + QString::number(lookup.song.durationMs);
        if (lookup.state == LyricsLookup::Ready || lookup.state == LyricsLookup::Saved
            || lookup.state == LyricsLookup::Missing) {
            keptLookupStates.insert(key, lookup.state);
        }
    }
    const bool hadPrepared = !m_preparedLyrics.isEmpty();
    const bool hadLookups = !m_lyricsLookups.isEmpty();
    m_preparedLyrics.clear();
    m_lyricsLookups.clear();
    QList<Song> missing;
    for (qsizetype i = 0; i < window.size(); ++i) {
        const Song &song = window.at(i);
        const QString &key = keys.at(i);
        const auto preparedIt = keptPrepared.find(key);
        if (automatic) {
            const auto stateIt = keptLookupStates.constFind(key);
            if (stateIt != keptLookupStates.cend()
                && (*stateIt != LyricsLookup::Ready || preparedIt != keptPrepared.end())) {
                m_lyricsLookups.append({song, *stateIt});
                if (preparedIt != keptPrepared.end()) {
                    m_preparedLyrics.append(std::move(*preparedIt));
                }
                continue;
            }
            m_lyricsLookups.append({song, LyricsLookup::Waiting});
        } else if (preparedIt != keptPrepared.end()) {
            m_preparedLyrics.append(std::move(*preparedIt));
            continue;
        }
        missing.append(song);
    }
    m_lyricsPrefetchKeys = keys;
    if (hadPrepared || !m_preparedLyrics.isEmpty()) emit preparedLyricsChanged();
    if (hadLookups || !m_lyricsLookups.isEmpty()) emit lyricsLookupsChanged();
    if (!missing.isEmpty()) {
        detach(runPrefetchLyrics(std::move(missing), m_lyricsPrefetchRequest.renew()));
    }
}

void PlaybackController::updateLyricsLookup(const Song &song, LyricsLookup::State state)
{
    for (auto &lookup : m_lyricsLookups) {
        if (lookup.song.uri != song.uri) continue;
        lookup.state = state;
        emit lyricsLookupsChanged();
        return;
    }
}

QCoro::Task<> PlaybackController::runPrefetchLyrics(QList<Song> window, CancelToken token, bool retry)
{
    const QPointer<PlaybackController> owner(this);
    QList<Song> again;
    for (const Song &song : std::as_const(window)) {
        if (!owner || isCancelled(token)) co_return;
        updateLyricsLookup(song, LyricsLookup::Fetching);
        if (!owner || isCancelled(token)) co_return;
        const bool local = song.isLocalFile();
        const QStringList providers = lyricProvidersFor(song);
        // Saved edits always win. Do not search the network for lyrics when
        // a file already supplies them, or read a recording on the UI thread.
        if (Lyrics::besideFile(ownLyricsBase(song))) {
            updateLyricsLookup(song, LyricsLookup::Saved);
            continue;
        }
        YoutubeLyrics found;
        std::optional<Lyrics> inside;
        if (local) {
            found.lyrics = co_await QtConcurrent::run(&Lyrics::besideFile, song.localPath());
            if (!owner || isCancelled(token)) co_return;
            if (!found.lyrics) {
                inside = co_await QtConcurrent::run(&Lyrics::insideFile, song.localPath());
                if (!owner || isCancelled(token)) co_return;
                if (inside && (inside->synchronized || providers.isEmpty())) found.lyrics = std::move(inside);
            }
        }
        if (!found.lyrics && (!local || !providers.isEmpty())) {
            const QString key = lyricsKey(song, providers, song.durationMs);
            if (auto cached = rememberedLyrics(key, song.durationMs)) {
                found = std::move(*cached);
            } else {
                auto kept = co_await offlineLyrics(song, providers);
                if (!owner || isCancelled(token)) co_return;
                if (kept.lyrics && kept.lyrics->synchronized) {
                    found = std::move(kept);
                } else try {
                    found = co_await fetchYoutubeLyrics(song, song.durationMs, providers, token, false);
                    if (!owner || isCancelled(token)) co_return;
                    rememberYoutubeLyrics(key, song, found);
                    detach(keepLyricsOffline(song, found));
                    if (!found.lyrics && kept.lyrics) found = std::move(kept);
                } catch (const Cancelled &) {
                    if (!owner || isCancelled(token)) co_return;
                    updateLyricsLookup(song, LyricsLookup::Failed);
                    continue;
                }
            }
            if (inside && (!found.lyrics || !found.lyrics->synchronized)) {
                found.lyrics = std::move(inside);
                found.fromExternal = false;
            }
        }
        if (m_settings->automaticLyricsTiming() == Settings::NoTiming) continue;
        if (!found.lyrics) {
            if (!retry && found.retryable) {
                again.append(song);
                updateLyricsLookup(song, LyricsLookup::Retrying);
            } else {
                updateLyricsLookup(song, found.settled ? LyricsLookup::Missing : LyricsLookup::Failed);
            }
            continue;
        }
        if (found.fromExternal) found.lyrics->dropCredits(song.name, song.artists);
        found.lyrics->markRests(quint32(song.durationMs));
        const QString songKey = song.uri + u'|' + QString::number(song.durationMs);
        const qsizetype targetPos = m_lyricsPrefetchKeys.indexOf(songKey);
        auto insertAt = m_preparedLyrics.begin();
        if (targetPos >= 0) {
            while (insertAt != m_preparedLyrics.end()) {
                const QString existingKey = insertAt->song.uri + u'|' + QString::number(insertAt->song.durationMs);
                const qsizetype existingPos = m_lyricsPrefetchKeys.indexOf(existingKey);
                if (existingPos >= 0 && existingPos > targetPos) break;
                ++insertAt;
            }
        } else {
            insertAt = m_preparedLyrics.end();
        }
        m_preparedLyrics.insert(insertAt, PreparedLyrics{song, std::move(*found.lyrics)});
        updateLyricsLookup(song, LyricsLookup::Ready);
        if (!owner) co_return;
        if (!isCancelled(token)) emit preparedLyricsChanged();
    }
    if (!owner || isCancelled(token)) co_return;
    if (!again.isEmpty()) {
        // Finish the rest of the window before the one delayed retry. The
        // same token guards queue changes, pause, logout and feature opt-out.
        QTimer::singleShot(2000, this, [this, token, again = std::move(again)]() mutable {
            if (!isCancelled(token)) detach(runPrefetchLyrics(std::move(again), token, true));
        });
    } else {
        m_lyricsPrefetchRequest.finish(token);
    }
}

QCoro::Task<> PlaybackController::runLoadLyrics(Song song, CancelToken token)
{
    const QPointer<PlaybackController> owner(this);
    YoutubeLyrics found;
    const QStringList providers = lyricProvidersFor(song);
    const int duration = song.durationMs > 0 ? song.durationMs : int(m_durationMs);
    bool shown = false;
    if (song.uri == QLatin1StringView(kLoadingTestUri)) {
        // Nothing to ask anyone for.
    } else if (song.isLocalFile() || song.isYoutubeMusic()) {
        found.lyrics = Lyrics::besideFile(song.isLocalFile() ? managedLocalLyricsBase(song) : youtubeLyricsBase(song));
        if (!found.lyrics && song.isLocalFile()) found.lyrics = Lyrics::besideFile(song.localPath());
        // what its tags hold; words with no times can be bettered elsewhere
        std::optional<Lyrics> inside;
        if (!found.lyrics && song.isLocalFile()) {
            inside = co_await QtConcurrent::run(&Lyrics::insideFile, song.localPath());
            if (!owner || isCancelled(token) || !isCurrent(song)) co_return;
            if (inside && (inside->synchronized || providers.isEmpty())) found.lyrics = std::move(inside);
        }
        if (!found.lyrics && ((m_youtubeMusic && song.isYoutubeMusic()) || !providers.isEmpty())) {
            if (auto kept = rememberedLyrics(lyricsKey(song, providers, duration), duration)) {
                found = std::move(*kept);
            } else if (auto offline = co_await offlineLyrics(song, providers);
                       !owner || isCancelled(token) || !isCurrent(song)) {
                co_return;
            } else if (offline.lyrics && offline.lyrics->synchronized) {
                // the song plays with no network, and so do its lyrics
                found = std::move(offline);
            } else {
                try {
                    found = co_await fetchYoutubeLyrics(song, duration, providers, token, true,
                        [this, owner, &shown, &song, &token, duration](const YoutubeLyrics &early) {
                            if (!owner || isCancelled(token) || !isCurrent(song)) return;
                            shown = true;
                            showLyrics(early, duration);
                        });
                    if (!owner || isCancelled(token) || !isCurrent(song)) co_return;
                    if (found.retryable && !found.lyrics && !inside
                        && m_settings->automaticLyricsTiming() != Settings::NoTiming) {
                        m_lyricsRetrying = true;
                        emit lyricsLookupsChanged();
                        if (!owner) co_return;
                        co_await QCoro::sleepFor(std::chrono::seconds(2));
                        if (!owner || isCancelled(token) || !isCurrent(song)) co_return;
                        m_lyricsRetrying = false;
                        emit lyricsLookupsChanged();
                        if (!owner) co_return;
                        if (!isCancelled(token) && m_playing && !m_loading
                            && m_settings->automaticLyricsTiming() != Settings::NoTiming && providers == lyricProvidersFor(song)) {
                            found = co_await fetchYoutubeLyrics(song, duration, providers, token, true, {});
                            if (!owner) co_return;
                        }
                    }
                } catch (const Cancelled &) {
                    if (!owner || isCancelled(token) || !isCurrent(song)) co_return;
                    found.settled = false;
                }
                if (!owner || isCancelled(token) || !isCurrent(song)) co_return;
                rememberYoutubeLyrics(lyricsKey(song, providers, found.durationMs), song, found);
                // found at last, they are there the next time without a network
                detach(keepLyricsOffline(song, found));
                if (!found.lyrics && offline.lyrics) found = std::move(offline);
            }
            m_lyricsAwaitingDuration = found.durationMs <= 0 && !providers.isEmpty()
                && (!found.lyrics || !found.lyrics->synchronized);
            if (inside && (!found.lyrics || !found.lyrics->synchronized)) {
                found.lyrics = std::move(inside);
                found.fromExternal = false;
            }
        }
    } else if (m_session->isEnabled()) {
        try {
            const QString reply = co_await m_core->lyricsJson(song.uri);
            if (!owner) co_return;
            found.lyrics = Lyrics::fromJson(reply.toUtf8());
        } catch (const Cancelled &) {
            if (!owner || isCancelled(token) || !isCurrent(song)) co_return;
        } catch (const SpotifyError &) {
        }
    }
    if (!owner || isCancelled(token) || !isCurrent(song)) {
        co_return;
    }
    m_lyricsPriority.stop();
    m_lyricsRequest.finish(token);
    // those shown meanwhile stay when nothing better was found, or while a
    // new timing of them is being tried out
    if (!shown || (found.fromExternal && !m_lyricsBehindPreview)) showLyrics(std::move(found), duration);
    else emit preparedLyricsChanged(); // a provisional source is now settled
    prefetchNextLyrics();
}

void PlaybackController::showLyrics(YoutubeLyrics found, int durationMs)
{
    m_loadingLyrics = false;
    m_lyricsRequestFailed = !found.settled && !found.lyrics;
    m_lyricsFromExternal = found.fromExternal;
    if (found.lyrics) {
        m_lyrics = std::move(found.lyrics);
        if (found.fromExternal && m_currentSong) m_lyrics->dropCredits(m_currentSong->name, m_currentSong->artists);
        // silence between two sentences is no interlude
        if (!m_currentSong || !m_currentSong->isPodcastEpisode())
            m_lyrics->markRests(quint32(std::max({found.durationMs, durationMs, 0})));
        m_lyricsModel->setLines(m_lyrics->lines);
    } else {
        m_lyricsMessage = m_currentSong && m_currentSong->isPodcastEpisode() ? kNoCaptions : kCatchphrase;
    }
    updateActiveLyricLine();
    emit lyricsChanged();
}

void PlaybackController::invalidateLyricsCache(const QString &uri)
{
    const QString prefix = uri + QLatin1Char('|');
    for (const auto &key : m_lyricsCache.keys()) {
        if (key.startsWith(prefix)) m_lyricsCache.remove(key);
    }
    m_lyricsStore.forget(uri);
    // An edit to a queued song supersedes even an in-flight lookup.
    if (std::any_of(m_lyricsPrefetchKeys.cbegin(), m_lyricsPrefetchKeys.cend(),
                    [&prefix](const QString &key) { return key.startsWith(prefix); })) {
        cancelLyricsPrefetch();
        prefetchNextLyrics();
    }
}

int PlaybackController::savedLyricsDelay(const Song &song) const
{
    const auto fallback = m_settings->value(kLyricsDelayKey, 0);
    return std::clamp(m_settings->value(trackLyricsDelayKey(song), fallback).toInt(),
                      -kLyricsDelayLimitMs, kLyricsDelayLimitMs);
}

bool PlaybackController::hasManualLyricsDelay(const Song &song) const
{
    const QString key = trackLyricsDelayKey(song);
    if (!m_settings->contains(key)) return false;
    return std::clamp(m_settings->value(key, 0).toInt(), -kLyricsDelayLimitMs, kLyricsDelayLimitMs) != 0;
}

void PlaybackController::restoreLyricsDelay()
{
    const int delay = m_currentSong ? savedLyricsDelay(*m_currentSong)
        : std::clamp(m_settings->value(kLyricsDelayKey, 0).toInt(), -kLyricsDelayLimitMs, kLyricsDelayLimitMs);
    if (m_lyricsDelayMs != delay) {
        m_lyricsDelayMs = delay;
        emit lyricsDelayChanged();
    }
}

int PlaybackController::lyricsOffsetMs() const
{
    return m_lyricsDelayMs + m_settings->lyricsGlobalOffsetMs();
}

void PlaybackController::setLyricsDelayMs(int delayMs)
{
    const int delay = std::clamp(delayMs, -kLyricsDelayLimitMs, kLyricsDelayLimitMs);
    // A manual preview has a Keep action. A silent overlay does not: a
    // per-song adjustment takes precedence and belongs to the source lyrics.
    const bool overrideAutomatic = isPreviewingLyrics() && m_timingOrigin == TimingOrigin::Automatic && delay != 0;
    if (!isPreviewingLyrics() || overrideAutomatic) {
        m_settings->setValue(m_currentSong ? trackLyricsDelayKey(*m_currentSong) : kLyricsDelayKey, delay);
    }
    if (overrideAutomatic) {
        // Restore the saved delay before notifying observers. Otherwise a
        // zero-delay cache hit could reapply the overlay during this change.
        endLyricsPreview();
        return;
    }
    if (m_lyricsDelayMs == delay) return;
    m_lyricsDelayMs = delay;
    emit lyricsDelayChanged();
    updateActiveLyricLine();
}

void PlaybackController::updateActiveLyricLine()
{
    const qint64 position = qint64(m_livePositionMs) - lyricsOffsetMs();
    const int index = m_lyrics ? m_lyrics->lineIndex(position) : -1;
    const int word = m_lyrics ? m_lyrics->wordIndex(index, position) : -1;
    const auto sung = m_lyrics ? m_lyrics->sungLines(index, position) : std::pair{-1, -1};
    const bool changedSung = std::exchange(m_sungLyrics, sung) != sung;
    const bool changedLine = index != m_activeLyricIndex;
    const bool changedWord = word != m_activeLyricWord;
    m_activeLyricIndex = index;
    m_activeLyricWord = word;
    scheduleLyricBoundary(position, index);
    if (changedLine) {
        emit activeLyricIndexChanged();
    }
    if (changedSung) {
        emit sungLyricsChanged();
    }
    if (changedWord) {
        emit activeLyricWordChanged();
    }
}

void PlaybackController::scheduleLyricBoundary(qint64 positionMs, int index)
{
    // Only the local clock can be read between polls; Spotify's position
    // arrives with each poll, so a timer could not see further than it.
    const qint64 next = m_playing && m_localClock && !m_loading && m_lyrics && !m_seekRequest.isRunning()
        ? m_lyrics->nextChange(index, positionMs) : -1;
    if (next < 0) {
        m_lyricBoundary.stop();
        m_lyricBoundaryRetries = 0;
        return;
    }
    const qint64 mediaWait = std::max<qint64>(1, next - positionMs);
    const double tempo = std::clamp(m_playbackTempo, 0.5, 2.0);
    const qint64 wallWait = std::max<qint64>(1, qint64(std::ceil(double(mediaWait) / tempo)));
    // A boundary beyond the next poll is left to it: the poll re-plans.
    // The callback reads the real audible clock and never activates a lyric early.
    if (wallWait > m_pollTimer.interval()) {
        m_lyricBoundary.stop();
        m_lyricBoundaryRetries = 0;
        return;
    }
    m_lyricBoundary.start(int(wallWait));
}

qreal PlaybackController::lyricPlayheadMs() const
{
    // Detailed lyrics use the audible clock at the display cadence. This
    // path has no extra timer and stops during a seek, while paused and when hidden.
    if (m_playing && m_localClock && !m_loading && !m_seekRequest.isRunning()) {
        const auto clock = m_core->playbackClock();
        if (clock.local && clock.revision == m_clockRevision) {
            return qreal(clock.positionMs) - lyricsOffsetMs();
        }
    }
    return qreal(m_livePositionMs) - lyricsOffsetMs();
}

QString PlaybackController::lyricLineTextAt(int positionMs) const
{
    if (!m_lyrics || !m_lyrics->synchronized) {
        return {};
    }
    const int index = m_lyrics->lineIndex(qint64(positionMs) - lyricsOffsetMs());
    if (index < 0 || index >= m_lyrics->lines.size()) {
        return {};
    }
    return m_lyrics->lines.at(index).words.simplified();
}

QString PlaybackController::youtubeLyricsBase(const Song &song)
{
    const QString id = song.spotifyId();
    if (!song.isYoutubeMusic() || id.isEmpty()
        || !std::all_of(id.cbegin(), id.cend(), [](QChar ch) {
               return ch.isLetterOrNumber() || ch == u'-' || ch == u'_';
           })) {
        return {};
    }
    // nothing is created here: the folder is made when a file is first saved
    const QString data = paths::contentDirectory();
    if (data.isEmpty()) return {};
    return data + QStringLiteral("/lyrics/") + id + QStringLiteral(".track");
}

QString PlaybackController::ownLyricsBase(const Song &song)
{
    return song.isYoutubeMusic() ? youtubeLyricsBase(song) : managedLocalLyricsBase(song);
}

bool PlaybackController::canAttachLyrics() const
{
    return m_currentSong && (m_currentSong->isYoutubeMusic() || m_currentSong->isLocalFile()) && !m_loadingLyrics;
}

bool PlaybackController::hasLocalLyrics() const
{
    if (!m_currentSong) return false;
    const auto files = lyricsFiles(ownLyricsBase(*m_currentSong));
    return std::any_of(files.cbegin(), files.cend(), [](const QString &file) { return QFileInfo::exists(file); });
}

bool PlaybackController::attachLyricsFile(const QUrl &file)
{
    if (!canAttachLyrics()) return false;
    const QString source = file.toLocalFile();
    QFile input(source);
    constexpr qint64 limit = 512 * 1024;
    if (source.isEmpty() || !QFileInfo(source).isFile() || QFileInfo(source).size() > limit
        || !input.open(QIODevice::ReadOnly)) {
        reportError(QStringLiteral("Attaching lyrics"), tr("The lyrics file could not be read."));
        return false;
    }
    const auto data = readBounded(input, limit);
    const bool ttml = source.endsWith(QLatin1StringView(".ttml"), Qt::CaseInsensitive)
        || source.endsWith(QLatin1StringView(".xml"), Qt::CaseInsensitive);
    const QString text = data ? QString::fromUtf8(*data) : QString();
    const auto parsed = ttml ? Lyrics::fromTtml(text) : Lyrics::fromLrc(text);
    if (!parsed || parsed->lines.isEmpty()) {
        reportError(QStringLiteral("Attaching lyrics"), tr("That file has no lyrics Swiftify can read (LRC or TTML)."));
        return false;
    }
    return saveLyricsFile(*m_currentSong, *data, ttml);
}

bool PlaybackController::useLyrics(const Lyrics &lyrics)
{
    if (!canAttachLyrics()) return false;
    if (lyrics.synchronized) return saveLyricsFile(*m_currentSong, lyrics.toTtml(), true);
    QStringList lines;
    for (const auto &line : lyrics.lines) lines.append(line.words);
    return saveLyricsFile(*m_currentSong, lines.join(u'\n').toUtf8(), false);
}

bool PlaybackController::saveLyricsFile(const Song &song, const QByteArray &data, bool ttml)
{
    const auto files = lyricsFiles(ownLyricsBase(song));
    if (files.isEmpty() || data.isEmpty()) return false;
    const QString destination = files.at(ttml ? 2 : 1);
    QDir().mkpath(QFileInfo(destination).absolutePath());
    QSaveFile output(destination);
    if (!output.open(QIODevice::WriteOnly) || output.write(data) != data.size() || !output.commit()) {
        reportError(QStringLiteral("Attaching lyrics"), tr("The lyrics file could not be saved."));
        return false;
    }
    // Preserve the previous lyrics until their replacement has been written.
    for (const QString &other : files) {
        if (other != destination) QFile::remove(other);
    }
    invalidateLyricsCache(song.uri);
    if (isCurrent(song)) loadLyrics(song);
    return true;
}

void PlaybackController::detachLocalLyrics()
{
    if (!m_currentSong) return;
    const auto files = lyricsFiles(ownLyricsBase(*m_currentSong));
    if (files.isEmpty()) return;
    for (const QString &file : files) QFile::remove(file);
    invalidateLyricsCache(m_currentSong->uri);
    loadLyrics(*m_currentSong);
}

void PlaybackController::previewLyrics(Lyrics lyrics, TimingOrigin origin)
{
    if (!m_lyrics) return;
    m_timingOrigin = origin;
    if (!m_lyricsBehindPreview) m_lyricsBehindPreview = std::move(m_lyrics);
    m_lyrics = std::move(lyrics);
    setLyricsDelayMs(0);
    m_lyricsModel->setLines(m_lyrics->lines);
    updateActiveLyricLine();
    emit lyricsChanged();
}

void PlaybackController::endLyricsPreview()
{
    if (!m_lyricsBehindPreview) return;
    m_lyrics = std::exchange(m_lyricsBehindPreview, std::nullopt);
    m_lyricsModel->setLines(m_lyrics->lines);
    restoreLyricsDelay();
    updateActiveLyricLine();
    emit lyricsChanged();
}

std::optional<QByteArray> PlaybackController::keptLyrics(const Song &song) const
{
    const QString base = ownLyricsBase(song);
    QFile file(Lyrics::editedPath(base));
    if (base.isEmpty() || !file.open(QIODevice::ReadOnly)) return std::nullopt;
    constexpr qint64 limit = 512 * 1024;
    auto data = readBounded(file, limit);
    if (!data) return std::nullopt;
    return std::move(*data);
}

bool PlaybackController::keepLyrics(const Song &song, const std::optional<QByteArray> &ttml)
{
    const QString base = ownLyricsBase(song);
    if (base.isEmpty()) return false;
    const QString path = Lyrics::editedPath(base);
    if (!ttml) {
        if (QFileInfo::exists(path) && !QFile::remove(path)) return false;
    } else {
        const auto parsed = Lyrics::fromTtml(QString::fromUtf8(*ttml));
        if (!parsed || parsed->lines.isEmpty() || !QDir().mkpath(QFileInfo(path).absolutePath())) return false;
        QSaveFile output(path);
        if (!output.open(QIODevice::WriteOnly) || output.write(*ttml) != ttml->size() || !output.commit()) return false;
    }
    invalidateLyricsCache(song.uri);
    if (m_currentSong && m_currentSong->uri == song.uri) loadLyrics(*m_currentSong);
    return true;
}

QString PlaybackController::managedLocalLyricsBase(const Song &song)
{
    const QString data = paths::contentDirectory();
    if (data.isEmpty() || !song.isLocalFile()) return {};
    const auto identity = QCryptographicHash::hash(song.uri.toUtf8(), QCryptographicHash::Sha256).toHex();
    return data + QStringLiteral("/lyrics/local-") + QString::fromLatin1(identity) + QStringLiteral(".track");
}

void PlaybackController::seekToLyricLine(int index)
{
    // unsynchronised lyrics have no times to seek to.
    if (!m_lyrics || !m_lyrics->synchronized || index < 0 || index >= m_lyrics->lines.size()) {
        return;
    }
    const qint64 destination = qint64(m_lyrics->lines.at(index).startTimeMs) + lyricsOffsetMs();
    seek(int(std::clamp<qint64>(destination, 0, std::numeric_limits<int>::max())));
}

void PlaybackController::setSidePanel(const QString &panel)
{
    static constexpr std::array panels {QLatin1StringView("lyrics"), QLatin1StringView("queue"),
                                        QLatin1StringView("sleep"), QLatin1StringView("sound")};
    const QString next = std::ranges::find(panels, panel) != panels.end() ? panel : QString();
    if (m_sidePanel == next) {
        return;
    }
    m_sidePanel = next;
    emit panelsChanged();
}

void PlaybackController::setShowingLyrics(bool showing)
{
    if (isShowingLyrics() != showing) {
        setSidePanel(showing ? QStringLiteral("lyrics") : QString());
    }
}

void PlaybackController::setShowingQueue(bool showing)
{
    if (isShowingQueue() != showing) {
        setSidePanel(showing ? QStringLiteral("queue") : QString());
    }
}

void PlaybackController::toggleLyricsPanel()
{
    toggleSidePanel(QStringLiteral("lyrics"));
}

void PlaybackController::toggleQueuePanel()
{
    toggleSidePanel(QStringLiteral("queue"));
}

void PlaybackController::toggleSidePanel(const QString &panel)
{
    setSidePanel(m_sidePanel == panel ? QString() : panel);
}

// --- sleep timer --------------------------------------------------------------------

bool PlaybackController::isVolumeManagedBySleepTimer() const
{
    if (!m_sleepTimerDeadline.isValid()) {
        return false;
    }
    switch (m_sleepFade) {
    case SleepFade::None:
        return false;
    case SleepFade::Entire:
        return true;
    case SleepFade::FinalSeconds: {
        const double window = std::min(10.0, m_sleepTimerDurationSeconds);
        return QDateTime::currentDateTimeUtc().msecsTo(m_sleepTimerDeadline) / 1000.0 <= window;
    }
    }
    return false;
}

void PlaybackController::startSleepTimer(int seconds, const QString &fade)
{
    cancelSleepTimer();
    if (seconds <= 0) {
        return;
    }
    m_sleepTimerDeadline = QDateTime::currentDateTimeUtc().addSecs(seconds);
    m_sleepTimerDurationSeconds = seconds;
    m_volumeBeforeSleepTimer = m_volume;
    m_sleepFade = sleepFadeFromString(fade);
    m_sleepTimer.start();
    emit sleepTimerChanged();
}

void PlaybackController::startSleepTimerAtSongEnd(const QString &fade)
{
    startSleepTimerAfterSongs(1, fade);
}

qint64 PlaybackController::songsAheadMs(int count) const
{
    if (count <= 0 || !m_currentSong) {
        return 0;
    }
    if (m_repeatMode == RepeatMode::One) {
        return qint64(count) * std::max(m_durationMs, quint32(std::max(0, m_currentSong->durationMs)));
    }
    const QList<Song> &queue = activeQueue();
    const qsizetype size = queue.size();
    if (size == 0) return 0;
    const qsizetype index = currentQueueIndex();
    qint64 total = 0;
    qsizetype row = index + 1;
    bool wrapped = false;
    qsizetype skipped = 0;
    while (count > 0 && skipped < size) {
        if (row >= size) {
            if (m_repeatMode != RepeatMode::All) break;
            row = 0;
            wrapped = true;
        }
        const auto &song = queue.at(row++);
        if (!song.isPlayable || (wrapped && isManuallyQueued(song))) {
            ++skipped;
            continue;
        }
        total += std::max(0, song.durationMs);
        skipped = 0;
        --count;
    }
    return total;
}

void PlaybackController::updateSleepAhead()
{
    if (!m_sleepAtSongEnd) return;
    m_sleepAheadMs = songsAheadMs(m_sleepSongsLeft - 1);
    followSongEnd();
}

void PlaybackController::startSleepTimerAfterSongs(int songs, const QString &fade)
{
    cancelSleepTimer();
    if (!m_currentSong || m_durationMs == 0 || songs <= 0) {
        return;
    }
    m_sleepAtSongEnd = true;
    m_sleepSongsLeft = std::min(songs, 99);
    m_sleepAheadMs = songsAheadMs(m_sleepSongsLeft - 1);
    m_sleepRate = 1;
    m_sleepRatePositionMs = m_livePositionMs;
    m_sleepRateClock.start();
    const double remaining = (std::max(0.0, double(m_durationMs) - m_livePositionMs) + double(m_sleepAheadMs)) / 1000.0;
    m_sleepTimerDeadline = QDateTime::currentDateTimeUtc().addMSecs(qint64(remaining * 1000));
    m_sleepTimerDurationSeconds = std::max(1.0, remaining);
    m_volumeBeforeSleepTimer = m_volume;
    m_sleepFade = sleepFadeFromString(fade);
    m_sleepTimer.start();
    emit sleepTimerChanged();
}

void PlaybackController::followSongEnd()
{
    // the rate the position advances against the wall clock: the tempo, as
    // heard. a pause holds the deadline back and a seek moves it.
    const qint64 wall = m_sleepRateClock.restart();
    const qint64 moved = qint64(m_livePositionMs) - m_sleepRatePositionMs;
    m_sleepRatePositionMs = m_livePositionMs;
    if (m_playing && !m_loading && wall >= 200 && moved > 0 && moved < wall * 4) {
        m_sleepRate = 0.8 * m_sleepRate + 0.2 * std::clamp(double(moved) / wall, 0.25, 4.0);
    }
    // a song still loading has no duration from the core yet: its listed one stands in
    const double duration = m_durationMs > 0 ? double(m_durationMs)
                                             : (m_currentSong ? double(std::max(0, m_currentSong->durationMs)) : 0.0);
    const double remaining =
        (std::max(0.0, duration - m_livePositionMs) + double(m_sleepAheadMs)) / m_sleepRate / 1000.0;
    const QDateTime deadline = QDateTime::currentDateTimeUtc().addMSecs(qint64(remaining * 1000));
    // the countdown reads the deadline each second; only a jump is news
    const bool jumped = std::abs(deadline.msecsTo(m_sleepTimerDeadline)) > 750;
    m_sleepTimerDeadline = deadline;
    if (jumped) emit sleepTimerChanged();
}

void PlaybackController::sleepTimerTick()
{
    if (m_sleepAtSongEnd) {
        followSongEnd();
    }
    const double remaining = QDateTime::currentDateTimeUtc().msecsTo(m_sleepTimerDeadline) / 1000.0;
    const double baseVolume = m_volumeBeforeSleepTimer;
    // the end of the song stops a timer that waits for it
    if (remaining > 0 || m_sleepAtSongEnd) {
        if (m_sleepFade != SleepFade::None) {
            const bool wasManaged = isVolumeManagedBySleepTimer();
            setVolume(baseVolume * sleepFadeLevel(m_sleepFade, std::max(remaining, 0.0), m_sleepTimerDurationSeconds));
            if (wasManaged != isVolumeManagedBySleepTimer()) {
                emit sleepTimerChanged();
            }
        }
        return;
    }
    endSleepTimer(true);
}

void PlaybackController::endSleepTimer(bool pausePlayback)
{
    const double baseVolume = m_volumeBeforeSleepTimer;
    m_sleepTimer.stop();
    if (pausePlayback) pause();
    if (baseVolume >= 0) setVolume(baseVolume);
    m_volumeBeforeSleepTimer = -1;
    m_sleepTimerDeadline = {};
    m_sleepFade = SleepFade::None;
    m_sleepAtSongEnd = false;
    m_sleepSongsLeft = 0;
    m_sleepAheadMs = 0;
    emit sleepTimerChanged();
}

void PlaybackController::cancelSleepTimer()
{
    m_sleepTimer.stop();
    if (m_volumeBeforeSleepTimer >= 0) {
        setVolume(m_volumeBeforeSleepTimer);
    }
    const bool wasRunning = m_sleepTimerDeadline.isValid();
    m_volumeBeforeSleepTimer = -1;
    m_sleepTimerDeadline = {};
    m_sleepFade = SleepFade::None;
    m_sleepAtSongEnd = false;
    m_sleepSongsLeft = 0;
    m_sleepAheadMs = 0;
    if (wasRunning) {
        emit sleepTimerChanged();
    }
}

// --- A-B repeat --------------------------------------------------------------------

namespace {
/// the shortest section worth repeating; a second press sooner than this is
/// taken as a new start rather than a section of a few frames
constexpr int kMinLoopMs = 350;
/// the end mark stays this far from the song's end, where the poll can still
/// see it coming before the output runs dry
constexpr int kLoopEndMarginMs = 200;
}

void PlaybackController::markLoopPoint()
{
    if (!m_currentSong || m_durationMs == 0 || m_playbackNeedsLoad) {
        return;
    }
    if (isLoopActive()) {
        clearLoop();
        return;
    }
    const int position = int(std::min(m_livePositionMs, m_durationMs));
    const int latestEnd = int(m_durationMs) - kLoopEndMarginMs;
    if (m_loopStartMs >= 0 && position >= m_loopStartMs + kMinLoopMs && latestEnd >= m_loopStartMs + kMinLoopMs) {
        m_loopEndMs = std::min(position, latestEnd);
    } else {
        m_loopStartMs = std::min(position, std::max(0, latestEnd - kMinLoopMs));
        m_loopEndMs = -1;
    }
    emit loopChanged();
}

void PlaybackController::clearLoop()
{
    if (m_loopStartMs < 0 && m_loopEndMs < 0) {
        return;
    }
    m_loopStartMs = -1;
    m_loopEndMs = -1;
    emit loopChanged();
}

// --- logout ------------------------------------------------------------------------

void PlaybackController::setYoutubeSignedIn(bool signedIn)
{
    if (m_youtubeSignedIn == signedIn) return;
    m_youtubeSignedIn = signedIn;
    updateYoutubeHistoryTimer();
}

void PlaybackController::setYoutubeHistoryDelayMs(int delayMs)
{
    m_youtubeHistoryDelayMs = std::max(0, delayMs);
    updateYoutubeHistoryTimer();
}

void PlaybackController::updateYoutubeHistoryTimer()
{
    // a play heard while history is paused, or with it turned off, is
    // never sent, even once history resumes before the song ends
    if (m_currentSong && m_currentSong->isYoutubeMusic() && m_playing && !m_youtubeHistoryInFlight
        && (!m_settings->youtubeHistory() || m_settings->historyPaused())) {
        m_youtubeHistoryRecorded = true;
    }
    const bool eligible = m_youtubeMusic && m_youtubeSignedIn && m_currentSong
        && m_currentSong->isYoutubeMusic() && !m_currentSong->spotifyId().isEmpty()
        && m_playing && !m_loading && !m_youtubeHistoryRecorded && !m_youtubeHistoryInFlight;
    if (!eligible) {
        if (m_ytHeardElapsed.isValid()) {
            m_youtubeHeardMs += m_ytHeardElapsed.elapsed();
            m_ytHeardElapsed.invalidate();
        }
        m_ytHistoryTimer.stop();
        return;
    }
    const qint64 duration = std::max<qint64>(m_durationMs, m_currentSong->durationMs);
    const qint64 threshold = (duration > 0 && duration < 6000)
        ? std::min<qint64>(m_youtubeHistoryDelayMs, std::max<qint64>(250, duration / 2))
        : qint64(m_youtubeHistoryDelayMs);
    const qint64 alreadyHeard = m_youtubeHeardMs + (m_ytHeardElapsed.isValid() ? m_ytHeardElapsed.elapsed() : 0);
    const qint64 remaining = threshold - alreadyHeard;
    if (remaining <= 0) {
        triggerYoutubeHistoryReport();
        return;
    }
    if (!m_ytHeardElapsed.isValid()) {
        m_ytHeardElapsed.start();
    }
    m_ytHistoryTimer.start(int(remaining));
}

void PlaybackController::triggerYoutubeHistoryReport()
{
    if (!m_youtubeMusic || !m_youtubeSignedIn || !m_currentSong || !m_currentSong->isYoutubeMusic()
        || !m_playing || m_loading || m_youtubeHistoryRecorded || m_youtubeHistoryInFlight
        || !m_settings->youtubeHistory() || m_settings->historyPaused()) {
        return;
    }
    if (m_ytHeardElapsed.isValid()) {
        m_youtubeHeardMs += m_ytHeardElapsed.elapsed();
        m_ytHeardElapsed.invalidate();
    }
    const QString id = m_currentSong->spotifyId();
    if (id.isEmpty()) return;
    m_youtubeHistoryInFlight = true;
    detach(runRecordYoutubeHistory(*m_currentSong, m_playInstanceSerial));
}

QCoro::Task<> PlaybackController::runRecordYoutubeHistory(Song song, quint64 playSerial)
{
    const QPointer<PlaybackController> owner(this);
    bool recorded = false;
    try {
        const QJsonObject payload {{QStringLiteral("operation"), QStringLiteral("recordHistory")},
                                   {QStringLiteral("id"), song.spotifyId()}};
        const QString response = co_await m_core->youtubeRequest(
            QString::fromUtf8(QJsonDocument(payload).toJson(QJsonDocument::Compact)));
        recorded = QJsonDocument::fromJson(response.toUtf8()).object().value(QStringLiteral("recorded")).toBool(true);
    } catch (const Cancelled &) {
    } catch (const SpotifyError &error) {
        qCDebug(lcPlayer).noquote() << "youtube playback history:" << error.message();
    }
    if (!owner) co_return;
    if (playSerial == m_playInstanceSerial) {
        m_youtubeHistoryInFlight = false;
        if (recorded) {
            m_youtubeHistoryRecorded = true;
            emit youtubeHistoryRecorded(song);
        }
    }
}

void PlaybackController::youtubeSessionChanged(bool explicitChange)
{
    ++m_youtubeSessionGeneration;
    emit youtubeLyricsSessionChanged();
    cancelLyricsPrefetch();
    m_lyricsCache.clear();
    m_youtubePreload.clear();
    const bool streaming = m_currentSong && m_currentSong->isYoutubeMusic();
    // what is kept on this computer plays on, whoever is signed in
    const bool fromDisk = m_core->youtubeStreamFormat().value(QLatin1StringView("offline")).toBool();
    if (!explicitChange) {
        if (streaming && !m_restoredPlayback && !fromDisk) {
            m_playbackNeedsLoad = true;
            m_resumePositionMs = m_livePositionMs;
            pause();
            if (!hasLocalLyrics()) {
                m_lyricsRequest.cancel();
                clearLyrics();
            }
        } else if (m_playing) {
            preloadNextTrack();
        }
        return;
    }
    m_lyricsStore.clear();

    std::optional<Song> nextLocal;
    if (streaming) {
        const auto upcoming = upNextSongs();
        const auto local = std::find_if(upcoming.cbegin(), upcoming.cend(),
            [](const Song &song) { return song.isLocalFile(); });
        if (local != upcoming.cend()) nextLocal = *local;
        pause();
        m_lyricsRequest.cancel();
        clearLyrics();
        setCurrentSong(nextLocal);
        setLivePosition(0);
        setDuration(nextLocal ? quint32(std::max(0, nextLocal->durationMs)) : 0);
        m_resumePositionMs = 0;
        m_playbackNeedsLoad = nextLocal.has_value();
        m_restoredPlayback = nextLocal.has_value();
    }
    const auto streamingSong = [this](const Song &song) {
        if (!song.isYoutubeMusic()) return false;
        m_manual.remove(song.instanceId);
        return true;
    };
    m_queue.removeIf(streamingSong);
    m_shuffledQueue.removeIf(streamingSong);
    m_history.removeIf(streamingSong);
    m_resumeQueueAtTail = false;
    ++m_queueRevision;
    m_suggestions.clear();
    m_radioQueue = false;
    queueDidChange();
    syncMediaSession();
    savePlaybackState();
}

void PlaybackController::reset()
{
    ++m_queueRevision;
    m_suggestions.clear();
    m_manual.clear();
    m_radioQueue = false;
    ++m_playInstanceSerial;
    m_youtubeHistoryRecorded = false;
    m_youtubeHistoryInFlight = false;
    m_youtubeHeardMs = 0;
    m_ytHeardElapsed.invalidate();
    m_ytHistoryTimer.stop();
    m_lyricsCache.clear();
    cancelLyricsPrefetch();
    m_resumeQueueAtTail = false;
    m_saveTimer.stop();
    m_checkpointTimer.stop();
    m_settings->remove(playbackStateKey());
    m_settings->sync();
    m_remote = false;
    m_playbackRequest.cancel();
    m_seekRequest.cancel();
    m_lyricsRequest.cancel();
    clearLyrics();
    m_queue.clear();
    m_history.clear();
    m_shuffledQueue.clear();
    setCurrentSong(std::nullopt);
    m_playbackNeedsLoad = false;
    m_restoredPlayback = false;
    m_resumePositionMs = 0;
    m_audioOutputNeedsRestart = false;
    setLoading(false);
    setPlaying(false);
    setLivePosition(0);
    setDuration(0);
    m_lastSyncedMediaPosition = std::numeric_limits<quint32>::max();
    if (m_shuffle) {
        m_shuffle = false;
        emit shuffleChanged();
    }
    if (m_repeatMode != RepeatMode::Off) {
        m_repeatMode = RepeatMode::Off;
        emit repeatModeChanged();
    }
    m_sidePanel = QStringLiteral("lyrics");
    emit panelsChanged();
    // the new core starts at its own default volume
    try {
        m_core->setVolume(float(m_volume));
    } catch (const SpotifyError &) {
    }
    queueDidChange();
    syncMediaSession();
}

} // namespace swiftify
