// SPDX-License-Identifier: GPL-3.0-or-later
#include "ai/RemoteAlignServer.h"

#include "audio/RemoteApproval.h"
#include "swiftify_core.h"

#include <QCryptographicHash>
#include <QJsonArray>
#include <QJsonDocument>

#include <utility>

using namespace Qt::StringLiterals;

namespace swiftify {

namespace {

constexpr qsizetype kMostLines = 512;
constexpr qsizetype kMostLineLength = 1024;
constexpr qsizetype kMostText = 64 * 1024;
constexpr int kLongestMs = 15 * 60 * 1000;
constexpr qsizetype kMostSamples = qsizetype(kLongestMs / 1000) * 16'000;

QString take(char *value)
{
    if (!value) return {};
    const QString text = QString::fromUtf8(value);
    swiftify_string_free(value);
    return text;
}

} // namespace

RemoteAlignServer::RemoteAlignServer(LyricsTools *tools, RemoteApproval *approval, SignInSource signIn, QObject *parent)
    : QObject(parent), m_tools(tools), m_approval(approval), m_signIn(std::move(signIn))
{
    connect(&m_poll, &QTimer::timeout, this, &RemoteAlignServer::poll);
}

QJsonObject RemoteAlignServer::signInAnswer(QByteArray &session)
{
    const auto object = QJsonDocument::fromJson(session).object();
    session.fill('\0');
    session.clear();
    if (object.isEmpty()) return {{u"type"_s, u"error"_s}, {u"reason"_s, u"noSignIn"_s}};
    return {{u"type"_s, u"result"_s}, {u"session"_s, object}};
}

RemoteAlignServer::~RemoteAlignServer()
{
    stop();
}

bool RemoteAlignServer::start(const QByteArray &invitation, bool &busy)
{
    stop();
    busy = false;
    m_offload = swiftify_offload_start(invitation.constData(), &busy);
    if (!m_offload) return false;
    m_address = take(swiftify_offload_address(m_offload));
    m_poll.start(100);
    emit changed();
    return true;
}

void RemoteAlignServer::stop()
{
    for (const auto &token : std::exchange(m_tokens, {})) token->cancel();
    m_working = 0;
    if (std::exchange(m_asking, 0) && m_approval) m_approval->withdraw();
    if (!m_offload) return;
    m_poll.stop();
    swiftify_offload_stop(std::exchange(m_offload, nullptr));
    m_address.clear();
    emit changed();
}

void RemoteAlignServer::poll()
{
    while (m_offload) {
        const QString text = take(swiftify_offload_poll(m_offload));
        if (text.isEmpty()) return;
        const auto event = QJsonDocument::fromJson(text.toUtf8()).object();
        const auto id = quint64(event.value("id"_L1).toInteger());
        if (event.value("type"_L1).toString() == "cancel"_L1) cancel(id);
        else handle(id, event.value("request"_L1).toObject());
    }
}

void RemoteAlignServer::cancel(quint64 id)
{
    if (const auto token = m_tokens.take(id)) token->cancel();
    if (m_working == id) m_working = 0;
    if (m_asking == id) {
        m_asking = 0;
        if (m_approval) m_approval->withdraw();
    }
    emit changed();
}

void RemoteAlignServer::refuse(quint64 id, const QString &reason)
{
    m_tokens.remove(id);
    send(id, {{u"type"_s, u"error"_s}, {u"reason"_s, reason}});
}

void RemoteAlignServer::handle(quint64 id, const QJsonObject &request)
{
    const bool signIn = request.value("type"_L1).toString() == "session"_L1;
    auto timing = signIn ? std::nullopt : parse(request);
    if (!signIn && !timing) {
        refuse(id, u"unsupported"_s);
        return;
    }
    const auto token = std::make_shared<Cancellation>();
    m_tokens.insert(id, token);
    // Nothing is read, run or said of this computer before this is told yes.
    const auto decided = [this, id, token, timing = std::move(timing)](bool allowed) {
        if (isCancelled(token)) return;
        if (m_asking == id) m_asking = 0;
        if (!allowed) refuse(id, u"denied"_s);
        else if (timing) begin(id, *timing, token);
        else detach(handOver(id, token));
    };
    const auto before = std::exchange(m_asking, id);
    const auto answer = m_approval
        ? m_approval->ask(signIn ? RemoteApproval::SignIn : RemoteApproval::LyricTiming, decided)
        : RemoteApproval::Answer::Refused;
    if (answer != RemoteApproval::Answer::Waiting) {
        m_asking = before;
        decided(answer == RemoteApproval::Answer::Allowed);
        return;
    }
    // Older receivers take any other message for a broken connection.
    if (m_asking == id && request.value("approval"_L1).toBool()) send(id, {{u"type"_s, u"approval"_s}});
}

void RemoteAlignServer::begin(quint64 id, Request request, CancelToken token)
{
    QByteArray heard(request.samples * 2, Qt::Uninitialized);
    if (heard.size()
        && (!m_offload || swiftify_offload_take_audio(m_offload, id, reinterpret_cast<uint8_t *>(heard.data()),
                                                      size_t(heard.size())) != size_t(heard.size()))) {
        refuse(id, u"audioFailed"_s);
        return;
    }
    m_working = id;
    emit changed();
    detach(serve(id, std::move(request), std::move(heard), std::move(token)));
}

QCoro::Task<> RemoteAlignServer::handOver(quint64 id, CancelToken token)
{
    const QPointer<RemoteAlignServer> self(this);
    QByteArray session;
    if (m_signIn) session = co_await m_signIn();
    // Taken back, or no longer listening: it is not kept for later.
    if (!self || isCancelled(token)) {
        session.fill('\0');
        co_return;
    }
    send(id, signInAnswer(session));
    m_tokens.remove(id);
}

bool RemoteAlignServer::send(quint64 id, const QJsonObject &message)
{
    if (!m_offload) return false;
    const QByteArray json = QJsonDocument(message).toJson(QJsonDocument::Compact);
    return swiftify_offload_reply(m_offload, id, json.constData());
}

QCoro::Task<> RemoteAlignServer::serve(quint64 id, Request request, QByteArray heard, CancelToken token)
{
    const QPointer<RemoteAlignServer> self(this);
    LyricsTools::RemoteTiming timing;
    if (m_tools) {
        timing = co_await m_tools->alignRemote(
            std::move(request.song), std::move(request.lyrics), std::move(heard), token,
            [self, id, token](double value) {
                if (self && !isCancelled(token)) self->send(id, {{u"type"_s, u"progress"_s}, {u"value"_s, value}});
            });
    } else {
        timing.failure = u"unavailable"_s;
    }
    // stop(), a cancel or a vanished connection already ended this request.
    if (!self || isCancelled(token)) co_return;
    send(id, answer(timing));
    m_tokens.remove(id);
    m_working = 0;
    emit changed();
}

std::optional<RemoteAlignServer::Request> RemoteAlignServer::parse(const QJsonObject &request)
{
    const auto lines = request.value("lines"_L1).toArray();
    const auto known = request.value("known"_L1).toArray();
    const auto samples = request.value("samples"_L1).toInteger(-1);
    const auto duration = request.value("durationMs"_L1).toInteger(0);
    const QString uri = request.value("uri"_L1).toString();
    const QString title = request.value("title"_L1).toString();
    const QString artist = request.value("artist"_L1).toString();
    if (lines.isEmpty() || lines.size() > kMostLines || (!known.isEmpty() && known.size() != lines.size())
        || samples < 0 || samples > kMostSamples || duration <= 0 || duration > kLongestMs
        || uri.size() > 256 || title.size() > 512 || artist.size() > 512) return std::nullopt;

    Request result;
    result.samples = qsizetype(samples);
    result.song.name = title;
    result.song.artists = artist;
    result.song.durationMs = int(duration);
    // Audio is only read on this computer for a YouTube Music song. Any
    // other identifier is just a name: never a path to open here.
    if (samples == 0) {
        result.song.uri = uri;
        if (!result.song.isYoutubeMusic()) return std::nullopt;
    }

    qsizetype text = 0;
    qint64 last = -1;
    QStringList words;
    for (qsizetype index = 0; index < lines.size(); ++index) {
        LyricLine line;
        line.words = lines.at(index).toString();
        text += line.words.size();
        if (line.words.size() > kMostLineLength || text > kMostText) return std::nullopt;
        words.append(line.words);
        if (!known.isEmpty()) {
            const auto start = known.at(index).toInteger(-1);
            if (start < 0 || start < last || start >= duration) return std::nullopt;
            last = start;
            line.startTimeMs = quint32(start);
        }
        result.lyrics.lines.append(line);
    }
    result.lyrics.synchronized = !known.isEmpty();
    if (result.lyrics.synchronized) {
        for (qsizetype index = 0; index < result.lyrics.lines.size(); ++index) {
            result.lyrics.lines[index].endTimeMs = index + 1 < result.lyrics.lines.size()
                ? result.lyrics.lines.at(index + 1).startTimeMs : quint32(duration);
        }
    }
    result.lyrics.language = LyricsTools::languageOf(words);
    if (result.song.uri.isEmpty()) {
        // Distinct per content, so nothing is mistaken for a song here.
        result.song.uri = u"ipad:"_s + QString::fromLatin1(QCryptographicHash::hash(
            (title + u'\n' + artist + u'\n' + words.join(u'\n')).toUtf8(), QCryptographicHash::Sha256).toHex());
    }
    return result;
}

QJsonObject RemoteAlignServer::answer(const LyricsTools::RemoteTiming &timing)
{
    if (!timing.failure.isEmpty()) return {{u"type"_s, u"error"_s}, {u"reason"_s, timing.failure}};
    QJsonArray lines;
    for (const auto &line : timing.lyrics.lines) {
        QJsonArray words;
        // offsets are UTF-16 code units of `text`
        for (const auto &word : line.timings) {
            words.append(QJsonObject{{u"start"_s, qint64(word.startTimeMs)}, {u"end"_s, qint64(word.endTimeMs)},
                                     {u"at"_s, qint64(word.offset)}, {u"length"_s, qint64(word.length)}});
        }
        lines.append(QJsonObject{{u"text"_s, line.words}, {u"start"_s, qint64(line.startTimeMs)},
                                 {u"end"_s, qint64(line.endTimeMs)}, {u"rest"_s, line.rest}, {u"words"_s, words}});
    }
    return {{u"type"_s, u"result"_s}, {u"model"_s, timing.model}, {u"lines"_s, lines}};
}

} // namespace swiftify
