// SPDX-License-Identifier: GPL-3.0-or-later
// Offline Linux comparison adapter for tifa.cpp 0.2.0. No text or path from stdin.
#include <tifa_ggml/model.h>
#include <tifa_ggml/version.h>

#include <QCryptographicHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QtEndian>

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fcntl.h>
#include <string_view>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>

namespace {
using Clock = std::chrono::steady_clock;
struct Pin {
    const char* name;
    qint64 bytes;
    const char* hash;
};
constexpr Pin pins[] = {
    {"TIFA-1.0-ST-F32.gguf", 158460224, "39d06d1318d3bccc9ea4cd1146dc5e1cd935880c86524b6a0b1dd2cc146dfb9e"},
    {"TIFA-1.0-ST-F16.gguf", 86329664, "66dcc8096d2cb3c93cce683e172def4a0a8836f77f05263d00f383b658f18cc8"},
    {"TIFA-1.0-ST-Q8_0.gguf", 52537664, "1557c7762101af2adb3744025182fdf09d158a9615d4490088a18b1a6126d3ef"},
    {"TIFA-1.0-ST-Q4_0.gguf", 34515264, "9b78c966f0f7def0cc0419ff71e9326258762db0c34964d5d121586a42cdaf3a"},
    {"TIFA-1.0-F32.gguf", 158460192, "918d58add1a152a4a8f240dc867a4cda8bc4a96428809f4d7e5108accbaa24ed"},
    {"TIFA-1.0-F16.gguf", 86329632, "2ad209a04548be5fa8be360d9995df214c79f3dcb41d01cf5f30499c33c18ab2"},
    {"TIFA-1.0-Q8_0.gguf", 52537632, "be2610a64ef2d35bc38022873b12ef090d715469aecb8191c256360f27f96d23"},
    {"TIFA-1.0-Q4_0.gguf", 34515232, "8ad40c28b032902c9fb1f6a87765f782ab9e583b0ff0d285ddc2c5c80b2c673c"},
};
constexpr int rate = 48000;
constexpr int hop = 480;

struct Failure { const char* reason; };

void require(bool valid, const char* reason) {
    if (!valid)
        throw Failure{reason};
}

class FileDescriptor {
public:
    explicit FileDescriptor(int value) : fd(value) { require(fd >= 0, "file-open"); }
    ~FileDescriptor() { close(fd); }
    FileDescriptor(const FileDescriptor&) = delete;
    FileDescriptor& operator=(const FileDescriptor&) = delete;
    const int fd;
};

// ggml accepts paths, not buffers. Copy exactly the bytes we hash to a private
// sealed descriptor so a replacement cannot reach the parser after validation.
tifa_ggml::Model load(const char* path, const Pin& pin) {
    FileDescriptor input(open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW));
    struct stat st{};
    require(fstat(input.fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size == pin.bytes, "model-size");
    FileDescriptor mem(memfd_create("tifa", MFD_CLOEXEC | MFD_ALLOW_SEALING));
    QCryptographicHash digest(QCryptographicHash::Sha256);
    std::array<char, 65536> chunk;
    for (qint64 left = pin.bytes; left > 0;) {
        auto n = read(input.fd, chunk.data(), std::min<qint64>(left, chunk.size()));
        require(n > 0 && write(mem.fd, chunk.data(), n) == n, "model-copy");
        digest.addData(QByteArrayView(chunk.data(), n));
        left -= n;
    }
    require(digest.result().toHex() == pin.hash, "model-sha256");
    require(fcntl(mem.fd, F_ADD_SEALS, F_SEAL_WRITE | F_SEAL_SEAL | F_SEAL_GROW | F_SEAL_SHRINK) == 0,
            "model-seal");
    return tifa_ggml::Model::load("/proc/self/fd/" + std::to_string(mem.fd));
}

QJsonObject align(tifa_ggml::Model& model, const QJsonObject& input) {
    int samples = input["samples"].toInt(-1);
    const QJsonArray labels = input["phones"].toArray();
    // This is a guard on *one inference window*, not a song-length limit.
    require(input.size() == 2 && samples >= rate / 10 && samples <= rate * 36, "samples");
    require(!labels.empty() && labels.size() <= 768 && labels.size() <= (samples + hop - 1) / hop, "phones");
    tifa_ggml::AlignRequest req;
    for (const auto& p : labels) {
        auto name = p.toString().toStdString();
        int token = model.resolve_symbol(name, {});
        require(name.size() <= 24 && token >= 0 && token < model.config().max_vocab_size, "unknown-phone");
        req.phones.emplace_back(std::move(name));
    }
    std::vector<qint16> pcm(samples);
    require(fread(pcm.data(), sizeof(qint16), samples, stdin) == pcm.size(), "truncated");
    std::vector<float> audio(((samples + hop - 1) / hop) * hop);
    std::transform(pcm.begin(), pcm.end(), audio.begin(), [](qint16 x) { return qFromLittleEndian(x) / 32768.f; });

    const auto start = Clock::now();
    const auto result = model.align(audio.data(), audio.size(), rate, req);
    const std::chrono::duration<double> elapsed = Clock::now() - start;
    require(result.spans.size() == req.phones.size() && result.labels == req.phones, "missing-phones");
    require(std::isfinite(result.confidence) && std::isfinite(result.agreement) &&
            std::isfinite(result.determinacy) && std::isfinite(result.monotonicity), "nonfinite-score");
    QJsonArray spans;
    int previous = 0;
    int skipped = 0;
    auto millis = [samples](float value) {
        require(std::isfinite(value) && value >= 0 && value <= samples / double(rate) + .011, "timestamp");
        return std::min(samples / 48, static_cast<int>(std::lround(value * 1000)));
    };
    for (const auto& s : result.spans) {
        int a = millis(s.onset), b = millis(s.offset);
        require(previous <= a && a <= b, "nonmonotonic-span");
        skipped += a == b;
        spans.append(QJsonArray{a, b});
        previous = b;
    }
    struct rusage usage{};
    require(getrusage(RUSAGE_SELF, &usage) == 0, "rusage");
    // Zero-width skipped phones are diagnostic data, never repaired by invention.
    return {{"spans", spans}, {"skipped", skipped}, {"confidence", result.confidence},
            {"agreement", result.agreement}, {"determinacy", result.determinacy},
            {"monotonicity", result.monotonicity}, {"seconds", elapsed.count()},
            {"peak_kib", qint64(usage.ru_maxrss)}};
}

void run(int argc, char** argv) {
    require(argc == 3, "usage: tifa-ggml-probe cpu|vulkan|cuda /path/to/model.gguf");
    const std::string_view backend(argv[1]);
    require(backend == "cpu" || backend == "vulkan" || backend == "cuda", "backend");
    require(setenv("TIFA_GGML_THREADS", "3", 1) == 0 && setenv("TIFA_GGML_BACKEND", argv[1], 1) == 0,
            "environment");
    require(std::string_view(tifa_ggml::version_string()) == "0.2.0" &&
            std::string_view(tifa_ggml::ggml_version_string()) == "v0.19.0", "engine-version");
    const auto basename = QByteArray(argv[2]).split('/').last();
    auto pin = std::find_if(std::begin(pins), std::end(pins), [&](const Pin& p) { return basename == p.name; });
    require(pin != std::end(pins), "model-name");
    const auto start = Clock::now();
    auto model = load(argv[2], *pin);
    const std::chrono::duration<double> setup = Clock::now() - start;
    std::array<char, 16385> buffer;
    int count = 0;
    while (fgets(buffer.data(), buffer.size(), stdin)) {
        const QByteArrayView header(buffer.data());
        require(header.endsWith('\n') && ++count <= 256, "header-or-batch-limit");
        auto result = align(model, QJsonDocument::fromJson(header.toByteArray()).object());
        result["model"] = pin->name;
        result["model_sha256"] = pin->hash;
        result["backend"] = argv[1];
        result["setup_seconds"] = setup.count();
        result["index"] = count - 1;
        auto output = QJsonDocument(result).toJson(QJsonDocument::Compact);
        require(puts(output.constData()) >= 0 && fflush(stdout) == 0, "write");
    }
    require(count && feof(stdin), "incomplete");
}
}  // namespace

int main(int argc, char** argv) {
    try {
        run(argc, argv);
        return 0;
    } catch (const Failure& error) {
        // Never echo upstream exceptions (input text and paths).
        std::fprintf(stderr, "tifa-ggml: %s\n", error.reason);
        return 1;
    } catch (...) {
        return 2;
    }
}
