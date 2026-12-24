// SPDX-License-Identifier: GPL-3.0-or-later
#ifdef SWIFTIFY_YOUTUBE_HAS_SECRET_STORE
#include <libsecret/secret.h>
#endif
#include "stats/LastFm.h"

#include "app/Settings.h"
#include "core/RustCore.h"
#include "playback/PlaybackController.h"
#include "stats/HistoryPause.h"

#include <QCoro/QCoroFuture>
#include <QCoro/QCoroTimer>
#include <QCoreApplication>
#include <QDesktopServices>
#include <QElapsedTimer>
#include <QJSEngine>
#include <QJsonDocument>
#include <QtConcurrentRun>

#include <algorithm>
#include <chrono>
#include <cstring>
#include <memory>
#include <utility>

using namespace Qt::StringLiterals;

namespace swiftify {

namespace {

LastFm *s_instance = nullptr;

const auto kSavedKey = u"lastfmSaved"_s;
const auto kScrobblingKey = u"lastfmScrobbling"_s;

/// Last.fm's rules
constexpr qint64 kShortestMs = 30'000;
constexpr qint64 kMostNeededMs = 240'000;
/// a song skipped sooner is not announced
constexpr qint64 kSettledMs = 2'000;
/// how often last.fm is asked whether the person has allowed it, and how long
constexpr auto kPoll = std::chrono::seconds(5);
constexpr int kMostPolls = 15 * 60 / 5;
constexpr qsizetype kMostSecret = 4096;

const QStringList kPeriods {u"7day"_s, u"1month"_s, u"3month"_s, u"6month"_s, u"12month"_s, u"overall"_s};

ScrobbleTracker::Clock monotonic()
{
    auto timer = std::make_shared<QElapsedTimer>();
    timer->start();
    return [timer] { return timer->elapsed(); };
}

} // namespace

// --- what counts ----------------------------------------------------------------------

ScrobbleTracker::ScrobbleTracker(QObject *parent, Clock clock)
    : QObject(parent), m_clock(clock ? std::move(clock) : monotonic())
{
    m_timer.setSingleShot(true);
    connect(&m_timer, &QTimer::timeout, this, &ScrobbleTracker::check);
}

qint64 ScrobbleTracker::neededMs(qint64 durationMs)
{
    return durationMs > kShortestMs ? std::min(durationMs / 2, kMostNeededMs) : -1;
}

qint64 ScrobbleTracker::heardMs() const
{
    return m_heardMs + (m_since >= 0 ? now() - m_since : 0);
}

void ScrobbleTracker::setEnabled(bool enabled)
{
    if (m_enabled == enabled) return;
    observe({}, 0, false);
    m_enabled = enabled;
}

void ScrobbleTracker::observe(const Song &song, int durationMs, bool playing)
{
    if (!m_enabled) return;
    // the same occurrence keeps counting; a new one, even of the same track
    // played again, is a play of its own
    if (!song.isSameInstance(m_song) || song.uri != m_song.uri) {
        check();
        m_song = song;
        m_startedAt = {};
        m_heardMs = 0;
        m_since = -1;
        m_told = m_counted = false;
    }
    m_durationMs = durationMs;
    if (!m_song.isValid()) playing = false;
    if (playing && m_since < 0) {
        m_since = now();
        if (!m_startedAt.isValid()) m_startedAt = QDateTime::currentDateTimeUtc();
    } else if (!playing && m_since >= 0) {
        m_heardMs = heardMs();
        m_since = -1;
    }
    check();
}

void ScrobbleTracker::check()
{
    if (!m_enabled || !m_song.isValid()) {
        m_timer.stop();
        return;
    }
    const qint64 heard = heardMs();
    if (!m_told && heard >= kSettledMs) {
        m_told = true;
        emit started(m_song, m_durationMs);
    }
    const qint64 needed = neededMs(m_durationMs);
    if (!m_counted && needed >= 0 && heard >= needed) {
        m_counted = true;
        emit counted(m_song, m_durationMs, m_startedAt);
    }
    arm();
}

void ScrobbleTracker::arm()
{
    qint64 next = -1;
    if (m_since >= 0) {
        const qint64 needed = m_counted ? -1 : neededMs(m_durationMs);
        if (!m_told) next = kSettledMs;
        if (needed >= 0) next = next < 0 ? needed : std::min(next, needed);
    }
    if (next < 0) m_timer.stop();
    else m_timer.start(int(std::max<qint64>(1, next - heardMs())));
}

// --- the account ----------------------------------------------------------------------

LastFm::LastFm(RustCore *core, PlaybackController *player, Settings *settings, HistoryPause *pause,
               const QString &folder, QObject *parent)
    : QObject(parent)
    , m_send([core = QPointer(core)](QByteArray json) -> QCoro::Task<QByteArray> {
        if (!core) throw Cancelled();
        co_return co_await core->lastfmRequest(std::move(json));
    })
    , m_vault(systemVault())
    , m_core(core)
    , m_player(player)
    , m_pause(pause)
    , m_settings(settings)
    , m_folder(folder)
{
    setUp();
    connect(this, &LastFm::approvalPage, this, [](const QUrl &page) { QDesktopServices::openUrl(page); });
    connect(m_player, &PlaybackController::currentSongChanged, this, &LastFm::follow);
    connect(m_player, &PlaybackController::playingChanged, this, &LastFm::follow);
    connect(m_player, &PlaybackController::durationChanged, this, &LastFm::follow);
    connect(m_pause, &HistoryPause::changed, this, &LastFm::updateTracking);
}

LastFm::LastFm(Send send, Vault vault, Settings *settings, const QString &folder, QObject *parent)
    : QObject(parent), m_send(std::move(send)), m_vault(std::move(vault)), m_settings(settings), m_folder(folder)
{
    setUp();
}

LastFm::~LastFm()
{
    if (s_instance == this) s_instance = nullptr;
}

LastFm *LastFm::create(QQmlEngine *, QJSEngine *)
{
    QJSEngine::setObjectOwnership(s_instance, QJSEngine::CppOwnership);
    return s_instance;
}

void LastFm::setUp()
{
    s_instance = this;
    m_retry.setSingleShot(true);
    connect(&m_retry, &QTimer::timeout, this, &LastFm::sendPending);
    connect(&m_tracker, &ScrobbleTracker::started, this, [this](const Song &song, int durationMs) {
        auto request = described(song, durationMs);
        request.insert("operation"_L1, "nowPlaying"_L1);
        detach(sendSong(std::move(request)));
    });
    connect(&m_tracker, &ScrobbleTracker::counted, this,
            [this](const Song &song, int durationMs, const QDateTime &startedAt) {
        auto request = described(song, durationMs);
        request.insert("operation"_L1, "scrobble"_L1);
        request.insert("timestamp"_L1, startedAt.toSecsSinceEpoch());
        detach(sendSong(std::move(request)));
    });
}

QJsonObject LastFm::described(const Song &song, int durationMs)
{
    // Last.fm knows a song by one artist: the first, where they are told apart
    const QString first = song.primaryArtist().name.trimmed();
    return {{u"artist"_s, first.isEmpty() ? song.artists.trimmed() : first},
            {u"track"_s, song.name.trimmed()},
            {u"album"_s, song.albumName.trimmed()},
            {u"duration"_s, durationMs / 1000}};
}

void LastFm::follow()
{
    if (!m_player) return;
    Song song = m_player->hasSong() ? m_player->currentSong() : Song {};
    // A file without tags has no artist to go by, and its name is not one.
    const QString artist = described(song, 0).value("artist"_L1).toString();
    if (!(song.isYoutubeMusic() || song.isLocalFile()) || artist.isEmpty() || artist == "Unknown Artist"_L1
        || song.name.trimmed().isEmpty()) song = {};
    m_tracker.observe(song, song.durationMs > 0 ? song.durationMs : m_player->durationMs(), m_player->isPlaying());
}

bool LastFm::scrobbling() const
{
    return m_settings->value(kScrobblingKey, true).toBool();
}

void LastFm::setScrobbling(bool on)
{
    if (on == scrobbling()) return;
    m_settings->setValue(kScrobblingKey, on);
    updateTracking();
    emit changed();
}

void LastFm::updateTracking()
{
    // A session Last.fm no longer takes still keeps its plays: they are sent
    // when the same account is back.
    m_tracker.setEnabled(connected() && scrobbling() && !(m_pause && m_pause->isPaused()));
    follow();
}

// --- talking to the core --------------------------------------------------------------

QCoro::Task<QJsonObject> LastFm::run(QJsonObject request)
{
    const QPointer<LastFm> self(this);
    if (!m_given || (m_core && m_core->generation() != m_generation)) {
        co_await configure();
        if (!self) throw Cancelled();
    }
    const auto answer = co_await m_send(QJsonDocument(request).toJson(QJsonDocument::Compact));
    co_return QJsonDocument::fromJson(answer).object();
}

QCoro::Task<> LastFm::configure()
{
    return give(m_key, m_secret, m_name, m_session);
}

QCoro::Task<> LastFm::give(QString key, QString secret, QString name, QString session)
{
    const QPointer<LastFm> self(this);
    const QJsonObject request {{u"operation"_s, u"configure"_s}, {u"apiKey"_s, key}, {u"secret"_s, secret},
                               {u"name"_s, name}, {u"sessionKey"_s, session}, {u"directory"_s, m_folder}};
    const auto generation = m_core ? m_core->generation() : 0;
    QByteArray json = QJsonDocument(request).toJson(QJsonDocument::Compact);
    const auto answer = co_await m_send(json);
    json.fill('\0');
    if (!self) co_return;
    m_generation = generation;
    m_given = true;
    m_pending = QJsonDocument::fromJson(answer).object().value("pending"_L1).toInt();
}

void LastFm::failed(const QString &code)
{
    if (code == "invalidSession"_L1) m_revoked = true;
    m_problem = code;
    emit changed();
}

void LastFm::took(const QJsonObject &answer)
{
    m_pending = answer.value("pending"_L1).toInt();
    const QString problem = answer.value("problem"_L1).toString();
    if (problem == "invalidSession"_L1) m_revoked = true;
    // Being offline for a while is no problem to show: the plays wait.
    m_problem = problem == "invalidSession"_L1 || problem == "invalidKey"_L1 ? problem : QString();
    if (const auto wait = answer.value("retryAfter"_L1).toInteger(); wait > 0) {
        m_retry.start(int(std::min<qint64>(wait, 24 * 3600) * 1000));
    } else {
        m_retry.stop();
    }
    emit changed();
}

QCoro::Task<> LastFm::sendSong(QJsonObject request)
{
    const QPointer<LastFm> self(this);
    const int turn = m_turn;
    const bool scrobble = request.value("operation"_L1).toString() == "scrobble"_L1;
    QString problem;
    QJsonObject answer;
    try {
        answer = co_await run(std::move(request));
    } catch (const SpotifyError &error) {
        problem = QString::fromUtf8(error.what());
    } catch (const std::exception &) {
        co_return;
    }
    if (!self || turn != m_turn) co_return;
    if (scrobble && problem.isEmpty()) took(answer);
    else if (problem == "invalidSession"_L1 || problem == "invalidKey"_L1) failed(problem);
}

void LastFm::sendPending()
{
    if (!connected()) return;
    detach([](QPointer<LastFm> self) -> QCoro::Task<> {
        const int turn = self->m_turn;
        try {
            const auto answer = co_await self->run({{u"operation"_s, u"flush"_s}});
            if (self && turn == self->m_turn) self->took(answer);
        } catch (const std::exception &) {
        }
    }(this));
}

// --- keys and signing in ----------------------------------------------------------------

void LastFm::restore()
{
    if (available() && m_settings->value(kSavedKey, false).toBool()) detach(load());
}

QCoro::Task<> LastFm::load()
{
    const QPointer<LastFm> self(this);
    m_busy = true;
    emit changed();
    auto kept = co_await m_vault.read();
    if (!self) co_return;
    m_busy = false;
    const auto object = QJsonDocument::fromJson(kept.data).object();
    kept.data.fill('\0');
    if (!kept.ok) {
        failed(u"keyring"_s);
        co_return;
    }
    m_key = object.value("apiKey"_L1).toString();
    m_secret = object.value("secret"_L1).toString();
    m_name = object.value("name"_L1).toString();
    m_session = object.value("sessionKey"_L1).toString();
    m_given = false;
    updateTracking();
    emit changed();
    sendPending();
}

QCoro::Task<> LastFm::keep()
{
    const QPointer<LastFm> self(this);
    if (!m_vault.write) co_return;
    QByteArray json;
    if (configured()) {
        json = QJsonDocument(QJsonObject {{u"apiKey"_s, m_key}, {u"secret"_s, m_secret}, {u"name"_s, m_name},
                                          {u"sessionKey"_s, m_session}}).toJson(QJsonDocument::Compact);
        m_settings->setValue(kSavedKey, true);
    }
    const bool forgetting = json.isEmpty();
    const bool written = co_await m_vault.write(json);
    json.fill('\0');
    if (!self) co_return;
    // It works until the app closes, but the person has to know.
    if (!written) failed(u"keyring"_s);
    else if (forgetting && !configured()) m_settings->setValue(kSavedKey, false);
}

void LastFm::saveKeys(const QString &key, const QString &secret)
{
    const QString newKey = key.trimmed();
    const QString newSecret = secret.trimmed();
    if (!available() || m_busy || newKey.isEmpty() || newSecret.isEmpty()
        || (newKey == m_key && newSecret == m_secret)) return;
    m_busy = true;
    m_problem.clear();
    emit changed();
    detach([](QPointer<LastFm> self, QString key, QString secret) -> QCoro::Task<> {
        const int turn = self->m_turn;
        QString problem;
        try {
            // What the core will not take leaves everything as it was.
            co_await self->give(key, secret, {}, {});
        } catch (const SpotifyError &error) {
            problem = QString::fromUtf8(error.what());
        } catch (const std::exception &) {
            problem = u"service"_s;
        }
        if (!self) co_return;
        self->m_busy = false;
        if (!problem.isEmpty()) {
            self->failed(problem);
            co_return;
        }
        if (turn == self->m_turn) {
            self->forget(false);
            self->m_key = key;
            self->m_secret = secret;
            emit self->changed();
            co_await self->keep();
        } else {
            emit self->changed();
        }
    }(this, newKey, newSecret));
}

void LastFm::connectAccount()
{
    if (!configured() || m_connecting || m_busy) return;
    detach(askForAccount());
}

void LastFm::cancelConnect()
{
    if (!m_connecting) return;
    ++m_turn;
    m_connecting = false;
    emit changed();
}

QCoro::Task<> LastFm::askForAccount()
{
    const QPointer<LastFm> self(this);
    const int turn = ++m_turn;
    m_connecting = true;
    m_problem.clear();
    emit changed();
    QString problem;
    QJsonObject session;
    try {
        const auto asked = co_await run({{u"operation"_s, u"token"_s}});
        if (!self || turn != m_turn) co_return;
        const QString token = asked.value("token"_L1).toString();
        emit approvalPage(QUrl(asked.value("url"_L1).toString()));
        problem = u"tokenExpired"_s;
        for (int poll = 0; poll < kMostPolls && session.isEmpty(); ++poll) {
            co_await QCoro::sleepFor(m_core ? kPoll : std::chrono::seconds(0));
            if (!self || turn != m_turn) co_return;
            QString answer;
            try {
                session = co_await run({{u"operation"_s, u"session"_s}, {u"token"_s, token}});
            } catch (const SpotifyError &error) {
                answer = QString::fromUtf8(error.what());
            }
            if (!self || turn != m_turn) co_return;
            // not allowed yet, or not reached just now
            if (answer.isEmpty() || answer == "notAuthorized"_L1 || answer == "network"_L1 || answer == "service"_L1
                || answer == "rateLimited"_L1) continue;
            problem = answer;
            break;
        }
    } catch (const SpotifyError &error) {
        problem = QString::fromUtf8(error.what());
    } catch (const std::exception &) {
        co_return;
    }
    if (!self || turn != m_turn) co_return;
    m_connecting = false;
    if (session.isEmpty()) {
        failed(problem);
        co_return;
    }
    m_name = session.value("name"_L1).toString();
    m_session = session.value("sessionKey"_L1).toString();
    m_revoked = false;
    m_given = false;
    m_problem.clear();
    m_stats.clear();
    updateTracking();
    emit changed();
    emit statsChanged();
    sendPending();
    co_await keep();
}

void LastFm::forget(bool keys)
{
    ++m_turn;
    ++m_statsTurn;
    m_connecting = false;
    m_revoked = false;
    m_session.clear();
    m_name.clear();
    if (keys) {
        m_key.clear();
        m_secret.clear();
    }
    m_given = false;
    m_pending = 0;
    m_problem.clear();
    m_retry.stop();
    m_stats.clear();
    m_statsLoading = false;
    m_statsProblem.clear();
    updateTracking();
    emit statsChanged();
}

void LastFm::disconnectAccount(bool keys)
{
    if (!configured()) return;
    forget(keys);
    emit changed();
    detach([](QPointer<LastFm> self) -> QCoro::Task<> {
        try {
            // straight to the core: there is nothing to configure it with
            co_await self->m_send(QJsonDocument(QJsonObject {{u"operation"_s, u"disconnect"_s},
                                                              {u"directory"_s, self->m_folder}}).toJson());
        } catch (const std::exception &) {
        }
        if (self) co_await self->keep();
    }(this));
}

QString LastFm::explained(const QString &code)
{
    if (code.isEmpty()) return {};
    if (code == "keyring"_L1) return tr("Could not access the system keyring. Unlock it and try again.");
    if (code == "invalidKey"_L1) return tr("Last.fm did not accept the API key or shared secret. Check both.");
    if (code == "invalidSession"_L1) return tr("Last.fm no longer accepts this sign-in. Connect again. Plays are kept until then.");
    if (code == "tokenExpired"_L1) return tr("It was not allowed on last.fm in time. Try again.");
    if (code == "rateLimited"_L1) return tr("Last.fm asks to wait a while. Try again later.");
    if (code == "private"_L1) return tr("This is hidden by your privacy settings on Last.fm.");
    if (code == "network"_L1) return tr("Could not reach Last.fm. Check your connection.");
    return tr("Last.fm is not working right now. Try again later.");
}

// --- statistics -------------------------------------------------------------------------

void LastFm::setPeriod(const QString &period)
{
    if (period == m_period || !kPeriods.contains(period)) return;
    m_period = period;
    emit statsChanged();
    loadStats();
}

void LastFm::loadStats(bool fresh)
{
    if (connected()) detach(fetchStats(fresh));
}

QCoro::Task<> LastFm::fetchStats(bool fresh)
{
    const QPointer<LastFm> self(this);
    const int turn = ++m_statsTurn;
    m_statsLoading = true;
    m_statsProblem.clear();
    emit statsChanged();
    QString problem;
    QJsonObject answer;
    try {
        answer = co_await run({{u"operation"_s, u"stats"_s}, {u"period"_s, m_period}, {u"fresh"_s, fresh}});
    } catch (const SpotifyError &error) {
        problem = QString::fromUtf8(error.what());
    } catch (const std::exception &) {
        co_return;
    }
    if (!self || turn != m_statsTurn) co_return;
    m_statsLoading = false;
    m_statsProblem = problem;
    if (problem.isEmpty()) m_stats = answer.toVariantMap();
    emit statsChanged();
}

// --- the secret store ---------------------------------------------------------------------

#ifdef SWIFTIFY_YOUTUBE_HAS_SECRET_STORE
namespace {

const SecretSchema *schema()
{
    static constexpr SecretSchema schema {
        "org.swiftify.LastFm", SECRET_SCHEMA_NONE, {{"scope", SECRET_SCHEMA_ATTRIBUTE_STRING}},
        0, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr,
    };
    return &schema;
}

/// Runs `work` on another thread, given up on when the keyring stays locked.
template <typename Work>
auto withKeyring(Work work)
{
    const auto cancel = std::shared_ptr<GCancellable>(g_cancellable_new(), g_object_unref);
    QTimer::singleShot(12'000, qApp, [cancel] { g_cancellable_cancel(cancel.get()); });
    return QtConcurrent::run([cancel, work = std::move(work)]() mutable { return work(cancel.get()); });
}

} // namespace

bool LastFm::hasSystemVault() { return true; }

LastFm::Vault LastFm::systemVault()
{
    return {
        []() -> QCoro::Task<Vault::Result> {
            co_return co_await withKeyring([](GCancellable *cancel) {
                Vault::Result result;
                GError *error = nullptr;
                if (char *kept = secret_password_lookup_sync(schema(), cancel, &error, "scope", "account", nullptr)) {
                    if (const auto size = std::strlen(kept); size <= size_t(kMostSecret)) {
                        result = {true, QByteArray(kept, qsizetype(size))};
                    }
                    secret_password_free(kept);
                } else {
                    result.ok = !error;
                }
                g_clear_error(&error);
                return result;
            });
        },
        [](QByteArray secret) -> QCoro::Task<bool> {
            co_return co_await withKeyring([secret = std::move(secret)](GCancellable *cancel) mutable {
                GError *error = nullptr;
                if (secret.isEmpty()) {
                    secret_password_clear_sync(schema(), cancel, &error, "scope", "account", nullptr);
                } else {
                    secret_password_store_sync(schema(), SECRET_COLLECTION_DEFAULT, "Material Audio Last.fm account",
                                               secret.constData(), cancel, &error, "scope", "account", nullptr);
                    secret.fill('\0');
                }
                const bool done = !error;
                g_clear_error(&error);
                return done;
            });
        },
    };
}
#else
bool LastFm::hasSystemVault() { return false; }
LastFm::Vault LastFm::systemVault() { return {}; }
#endif

} // namespace swiftify
