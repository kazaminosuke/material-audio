// SPDX-License-Identifier: GPL-3.0-or-later

#include "library/LibraryStore.h"

#include "app/Settings.h"
#include "playback/PlaybackController.h"

#include <QJsonArray>
#include <QRandomGenerator>
#include <QTimer>

#include <algorithm>
#include <utility>

namespace swiftify {
namespace {

constexpr int batchSize = 6;
constexpr int lowWater = 2;

QString artistKey(const Song &song)
{
    return song.artistItems.isEmpty() ? song.artists.simplified().toCaseFolded()
                                      : song.artistItems.first().name.simplified().toCaseFolded();
}

} // namespace

void LibraryStore::queueAutoplayCheck()
{
    if (m_autoplayCheckQueued || !m_settings->youtubeAutoplay()) return;
    // Transport, queue and sleep-timer changes can arrive in the same turn.
    // Wait for a consistent state instead of changing the queue from a setter.
    m_autoplayCheckQueued = true;
    QTimer::singleShot(0, this, [this] {
        m_autoplayCheckQueued = false;
        checkAutoplay();
    });
}

bool LibraryStore::canRefillAutoplay() const
{
    const auto *player = m_attachedPlayer.data();
    if (!player || !m_settings->youtubeAutoplay() || !player->currentSong().isYoutubeMusic()
        || player->isRadioQueue() || m_radioLoad.isRunning() || player->isSleepTimerRunning()
        || player->isLoopActive() || player->repeatMode() != PlaybackController::RepeatMode::Off
        || player->currentQueueIndex() < 0) return false;

    const auto &upcoming = player->upNext()->songs();
    return std::count_if(upcoming.cbegin(), upcoming.cend(), [](const Song &item) { return item.isPlayable; })
        <= lowWater;
}

void LibraryStore::checkAutoplay()
{
    if (!m_attachedPlayer) return;
    const auto revision = m_attachedPlayer->queueRevision();
    if (m_autoplay.revision != revision) {
        m_autoplayLoad.cancel();
        m_autoplay = {};
        m_autoplay.revision = revision;
    }
    if (!canRefillAutoplay()) {
        if (m_autoplayLoad.isRunning()) {
            m_autoplayLoad.cancel();
            m_autoplay.lastAttempt = 0;
        }
        return;
    }
    if (!m_attachedPlayer->isPlaying() || m_autoplayLoad.isRunning() || m_loadingHome) return;
    const quint64 instance = m_attachedPlayer->currentSong().instanceId;
    if (instance == m_autoplay.lastAttempt) return;
    // Search can be the first page after session restoration. Allow a single
    // signed-in liked page even without Home. Guests wait for real candidates.
    if (!m_hasLoadedHome && m_autoplay.pool.isEmpty() && !m_recommendedSongs->count()
        && !m_likedSongs->count() && !m_savedSongs->count() && !m_recentlyPlayed->count()
        && !m_playHistory->count() && nextAutoplaySource().isEmpty()) return;
    m_autoplay.lastAttempt = instance;
    detach(loadAutoplay(revision, m_autoplayLoad.renew()));
}

QList<Song> LibraryStore::chooseAutoplaySongs() const
{
    QSet<QString> blocked(m_autoplay.recent.cbegin(), m_autoplay.recent.cend());
    const auto &queue = m_attachedPlayer->activeQueue();
    for (const auto &song : queue) blocked.insert(song.uri);

    const auto &history = m_playHistory->count() > 0 ? m_playHistory->songs() : m_recentlyPlayed->songs();
    const bool useHistory = !m_settings->historyPaused();
    if (useHistory) {
        for (int i = 0; i < 12 && i < history.size(); ++i) blocked.insert(history.at(i).uri);
    }

    QList<Song> pool;
    const auto add = [&](const QList<Song> &songs) {
        // Consider a different window of a very large library with each batch.
        const qsizetype start = songs.size() > 128 ? QRandomGenerator::global()->bounded(int(songs.size())) : 0;
        for (int i = 0; i < 128 && i < songs.size(); ++i) {
            const auto &song = songs.at((start + i) % songs.size());
            if (!song.isYoutubeMusic() || !song.isPlayable || song.spotifyId().size() != 11
                || blocked.contains(song.uri) || m_dislikedUris.contains(song.uri)) continue;
            blocked.insert(song.uri);
            pool.append(song);
        }
    };
    add(m_recommendedSongs->songs());
    add(m_autoplay.pool);
    add(m_likedSongs->songs());
    add(m_savedSongs->songs());
    if (useHistory) add(history);
    std::shuffle(pool.begin(), pool.end(), *QRandomGenerator::global());

    QList<Song> chosen;
    QHash<QString, int> counts;
    QString lastArtist = artistKey(queue.last());
    while (!pool.isEmpty() && chosen.size() < batchSize) {
        // Prefer new artists, then allow a second song. Avoid adjacent songs
        // by the same artist whenever there is a choice.
        qsizetype best = -1;
        int bestScore = 100;
        for (qsizetype i = 0; i < pool.size(); ++i) {
            const QString key = artistKey(pool.at(i));
            const int count = counts.value(key);
            if (count >= 2) continue;
            const int score = count + (key == lastArtist ? 2 : 0);
            if (score < bestScore) {
                best = i;
                bestScore = score;
                if (score == 0) break;
            }
        }
        if (best < 0) break;
        Song song = pool.takeAt(best).freshInstance();
        song.playlistItemId.clear();
        song.historyToken.clear();
        lastArtist = artistKey(song);
        ++counts[lastArtist];
        chosen.append(std::move(song));
    }
    return chosen;
}

QJsonObject LibraryStore::nextAutoplaySource()
{
    // Read ordinary collections only. Never request a station, an RD mix or
    // a track-seeded radio. Do not advance or refresh the visible Home feed.
    if (m_autoplay.sources.size() >= 32) return {};
    for (const Playlist &playlist : m_recommendedPlaylists->items()) {
        if (playlist.id.isEmpty() || playlist.id.startsWith(QLatin1StringView("RD"))
            || m_autoplay.sources.contains(QStringLiteral("youtube:playlist:") + playlist.id)) continue;
        return {{QStringLiteral("operation"), QStringLiteral("playlist")}, {QStringLiteral("id"), playlist.id}};
    }
    if (m_youtubeSignedIn && !m_hasLoadedLikedSongs && !m_loadingSavedSongs
        && !m_autoplay.sources.contains(QStringLiteral("youtube:liked:"))) {
        return {{QStringLiteral("operation"), QStringLiteral("liked")}};
    }
    for (const Album &album : m_recommendedAlbums->items()) {
        if (album.id.isEmpty() || m_autoplay.sources.contains(QStringLiteral("youtube:album:") + album.id)) continue;
        return {{QStringLiteral("operation"), QStringLiteral("album")}, {QStringLiteral("id"), album.id}};
    }
    return {};
}

QCoro::Task<> LibraryStore::loadAutoplay(quint64 revision, CancelToken token)
{
    const QPointer<LibraryStore> owner(this);
    const auto player = m_attachedPlayer;
    bool fetchingLikes = false;
    try {
        QList<Song> tracks = chooseAutoplaySongs();
        // Use what is already in memory first. At most two empty pages per
        // playing occurrence; a transport failure waits for another song.
        for (int page = 0; tracks.isEmpty() && page < 2 && m_autoplay.failures < 3; ++page) {
            const QJsonObject request = nextAutoplaySource();
            if (request.isEmpty()) break;
            fetchingLikes = request.value(QStringLiteral("operation")).toString() == QLatin1StringView("liked");
            const QJsonObject result = co_await youtubePage(request, token);
            if (!owner || !player || player->queueRevision() != revision || !canRefillAutoplay())
                throw Cancelled();
            m_autoplay.sources.insert(QStringLiteral("youtube:") + request.value(QStringLiteral("operation")).toString()
                                      + u':' + request.value(QStringLiteral("id")).toString());
            const auto rows = result.value(QStringLiteral("items")).toArray();
            QJsonArray bounded;
            for (int i = 0; i < rows.size() && i < 128; ++i) bounded.append(rows.at(i));
            const auto more = youtubeSongs(bounded);
            throwIfCancelled(token);
            m_autoplay.pool.append(more);
            if (m_autoplay.pool.size() > 256) m_autoplay.pool.remove(0, m_autoplay.pool.size() - 256);
            m_autoplay.failures = 0;
            tracks = chooseAutoplaySongs();
        }
        if (!tracks.isEmpty() && canRefillAutoplay() && (player->isPlaying() || player->awaitingQueueExtension())) {
            for (const Song &item : std::as_const(tracks)) m_autoplay.recent.append(item.uri);
            while (m_autoplay.recent.size() > 48) m_autoplay.recent.removeFirst();
            player->appendQueueTracks(revision, tracks);
        }
    } catch (const Cancelled &) {
    } catch (const SpotifyError &) {
        if (owner && !isCancelled(token)) {
            ++m_autoplay.failures;
            if (fetchingLikes) m_autoplay.sources.insert(QStringLiteral("youtube:liked:"));
        }
    }
    if (owner && !isCancelled(token)) {
        m_autoplayLoad.finish(token);
        if (player && player->currentSong().instanceId != m_autoplay.lastAttempt) queueAutoplayCheck();
    }
}

} // namespace swiftify
