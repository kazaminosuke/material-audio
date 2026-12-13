// SPDX-License-Identifier: GPL-3.0-or-later
// Shared inference core for the documented TIFA fixed-phone interface:
// https://github.com/openvpi/TIFA/blob/v1.0.1/ONNX.md
// Independent implementation. No model weights, dictionaries or per-song data.
#include "inference.h"

#include <QtEndian>
#include <onnxruntime_cxx_api.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <stdexcept>

extern "C" {
#include <libswresample/swresample.h>
}

namespace tifa {
void require(bool ok, const char *message)
{
    if (!ok)
        throw std::runtime_error(message);
}

// Match ffmpeg's 16 -> 48 kHz mono S16 conversion, including filter tail.
QByteArray upsample(const QByteArray &pcm)
{
    static_assert(Q_BYTE_ORDER == Q_LITTLE_ENDIAN, "S16LE only");
    require(pcm.size() >= 3200 && pcm.size() <= maxSeconds * 32000 && pcm.size() % 2 == 0,
            "bad-audio-length");
    AVChannelLayout mono = AV_CHANNEL_LAYOUT_MONO;
    SwrContext *raw = nullptr;
    auto status = swr_alloc_set_opts2(&raw, &mono, AV_SAMPLE_FMT_S16, 48000,
                                     &mono, AV_SAMPLE_FMT_S16, 16000, 0, nullptr);
    auto release = [](SwrContext *s) { swr_free(&s); };
    std::unique_ptr<SwrContext, decltype(release)> state(raw, release);
    require(status >= 0 && raw && swr_init(raw) >= 0, "resample-init");
    const auto count = static_cast<int>(pcm.size() / 2);
    QByteArray audio(2 * (3 * count + 128), Qt::Uninitialized);
    const auto *src = reinterpret_cast<const uint8_t *>(pcm.constData());
    auto *dest = reinterpret_cast<uint8_t *>(audio.data());
    const int got = swr_convert(raw, &dest, 3 * count + 128, &src, count);
    require(got >= 0 && got <= 3 * count, "resample");
    dest += 2 * got;
    const int tail = swr_convert(raw, &dest, 3 * count + 128 - got, nullptr, 0);
    require(tail >= 0 && got + tail == 3 * count, "resample-length");
    audio.truncate(6 * count);
    return audio;
}

// Each supplied phone needs >= 1 frame. Even states are optional silence,
// odd ones are phones. A preceding vowel need not extend into a silence.
// Require the entire path rather than silently accepting a prefix.
std::vector<Span> align(const float *scores, int frames, int phones)
{
    require(phones > 0 && phones <= maxPhones && frames >= phones && frames <= 100 * maxSeconds,
            "duration-or-phone-count");
    const int states = phones * 2 + 1;
    std::vector<float> score(states, -std::numeric_limits<float>::infinity());
    std::vector<unsigned char> steps(frames * states);
    score[0] = 0;
    for (int t = 0; t < frames; ++t) {
        for (int s = states - 1; s > 0; --s) {
            const int allowed = s % 2 && s > 1 ? 2 : 1;
            int best = s;
            for (int j = 1; j <= allowed; ++j)
                if (score[s - j] > score[best])
                    best = s - j;
            steps[t * states + s] = static_cast<unsigned char>(s - best);
            score[s] = score[best];
            if (s % 2) {
                const float logit = scores[t * phones + s / 2];
                require(std::isfinite(logit) && std::abs(logit) <= 1.01f, "invalid-similarity");
                score[s] += logit;
            }
        }
    }
    int s = states - 1;
    if (score[s - 1] > score[s])
        --s;
    require(std::isfinite(score[s]), "no-path");
    std::vector<Span> spans(phones);
    for (int t = frames - 1; t >= 0; --t) {
        if (s % 2) {
            auto &span = spans[s / 2];
            span.begin = t;
            if (span.end == -1)
                span.end = t + 1;
        }
        s -= steps[t * states + s];
    }
    require(s == 0, "incomplete-path");
    for (int i = 0; i < phones; ++i) {
        auto &span = spans[i];
        require(0 <= span.begin && span.begin < span.end && span.end <= frames, "empty-span");
        for (int t = span.begin; t < span.end; ++t)
            span.mean += scores[t * phones + i];
        span.mean /= float(span.end - span.begin);
    }
    return spans;
}

struct Inference::Session {
    Ort::Env env{ORT_LOGGING_LEVEL_ERROR, "swiftify-tifa"};
    Ort::Session spec{nullptr};
    Ort::Session model{nullptr};
};

Inference::Inference(const QByteArray &front, const QByteArray &graph, int threads)
    : m_session(std::make_unique<Session>())
{
    Ort::SessionOptions options;
    options.SetIntraOpNumThreads(std::clamp(threads, 1, 3));
    options.SetInterOpNumThreads(1);
    options.SetExecutionMode(ExecutionMode::ORT_SEQUENTIAL);
    options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_BASIC);
    const auto load = [&](const QByteArray &bytes) {
        // Load checked bytes directly; the session cannot load external tensor paths.
        return Ort::Session(m_session->env, bytes.constData(), bytes.size(), options);
    };
    m_session->spec = load(front);
    m_session->model = load(graph);
}

Inference::~Inference() = default;

std::vector<Span> Inference::run(const QByteArray &pcm, std::vector<int64_t> phones)
{
    require(pcm.size() >= rate / 5 && pcm.size() <= 2 * rate * maxSeconds && pcm.size() % 2 == 0,
            "bad-audio-length");
    require(!phones.empty() && phones.size() <= maxPhones, "phone-count");
    const int samples = static_cast<int>(pcm.size() / 2);
    require(size_t(samples) >= phones.size() * frame, "insufficient-frames");
    std::vector<float> audio((samples + frame - 1) / frame * frame);
    float energy = 0;
    for (int t = 0; t < samples; ++t) {
        audio[t] = qFromLittleEndian<qint16>(pcm.constData() + 2 * t) / 32768.0f;
        energy += audio[t] * audio[t];
    }
    require(energy > samples * 1e-10f, "silent");
    auto mem = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    float seconds = float(samples) / rate;
    int64_t shape[]{1, static_cast<int64_t>(audio.size())};
    std::array front{
        Ort::Value::CreateTensor<float>(mem, audio.data(), audio.size(), shape, 2),
        Ort::Value::CreateTensor<float>(mem, &seconds, 1, shape, 1)};
    const char *audioNames[]{"waveform", "duration"};
    const char *outputNames[]{"spectrogram", "maskT"};
    auto features = m_session->spec.Run(Ort::RunOptions{nullptr}, audioNames, front.data(), 2, outputNames, 2);
    int64_t tokenShape[]{1, static_cast<int64_t>(phones.size())};
    auto valid = std::make_unique<bool[]>(phones.size());
    std::fill_n(valid.get(), phones.size(), true);
    std::array args{
        std::move(features[0]), std::move(features[1]),
        Ort::Value::CreateTensor<int64_t>(mem, phones.data(), phones.size(), tokenShape, 2),
        Ort::Value::CreateTensor<bool>(mem, valid.get(), phones.size(), tokenShape, 2)};
    const char *inputs[]{"spectrogram", "maskT", "tokens", "maskN"};
    const char *outputs[]{"similarities"};
    auto result = m_session->model.Run(Ort::RunOptions{nullptr}, inputs, args.data(), 4, outputs, 1);
    const auto dimensions = result[0].GetTensorTypeAndShapeInfo().GetShape();
    const int64_t capacity = static_cast<int64_t>(audio.size()) / frame;
    require(dimensions == std::vector<int64_t>{1, capacity, tokenShape[1]} &&
            args[1].GetTensorTypeAndShapeInfo().GetShape() == std::vector<int64_t>{1, capacity},
            "unexpected-shape");
    const auto mask = args[1].GetTensorData<bool>();
    const int frames = static_cast<int>(std::count(mask, mask + capacity, true));
    return align(result[0].GetTensorData<float>(), frames, static_cast<int>(phones.size()));
}
} // namespace tifa
