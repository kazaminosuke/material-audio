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

#include "audio/MicrophoneCapture.h"

#include <QElapsedTimer>
#include <QMetaObject>
#include <QMutexLocker>
#include <QPointer>

#include <algorithm>
#include <cmath>

#ifdef SWIFTIFY_DESKTOP_INTEGRATION
#include <pulse/pulseaudio.h>
#endif

namespace swiftify {

MicrophoneCapture::MicrophoneCapture(QObject *parent)
    : MicrophoneSource(parent)
{
}

MicrophoneCapture::~MicrophoneCapture()
{
    stop();
}

double MicrophoneCapture::computeLevel(const float *samples, qsizetype count)
{
    if (!samples || count <= 0) {
        return 0.0;
    }
    double sumSq = 0.0;
    qsizetype valid = 0;
    for (qsizetype i = 0; i < count; ++i) {
        const float s = samples[i];
        if (!std::isfinite(s)) {
            continue;
        }
        const double clamped = std::clamp(double(s), -1.0, 1.0);
        sumSq += clamped * clamped;
        ++valid;
    }
    if (valid == 0) {
        return 0.0;
    }
    const double rms = std::sqrt(sumSq / double(valid));
    // Perceptual curve so room-level music visibly drives the mic ring.
    return std::clamp(std::sqrt(rms) * 1.35, 0.0, 1.0);
}

QList<float> MicrophoneCapture::snapshotSamples() const
{
    QMutexLocker locker(&m_mutex);
    return m_samples;
}

void MicrophoneCapture::clearBuffer()
{
    QMutexLocker locker(&m_mutex);
    m_samples.clear();
    m_samples.squeeze();
}

#ifdef SWIFTIFY_DESKTOP_INTEGRATION

template <typename Done>
bool MicrophoneCapture::waitFor(Done done, int timeoutMs)
{
    pa_mainloop_api *api = pa_threaded_mainloop_get_api(m_mainloop);
    timeval deadline {};
    pa_timeval_add(pa_gettimeofday(&deadline), pa_usec_t(timeoutMs) * PA_USEC_PER_MSEC);
    pa_time_event *timer = api->time_new(
        api, &deadline,
        [](pa_mainloop_api *, pa_time_event *, const timeval *, void *self) {
            pa_threaded_mainloop_signal(static_cast<MicrophoneCapture *>(self)->m_mainloop, 0);
        },
        this);
    QElapsedTimer waited;
    waited.start();
    bool ok = true;
    while (!done()) {
        const pa_context_state_t state = pa_context_get_state(m_context);
        if (state == PA_CONTEXT_FAILED || state == PA_CONTEXT_TERMINATED || waited.elapsed() >= timeoutMs) {
            ok = false;
            break;
        }
        pa_threaded_mainloop_wait(m_mainloop);
    }
    api->time_free(timer);
    return ok;
}

void MicrophoneCapture::onContextState(pa_context *, void *self)
{
    auto *capture = static_cast<MicrophoneCapture *>(self);
    if (capture->m_mainloop) {
        pa_threaded_mainloop_signal(capture->m_mainloop, 0);
    }
}

void MicrophoneCapture::onStreamState(pa_stream *stream, void *self)
{
    auto *capture = static_cast<MicrophoneCapture *>(self);
    const pa_stream_state_t state = pa_stream_get_state(stream);
    if (capture->m_mainloop) {
        pa_threaded_mainloop_signal(capture->m_mainloop, 0);
    }
    if ((state == PA_STREAM_FAILED || state == PA_STREAM_TERMINATED)
        && capture->m_active.load(std::memory_order_acquire)) {
        const int err = capture->m_context ? pa_context_errno(capture->m_context) : PA_OK;
        const bool denied = err == PA_ERR_ACCESS;
        const QString message = err != PA_OK
            ? QString::fromUtf8(pa_strerror(err))
            : QStringLiteral("Microphone stream ended unexpectedly.");
        QPointer<MicrophoneCapture> guard(capture);
        QMetaObject::invokeMethod(
            capture,
            [guard, message, denied] {
                if (guard && guard->isActive()) {
                    emit guard->captureFailed(message, denied);
                }
            },
            Qt::QueuedConnection);
    }
}

void MicrophoneCapture::onRead(pa_stream *stream, size_t, void *self)
{
    auto *capture = static_cast<MicrophoneCapture *>(self);
    const void *data = nullptr;
    size_t bytes = 0;
    double latestLevel = -1.0;

    while (pa_stream_readable_size(stream) > 0) {
        if (pa_stream_peek(stream, &data, &bytes) < 0 || bytes == 0) {
            break;
        }
        const qsizetype count = qsizetype(bytes / sizeof(float));
        if (data && count > 0) {
            const auto *floats = static_cast<const float *>(data);
            latestLevel = computeLevel(floats, count);
            QMutexLocker locker(&capture->m_mutex);
            const qsizetype incoming = std::min(count, kMaxSamples);
            const float *src = floats + (count - incoming);
            if (capture->m_samples.size() + incoming > kMaxSamples) {
                const qsizetype drop = capture->m_samples.size() + incoming - kMaxSamples;
                capture->m_samples.remove(0, drop);
            }
            const qsizetype oldSize = capture->m_samples.size();
            capture->m_samples.resize(oldSize + incoming);
            std::copy_n(src, incoming, capture->m_samples.data() + oldSize);
        }
        pa_stream_drop(stream);
    }

    if (latestLevel >= 0.0 && capture->m_active.load(std::memory_order_acquire)) {
        QPointer<MicrophoneCapture> guard(capture);
        QMetaObject::invokeMethod(
            capture,
            [guard, latestLevel] {
                if (guard && guard->isActive()) {
                    emit guard->levelChanged(latestLevel);
                }
            },
            Qt::QueuedConnection);
    }
}

bool MicrophoneCapture::start()
{
    stop();
    m_error.clear();
    m_permissionDenied = false;

    m_mainloop = pa_threaded_mainloop_new();
    if (!m_mainloop) {
        m_error = QStringLiteral("Could not initialize audio capture.");
        return false;
    }

    pa_proplist *properties = pa_proplist_new();
    pa_proplist_sets(properties, PA_PROP_APPLICATION_NAME, "Material Audio");
    pa_proplist_sets(properties, PA_PROP_APPLICATION_ICON_NAME, "swiftify");
    pa_proplist_sets(properties, PA_PROP_MEDIA_ROLE, "music");
    m_context = pa_context_new_with_proplist(pa_threaded_mainloop_get_api(m_mainloop), "Material Audio", properties);
    pa_proplist_free(properties);
    if (!m_context) {
        stop();
        m_error = QStringLiteral("Could not create audio capture context.");
        return false;
    }

    pa_context_set_state_callback(m_context, &MicrophoneCapture::onContextState, this);
    if (pa_context_connect(m_context, nullptr, PA_CONTEXT_NOFLAGS, nullptr) < 0
        || pa_threaded_mainloop_start(m_mainloop) < 0) {
        stop();
        m_error = QStringLiteral("Could not connect to the audio server.");
        return false;
    }

    pa_threaded_mainloop_lock(m_mainloop);
    auto failLocked = [this](const QString &fallback, bool checkErrno) {
        if (checkErrno && m_context) {
            const int err = pa_context_errno(m_context);
            if (err == PA_ERR_ACCESS) {
                m_permissionDenied = true;
            }
            if (err != PA_OK) {
                m_error = QString::fromUtf8(pa_strerror(err));
            }
        }
        if (m_error.isEmpty()) {
            m_error = fallback;
        }
        pa_threaded_mainloop_unlock(m_mainloop);
        stop();
        return false;
    };

    if (!waitFor([this] { return pa_context_get_state(m_context) == PA_CONTEXT_READY; })) {
        return failLocked(QStringLiteral("Could not connect to the audio server."), true);
    }

    pa_sample_spec spec {PA_SAMPLE_FLOAT32NE, kSampleRate, 1};
    m_stream = pa_stream_new(m_context, "Song Recognition", &spec, nullptr);
    if (!m_stream) {
        return failLocked(QStringLiteral("Could not open the microphone stream."), true);
    }

    pa_stream_set_state_callback(m_stream, &MicrophoneCapture::onStreamState, this);
    pa_stream_set_read_callback(m_stream, &MicrophoneCapture::onRead, this);

    pa_buffer_attr attr {};
    attr.maxlength = uint32_t(-1);
    attr.fragsize = uint32_t(pa_usec_to_bytes(50'000, &spec));

    if (pa_stream_connect_record(m_stream, nullptr, &attr, PA_STREAM_ADJUST_LATENCY) < 0
        || !waitFor([this] {
               const pa_stream_state_t st = pa_stream_get_state(m_stream);
               return st == PA_STREAM_READY || st == PA_STREAM_FAILED || st == PA_STREAM_TERMINATED;
           })
        || pa_stream_get_state(m_stream) != PA_STREAM_READY) {
        return failLocked(QStringLiteral("No microphone input is available."), true);
    }

    {
        QMutexLocker locker(&m_mutex);
        m_samples.clear();
        m_samples.reserve(kMaxSamples);
    }
    m_active.store(true, std::memory_order_release);
    pa_threaded_mainloop_unlock(m_mainloop);
    return true;
}

void MicrophoneCapture::stop()
{
    m_active.store(false, std::memory_order_release);
    if (m_mainloop) {
        pa_threaded_mainloop_lock(m_mainloop);
        if (m_stream) {
            pa_stream_set_read_callback(m_stream, nullptr, nullptr);
            pa_stream_set_state_callback(m_stream, nullptr, nullptr);
            pa_stream_disconnect(m_stream);
            pa_stream_unref(m_stream);
            m_stream = nullptr;
        }
        if (m_context) {
            pa_context_set_state_callback(m_context, nullptr, nullptr);
            pa_context_disconnect(m_context);
            pa_context_unref(m_context);
            m_context = nullptr;
        }
        pa_threaded_mainloop_unlock(m_mainloop);
        pa_threaded_mainloop_stop(m_mainloop);
        pa_threaded_mainloop_free(m_mainloop);
        m_mainloop = nullptr;
    } else if (m_context) {
        pa_context_unref(m_context);
        m_context = nullptr;
    }
    clearBuffer();
}

#else

bool MicrophoneCapture::start()
{
    stop();
    m_permissionDenied = false;
    m_error = QStringLiteral("Microphone capture is not supported on this platform.");
    return false;
}

void MicrophoneCapture::stop()
{
    m_active.store(false, std::memory_order_release);
    clearBuffer();
}

#endif

} // namespace swiftify
