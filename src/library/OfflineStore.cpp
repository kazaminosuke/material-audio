// SPDX-License-Identifier: GPL-3.0-or-later

#include "library/OfflineStore.h"

#include "app/ErrorCenter.h"
#include "app/Settings.h"
#include "core/Async.h"
#include "core/PlaybackCore.h"
#include "spotify/SpotifyError.h"
#include "stats/PlayHistory.h"

#include <QCoroTimer>
#include <QJSEngine>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLocale>
#include <QNetworkInformation>
#include <QPointer>
#include <QSet>

#include <algorithm>

using namespace std::chrono_literals;

namespace swiftify {

namespace {

constexpr qint64 kRecentMs = 14 * 24 * qint64(3'600'000);
/// more than any limit holds are never needed
constexpr qsizetype kMostLiked = 500;

QByteArray compact(const QJsonObject &object)
{
    return QJsonDocument(object).toJson(QJsonDocument::Compact);
}

QJsonObject trackOf(const Song &song)
{
    QJsonObject track {
        {QStringLiteral("id"), song.spotifyId()},
        {QStringLiteral("title"), song.name},
        {QStringLiteral("artist"), song.artists},
        {QStringLiteral("album"), song.albumName},
        {QStringLiteral("durationMs"), song.durationMs},
        {QStringLiteral("podcast"), song.isPodcastEpisode()},
        {QStringLiteral("song"), song.toJson()},
    };
    if (song.artworkUrl.scheme() == QLatin1StringView("https")) {
        track.insert(QStringLiteral("artworkUrl"), song.artworkUrl.toString(QUrl::FullyEncoded));
    }
    return track;
}

QString idOf(const QString &uri)
{
    return uri.section(QLatin1Char(':'), -1);
}

} // namespace

OfflineStore::OfflineStore(PlaybackCore *core, Settings *settings, ErrorCenter *errors, QObject *parent)
    : QObject(parent)
    , m_core(core)
    , m_settings(settings)
    , m_errors(errors)
    , m_pinnedSongs(new SongListModel(this))
    , m_smartSongs(new SongListModel(this))
    , m_queuedSongs(new SongListModel(this))
{
    s_instance = this;
    m_hearing.setSingleShot(true);
    m_hearing.setInterval(3s);
    connect(&m_hearing, &QTimer::timeout, this, &OfflineStore::hear);
    connect(settings, &Settings::offlineChanged, this, [this] {
        configure();
        listeningChanged();
    });
    connect(settings, &Settings::externalLyricsEnabledChanged, this, &OfflineStore::configure);
    connect(settings, &Settings::externalLyricsProvidersChanged, this, &OfflineStore::configure);
    connect(settings, &Settings::externalLyricsSecondaryChanged, this, &OfflineStore::configure);
    connect(settings, &Settings::wordLyricsChanged, this, &OfflineStore::configure);
}

OfflineStore::~OfflineStore()
{
    if (s_instance == this) s_instance = nullptr;
}

OfflineStore *OfflineStore::create(QQmlEngine *, QJSEngine *)
{
    Q_ASSERT(s_instance);
    QJSEngine::setObjectOwnership(s_instance, QJSEngine::CppOwnership);
    return s_instance;
}

void OfflineStore::open(const QString &directory)
{
    m_problem = m_core->openOffline(directory);
    m_available = m_problem.isEmpty();
    emit changed();
    if (!m_available) return;
    configure();
    detach(follow());
}

void OfflineStore::setReady(bool ready)
{
    if (std::exchange(m_ready, ready) == ready) return;
    configure();
    listeningChanged();
}

void OfflineStore::setNetwork(bool online, bool unmetered)
{
    m_online = online;
    m_unmetered = unmetered;
    configure();
}

void OfflineStore::followNetwork()
{
    if (!QNetworkInformation::loadDefaultBackend()) return;
    auto *network = QNetworkInformation::instance();
    const auto look = [this, network] {
        using enum QNetworkInformation::TransportMedium;
        const auto medium = network->transportMedium();
        // a kind no one can tell is taken for a cable, unless it is metered
        const bool unmetered = !network->isMetered() && medium != Cellular && medium != Bluetooth;
        setNetwork(network->reachability() != QNetworkInformation::Reachability::Disconnected, unmetered);
    };
    connect(network, &QNetworkInformation::reachabilityChanged, this, look);
    connect(network, &QNetworkInformation::transportMediumChanged, this, look);
    connect(network, &QNetworkInformation::isMeteredChanged, this, look);
    look();
}

void OfflineStore::setListening(PlayHistory *history, std::function<QList<Song>()> liked)
{
    m_history = history;
    m_liked = std::move(liked);
    connect(history, &PlayHistory::recorded, this, &OfflineStore::listeningChanged);
    listeningChanged();
}

void OfflineStore::listeningChanged()
{
    if (m_available) m_hearing.start();
}

void OfflineStore::configure()
{
    if (!m_available) return;
    QJsonObject config {
        {QStringLiteral("preset"), m_settings->offlineFormat()},
        {QStringLiteral("podcastsSmall"), m_settings->offlinePodcastsSmall()},
        {QStringLiteral("smart"), m_settings->offlineSmart()},
        {QStringLiteral("smartLiked"), m_settings->offlineSmartLiked()},
        {QStringLiteral("smartLimit"), qint64(m_settings->offlineSmartMegabytes()) * 1000 * 1000},
        {QStringLiteral("network"), m_ready && m_online && (m_unmetered || !m_settings->offlineWifiOnly())},
        {QStringLiteral("lyricProviders"), m_settings->externalLyricsEnabled()
             ? QJsonArray::fromStringList(m_settings->activeExternalLyricsProviders()) : QJsonArray()},
        {QStringLiteral("wordLyrics"), m_settings->wordLyrics()},
    };
    if (config == m_config) return;
    m_config = config;
    ask(QStringLiteral("configure"), {{QStringLiteral("config"), config}});
    // the sentence for what the queue waits for depends on it as well
    emit changed();
}

void OfflineStore::hear()
{
    if (!m_available || !m_history || !m_settings->offlineSmart()) return;
    struct Heard {
        const Song *song = nullptr;
        int plays = 0;
        int recent = 0;
        qint64 last = 0;
        bool liked = false;
    };
    QHash<QString, Heard> heard;
    const qint64 lately = QDateTime::currentMSecsSinceEpoch() - kRecentMs;
    for (const PlayRecord &record : m_history->records()) {
        if (!canKeep(record.song) || record.song.isPodcastEpisode()) continue;
        Heard &song = heard[record.song.uri];
        const qint64 at = record.startedAt.toMSecsSinceEpoch();
        ++song.plays;
        if (at >= lately) ++song.recent;
        if (at >= song.last) {
            song.last = at;
            song.song = &record.song;
        }
    }
    // a song tried once is none of these
    heard.removeIf([](const auto &song) { return song->plays < 2; });
    const QList<Song> liked = m_settings->offlineSmartLiked() && m_liked ? m_liked().mid(0, kMostLiked) : QList<Song>();
    for (const Song &song : liked) {
        if (!canKeep(song) || song.isPodcastEpisode()) continue;
        Heard &known = heard[song.uri];
        known.liked = true;
        if (!known.song) known.song = &song;
    }
    QJsonArray songs;
    for (const Heard &song : std::as_const(heard)) {
        if (!song.song) continue;
        QJsonObject track = trackOf(*song.song);
        track.insert(QStringLiteral("plays"), song.plays);
        track.insert(QStringLiteral("recentPlays"), song.recent);
        track.insert(QStringLiteral("lastPlayedAt"), song.last);
        track.insert(QStringLiteral("liked"), song.liked);
        songs.append(track);
    }
    ask(QStringLiteral("heard"), {{QStringLiteral("songs"), songs}});
}

QString OfflineStore::problem() const
{
    if (m_problem.isEmpty()) return {};
    if (m_problem == QLatin1StringView("newer")) {
        return tr("The offline songs were kept by a newer version of the app.");
    }
    if (m_problem == QLatin1StringView("busy")) return tr("Another Material Audio process is using the offline songs.");
    return tr("Songs can't be kept offline here.");
}

QString OfflineStore::waitingFor() const
{
    if (m_waitingFor == QLatin1StringView("service")) return tr("YouTube Music asked for a pause. It goes on by itself.");
    if (m_waitingFor.isEmpty()) return {};
    if (!m_online) return tr("Waiting for a connection");
    if (!m_unmetered && m_settings->offlineWifiOnly()) return tr("Waiting for Wi-Fi");
    return tr("Waiting for YouTube Music");
}

bool OfflineStore::canKeep(const Song &song) const
{
    return m_available && song.isYoutubeMusic();
}

OfflineStore::State OfflineStore::state(const QString &uri) const
{
    if (!uri.startsWith(QLatin1StringView("youtube:track:"))) return None;
    const QString id = idOf(uri);
    if (const auto entry = m_entries.constFind(id); entry != m_entries.cend()) return entry->pinned ? Pinned : Smart;
    const auto job = m_jobs.constFind(id);
    // one kept by itself is no news before it is on its way
    if (job == m_jobs.cend() || (!job->pinned && job->state != Downloading)) return None;
    return job->state;
}

double OfflineStore::progress(const QString &uri) const
{
    const QString id = idOf(uri);
    if (m_entries.contains(id)) return 1;
    const Job job = m_jobs.value(id);
    return job.total > 0 ? std::clamp(double(job.received) / double(job.total), 0.0, 1.0) : 0;
}

QString OfflineStore::details(const QString &uri) const
{
    const QString id = idOf(uri);
    if (const auto entry = m_entries.constFind(id); entry != m_entries.cend()) {
        return entry->format + QStringLiteral(" · ") + QLocale().formattedDataSize(entry->bytes, 1, QLocale::DataSizeSIFormat);
    }
    const auto job = m_jobs.constFind(id);
    if (job == m_jobs.cend()) return {};
    switch (job->state) {
    case Waiting: return tr("Waiting");
    case Paused: return tr("Paused");
    case Downloading: return tr("Downloading");
    case Failed: break;
    default: return {};
    }
    if (job->error == QLatin1StringView("network")) return tr("The connection was lost");
    if (job->error == QLatin1StringView("refused")) return tr("YouTube Music refused it");
    if (job->error == QLatin1StringView("unavailable")) return tr("Not available");
    if (job->error == QLatin1StringView("storage")) return tr("Could not write to the disk");
    return tr("Could not be downloaded");
}

QVariantMap OfflineStore::summary(SongListModel *songs) const
{
    int total = 0, kept = 0, waiting = 0, paused = 0, failed = 0;
    double done = 0;
    QSet<QString> seen;
    const QList<Song> list = songs ? songs->songs() : QList<Song>();
    for (const Song &song : list) {
        if (!canKeep(song) || seen.contains(song.uri)) continue;
        seen.insert(song.uri);
        ++total;
        const QString id = idOf(song.uri);
        if (const auto entry = m_entries.constFind(id); entry != m_entries.cend() && entry->pinned) {
            ++kept;
            done += 1;
        } else if (const auto job = m_jobs.constFind(id); job != m_jobs.cend() && job->pinned) {
            if (job->state == Paused) ++paused;
            else if (job->state == Failed) ++failed;
            else ++waiting;
            done += progress(song.uri);
        }
    }
    return {
        {QStringLiteral("total"), total},
        {QStringLiteral("kept"), kept},
        {QStringLiteral("waiting"), waiting},
        {QStringLiteral("paused"), paused},
        {QStringLiteral("failed"), failed},
        {QStringLiteral("progress"), total > 0 ? done / total : 0.0},
    };
}

void OfflineStore::save(const Song &song)
{
    if (canKeep(song)) ask(QStringLiteral("save"), {{QStringLiteral("songs"), QJsonArray {trackOf(song)}}});
}

void OfflineStore::saveAll(SongListModel *songs)
{
    if (!songs) return;
    QJsonArray tracks;
    QSet<QString> seen;
    for (const Song &song : songs->songs()) {
        const auto entry = m_entries.constFind(idOf(song.uri));
        if (!canKeep(song) || !song.isPlayable || seen.contains(song.uri)
            || (entry != m_entries.cend() && entry->pinned)) continue;
        seen.insert(song.uri);
        tracks.append(trackOf(song));
    }
    if (!tracks.isEmpty()) ask(QStringLiteral("save"), {{QStringLiteral("songs"), tracks}});
}

void OfflineStore::remove(const Song &song)
{
    if (canKeep(song)) ask(QStringLiteral("remove"), {{QStringLiteral("ids"), QJsonArray {song.spotifyId()}}});
}

void OfflineStore::askAbout(const QString &operation, SongListModel *songs)
{
    if (!songs) {
        ask(operation);
        return;
    }
    QJsonArray ids;
    for (const Song &song : songs->songs()) {
        const QString id = idOf(song.uri);
        if (canKeep(song) && (m_entries.contains(id) || m_jobs.contains(id))) ids.append(id);
    }
    if (!ids.isEmpty()) ask(operation, {{QStringLiteral("ids"), ids}});
}

void OfflineStore::removeAll(SongListModel *songs)
{
    if (songs) askAbout(QStringLiteral("remove"), songs);
}

void OfflineStore::pause(SongListModel *songs) { askAbout(QStringLiteral("pause"), songs); }
void OfflineStore::resume(SongListModel *songs) { askAbout(QStringLiteral("resume"), songs); }
void OfflineStore::cancel(SongListModel *songs) { askAbout(QStringLiteral("cancel"), songs); }
void OfflineStore::clearSmart() { ask(QStringLiteral("clearSmart")); }
void OfflineStore::clearAll() { ask(QStringLiteral("clearAll")); }

void OfflineStore::ask(const QString &operation, QJsonObject request)
{
    if (!m_available) return;
    request.insert(QStringLiteral("operation"), operation);
    detach(run(compact(request)));
}

QCoro::Task<> OfflineStore::run(QByteArray request)
{
    const QPointer<OfflineStore> owner(this);
    try {
        co_await m_core->offlineRequest(std::move(request));
    } catch (const Cancelled &) {
    } catch (const SpotifyError &error) {
        if (!owner || !m_errors) co_return;
        m_errors->show(error.message() == QLatin1StringView("storage")
                           ? tr("The offline songs could not be written to the disk.")
                           : tr("The offline songs could not be changed."));
    }
}

QCoro::Task<> OfflineStore::follow()
{
    const QPointer<OfflineStore> owner(this);
    qint64 seen = 0;
    int cancelled = 0;
    while (owner) {
        const quint64 generation = m_core->generation();
        bool again = false;
        try {
            const QByteArray reply = co_await m_core->offlineRequest(
                compact({{QStringLiteral("operation"), QStringLiteral("watch")}, {QStringLiteral("revision"), seen}}));
            if (!owner) co_return;
            const QJsonObject status = QJsonDocument::fromJson(reply).object();
            const qint64 revision = status.value(QLatin1StringView("revision")).toInteger(-1);
            if (revision < 0) co_return;
            seen = revision;
            cancelled = 0;
            if (status.value(QLatin1StringView("listRevision")).toInteger() != m_listRevision) {
                const QByteArray list = co_await m_core->offlineRequest(
                    compact({{QStringLiteral("operation"), QStringLiteral("list")}}));
                if (!owner) co_return;
                takeList(QJsonDocument::fromJson(list).object());
            }
            takeStatus(status);
        } catch (const Cancelled &) {
            again = true;
        } catch (const SpotifyError &) {
            co_return;
        }
        if (!owner) co_return;
        if (again) {
            // the core was replaced by a fresh one, which knows nothing yet
            if (++cancelled > 10) co_return;
            co_await QCoro::sleepFor(300ms);
            if (!owner) co_return;
            if (m_core->generation() != generation) {
                m_config = {};
                configure();
                listeningChanged();
            }
            seen = 0;
            m_listRevision = -1;
        }
    }
}

Song OfflineStore::songOf(const QString &id, const QJsonObject &json)
{
    if (const auto known = m_songs.constFind(id); known != m_songs.cend()) return *known;
    Song song = Song::fromJson(json);
    if (!song.isValid()) return song;
    m_songs.insert(id, song);
    return song;
}

void OfflineStore::takeList(const QJsonObject &list)
{
    m_listRevision = list.value(QLatin1StringView("listRevision")).toInteger();
    m_listTaken = true;
    QHash<QString, Entry> entries;
    QHash<QUrl, QString> covers;
    struct Dated {
        qint64 at;
        Song song;
    };
    QList<Dated> pinned, smart;
    QSet<QString> present;
    const QJsonArray rows = list.value(QLatin1StringView("entries")).toArray();
    for (const QJsonValue &value : rows) {
        const QJsonObject row = value.toObject();
        const QString id = row.value(QLatin1StringView("id")).toString();
        const Song song = songOf(id, row.value(QLatin1StringView("song")).toObject());
        if (!song.isValid()) continue;
        present.insert(id);
        Entry entry {song, row.value(QLatin1StringView("pinned")).toBool(),
                     row.value(QLatin1StringView("bytes")).toInteger(),
                     row.value(QLatin1StringView("codec")).toString() + QLatin1Char(' ')
                         + tr("%1 kbps").arg(qRound(row.value(QLatin1StringView("bitrate")).toDouble() / 1000))};
        (entry.pinned ? pinned : smart).append({row.value(QLatin1StringView("savedAt")).toInteger(), song});
        entries.insert(id, entry);
        const QString cover = row.value(QLatin1StringView("artworkPath")).toString();
        const QUrl url(row.value(QLatin1StringView("artworkUrl")).toString());
        if (!cover.isEmpty() && url.isValid()) covers.insert(url, cover);
    }
    QList<Song> queued;
    const QJsonArray jobs = list.value(QLatin1StringView("jobs")).toArray();
    for (const QJsonValue &value : jobs) {
        const QJsonObject row = value.toObject();
        const QString id = row.value(QLatin1StringView("id")).toString();
        const Song song = songOf(id, row.value(QLatin1StringView("song")).toObject());
        if (!song.isValid()) continue;
        present.insert(id);
        if (row.value(QLatin1StringView("pinned")).toBool()) queued.append(song);
    }
    m_songs.removeIf([&present](const auto &song) { return !present.contains(song.key()); });
    m_entries = std::move(entries);
    const auto newest = [](QList<Dated> &songs) {
        std::stable_sort(songs.begin(), songs.end(), [](const Dated &a, const Dated &b) { return a.at > b.at; });
        QList<Song> sorted;
        sorted.reserve(songs.size());
        for (const Dated &song : std::as_const(songs)) sorted.append(song.song);
        return sorted;
    };
    m_pinnedSongs->setSongs(newest(pinned));
    m_smartSongs->setSongs(newest(smart));
    m_queuedSongs->setSongs(queued);
    if (covers != m_covers) {
        m_covers = std::move(covers);
        emit coversChanged();
    }
}

void OfflineStore::takeStatus(const QJsonObject &status)
{
    static const QHash<QString, State> states {
        {QStringLiteral("waiting"), Waiting}, {QStringLiteral("running"), Downloading},
        {QStringLiteral("paused"), Paused},   {QStringLiteral("failed"), Failed},
    };
    QHash<QString, Job> jobs;
    const QJsonArray rows = status.value(QLatin1StringView("jobs")).toArray();
    for (const QJsonValue &value : rows) {
        const QJsonObject row = value.toObject();
        jobs.insert(row.value(QLatin1StringView("id")).toString(),
                    {states.value(row.value(QLatin1StringView("state")).toString(), Waiting),
                     row.value(QLatin1StringView("pinned")).toBool(), row.value(QLatin1StringView("error")).toString(),
                     row.value(QLatin1StringView("received")).toInteger(), row.value(QLatin1StringView("total")).toInteger()});
    }
    // a download that only came further is no change to all that shows them
    const auto sameJob = [](const Job &a, const Job &b) {
        return a.state == b.state && a.pinned == b.pinned && a.error == b.error;
    };
    const QString waitingFor = status.value(QLatin1StringView("waitingFor")).toString();
    bool same = !std::exchange(m_listTaken, false) && waitingFor == m_waitingFor && jobs.size() == m_jobs.size();
    for (auto job = jobs.cbegin(); same && job != jobs.cend(); ++job) {
        const auto before = m_jobs.constFind(job.key());
        same = before != m_jobs.cend() && sameJob(*before, *job);
    }
    m_jobs = std::move(jobs);
    m_waitingFor = waitingFor;
    const auto bytes = [&status](QLatin1StringView which) {
        return status.value(which).toObject().value(QLatin1StringView("bytes")).toInteger();
    };
    m_pinnedBytes = bytes(QLatin1StringView("pinned"));
    m_smartBytes = bytes(QLatin1StringView("smart"));
    ++m_progressRevision;
    emit progressed();
    if (same) return;
    ++m_revision;
    emit changed();
}

} // namespace swiftify
