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

#pragma once

#include "core/PlaybackCore.h"
#include "spotify/SpotifyError.h"

#include <swiftify_core.h>

#include <QCoroSignal>
#include <QElapsedTimer>
#include <QHash>
#include <QPointer>
#include <QSet>
#include <QStringList>

#include <algorithm>
#include <cmath>
#include <memory>
#include <utility>

namespace swiftify::testing {

/// an async call the test decides the outcome of
class PendingCall : public QObject {
    Q_OBJECT

public:
    PendingCall(QString name, QString argument)
        : name(std::move(name))
        , argument(std::move(argument))
    {
    }

    void succeed(const QString &payload = {}) { emit finished(true, false, payload); }
    void fail(const QString &message = QStringLiteral("failed")) { emit finished(false, false, message); }
    void cancel() { emit finished(false, true, {}); }

    const QString name;
    const QString argument;

signals:
    void finished(bool ok, bool cancelled, const QString &payload);
};

/// a core that records what it was told and holds every async call until the
/// test settles it. "sounding" is what the speakers would be doing.
class FakeCore : public PlaybackCore {
    Q_OBJECT

public:
    using PlaybackCore::PlaybackCore;

    /// the core started a track and nobody has paused it since
    bool sounding = false;
    bool sessionValid = true;
    bool stalled = false;
    bool endOfTrack = false;
    quint32 position = 0;
    quint32 duration = 0;
    float volumeValue = 0.75f;
    float preamp = 0.0f;
    bool spectrumEnabled = false;
    /// levels that move as music's would, for measuring what moving bars
    /// cost; still by default
    bool musicLevels = false;
    QStringList log;
    QList<std::shared_ptr<PendingCall>> pending;
    quint64 coreGeneration = 0;

    /// songs kept offline: what opening them answers ("unsupported" as with no
    /// store), what was asked of them, and what they are
    QString offlineProblem = QStringLiteral("unsupported");
    QString offlineDirectory;
    QList<QJsonObject> offlineRequests;
    QJsonObject offlineStatus;
    QJsonObject offlineList;
    /// the kept lyrics of a song, by its id
    QHash<QString, QJsonObject> offlineLyrics;

    QString openOffline(const QString &directory) override
    {
        offlineDirectory = directory;
        return offlineProblem;
    }
    QCoro::Task<QByteArray> offlineRequest(QByteArray json) override
    {
        const QJsonObject request = QJsonDocument::fromJson(json).object();
        const QString operation = request.value(QStringLiteral("operation")).toString();
        if (operation == QLatin1StringView("watch")) {
            // settled by tellOffline() once there is something new
            if (request.value(QStringLiteral("revision")).toInteger()
                == offlineStatus.value(QStringLiteral("revision")).toInteger()) {
                co_await await(QStringLiteral("offlineWatch"), {});
            }
            co_return QJsonDocument(offlineStatus).toJson();
        }
        offlineRequests.append(request);
        if (operation == QLatin1StringView("list")) co_return QJsonDocument(offlineList).toJson();
        if (operation == QLatin1StringView("lyrics")) {
            co_return QJsonDocument(offlineLyrics.value(request.value(QStringLiteral("id")).toString())).toJson();
        }
        co_return QByteArrayLiteral("{}");
    }
    /// has the store say something new
    void tellOffline(QJsonObject status, const QJsonObject &list = {})
    {
        const auto before = offlineStatus;
        status.insert(QStringLiteral("revision"), before.value(QStringLiteral("revision")).toInteger() + 1);
        qint64 listRevision = before.value(QStringLiteral("listRevision")).toInteger();
        if (!list.isEmpty()) {
            offlineList = list;
            offlineList.insert(QStringLiteral("listRevision"), ++listRevision);
        }
        status.insert(QStringLiteral("listRevision"), listRevision);
        offlineStatus = status;
        if (const auto watch = take(QStringLiteral("offlineWatch"))) watch->succeed();
    }
    /// the last of the requests with this operation, or an empty one
    QJsonObject lastOffline(const QString &operation) const
    {
        for (auto request = offlineRequests.crbegin(); request != offlineRequests.crend(); ++request) {
            if (request->value(QStringLiteral("operation")).toString() == operation) return *request;
        }
        return {};
    }

    /// the oldest unsettled call with this name
    std::shared_ptr<PendingCall> take(const QString &name)
    {
        for (qsizetype index = 0; index < pending.size(); ++index) {
            if (pending.at(index)->name == name) {
                return pending.takeAt(index);
            }
        }
        return nullptr;
    }

    /// both complete with what the test settles them with, as the login
    QCoro::Task<QString> connectSession(QString accessToken, QString) override
    {
        co_return co_await await(QStringLiteral("connect"), accessToken);
    }
    QCoro::Task<QString> connectStoredSession(QString login, QString) override
    {
        co_return co_await await(QStringLiteral("connectStored"), login);
    }
    void disconnectSession() override { log << QStringLiteral("disconnect"); }
    void reset() override
    {
        ++coreGeneration;
        const auto calls = std::exchange(pending, {});
        for (const auto &call : calls) {
            call->cancel();
        }
        sounding = false;
    }
    quint64 generation() const override { return coreGeneration; }

    QCoro::Task<> playTrack(QString uri) override
    {
        const QPointer<FakeCore> self(this);
        co_await await(QStringLiteral("playTrack"), uri);
        // librespot starts the track once loaded, whoever still wants it
        if (self) {
            self->sounding = true;
        }
    }
    void preloadTrack(const QString &, bool) override {}
    void preloadYoutubeTrack(const QString &uri) override
    {
        youtubePreloads.append(uri);
        log << QStringLiteral("preloadYoutube ") + uri;
    }
    void setYoutubeAudioQuality(int quality) override { youtubeQuality = quality; }
    QJsonObject youtubeStreamFormat() const override { return streamFormat; }
    int youtubeQuality = -1;
    QStringList youtubePreloads;
    QJsonObject streamFormat;
    QCoro::Task<> crossfadeTrack(QString uri, quint32) override
    {
        const QPointer<FakeCore> self(this);
        co_await await(QStringLiteral("crossfadeTrack"), uri);
        if (self) {
            self->sounding = true;
        }
    }
    QCoro::Task<> playFile(QString path) override
    {
        const QPointer<FakeCore> self(this);
        co_await await(QStringLiteral("playFile"), path);
        if (self) {
            self->sounding = true;
        }
    }
    QCoro::Task<> crossfadeFile(QString path, quint32) override
    {
        const QPointer<FakeCore> self(this);
        co_await await(QStringLiteral("crossfadeFile"), path);
        if (self) {
            self->sounding = true;
        }
    }
    QCoro::Task<> restartAudioOutput() override
    {
        const QPointer<FakeCore> self(this);
        co_await await(QStringLiteral("restartAudioOutput"), {});
        if (self) {
            self->stalled = false;
        }
    }
    QCoro::Task<QString> lyricsJson(QString uri) override { co_return co_await await(QStringLiteral("lyrics"), uri); }
    QCoro::Task<QString> youtubeRequest(QString request) override
    {
        co_return co_await await(QStringLiteral("youtubeRequest"), std::move(request));
    }
    QCoro::Task<QString> playlistJson(QString uri) override { co_return co_await await(QStringLiteral("playlist"), uri); }
    QCoro::Task<QString> artistTopTracksJson(QString uri) override { co_return co_await await(QStringLiteral("topTracks"), uri); }

    void play() override
    {
        log << QStringLiteral("play");
        sounding = true;
    }
    void pause() override
    {
        log << QStringLiteral("pause");
        sounding = false;
    }
    void seek(quint32 positionMs) override
    {
        log << QStringLiteral("seek %1").arg(positionMs);
        position = positionMs;
        if (localClock) {
            ++clockRevision;
        }
    }
    void setVolume(float volume) override { volumeValue = volume; }
    float volume() const override { return volumeValue; }
    void setStreamQuality(int) override {}
    void setVolumeNormalization(bool) override {}
    void setSkipSilence(bool enabled) override { skipSilence = enabled; }
    bool skipSilence = false;
    void setAnalysis(bool waveform, bool tempo) override { analysesWaveform = waveform; analysesTempo = tempo; }
    QString analysisJson() override { return analysisReply; }
    void setAutomix(bool wanted) override { automix = wanted; }
    void prepareFile(const QString &path) override { log << QStringLiteral("prepareFile ") + path; }
    qint64 lastSoundMs() const override { return lastSound; }
    bool automix = false;
    qint64 lastSound = 0;
    bool analysesWaveform = false;
    bool analysesTempo = false;
    QString analysisReply;
    void setReplayGain(bool preferAlbum, float preampDb, float untaggedDb) override
    {
        log << QStringLiteral("replayGain %1 %2 %3").arg(preferAlbum ? u"album" : u"track").arg(preampDb).arg(untaggedDb);
    }
    void setAudioCache(const QString &, qint64) override {}
    void setPlaybackShaping(float, float, bool) override {}
    void setPreampGain(float gain) override { preamp = gain; }
    void setEqualizer(const QList<float> &) override {}
    void setChannelMix(float balance, bool mono, bool swap, int crossfeed) override
    {
        channelMix = QStringLiteral("%1 %2 %3 %4").arg(balance).arg(mono).arg(swap).arg(crossfeed);
    }
    void setVocalReduction(float strength) override { vocalReduction = strength; }
    void setParametricEq(float preampDb, const QList<ParametricFilter> &filters) override
    {
        parametricPreamp = preampDb;
        parametric = filters;
    }
    QString channelMix;
    float vocalReduction = 0;
    float parametricPreamp = 0;
    QList<ParametricFilter> parametric;

    bool sessionIsValid() const override { return sessionValid; }
    bool audioOutputStalled() const override { return stalled; }
    quint32 playbackPositionMs() const override { return position; }
    PlaybackClock playbackClock() const override { return {position, duration, clockRevision, localClock, inputError, refused}; }
    bool localClock = false;
    quint64 clockRevision = 0;
    /// what plays stopped reading, or was refused the rest
    bool inputError = false;
    bool refused = false;
    quint32 playbackDurationMs() const override { return duration; }
    bool takeEndOfTrack() override { return std::exchange(endOfTrack, false); }

    void setSpectrumEnabled(bool enabled) override { spectrumEnabled = enabled; }
    /// something else started what plays, and takes the skips
    bool remote = false;
    bool skipRemote(bool forward) override
    {
        if (remote) {
            log << (forward ? QStringLiteral("skip next") : QStringLiteral("skip previous"));
        }
        return remote;
    }

    int spectrumLevels(float *out, int capacity) const override
    {
        std::fill(out, out + capacity, 0.0f);
        if (musicLevels) {
            static const QElapsedTimer clock = [] {
                QElapsedTimer started;
                started.start();
                return started;
            }();
            const double seconds = double(clock.elapsed()) / 1000.0;
            for (int band = 0; band < capacity; ++band) {
                out[band] = float(0.45 + 0.35 * std::sin(seconds * (3.0 + band * 0.37) + band));
            }
        }
        return capacity;
    }

private:
    QCoro::Task<QString> await(QString name, QString argument)
    {
        const QPointer<FakeCore> owner(this);
        log << (argument.isEmpty() ? name : name + u' ' + argument);
        const auto call = std::make_shared<PendingCall>(name, argument);
        pending.append(call);
        const auto [ok, cancelled, payload] = co_await qCoro(call.get(), &PendingCall::finished);
        if (!owner || cancelled) {
            throw Cancelled();
        }
        if (!ok) {
            // as RustCore tells a replaced request from a failed one
            throw SpotifyError(payload == QLatin1StringView(SWIFTIFY_CORE_SUPERSEDED)     ? SpotifyError::Kind::Superseded
                               : payload == QLatin1StringView(SWIFTIFY_CORE_UNAVAILABLE) ? SpotifyError::Kind::Unavailable
                                                                                          : SpotifyError::Kind::Core,
                               payload);
        }
        co_return payload;
    }
};

} // namespace swiftify::testing
