// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "ai/LyricsTools.h"
#include "core/Async.h"

#include <QHash>
#include <QJsonObject>
#include <QPointer>
#include <QTimer>

#include <optional>

struct SwiftifyOffload;

namespace swiftify {

/// Answers the paired iPad's lyric timing requests with this computer's
/// models. The transport and its authentication are spotify-core's
/// (ai_offload.rs); what is asked is bounded here and timed by LyricsTools,
/// under the gates its own lookahead passes.
class RemoteAlignServer : public QObject {
    Q_OBJECT

public:
    struct Request {
        Song song;
        Lyrics lyrics;
        qsizetype samples = 0;
    };

    explicit RemoteAlignServer(LyricsTools *tools, QObject *parent = nullptr);
    ~RemoteAlignServer() override;

    /// Listens on the port after `invitation`'s. `busy` says it was taken.
    bool start(const QByteArray &invitation, bool &busy);
    void stop();
    bool isListening() const { return m_offload != nullptr; }
    bool isWorking() const { return !m_tokens.isEmpty(); }
    QString address() const { return m_address; }
    /// requests answered with a timing since it was started
    int answered() const { return m_answered; }

    /// Hand this YouTube Music session to the paired iPad if it asks within
    /// `forMs`, once. It is only ever held in memory.
    void armSession(QByteArray session, int forMs = 120'000);
    bool sessionArmed() const { return !m_session.isEmpty(); }
    /// sessions handed over since it was started
    int handedOver() const { return m_handedOver; }
    /// The answer to the iPad's request for it; `session` is wiped.
    static QJsonObject handOver(QByteArray &session);

    /// nullopt when the request is not one this computer would time
    static std::optional<Request> parse(const QJsonObject &request);
    static QJsonObject answer(const LyricsTools::RemoteTiming &timing);

signals:
    void changed();

private:
    void poll();
    /// false when whoever asked is gone
    bool send(quint64 id, const QJsonObject &message);
    void disarm();
    QCoro::Task<> serve(quint64 id, Request request, QByteArray heard, CancelToken token);

    QPointer<LyricsTools> m_tools;
    SwiftifyOffload *m_offload = nullptr;
    QString m_address;
    QTimer m_poll;
    QHash<quint64, CancelToken> m_tokens;
    int m_answered = 0;
    QByteArray m_session;
    QTimer m_armed;
    int m_handedOver = 0;
};

} // namespace swiftify
