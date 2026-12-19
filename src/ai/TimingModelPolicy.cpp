// SPDX-License-Identifier: GPL-3.0-or-later

#include "ai/AiModels.h"
#include "app/Settings.h"
#include "playback/Lyrics.h"

using namespace Qt::StringLiterals;

namespace swiftify {
namespace {

constexpr auto kAutomaticModelKey = "aiAutomaticTimingModel"_L1;
constexpr auto kMusicModel = "w2v-bert-lyrics"_L1;
constexpr auto kJapaneseModel = "hubert-ja"_L1;

enum class Script { Unsupported, Music, Japanese };

bool isJapaneseOrUnknownTag(const QString &language)
{
    const auto tag = language.trimmed().toLower().replace(u'_', u'-').section(u'-', 0, 0);
    return tag.isEmpty() || tag == "ja"_L1 || tag == "jpn"_L1 || tag == "und"_L1;
}

/// Script_Common marks that Qt classifies as letters (prolonged sound, repeat
/// and closing marks) and should not count as an unsupported foreign script.
bool isIgnoredMark(QChar c)
{
    switch (c.unicode()) {
    case u'ー':
    case u'ｰ':
    case u'〆':
    case u'ﾞ':
    case u'ﾟ':
    case u'〳':
    case u'〴':
    case u'〵':
    case u'ʼ':
    case u'ː': return true;
    default: return false;
    }
}

/// Conservative subset of the CTC letters in ai/data/letters.txt. A language
/// tag alone cannot establish that HuBERT can sound out the sung words.
Script scriptOf(const Lyrics &lyrics)
{
    bool kana = false, han = false, other = false;
    for (const auto &line : lyrics.lines) {
        if (line.rest) continue;
        for (const QChar c : line.words) {
            if (!c.isLetter() || isIgnoredMark(c)) continue;
            switch (c.script()) {
            case QChar::Script_Hiragana:
            case QChar::Script_Katakana: kana = true; break;
            case QChar::Script_Han: han = true; break;
            case QChar::Script_Latin:
            case QChar::Script_Hangul:
            case QChar::Script_Cyrillic:
            case QChar::Script_Greek:
            case QChar::Script_Hebrew:
            case QChar::Script_Arabic:
            case QChar::Script_Thai: other = true; break;
            default: return Script::Unsupported;
            }
        }
    }
    if (!kana && !han && !other) return Script::Unsupported;
    if (kana && !other && isJapaneseOrUnknownTag(lyrics.language)) return Script::Japanese;
    return Script::Music;
}

/// A local resource heuristic, not a prediction of accuracy. No model
/// confidence scores, network requests or checks of live GPU state here.
AiModel *selectLocal(const Lyrics &lyrics, int durationMs, const QString &device, AiModel *music, AiModel *japanese)
{
    // speech.rs needs one second. ear.rs needs 50 pairs of 25 ms windows,
    // starting 10 ms apart (sound.rs). Both have the same 15-minute limit.
    if (durationMs < 1'000 || durationMs > 900'000) return nullptr;
    if (durationMs < 1'015) music = nullptr;
    if (device == "gpu"_L1) japanese = nullptr;
    if (!music && !japanese) return nullptr;
    const Script script = scriptOf(lyrics);
    if (script == Script::Unsupported) return nullptr;
    if (!japanese || script != Script::Japanese) return music;
    if (!music) return japanese;

    // Upper estimate for the music model's frame scores only (scores.rs),
    // not its weights or total RSS. Prefer the much smaller 48-label table
    // above this soft budget only when CPU use was explicitly requested.
    constexpr qint64 budget = 64LL * 1024 * 1024;
    const qint64 scoreBytes = ((durationMs + 19) / 20) * 921LL * 4;
    return device == "cpu"_L1 && scoreBytes > budget ? japanese : music;
}

} // namespace

bool AiModels::automaticTimingModel() const
{
    return m_settings->value(kAutomaticModelKey, false).toBool();
}

void AiModels::setAutomaticTimingModel(bool automatic)
{
    if (automaticTimingModel() == automatic) return;
    m_settings->setValue(kAutomaticModelKey, automatic);
    emit earChanged();
}

bool AiModels::supportsSingingRefiner(const Lyrics &lyrics) const
{
    // A wrong language tag, unsupported script or non-Japanese song cannot use
    // Japanese HuBERT / TIFA singing refinement. Do not treat Chinese-only Han as Japanese.
    if (!isJapaneseOrUnknownTag(lyrics.language)) return false;
    bool kana = false;
    int jpLetters = 0;
    int greek = 0;
    for (const auto &line : lyrics.lines) {
        if (line.rest) continue;
        for (const auto c : line.words) {
            if (!c.isLetter() || isIgnoredMark(c)) continue;
            if (c.script() == QChar::Script_Hiragana || c.script() == QChar::Script_Katakana) {
                kana = true;
                ++jpLetters;
            } else if (c.script() == QChar::Script_Han) {
                ++jpLetters;
            } else if (c.script() == QChar::Script_Latin) {
                // Mixed Japanese-English lyrics are supported by HuBERT + TIFA.
            } else if (c.script() == QChar::Script_Greek) {
                ++greek;
            } else {
                return false;
            }
        }
    }
    // Isolated Greek symbols (α, β, ω, Δ) in predominantly Japanese lyrics
    // should not downgrade the whole track, while Greek songs still do.
    const bool okGreek = greek == 0 || (jpLetters >= 3 && greek * 3 <= jpLetters);
    return kana && okGreek;
}

AiModel *AiModels::timingFor(const Lyrics &lyrics, int durationMs) const
{
    if (!automaticTimingModel()) {
        if (ear()->modelId() != "tifa-ja-st"_L1) return ear();
        return supportsSingingRefiner(lyrics) ? ear() : m_timing.first();
    }
    AiModel *music = nullptr;
    AiModel *japanese = nullptr;
    // Explicit allowlist: optional restricted or experimental models are
    // manual-only, even after a user has downloaded or chosen them.
    for (auto *model : m_timing) {
        if (!model->isReady()) continue;
        if (model->modelId() == kMusicModel) music = model;
        if (model->modelId() == kJapaneseModel) japanese = model;
    }
    return selectLocal(lyrics, durationMs, device(), music, japanese);
}

QString AiModels::timingDevice(const AiModel *model) const
{
    // Only the music backend can delegate placement to the GPU-aware helper.
    // For TIFA this device setting applies to the coarse pass only (CPU when backed by HuBERT).
    if (!model) return u"cpu"_s;
    if (model->modelId() == kMusicModel) return device();
    if (model->modelId() == "tifa-ja-st"_L1)
        return !m_timing.isEmpty() && m_timing.first()->isReady() ? device() : u"cpu"_s;
    return u"cpu"_s;
}

} // namespace swiftify
