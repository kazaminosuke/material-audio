// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <QByteArray>
#include <cstdint>
#include <memory>
#include <vector>

namespace tifa {
constexpr int maxSeconds = 30;
constexpr int maxPhones = 512;
constexpr int rate = 48'000;
constexpr int frame = 480;

void require(bool ok, const char *message);
QByteArray upsample(const QByteArray &pcm);

struct Span {
    int begin = -1;
    int end = -1;
    float mean = 0;
};

std::vector<Span> align(const float *scores, int frames, int phones);

/// One checked pair of models per song. Independent, sequential, bounded
/// clips share weights, not input buffers, paths, dictionaries or state.
class Inference {
public:
    Inference(const QByteArray &front, const QByteArray &graph, int threads);
    ~Inference();
    std::vector<Span> run(const QByteArray &pcm48, std::vector<int64_t> phones);

private:
    struct Session;
    std::unique_ptr<Session> m_session;
};
} // namespace tifa
