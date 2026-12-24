// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "ai/LyricsTools.h"
#include "core/Async.h"

#include <QHash>
#include <QJsonObject>
#include <QPointer>
#include <QTimer>

#include <functional>
#include <optional>

struct SwiftifyOffload;

namespace swiftify {

class RemoteApproval;

/// Answers the paired iPad's lyric timing requests with this computer's
/// models, and its request for the YouTube Music sign-in, each once the
/// person here allows it (RemoteApproval). The transport and its authentication are spotify-core's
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

    /// Reads the sign-in to hand over. Only called once that is allowed.
    using SignInSource = std::function<QCoro::Task<QByteArray>()>;

    RemoteAlignServer(LyricsTools *tools, RemoteApproval *approval, SignInSource signIn, QObject *parent = nullptr);
    ~RemoteAlignServer() override;

    /// Listens on the port after `invitation`'s. `busy` says it was taken.
    bool start(const QByteArray &invitation, bool &busy);
    void stop();
    bool isListening() const { return m_offload != nullptr; }
    /// timing lyrics now, not waiting to be allowed to
    bool isWorking() const { return m_working != 0; }
    QString address() const { return m_address; }
    /// The answer that hands `session` over, which is wiped.
    static QJsonObject signInAnswer(QByteArray &session);

    /// nullopt when the request is not one this computer would time
    static std::optional<Request> parse(const QJsonObject &request);
    static QJsonObject answer(const LyricsTools::RemoteTiming &timing);

signals:
    void changed();

protected:
    /// What an authenticated iPad asked, and that it took a request back.
    void handle(quint64 id, const QJsonObject &request);
    void cancel(quint64 id);
    /// false when whoever asked is gone
    virtual bool send(quint64 id, const QJsonObject &message);

private:
    void poll();
    void refuse(quint64 id, const QString &reason);
    void begin(quint64 id, Request request, CancelToken token);
    QCoro::Task<> handOver(quint64 id, CancelToken token);
    QCoro::Task<> serve(quint64 id, Request request, QByteArray heard, CancelToken token);

    QPointer<LyricsTools> m_tools;
    QPointer<RemoteApproval> m_approval;
    SignInSource m_signIn;
    SwiftifyOffload *m_offload = nullptr;
    QString m_address;
    QTimer m_poll;
    QHash<quint64, CancelToken> m_tokens;
    /// the request whose answer the person here is being asked for
    quint64 m_asking = 0;
    quint64 m_working = 0;
};

} // namespace swiftify
