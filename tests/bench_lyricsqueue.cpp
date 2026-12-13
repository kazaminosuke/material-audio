// SPDX-License-Identifier: GPL-3.0-or-later
// Run manually inside the private PipeWire sandbox documented in synchronized-lyrics.md.
// No online service, credentials or real library. No audio, paths or lyrics are logged.

#include "ai/AiHelper.h"
#include "ai/AiModels.h"
#include "ai/LyricsTools.h"
#include "app/ErrorCenter.h"
#include "app/Settings.h"
#include "core/RustCore.h"
#include "playback/PlaybackController.h"
#include "spotify/SpotifySession.h"

#include <QCoreApplication>
#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QElapsedTimer>
#include <QFileInfo>
#include <QNetworkAccessManager>
#include <QTemporaryDir>
#include <QTimer>

#include <algorithm>
#include <cstdio>

using namespace swiftify;
using namespace Qt::StringLiterals;

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    const auto args = app.arguments();
    const bool singing = args.size() == 4 && args.last() == "--singing"_L1;
    if ((!singing && args.size() != 3) || QDir(u"/dev/snd"_s).exists() || QDir(u"/dev/dri"_s).exists()) {
        qWarning("Usage: bench_lyricsqueue <fixtures> <model-directory> [--singing] in a private sandbox.");
        return 2;
    }
    QTemporaryDir temp;
    if (!temp.isValid()) return 2;
    qputenv("XDG_DATA_HOME", QFile::encodeName(temp.path()));
    Settings settings(temp.filePath(u"settings.ini"_s));
    settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
    settings.setLyricsLookahead(2);
    settings.setExternalLyricsEnabled(false);
    if (settings.automaticLyricsTiming() != Settings::IncludeLineTiming || settings.lyricsLookahead() != 2)
        return 2;
    std::fprintf(stderr, "Automatic timing: IncludeLineTiming, lookahead: 2, external sources: off\n");
    ErrorCenter errors(nullptr);
    QNetworkAccessManager network;
    RustCore core;
    SpotifySession session(&core, nullptr, &network, &errors, nullptr, false);
    PlaybackController player(&core, &session, &settings, &errors, nullptr, false);
    AiHelper helper(AiHelper::find());
    if (singing && !helper.hasSingingWorker()) {
        qWarning("Singing worker is absent, incompatible or unsafe.");
        return 2;
    }
    AiModels models(&settings, args.at(2), nullptr, singing);
    models.setDevice(u"cpu"_s);
    if (singing) {
        auto *refiner = models.timing().last();
        if (!refiner->isReady() || refiner->modelId() != "tifa-ja-st"_L1 || !models.ear()->isReady()) return 2;
        QFile archive(refiner->path());
        QCryptographicHash hash(QCryptographicHash::Sha256);
        if (!archive.open(QIODevice::ReadOnly) || !hash.addData(&archive) ||
            hash.result().toHex() != "0081418f92cf4229bb77e3dcba36ea593c721c05f769701811d56a33e763ef15") return 2;
        models.setAutomaticTimingModel(false);
        models.chooseEar(refiner);
        if (models.ear() != refiner) return 2;
        std::fprintf(stderr, "Manual model pair: w2v-BERT + TIFA 1.0-ST (CPU), automatic previews\n");
    }
    LyricsTools tools(&player, &core, &settings, &models, &helper, temp.filePath(u"translations"_s));
    if (!tools.isAvailable() || !models.ear() || !models.ear()->isReady()) return 2;
    const auto sourceClock = [](const Lyrics &lyrics) {
        QList<QPair<quint32, QString>> original;
        for (const auto &line : lyrics.lines)
            if (!line.rest) original.emplaceBack(line.startTimeMs, line.words);
        return original;
    };
    QHash<int, QList<QPair<quint32, QString>>> sourceClocks;
    QList<Song> queue;
    int total = 0;
    for (int index = 1; index <= 3; ++index) {
        Song song;
        song.name = QString::number(index);
        const auto path = QDir(args.at(1)).filePath(song.name + u".wav"_s);
        // Fixtures are canonical PCM16LE mono 16 kHz WAV, with a 44-byte header.
        const auto bytes = QFileInfo(path).size();
        const auto source = Lyrics::besideFile(path);
        if (bytes < 32'044 || bytes > 32'000 * 900 + 44 || !source) return 2;
        song.durationMs = int((bytes - 44) / 32);
        if (singing && (!source->synchronized || models.timingFor(*source, song.durationMs) != models.ear())) return 2;
        if (singing) sourceClocks.insert(index, sourceClock(*source));
        song.uri = QUrl::fromLocalFile(path).toString();
        total += song.durationMs;
        queue.append(song);
    }

    QElapsedTimer clock;
    clock.start();
    QHash<int, QString> last;
    QSet<int> started, ready, shown, timed;
    int attempts = 0;
    bool delayed = false;
    bool failed = false;
    bool interactive = false;
    QObject observer;
    const auto sample = [&] {
        interactive |= tools.job() != LyricsTools::None || !tools.error().isEmpty()
                       || !tools.outcome().isEmpty() || tools.property("manualPreview").toBool();
        if (!player.hasSong()) return;
        const int current = player.currentSong().name.toInt();
        for (const auto &row : tools.preparationStatus()) {
            const auto values = row.toMap();
            const int index = values.value(u"song"_s).toInt();
            const auto state = values.value(u"state"_s).toString();
            const auto previous = last.value(index);
            if (previous == state) continue;
            last[index] = state;
            if (state == "singingUnavailable"_L1 || state == "aiRetry"_L1 || state == "aiFailed"_L1
                || state == "audioRetry"_L1 || state == "audioFailed"_L1 || state == "timeout"_L1)
                failed = true;
            if (state == "ready"_L1 && current < index) ready.insert(index);
            // Count dispatches, not reopened status rows. A carried
            // inference can reappear after the new queue fetches its source
            // without starting another audio -> inference cycle.
            if (state == "inference"_L1 && previous == "audio"_L1) {
                timed.insert(index);
                ++attempts;
            }
            std::fprintf(stderr, "t=%lld ms song=%d state=%s\n",
                         static_cast<long long>(clock.elapsed()), index, qPrintable(state));
        }
    };
    QObject::connect(&tools, &LyricsTools::preparationChanged, &observer, sample);
    QObject::connect(&tools, &LyricsTools::jobChanged, &observer, sample);
    QObject::connect(&tools, &LyricsTools::lyricsChanged, &observer, sample);
    QTimer monitor;
    QObject::connect(&monitor, &QTimer::timeout, &observer, [&] {
        sample();
        // The song-change signal may fire inside an end-of-track handoff
        // while the previous playback position is still visible. Only sample
        // the clock after control returns to the event loop.
        const int current = player.hasSong() ? player.currentSong().name.toInt() : 0;
        const bool playing = current && player.isPlaying() && !player.isLoading() && player.livePositionMs() > 100;
        if (playing && !shown.contains(current) && tools.isPreviewing() && player.sourceLyrics() && player.shownLyrics()) {
            const auto worded = [](const Lyrics &lyrics) {
                return std::any_of(lyrics.lines.cbegin(), lyrics.lines.cend(),
                                   [](const auto &line) { return !line.timings.isEmpty(); });
            };
            if (!worded(*player.sourceLyrics()) && worded(*player.shownLyrics())
                && (!singing || sourceClocks.value(current) == sourceClock(*player.sourceLyrics()))
                && !player.hasLocalLyrics() && !player.keptLyrics(player.currentSong()))
                shown.insert(current);
        }
        if (playing && !started.contains(current)) {
            std::fprintf(stderr, "t=%lld ms song=%d playing, preview=%d\n",
                         static_cast<long long>(clock.elapsed()), current, int(tools.isPreviewing()));
            started.insert(current);
            if (current > 1 && !tools.isPreviewing()) delayed = true;
        }
        if (started.size() != 3 || player.isPlaying() || player.isLoading()) return;
        const bool ok = ready.size() == 2 && shown.size() == 3 && timed.size() == 3 && attempts == 3 && !delayed && !failed
            && tools.property("manualPreview").isValid() && !interactive;
        std::fprintf(stderr, "played=%d ready_ahead=%d previews=%d inferences=%d delayed=%d\n",
                     int(started.size()), int(ready.size()), int(shown.size()), attempts, int(delayed));
        std::fprintf(stderr, "automatic_interactive_ui=%d\n", int(interactive));
        app.exit(ok ? 0 : 1);
    });
    monitor.start(100);
    QTimer::singleShot(total + 15'000, &observer, [&] { app.exit(3); });
    player.play(queue.constFirst(), queue);
    return app.exec();
}
