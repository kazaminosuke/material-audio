// SPDX-License-Identifier: GPL-3.0-or-later
// Offline research probe for the documented TIFA fixed-phone interface:
// https://github.com/openvpi/TIFA/blob/v1.0.1/ONNX.md
// Independent implementation. No model weights, dictionaries or per-song data.
#include "lyrics.h"
#include <QCryptographicHash>
#include <QFileInfo>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QtEndian>

#include <onnxruntime_cxx_api.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <limits>
#include <memory>
#include <stdexcept>
#include <vector>
#include <sys/resource.h>

namespace tifa {
constexpr auto graphSha = "c6184e27a183a520e1d9511bbb11382350546119e4a85f9f302652683814f8b6";
constexpr int rate = 48'000;
constexpr int frame = 480;

void require(bool ok, const char *message)
{
    if (!ok)
        throw std::runtime_error(message);
}

QByteArray verified(const QString &path, qint64 size, const char *digest)
{
    QFile file(path);
    const auto asset = QFileInfo(file).fileName().toLatin1();
    auto fail = [&](const char *why) { throw std::runtime_error((why + asset).constData()); };
    if (!QFileInfo(file).isFile() || !file.open(QIODevice::ReadOnly))
        fail("missing-file:");
    if (file.size() != size)
        fail("bad-size:");
    const auto bytes = file.read(size);
    if (bytes.size() != size ||
            QCryptographicHash::hash(bytes, QCryptographicHash::Sha256).toHex() != digest)
        fail("checksum-failed:");
    return bytes;
}

struct Span {
    int begin = -1;
    int end = -1;
};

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
    return spans;
}

void selfTest()
{
    constexpr float a[]{-1, -1, 0.8f, -1, 0.8f, -1, -1, -1, -1, 0.6f, -1, -1};
    auto p = align(a, 6, 2);
    require(p[0].begin == 1 && p[0].end == 3 && p[1].begin == 4 && p[1].end == 5,
            "silence-path");
    constexpr float b[]{1, -1, -1, 1};
    p = align(b, 2, 2);
    require(p[0].begin == 0 && p[0].end == 1 && p[1].begin == 1 && p[1].end == 2,
            "contiguous-path");
    bool rejected = false;
    try { align(a, 1, 2); } catch (const std::runtime_error &) { rejected = true; }
    require(rejected, "length-check");
    constexpr float nan = std::numeric_limits<float>::quiet_NaN();
    rejected = false;
    try { align(&nan, 1, 1); } catch (const std::runtime_error &) { rejected = true; }
    require(rejected, "nan-check");
}

QByteArray graph(const QString &dir)
{
    return verified(dir + "/model.onnx", 159793944, graphSha);
}

QByteArray spectrogram(const QString &dir)
{
    return verified(dir + "/spectrogram.onnx", 339494,
        "d700a2dd14eae66015baeac0a038e11620a81633d73c32411bfaa14c5a0d5f3c");
}

QJsonObject vocabulary(const QString &dir)
{
    return QJsonDocument::fromJson(verified(dir + "/vocabulary.json", 4115,
        "644c85ac28cfe4f26fcf60de5a6d1fe192c11a6a837746119ef2dbc6dac9246c"))
        .object().value("symbols").toObject();
}

QJsonObject measure(const QString &dir, bool lyrics)
{
    QFile input;
    require(input.open(stdin, QIODevice::ReadOnly), "stdin");
    const auto header = input.readLine(16385);
    require(header.endsWith('\n'), "bad-header");
    const auto request = QJsonDocument::fromJson(header).object();
    require(request.size() == 2 && request.contains("samples") &&
            request.contains(lyrics ? "lines" : "phones"), "bad-request");
    const auto parsed = lyrics ? loadDictionaries(dir).parse(request.value("lines").toArray()) : Text{};
    const auto names = lyrics ? parsed.phones : request.value("phones").toArray();
    require(!names.empty() && names.size() <= maxPhones, "phone-count");
    const auto symbols = vocabulary(dir);
    std::vector<int64_t> phones;
    for (const auto name : names) {
        const auto symbol = name.toString();
        const int code = symbols.value(symbol).toInt();
        require((symbol.startsWith("ja/") || symbol.startsWith("en/")) && code >= 6 && code < 256,
                "unsupported-phone");
        phones.push_back(code);
    }
    QByteArray pcm;
    const int samplesIn = request.value("samples").toInt(-1);
    const int sampleRate = lyrics ? 16000 : rate;
    require(samplesIn >= sampleRate / 10 && samplesIn <= sampleRate * maxSeconds, "bad-audio-length");
    const int maxBytes = samplesIn * 2;
    while (pcm.size() <= maxBytes) {
        const auto block = input.read(std::min<qsizetype>(maxBytes + 1 - pcm.size(), 65536));
        if (block.isEmpty()) {
            require(input.error() == QFileDevice::NoError, "audio-read-error");
            break;
        }
        pcm.append(block);
    }
    require(pcm.size() == maxBytes, "bad-audio-length");
    if (lyrics)
        pcm = upsample(pcm);
    const int samples = static_cast<int>(pcm.size() / 2);
    require(size_t(samples) >= phones.size() * frame, "insufficient-frames");
    std::vector<float> audio((samples + frame - 1) / frame * frame);
    float energy = 0;
    for (int t = 0; t < samples; ++t) {
        audio[t] = qFromLittleEndian<qint16>(pcm.constData() + 2 * t) / 32768.0f;
        energy += audio[t] * audio[t];
    }
    require(energy > samples * 1e-10f, "silent");
    auto env = Ort::Env(ORT_LOGGING_LEVEL_ERROR, "swiftify-tifa");
    Ort::SessionOptions options;
    options.SetIntraOpNumThreads(3);
    options.SetInterOpNumThreads(1);
    options.SetExecutionMode(ExecutionMode::ORT_SEQUENTIAL);
    options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_BASIC);
    const auto load = [&](const QByteArray &bytes) {
        // Load checked bytes directly; the session cannot load external tensor paths.
        return Ort::Session(env, bytes.constData(), bytes.size(), options);
    };
    auto spec = load(spectrogram(dir));
    auto model = load(graph(dir));
    auto mem = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    float seconds = float(samples) / rate;
    int64_t shape[]{1, static_cast<int64_t>(audio.size())};
    std::array front{
        Ort::Value::CreateTensor<float>(mem, audio.data(), audio.size(), shape, 2),
        Ort::Value::CreateTensor<float>(mem, &seconds, 1, shape, 1)};
    const char *audioNames[]{"waveform", "duration"};
    const char *outputNames[]{"spectrogram", "maskT"};
    auto features = spec.Run(Ort::RunOptions{nullptr}, audioNames, front.data(), 2, outputNames, 2);
    int64_t tokenShape[]{1, static_cast<int64_t>(phones.size())};
    auto valid = std::make_unique<bool[]>(phones.size());
    std::fill_n(valid.get(), phones.size(), true);
    std::array args{
        std::move(features[0]), std::move(features[1]),
        Ort::Value::CreateTensor<int64_t>(mem, phones.data(), phones.size(), tokenShape, 2),
        Ort::Value::CreateTensor<bool>(mem, valid.get(), phones.size(), tokenShape, 2)};
    const char *inputs[]{"spectrogram", "maskT", "tokens", "maskN"};
    const char *outputs[]{"similarities"};
    auto result = model.Run(Ort::RunOptions{nullptr}, inputs, args.data(), 4, outputs, 1);
    const auto dimensions = result[0].GetTensorTypeAndShapeInfo().GetShape();
    const int64_t capacity = static_cast<int64_t>(audio.size()) / frame;
    require(dimensions == std::vector<int64_t>{1, capacity, tokenShape[1]} &&
            args[1].GetTensorTypeAndShapeInfo().GetShape() == std::vector<int64_t>{1, capacity},
            "unexpected-shape");
    const auto mask = args[1].GetTensorData<bool>();
    const int frames = static_cast<int>(std::count(mask, mask + capacity, true));
    const auto spans = align(result[0].GetTensorData<float>(), frames, static_cast<int>(phones.size()));
    QJsonArray boundaries;
    int previous = 0;
    for (const auto &span : spans) {
        const int begin = 10 * span.begin, end = std::min(samples / 48, 10 * span.end);
        require(previous <= begin && begin < end, "invalid-boundary");
        boundaries.append(QJsonArray{begin, end});
        previous = end;
    }
    struct rusage resources{};
    require(getrusage(RUSAGE_SELF, &resources) == 0, "memory-measurement");
    QJsonObject report{{"peak_kib", qint64(resources.ru_maxrss)}, {"spans", boundaries}};
    if (lyrics)
        report.insert("lines", parsed.project(boundaries));
    return report;
}
} // namespace tifa

int main(int argc, char **argv)
{
    using namespace tifa;
    try {
        const auto flag = argc >= 2 ? QString::fromLocal8Bit(argv[1]) : QString();
        if (argc == 2 && flag == "--self-test") {
            selfTest();
            testLyrics();
            return 0;
        }
        const bool check = flag == "--check", lyrics = flag == "--lyrics";
        require((check || lyrics) ? argc == 3 : argc == 2 && !flag.startsWith("-"),
                "usage: tifa-boundaries [--check|--lyrics] MODEL_DIRECTORY");
        const auto dir = QString::fromLocal8Bit(argv[argc - 1]);
        QJsonObject obj;
        if (check) {
            loadDictionaries(dir);
            vocabulary(dir);
            spectrogram(dir);
            graph(dir);
            obj.insert("assets", "verified");
        } else {
            obj = measure(dir, lyrics);
        }
        obj.insert("model", "openvpi/TIFA-1.0-ST");
        obj.insert("license", "CC-BY-NC-SA-4.0");
        obj.insert("export", "TextGrid2oto-v0.1.1");
        obj.insert("graph_sha256", graphSha);
        obj.insert("device", "cpu");
        const auto result = QJsonDocument(obj).toJson(QJsonDocument::Compact);
        std::puts(result.constData());
        return 0;
    } catch (const Ort::Exception &e) {
        std::fprintf(stderr, "onnx-runtime-error:%d\n", int(e.GetOrtErrorCode()));
    } catch (const std::exception &e) {
        std::fprintf(stderr, "%s\n", e.what());
    }
    return 1;
}
