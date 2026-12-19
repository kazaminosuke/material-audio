// SPDX-License-Identifier: GPL-3.0-or-later
// Private, pipe-only worker of swiftify-ai. No URLs, names of files, song
// identifiers, dictionary entries or arbitrary model paths on this interface.
#include "inference.h"

#include <QCryptographicHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QtEndian>
#include <archive.h>
#include <archive_entry.h>
#include <onnxruntime_cxx_api.h>

#include <algorithm>
#include <bit>
#include <cerrno>
#include <charconv>
#include <chrono>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <memory>
#include <poll.h>
#include <stdexcept>
#include <string_view>
#include <unistd.h>

namespace {
using tifa::require;

constexpr uint32_t kVersion = 0x54494601;
constexpr int kDefaultIdleMs = 45'000;
constexpr uint64_t kDefaultMaxRssMiB = 1400;

uint64_t boundedEnv(const char *name, uint64_t fallback, uint64_t minVal, uint64_t maxVal)
{
    const char *raw = std::getenv(name);
    if (!raw || !*raw) return fallback;
    uint64_t parsed = 0;
    const auto *end = raw + std::strlen(raw);
    const auto [ptr, ec] = std::from_chars(raw, end, parsed);
    if (ec != std::errc{} || ptr != end) return fallback;
    return std::clamp(parsed, minVal, maxVal);
}

// Read resident memory from procfs (no network syscalls, no disk writes).
uint64_t currentRssBytes()
{
    std::ifstream statm("/proc/self/statm");
    uint64_t sizePages = 0, residentPages = 0;
    if (!(statm >> sizePages >> residentPages)) return 0;
    const long pageSize = ::sysconf(_SC_PAGESIZE);
    if (pageSize <= 0) return 0;
    return residentPages * uint64_t(pageSize);
}

// Raw fd I/O avoids libc FILE buffering desynchronizing with poll() between requests.
bool tryReadExact(void *dst, size_t size)
{
    auto *out = static_cast<char *>(dst);
    size_t got = 0;
    while (got < size) {
        const ssize_t n = ::read(STDIN_FILENO, out + got, size - got);
        if (n > 0) {
            got += size_t(n);
            continue;
        }
        if (n == 0) {
            if (got == 0) return false; // clean EOF between requests
            throw std::runtime_error("short-input");
        }
        if (errno == EINTR) continue;
        throw std::runtime_error("read");
    }
    return true;
}

QByteArray take(size_t size)
{
    QByteArray data(qsizetype(size), Qt::Uninitialized);
    require(tryReadExact(data.data(), size), "short-input");
    return data;
}

uint32_t number()
{
    uint32_t raw = 0;
    require(tryReadExact(&raw, sizeof(raw)), "short-input");
    return qFromLittleEndian(raw);
}

bool tryNumber(uint32_t &value)
{
    uint32_t raw = 0;
    if (!tryReadExact(&raw, sizeof(raw))) return false;
    value = qFromLittleEndian(raw);
    return true;
}

void writeAll(const void *src, size_t size)
{
    const auto *in = static_cast<const char *>(src);
    size_t sent = 0;
    while (sent < size) {
        const ssize_t n = ::write(STDOUT_FILENO, in + sent, size - sent);
        if (n > 0) {
            sent += size_t(n);
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        throw std::runtime_error("write");
    }
}

void appendU32(QByteArray &buf, uint32_t value)
{
    value = qToLittleEndian(value);
    buf.append(reinterpret_cast<const char *>(&value), sizeof(value));
}

void send(uint32_t value)
{
    value = qToLittleEndian(value);
    writeAll(&value, sizeof(value));
}

// Returns true when stdin is ready (data or EOF/HUP), false on clean idle expiry.
bool waitForRequest(int timeoutMs)
{
    using Clock = std::chrono::steady_clock;
    const auto deadline = Clock::now() + std::chrono::milliseconds(timeoutMs);
    for (;;) {
        const auto remaining =
            std::chrono::duration_cast<std::chrono::milliseconds>(deadline - Clock::now()).count();
        if (remaining <= 0) return false;
        struct pollfd pfd {};
        pfd.fd = STDIN_FILENO;
        pfd.events = POLLIN;
        const int rc = ::poll(&pfd, 1, int(std::min<int64_t>(remaining, 60'000)));
        if (rc == 0) return false;
        if (rc > 0) return true;
        if (errno == EINTR) continue;
        return false;
    }
}

void verify(const QByteArray &data, const char *digest)
{
    require(QCryptographicHash::hash(data, QCryptographicHash::Sha256).toHex() == digest, "bad-digest");
}

struct Assets {
    QByteArray graph, front;
    QJsonObject symbols;
};

Assets readModel()
{
    // TextGrid2oto v0.1.1, checked against the official release (see
    // tools/tifa-boundaries/verify.py). Decode only three pinned entries
    // from an already authenticated archive. Nothing is extracted to disk.
    const auto bytes = take(146909691);
    verify(bytes, "0081418f92cf4229bb77e3dcba36ea593c721c05f769701811d56a33e763ef15");
    std::unique_ptr<archive, decltype(&archive_read_free)> input(archive_read_new(), archive_read_free);
    auto *reader = input.get();
    require(reader && archive_read_support_format_zip(reader) == ARCHIVE_OK &&
            archive_read_open_memory(reader, bytes.constData(), bytes.size()) == ARCHIVE_OK, "bad-archive");
    Assets assets;
    archive_entry *entry;
    for (;;) {
        const auto status = archive_read_next_header(reader, &entry);
        if (status == ARCHIVE_EOF) break;
        require((status == ARCHIVE_OK || status == ARCHIVE_WARN) && entry, "entry-header");
        const auto *name = archive_entry_pathname(entry);
        if (!name) continue;
        const auto read = [&](int size, const char *digest) {
            require(archive_entry_filetype(entry) == AE_IFREG && archive_entry_size(entry) == size, "bad-entry");
            QByteArray data(size, Qt::Uninitialized);
            require(archive_read_data(reader, data.data(), size) == size, "short-entry");
            verify(data, digest);
            return data;
        };
        const QByteArrayView path(name);
        if (path == "TIFA_model/TIFA-1.0-ST/model.onnx") {
            assets.graph = read(159793944, "c6184e27a183a520e1d9511bbb11382350546119e4a85f9f302652683814f8b6");
        } else if (path == "TIFA_model/TIFA-1.0-ST/spectrogram.onnx") {
            assets.front = read(339494, "d700a2dd14eae66015baeac0a038e11620a81633d73c32411bfaa14c5a0d5f3c");
        } else if (path == "TIFA_model/TIFA-1.0-ST/vocabulary.json") {
            const auto raw = read(4115, "644c85ac28cfe4f26fcf60de5a6d1fe192c11a6a837746119ef2dbc6dac9246c");
            assets.symbols = QJsonDocument::fromJson(raw).object().value("symbols").toObject();
        }
        if (!assets.graph.isEmpty() && !assets.front.isEmpty() && !assets.symbols.isEmpty()) return assets;
    }
    throw std::runtime_error("incomplete-archive");
}

// A hand-encoded, weightless opset 13 Neg(float[1]) graph. This checks
// session construction and execution, not just whether the loader found ORT.
void selfTest()
{
    const auto graph = QByteArray::fromHex(
        "08083a350a0b0a017812017922034e65671204746573745a0f0a0178120a0a08"
        "080112040a020801620f0a0179120a0a08080112040a0208014202100d");
    Ort::Env env(ORT_LOGGING_LEVEL_ERROR, "tifa-probe");
    Ort::SessionOptions options;
    options.SetIntraOpNumThreads(1);
    options.SetInterOpNumThreads(1);
    Ort::Session session(env, graph.constData(), graph.size(), options);
    auto memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    float sample = 3.0f;
    const int64_t size = 1;
    auto x = Ort::Value::CreateTensor<float>(memory, &sample, 1, &size, 1);
    const char *in = "x", *out = "y";
    auto result = session.Run(Ort::RunOptions{nullptr}, &in, &x, 1, &out, 1);
    require(result[0].GetTensorData<float>()[0] == -3.0f, "onnx");
    require(tifa::upsample(QByteArray(3200, 0)).size() == 9600, "resample");
    std::printf("swiftify-tifa/1 cpu onnxruntime=%s ok\n", OrtGetApiBase()->GetVersionString());
}

void listen(const QJsonObject &symbols, tifa::Inference &inference, int length)
{
    require(length > 0 && length <= 16384, "header");
    const auto samples = number();
    require(samples >= 1600 && samples <= 16000 * tifa::maxSeconds, "bad-length");
    const auto names = QJsonDocument::fromJson(take(length)).array();
    require(!names.isEmpty() && names.size() <= tifa::maxPhones && names.size() * 160 <= samples, "count");
    std::vector<int64_t> tokens;
    tokens.reserve(size_t(names.size()));
    for (const auto &name : names) {
        const auto key = name.toString();
        const auto code = symbols.value(key).toInt();
        require((key.startsWith("ja/") || key.startsWith("en/")) && code >= 6 && code < 256, "unknown-phone");
        tokens.push_back(code);
    }
    const auto spans = inference.run(tifa::upsample(take(2 * samples)), std::move(tokens));
    QByteArray reply;
    reply.reserve(qsizetype(4 + spans.size() * 12));
    appendU32(reply, uint32_t(spans.size()));
    for (const auto &span : spans) {
        appendU32(reply, 10 * uint32_t(span.begin));
        appendU32(reply, std::min(samples / 16, uint32_t(10 * span.end)));
        appendU32(reply, std::bit_cast<uint32_t>(span.mean));
    }
    writeAll(reply.constData(), size_t(reply.size()));
}
} // namespace

int main(int argc, char **argv)
{
    // Direct invocations must be as private as those from the player. The
    // official ORT Linux SDK enables 1DS by default. Disable it before
    // initializing any API, not just after creating the first session.
    if (::setenv("ORT_DISABLE_TELEMETRY", "1", 1) != 0) return 1;
    std::signal(SIGPIPE, SIG_IGN);
    const auto *runtime = OrtGetApiBase();
    if (!runtime || !runtime->GetApi(ORT_API_VERSION)) return 1;
#ifdef ORT_API_MANUAL_INIT
    Ort::InitApi();
#endif
    if (argc == 2 && std::string_view(argv[1]) == "--capabilities") {
        std::puts("swiftify-tifa/1 cpu");
        return 0;
    }
    try {
        alarm(60);
        if (argc == 2 && std::string_view(argv[1]) == "--self-test") {
            selfTest();
            return 0;
        }
        if (argc != 1) return 1;
        // Clamped downward-only bounds (strictly <= production ceiling).
        const int idleMs = int(boundedEnv("SWIFTIFY_TIFA_IDLE_MS", kDefaultIdleMs, 50, kDefaultIdleMs));
        const uint64_t maxRssBytes =
            boundedEnv("SWIFTIFY_TIFA_MAX_RSS_MIB", kDefaultMaxRssMiB, 1, kDefaultMaxRssMiB) * 1024ULL * 1024ULL;
        require(number() == kVersion, "version");
        const auto threads = number();
        require(threads >= 1 && threads <= 3, "threads");
        auto assets = readModel();
        tifa::Inference inference(assets.front, assets.graph, int(threads));
        assets.front.clear();
        assets.graph.clear();
        send(kVersion);
        alarm(0);
        for (;;) {
            if (!waitForRequest(idleMs)) return 0;
            uint32_t length = 0;
            if (!tryNumber(length) || !length) return 0;
            require(length <= 16384, "oversize");
            alarm(60);
            listen(assets.symbols, inference, int(length));
            alarm(0);
            if (currentRssBytes() > maxRssBytes) return 0;
        }
    } catch (...) {
        return 1; // No paths, text or audio dumps. swiftify-ai keeps its first pass.
    }
}
