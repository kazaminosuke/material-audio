// SPDX-License-Identifier: GPL-3.0-or-later
// Independent decoder for wolfgitpr/HubertFA v0.0.7. No model or lexicon bundled.
// Only existing phones are aligned. Neither ASR nor the upstream Python decoder.
#include <QCryptographicHash>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QtEndian>
#include <onnxruntime_cxx_api.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <ctime>
#include <limits>
#include <stdexcept>
#include <vector>
#include <sys/resource.h>

namespace {
constexpr int hop = 441; // samples per 10 ms at 44.1 kHz
constexpr int maxFrames = 30000, maxPhones = 2048;
constexpr int labels = 144;
constexpr auto modelSha = "4722c13e1d5c1d740ec69c9121f5ec37a88d534aba7637bafb480208be170183";
using Clock = std::chrono::steady_clock;

void require(bool condition, const char *why)
{
    if (!condition)
        throw std::runtime_error(why);
}

QByteArray verified(const QString &path, int length, const char *hash)
{
    const QFileInfo info(path);
    QFile file(path);
    require(info.isFile() && !info.isSymLink() && file.open(QIODevice::ReadOnly)
            && file.size() == length, "missing-or-invalid-asset");
    const auto bytes = file.read(length);
    require(bytes.size() == length &&
            QCryptographicHash::hash(bytes, QCryptographicHash::Sha256).toHex() == hash,
            "asset-checksum");
    return bytes;
}

struct Frame {
    float logit[labels]{};
    float edge = 0;
};

// Even states are optional gaps (label zero); odd states must each occupy a frame.
// Phone logits replace similarities. The log odds for a change at this frame
// differentiate repeated occurrences of the same phone even without intervening silence.
QJsonArray decode(const std::vector<Frame> &frames, const std::vector<int> &ids, int duration)
{
    require(!ids.empty() && ids.size() <= maxPhones && frames.size() >= ids.size()
            && frames.size() <= maxFrames, "duration-or-phones");
    for (int id : ids)
        require(id >= 1 && id <= 80, "unsupported-phone");
    const int states = int(ids.size()) * 2 + 1;
    std::vector<float> cost(states, -std::numeric_limits<float>::infinity());
    std::vector<unsigned char> path(frames.size() * states);
    cost[0] = 0;
    for (size_t t = 0; t < frames.size(); ++t) {
        const auto &frame = frames[t];
        const auto valid = [](float x) { return std::isfinite(x) && std::abs(x) < 1e4f; };
        require(valid(frame.edge) && std::all_of(frame.logit, frame.logit + labels, valid), "logits");
        // A common per-frame log-softmax normalizer cancels in all paths.
        for (int s = states - 1; s > 0; --s) {
            int previous = s - 1;
            if (s > 1 && s % 2 && cost[s - 2] > cost[s - 1])
                previous = s - 2;
            const float move = cost[previous] + frame.edge;
            if (move > cost[s]) {
                cost[s] = move;
                path[t * states + s] = static_cast<unsigned char>(s - previous);
            }
            cost[s] += frame.logit[s % 2 ? ids[s / 2] : 0];
        }
        cost[0] += frame.logit[0];
    }
    int s = states - 1;
    if (cost[s - 1] > cost[s])
        --s;
    require(std::isfinite(cost[s]), "no-path");
    QJsonArray spans;
    int end = duration;
    for (int t = int(frames.size()) - 1; t >= 0; --t) {
        const int step = path[t * states + s];
        if (!step)
            continue;
        if (s % 2) {
            require(10 * t < end, "invalid-span");
            spans.prepend(QJsonArray{10 * t, end});
        }
        end = 10 * t;
        s -= step;
    }
    require(!s && spans.size() == qsizetype(ids.size()), "incomplete-path");
    return spans;
}

// The acoustic network sees audio only. Keep 2 s of context on either side
// of each 12 s tile; never independently align the text at a tile boundary.
std::vector<Frame> predict(Ort::Session &model, std::vector<float> &audio)
{
    constexpr int block = 1200, overlap = 200;
    const int frames = int(audio.size()) / hop;
    std::vector<Frame> result(frames);
    const auto memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    const char *inputs[]{"waveform"};
    const char *outputs[]{"ph_frame_logits", "ph_edge_logits"};
    for (int start = 0; start < frames; start += block) {
        const int stop = std::min(start + block, frames);
        const int left = std::max(0, start - overlap);
        const int right = std::min(frames, stop + overlap);
        const int count = right - left;
        int64_t shape[]{1, count * hop};
        auto tensor = Ort::Value::CreateTensor<float>(
            memory, audio.data() + left * hop, count * hop, shape, 2);
        auto values = model.Run(Ort::RunOptions{nullptr}, inputs, &tensor, 1, outputs, 2);
        // The centered spectrogram has one extra frame at the right endpoint.
        const int width = count + 1;
        require(values[0].GetTensorTypeAndShapeInfo().GetShape() == std::vector<int64_t>{1, labels, width}
                && values[1].GetTensorTypeAndShapeInfo().GetShape() == std::vector<int64_t>{1, width},
                "output-shape");
        const float *phone = values[0].GetTensorData<float>();
        const float *edge = values[1].GetTensorData<float>();
        for (int t = start; t < stop; ++t) {
            result[t].edge = edge[t - left];
            for (int i = 0; i < labels; ++i)
                result[t].logit[i] = phone[i * width + t - left];
        }
    }
    return result;
}

QJsonObject measure(const QString &dir, bool twice)
{
    const auto begin = Clock::now();
    const auto cpu = std::clock();
    const auto vocab = QJsonDocument::fromJson(verified(dir + "/hfa-vocab.json", 4093,
        "0c581e79b2feaea6c5615e1c2620cabfc7a5f07cea74df5c331e5c81210f8115"))
        .object().value("vocab").toObject();
    QFile pipe;
    require(pipe.open(stdin, QIODevice::ReadOnly), "stdin");
    const auto header = pipe.readLine(32769);
    require(header.endsWith('\n'), "bad-header");
    const auto request = QJsonDocument::fromJson(header).object();
    const auto names = request.value("phones").toArray();
    const int samples = request.value("samples").toInt(-1);
    require(request.size() == 2 && !names.empty() && names.size() <= maxPhones
            && samples >= hop * 10 && samples <= hop * maxFrames
            && samples >= hop * names.size(), "bad-request");
    std::vector<int> ids;
    for (const auto entry : names) {
        const int id = vocab.value(entry.toString()).toInt(-1);
        require(id >= 1 && id <= 80, "unsupported-phone");
        ids.push_back(id);
    }
    QByteArray pcm;
    pcm.reserve(2 * samples);
    while (pcm.size() <= 2 * samples) {
        const auto part = pipe.read(std::min<qsizetype>(65536, 2 * samples + 1 - pcm.size()));
        if (part.isEmpty()) {
            require(pipe.error() == QFileDevice::NoError, "audio-read");
            break;
        }
        pcm.append(part);
    }
    require(pcm.size() == 2 * samples, "bad-length");
    // Preserve sub-10 ms trailing audio. Very short partial last frames are
    // rounded up only if there is at least 1 ms left for the reported span.
    const int ms = samples * 10 / hop;
    std::vector<float> audio(((ms + 9) / 10) * hop);
    double energy = 0;
    for (int i = 0; i < std::min(int(audio.size()), samples); ++i) {
        audio[i] = qFromLittleEndian<qint16>(pcm.constData() + i * 2) / 32768.f;
        energy += audio[i] * audio[i];
    }
    require(energy > samples * 1e-10, "silent");

    Ort::Env env(ORT_LOGGING_LEVEL_ERROR, "swiftify-hfa");
    Ort::SessionOptions options;
    options.SetIntraOpNumThreads(3);
    options.SetInterOpNumThreads(1);
    options.SetExecutionMode(ExecutionMode::ORT_SEQUENTIAL);
    options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_BASIC);
    auto load = [&]() {
        const auto bytes = verified(dir + "/hfa.onnx", 415220874, modelSha);
        return Ort::Session(env, bytes.constData(), bytes.size(), options);
    };
    auto model = load();
    auto run = [&]() { return decode(predict(model, audio), ids, ms); };
    const auto spans = run();
    const auto first = Clock::now();
    const auto cpuEnd = std::clock();
    QJsonObject result{{"model", "wolfgitpr/HubertFA-v0.0.7"}, {"device", "cpu"},
                       {"sha256", modelSha}, {"spans", spans},
                       {"cold_s", std::chrono::duration<double>(first - begin).count()},
                       {"cpu_s", double(cpuEnd - cpu) / CLOCKS_PER_SEC}};
    if (twice) {
        const auto start = Clock::now();
        require(run() == spans, "non-reproducible");
        result.insert("warm_s", std::chrono::duration<double>(Clock::now() - start).count());
    }
    struct rusage usage{};
    require(!getrusage(RUSAGE_SELF, &usage), "rss");
    result.insert("peak_kib", qint64(usage.ru_maxrss));
    return result;
}

void test()
{
    std::vector<Frame> frames(8);
    for (int i : {1, 2, 3, 4, 6, 7})
        frames[i].logit[44] = 4;
    frames[0].logit[0] = frames[5].logit[0] = 5;
    frames[3].edge = 3;
    require(decode(frames, {44, 44, 44}, 78) == QJsonArray{
        QJsonArray{10, 30}, QJsonArray{30, 50}, QJsonArray{60, 78}}, "silence-repeat");
    auto rejected = [&](const std::vector<int> &ids) {
        try {
            decode(frames, ids, 80);
        } catch (const std::runtime_error &) {
            return true;
        }
        return false;
    };
    require(rejected({}) && rejected({0}) && rejected({81})
            && rejected(std::vector<int>(9, 44)), "phone-guard");
    frames.back().edge = std::numeric_limits<float>::quiet_NaN();
    require(rejected({44}), "edge-guard");
}
} // namespace

int main(int argc, char **argv)
{
    try {
        const auto option = argc > 1 ? QString::fromLocal8Bit(argv[1]) : QString();
        if (argc == 2 && option == "--self-test") {
            test();
            return 0;
        }
        require((argc == 2 && !option.startsWith('-')) || (argc == 3 && option == "--repeat"),
                "usage: hfa-boundaries [--repeat] MODEL_DIRECTORY");
        const auto obj = measure(QString::fromLocal8Bit(argv[argc - 1]), argc == 3);
        std::puts(QJsonDocument(obj).toJson(QJsonDocument::Compact).constData());
        return 0;
    } catch (const Ort::Exception &error) {
        std::fprintf(stderr, "onnx-runtime-error:%d\n", int(error.GetOrtErrorCode()));
    } catch (const std::exception &error) {
        std::fprintf(stderr, "%s\n", error.what());
    }
    return 1;
}
