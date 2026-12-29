// SPDX-License-Identifier: GPL-3.0-or-later

#pragma once

#include "library/SongListModel.h"
#include "spotify/SpotifyTypes.h"

#include <QCoroTask>
#include <QHash>
#include <QJsonObject>
#include <QObject>
#include <QTimer>
#include <QUrl>
#include <QVariantMap>
#include <QtQml/qqmlregistration.h>

#include <functional>

class QQmlEngine;
class QJSEngine;

namespace swiftify {

class ErrorCenter;
class PlaybackCore;
class PlayHistory;
class Settings;

/// the songs kept on this computer to be played offline: those kept by hand,
/// and those heard again and again. the core fetches and keeps them
/// (spotify-core/src/offline); this tells it what to keep and when it may use
/// the network, and shows what it says.
class OfflineStore : public QObject {
    Q_OBJECT
    QML_NAMED_ELEMENT(Offline)
    QML_SINGLETON

    /// there is a store, whatever is in it
    Q_PROPERTY(bool available READ isAvailable NOTIFY changed FINAL)
    /// why there is none, as a sentence
    Q_PROPERTY(QString problem READ problem NOTIFY changed FINAL)
    /// changes with what is kept and what is on its way
    Q_PROPERTY(int revision READ revision NOTIFY changed FINAL)
    /// and this with how far that has come
    Q_PROPERTY(int progressRevision READ progressRevision NOTIFY progressed FINAL)
    Q_PROPERTY(swiftify::SongListModel *pinnedSongs READ pinnedSongs CONSTANT FINAL)
    Q_PROPERTY(swiftify::SongListModel *smartSongs READ smartSongs CONSTANT FINAL)
    /// those asked for that are not here yet, or could not be had
    Q_PROPERTY(swiftify::SongListModel *queuedSongs READ queuedSongs CONSTANT FINAL)
    Q_PROPERTY(qint64 pinnedBytes READ pinnedBytes NOTIFY changed FINAL)
    Q_PROPERTY(qint64 smartBytes READ smartBytes NOTIFY changed FINAL)
    /// what the queue waits for, as a sentence; empty while it is at work
    Q_PROPERTY(QString waitingFor READ waitingFor NOTIFY changed FINAL)

public:
    enum State { None, Waiting, Downloading, Paused, Failed, Smart, Pinned };
    Q_ENUM(State)

    OfflineStore(PlaybackCore *core, Settings *settings, ErrorCenter *errors, QObject *parent = nullptr);
    ~OfflineStore() override;

    static OfflineStore *instance() { return s_instance; }
    static OfflineStore *create(QQmlEngine *, QJSEngine *);

    /// keeps them in `directory` from now on, and plays what is there already
    void open(const QString &directory);
    /// the session is settled, and downloads get what the account may have
    void setReady(bool ready);
    /// what is known of the network. `unmetered` is Wi-Fi, a cable, or
    /// anything else not paid for by use
    void setNetwork(bool online, bool unmetered);
    /// follows the system's network from now on
    void followNetwork();
    /// what the songs heard again and again are picked from. `liked` gives
    /// the liked songs, the latest first
    void setListening(PlayHistory *history, std::function<QList<Song>()> liked);
    /// tells the core about them again, soon
    void listeningChanged();

    bool isAvailable() const { return m_available; }
    QString problem() const;
    int revision() const { return m_revision; }
    int progressRevision() const { return m_progressRevision; }
    SongListModel *pinnedSongs() const { return m_pinnedSongs; }
    SongListModel *smartSongs() const { return m_smartSongs; }
    SongListModel *queuedSongs() const { return m_queuedSongs; }
    qint64 pinnedBytes() const { return m_pinnedBytes; }
    qint64 smartBytes() const { return m_smartBytes; }
    QString waitingFor() const;
    /// the file of every kept cover, by the address it came from
    const QHash<QUrl, QString> &covers() const { return m_covers; }

    /// whether songs like this one can be kept at all
    Q_INVOKABLE bool canKeep(const swiftify::Song &song) const;
    Q_INVOKABLE swiftify::OfflineStore::State state(const QString &uri) const;
    /// how much of it is here, 0 to 1
    Q_INVOKABLE double progress(const QString &uri) const;
    /// what became of it, for the queue: the format and size, or what went wrong
    Q_INVOKABLE QString details(const QString &uri) const;
    /// how a whole list stands: total, kept, waiting, paused, failed and progress
    Q_INVOKABLE QVariantMap summary(swiftify::SongListModel *songs) const;

    Q_INVOKABLE void save(const swiftify::Song &song);
    Q_INVOKABLE void saveAll(swiftify::SongListModel *songs);
    Q_INVOKABLE void remove(const swiftify::Song &song);
    Q_INVOKABLE void removeAll(swiftify::SongListModel *songs);
    /// of the songs in a list still on their way; of every one, given null
    Q_INVOKABLE void pause(swiftify::SongListModel *songs);
    Q_INVOKABLE void resume(swiftify::SongListModel *songs);
    Q_INVOKABLE void cancel(swiftify::SongListModel *songs);
    Q_INVOKABLE void clearSmart();
    Q_INVOKABLE void clearAll();

signals:
    void changed();
    void progressed();
    void coversChanged();

private:
    struct Entry {
        Song song;
        bool pinned = false;
        qint64 bytes = 0;
        QString format;
    };
    struct Job {
        State state = Waiting;
        bool pinned = false;
        QString error;
        qint64 received = 0;
        qint64 total = 0;
    };

    void configure();
    void hear();
    /// has the core carry something out
    void ask(const QString &operation, QJsonObject request = {});
    void askAbout(const QString &operation, SongListModel *songs);
    QCoro::Task<> run(QByteArray request);
    QCoro::Task<> follow();
    void takeStatus(const QJsonObject &status);
    void takeList(const QJsonObject &list);
    Song songOf(const QString &id, const QJsonObject &json);

    inline static OfflineStore *s_instance = nullptr;
    PlaybackCore *m_core;
    Settings *m_settings;
    ErrorCenter *m_errors;
    PlayHistory *m_history = nullptr;
    std::function<QList<Song>()> m_liked;
    SongListModel *m_pinnedSongs;
    SongListModel *m_smartSongs;
    SongListModel *m_queuedSongs;
    QHash<QString, Entry> m_entries;
    QHash<QString, Job> m_jobs;
    /// one occurrence for each song, so that its row stays the same row
    QHash<QString, Song> m_songs;
    QHash<QUrl, QString> m_covers;
    QTimer m_hearing;
    QString m_problem;
    QString m_waitingFor;
    QJsonObject m_config;
    qint64 m_pinnedBytes = 0;
    qint64 m_smartBytes = 0;
    qint64 m_listRevision = -1;
    int m_revision = 0;
    int m_progressRevision = 0;
    bool m_listTaken = false;
    bool m_available = false;
    bool m_ready = false;
    bool m_online = true;
    bool m_unmetered = true;
};

} // namespace swiftify
