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

#include <QList>
#include <QMutex>
#include <QObject>
#include <QString>

#include <atomic>

#ifdef SWIFTIFY_DESKTOP_INTEGRATION
struct pa_context;
struct pa_stream;
struct pa_threaded_mainloop;
#endif

namespace swiftify {

/// Abstract mono microphone PCM capture source (transient RAM-only buffer,
/// bounded to 12 seconds at 16 kHz, never written to disk).
class MicrophoneSource : public QObject {
    Q_OBJECT

public:
    using QObject::QObject;
    ~MicrophoneSource() override = default;

    static constexpr quint32 kSampleRate = 16'000;
    static constexpr int kMaxSeconds = 12;
    static constexpr qsizetype kMaxSamples = qsizetype(kSampleRate) * kMaxSeconds;

    virtual bool start() = 0;
    virtual void stop() = 0;
    virtual bool isActive() const = 0;
    virtual quint32 sampleRate() const { return kSampleRate; }
    virtual QList<float> snapshotSamples() const = 0;
    virtual void clearBuffer() = 0;
    virtual QString errorString() const = 0;
    virtual bool permissionDenied() const { return false; }

signals:
    /// Normalized RMS microphone level in 0...1.
    void levelChanged(double level);
    void captureFailed(const QString &message, bool permissionDenied);
};

/// Linux PulseAudio/PipeWire microphone capture at 16 kHz mono f32, with a
/// clean unavailable stub on non-Linux builds.
class MicrophoneCapture : public MicrophoneSource {
    Q_OBJECT

public:
    explicit MicrophoneCapture(QObject *parent = nullptr);
    ~MicrophoneCapture() override;

    bool start() override;
    void stop() override;
    bool isActive() const override { return m_active.load(std::memory_order_acquire); }
    QList<float> snapshotSamples() const override;
    void clearBuffer() override;
    QString errorString() const override { return m_error; }
    bool permissionDenied() const override { return m_permissionDenied; }

    /// Computes a normalized perceptual RMS level in 0...1 from a PCM slice.
    static double computeLevel(const float *samples, qsizetype count);

private:
#ifdef SWIFTIFY_DESKTOP_INTEGRATION
    template <typename Done>
    bool waitFor(Done done, int timeoutMs = 2500);
    static void onContextState(pa_context *context, void *self);
    static void onStreamState(pa_stream *stream, void *self);
    static void onRead(pa_stream *stream, size_t bytes, void *self);

    pa_threaded_mainloop *m_mainloop = nullptr;
    pa_context *m_context = nullptr;
    pa_stream *m_stream = nullptr;
#endif
    mutable QMutex m_mutex;
    QList<float> m_samples;
    std::atomic<bool> m_active {false};
    QString m_error;
    bool m_permissionDenied = false;
};

} // namespace swiftify
