// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "spotify/SpotifyTypes.h"

#include <QCoro/QCoroTask>
#include <QDateTime>
#include <QJsonObject>
#include <QObject>
#include <QPointer>
#include <QUrl>
#include <QTimer>
#include <QVariantMap>
#include <QtQml/qqmlregistration.h>

#include <functional>

class QJSEngine;
class QQmlEngine;

namespace swiftify {

class HistoryPause;
class PlaybackController;
class RustCore;
class Settings;

/// When what plays counts, by Last.fm's rules: a song longer than 30 seconds,
/// heard for half its length or four minutes, whichever comes first. Heard is
/// time on the clock while it plays, so seeking adds nothing.
class ScrobbleTracker : public QObject {
    Q_OBJECT

public:
    /// milliseconds that only go up
    using Clock = std::function<qint64()>;

    explicit ScrobbleTracker(QObject *parent = nullptr, Clock clock = {});

    /// how long a song has to be heard, or -1 when it never counts
    static qint64 neededMs(qint64 durationMs);

    void observe(const Song &song, int durationMs, bool playing);
    /// Looks whether the song has been heard long enough by now.
    void check();
    /// Whether anything is followed. What was heard of a song before this was
    /// turned off is forgotten.
    void setEnabled(bool enabled);
    qint64 heardMs() const;

signals:
    /// a song has begun, and was not skipped at once
    void started(const swiftify::Song &song, int durationMs);
    /// a song counts. once for each time it plays
    void counted(const swiftify::Song &song, int durationMs, const QDateTime &startedAt);

private:
    void arm();
    qint64 now() const { return m_clock(); }

    Clock m_clock;
    bool m_enabled = false;
    Song m_song;
    int m_durationMs = 0;
    QDateTime m_startedAt;
    qint64 m_heardMs = 0;
    /// since when it plays now, or -1
    qint64 m_since = -1;
    bool m_told = false;
    bool m_counted = false;
    QTimer m_timer;
};

/// The person's own Last.fm account, through an API account of their own:
/// signing in, scrobbling what plays here, and its statistics. Requests, their
/// signing and the plays still to be sent are spotify-core's (lastfm.rs), which
/// the iPad app shares.
///
/// The API key, shared secret and session are in the system's secret store and
/// in memory, and nowhere else.
class LastFm : public QObject {
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON
    /// there is a secret store to keep the keys in
    Q_PROPERTY(bool available READ available CONSTANT FINAL)
    Q_PROPERTY(bool configured READ configured NOTIFY changed FINAL)
    Q_PROPERTY(bool connected READ connected NOTIFY changed FINAL)
    /// signed in, but Last.fm no longer takes it
    Q_PROPERTY(bool needsReconnect READ needsReconnect NOTIFY changed FINAL)
    /// waiting for the person to allow it on last.fm
    Q_PROPERTY(bool connecting READ connecting NOTIFY changed FINAL)
    Q_PROPERTY(bool busy READ busy NOTIFY changed FINAL)
    Q_PROPERTY(QString userName READ userName NOTIFY changed FINAL)
    Q_PROPERTY(bool scrobbling READ scrobbling WRITE setScrobbling NOTIFY changed FINAL)
    /// plays still to be sent
    Q_PROPERTY(int pending READ pending NOTIFY changed FINAL)
    Q_PROPERTY(QString problem READ problem NOTIFY changed FINAL)
    /// "7day", "1month", "3month", "6month", "12month" or "overall"
    Q_PROPERTY(QString period READ period WRITE setPeriod NOTIFY statsChanged FINAL)
    Q_PROPERTY(QVariantMap stats READ stats NOTIFY statsChanged FINAL)
    Q_PROPERTY(bool statsLoading READ statsLoading NOTIFY statsChanged FINAL)
    Q_PROPERTY(QString statsProblem READ statsProblem NOTIFY statsChanged FINAL)

public:
    /// Runs one operation of lastfm.rs. Throws SpotifyError with its word.
    using Send = std::function<QCoro::Task<QByteArray>(QByteArray)>;
    /// The secret store: reads what is kept, keeps something, or forgets it
    /// when that is empty.
    struct Vault {
        struct Result {
            bool ok = false;
            QByteArray data;
        };
        std::function<QCoro::Task<Result>()> read;
        std::function<QCoro::Task<bool>(QByteArray)> write;
    };

    LastFm(RustCore *core, PlaybackController *player, Settings *settings, HistoryPause *pause, const QString &folder,
           QObject *parent = nullptr);
    /// for tests: other ends to talk to
    LastFm(Send send, Vault vault, Settings *settings, const QString &folder, QObject *parent = nullptr);
    ~LastFm() override;
    static LastFm *create(QQmlEngine *, QJSEngine *);

    /// The system's own, and whether there is one.
    static Vault systemVault();
    static bool hasSystemVault();

    bool available() const { return bool(m_vault.read); }
    bool configured() const { return !m_key.isEmpty() && !m_secret.isEmpty(); }
    bool connected() const { return configured() && !m_session.isEmpty(); }
    bool needsReconnect() const { return connected() && m_revoked; }
    bool connecting() const { return m_connecting; }
    bool busy() const { return m_busy; }
    QString userName() const { return m_name; }
    bool scrobbling() const;
    void setScrobbling(bool on);
    int pending() const { return m_pending; }
    QString problem() const { return explained(m_problem); }
    QString period() const { return m_period; }
    void setPeriod(const QString &period);
    QVariantMap stats() const { return m_stats; }
    bool statsLoading() const { return m_statsLoading; }
    QString statsProblem() const { return explained(m_statsProblem); }

    /// Reads the keyring when something was kept there.
    void restore();
    /// Keeps the person's API key and shared secret. Others than before also
    /// end the session, which belongs to them.
    Q_INVOKABLE void saveKeys(const QString &key, const QString &secret);
    /// Opens last.fm for the person to allow this app, and waits for it.
    Q_INVOKABLE void connectAccount();
    Q_INVOKABLE void cancelConnect();
    /// Forgets the session and what was still to be sent; `keys` too.
    Q_INVOKABLE void disconnectAccount(bool keys = false);
    /// Sends what is waiting now.
    Q_INVOKABLE void sendPending();
    /// Asks for the statistics when they are not there or `fresh` is wanted.
    Q_INVOKABLE void loadStats(bool fresh = false);

    ScrobbleTracker *tracker() { return &m_tracker; }

signals:
    void changed();
    void statsChanged();
    /// the page to open for the person
    void approvalPage(const QUrl &page);

private:
    void setUp();
    void follow();
    void updateTracking();
    QCoro::Task<QJsonObject> run(QJsonObject request);
    QCoro::Task<> configure();
    QCoro::Task<> give(QString key, QString secret, QString name, QString session);
    QCoro::Task<> load();
    QCoro::Task<> keep();
    QCoro::Task<> askForAccount();
    QCoro::Task<> sendSong(QJsonObject request);
    QCoro::Task<> fetchStats(bool fresh);
    /// what lastfm.rs said of a send
    void took(const QJsonObject &answer);
    void failed(const QString &code);
    void forget(bool keys);
    static QString explained(const QString &code);
    static QJsonObject described(const Song &song, int durationMs);

    Send m_send;
    Vault m_vault;
    QPointer<RustCore> m_core;
    QPointer<PlaybackController> m_player;
    QPointer<HistoryPause> m_pause;
    Settings *m_settings;
    QString m_folder;
    ScrobbleTracker m_tracker;
    QTimer m_retry;

    QString m_key;
    QString m_secret;
    QString m_session;
    QString m_name;
    /// the core these were given to: another needs them again
    quint64 m_generation = 0;
    bool m_given = false;
    bool m_revoked = false;
    bool m_connecting = false;
    bool m_busy = false;
    /// counts up when the account changes or signing in is given up
    int m_turn = 0;
    int m_pending = 0;
    QString m_problem;

    QString m_period = QStringLiteral("7day");
    QVariantMap m_stats;
    bool m_statsLoading = false;
    QString m_statsProblem;
    int m_statsTurn = 0;
};

} // namespace swiftify
