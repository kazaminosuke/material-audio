/*
 * Swiftify, a spotify player for desktop
 * Copyright (C) 2026  Swiftify contributors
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

#include "audio/SongRecognizer.h"

#include "core/PlaybackCore.h"
#include "library/LibraryStore.h"
#include "playback/PlaybackController.h"
#include "spotify/SpotifyError.h"

#include <QJSEngine>
#include <QJsonDocument>
#include <QJsonObject>

#include <algorithm>

namespace swiftify {

namespace {
SongRecognizer *s_instance = nullptr;
} // namespace

SongRecognizer::SongRecognizer(PlaybackCore *core, PlaybackController *player, LibraryStore *library,
                               std::unique_ptr<MicrophoneSource> source, QObject *parent)
    : QObject(parent)
    , m_core(core)
    , m_player(player)
    , m_library(library)
    , m_source(source ? std::move(source) : std::make_unique<MicrophoneCapture>())
{
    m_lookupTimer.setSingleShot(false);
    connect(&m_lookupTimer, &QTimer::timeout, this, &SongRecognizer::onLookupStep);

    m_progressTimer.setInterval(100);
    connect(&m_progressTimer, &QTimer::timeout, this, &SongRecognizer::onProgressTick);

    connect(m_source.get(), &MicrophoneSource::levelChanged, this, [this](double nextLevel) {
        if (!isActive()) {
            return;
        }
        const double clamped = std::clamp(nextLevel, 0.0, 1.0);
        if (qFuzzyCompare(1.0 + m_level, 1.0 + clamped)) {
            return;
        }
        m_level = clamped;
        emit levelChanged();
    });
    connect(m_source.get(), &MicrophoneSource::captureFailed, this,
            [this](const QString &message, bool permissionDenied) {
                if (!isActive()) {
                    return;
                }
                m_request.cancel();
                stopCapture();
                m_errorMessage = message;
                m_state = permissionDenied ? QStringLiteral("permissionDenied") : QStringLiteral("error");
                emit changed();
            });

    s_instance = this;
}

SongRecognizer::~SongRecognizer()
{
    m_request.cancel();
    stopCapture();
    if (s_instance == this) {
        s_instance = nullptr;
    }
}

SongRecognizer *SongRecognizer::create(QQmlEngine *, QJSEngine *)
{
    QJSEngine::setObjectOwnership(s_instance, QJSEngine::CppOwnership);
    return s_instance;
}

void SongRecognizer::setLocale(const QString &locale)
{
    if (!locale.trimmed().isEmpty()) {
        m_locale = locale.trimmed();
    }
}

void SongRecognizer::setStepIntervalMs(int intervalMs)
{
    m_stepIntervalMs = std::max(10, intervalMs);
}

void SongRecognizer::clearResult()
{
    m_title.clear();
    m_artist.clear();
    m_coverUrl.clear();
    m_shareUrl.clear();
    m_query.clear();
    m_errorMessage.clear();
}

void SongRecognizer::stopCapture()
{
    m_lookupTimer.stop();
    m_progressTimer.stop();
    if (m_source && m_source->isActive()) {
        m_source->stop();
    }
    if (m_level != 0.0) {
        m_level = 0.0;
        emit levelChanged();
    }
}

void SongRecognizer::start()
{
    m_request.cancel();
    stopCapture();
    clearResult();
    m_stepCount = 0;
    if (m_elapsedSeconds != 0.0) {
        m_elapsedSeconds = 0.0;
        emit elapsedChanged();
    }

    // Pause active playback before listening so our own output does not drown the mic.
    if (m_player && (m_player->isPlaying() || m_player->hasPlaybackIntent())) {
        m_player->pause();
    }

    if (!m_source || !m_source->start()) {
        m_errorMessage = m_source ? m_source->errorString() : QStringLiteral("Microphone is unavailable.");
        m_state = (m_source && m_source->permissionDenied()) ? QStringLiteral("permissionDenied")
                                                             : QStringLiteral("error");
        emit changed();
        return;
    }

    m_state = QStringLiteral("listening");
    m_elapsedTimer.start();
    m_progressTimer.start();
    m_lookupTimer.start(m_stepIntervalMs);
    emit changed();
}

void SongRecognizer::stop()
{
    cancel();
}

void SongRecognizer::cancel()
{
    const bool wasActive = isActive();
    m_request.cancel();
    stopCapture();
    if (wasActive) {
        m_state = QStringLiteral("idle");
        emit changed();
    }
}

void SongRecognizer::reset()
{
    m_request.cancel();
    stopCapture();
    clearResult();
    m_stepCount = 0;
    if (m_elapsedSeconds != 0.0) {
        m_elapsedSeconds = 0.0;
        emit elapsedChanged();
    }
    m_state = QStringLiteral("idle");
    emit changed();
}

void SongRecognizer::openInSearch()
{
    const QString term = m_query.trimmed();
    if (!m_library || term.isEmpty()) {
        return;
    }
    m_library->showSearch();
    m_library->setSearchQuery(term);
    m_library->commitSearch();
}

void SongRecognizer::onProgressTick()
{
    if (!isActive() || !m_elapsedTimer.isValid()) {
        return;
    }
    const double totalMs = double(m_stepIntervalMs) * double(kTotalSteps);
    const double normalized = std::clamp(double(m_elapsedTimer.elapsed()) / std::max(1.0, totalMs), 0.0, 1.0);
    const double seconds = normalized * double(MicrophoneSource::kMaxSeconds);
    if (!qFuzzyCompare(1.0 + m_elapsedSeconds, 1.0 + seconds)) {
        m_elapsedSeconds = seconds;
        emit elapsedChanged();
    }
}

void SongRecognizer::onLookupStep()
{
    if (!isActive() || !m_source || !m_core) {
        return;
    }
    ++m_stepCount;
    const bool isFinal = m_stepCount >= kTotalSteps;
    QList<float> samples = m_source->snapshotSamples();
    const quint32 rate = m_source->sampleRate();

    if (isFinal) {
        if (m_elapsedSeconds != double(MicrophoneSource::kMaxSeconds)) {
            m_elapsedSeconds = double(MicrophoneSource::kMaxSeconds);
            emit elapsedChanged();
        }
        stopCapture();
    }

    if (samples.isEmpty()) {
        if (isFinal) {
            m_state = QStringLiteral("noMatch");
            emit changed();
        }
        return;
    }

    m_state = QStringLiteral("matching");
    emit changed();

    // Renew cancels any still-in-flight earlier progressive lookup.
    const CancelToken token = m_request.renew();
    detach(runLookup(std::move(samples), rate, isFinal, token));
}

QCoro::Task<> SongRecognizer::runLookup(QList<float> samples, quint32 sampleRate, bool isFinal, CancelToken token)
{
    QString response;
    try {
        response = co_await m_core->recognizeAudio(std::move(samples), sampleRate, m_locale, token);
        throwIfCancelled(token);
    } catch (const Cancelled &) {
        co_return;
    } catch (const SpotifyError &error) {
        if (isCancelled(token)) {
            co_return;
        }
        m_request.finish(token);
        stopCapture();
        m_errorMessage = error.message();
        m_state = QStringLiteral("error");
        emit changed();
        co_return;
    }

    m_request.finish(token);
    const QJsonObject obj = QJsonDocument::fromJson(response.toUtf8()).object();
    const bool matched = obj.value(QStringLiteral("matched")).toBool();
    const QString title = obj.value(QStringLiteral("title")).toString().trimmed();

    if (matched && !title.isEmpty()) {
        stopCapture();
        m_title = title;
        m_artist = obj.value(QStringLiteral("artist")).toString().trimmed();
        const QString cover = obj.value(QStringLiteral("coverUrl")).toString().trimmed();
        m_coverUrl = cover.startsWith(QLatin1StringView("https://")) ? QUrl(cover) : QUrl {};
        const QString share = obj.value(QStringLiteral("shareUrl")).toString().trimmed();
        m_shareUrl = share.startsWith(QLatin1StringView("https://")) ? share : QString {};
        m_query = obj.value(QStringLiteral("query")).toString().trimmed();
        if (m_query.isEmpty()) {
            m_query = m_artist.isEmpty() ? m_title : QStringLiteral("%1 %2").arg(m_title, m_artist);
        }
        m_state = QStringLiteral("matched");
        emit changed();
        co_return;
    }

    if (isFinal) {
        stopCapture();
        m_state = QStringLiteral("noMatch");
        emit changed();
        co_return;
    }

    if (isActive()) {
        m_state = QStringLiteral("listening");
        emit changed();
    }
}

} // namespace swiftify
