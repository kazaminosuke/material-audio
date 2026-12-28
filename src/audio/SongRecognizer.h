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

#pragma once

#include "audio/MicrophoneCapture.h"
#include "core/Async.h"

#include <QElapsedTimer>
#include <QObject>
#include <QString>
#include <QTimer>
#include <QUrl>
#include <QtQml/qqmlregistration.h>

#include <memory>

class QJSEngine;
class QQmlEngine;

namespace swiftify {

class LibraryStore;
class PlaybackController;
class PlaybackCore;

/// Captures up to 12 seconds of transient in-memory microphone audio,
/// runs progressive Shazam-compatible lookups at 3 s / 6 s / 9 s / 12 s
/// (cancelling earlier in-flight requests), and hands matched tracks off to
/// YouTube Music / catalogue search.
class SongRecognizer : public QObject {
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    /// "idle", "listening", "matching", "matched", "noMatch", "permissionDenied", "error"
    Q_PROPERTY(QString state READ state NOTIFY changed FINAL)
    Q_PROPERTY(bool active READ isActive NOTIFY changed FINAL)
    Q_PROPERTY(double level READ level NOTIFY levelChanged FINAL)
    Q_PROPERTY(double elapsedSeconds READ elapsedSeconds NOTIFY elapsedChanged FINAL)
    Q_PROPERTY(QString title READ title NOTIFY changed FINAL)
    Q_PROPERTY(QString artist READ artist NOTIFY changed FINAL)
    Q_PROPERTY(QUrl coverUrl READ coverUrl NOTIFY changed FINAL)
    Q_PROPERTY(QString shareUrl READ shareUrl NOTIFY changed FINAL)
    Q_PROPERTY(QString query READ query NOTIFY changed FINAL)
    Q_PROPERTY(QString errorMessage READ errorMessage NOTIFY changed FINAL)

public:
    SongRecognizer(PlaybackCore *core, PlaybackController *player, LibraryStore *library,
                   std::unique_ptr<MicrophoneSource> source = nullptr, QObject *parent = nullptr);
    ~SongRecognizer() override;
    static SongRecognizer *create(QQmlEngine *, QJSEngine *);

    QString state() const { return m_state; }
    bool isActive() const
    {
        return m_state == QLatin1StringView("listening") || m_state == QLatin1StringView("matching");
    }
    double level() const { return m_level; }
    double elapsedSeconds() const { return m_elapsedSeconds; }
    QString title() const { return m_title; }
    QString artist() const { return m_artist; }
    QUrl coverUrl() const { return m_coverUrl; }
    QString shareUrl() const { return m_shareUrl; }
    QString query() const { return m_query; }
    QString errorMessage() const { return m_errorMessage; }

    void setLocale(const QString &locale);
    /// Step interval for progressive 3 s / 6 s / 9 s / 12 s lookups (tests may shorten).
    void setStepIntervalMs(int intervalMs);

    Q_INVOKABLE void start();
    Q_INVOKABLE void stop();
    Q_INVOKABLE void cancel();
    Q_INVOKABLE void reset();
    Q_INVOKABLE void openInSearch();

signals:
    void changed();
    void levelChanged();
    void elapsedChanged();

private:
    static constexpr int kTotalSteps = 4;

    void onLookupStep();
    void onProgressTick();
    void stopCapture();
    void clearResult();
    QCoro::Task<> runLookup(QList<float> samples, quint32 sampleRate, bool isFinal, CancelToken token);

    PlaybackCore *m_core;
    PlaybackController *m_player;
    LibraryStore *m_library;
    std::unique_ptr<MicrophoneSource> m_source;

    QString m_locale = QStringLiteral("en");
    int m_stepIntervalMs = 3000;
    int m_stepCount = 0;

    QString m_state = QStringLiteral("idle");
    double m_level = 0.0;
    double m_elapsedSeconds = 0.0;
    QString m_title;
    QString m_artist;
    QUrl m_coverUrl;
    QString m_shareUrl;
    QString m_query;
    QString m_errorMessage;

    QTimer m_lookupTimer;
    QTimer m_progressTimer;
    QElapsedTimer m_elapsedTimer;
    TaskSlot m_request;
};

} // namespace swiftify
