/*
 * Swiftify, a spotify player for desktop
 * Copyright (C) 2026  shred0s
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

// what is done to lyrics by the models, with a script in place of the helper
// that runs them.

#include "FakeCore.h"

#include "ai/AcousticLyrics.h"
#include "ai/AiHelper.h"
#include "ai/AiModels.h"
#include "ai/LyricsTools.h"
#include "ai/RemoteAlignServer.h"
#include "audio/RemoteApproval.h"
#include "playback/LyricsEditor.h"
#include "app/ErrorCenter.h"
#include "app/Settings.h"
#include "playback/PlaybackController.h"
#include "spotify/CredentialStore.h"
#include "spotify/SpotifySession.h"

#include <QJsonArray>
#include <QJsonDocument>
#include <QNetworkAccessManager>
#include <QNetworkInterface>
#include <QSignalSpy>
#include <QStandardPaths>
#include <QTcpSocket>
#include <QTemporaryDir>
#include <QTest>

#include <memory>

using namespace swiftify;
using namespace swiftify::testing;
using namespace Qt::StringLiterals;

namespace {

constexpr auto kHelper = R"(#!/usr/bin/env python3
import json, os, sys, time

def say(**what):
    print(json.dumps(what), flush=True)

for line in sys.stdin.buffer:
    job = json.loads(line)
    id, name, lines = job["id"], job["job"], job.get("lines", [])
    if name == "timing":
        heard = sys.stdin.buffer.read(job["samples"] * 2)
        if not heard:
            say(id=id, error="too-short")
            continue
        if job.get("modelId") == "tifa-ja-st":
            if not job["model"].endswith("/w2v-bert-lyrics.data") or not job.get("refiner","").endswith("/tifa-ja-st.zip"):
                say(id=id, error="bad-pair")
                continue
        elif job.get("modelId") == "hubert-ja" and "refiner" in job:
            if not job["model"].endswith("/hubert-ja.onnx") or not job.get("refiner","").endswith("/tifa-ja-st.zip"):
                say(id=id, error="bad-pair")
                continue
        elif "refiner" in job:
            say(id=id, error="unexpected-refiner")
            continue
        with open(sys.argv[0] + ".targets", "a", encoding="utf-8") as log:
            print(job.get("modelId"), job.get("device"), file=log)
        phase = heard[:320] == bytes(320)
        if "clock-trace" in lines:
            with open(sys.argv[0] + ".clock", "a") as log:
                print(("reframed" if phase else "guided") if job.get("known") else "free", file=log)
        if job.get("retainModel"):
            with open(sys.argv[0] + ".lease", "a") as log:
                print(job.get("modelId"), file=log)
        if "hold-queue" in lines:
            for _ in range(500):
                if os.path.isfile(sys.argv[0] + ".release"):
                    break
                time.sleep(0.01)
        if "device" in lines and job.get("device") == "gpu":
            say(id=id, error="no-gpu")
            continue
        if "allocation" in lines and job.get("device") == "gpu":
            say(id=id, error="gpu-load")
            continue
        say(id=id, progress=0.5)
        timed, at = [], 510 if phase else 500
        moderate = "synth-mod" in lines
        tifa_clear = "synth-tifa" in lines
        music_weak = "w2v-weak" in lines and job.get("modelId") in ("w2v-bert-lyrics", "tifa-ja-st")
        for words in lines:
            confident = not music_weak and words not in ("weak", "low-evidence", "別のうた")
            start = at + (400 if phase and "disagree" in lines else 0)
            conf = 0.12 if not confident else (0.44 if tifa_clear else (0.60 if moderate else 0.94))
            row = dict(start=start, end=start + 400, heard=confident, confidence=conf,
                       words=[dict(at=0, length=len(words.encode("utf-16-le")) // 2, start=start, end=start + 400)])
            if tifa_clear and "refiner" in job and confident:
                row["clarity"] = 0.56
            timed.append(row)
            at += 1000
        if job.get("known") and lines == ["right"]:
            timed = [dict(start=job["known"][0] + 10, end=9000, words=[])]
        if "edge-pinned" in lines and not job.get("known"):
            dur_ms = int(job["samples"] // 16)
            step = max(1, (dur_ms - 60) // max(1, len(lines)))
            timed = []
            for idx, words in enumerate(lines):
                s = 30 + idx * step
                e = (dur_ms - 30) if idx == len(lines) - 1 else (s + max(100, step - 50))
                timed.append(dict(start=s, end=e, heard=True, confidence=0.52,
                                  words=[dict(at=0, length=len(words.encode("utf-16-le")) // 2, start=s, end=e)]))
        song_conf = 0.1 if ("weak" in lines or music_weak) else (0.52 if "edge-pinned" in lines else (0.44 if tifa_clear else (0.60 if moderate else 0.9)))
        result = dict(lines=timed, confidence=song_conf, agreement=1)
        if job.get("modelId") in ("hubert-ja", "mms-300m"):
            result["backend"] = "rten-cpu"
        elif "old-helper" not in lines:
            if job.get("device") == "gpu" and "wrong-device" not in lines:
                result["backend"] = "ggml-vulkan"
            else:
                result["backend"] = "ggml-cpu"
                if job.get("device") == "auto":
                    result["fallback"] = "low-vram" if "low" in lines else "no-gpu"
        if "refiner" in job:
            unavailable = "失敗のうた" in lines and not os.path.isfile(sys.argv[0] + ".fixed")
            result["tifa"] = dict(state="fallback", accepted=0) if unavailable else dict(accepted=len(lines), backend="ort-cpu")
            if "時計のうた" in lines:
                result["tifa"] = dict(state="unreliable", accepted=0)
        if job.get("known"):
            result.update(anchored="elsewhere" not in lines and not music_weak, offset=10 if lines == ["right"] else 1200)
            if "clock" in lines:
                result.update(offset=timed[0]["start"] - job["known"][0],
                              agreement=0.749 if "disagree" in lines else 0.75)
        if "別のうた" in lines:
            result["tifa"] = dict(state="unreliable", accepted=0)
            result.update(anchored=False, agreement=0)
        if music_weak:
            result.update(anchored=False, agreement=0)
        if job.get("retainModel"):
            result["retainedModel"] = True
        say(id=id, result=result)
    elif name == "release":
        with open(sys.argv[0] + ".lease", "a") as log:
            print("released", file=log)
        say(id=id, result={})
    elif name == "translate":
        if "bad" in lines:
            say(id=id, error="model: no such file")
            continue
        for row, words in enumerate(lines):
            say(id=id, line=row, text=job["to"] + ":" + words, progress=(row + 1) / len(lines))
        say(id=id, result={})
    elif name == "readings":
        if "よみまち" in lines:
            time.sleep(30)
        say(id=id, result=dict(lines=[dict(romaji="r:" + words, ruby=[dict(at=0, length=1, kana="k")]) for words in lines]))
    elif name == "spelling":
        say(id=id, result=dict(changes=[dict(line=row, text=words.replace("见", "見"))
                                        for row, words in enumerate(lines) if "见" in words]))
    elif name == "wait":
        time.sleep(60)
    elif name == "die":
        sys.exit(3)
    else:
        say(id=id, error="unknown")
)";

class HearingCore : public FakeCore {
public:
    QStringList heard;
    std::function<void()> onHear;
    QString unavailableOnce;
    QByteArray sound = QByteArray(32'000, '\1');

    QCoro::Task<QByteArray> hear(QString song, CancelToken token) override
    {
        heard.append(song);
        if (onHear) onHear();
        if (song == unavailableOnce) {
            unavailableOnce.clear();
            throw SpotifyError(SpotifyError::Kind::Core, u"Could not communicate with YouTube Music."_s);
        }
        throwIfCancelled(token);
        // qcoro would move it out
        co_return QByteArray(sound);
    }
};

class TestTools : public LyricsTools {
public:
    using LyricsTools::LyricsTools;
    bool ready = true;
    mutable int checks = 0;
    mutable QList<bool> gpuChecks;

protected:
    std::function<bool()> preparationGuard(bool useGpu) const override
    {
        gpuChecks.append(useGpu);
        ++checks;
        return [available = ready] { return available; };
    }
};

struct Rig {
    QTemporaryDir directory;
    Settings settings{directory.filePath(u"swiftify.conf"_s)};
    ErrorCenter errors{nullptr};
    MemoryCredentialStore credentials;
    QNetworkAccessManager network;
    HearingCore core;
    SpotifySession session{&core, &credentials, &network, &errors};
    PlaybackController player{&core, &session, &settings, &errors};
    AiHelper helper;
    AiModels models;
    TestTools tools;
    QObject view;

    explicit Rig(bool youtube = false, bool includeJapanese = false, bool includeManualOnly = false)
        : session(&core, &credentials, &network, &errors, nullptr, !youtube)
        , player(&core, &session, &settings, &errors, nullptr, youtube)
        , helper(writeHelper())
        , models(&settings, withModels(includeJapanese, includeManualOnly), nullptr, includeManualOnly)
        , tools(&player, &core, &settings, &models, &helper, directory.filePath(u"translations"_s))
    {
        tools.setAppLanguage(u"en"_s);
        tools.setViewed(&view, true);
    }

    QString writeHelper() const
    {
        const QString path = directory.filePath(u"helper"_s);
        QFile file(path);
        if (!file.open(QIODevice::WriteOnly)) return {};
        file.write(kHelper);
        file.close();
        file.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        return path;
    }

    QStringList timingTargets() const
    {
        QFile log(directory.filePath(u"helper.targets"_s));
        if (!log.open(QIODevice::ReadOnly)) return {};
        return QString::fromUtf8(log.readAll()).split(u'\n', Qt::SkipEmptyParts);
    }

    /// Only the selected fake models, in name and size, in a temporary directory.
    QString withModels(bool includeJapanese, bool includeManualOnly)
    {
        const QString path = directory.filePath(u"models"_s);
        QDir().mkpath(path);
        Settings none(directory.filePath(u"none.conf"_s));
        const AiModels absent(&none, path, nullptr, includeManualOnly);
        auto fixtures = absent.translation() + QList{absent.ear()};
        for (auto *model : absent.timing()) {
            if ((includeJapanese && model->modelId() == "hubert-ja"_L1)
                || (includeManualOnly && (model->modelId() == "mms-300m"_L1
                                          || model->modelId() == "tifa-ja-st"_L1))) fixtures.append(model);
        }
        for (auto *model : fixtures) {
            QFile file(model->path());
            if (file.open(QIODevice::WriteOnly)) file.resize(qint64(model->size()));
        }
        return path;
    }

    Song song(const QString &name, const QByteArray &lrc) const
    {
        Song song;
        song.name = name;
        song.artists = u"Artist"_s;
        song.uri = QUrl::fromLocalFile(directory.filePath(name + u".flac"_s)).toString();
        song.durationMs = 8'000;
        QFile file(directory.filePath(name + u".lrc"_s));
        if (file.open(QIODevice::WriteOnly)) file.write(lrc);
        return song;
    }

    void play(const Song &song)
    {
        player.play(song, {song});
        std::shared_ptr<PendingCall> call;
        (void)QTest::qWaitFor([&] { return (call = core.take(u"playFile"_s)) != nullptr; });
        QVERIFY(call);
        call->succeed();
        QTRY_VERIFY(player.hasLyrics());
    }

    QStringList translations() const
    {
        QStringList shown;
        for (int row = 0; row < player.lyrics()->rowCount(); ++row) {
            shown.append(player.lyrics()->data(player.lyrics()->index(row), LyricsModel::TranslationRole).toString());
        }
        return shown;
    }
    QVariant shown(int row, LyricsModel::Role role) const
    {
        return player.lyrics()->data(player.lyrics()->index(row), role);
    }
};

/// The PC's end of SA01 without its socket: what it is asked is given to it,
/// and what it says is kept.
class RemoteDesk : public RemoteAlignServer {
public:
    using RemoteAlignServer::RemoteAlignServer;
    using RemoteAlignServer::cancel;
    using RemoteAlignServer::handle;
    QList<QJsonObject> sent;

protected:
    bool send(quint64, const QJsonObject &message) override
    {
        sent.append(message);
        return true;
    }
};

} // namespace

class AiTest : public QObject {
    Q_OBJECT

private slots:
    void initTestCase()
    {
        if (QStandardPaths::findExecutable(u"python3"_s).isEmpty()) QSKIP("python3 plays the helper's part");
        QVERIFY(m_data.isValid());
        qputenv("XDG_DATA_HOME", QFile::encodeName(m_data.path()));
    }

    void languageIsToldByItsLetters_data()
    {
        QTest::addColumn<QStringList>("lines");
        QTest::addColumn<QString>("language");
        QTest::newRow("none") << QStringList{u""_s, u"♪"_s} << QString();
        QTest::newRow("japanese") << QStringList{u"静かな夜に"_s, u"Dancing in the moonlight"_s} << u"ja"_s;
        QTest::newRow("english with a japanese word")
            << QStringList{u"You and I, the night is young"_s, u"Dancing in the moonlight and I love it"_s, u"さよなら"_s} << u"en"_s;
        QTest::newRow("chinese") << QStringList{u"我爱你"_s} << u"zh"_s;
        QTest::newRow("korean") << QStringList{u"사랑해 baby"_s} << u"ko"_s;
        QTest::newRow("russian") << QStringList{u"Я люблю тебя"_s} << u"ru"_s;
        QTest::newRow("german") << QStringList{u"Ich liebe dich und du nicht"_s} << u"de"_s;
        QTest::newRow("spanish") << QStringList{u"Yo que te quiero y tu"_s} << u"es"_s;
        QTest::newRow("unknown") << QStringList{u"la la la la la"_s} << QString();
    }
    void languageIsToldByItsLetters()
    {
        QFETCH(QStringList, lines);
        QTEST(LyricsTools::languageOf(lines), "language");
    }

    void timesAreSetIntoTheLines()
    {
        Lyrics lyrics;
        for (const auto &words : {u"one"_s, u"♪"_s, u"two"_s}) {
            LyricLine line;
            line.words = words;
            lyrics.lines.append(line);
        }
        lyrics.lines[2].startTimeMs = 4000;
        lyrics.lines[2].background = u"ooh"_s;
        lyrics.lines[2].backgroundTimings = {LyricWord{4100, 4300, 0, 3}};
        const auto result = QJsonDocument::fromJson(R"({"lines":[
            {"start":1000,"end":2000,"words":[{"at":0,"length":3,"start":1000,"end":2000}]},
            {"start":5000,"end":6000,"words":[{"at":0,"length":3,"start":5000,"end":6000}]}]})").object();
        const auto timed = LyricsTools::timed(lyrics, {0, 2}, result, 7000, false);
        QVERIFY(timed);
        QVERIFY(timed->lyrics.synchronized);
        const auto &lines = timed->lyrics.lines;
        QCOMPARE(lines.size(), 2);
        QCOMPARE(lines.first().words, u"one"_s);
        QCOMPARE(lines.first().startTimeMs, 1000u);
        QCOMPARE(lines.first().timings.size(), 1);
        // the backing vocals keep their place by the line
        QCOMPARE(lines.last().backgroundTimings.first().startTimeMs, 5100u);

        // what doesn't fit the lines is refused
        QVERIFY(!LyricsTools::timed(lyrics, {0}, result, 7000, false));
        QVERIFY(!LyricsTools::timed(lyrics, {0, 9}, result, 7000, false));
        lyrics.lines[2].words = u"x"_s;
        QVERIFY(!LyricsTools::timed(lyrics, {0, 2}, result, 7000, false));
    }

    void timesThatAreThereAreOnlyPutRight()
    {
        Lyrics lyrics;
        lyrics.synchronized = true;
        for (const quint32 start : {1000u, 2000u, 3000u}) {
            LyricLine line;
            line.startTimeMs = start;
            line.endTimeMs = start + 900;
            line.hasKnownEnd = true;
            line.words = u"one two"_s;
            lyrics.lines.append(line);
        }
        // only the second is timed by the word
        lyrics.lines[1].timings = {LyricWord{2000, 2400, 0, 3}, LyricWord{2400, 2900, 4, 3}};
        const auto result = QJsonDocument::fromJson(R"({"anchored":true,"offset":200,"lines":[
            {"start":1210,"end":2000,"words":[{"at":0,"length":7,"start":1210,"end":2000}]},
            {"start":2500,"end":3000,"words":[{"at":0,"length":7,"start":2500,"end":3000}]},
            {"start":3200,"end":4000,"words":[]}]})").object();
        const auto timed = LyricsTools::timed(lyrics, {0, 1, 2}, result, 5000, true);
        QVERIFY(timed);
        QVERIFY(timed->isAnyBetter());
        QCOMPARE(timed->byMs, 200);
        QCOMPARE(timed->moved, 1);
        QCOMPARE(timed->worded, 1);
        const auto &lines = timed->lyrics.lines;
        QCOMPARE(lines.at(0).timings.size(), 1);
        // the words it has go with the line
        QCOMPARE(lines.at(1).timings.size(), 2);
        QCOMPARE(lines.at(1).timings.at(1).startTimeMs, 2900u);
        QCOMPARE(lines.at(1).endTimeMs, 3400u);
        // one that wasn't made out is only moved with the rest
        QCOMPARE(lines.at(2).startTimeMs, 3200u);
        QVERIFY(lines.at(2).timings.isEmpty());

        // a song whose lyrics are right is left alone
        lyrics.lines.resize(1);
        const auto same = QJsonDocument::fromJson(R"({"anchored":true,"offset":20,"lines":[
            {"start":1040,"end":2000,"words":[]}]})").object();
        QVERIFY(!LyricsTools::timed(lyrics, {0}, same, 5000, true)->isAnyBetter());
    }

    void modelsAreTheOnesOnDisk()
    {
        Rig rig;
        QVERIFY(rig.models.translation().first()->isReady());
        QCOMPARE(rig.models.translator(), rig.models.translation().first());
        rig.models.choose(rig.models.translation().at(1));
        QCOMPARE(rig.models.translator(), rig.models.translation().at(1));
        // without the one chosen, the other does
        rig.models.translation().at(1)->remove();
        QCOMPARE(rig.models.translation().at(1)->state(), AiModel::Absent);
        QVERIFY(!QFileInfo::exists(rig.models.translation().at(1)->path()));
        QCOMPARE(rig.models.translator(), rig.models.translation().first());
        rig.models.translation().first()->remove();
        QCOMPARE(rig.models.translator(), nullptr);
        // a file of another size is not the model
        QFile part(rig.models.ear()->path());
        QVERIFY(part.resize(10));
        QCOMPARE(AiModels(&rig.settings, rig.models.directory()).ear()->state(), AiModel::Absent);
    }

    void timingModelsCoexistAndRememberTheSelection()
    {
        QTemporaryDir dir;
        Settings settings(dir.filePath(u"settings.conf"_s));
        const auto directory = dir.filePath(u"models"_s);
        QVERIFY(QDir().mkpath(directory));
        {
            AiModels empty(&settings, directory);
            QCOMPARE(empty.timing().size(), 3);
            QCOMPARE(empty.ear()->modelId(), u"w2v-bert-lyrics"_s);
            empty.chooseEar(empty.timing().at(2)); // not downloaded
            for (auto *model : empty.timing()) {
                QFile file(model->path());
                QVERIFY(file.open(QIODevice::WriteOnly));
                QVERIFY(file.resize(qint64(model->size())));
            }
        }
        {
            AiModels models(&settings, directory);
            const auto timing = models.timing();
            QCOMPARE(models.ear(), timing.first());
            QSignalSpy changed(&models, &AiModels::earChanged);
            QSignalSpy translation(&models, &AiModels::translatorChanged);
            models.chooseEar(models.translation().first());
            models.chooseEar(nullptr);
            QCOMPARE(changed.count(), 0);
            models.chooseEar(timing.at(1));
            QCOMPARE(models.ear()->modelId(), u"hubert-ja"_s);
            QCOMPARE(changed.count(), 1);
            models.chooseEar(timing.at(1));
            QCOMPARE(changed.count(), 1);
            QCOMPARE(translation.count(), 0);
        }
        AiModels models(&settings, directory);
        QCOMPARE(models.ear()->modelId(), u"hubert-ja"_s);
        models.ear()->remove();
        QCOMPARE(models.ear()->modelId(), u"w2v-bert-lyrics"_s);
        models.ear()->remove();
        // No implicit use of language-specific experimental or non-commercial weights.
        QVERIFY(!models.ear()->isReady());
        QVERIFY(models.timing().at(2)->isReady());
        models.chooseEar(models.timing().at(2));
        QCOMPARE(models.ear()->modelId(), u"mms-300m"_s);
        models.ear()->remove();
        QCOMPARE(models.ear(), models.timing().first());
        QVERIFY(!models.ear()->isReady());
    }

    void retiredTimingSelectionsFallBackWithoutDeletingLocalFiles()
    {
        QTemporaryDir directory;
        Settings settings(directory.filePath(u"settings.conf"_s));
        const auto modelsPath = directory.filePath(u"models"_s);
        const AiModels initial(&settings, modelsPath);
        QVERIFY(QDir().mkpath(modelsPath));
        const auto *hubert = initial.timing().at(1);
        QFile retained(hubert->path());
        QVERIFY(retained.open(QIODevice::WriteOnly));
        QVERIFY(retained.resize(qint64(hubert->size())));
        retained.close();
        for (const QString &retired : {u"wav2vec2-en-960h"_s, u"wav2vec2-ja-xlsr"_s}) {
            const auto path = QDir(modelsPath).filePath(retired + u".onnx"_s);
            QFile previous(path);
            QVERIFY(previous.open(QIODevice::WriteOnly));
            QCOMPARE(previous.write("keep"), 4);
            previous.close();
            settings.setValue("aiTimingModel"_L1, retired);
            const AiModels models(&settings, modelsPath);
            QCOMPARE(models.ear()->modelId(), u"hubert-ja"_s);
            QVERIFY(QFile::exists(path));
        }
    }

    void installingAModelPreservesOtherModelsAndPartials()
    {
        QTemporaryDir dir;
        Settings settings(dir.filePath(u"settings.conf"_s));
        AiModels models(&settings, dir.path());
        for (const auto &file : {u"hubert-ja.onnx"_s, u"mms-300m.onnx.part"_s, u"fixture.data.part"_s}) {
            QFile saved(dir.filePath(file));
            QVERIFY(saved.open(QIODevice::WriteOnly));
            QCOMPARE(saved.write("abc"), 3);
        }
        // A complete resumable download goes through the actual verification
        // and promotion logic, without a network request or real model files.
        AiModel fixture({u"fixture"_s, {}, {}, {}, {}, u"test.data"_s, 3,
                         "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}, &models);
        fixture.download();
        QTRY_VERIFY(fixture.isReady());
        for (const auto &file : {u"hubert-ja.onnx"_s, u"mms-300m.onnx.part"_s, u"fixture.data"_s}) {
            QFile saved(dir.filePath(file));
            QVERIFY(saved.open(QIODevice::ReadOnly));
            QCOMPARE(saved.readAll(), "abc");
        }
    }

    void helperIsStoppedAndStartedAgain()
    {
        Rig rig;
        const auto run = [&](const QString &job, CancelToken token, QString *end) -> QCoro::Task<> {
            try {
                co_await rig.helper.run({{u"job"_s, job}}, {}, token);
                *end = u"done"_s;
            } catch (const Cancelled &) {
                *end = u"cancelled"_s;
            } catch (const AiError &error) {
                *end = error.reason();
            }
        };
        TaskSlot slot;
        QString waited, next, died, after;
        detach(run(u"wait"_s, slot.renew(), &waited));
        QTRY_VERIFY(rig.helper.isRunning());
        detach(run(u"readings"_s, std::make_shared<Cancellation>(), &next));
        slot.cancel();
        QTRY_COMPARE(waited, u"cancelled"_s);
        QTRY_COMPARE(next, u"done"_s);
        detach(run(u"die"_s, std::make_shared<Cancellation>(), &died));
        QTRY_COMPARE(died, u"helper"_s);
        detach(run(u"readings"_s, std::make_shared<Cancellation>(), &after));
        QTRY_COMPARE(after, u"done"_s);
    }

    void automaticTimingPreviewsCurrentFirstAndReusesTheNextSong()
    {
        Rig rig;
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        const auto first = rig.song(u"First"_s, "first\nsecond");
        const auto next = rig.song(u"Next"_s, "next\nagain");
        rig.player.play(first, {first, next});
        std::shared_ptr<PendingCall> play;
        QVERIFY(QTest::qWaitFor([&] { return (play = rig.core.take(u"playFile"_s)) != nullptr; }));
        play->succeed();
        QTRY_VERIFY(rig.tools.isPreviewing());
        QTRY_COMPARE(rig.core.heard.size(), 2);
        QTRY_VERIFY(!rig.tools.isPreparing());
        QCOMPARE(rig.core.heard, (QStringList{first.localPath(), next.localPath()}));
        QVERIFY(!rig.player.keptLyrics(first));
        QVERIFY(!rig.player.keptLyrics(next));
        rig.tools.discard();
        QVERIFY(!rig.player.lyricsSynchronized());
        rig.play(next);
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.core.heard.size(), 2);
        rig.settings.setAutomaticLyricsTiming(Settings::NoTiming);
        QVERIFY(!rig.tools.isPreviewing());
        QVERIFY(!rig.player.lyricsSynchronized());
        QVERIFY(!rig.player.keptLyrics(next));
    }

    void visibleOnlyPausesLookaheadAndKeepsInFlightWork()
    {
        Rig rig;
        rig.settings.setLyricsLookahead(2);
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        rig.settings.setLyricsTimingMode(Settings::TimingVisible);
        rig.tools.setViewed(&rig.view, false);
        const auto current = rig.song(u"Current"_s, "[00:01]hold-queue");
        const auto next = rig.song(u"Next"_s, "[00:01]second");
        const auto last = rig.song(u"Last"_s, "[00:01]third");
        const auto state = [&](int index) {
            return rig.tools.preparationStatus().value(index).toMap().value(u"state"_s).toString();
        };
        rig.player.play(current, {current, next, last});
        const auto play = rig.core.take(u"playFile"_s);
        QVERIFY(play);
        play->succeed();
        QTRY_COMPARE(state(0), u"hidden"_s);
        QTest::qWait(550);
        QVERIFY(rig.player.lyricsLookups().isEmpty());
        QCOMPARE(rig.tools.checks, 0);
        QVERIFY(!rig.helper.isRunning());
        {
            QObject other;
            rig.tools.setViewed(&rig.view, true);
            rig.tools.setViewed(&other, true);
            rig.tools.setViewed(&rig.view, false);
            QTRY_COMPARE(rig.timingTargets().size(), 1);
            QCOMPARE(state(0), u"inference"_s);
            QCOMPARE(rig.core.heard, QStringList{current.localPath()});
            QCOMPARE(rig.player.lyricsLookups().size(), 2);
        } // The last view was destroyed, not explicitly hidden.
        QVERIFY(rig.player.lyricsLookups().isEmpty());
        QVERIFY(rig.tools.isPreparing());
        QFile release(rig.directory.filePath(u"helper.release"_s));
        QVERIFY(release.open(QIODevice::WriteOnly));
        release.close();
        QTRY_VERIFY(!rig.tools.isPreparing());
        QTest::qWait(550);
        QCOMPARE(rig.core.heard.size(), 1);
        QVERIFY(!rig.tools.isPreviewing());
        rig.tools.setViewed(&rig.view, true);
        QTRY_COMPARE(state(0), u"applied"_s);
        QTRY_COMPARE(state(2), u"ready"_s);
        QCOMPARE(state(1), u"ready"_s);
        QCOMPARE(rig.core.heard, (QStringList{current.localPath(), next.localPath(), last.localPath()}));
        rig.tools.setViewed(&rig.view, false);
        rig.settings.setLyricsTimingMode(Settings::TimingOff);
        QVERIFY(!rig.tools.isPreviewing());
        rig.settings.setLyricsTimingMode(Settings::TimingAlways);
        QTRY_COMPARE(state(0), u"applied"_s);
        QTRY_COMPARE(state(2), u"ready"_s);
        QCOMPARE(rig.timingTargets().size(), 6);
        QVERIFY(!rig.tools.isManualPreview());
    }

    void inFlightLookaheadCanBecomeCurrentWithoutReloading()
    {
        Rig rig;
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        rig.settings.setLyricsTimingMode(Settings::TimingVisible);
        const auto a = rig.song(u"Lead"_s, "[00:01]already timed");
        const auto b = rig.song(u"Next"_s, "hold-queue");
        rig.player.play(a, {a, b});
        const auto play = rig.core.take(u"playFile"_s);
        QVERIFY(play);
        play->succeed();
        QTRY_COMPARE(rig.timingTargets().size(), 1);
        QCOMPARE(rig.core.heard, QStringList{b.localPath()});
        rig.tools.setViewed(&rig.view, false);
        QVERIFY(rig.tools.isPreparing());
        rig.tools.setViewed(&rig.view, true);
        QTRY_COMPARE(rig.player.preparedLyrics().size(), 1);
        QVERIFY(rig.tools.isPreparing());
        rig.core.endOfTrack = true;
        std::shared_ptr<PendingCall> next;
        QVERIFY(QTest::qWaitFor([&] { return (next = rig.core.take(u"playFile"_s)) != nullptr; }));
        next->succeed();
        QTRY_VERIFY(rig.player.isPlaying() && rig.player.hasLyrics());
        QCOMPARE(rig.player.currentSong().uri, b.uri);
        QVERIFY(rig.tools.isPreparing());
        QFile release(rig.directory.filePath(u"helper.release"_s));
        QVERIFY(release.open(QIODevice::WriteOnly));
        release.close();
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.core.heard, QStringList{b.localPath()});
        QCOMPARE(rig.timingTargets().size(), 1);
    }

    void hiddenLyricsNeverBlockManualTiming()
    {
        Rig rig;
        rig.settings.setLyricsTimingMode(Settings::TimingVisible);
        rig.tools.setViewed(&rig.view, false);
        rig.play(rig.song(u"Hidden"_s, "first"));
        rig.tools.timeLyrics();
        QTRY_VERIFY(rig.tools.isManualPreview());
        rig.settings.setLyricsTimingMode(Settings::TimingOff);
        QVERIFY(rig.tools.isManualPreview());
        rig.tools.discard();
        rig.tools.timeAnew();
        QTRY_VERIFY(rig.tools.isManualPreview());
        QCOMPARE(rig.timingTargets().size(), 2);
        QCOMPARE(rig.tools.checks, 0);
    }

    void hidingDuringAudioRetrievalPreventsInference()
    {
        Rig rig;
        rig.settings.setLyricsTimingMode(Settings::TimingVisible);
        rig.core.onHear = [&] { rig.tools.setViewed(&rig.view, false); };
        rig.play(rig.song(u"Switch"_s, "first"));
        QTRY_COMPARE(rig.core.heard.size(), 1);
        QTRY_VERIFY(!rig.tools.isPreparing());
        QVERIFY(!rig.helper.isRunning());
        QVERIFY(rig.timingTargets().isEmpty());
        rig.core.onHear = {};
        rig.tools.setViewed(&rig.view, true);
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.timingTargets().size(), 1);
    }

    void singingModelIsAnExplicitPairAndSurvivesUnavailableRuntime()
    {
        QTemporaryDir dir;
        Settings settings(dir.filePath(u"timing.conf"_s));
        {
            AiModels models(&settings, dir.path(), nullptr, true);
            auto *tifa = models.timing().last();
            QCOMPARE(tifa->modelId(), u"tifa-ja-st"_s);
            QCOMPARE(tifa->license(), u"CC BY-NC-SA 4.0"_s);
            tifa->download(); // no consent: not even a .part file
            QCOMPARE(tifa->state(), AiModel::Absent);
            QVERIFY(!QFileInfo::exists(tifa->path() + u".part"_s));
            QFile zip(tifa->path());
            QVERIFY(zip.open(QIODevice::WriteOnly));
            QVERIFY(zip.resize(qint64(tifa->size())));
        }
        {
            AiModels models(&settings, dir.path(), nullptr, true);
            models.chooseEar(models.timing().last());
            QCOMPARE(models.ear(), models.timing().first()); // no anchor model yet
            QFile music(models.ear()->path());
            QVERIFY(music.open(QIODevice::WriteOnly));
            QVERIFY(music.resize(qint64(models.ear()->size())));
        }
        {
            AiModels models(&settings, dir.path(), nullptr, true);
            auto *tifa = models.timing().last();
            auto *music = models.timing().first();
            QCOMPARE(models.ear(), music);
            models.chooseEar(tifa);
            Lyrics source;
            LyricLine row;
            row.words = u"君の歌"_s;
            source.lines.append(row);
            QCOMPARE(models.timingFor(source, 5000), tifa);
            source.language = u"zh-CN"_s;
            QCOMPARE(models.timingFor(source, 5000), music);
            source.language.clear();
            source.lines.first().words = u"君の歌 사랑"_s;
            QCOMPARE(models.timingFor(source, 5000), music);
            source.lines.first().words = u"君の歌 α"_s;
            QCOMPARE(models.timingFor(source, 5000), tifa);
            source.lines.first().words = u"君の歌 αγάπη"_s;
            QCOMPARE(models.timingFor(source, 5000), music);
            source.lines.first().words = u"君の歌〆ｰ"_s;
            source.language = u"jpn"_s;
            QCOMPARE(models.timingFor(source, 5000), tifa);
            source.language.clear();
            source.lines.first().words = u"未来"_s;
            QCOMPARE(models.timingFor(source, 5000), music);
            source.lines.first().words = u"未来ー"_s;
            QCOMPARE(models.timingFor(source, 5000), music);
            source.lines.first().words = u"きみ"_s;
            models.setAutomaticTimingModel(true);
            QCOMPARE(models.timingFor(source, 5000), music);
            models.setAutomaticTimingModel(false);
            QCOMPARE(models.timingFor(source, 5000), tifa);
        }
        {
            AiModels missing(&settings, dir.path());
            QCOMPARE(missing.ear()->modelId(), u"w2v-bert-lyrics"_s);
        }
        AiModels restored(&settings, dir.path(), nullptr, true);
        QCOMPARE(restored.ear()->modelId(), u"tifa-ja-st"_s);
        restored.timing().first()->remove();
        QCOMPARE(restored.ear(), restored.timing().first());
        QVERIFY(restored.timing().last()->isReady());
    }

    void weakAcousticEvidenceIsNotARetryableSingingFailure()
    {
        Rig rig(false, true, true);
        rig.models.chooseEar(rig.models.timing().last());
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        const auto song = rig.song(u"Other recording"_s, "[00:01]別のうた");
        rig.play(song);
        QTRY_COMPARE(rig.tools.preparationStatus().value(0).toMap().value(u"state"_s).toString(), u"weak"_s);
        QCOMPARE(rig.core.heard.size(), 1);
        QVERIFY(!rig.tools.isPreviewing());
        QVERIFY(!rig.player.keptLyrics(song));
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 1000u);
    }

    void transientPressureBeforeConfirmationDoesNotBlacklistTheSong_data()
    {
        QTest::addColumn<bool>("recover");
        QTest::newRow("recovers") << true;
        QTest::newRow("still constrained on retry") << false;
    }

    void transientPressureBeforeConfirmationDoesNotBlacklistTheSong()
    {
        QFETCH(bool, recover);
        Rig rig;
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        const auto song = rig.song(u"Busy"_s, "[00:02.700]clock-trace\n[00:04]second");
        const auto state = [&] {
            return rig.tools.preparationStatus().value(0).toMap().value(u"state"_s).toString();
        };
        // Available at the start, then constrained after the audio has been fetched.
        rig.core.onHear = [&] { rig.tools.ready = recover && rig.core.heard.size() == 2; };
        rig.play(song);
        QTRY_VERIFY(rig.timingTargets().size() == 1 && !rig.tools.isPreparing());
        QVERIFY(!rig.tools.isPreviewing());
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 2700u);
        rig.tools.ready = true;
        QTRY_COMPARE_WITH_TIMEOUT(state(), recover ? u"applied"_s : u"resourceLimit"_s, 6000);
        QCOMPARE(rig.core.heard.count(song.localPath()), 2);
        QCOMPARE(rig.timingTargets().size(), recover ? 3 : 2);
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, recover ? 500u : 2700u);
        if (!recover) {
            rig.tools.ready = true;
            rig.player.durationChanged();
            QTest::qWait(2600); // A failed confirmation must not start an unbounded re-inference loop.
            QCOMPARE(rig.core.heard.count(song.localPath()), 2);
        }
    }

    void automaticCorrectionUsesAcousticEvidence_data()
    {
        QTest::addColumn<QByteArray>("source");
        QTest::addColumn<QString>("state");
        QTest::addColumn<uint>("first");
        QTest::addColumn<int>("calls");
        QTest::newRow("large source offset") << QByteArray("[00:02.700]clock-trace\n[00:04]second") << u"applied"_s << 500u << 2;
        QTest::newRow("sub 250 ms") << QByteArray("[00:00.700]clock-trace\n[00:01.700]second") << u"applied"_s << 500u << 1;
        QTest::newRow("strong guided correction") << QByteArray("[00:00.600]clock-trace\n[00:01.600]second") << u"applied"_s << 500u << 1;
        QTest::newRow("insignificant at this precision") << QByteArray("[00:00.510]clock-trace\n[00:01.510]second") << u"unchanged"_s << 510u << 1;
        QTest::newRow("checks disagree") << QByteArray("[00:01]clock-trace\n[00:02]disagree") << u"disagree"_s << 1000u << 2;
        QTest::newRow("weak line retained") << QByteArray("[00:00.680]clock-trace\n[00:01.680]low-evidence\n[00:02.680]third") << u"applied"_s << 500u << 1;
    }

    void automaticCorrectionUsesAcousticEvidence()
    {
        QFETCH(QByteArray, source);
        QFETCH(QString, state);
        QFETCH(uint, first);
        QFETCH(int, calls);
        Rig rig;
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        const auto song = rig.song(u"Acoustic correction"_s, source);
        rig.play(song);
        const auto original = rig.player.sourceLyrics()->lines.first().startTimeMs;
        QTRY_COMPARE(rig.tools.preparationStatus().value(0).toMap().value(u"state"_s).toString(), state);
        QCOMPARE(rig.tools.isPreviewing(), state == "applied"_L1);
        QCOMPARE(rig.player.sourceLyrics()->lines.first().startTimeMs, original);
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, first);
        if (source.contains("low-evidence")) {
            QCOMPARE(rig.player.shownLyrics()->lines.at(1).startTimeMs, 1680u);
            QVERIFY(rig.player.shownLyrics()->lines.at(1).timings.isEmpty());
            QVERIFY(!rig.player.shownLyrics()->lines.first().timings.isEmpty());
        }
        QCOMPARE(rig.core.heard.size(), 1); // reuse the same recording
        QCOMPARE(rig.timingTargets().size(), calls);
        QFile trace(rig.directory.filePath(u"helper.clock"_s));
        QVERIFY(trace.open(QIODevice::ReadOnly));
        QCOMPARE(trace.readAll(), calls == 1 ? QByteArray("guided\n") : QByteArray("guided\nreframed\n"));
        QVERIFY(!rig.player.keptLyrics(song));
    }

    void moderateConfidenceRequiresAndAppliesConsistentRecheck()
    {
        // A moderate-confidence (0.60) synthetic singing track with a sub-350 ms
        // offset triggers +10 ms re-inference confirmation instead of skipping as weak.
        {
            Rig rig;
            rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
            const auto song = rig.song(u"Synth ok"_s, "[00:00.700]clock-trace\n[00:01.700]synth-mod");
            rig.play(song);
            QTRY_COMPARE(rig.tools.preparationStatus().value(0).toMap().value(u"state"_s).toString(), u"applied"_s);
            QVERIFY(rig.tools.isPreviewing());
            QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 500u);
            QCOMPARE(rig.timingTargets().size(), 2);
            QFile trace(rig.directory.filePath(u"helper.clock"_s));
            QVERIFY(trace.open(QIODevice::ReadOnly));
            QCOMPARE(trace.readAll(), QByteArray("guided\nreframed\n"));
        }
        // When the shifted re-inference disagrees, the moderate track is rejected cleanly.
        {
            Rig rig;
            rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
            const auto song = rig.song(u"Synth disagree"_s,
                                       "[00:00.700]clock-trace\n[00:01.700]synth-mod\n[00:02.700]disagree");
            rig.play(song);
            QTRY_COMPARE(rig.tools.preparationStatus().value(0).toMap().value(u"state"_s).toString(), u"disagree"_s);
            QVERIFY(!rig.tools.isPreviewing());
            QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 700u);
            QCOMPARE(rig.timingTargets().size(), 2);
        }
    }

    void untimedSyntheticSongAcceptedWithTifaClarity()
    {
        Rig rig(false, true, true);
        rig.models.chooseEar(rig.models.timing().last()); // tifa-ja-st
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        const auto song = rig.song(u"Untimed synth"_s, "きみのうた\nsynth-tifa");
        rig.play(song);
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 500u);

        // Without TIFA clarity, mean confidence 0.44 stays rejected as weak.
        Rig plain;
        plain.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        plain.play(plain.song(u"Untimed weak"_s, "きみのうた\nsynth-tifa"));
        QTRY_COMPARE(plain.tools.preparationStatus().value(0).toMap().value(u"state"_s).toString(), u"weak"_s);
        QVERIFY(!plain.tools.isPreviewing());

        // Plain w2v-BERT low-confidence free alignment pinned to both recording
        // edges ([30 ms .. duration - 30 ms]) is rejected as weak even without TIFA.
        Rig pinned;
        pinned.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        pinned.core.sound = QByteArray(128'000 * 2, '\1'); // 8 s at 16 kHz s16le matching Rig::song()
        pinned.play(pinned.song(u"Edge pinned"_s, "edge-pinned\nきみのうた\nほしのうた\nそらのうた"));
        QTRY_COMPARE(pinned.tools.preparationStatus().value(0).toMap().value(u"state"_s).toString(), u"weak"_s);
        QVERIFY(!pinned.tools.isPreviewing());
    }

    void acousticEvidenceHandlesTifaClarityDeadbandsSingleCharAndZeroUnshift()
    {
        using acousticLyrics::Status;
        struct Row { quint32 start; QString words; };
        auto makeLyrics = [](const QList<Row> &items) {
            Lyrics lyrics;
            lyrics.synchronized = true;
            for (const auto &item : items) {
                LyricLine line;
                line.startTimeMs = item.start;
                line.endTimeMs = item.start + 800;
                line.words = item.words;
                lyrics.lines.append(line);
            }
            return lyrics;
        };
        auto makeLine = [](int start, const QString &text, double conf, bool heard = true, double clarity = -1.0) {
            QJsonObject obj{
                {u"start"_s, start},
                {u"end"_s, start + 600},
                {u"confidence"_s, conf},
                {u"heard"_s, heard},
                {u"words"_s, QJsonArray{QJsonObject{
                    {u"at"_s, 0}, {u"length"_s, int(text.size())}, {u"start"_s, start}, {u"end"_s, start + 600}}}},
            };
            if (clarity >= 0.0) obj.insert(u"clarity"_s, clarity);
            return obj;
        };

        // 1. TIFA clarity + compensated +90 ms positive move confirms via Pass 2 and applies;
        //    uncompensated rten-cpu +90 ms stays inside the +105 ms lead deadband.
        const auto song = makeLyrics({{1000u, u"きみのうた"_s}, {3000u, u"ほしのうた"_s}, {5000u, u"そらのうた"_s}});
        const QJsonObject tifaPass1{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"tifa"_s, QJsonObject{{u"accepted"_s, 3}, {u"backend"_s, u"ort-cpu"_s}}},
            {u"lines"_s, QJsonArray{
                makeLine(1090, u"きみのうた"_s, 0.48, true, 0.58),
                makeLine(3090, u"ほしのうた"_s, 0.49, true, 0.56),
                makeLine(5090, u"そらのうた"_s, 0.48, true, 0.60),
            }},
        };
        const QJsonObject tifaPass2{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"tifa"_s, QJsonObject{{u"accepted"_s, 3}, {u"backend"_s, u"ort-cpu"_s}}},
            {u"lines"_s, QJsonArray{
                makeLine(1100, u"きみのうた"_s, 0.48, true, 0.58),
                makeLine(3100, u"ほしのうた"_s, 0.49, true, 0.56),
                makeLine(5100, u"そらのうた"_s, 0.48, true, 0.60),
            }},
        };
        QCOMPARE(acousticLyrics::assess(song, {0, 1, 2}, tifaPass1, 10'000).status, Status::CheckLargeMove);
        const auto tifaRes = acousticLyrics::assess(song, {0, 1, 2}, tifaPass1, 10'000, tifaPass2, 10);
        QCOMPARE(tifaRes.status, Status::Applied);
        QCOMPARE(tifaRes.lyrics.lines.at(0).startTimeMs, 1090u);

        // Only 2/4 TIFA lines on a low-mean (0.53) 4-line track cannot bypass songNeedsConfirm.
        const auto fourTifa = makeLyrics({
            {1000u, u"きみのうた"_s}, {3000u, u"ほしのうた"_s}, {5000u, u"そらのうた"_s}, {7000u, u"かぜのうた"_s}});
        const QJsonObject weakTifaPass{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"tifa"_s, QJsonObject{{u"accepted"_s, 2}, {u"backend"_s, u"ort-cpu"_s}}},
            {u"lines"_s, QJsonArray{
                makeLine(1200, u"きみのうた"_s, 0.56, true, 0.60),
                makeLine(3200, u"ほしのうた"_s, 0.58, true, 0.62),
                makeLine(5200, u"そらのうた"_s, 0.48),
                makeLine(7200, u"かぜのうた"_s, 0.50),
            }},
        };
        QCOMPARE(acousticLyrics::assess(fourTifa, {0, 1, 2, 3}, weakTifaPass, 10'000).status, Status::Weak);

        const QJsonObject hubertPass{
            {u"backend"_s, u"rten-cpu"_s},
            {u"lines"_s, QJsonArray{
                makeLine(1090, u"きみのうた"_s, 0.90),
                makeLine(3090, u"ほしのうた"_s, 0.90),
                makeLine(5090, u"そらのうた"_s, 0.90),
            }},
        };
        QCOMPARE(acousticLyrics::assess(song, {0, 1, 2}, hubertPass, 10'000).status, Status::Unchanged);

        // 2. Single-character Japanese lines & start == 0 clamped on +10 ms Pass 2 unshift cleanly.
        const auto brief = makeLyrics({{500u, u"空"_s}, {2500u, u"海"_s}});
        const QJsonObject zeroPass1{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{makeLine(0, u"空"_s, 0.62), makeLine(2000, u"海"_s, 0.64)}},
        };
        const QJsonObject zeroPass2{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{makeLine(0, u"空"_s, 0.60), makeLine(2010, u"海"_s, 0.63)}},
        };
        QCOMPARE(acousticLyrics::assess(brief, {0, 1}, zeroPass1, 6000).status, Status::CheckLargeMove);
        const auto zeroRes = acousticLyrics::assess(brief, {0, 1}, zeroPass1, 6000, zeroPass2, 10);
        QCOMPARE(zeroRes.status, Status::Applied);
        QCOMPARE(zeroRes.lyrics.lines.at(0).startTimeMs, 0u);
        QCOMPARE(zeroRes.lyrics.lines.at(1).startTimeMs, 2000u);

        // 3. One-line-shifted (wrapped) negative control stays rejected under moderate confidence.
        const auto wrapped = makeLyrics({
            {1000u, u"いちばん"_s}, {3000u, u"にばんめ"_s}, {5000u, u"さんばん"_s}, {7000u, u"よんばん"_s}});
        const QJsonObject wrappedPass{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(100, u"いちばん"_s, 0.10, false),
                makeLine(1020, u"にばんめ"_s, 0.62),
                makeLine(3010, u"さんばん"_s, 0.64),
                makeLine(5030, u"よんばん"_s, 0.60),
            }},
        };
        QCOMPARE(acousticLyrics::assess(wrapped, {0, 1, 2, 3}, wrappedPass, 10'000).status, Status::Disagree);

        // 4. Chaotic per-line jumps on a moderate track and unanimous TIFA rejection are blocked,
        //    while smooth monotonic drift (0 -> +1800 ms) still confirms cleanly.
        const auto four = makeLyrics({
            {1000u, u"そらのうた"_s}, {3500u, u"うみのうた"_s}, {6000u, u"ほしのうた"_s}, {8500u, u"かぜのうた"_s}});
        const QJsonObject chaoticPass{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(2200, u"そらのうた"_s, 0.62),
                makeLine(2900, u"うみのうた"_s, 0.64),
                makeLine(8800, u"ほしのうた"_s, 0.63),
                makeLine(9100, u"かぜのうた"_s, 0.61),
            }},
        };
        QCOMPARE(acousticLyrics::assess(four, {0, 1, 2, 3}, chaoticPass, 15'000).status, Status::Disagree);

        const QJsonObject tifaZeroPass{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"tifa"_s, QJsonObject{{u"windows"_s, 2}, {u"accepted"_s, 0}, {u"backend"_s, u"ort-cpu"_s}}},
            {u"lines"_s, QJsonArray{
                makeLine(1500, u"そらのうた"_s, 0.85),
                makeLine(4000, u"うみのうた"_s, 0.85),
                makeLine(6500, u"ほしのうた"_s, 0.85),
                makeLine(9000, u"かぜのうた"_s, 0.85),
            }},
        };
        QCOMPARE(acousticLyrics::assess(four, {0, 1, 2, 3}, tifaZeroPass, 15'000).status, Status::Weak);

        const QJsonObject driftPass1{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(1000, u"そらのうた"_s, 0.64),
                makeLine(4100, u"うみのうた"_s, 0.65),
                makeLine(7200, u"ほしのうた"_s, 0.64),
                makeLine(10300, u"かぜのうた"_s, 0.66),
            }},
        };
        const QJsonObject driftPass2{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(1010, u"そらのうた"_s, 0.63),
                makeLine(4120, u"うみのうた"_s, 0.64),
                makeLine(7210, u"ほしのうた"_s, 0.65),
                makeLine(10320, u"かぜのうた"_s, 0.65),
            }},
        };
        QCOMPARE(acousticLyrics::assess(four, {0, 1, 2, 3}, driftPass1, 15'000, driftPass2, 10).status,
                 Status::Applied);

        // 5. Wrapped lyric with an unconfirmed moderate end line and a 4-line moderate
        //    clip with only 2/4 Pass-2 survival are both rejected as Disagree.
        const QJsonObject wrapEdge1{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(3510, u"そらのうた"_s, 0.98),
                makeLine(6020, u"うみのうた"_s, 0.99),
                makeLine(8500, u"ほしのうた"_s, 0.97),
                makeLine(10200, u"かぜのうた"_s, 0.62),
            }},
        };
        const QJsonObject wrapEdge2{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(3520, u"そらのうた"_s, 0.98),
                makeLine(6030, u"うみのうた"_s, 0.99),
                makeLine(8510, u"ほしのうた"_s, 0.97),
                makeLine(10830, u"かぜのうた"_s, 0.56),
            }},
        };
        QCOMPARE(acousticLyrics::assess(four, {0, 1, 2, 3}, wrapEdge1, 15'000, wrapEdge2, 10).status,
                 Status::Disagree);

        const QJsonObject halfBreak1{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(700, u"そらのうた"_s, 0.62),
                makeLine(3200, u"うみのうた"_s, 0.62),
                makeLine(5700, u"ほしのうた"_s, 0.62),
                makeLine(8200, u"かぜのうた"_s, 0.62),
            }},
        };
        const QJsonObject halfBreak2{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(710, u"そらのうた"_s, 0.62),
                makeLine(3210, u"うみのうた"_s, 0.62),
                makeLine(5900, u"ほしのうた"_s, 0.60),
                makeLine(8210, u"かぜのうた"_s, 0.54),
            }},
        };
        QCOMPARE(acousticLyrics::assess(four, {0, 1, 2, 3}, halfBreak1, 15'000, halfBreak2, 10).status,
                 Status::Disagree);

        // 6. After Pass-2 confirmation, an unconfirmed line in a -2000 ms song
        //    receives the confirmed trend without model word timings and never
        //    domino-wipes confirmed neighbours in overlay().
        const auto shifted = makeLyrics({
            {2575u, u"そらのうた"_s}, {4905u, u"うみのうた"_s},
            {6810u, u"ほしのうた"_s}, {8850u, u"かぜのうた"_s}});
        const QJsonObject prop1{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(570, u"そらのうた"_s, 0.73),
                makeLine(2890, u"うみのうた"_s, 0.65),
                makeLine(4810, u"ほしのうた"_s, 0.74),
                makeLine(6850, u"かぜのうた"_s, 0.72),
            }},
        };
        const QJsonObject prop2{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(590, u"そらのうた"_s, 0.81),
                makeLine(3090, u"うみのうた"_s, 0.60), // +190 ms -> unconfirmed
                makeLine(4820, u"ほしのうた"_s, 0.75),
                makeLine(6860, u"かぜのうた"_s, 0.74),
            }},
        };
        const auto propRes = acousticLyrics::assess(shifted, {0, 1, 2, 3}, prop1, 12'000, prop2, 10);
        QCOMPARE(propRes.status, Status::Applied);
        QCOMPARE(propRes.lyrics.lines.at(0).startTimeMs, 575u);
        QVERIFY(propRes.lyrics.lines.at(1).startTimeMs >= 2800u && propRes.lyrics.lines.at(1).startTimeMs <= 3000u);
        QVERIFY(propRes.lyrics.lines.at(1).timings.isEmpty());
        QCOMPARE(propRes.lyrics.lines.at(2).startTimeMs, 4810u);
        QVERIFY(!propRes.lyrics.lines.at(2).timings.isEmpty());
        QCOMPARE(propRes.lyrics.lines.at(3).startTimeMs, 6850u);

        // 7. Single full-line span TTML (timings.size() == 1) is NOT treated as
        //    word-synced and clears any stale single span on overlay.
        auto singleSpan = makeLyrics({{2000u, u"そらのうた"_s}, {4000u, u"うみのうた"_s}});
        singleSpan.lines[0].timings = {LyricWord{2000u, 2800u, 0, 5}};
        singleSpan.lines[1].timings = {LyricWord{4000u, 4800u, 0, 5}};
        const QJsonObject span1{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{makeLine(1000, u"そらのうた"_s, 0.90), makeLine(3000, u"うみのうた"_s, 0.90)}},
        };
        const QJsonObject span2{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{makeLine(1010, u"そらのうた"_s, 0.90), makeLine(3010, u"うみのうた"_s, 0.90)}},
        };
        const auto spanRes = acousticLyrics::assess(singleSpan, {0, 1}, span1, 8000, span2, 10);
        QCOMPARE(spanRes.status, Status::Applied);
        QCOMPARE(spanRes.lyrics.lines.at(0).startTimeMs, 1000u);
        QCOMPARE(spanRes.lyrics.lines.at(1).startTimeMs, 3000u);

        // 8. Strong-move coherence guard blocks incoherent tens-of-seconds wrong-song
        //    jumps even when every line clears >= 0.76 (PJSsuite:neg_wrong_song), while
        //    still allowing genuine 2-line drift, huge constant offsets, and MV steps.
        const auto twoShort = makeLyrics({{2700u, u"そらのうた"_s}, {5600u, u"うみのうた"_s}});
        const QJsonObject wrongStrong2{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(4550, u"そらのうた"_s, 0.92),
                makeLine(37660, u"うみのうた"_s, 0.95),
            }},
        };
        QCOMPARE(acousticLyrics::assess(twoShort, {0, 1}, wrongStrong2, 122'652).status, Status::Disagree);

        // Chaotic 4-line strong wrong song (strictly increasing starts, chaotic deltas) is blocked.
        const QJsonObject wrongStrong4{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(3000, u"そらのうた"_s, 0.92),  // +2000
                makeLine(4100, u"うみのうた"_s, 0.90),  // +600
                makeLine(14000, u"ほしのうた"_s, 0.93), // +8000
                makeLine(14600, u"かぜのうた"_s, 0.91), // +6100
            }},
        };
        QCOMPARE(acousticLyrics::assess(four, {0, 1, 2, 3}, wrongStrong4, 30'000).status, Status::Disagree);

        // Genuine 2-line +20 s global offset and 2-line 0..2000 ms drift still pass.
        const auto twoDriftSrc = makeLyrics({{2700u, u"そらのうた"_s}, {7600u, u"うみのうた"_s}});
        const QJsonObject twoDrift1{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(2710, u"そらのうた"_s, 0.95),
                makeLine(5610, u"うみのうた"_s, 0.88),
            }},
        };
        const QJsonObject twoDrift2{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(2720, u"そらのうた"_s, 0.94),
                makeLine(5620, u"うみのうた"_s, 0.87),
            }},
        };
        QCOMPARE(acousticLyrics::assess(twoDriftSrc, {0, 1}, twoDrift1, 12'000, twoDrift2, 10).status,
                 Status::Applied);

        const QJsonObject hugeConst1{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(22700, u"そらのうた"_s, 0.95),
                makeLine(25600, u"うみのうた"_s, 0.95),
            }},
        };
        const QJsonObject hugeConst2{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(22710, u"そらのうた"_s, 0.95),
                makeLine(25610, u"うみのうた"_s, 0.95),
            }},
        };
        QCOMPARE(acousticLyrics::assess(twoShort, {0, 1}, hugeConst1, 40'000, hugeConst2, 10).status,
                 Status::Applied);

        // Genuine 6-line MV interlude step (first 3 lines at 0, last 3 at +15 s) still passes.
        const auto mvSong = makeLyrics({
            {1000u, u"いちばん"_s}, {3000u, u"にばんめ"_s}, {5000u, u"さんばん"_s},
            {7000u, u"よんばん"_s}, {9000u, u"ごばんめ"_s}, {11000u, u"ろくばん"_s}});
        const QJsonObject mv1{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(1000, u"いちばん"_s, 0.92), makeLine(3000, u"にばんめ"_s, 0.92),
                makeLine(5000, u"さんばん"_s, 0.92), makeLine(22000, u"よんばん"_s, 0.92),
                makeLine(24000, u"ごばんめ"_s, 0.92), makeLine(26000, u"ろくばん"_s, 0.92),
            }},
        };
        const QJsonObject mv2{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(1010, u"いちばん"_s, 0.92), makeLine(3010, u"にばんめ"_s, 0.92),
                makeLine(5010, u"さんばん"_s, 0.92), makeLine(22010, u"よんばん"_s, 0.92),
                makeLine(24010, u"ごばんめ"_s, 0.92), makeLine(26010, u"ろくばん"_s, 0.92),
            }},
        };
        QCOMPARE(acousticLyrics::assess(mvSong, {0, 1, 2, 3, 4, 5}, mv1, 35'000, mv2, 10).status,
                 Status::Applied);

        // 9. Pass-2 confidence dip hysteresis applies ONLY when !songNeedsConfirm (U2/T7)
        //    and NEVER weakens moderate-song Pass-2 rejection.
        const QJsonObject u2Pass1{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"tifa"_s, QJsonObject{{u"accepted"_s, 4}, {u"backend"_s, u"ort-cpu"_s}}},
            {u"lines"_s, QJsonArray{
                makeLine(575, u"そらのうた"_s, 0.50, true, 0.72),
                makeLine(2905, u"うみのうた"_s, 0.64, true, 0.72),
                makeLine(4810, u"ほしのうた"_s, 0.81, true, 0.74),
                makeLine(6850, u"かぜのうた"_s, 0.77, true, 0.70),
            }},
        };
        const QJsonObject u2Pass2{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(645, u"そらのうた"_s, 0.23), // < 0.35 -> propagated cleanly
                makeLine(2925, u"うみのうた"_s, 0.36), // >= 0.35, delta 10 ms -> confirmed!
                makeLine(4850, u"ほしのうた"_s, 0.48), // >= 0.35, delta 30 ms -> confirmed!
                makeLine(6910, u"かぜのうた"_s, 0.42), // >= 0.35, delta 50 ms -> confirmed!
            }},
        };
        const auto u2Res = acousticLyrics::assess(shifted, {0, 1, 2, 3}, u2Pass1, 12'000, u2Pass2, 10);
        QCOMPARE(u2Res.status, Status::Applied);
        QCOMPARE(u2Res.lyrics.lines.at(2).startTimeMs, 4825u);

        // 10. High-clarity TIFA (>= 0.65, conf >= 0.38) promotes U6 L00 directly so a
        //     uniform -2000 ms shift applies cleanly, while a weak anchored edge line
        //     without TIFA clarity (T7:neg_wrap_1) and a reversing 4-line drift
        //     (T4:neg_wrap_1) are both rejected as Disagree.
        const auto spacing2s = makeLyrics({
            {3000u, u"そらのうた"_s}, {5000u, u"うみのうた"_s},
            {7000u, u"ほしのうた"_s}, {9000u, u"かぜのうた"_s}});
        const QJsonObject u6Tifa1{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"tifa"_s, QJsonObject{{u"accepted"_s, 4}, {u"backend"_s, u"ort-cpu"_s}}},
            {u"lines"_s, QJsonArray{
                makeLine(1010, u"そらのうた"_s, 0.43, true, 0.73),
                makeLine(3000, u"うみのうた"_s, 0.74, true, 0.72),
                makeLine(5010, u"ほしのうた"_s, 0.86, true, 0.73),
                makeLine(7020, u"かぜのうた"_s, 0.69, true, 0.74),
            }},
        };
        const QJsonObject u6Tifa2{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"tifa"_s, QJsonObject{{u"accepted"_s, 4}, {u"backend"_s, u"ort-cpu"_s}}},
            {u"lines"_s, QJsonArray{
                makeLine(1020, u"そらのうた"_s, 0.44, true, 0.73),
                makeLine(3010, u"うみのうた"_s, 0.75, true, 0.72),
                makeLine(5020, u"ほしのうた"_s, 0.87, true, 0.73),
                makeLine(7030, u"かぜのうた"_s, 0.70, true, 0.74),
            }},
        };
        QCOMPARE(acousticLyrics::assess(spacing2s, {0, 1, 2, 3}, u6Tifa1, 12'000, u6Tifa2, 10).status,
                 Status::Applied);

        // Weak anchored tail edge without TIFA clarity must NEVER exempt a 1-line wrap (T7:neg_wrap_1).
        const auto wrapVarGap = makeLyrics({
            {1000u, u"そらのうた"_s}, {2600u, u"うみのうた"_s},
            {4800u, u"ほしのうた"_s}, {6500u, u"かぜのうた"_s}});
        const QJsonObject t7Wrap{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(2620, u"そらのうた"_s, 0.85), // +1620 (20 ms from L1)
                makeLine(4810, u"うみのうた"_s, 0.88), // +2210 (10 ms from L2)
                makeLine(6530, u"ほしのうた"_s, 0.82), // +1730 (30 ms from L3)
                makeLine(8365, u"かぜのうた"_s, 0.43), // +1865 (weak anchored edge, no clarity)
            }},
        };
        QCOMPARE(acousticLyrics::assess(wrapVarGap, {0, 1, 2, 3}, t7Wrap, 12'000).status, Status::Disagree);

        // 4-line unanchored wrap with a -192 ms reversal on L2->L3 (T4:neg_wrap_1) -> Disagree.
        const QJsonObject t4Wrap{
            {u"backend"_s, u"ggml-vulkan"_s},
            {u"lines"_s, QJsonArray{
                makeLine(950, u"そらのうた"_s, 0.74),  // -50
                makeLine(3605, u"うみのうた"_s, 0.69), // +105
                makeLine(6716, u"ほしのうた"_s, 0.62), // +716
                makeLine(9024, u"かぜのうた"_s, 0.64), // +524 (-192 ms reversal!)
            }},
        };
        QCOMPARE(acousticLyrics::assess(four, {0, 1, 2, 3}, t4Wrap, 12'000).status, Status::Disagree);

        // 11. rten-cpu speech CTC uses calibrated 0.52 moderate floor with full Pass-2
        //     confirmation, while sub-0.52 wrong songs stay Weak and ggml-vulkan stays at 0.58.
        const QJsonObject hubertMod1{
            {u"backend"_s, u"rten-cpu"_s},
            {u"lines"_s, QJsonArray{
                makeLine(575, u"そらのうた"_s, 0.54),
                makeLine(2905, u"うみのうた"_s, 0.55),
                makeLine(4810, u"ほしのうた"_s, 0.56),
                makeLine(6850, u"かぜのうた"_s, 0.53),
            }},
        };
        const QJsonObject hubertMod2{
            {u"backend"_s, u"rten-cpu"_s},
            {u"lines"_s, QJsonArray{
                makeLine(585, u"そらのうた"_s, 0.54),
                makeLine(2915, u"うみのうた"_s, 0.55),
                makeLine(4820, u"ほしのうた"_s, 0.56),
                makeLine(6860, u"かぜのうた"_s, 0.53),
            }},
        };
        QCOMPARE(acousticLyrics::assess(shifted, {0, 1, 2, 3}, hubertMod1, 12'000).status,
                 Status::CheckLargeMove);
        QCOMPARE(acousticLyrics::assess(shifted, {0, 1, 2, 3}, hubertMod1, 12'000, hubertMod2, 10).status,
                 Status::Applied);
        QJsonObject w2vSameConf = hubertMod1;
        w2vSameConf.insert(u"backend"_s, u"ggml-vulkan"_s);
        QCOMPARE(acousticLyrics::assess(shifted, {0, 1, 2, 3}, w2vSameConf, 12'000).status,
                 Status::Weak);
    }

    void failedSingingStageCannotPoisonLookaheadOrReplaceOriginal()
    {
        Rig rig(false, true, true);
        rig.models.chooseEar(rig.models.timing().last());
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        const auto first = rig.song(u"First"_s, "[00:01]失敗のうた");
        rig.play(first);
        const auto stage = [&] {
            return rig.tools.preparationStatus().value(0).toMap().value(u"state"_s).toString();
        };
        QTRY_COMPARE_WITH_TIMEOUT(stage(), u"singingUnavailable"_s, 8000);
        QVERIFY(!rig.tools.isPreviewing());
        QCOMPARE(rig.core.heard.size(), 2);
        QCOMPARE(rig.player.sourceLyrics()->lines.first().startTimeMs, 1000u);
        QVERIFY(!rig.player.keptLyrics(first));
        rig.tools.timeLyrics();
        QTRY_VERIFY(rig.tools.isPreviewing());
        QVERIFY(rig.tools.outcome().contains("w2v-BERT"_L1));
        rig.tools.discard();
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 1000u);
        QVERIFY(!rig.player.keptLyrics(first));
    }

    void reinstallReopensOnlyFailedSingingWorkWhileQueueStaysPut()
    {
        Rig rig(false, true, true);
        rig.models.chooseEar(rig.models.timing().last());
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        const auto current = rig.song(u"Current"_s, "[00:01]別のうた");
        const auto queued = rig.song(u"Queued"_s, "[00:01]失敗のうた");
        rig.player.play(current, {current, queued});
        auto play = rig.core.take(u"playFile"_s);
        QVERIFY(play);
        play->succeed();
        const auto state = [&](int i) {
            return rig.tools.preparationStatus().value(i).toMap().value(u"state"_s).toString();
        };
        QTRY_COMPARE_WITH_TIMEOUT(state(1), u"singingUnavailable"_s, 8000);
        QCOMPARE(state(0), u"weak"_s);
        QCOMPARE(rig.core.heard, (QStringList{current.localPath(), queued.localPath(), queued.localPath()}));
        QFile marker(rig.directory.filePath(u"helper.fixed"_s));
        QVERIFY(marker.open(QIODevice::WriteOnly));
        marker.close();
        // Simulate the verified-archive promotion, without a live download.
        emit rig.models.singingModelReady();
        QTRY_COMPARE(state(1), u"ready"_s);
        QCOMPARE(state(0), u"weak"_s);
        QCOMPARE(rig.core.heard.size(), 4);
        QCOMPARE(rig.core.heard.last(), queued.localPath());
        QVERIFY(!rig.tools.isPreviewing());
        QVERIFY(!rig.player.keptLyrics(queued));
    }

    void missingSingingAnchorsNeverStartAPreview()
    {
        Rig rig(false, true, true);
        rig.models.chooseEar(rig.models.timing().last());
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        const auto song = rig.song(u"Unknown"_s, "時計のうた");
        rig.play(song);
        QTRY_COMPARE(rig.tools.preparationStatus().value(0).toMap().value(u"state"_s).toString(), u"weak"_s);
        QVERIFY(!rig.tools.isPreviewing());
        rig.tools.timeLyrics();
        QTRY_COMPARE(rig.tools.job(), LyricsTools::None);
        QVERIFY(!rig.tools.isPreviewing());
        QVERIFY(!rig.player.keptLyrics(song));
        QVERIFY(!rig.player.lyricsSynchronized());
    }

    void singingPreviewUsesBothModelsAndTwoSongLookahead()
    {
        Rig rig(false, true, true);
        auto *tifa = rig.models.timing().last();
        rig.models.chooseEar(tifa);
        rig.models.setDevice(u"cpu"_s);
        rig.settings.setLyricsLookahead(2);
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        const auto first = rig.song(u"First"_s, "[00:01]きみのうた");
        const auto second = rig.song(u"Second"_s, "[00:01]English");
        const auto third = rig.song(u"Third"_s, "[00:01]波の音");
        rig.player.play(first, {first, second, third});
        auto play = rig.core.take(u"playFile"_s);
        QVERIFY(play);
        play->succeed();
        QTRY_VERIFY(rig.tools.isPreviewing());
        QTRY_VERIFY(rig.core.heard.size() == 3 && !rig.tools.isPreparing());
        QCOMPARE(rig.timingTargets(), (QStringList{
            u"tifa-ja-st cpu"_s, u"tifa-ja-st cpu"_s, // same configured singing model
            u"w2v-bert-lyrics cpu"_s, u"w2v-bert-lyrics cpu"_s, // reframe the same PCM
            u"tifa-ja-st cpu"_s, u"tifa-ja-st cpu"_s}));
        rig.play(third);
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.core.heard.size(), 3);
        QCOMPARE(rig.player.sourceLyrics()->lines.first().startTimeMs, 1000u);
        QVERIFY(!rig.player.keptLyrics(third));
        rig.models.setAutomaticTimingModel(true);
        QVERIFY(!rig.tools.isPreviewing());
        rig.settings.setAutomaticLyricsTiming(Settings::NoTiming);
        rig.models.setAutomaticTimingModel(false);
        rig.tools.timeLyrics();
        QCOMPARE(rig.tools.job(), LyricsTools::Timing);
        tifa->remove();
        QCOMPARE(rig.tools.job(), LyricsTools::None);
        QVERIFY(!rig.tools.isPreviewing());
        QCOMPARE(rig.player.sourceLyrics()->lines.first().startTimeMs, 1000u);
    }

    void hubertWeightsAreKeptOnlyAcrossEligibleLookaheadJobs()
    {
        for (bool hide : {false, true}) {
            Rig rig(false, true);
            rig.models.chooseEar(rig.models.timing().at(1));
            rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
            rig.settings.setLyricsTimingMode(Settings::TimingVisible);
            rig.settings.setLyricsLookahead(2);
            const auto a = rig.song(u"First"_s, "hold-queue");
            const auto b = rig.song(u"Second"_s, "そら");
            const auto c = rig.song(u"Third"_s, "うみ");
            const auto leases = [&] {
                QFile log(rig.directory.filePath(u"helper.lease"_s));
                return log.open(QIODevice::ReadOnly) ? log.readAll() : QByteArray{};
            };
            rig.player.play(a, {a, b, c});
            const auto play = rig.core.take(u"playFile"_s);
            QVERIFY(play);
            play->succeed();
            QTRY_COMPARE(leases(), QByteArray("hubert-ja\n"));
            if (hide) rig.tools.setViewed(&rig.view, false);
            QFile gate(rig.directory.filePath(u"helper.release"_s));
            QVERIFY(gate.open(QIODevice::WriteOnly));
            gate.close();
            if (hide) {
                QTRY_COMPARE_WITH_TIMEOUT(leases(), QByteArray("hubert-ja\nreleased\n"), 2000);
                QCOMPARE(rig.timingTargets().size(), 1);
                rig.tools.setViewed(&rig.view, true);
            }
            QTRY_VERIFY(rig.timingTargets().size() == 3 && !rig.tools.isPreparing());
            QCOMPARE(leases(), hide ? QByteArray("hubert-ja\nreleased\nhubert-ja\n")
                                    : QByteArray("hubert-ja\nhubert-ja\n"));
            QVERIFY(rig.tools.isPreviewing());
        }
    }

    void timingDispatchUsesEachSongsModelAndEffectiveDevice()
    {
        Rig rig(false, true);
        auto *japanese = rig.models.timing().at(1);
        QCOMPARE(japanese->modelId(), u"hubert-ja"_s);
        rig.models.chooseEar(japanese);
        rig.models.setDevice(u"cpu"_s);
        rig.models.setAutomaticTimingModel(true);
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        const auto current = rig.song(u"First"_s, "English words");
        auto next = rig.song(u"Long"_s, "きみのうた");
        next.durationMs = 400'000;
        rig.player.play(current, {current, next});
        const auto play = rig.core.take(u"playFile"_s);
        QVERIFY(play);
        play->succeed();
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.tools.ear()->modelId(), u"w2v-bert-lyrics"_s);
        QTRY_VERIFY(rig.core.heard.size() == 2 && !rig.tools.isPreparing());
        QCOMPARE(rig.timingTargets(), (QStringList{u"w2v-bert-lyrics cpu"_s, u"hubert-ja cpu"_s}));
        QCOMPARE(rig.tools.gpuChecks, (QList<bool>{false, false}));

        rig.play(next);
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.tools.ear(), japanese);
        QCOMPARE(rig.core.heard.size(), 2); // the prepared result was reused
        rig.settings.setAutomaticLyricsTiming(Settings::NoTiming);
        rig.models.setAutomaticTimingModel(false);
        rig.models.setDevice(u"gpu"_s);
        QCOMPARE(rig.tools.ear(), japanese); // Auto did not overwrite the manual preference
        rig.tools.timeLyrics();
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.timingTargets().size(), 3);
        QCOMPARE(rig.timingTargets().last(), u"hubert-ja cpu"_s); // CPU-only backend
    }

    void unrelatedReadinessKeepsAnExplicitTimingInFlight()
    {
        Rig rig(false, true, true);
        rig.models.setAutomaticTimingModel(true);
        rig.play(rig.song(u"English"_s, "English words"));
        auto *unrelated = rig.models.timing().at(2);
        QCOMPARE(unrelated->modelId(), u"mms-300m"_s);
        QVERIFY(unrelated->isReady());
        QSignalSpy changed(&rig.models, &AiModels::earChanged);
        rig.tools.timeLyrics();
        QCOMPARE(rig.tools.job(), LyricsTools::Timing);
        unrelated->remove(); // sparse fixture file, not the selected model
        QVERIFY(!changed.isEmpty());
        QCOMPARE(rig.tools.job(), LyricsTools::Timing);
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.core.heard.size(), 1);

        rig.tools.discard();
        rig.tools.timeLyrics();
        QCOMPARE(rig.tools.job(), LyricsTools::Timing);
        rig.models.timing().first()->remove(); // the model actually in use
        QCOMPARE(rig.tools.job(), LyricsTools::None);
        QVERIFY(rig.tools.timingAbstained());
        QVERIFY(!rig.tools.isPreviewing());
    }

    void unrelatedReadinessKeepsCurrentPreviewAndIndependentQueuedWork()
    {
        Rig rig(false, true, true);
        rig.models.setDevice(u"cpu"_s);
        rig.models.setAutomaticTimingModel(true);
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        const auto current = rig.song(u"Current"_s, "English words");
        auto next = rig.song(u"Queued"_s, "きみのうた");
        next.durationMs = 400'000;
        bool preserved = false;
        rig.core.onHear = [&] {
            if (rig.core.heard.size() != 2) return;
            rig.models.timing().at(2)->remove();
            preserved = rig.tools.isPreviewing() && rig.tools.isPreparing();
        };
        rig.player.play(current, {current, next});
        const auto play = rig.core.take(u"playFile"_s);
        QVERIFY(play);
        play->succeed();
        QTRY_VERIFY(rig.core.heard.size() >= 2 && !rig.tools.isPreparing());
        QVERIFY(preserved);
        QCOMPARE(rig.timingTargets(), (QStringList{u"w2v-bert-lyrics cpu"_s, u"hubert-ja cpu"_s}));
        rig.models.chooseEar(rig.models.timing().at(1)); // still Auto
        QVERIFY(rig.tools.isPreviewing());
        rig.models.setAutomaticTimingModel(false); // manual choice now differs
        QVERIFY(!rig.tools.isPreviewing());
    }

    void preparationToleratesClockRoundingButNotNewRecordingsOrLyrics()
    {
        Rig rig;
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        const auto lead = rig.song(u"Lead"_s, "[00:01]already timed");
        const auto next = rig.song(u"Next"_s, "same source");
        rig.core.onHear = [&] {
            if (rig.core.heard.size() == 1) rig.player.durationChanged(); // unrelated to the queued job
        };
        rig.player.play(lead, {lead, next});
        const auto play = rig.core.take(u"playFile"_s);
        QVERIFY(play);
        play->succeed();
        QTRY_VERIFY(rig.core.heard.size() == 1 && !rig.tools.isPreparing());
        QCOMPARE(rig.core.heard, QStringList{next.localPath()});
        rig.core.duration = 8250;
        rig.play(next);
        QTRY_COMPARE(rig.player.durationMs(), 8250);
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.core.heard.size(), 1);
        QCOMPARE(rig.player.shownLyrics()->lines.last().endTimeMs, 8250u);
        rig.core.duration = 7800;
        QTRY_COMPARE(rig.player.durationMs(), 7800);
        QVERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.player.shownLyrics()->lines.last().endTimeMs, 7800u);
        QCOMPARE(rig.core.heard.size(), 1);

        rig.core.duration = 12000;
        QTRY_VERIFY(rig.core.heard.size() == 2 && rig.tools.isPreviewing());
        rig.settings.setAutomaticLyricsTiming(Settings::NoTiming);
        rig.play(lead);
        auto revised = rig.song(u"Next"_s, "different source");
        revised.durationMs = 12000;
        rig.play(revised);
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.core.heard.size(), 3);
        QCOMPARE(rig.player.shownLyrics()->lines.first().words, u"different source"_s);
    }

    void durationRoundingCannotCrossThePolicyOrLastSungWord()
    {
        Rig rig(false, true);
        rig.models.setDevice(u"cpu"_s);
        rig.models.setAutomaticTimingModel(true);
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        auto song = rig.song(u"Long"_s, "きみのうた");
        // The last 20 ms frame within the music model's soft score budget.
        song.durationMs = (64 * 1024 * 1024 / (921 * 4)) * 20;
        rig.play(song);
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.timingTargets(), QStringList{u"w2v-bert-lyrics cpu"_s});
        rig.core.duration = quint32(song.durationMs + 1);
        QTRY_VERIFY(rig.core.heard.size() == 2 && rig.tools.isPreviewing());
        QCOMPARE(rig.timingTargets().last(), u"hubert-ja cpu"_s);

        auto brief = rig.song(u"Brief"_s, "one\ntwo");
        brief.durationMs = 1950;
        rig.core.duration = 1950;
        rig.play(brief);
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.player.shownLyrics()->lines.last().endTimeMs, 1900u);
        rig.core.duration = 1850; // Only 100 ms shorter, but the last word no longer fits.
        QTRY_COMPARE(rig.player.durationMs(), 1850);
        QVERIFY(!rig.tools.isPreviewing());
        QTRY_VERIFY(rig.core.heard.size() == 4 && !rig.tools.isPreparing());
        QVERIFY(!rig.tools.isPreviewing());

        // When decoded PCM exceeds a playing track's live duration (heardMs > durationMs),
        // prepareTiming caps effectiveDuration to the live duration so it rejects once
        // instead of caching an un-hittable entry and looping every 400 ms.
        {
            Rig live;
            live.core.sound = QByteArray(1950 * 32, '\1'); // 1950 ms PCM (> 1850 ms live stream)
            live.core.duration = 1850;
            auto clipped = live.song(u"Clipped"_s, "one\ntwo"); // helper ends at 1900 ms
            clipped.durationMs = 1850;
            live.play(clipped);
            QTRY_COMPARE(live.player.durationMs(), 1850);
            live.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
            QTRY_COMPARE(live.tools.preparationStatus().value(0).toMap().value(u"state"_s).toString(), u"unsafe"_s);
            QVERIFY(!live.tools.isPreviewing());
            QCOMPARE(live.core.heard.size(), 1);
            QTest::qWait(500);
            QCOMPARE(live.core.heard.size(), 1);
        }
        // On a lookahead track whose catalogue duration is rounded down (1850 ms vs 1950 ms PCM),
        // prepareTiming caches against heardMs so it becomes ready and previews once played at 1950 ms.
        {
            Rig ahead;
            ahead.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
            ahead.settings.setLyricsLookahead(1);
            ahead.core.sound = QByteArray(1950 * 32, '\1');
            ahead.core.duration = 8000;
            const auto first = ahead.song(u"Lead"_s, "first");
            auto next = ahead.song(u"Rounded"_s, "one\ntwo"); // helper ends at 1900 ms
            next.durationMs = 1850;
            ahead.player.play(first, {first, next});
            auto play = ahead.core.take(u"playFile"_s);
            QVERIFY(play);
            play->succeed();
            QTRY_COMPARE(ahead.tools.preparationStatus().value(1).toMap().value(u"state"_s).toString(), u"ready"_s);
            QCOMPARE(ahead.core.heard.count(next.localPath()), 1);
            ahead.core.duration = 1950;
            ahead.play(next);
            QTRY_VERIFY(ahead.tools.isPreviewing());
            QCOMPARE(ahead.core.heard.count(next.localPath()), 1);
        }
    }

    void automaticAbstentionSkipsOnlyTheUnsupportedSong()
    {
        Rig rig(false, true);
        rig.models.timing().first()->remove(); // only the temporary Japanese model remains
        rig.models.setAutomaticTimingModel(true);
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        const auto current = rig.song(u"English"_s, "English words");
        const auto next = rig.song(u"Japanese"_s, "きみのうた");
        rig.player.play(current, {current, next});
        const auto play = rig.core.take(u"playFile"_s);
        QVERIFY(play);
        play->succeed();
        QTRY_VERIFY(rig.tools.timingAbstained());
        QVERIFY(!rig.tools.canTime());
        QVERIFY(rig.tools.ear()); // non-null for QML, never a dispatch fallback
        rig.tools.timeLyrics();
        rig.tools.timeAnew();
        QTRY_VERIFY(!rig.core.heard.isEmpty() && !rig.tools.isPreparing());
        QCOMPARE(rig.core.heard, QStringList{next.localPath()});
        QCOMPARE(rig.timingTargets(), QStringList{u"hubert-ja cpu"_s});
        QCOMPARE(rig.tools.gpuChecks, QList<bool>{false});
        QVERIFY(!rig.tools.isPreviewing());
        rig.settings.setAutomaticLyricsTiming(Settings::NoTiming);
        rig.models.setAutomaticTimingModel(false);
        QVERIFY(!rig.tools.timingAbstained());
        QVERIFY(rig.tools.canTime());
    }

    void aYoutubeAccountChangeOnlyForgetsStreamingTimings()
    {
        Rig rig(true);
        rig.player.setLyricsDirectory(rig.directory.filePath(u"lyrics"_s));
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        const auto local = rig.song(u"Mine"_s, "my words");
        rig.play(local);
        QTRY_VERIFY(rig.tools.isPreviewing());
        Song stream;
        stream.uri = u"youtube:track:radio000081"_s;
        stream.name = u"Stream"_s;
        stream.durationMs = 8'000;
        for (int pass = 0; pass < 2; ++pass) {
            rig.player.play(stream, {stream});
            const auto play = rig.core.take(u"playTrack"_s);
            const auto lookup = rig.core.take(u"youtubeRequest"_s);
            QVERIFY(play && lookup);
            play->succeed();
            lookup->succeed(uR"({"lines":[{"text":"same words"}],"timed":false})"_s);
            QTRY_VERIFY(rig.tools.isPreviewing());
            QCOMPARE(rig.core.heard.size(), pass + 2);
            if (!pass) rig.player.youtubeSessionChanged(true);
        }
        rig.play(local);
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.core.heard.count(local.localPath()), 1);
        QCOMPARE(rig.core.heard.count(stream.uri), 2);
    }

    void remoteRequestsAreBoundedAndNeverNameAFileToRead()
    {
        const auto parse = [](QJsonObject request) { return RemoteAlignServer::parse(request); };
        const QJsonObject good{{u"lines"_s, QJsonArray{u"a"_s, u"b"_s}}, {u"samples"_s, 16'000},
                               {u"durationMs"_s, 8'000}, {u"title"_s, u"T"_s}, {u"uri"_s, u"file:///etc/passwd"_s}};
        auto parsed = parse(good);
        QVERIFY(parsed);
        QVERIFY(parsed->song.uri.startsWith(u"ipad:"_s));
        QVERIFY(!parsed->lyrics.synchronized);
        QCOMPARE(parsed->lyrics.lines.size(), 2);
        auto timed = good;
        timed.insert(u"known"_s, QJsonArray{500, 1500});
        parsed = parse(timed);
        QVERIFY(parsed && parsed->lyrics.synchronized);
        QCOMPARE(parsed->lyrics.lines.at(0).endTimeMs, 1500u);
        QCOMPARE(parsed->lyrics.lines.at(1).endTimeMs, 8000u);
        const auto refused = [&](const QString &key, const QJsonValue &value) {
            auto request = timed;
            request.insert(key, value);
            return !parse(request);
        };
        QVERIFY(refused(u"lines"_s, QJsonArray{}));
        QVERIFY(refused(u"lines"_s, QJsonArray{u"x"_s.repeated(1025), u"b"_s}));
        QVERIFY(refused(u"known"_s, QJsonArray{500}));
        QVERIFY(refused(u"known"_s, QJsonArray{1500, 500}));
        QVERIFY(refused(u"known"_s, QJsonArray{500, 8000}));
        QVERIFY(refused(u"durationMs"_s, 900'001));
        QVERIFY(refused(u"samples"_s, -1));
        QVERIFY(refused(u"samples"_s, 901 * 16'000));
        // without audio, only a YouTube Music song can be read here
        QVERIFY(refused(u"samples"_s, 0));
        auto stream = good;
        stream.insert(u"samples"_s, 0);
        stream.insert(u"uri"_s, u"youtube:track:abc"_s);
        parsed = parse(stream);
        QVERIFY(parsed);
        QCOMPARE(parsed->song.uri, u"youtube:track:abc"_s);
    }

    void remoteTimingPassesTheSameGatesAndKeepsNothingHere()
    {
        Rig rig;
        const auto request = [](const QString &first) {
            return *RemoteAlignServer::parse({{u"lines"_s, QJsonArray{first, u"b"_s}}, {u"samples"_s, 128'000},
                                              {u"durationMs"_s, 8'000}, {u"title"_s, first}});
        };
        const QByteArray sound(256'000, '\1');
        auto good = request(u"a"_s);
        double heardProgress = 0;
        const auto timing = QCoro::waitFor(rig.tools.alignRemote(good.song, good.lyrics, sound, {},
                                                                 [&](double value) { heardProgress = value; }));
        QCOMPARE(timing.failure, QString());
        QCOMPARE(heardProgress, 0.5);
        QCOMPARE(timing.model, u"w2v-bert-lyrics"_s);
        QVERIFY(rig.core.heard.isEmpty());
        const auto reply = RemoteAlignServer::answer(timing);
        QCOMPARE(reply.value(u"type"_s).toString(), u"result"_s);
        const auto lines = reply.value(u"lines"_s).toArray();
        QVERIFY(lines.size() >= 2);
        QVERIFY(!rig.tools.isPreviewing());

        auto weak = request(u"weak"_s);
        const auto rejected = QCoro::waitFor(rig.tools.alignRemote(weak.song, weak.lyrics, sound, {}));
        QCOMPARE(rejected.failure, u"weak"_s);
        QCOMPARE(RemoteAlignServer::answer(rejected).value(u"reason"_s).toString(), u"weak"_s);
        QVERIFY(rejected.lyrics.lines.isEmpty());

        rig.tools.ready = false;
        QCOMPARE(QCoro::waitFor(rig.tools.alignRemote(good.song, good.lyrics, sound, {})).failure, u"busy"_s);
        rig.tools.ready = true;
        // word timings someone already has are never replaced
        good.lyrics.lines[0].timings = {{0, 100, 0, 1}, {100, 200, 0, 1}};
        QCOMPARE(QCoro::waitFor(rig.tools.alignRemote(good.song, good.lyrics, sound, {})).failure, u"unsupported"_s);
    }

    void iPadGetsTheSignInOnlyWhenAllowedEveryTime()
    {
        RemoteApproval approval(RemoteApproval::Waits {}, nullptr);
        int read = 0;
        QByteArray stored = R"({"cookies":{"SAPISID":"x"},"userAgent":"Test"})";
        RemoteDesk desk(nullptr, &approval, [&]() -> QCoro::Task<QByteArray> {
            ++read;
            // a copy: GCC would move out of what is captured
            co_return QByteArray(stored);
        });
        // allowing lyric timing for good says nothing about the sign-in
        approval.setTimingAllowed(true);
        const QJsonObject request {{u"type"_s, u"session"_s}, {u"approval"_s, true}};
        for (quint64 id : {1, 2}) {
            desk.sent.clear();
            desk.handle(id, request);
            QCOMPARE(approval.pending(), RemoteApproval::SignIn);
            QCOMPARE(desk.sent, (QList<QJsonObject> {{{u"type"_s, u"approval"_s}}}));
            QCOMPARE(read, int(id) - 1);
            approval.decide(true);
            QTRY_COMPARE(desk.sent.size(), 2);
            QCOMPARE(desk.sent.last().value(u"type"_s).toString(), u"result"_s);
            QCOMPARE(desk.sent.last().value(u"session"_s).toObject().value(u"userAgent"_s).toString(), u"Test"_s);
            QCOMPARE(read, int(id));
        }
        // an older receiver is not sent a message it does not know
        desk.sent.clear();
        desk.handle(3, {{u"type"_s, u"session"_s}});
        QCOMPARE(approval.pending(), RemoteApproval::SignIn);
        QVERIFY(desk.sent.isEmpty());
        stored.clear();
        approval.decide(true);
        QTRY_COMPARE(desk.sent.size(), 1);
        QCOMPARE(desk.sent.last().value(u"reason"_s).toString(), u"noSignIn"_s);

        // refused, and then not asked about again for a while
        read = 0;
        desk.sent.clear();
        desk.handle(4, request);
        approval.decide(false);
        QCOMPARE(desk.sent.last().value(u"reason"_s).toString(), u"denied"_s);
        desk.sent.clear();
        desk.handle(5, request);
        QCOMPARE(approval.pending(), RemoteApproval::None);
        QCOMPARE(desk.sent, (QList<QJsonObject> {{{u"type"_s, u"error"_s}, {u"reason"_s, u"denied"_s}}}));

        // taken back while the question is up: a late yes gives nothing
        approval.reset();
        desk.sent.clear();
        desk.handle(6, request);
        desk.cancel(6);
        QCOMPARE(approval.pending(), RemoteApproval::None);
        approval.decide(true);
        QTest::qWait(20);
        QCOMPARE(desk.sent.size(), 1);
        QCOMPARE(read, 0);

        // and so does one that stops while the sign-in is being read
        QByteArray wiped = "{}";
        QCOMPARE(RemoteAlignServer::signInAnswer(wiped).value(u"reason"_s).toString(), u"noSignIn"_s);
        QVERIFY(wiped.isEmpty());
        desk.handle(7, request);
        desk.stop();
        QCOMPARE(approval.pending(), RemoteApproval::None);
    }

    void aRemoteTimingRequestWaitsForItsAnswerToo()
    {
        Rig rig;
        rig.tools.ready = true;
        RemoteApproval approval(RemoteApproval::Waits {}, nullptr);
        RemoteDesk desk(&rig.tools, &approval, {});
        const QJsonObject good {{u"type"_s, u"align"_s}, {u"uri"_s, u"youtube:track:abcdefghijk"_s},
                                {u"lines"_s, QJsonArray {u"hello"_s}}, {u"samples"_s, 0}, {u"durationMs"_s, 8'000}};
        // what is no request at all is not asked about
        desk.handle(1, {{u"type"_s, u"align"_s}});
        QCOMPARE(approval.pending(), RemoteApproval::None);
        QCOMPARE(desk.sent.last().value(u"reason"_s).toString(), u"unsupported"_s);
        desk.handle(2, good);
        QCOMPARE(approval.pending(), RemoteApproval::LyricTiming);
        QVERIFY(!desk.isWorking());
        QVERIFY(rig.core.heard.isEmpty());
        // a second one meanwhile is refused, and the first still waits
        desk.handle(3, good);
        QCOMPARE(desk.sent.last().value(u"reason"_s).toString(), u"denied"_s);
        QCOMPARE(approval.pending(), RemoteApproval::LyricTiming);
        approval.decide(true);
        QTRY_VERIFY(!desk.isWorking());
        QTRY_VERIFY(desk.sent.last().value(u"reason"_s).toString() != u"denied"_s);
        QCOMPARE(approval.pending(), RemoteApproval::None);
        // once was once
        desk.handle(4, good);
        QCOMPARE(approval.pending(), RemoteApproval::LyricTiming);
        desk.cancel(4);
        approval.setTimingAllowed(true);
        const auto before = desk.sent.size();
        desk.handle(5, good);
        QCOMPARE(approval.pending(), RemoteApproval::None);
        QTRY_VERIFY(desk.sent.size() > before);
        QVERIFY(desk.sent.last().value(u"reason"_s).toString() != u"denied"_s);
    }

    void nobodyIsAskedOverAndOver()
    {
        RemoteApproval approval({.answerMs = 30, .signInMs = 60, .timingMs = 5000, .withdrawnMs = 5000}, nullptr);
        QSignalSpy changed(&approval, &RemoteApproval::changed);
        int told = -1;
        const auto decided = [&](bool allowed) { told = allowed; };
        using Answer = RemoteApproval::Answer;
        // no answer is a no, which lasts a while
        QCOMPARE(approval.ask(RemoteApproval::SignIn, decided), Answer::Waiting);
        QTRY_COMPARE(told, 0);
        QCOMPARE(changed.size(), 2);
        QCOMPARE(approval.ask(RemoteApproval::SignIn, decided), Answer::Refused);
        // one kind's refusal is not the other's
        QCOMPARE(approval.ask(RemoteApproval::LyricTiming, decided), Answer::Waiting);
        approval.decide(true);
        QCOMPARE(told, 1);
        QTest::qWait(80);
        QCOMPARE(approval.ask(RemoteApproval::SignIn, decided), Answer::Waiting);
        told = -1;
        approval.withdraw();
        QCOMPARE(told, -1);
        // asking and taking it back again and again counts as a refusal
        for (int i = 1; i < RemoteApproval::kMostWithdrawn; ++i) {
            QCOMPARE(approval.ask(RemoteApproval::SignIn, decided), Answer::Waiting);
            approval.withdraw();
        }
        QCOMPARE(approval.ask(RemoteApproval::SignIn, decided), Answer::Refused);
        QCOMPARE(told, -1);
        approval.reset();
        QCOMPARE(approval.ask(RemoteApproval::SignIn, decided), Answer::Waiting);
    }

    void aNewPairingListensOnTheSamePortAtOnce()
    {
        QString address;
        for (const auto &ip : QNetworkInterface::allAddresses()) {
            if (ip.protocol() == QAbstractSocket::IPv4Protocol && ip.isPrivateUse()) address = ip.toString();
        }
        if (address.isEmpty()) QSKIP("no private IPv4 address to listen on");
        const auto invitation = [&](char digit) {
            return (address + u":38471/"_s).toLatin1() + QByteArray(32, digit);
        };
        RemoteApproval approval;
        RemoteAlignServer server(nullptr, &approval, {});
        bool busy = false;
        if (!server.start(invitation('1'), busy)) QSKIP("the test's port is taken");
        QTcpSocket ipad;
        for (char digit : {'2', '3', '4'}) {
            // someone is connected with the old code
            ipad.connectToHost(address, 38472);
            QVERIFY(ipad.waitForReadyRead(3000));
            QVERIFY(server.start(invitation(digit), busy));
            QVERIFY(!busy);
            QVERIFY(ipad.state() == QAbstractSocket::UnconnectedState || ipad.waitForDisconnected(3000));
            ipad.abort();
        }
        RemoteAlignServer other(nullptr, &approval, {});
        QVERIFY(!other.start(invitation('5'), busy));
        QVERIFY(busy);
        QVERIFY(!other.isListening());
        QVERIFY(server.isListening());
    }

    void aWithdrawnRemoteRequestStopsAndAnotherIsRefusedMeanwhile()
    {
        Rig rig;
        const auto request = *RemoteAlignServer::parse(
            {{u"lines"_s, QJsonArray{u"hold-queue"_s}}, {u"samples"_s, 128'000}, {u"durationMs"_s, 8'000}});
        const QByteArray sound(256'000, '\1');
        const auto token = std::make_shared<Cancellation>();
        auto first = rig.tools.alignRemote(request.song, request.lyrics, sound, token);
        QCOMPARE(QCoro::waitFor(rig.tools.alignRemote(request.song, request.lyrics, sound, {})).failure, u"busy"_s);
        QTRY_VERIFY(!rig.timingTargets().isEmpty());
        token->cancel();
        QCOMPARE(QCoro::waitFor(first).failure, u"cancelled"_s);
    }

    void preparationDefersUnderLoadAndRejectsWeakTiming()
    {
        Rig rig;
        rig.tools.ready = false;
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        rig.play(rig.song(u"Under load"_s, "wait"));
        QTRY_VERIFY(rig.tools.checks > 0 && !rig.tools.isPreparing());
        QVERIFY(rig.core.heard.isEmpty());
        const auto checks = rig.tools.checks;
        rig.player.durationChanged();
        rig.player.preparedLyricsChanged();
        QTest::qWait(700);
        QCOMPARE(rig.tools.checks, checks); // notifications do not shorten the 15 s backoff
        rig.tools.ready = true;
        rig.play(rig.song(u"Uncertain"_s, "weak"));
        QTRY_COMPARE(rig.core.heard.size(), 1);
        QTRY_VERIFY(!rig.tools.isPreparing());
        rig.settings.setLyricsLookahead(2);
        QTest::qWait(600);
        QVERIFY(!rig.tools.isPreviewing());
        QCOMPARE(rig.core.heard.size(), 1);
    }

    void automaticBackendDiagnosticsUseActualJobsNotCacheHits()
    {
        Rig rig(false, true);
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        const auto current = rig.song(u"Current"_s, "low");
        const auto next = rig.song(u"Next"_s, "new");
        rig.player.play(current, {current, next});
        const auto play = rig.core.take(u"playFile"_s);
        QVERIFY(play);
        play->succeed();
        const auto info = [&] (QString key) { return rig.tools.timingBackend().value(key).toString(); };
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(info(u"mode"_s), u"current"_s);
        QCOMPARE(info(u"backend"_s), u"ggml-cpu"_s);
        QCOMPARE(info(u"fallback"_s), u"low-vram"_s);
        QTRY_COMPARE(info(u"mode"_s), u"ahead"_s);
        QCOMPARE(info(u"fallback"_s), u"no-gpu"_s);
        rig.play(next);
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(info(u"mode"_s), u"ahead"_s);
        QCOMPARE(rig.timingTargets().size(), 2);
        rig.settings.setLyricsTimingMode(Settings::TimingOff);
        rig.models.setDevice(u"gpu"_s);
        rig.tools.timeLyrics();
        QTRY_VERIFY(rig.tools.isManualPreview());
        QCOMPARE(info(u"mode"_s), u"manual"_s);
        QCOMPARE(info(u"backend"_s), u"ggml-vulkan"_s);
        QVERIFY(!rig.tools.timingBackend().contains(u"fallback"_s));
    }

    void gpuSelectionRejectsImplicitCpuAndUnverifiedHelpers()
    {
        Rig rig(false, true);
        rig.models.setDevice(u"gpu"_s);
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        const auto stage = [&] { return rig.tools.preparationStatus().value(0).toMap().value(u"state"_s).toString(); };
        for (const QByteArray &text : {QByteArray("old-helper"), QByteArray("wrong-device"), QByteArray("allocation")}) {
            rig.play(rig.song(QString::fromUtf8(text), text));
            QTRY_COMPARE(stage(), text == "allocation" ? u"gpuLoad"_s : u"gpu"_s);
            QVERIFY(!rig.tools.isPreviewing());
            QVERIFY(rig.tools.error().isEmpty());
            QVERIFY(rig.tools.timingBackend().isEmpty());
        }
        QCOMPARE(rig.timingTargets().size(), 3);
        rig.models.timing().first()->remove();
        QTRY_COMPARE(stage(), u"model"_s);
        QCOMPARE(rig.models.ear(), rig.models.timing().first());
        rig.models.setDevice(u"auto"_s);
        QCOMPARE(rig.models.ear()->modelId(), u"hubert-ja"_s);
        rig.models.chooseEar(rig.models.ear());
        rig.models.setDevice(u"gpu"_s); // explicit CPU-only selection is not fallback
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.tools.timingBackend().value(u"backend"_s).toString(), u"rten-cpu"_s);
        QVERIFY(!rig.tools.timingBackend().contains(u"fallback"_s));
    }

    void changingTheDeviceRetriesAFailedPreparation()
    {
        Rig rig;
        rig.models.setDevice(u"gpu"_s);
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        rig.play(rig.song(u"Device"_s, "device"));
        QTRY_VERIFY(rig.core.heard.size() == 1 && !rig.tools.isPreparing());
        QVERIFY(!rig.tools.isPreviewing());
        rig.models.setDevice(u"cpu"_s);
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.core.heard.size(), 2);
    }

    void automaticCorrectionProtectsWordTimesAndEdits_data()
    {
        QTest::addColumn<bool>("singing");
        QTest::newRow("music") << false;
        QTest::newRow("Japanese singing") << true;
    }

    void automaticCorrectionProtectsWordTimesAndEdits()
    {
        QFETCH(bool, singing);
        Rig rig(false, false, singing);
        if (singing) rig.models.chooseEar(rig.models.timing().last());
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        const auto worded = rig.song(u"Word timed"_s, "[00:01]<00:01>きみ <00:01.50>うた<00:02>");
        rig.play(worded);
        QVERIFY(!rig.player.shownLyrics()->lines.first().timings.isEmpty());
        QTest::qWait(600);
        QVERIFY(rig.core.heard.isEmpty());

        const auto edited = rig.song(u"Edited"_s, "[00:01]うた");
        rig.play(edited);
        QVERIFY(rig.tools.keepEdited(edited, *rig.player.shownLyrics()));
        const auto saved = rig.player.keptLyrics(edited);
        QVERIFY(saved);
        QTest::qWait(600);
        QVERIFY(rig.core.heard.isEmpty());
        QVERIFY(rig.player.keptLyrics(edited) == saved);

        const auto plain = rig.song(u"Line timed"_s, "[00:01]うた\n[00:02]そら");
        rig.play(plain);
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.core.heard, QStringList{plain.localPath()});
        rig.settings.setLyricsLookahead(2);
        QVERIFY(rig.tools.isPreviewing());
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        QVERIFY(!rig.tools.isPreviewing());
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 1000u);
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.core.heard.size(), 1);
        rig.tools.discard();
        QTest::qWait(600);
        QVERIFY(!rig.tools.isPreviewing());
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 1000u);
    }

    void automaticTimingNeverStartsAnInteractiveFlow_data()
    {
        QTest::addColumn<QString>("modelId");
        for (const auto &id : {"w2v-bert-lyrics", "hubert-ja", "mms-300m", "tifa-ja-st"})
            QTest::newRow(id) << QString::fromLatin1(id);
    }

    void automaticTimingNeverStartsAnInteractiveFlow()
    {
        QFETCH(QString, modelId);
        Rig rig(false, true, true);
        rig.models.setDevice(u"cpu"_s);
        rig.models.setAutomaticTimingModel(false);
        for (auto *model : rig.models.timing())
            if (model->modelId() == modelId) rig.models.chooseEar(model);
        QCOMPARE(rig.models.ear()->modelId(), modelId);
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        const auto state = [&] { return rig.tools.preparationStatus().value(0).toMap().value(u"state"_s).toString(); };
        bool interactive = false;
        QObject observer;
        const auto examine = [&] {
            interactive |= rig.tools.job() != LyricsTools::None || rig.tools.property("manualPreview").toBool()
                           || !rig.tools.error().isEmpty() || !rig.tools.outcome().isEmpty();
        };
        connect(&rig.tools, &LyricsTools::jobChanged, &observer, examine);
        connect(&rig.tools, &LyricsTools::lyricsChanged, &observer, examine);
        const auto source = rig.song(u"Background timing"_s, "[00:01]きみのうた\n[00:02]hold-queue");
        rig.play(source);
        QTRY_COMPARE(state(), u"inference"_s);
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 1000u);
        QVERIFY(!rig.tools.isPreviewing());
        QFile release(rig.directory.filePath(u"helper.release"_s));
        QVERIFY(release.open(QIODevice::WriteOnly));
        release.close();
        QTRY_COMPARE(state(), u"applied"_s);
        QVERIFY(rig.tools.isPreviewing());
        QVERIFY(rig.tools.property("manualPreview").isValid());
        QVERIFY(!rig.tools.property("manualPreview").toBool());
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 500u);
        QCOMPARE(rig.player.sourceLyrics()->lines.first().startTimeMs, 1000u);
        QVERIFY(!rig.player.keptLyrics(source));
        QCOMPARE(rig.timingTargets().size(), 2);
        QCOMPARE(rig.timingTargets().first(), modelId + u" cpu"_s);
        const auto report = rig.tools.timingBackend();
        QCOMPARE(report.value(u"model"_s).toString(), modelId);
        QCOMPARE(report.value(u"refined"_s).toBool(), modelId == "tifa-ja-st"_L1 || modelId == "hubert-ja"_L1);
        const bool speech = modelId == "hubert-ja"_L1 || modelId == "mms-300m"_L1;
        QCOMPARE(report.value(u"backend"_s).toString(), speech ? u"rten-cpu"_s : u"ggml-cpu"_s);
        QVERIFY(!report.contains(u"fallback"_s));
        rig.tools.keep();
        QVERIFY(!rig.player.keptLyrics(source));
        QVERIFY(rig.tools.isPreviewing());
        // Force a reload of the provider/source on the same occurrence.
        QVERIFY(rig.player.keepLyrics(source, std::nullopt));
        QTRY_COMPARE(state(), u"applied"_s);
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 500u);
        QCOMPARE(rig.timingTargets().size(), 2);

        // Pressing the ordinary offset control must not silently lose a manual
        // adjustment just because an automatic overlay happens to be visible.
        rig.player.setLyricsDelayMs(100);
        QCOMPARE(rig.player.lyricsDelayMs(), 100);
        QCOMPARE(rig.player.savedLyricsDelay(source), 100);
        QVERIFY(!rig.tools.isPreviewing());
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 1000u);

        const auto weak = rig.song(u"Low confidence"_s, "[00:01]よわいうた\n[00:02]weak");
        rig.play(weak);
        QTRY_COMPARE(state(), u"weak"_s);
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 1000u);
        QVERIFY(!rig.tools.isPreviewing());
        // Japanese weak results on w2v-BERT/TIFA automatically retry CPU HuBERT once.
        const int expectedTargets = (modelId == "w2v-bert-lyrics"_L1 || modelId == "tifa-ja-st"_L1) ? 4 : 3;
        QCOMPARE(rig.timingTargets().size(), expectedTargets);
        rig.play(source);
        QTRY_COMPARE(state(), u"manual"_s);
        QCOMPARE(rig.player.lyricsDelayMs(), 100);
        QCOMPARE(rig.timingTargets().size(), expectedTargets);
        rig.player.setLyricsDelayMs(0);
        QTRY_COMPARE(state(), u"applied"_s);
        QCOMPARE(rig.timingTargets().size(), expectedTargets);
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 500u);
        QVERIFY(!interactive);

        // An explicit request still opens the reversible, interactive flow.
        rig.tools.timeAnew();
        QCOMPARE(rig.tools.job(), LyricsTools::Timing);
        QTRY_VERIFY(rig.tools.property("manualPreview").toBool() && rig.tools.job() == LyricsTools::None);
        QVERIFY(interactive);
        rig.tools.discard();
        QVERIFY(!rig.tools.property("manualPreview").toBool());
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 1000u);
    }

    void automaticLineTimingSurvivesLookaheadFailuresAndAdvancesTwice_data()
    {
        QTest::addColumn<bool>("manual");
        QTest::newRow("playlist") << false;
        QTest::newRow("priority request then playlist") << true;
    }

    void automaticLineTimingSurvivesLookaheadFailuresAndAdvancesTwice()
    {
        QFETCH(bool, manual);
        Rig rig(true);
        rig.player.setLyricsDirectory(rig.directory.filePath(u"lyrics"_s));
        rig.settings.setLyricsLookahead(2);
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        rig.models.setDevice(u"cpu"_s);
        rig.models.setAutomaticTimingModel(true);
        QList<Song> queue;
        for (int i = 1; i <= 3; ++i) {
            Song song;
            song.name = u"Recording %1"_s.arg(i);
            song.durationMs = 8000;
            song.uri = u"youtube:track:track00000%1"_s.arg(i);
            queue.append(song);
        }
        const auto stage = [&](int index) {
            return rig.tools.preparationStatus().value(index).toMap().value(u"state"_s).toString();
        };
        QSet<QString> seen;
        const QObject observer;
        connect(&rig.tools, &LyricsTools::preparationChanged, &observer, [&] {
            for (int i = 0; i < 3; ++i) seen.insert(stage(i));
        });
        // Fail the first audio read for the current song. A failure in the
        // first queued lyrics lookup must not block the second queued song.
        rig.core.unavailableOnce = queue.at(0).uri;
        if (manual) {
            // The user's request arrives while the first track is still
            // loading. The original playlist must resume immediately after it.
            rig.player.play(queue.first(), {queue.first(), queue.last()});
            rig.player.addToQueue(queue.at(1));
            QCOMPARE(rig.player.manualQueueCount(), 1);
        } else {
            rig.player.play(queue.first(), queue);
        }
        const auto play = rig.core.take(u"playTrack"_s);
        const auto active = rig.core.take(u"youtubeRequest"_s);
        QVERIFY(play && active);
        play->succeed();
        const auto lrc = uR"({"lines":[{"startMs":1000,"text":"きみのうた"},{"startMs":2000,"text":"again"}],"timed":true})"_s;
        active->succeed(lrc);
        std::shared_ptr<PendingCall> request;
        QVERIFY(QTest::qWaitFor([&] { return (request = rig.core.take(u"youtubeRequest"_s)) != nullptr; }));
        QVERIFY(request->argument.contains(queue.at(1).spotifyId()));
        request->fail(u"Could not communicate with YouTube Music."_s);
        QVERIFY(QTest::qWaitFor([&] { return (request = rig.core.take(u"youtubeRequest"_s)) != nullptr; }));
        QVERIFY(request->argument.contains(queue.at(2).spotifyId()));
        request->succeed(lrc);
        QVERIFY(QTest::qWaitFor([&] { return (request = rig.core.take(u"youtubeRequest"_s)) != nullptr; }, 5000));
        QVERIFY(request->argument.contains(queue.at(1).spotifyId()));
        request->succeed(lrc);
        QTRY_VERIFY_WITH_TIMEOUT(stage(0) == "applied"_L1 && stage(1) == "ready"_L1 && stage(2) == "ready"_L1, 8000);
        for (const auto &state : {"lyrics"_L1, "audio"_L1, "inference"_L1, "audioRetry"_L1, "lookupRetry"_L1})
            QVERIFY2(seen.contains(state.toString()), state.data());
        QCOMPARE(rig.core.heard.size(), 4);
        QCOMPARE(rig.core.heard.at(1), queue.at(2).uri);
        QCOMPARE(rig.timingTargets().size(), 6);
        for (int i = 1; i <= 2; ++i) {
            rig.core.endOfTrack = true;
            QVERIFY(QTest::qWaitFor([&] { return (request = rig.core.take(u"playTrack"_s)) != nullptr; }));
            QCOMPARE(rig.player.currentSong().uri, queue.at(i).uri);
            QCOMPARE(rig.player.isManuallyQueued(rig.player.currentSong()), manual && i == 1);
            QCOMPARE(rig.player.manualQueueCount(), 0);
            request->succeed();
            QTRY_VERIFY(rig.player.isPlaying());
            QCOMPARE(stage(0), u"applied"_s);
            QVERIFY(rig.tools.isPreviewing());
            QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 500u);
            QCOMPARE(rig.player.sourceLyrics()->lines.first().startTimeMs, 1000u);
            QVERIFY(!rig.player.keptLyrics(queue.at(i)));
        }
        QCOMPARE(rig.core.heard.size(), 4);
        QCOMPARE(rig.timingTargets().size(), 6);
        QVERIFY(!rig.core.take(u"youtubeRequest"_s));
        rig.tools.discard();
        QCOMPARE(stage(0), u"manual"_s);
        rig.settings.setAutomaticLyricsTiming(Settings::NoTiming);
        QVERIFY(rig.tools.preparationStatus().isEmpty());
    }

    void stalledCurrentLyricsDoNotBlockEitherQueuedSong()
    {
        Rig rig(true);
        rig.player.setLyricsDirectory(rig.directory.filePath(u"lyrics"_s));
        rig.settings.setLyricsLookahead(2);
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        QList<Song> songs;
        for (int i = 1; i <= 3; ++i) {
            Song song;
            song.uri = u"youtube:track:radio00000%1"_s.arg(i);
            song.durationMs = 60'000;
            songs.append(song);
        }
        rig.player.play(songs.first(), songs);
        const auto play = rig.core.take(u"playTrack"_s);
        const auto active = rig.core.take(u"youtubeRequest"_s);
        QVERIFY(play && active);
        play->succeed();
        QTRY_VERIFY(rig.player.isPlaying());
        QVERIFY(!rig.core.take(u"youtubeRequest"_s)); // foreground starts first
        const auto words = uR"({"lines":[{"startMs":1000,"text":"hold"}],"timed":true})"_s;
        for (int i = 1; i <= 2; ++i) {
            std::shared_ptr<PendingCall> request;
            QVERIFY(QTest::qWaitFor([&] { return (request = rig.core.take(u"youtubeRequest"_s)) != nullptr; }));
            QVERIFY(request->argument.contains(songs.at(i).spotifyId()));
            request->succeed(words);
        }
        const auto stage = [&](int index) {
            return rig.tools.preparationStatus().value(index).toMap().value(u"state"_s).toString();
        };
        QTRY_COMPARE(stage(2), u"ready"_s);
        QCOMPARE(stage(1), u"ready"_s);
        QCOMPARE(stage(0), u"lyrics"_s);
        QVERIFY(rig.player.lyricsPending());
        QVERIFY(!rig.tools.isPreviewing());
        QCOMPARE(rig.core.heard, (QStringList{songs.at(1).uri, songs.at(2).uri}));
        active->succeed(words);
        QTRY_COMPARE(stage(0), u"applied"_s);
        QCOMPARE(rig.core.heard.count(songs.first().uri), 1);
        QCOMPARE(rig.timingTargets().size(), 6);
    }

    void unfinishedInferenceCrossesOnlyCompatibleNaturalAdvances_data()
    {
        QTest::addColumn<QString>("change");
        QTest::newRow("same recording and model") << u"same"_s;
        QTest::newRow("different device") << u"device"_s;
        QTest::newRow("source replaced") << u"source"_s;
    }

    void unfinishedInferenceCrossesOnlyCompatibleNaturalAdvances()
    {
        QFETCH(QString, change);
        Rig rig;
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        rig.settings.setLyricsLookahead(2);
        rig.models.setDevice(u"cpu"_s);
        const auto a = rig.song(u"A"_s, "[00:01]first");
        const auto b = rig.song(u"B"_s, "[00:01]second");
        const auto c = rig.song(u"C"_s, "[00:01]hold-queue");
        const auto stage = [&](int index) {
            return rig.tools.preparationStatus().value(index).toMap().value(u"state"_s).toString();
        };
        rig.player.play(a, {a, b, c});
        const auto play = rig.core.take(u"playFile"_s);
        QVERIFY(play);
        play->succeed();
        QTRY_COMPARE(rig.timingTargets().size(), 5);
        QCOMPARE(stage(2), u"inference"_s);
        rig.core.endOfTrack = true;
        std::shared_ptr<PendingCall> call;
        QVERIFY(QTest::qWaitFor([&] { return (call = rig.core.take(u"playFile"_s)) != nullptr; }));
        QCOMPARE(rig.player.currentSong().uri, b.uri);
        QVERIFY(rig.tools.isPreparing()); // still working on C during the handoff
        if (change == "device"_L1) {
            rig.models.setDevice(u"gpu"_s);
            QVERIFY(!rig.tools.isPreparing());
        }
        if (change == "source"_L1) rig.song(u"C"_s, "[00:01]new recording");
        call->succeed();
        QTRY_VERIFY(rig.player.isPlaying());
        if (change == "same"_L1) {
            QTRY_COMPARE(stage(0), u"applied"_s);
            QTRY_COMPARE(stage(1), u"inference"_s);
        }
        QFile gate(rig.directory.filePath(u"helper.release"_s));
        QVERIFY(gate.open(QIODevice::WriteOnly));
        gate.close();
        QTRY_COMPARE(stage(1), u"ready"_s);
        const auto hits = change == "same"_L1 ? 1 : 2;
        QCOMPARE(rig.core.heard.count(c.localPath()), hits);
        const auto calls = rig.timingTargets();
        if (change == "same"_L1) QCOMPARE(calls.size(), 6);
        if (change == "device"_L1) QVERIFY(calls.last().endsWith(" gpu"_L1));
        rig.play(c);
        QTRY_COMPARE(stage(0), u"applied"_s);
        QCOMPARE(rig.timingTargets(), calls);
        QCOMPARE(rig.player.sourceLyrics()->lines.first().words,
                 change == "source"_L1 ? u"new recording"_s : u"hold-queue"_s);
    }

    void cancellingReadingsResumesTheEntirePreparedWindow()
    {
        Rig rig;
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        rig.settings.setLyricsLookahead(2);
        rig.tools.setReading(LyricsTools::Furigana);
        const auto a = rig.song(u"A"_s, "[00:01]よみまち");
        const auto b = rig.song(u"B"_s, "[00:01]second");
        const auto c = rig.song(u"C"_s, "[00:01]third");
        rig.player.play(a, {a, b, c});
        const auto play = rig.core.take(u"playFile"_s);
        QVERIFY(play);
        play->succeed();
        QTRY_VERIFY(rig.player.isPlaying() && rig.helper.isRunning() && rig.player.preparedLyrics().size() == 2);
        const auto stage = [&](int index) {
            return rig.tools.preparationStatus().value(index).toMap().value(u"state"_s).toString();
        };
        QCOMPARE(stage(1), u"foreground"_s);
        QVERIFY(rig.core.heard.isEmpty());
        rig.tools.setReading(LyricsTools::NoReading);
        QTRY_VERIFY(stage(0) == "applied"_L1 && stage(1) == "ready"_L1 && stage(2) == "ready"_L1);
        QCOMPARE(rig.timingTargets().size(), 6);
        rig.settings.setWordLyrics(!rig.settings.wordLyrics());
        QTRY_COMPARE(stage(2), u"ready"_s);
        QCOMPARE(rig.timingTargets().size(), 6);
    }

    void untimedOriginalVersionSingleSpanAndLegacyDelayAreAutoPrepared()
    {
        // A1: untimed originalVersion (e.g. VocaDB cover lyrics) can be auto-timed.
        {
            Rig rig(true);
            rig.player.setLyricsDirectory(rig.directory.filePath(u"lyrics"_s));
            rig.settings.setExternalLyricsEnabled(true);
            rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
            Song song;
            song.uri = u"youtube:track:vocadb00001"_s;
            song.name = u"Cover"_s;
            song.artists = u"Singer"_s;
            song.durationMs = 8'000;
            rig.player.play(song, {song});
            const auto play = rig.core.take(u"playTrack"_s);
            const auto primary = rig.core.take(u"youtubeRequest"_s);
            QVERIFY(play && primary);
            play->succeed();
            primary->succeed(u"{}"_s);
            std::shared_ptr<PendingCall> external;
            QVERIFY(QTest::qWaitFor([&] { return (external = rig.core.take(u"youtubeRequest"_s)) != nullptr; }));
            external->succeed(uR"({"plainLyrics":"きみのうた\nそらのうた","provider":"VocaDB","originalVersion":true})"_s);
            QTRY_VERIFY(rig.player.hasLyrics() && rig.player.lyricsOriginalVersion());
            QTRY_VERIFY(rig.tools.isPreviewing());
            QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 500u);
        }
        // A2 + A4 + B1: 1-span TTML, legacy global lyricsDelayMs fallback, and
        // last LRC line starting within 5 s of track end are not silently skipped.
        {
            Rig rig;
            rig.settings.setValue(u"lyricsDelayMs"_s, -125); // legacy global fallback only
            rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
            Song ttmlSong;
            ttmlSong.name = u"SingleSpan"_s;
            ttmlSong.artists = u"Artist"_s;
            ttmlSong.uri = QUrl::fromLocalFile(rig.directory.filePath(u"SingleSpan.flac"_s)).toString();
            ttmlSong.durationMs = 8'000;
            QFile ttml(rig.directory.filePath(u"SingleSpan.ttml"_s));
            QVERIFY(ttml.open(QIODevice::WriteOnly));
            ttml.write("<tt><body><div>"
                       "<p begin=\"1000ms\" end=\"1800ms\"><span begin=\"1000ms\" end=\"1800ms\">きみのうた</span></p>"
                       "<p begin=\"2000ms\" end=\"2800ms\"><span begin=\"2000ms\" end=\"2800ms\">そらのうた</span></p>"
                       "</div></body></tt>");
            ttml.close();
            rig.play(ttmlSong);
            QTRY_VERIFY(rig.tools.isPreviewing());
            QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 500u);
            // Explicit per-track offset still overrides automatic preview.
            rig.player.setLyricsDelayMs(150);
            QVERIFY(!rig.tools.isPreviewing());
            QCOMPARE(rig.tools.preparationStatus().value(0).toMap().value(u"state"_s).toString(), u"manual"_s);

            // B1: last line starts within 5 s of track end (synthetic +5000 ms end > durationMs).
            auto nearEnd = rig.song(u"NearEnd"_s,
                                    "[00:00.680]きみのうた\n[00:01.680]そらのうた\n[00:05.00]low-evidence");
            nearEnd.durationMs = 8'000;
            rig.core.duration = 8'000;
            rig.play(nearEnd);
            QTRY_VERIFY(rig.tools.isPreviewing());
            QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 500u);
            QCOMPARE(rig.player.shownLyrics()->lines.last().startTimeMs, 5000u);
            QVERIFY(rig.player.shownLyrics()->lines.last().endTimeMs <= 8'000u);
        }
    }

    void readingsQueueBehindInFlightInferenceWithoutKillingIt()
    {
        Rig rig;
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        rig.settings.setLyricsLookahead(1);
        const auto a = rig.song(u"First"_s, "[00:01]うた");
        const auto b = rig.song(u"Next"_s, "[00:01]hold-queue");
        rig.player.play(a, {a, b});
        const auto play = rig.core.take(u"playFile"_s);
        QVERIFY(play);
        play->succeed();
        QTRY_COMPARE(rig.timingTargets().size(), 3); // 2 passes for a + Pass 1 started for b
        QCOMPARE(rig.tools.preparationStatus().value(1).toMap().value(u"state"_s).toString(), u"inference"_s);
        // Enabling Furigana while b is mid-inference must NOT SIGKILL b's preparation.
        rig.tools.setReading(LyricsTools::Furigana);
        QVERIFY(rig.tools.isPreparing());
        QFile release(rig.directory.filePath(u"helper.release"_s));
        QVERIFY(release.open(QIODevice::WriteOnly));
        release.close();
        QTRY_COMPARE(rig.shown(0, LyricsModel::RomajiRole).toString(), u"r:うた"_s);
        QTRY_COMPARE(rig.tools.preparationStatus().value(1).toMap().value(u"state"_s).toString(), u"ready"_s);
        QCOMPARE(rig.timingTargets().size(), 4); // b Pass 1 was never restarted
    }

    void queuedManualOffsetIsSkippedBeforeReadingAudio()
    {
        Rig rig;
        const auto a = rig.song(u"A"_s, "[00:01]first");
        const auto b = rig.song(u"B"_s, "[00:01]second");
        const auto c = rig.song(u"C"_s, "[00:01]third");
        rig.play(b);
        rig.player.setLyricsDelayMs(300);
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        rig.settings.setLyricsLookahead(2);
        rig.player.play(a, {a, b, c});
        const auto play = rig.core.take(u"playFile"_s);
        QVERIFY(play);
        play->succeed();
        const auto stage = [&](int index) {
            return rig.tools.preparationStatus().value(index).toMap().value(u"state"_s).toString();
        };
        QTRY_COMPARE(stage(2), u"ready"_s);
        QCOMPARE(stage(1), u"manual"_s);
        QCOMPARE(rig.core.heard, (QStringList{a.localPath(), c.localPath()}));
        rig.play(b);
        QTRY_COMPARE(stage(0), u"manual"_s);
        QCOMPARE(rig.player.lyricsDelayMs(), 300);
        QVERIFY(!rig.tools.isPreviewing());
    }

    void currentLyricsRetryOnlyOnceWhileStillPlaying()
    {
        Rig rig(true);
        rig.player.setLyricsDirectory(rig.directory.filePath(u"lyrics"_s));
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        Song song;
        song.uri = u"youtube:track:retry000001"_s;
        song.durationMs = 60'000;
        rig.player.play(song, {song});
        const auto play = rig.core.take(u"playTrack"_s);
        const auto active = rig.core.take(u"youtubeRequest"_s);
        QVERIFY(play && active);
        play->succeed();
        active->fail(u"YouTube Music returned HTTP 503."_s);
        QTRY_VERIFY(rig.player.lyricsRetrying());
        std::shared_ptr<PendingCall> request;
        QVERIFY(QTest::qWaitFor([&] { return (request = rig.core.take(u"youtubeRequest"_s)) != nullptr; }));
        request->fail(u"YouTube Music returned HTTP 503."_s);
        QTRY_VERIFY(rig.player.lyricsRequestFailed());
        QTest::qWait(2300);
        QVERIFY(!rig.core.take(u"youtubeRequest"_s));
        QVERIFY(rig.core.heard.isEmpty());
    }

    void switchingMidBatchKeepsSuccessfulPreviewsAndCancelsStaleWork()
    {
        Rig rig;
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        rig.settings.setLyricsLookahead(2);
        rig.player.setLyricsDirectory(rig.directory.filePath(u"lyrics"_s));
        const auto a = rig.song(u"A"_s, "[00:01]first");
        const auto b = rig.song(u"B"_s, "[00:01]second");
        const auto c = rig.song(u"C"_s, "[00:01]third");
        const auto stage = [&](int index) {
            return rig.tools.preparationStatus().value(index).toMap().value(u"state"_s).toString();
        };
        bool wasReady = false;
        rig.core.onHear = [&] {
            if (rig.core.heard.size() == 3) {
                // C is being read when B becomes current. The old token must
                // not publish on B, and B must use its already prepared result.
                wasReady = stage(1) == "ready"_L1 && stage(2) == "audio"_L1;
                rig.player.skipForward();
                return;
            }
            if (rig.core.heard.size() == 4) rig.core.unavailableOnce = c.localPath();
        };
        rig.player.play(a, {a, b, c});
        const auto first = rig.core.take(u"playFile"_s);
        QVERIFY(first);
        first->succeed();
        std::shared_ptr<PendingCall> call;
        QVERIFY(QTest::qWaitFor([&] { return (call = rig.core.take(u"playFile"_s)) != nullptr; }));
        QVERIFY(wasReady);
        call->succeed();
        QTRY_COMPARE(stage(1), u"audioRetry"_s);
        QCOMPARE(rig.player.currentSong().uri, b.uri);
        QCOMPARE(stage(0), u"applied"_s);
        QCOMPARE(rig.timingTargets().size(), 4);
        QCOMPARE(rig.player.sourceLyrics()->lines.first().startTimeMs, 1000u);
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 500u);
        QTRY_COMPARE(stage(1), u"ready"_s);
        QCOMPARE(rig.timingTargets().size(), 6);
        rig.play(c);
        QTRY_COMPARE(stage(0), u"applied"_s);
        rig.play(b);
        QTRY_COMPARE(stage(0), u"applied"_s);
        QCOMPARE(rig.timingTargets().size(), 6);
        QCOMPARE(rig.core.heard.count(b.localPath()), 1);
        QCOMPARE(rig.core.heard.count(c.localPath()), 3); // cancelled, transient, completed
        QVERIFY(!rig.player.keptLyrics(b));
        QVERIFY(!rig.player.keptLyrics(c));
    }

    void skippedAndRefusedPreparationsExplainWhyAndNeverRetry()
    {
        Rig rig(true);
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        rig.player.setLyricsDirectory(rig.directory.filePath(u"lyrics"_s));
        Song next;
        next.uri = u"youtube:track:track001234"_s;
        next.name = u"Denied"_s;
        next.durationMs = 8000;
        const auto current = rig.song(u"Word timed"_s, "[00:01]<00:01>one <00:01.50>two<00:02>");
        rig.player.play(current, {current, next});
        auto play = rig.core.take(u"playFile"_s);
        QVERIFY(play);
        play->succeed();
        std::shared_ptr<PendingCall> request;
        QVERIFY(QTest::qWaitFor([&] { return (request = rig.core.take(u"youtubeRequest"_s)) != nullptr; }));
        request->fail(u"YouTube Music refused this request."_s);
        const auto stage = [&](int index) {
            return rig.tools.preparationStatus().value(index).toMap().value(u"state"_s).toString();
        };
        QTRY_COMPARE(stage(1), u"lookupFailed"_s);
        QCOMPARE(stage(0), u"word"_s);
        QTest::qWait(2300);
        QVERIFY(!rig.core.take(u"youtubeRequest"_s));
        QVERIFY(rig.core.heard.isEmpty());
        QVERIFY(!rig.tools.isPreviewing());
    }

    void lyricsAreTranslatedOnceAndRemembered()
    {
        Rig rig;
        rig.tools.setTranslationLanguage(u"de"_s);
        rig.tools.setShowsTranslation(true);
        const Song song = rig.song(u"English"_s, "[00:01.00]You and I\n[00:02.00]the night is young\n");
        rig.play(song);
        QTRY_COMPARE(rig.translations(), (QStringList{u"de:You and I"_s, u"de:the night is young"_s}));
        QTRY_COMPARE(rig.tools.job(), LyricsTools::None);
        QCOMPARE(rig.tools.error(), QString());

        rig.tools.setShowsTranslation(false);
        QCOMPARE(rig.translations(), (QStringList{QString(), QString()}));
        // from what was kept, with no helper to ask
        rig.tools.setViewed(&rig.view, false);
        rig.tools.setShowsTranslation(true);
        QCOMPARE(rig.translations(), (QStringList{u"de:You and I"_s, u"de:the night is young"_s}));
        // into the language they are in, there is nothing to do
        rig.tools.setTranslationLanguage(u"en"_s);
        QVERIFY(rig.tools.isAlreadyTranslated());
        QCOMPARE(rig.translations(), (QStringList{QString(), QString()}));
    }

    void nothingIsDoneUnseen()
    {
        Rig rig;
        rig.tools.setViewed(&rig.view, false);
        rig.tools.setTranslationLanguage(u"de"_s);
        rig.tools.setShowsTranslation(true);
        rig.tools.setReading(LyricsTools::Furigana);
        rig.play(rig.song(u"Unseen"_s, "[00:01.00]静かな夜に\n"));
        QTest::qWait(50);
        QVERIFY(!rig.helper.isRunning());
        rig.tools.setViewed(&rig.view, true);
        QTRY_COMPARE(rig.translations(), QStringList{u"de:静かな夜に"_s});
        QTRY_COMPARE(rig.shown(0, LyricsModel::RomajiRole).toString(), u"r:静かな夜に"_s);
        QCOMPARE(rig.shown(0, LyricsModel::RubyRole).toList(), (QVariantList{0, 1, u"k"_s}));
    }

    void aModelThatFailsIsSaidSoOnce()
    {
        Rig rig;
        rig.tools.setTranslationLanguage(u"de"_s);
        rig.tools.setShowsTranslation(true);
        rig.play(rig.song(u"Bad"_s, "[00:01.00]bad\n"));
        QTRY_VERIFY(!rig.tools.error().isEmpty());
        rig.tools.dismiss();
        rig.tools.setViewed(&rig.view, false);
        rig.tools.setViewed(&rig.view, true);
        QTest::qWait(50);
        QCOMPARE(rig.tools.job(), LyricsTools::None);
        QCOMPARE(rig.tools.error(), QString());
    }

    void onlineTranslationFallbackCachesAndSkipsSameLanguage()
    {
        Rig rig;
        for (auto *model : rig.models.translation()) model->remove();
        QCOMPARE(rig.models.translator(), nullptr);
        QVERIFY(rig.tools.usesOnlineTranslation());

        rig.tools.setTranslationLanguage(u"ja"_s);
        rig.tools.setShowsTranslation(true);
        const Song song = rig.song(u"Online"_s, "[00:01.00]You and I\n[00:02.00]the night is young\n");
        rig.play(song);

        std::shared_ptr<PendingCall> request;
        QVERIFY(QTest::qWaitFor([&] { return (request = rig.core.take(u"youtubeRequest"_s)) != nullptr; }));
        const QJsonObject sent = QJsonDocument::fromJson(request->argument.toUtf8()).object();
        QCOMPARE(sent.value("operation"_L1).toString(), u"translate_lyrics"_s);
        QCOMPARE(sent.value("to"_L1).toString(), u"ja"_s);
        QCOMPARE(sent.value("from"_L1).toString(), u"en"_s);
        QCOMPARE(sent.value("lines"_L1).toArray(), (QJsonArray{u"You and I"_s, u"the night is young"_s}));
        request->succeed(uR"({"translations":["君と僕","夜はまだ若い"],"provider":"google"})"_s);

        QTRY_COMPARE(rig.translations(), (QStringList{u"君と僕"_s, u"夜はまだ若い"_s}));
        QTRY_COMPARE(rig.tools.job(), LyricsTools::None);
        QCOMPARE(rig.tools.error(), QString());

        // Cached on disk: toggling back on while unseen serves cached lines without another network call.
        rig.tools.setShowsTranslation(false);
        QCOMPARE(rig.translations(), (QStringList{QString(), QString()}));
        rig.tools.setViewed(&rig.view, false);
        rig.tools.setShowsTranslation(true);
        QCOMPARE(rig.translations(), (QStringList{u"君と僕"_s, u"夜はまだ若い"_s}));
        QVERIFY(!rig.core.take(u"youtubeRequest"_s));

        // Same language skips translation cleanly.
        rig.tools.setTranslationLanguage(u"en"_s);
        QVERIFY(rig.tools.isAlreadyTranslated());
        QCOMPARE(rig.translations(), (QStringList{QString(), QString()}));
        QVERIFY(!rig.core.take(u"youtubeRequest"_s));

        // Online failure reports once without retry loops.
        rig.tools.setViewed(&rig.view, true);
        rig.tools.setTranslationLanguage(u"de"_s);
        QVERIFY(QTest::qWaitFor([&] { return (request = rig.core.take(u"youtubeRequest"_s)) != nullptr; }));
        request->fail(u"network"_s);
        QTRY_VERIFY(!rig.tools.error().isEmpty());
        rig.tools.dismiss();
        rig.tools.setViewed(&rig.view, false);
        rig.tools.setViewed(&rig.view, true);
        QTest::qWait(50);
        QVERIFY(!rig.core.take(u"youtubeRequest"_s));
    }

    void aSameSongEditRevokesTimingDuringAudioRetrieval()
    {
        Rig rig;
        const auto song = rig.song(u"Edit"_s, "old source");
        rig.play(song);
        const auto edited = Lyrics::fromLrc(u"[00:02.00]new source"_s);
        QVERIFY(edited);
        bool saved = false;
        rig.core.onHear = [&] { saved = rig.tools.keepEdited(song, *edited); };
        rig.tools.timeLyrics();
        QTRY_VERIFY(saved && rig.player.hasLyrics());
        QTRY_COMPARE(rig.tools.job(), LyricsTools::None);
        QVERIFY(!rig.tools.isPreviewing());
        QVERIFY(rig.timingTargets().isEmpty());
        QCOMPARE(rig.player.shownLyrics()->lines.first().words, u"new source"_s);
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 2000u);
        QVERIFY(rig.tools.canUndo());
    }

    void betterSameSongTimingRevokesTheOldRequestEvenWithIdenticalText()
    {
        Rig rig(true);
        rig.player.setLyricsDirectory(rig.directory.filePath(u"lyrics"_s));
        rig.settings.setExternalLyricsEnabled(true);
        rig.settings.setWordLyrics(true);
        Song song;
        song.uri = u"youtube:track:radio000087"_s;
        song.name = u"Stream"_s;
        song.artists = u"Artist"_s;
        song.durationMs = 8'000;
        rig.player.play(song, {song});
        const auto play = rig.core.take(u"playTrack"_s);
        const auto primary = rig.core.take(u"youtubeRequest"_s);
        QVERIFY(play && primary);
        play->succeed();
        primary->succeed(uR"({"lines":[{"text":"same words","startMs":1000}],"timed":true})"_s);
        QTRY_VERIFY(rig.player.hasLyrics());
        const auto better = rig.core.take(u"youtubeRequest"_s);
        QVERIFY(better);
        rig.tools.timeLyrics();
        QCOMPARE(rig.tools.job(), LyricsTools::Timing);
        better->succeed(uR"({"syncedLyrics":"[00:02.00]<00:02.00>same <00:02.50>words","provider":"Kugou"})"_s);
        QTRY_COMPARE(rig.tools.job(), LyricsTools::None);
        QVERIFY(!rig.tools.isPreviewing());
        QCOMPARE(rig.player.shownLyrics()->provider, u"Kugou"_s);
        QCOMPARE(rig.player.shownLyrics()->lines.first().timings.size(), 2);
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 2000u);
        rig.tools.timeAnew();
        QTRY_VERIFY(rig.tools.isPreviewing());
        rig.tools.discard();
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 2000u);
    }

    void newTimingIsTriedOutKeptAndTakenBack()
    {
        Rig rig;
        const Song song = rig.song(u"Timed"_s, "[00:03.00]静かな夜に\n[00:06.00]星が降る\n");
        rig.play(song);
        rig.player.setLyricsDelayMs(300);
        QCOMPARE(rig.tools.ear(), rig.models.ear());
        const auto start = [&] { return rig.player.shownLyrics()->lines.first().startTimeMs; };

        rig.tools.timeLyrics();
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.core.heard, QStringList{song.localPath()});
        QCOMPARE(start(), 500u);
        QCOMPARE(rig.player.lyricsDelayMs(), 0);
        rig.tools.discard();
        QVERIFY(!rig.tools.isPreviewing());
        QCOMPARE(start(), 3000u);
        QCOMPARE(rig.player.lyricsDelayMs(), 300);

        rig.tools.timeLyrics();
        QTRY_VERIFY(rig.tools.isPreviewing());
        rig.tools.keep();
        QVERIFY(!rig.tools.isPreviewing());
        QCOMPARE(start(), 500u);
        QCOMPARE(rig.player.lyricsDelayMs(), 0);
        QVERIFY(rig.tools.canUndo());
        rig.tools.undo();
        QCOMPARE(start(), 3000u);
        QCOMPARE(rig.player.lyricsDelayMs(), 300);
        QVERIFY(!rig.tools.canUndo());
    }

    void lyricsAreEditedByHand()
    {
        Rig rig;
        LyricsEditor editor(&rig.player, &rig.tools);
        const Song song = rig.song(u"Edited"_s, "[00:03.00]静かな夜に\n[00:04.00]星が降る\n[00:06.00]<00:06.00>ひとつ<00:06.50> ふたつ<00:07.00>\n");
        rig.play(song);
        rig.player.setLyricsDelayMs(200);
        const auto shown = [&] {
            QStringList lines;
            for (const auto &line : rig.player.shownLyrics()->lines) {
                if (!line.rest) lines.append(u"%1 %2"_s.arg(line.startTimeMs).arg(line.words));
            }
            return lines.join(u" / ");
        };
        const auto time = [&](int row) { return editor.data(editor.index(row), LyricsEditor::TimeRole).toInt(); };
        const QString before = shown();

        QCOMPARE(editor.begin(int(rig.player.shownLyrics()->lines.size()) - 1), 2);
        QVERIFY(editor.isPlaying());
        QVERIFY(!editor.isChanged());
        QCOMPARE(editor.count(), 3);
        QCOMPARE(editor.untimed(), 0);
        QCOMPARE(editor.rowAt(5000), 1);
        QCOMPARE(editor.rowAt(1000), -1);

        // a line moves with the times of its words, and loses them with its words
        editor.nudge(2, 250);
        QCOMPARE(editor.result().lines.at(2).timings.at(1).startTimeMs, 6750u);
        editor.setWords(2, u"みっつ"_s);
        QVERIFY(editor.result().lines.at(2).timings.isEmpty());
        // one above another that is sung later is marked, and one with no time
        // of its own goes between its neighbours
        editor.setTime(0, 4500);
        QVERIFY(editor.data(editor.index(1), LyricsEditor::EarlyRole).toBool());
        editor.setTime(0, 2000);
        QVERIFY(!editor.data(editor.index(1), LyricsEditor::EarlyRole).toBool());
        editor.insertAfter(0);
        editor.setWords(1, u"空から"_s);
        QCOMPARE(editor.untimed(), 1);
        QCOMPARE(editor.result().lines.at(1).startTimeMs, 3000u);
        QVERIFY(editor.save());
        QCOMPARE(shown(), u"2000 静かな夜に / 3000 空から / 4000 星が降る / 6250 みっつ"_s);
        // the song keeps how late its lyrics are shown, and they can be taken back
        QCOMPARE(rig.player.lyricsDelayMs(), 200);
        QVERIFY(rig.tools.canUndo());
        rig.tools.undo();
        QCOMPARE(shown(), before);

        // as text, what stays as it was keeps its time
        editor.begin();
        editor.setText(u"はじめに\n静かな夜に\n\n  星の降る \nひとつ ふたつ\nおしまい"_s);
        QCOMPARE(editor.count(), 5);
        QCOMPARE(time(0), -1);
        QCOMPARE(time(1), 3000);
        QCOMPARE(time(2), 4000);
        QCOMPARE(time(3), 6000);
        QCOMPARE(time(4), -1);
        QCOMPARE(editor.result().lines.at(3).timings.size(), 2);
        QCOMPARE(editor.result().lines.at(0).startTimeMs, 1500u);
        QCOMPARE(editor.result().lines.at(4).startTimeMs, 9000u);
        // and an lrc's brings its own
        editor.setText(u"[00:01.50]いち\n[00:02.50]に"_s);
        QCOMPARE(time(1), 2500);
        // with no times at all, they are read as they are
        editor.clearTimes();
        QVERIFY(!editor.result().synchronized);
        QVERIFY(editor.save());
        QVERIFY(!rig.player.lyricsSynchronized());
        QCOMPARE(rig.player.shownLyrics()->lines.at(1).words, u"に"_s);

        // another song playing, the first one's are still saved
        const Song other = rig.song(u"Other"_s, "[00:01.00]ほかの歌\n");
        rig.play(other);
        QTRY_COMPARE(rig.player.shownLyrics()->lines.first().words, u"ほかの歌"_s);
        QVERIFY(!editor.isPlaying());
        editor.setTime(0, 1000);
        QVERIFY(editor.save());
        QCOMPARE(rig.player.shownLyrics()->lines.first().words, u"ほかの歌"_s);
        rig.play(song);
        QTRY_COMPARE(shown(), u"1000 いち / 4000 に"_s);
    }

    void anotherSongLeavesWhatWasTriedOut()
    {
        Rig rig;
        const Song first = rig.song(u"Left"_s, "[00:03.00]静かな夜に\n");
        const Song second = rig.song(u"Right"_s, "[00:04.00]星が降る\n");
        rig.play(first);
        rig.player.setLyricsDelayMs(300);
        rig.tools.timeLyrics();
        QTRY_VERIFY(rig.tools.isPreviewing());
        rig.play(second);
        QTRY_COMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 4000u);
        QVERIFY(!rig.tools.isPreviewing());
        QCOMPARE(rig.player.lyricsDelayMs(), 0);
        rig.play(first);
        QTRY_COMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 3000u);
        QCOMPARE(rig.player.lyricsDelayMs(), 300);
    }

    void lyricsThatAreRightAreLeftAlone()
    {
        Rig rig;
        rig.play(rig.song(u"Right"_s, "[00:03.00]right\n"));
        rig.tools.timeLyrics();
        QTRY_VERIFY(!rig.tools.outcome().isEmpty());
        QVERIFY(!rig.tools.isPreviewing());
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 3000u);
    }

    void timesOfAnotherSongAreNotCorrected()
    {
        Rig rig;
        rig.play(rig.song(u"Elsewhere"_s, "[00:03.00]elsewhere\n[00:06.00]two\n"));
        rig.tools.timeLyrics();
        QTRY_VERIFY(!rig.tools.error().isEmpty());
        QVERIFY(!rig.tools.isPreviewing());
        // but the lyrics can be timed without them
        rig.tools.timeAnew();
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 500u);
    }

    void aSongThatCannotBeHeardIsSaidSo()
    {
        Rig rig;
        rig.core.sound.clear();
        rig.play(rig.song(u"Silent"_s, "[00:03.00]静かな夜に\n"));
        rig.tools.timeLyrics();
        QTRY_VERIFY(!rig.tools.error().isEmpty());
        QCOMPARE(rig.tools.job(), LyricsTools::None);
        QVERIFY(!rig.tools.isPreviewing());
    }

    void spellingIsCorrectedAndTakenBack()
    {
        Rig rig;
        rig.play(rig.song(u"Spelled"_s, "[00:01.00]なに见てはねる\n[00:02.00]月\n[00:03.00]なに见てはねる\n"));
        rig.tools.checkSpelling();
        QTRY_COMPARE(rig.tools.correctionCount(), 2);
        // sung twice, shown once
        QCOMPARE(rig.tools.corrections().size(), 1);
        rig.tools.applyCorrections();
        QCOMPARE(rig.player.shownLyrics()->lines.first().words, u"なに見てはねる"_s);
        QCOMPARE(rig.player.shownLyrics()->lines.at(2).words, u"なに見てはねる"_s);
        QCOMPARE(rig.tools.correctionCount(), 0);
        rig.tools.undo();
        QCOMPARE(rig.player.shownLyrics()->lines.first().words, u"なに见てはねる"_s);
    }

    void helperQueuesWorkWhileAnIdleProcessReleasesItsModels()
    {
        QTemporaryDir directory;
        QFile script(directory.filePath(u"helper"_s));
        QVERIFY(script.open(QIODevice::WriteOnly));
        script.write(R"(#!/usr/bin/env python3
import json, sys, time
for line in sys.stdin:
    job = json.loads(line)
    print(json.dumps(dict(id=job["id"], result=dict(number=job["id"]))), flush=True)
# Simulate a model that hangs while unloading after stdin closes.
time.sleep(60)
)");
        script.close();
        QVERIFY(script.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
        AiHelper helper(script.fileName());
        auto first = helper.run({}, {}, {});
        QTRY_VERIFY(first.isReady());
        QCOMPARE(QCoro::waitFor(first).value(u"number"_s).toInt(), 1);

        // Exercise the same timeout slot without waiting for the 45 s idle period.
        QVERIFY(QMetaObject::invokeMethod(&helper, "retireIdle", Qt::DirectConnection));
        QVERIFY(helper.isRunning());
        auto second = helper.run({}, {}, {});
        QTRY_VERIFY_WITH_TIMEOUT(second.isReady(), 8'000);
        QCOMPARE(QCoro::waitFor(second).value(u"number"_s).toInt(), 2);
    }

    void helperGoingAwayLetsItsCallersFinish()
    {
        QTemporaryDir directory;
        QFile script(directory.filePath(u"helper"_s));
        QVERIFY(script.open(QIODevice::WriteOnly));
        // takes the work and never answers
        script.write(R"(#!/usr/bin/env python3
import sys
for line in sys.stdin:
    pass
)");
        script.close();
        QVERIFY(script.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
        auto helper = std::make_unique<AiHelper>(script.fileName());
        auto running = helper->run({}, {}, {});
        auto waiting = helper->run({}, {}, {});
        QTRY_VERIFY(helper->isRunning());
        QVERIFY(!running.isReady());
        QVERIFY(!waiting.isReady());

        helper.reset();
        // both are woken, as cancelled, rather than left waiting for ever;
        // a coroutine woken by a signal resumes from the event loop
        for (auto *task : {&running, &waiting}) {
            QTRY_VERIFY(task->isReady());
            bool cancelled = false;
            try {
                QCoro::waitFor(*task);
            } catch (const Cancelled &) {
                cancelled = true;
            }
            QVERIFY(cancelled);
        }
    }

    void hubertManifestUpgradeRequiresInt8Weights()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Settings settings(dir.filePath(u"upgrade.conf"_s));
        QString path;
        {
            AiModels models(&settings, dir.path());
            auto *hubert = models.timing().at(1);
            QCOMPARE(hubert->modelId(), u"hubert-ja"_s);
            QCOMPARE(hubert->license(), u"Apache-2.0"_s);
            QCOMPARE(qint64(hubert->size()), qint64(121'989'701));
            QCOMPARE(hubert->page(), u"https://huggingface.co/mikasa0231/japanese-hubert-base-phoneme-ctc-v4-onnx"_s);
            path = hubert->path();
            // Stale 63 MB Q4 weights from the old source must not count as ready.
            QFile oldFile(path);
            QVERIFY(oldFile.open(QIODevice::WriteOnly));
            QVERIFY(oldFile.resize(63'010'793));
        }
        {
            AiModels stale(&settings, dir.path());
            QCOMPARE(stale.timing().at(1)->state(), AiModel::Absent);
            QFile updated(path);
            QVERIFY(updated.open(QIODevice::WriteOnly));
            QVERIFY(updated.resize(121'989'701));
        }
        AiModels ready(&settings, dir.path());
        QCOMPARE(ready.timing().at(1)->state(), AiModel::Ready);
    }

    void tifaRunsWithHubertAloneWithoutW2vBert()
    {
        Rig rig(false, true, true);
        rig.models.timing().first()->remove(); // remove w2v-bert-lyrics; keep hubert-ja + tifa-ja-st
        auto *tifa = rig.models.timing().last();
        QCOMPARE(tifa->modelId(), u"tifa-ja-st"_s);
        rig.models.chooseEar(tifa);
        QCOMPARE(rig.models.ear(), tifa);
        QCOMPARE(rig.models.timingDevice(tifa), u"cpu"_s);

        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        rig.play(rig.song(u"ZeroVram"_s, "きみのうた"));
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.timingTargets(), QStringList{u"hubert-ja cpu"_s});
        const auto report = rig.tools.timingBackend();
        QCOMPARE(report.value(u"model"_s).toString(), u"hubert-ja"_s);
        QCOMPARE(report.value(u"backend"_s).toString(), u"rten-cpu"_s);
        QVERIFY(report.value(u"refined"_s).toBool());

        // Pinning GPU disallows the CPU-only HuBERT anchor for TIFA.
        rig.models.setDevice(u"gpu"_s);
        QVERIFY(rig.models.ear() != tifa);
        QVERIFY(!rig.tools.isPreviewing());
    }

    void hubertAttachesTifaOnlyOnJapaneseLyrics()
    {
        Rig rig(false, true, true);
        auto *hubert = rig.models.timing().at(1);
        QCOMPARE(hubert->modelId(), u"hubert-ja"_s);
        rig.models.chooseEar(hubert);
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);

        rig.play(rig.song(u"Japanese"_s, "きみのうた"));
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.tools.timingBackend().value(u"model"_s).toString(), u"hubert-ja"_s);
        QVERIFY(rig.tools.timingBackend().value(u"refined"_s).toBool());

        rig.play(rig.song(u"English"_s, "English words"));
        QTRY_VERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.tools.timingBackend().value(u"model"_s).toString(), u"hubert-ja"_s);
        QVERIFY(!rig.tools.timingBackend().value(u"refined"_s).toBool());
    }

    void japaneseWeakMusicTimingFallsBackToHubertWithTifa()
    {
        Rig rig(false, true, true);
        rig.models.chooseEar(rig.models.timing().last()); // tifa-ja-st (w2v-bert primary + TIFA)
        rig.models.setDevice(u"auto"_s);
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        const auto state = [&] { return rig.tools.preparationStatus().value(0).toMap().value(u"state"_s).toString(); };

        // Primary w2v-bert/TIFA returns weak; HuBERT + TIFA rescues on the same decoded PCM.
        const auto vocaloid = rig.song(u"Vocaloid"_s, "[00:01]きみのうた\n[00:02]w2v-weak");
        rig.play(vocaloid);
        QTRY_COMPARE(state(), u"applied"_s);
        QVERIFY(rig.tools.isPreviewing());
        QCOMPARE(rig.core.heard.size(), 1);
        QCOMPARE(rig.player.shownLyrics()->lines.first().startTimeMs, 500u);
        QCOMPARE(rig.timingTargets(), (QStringList{u"tifa-ja-st auto"_s, u"hubert-ja cpu"_s, u"hubert-ja cpu"_s}));
        const auto report = rig.tools.timingBackend();
        QCOMPARE(report.value(u"model"_s).toString(), u"hubert-ja"_s);
        QCOMPARE(report.value(u"backend"_s).toString(), u"rten-cpu"_s);
        QVERIFY(report.value(u"refined"_s).toBool());

        // Non-Japanese lyrics must never fall back to Japanese HuBERT.
        const auto english = rig.song(u"EnglishWeak"_s, "[00:01]hello\n[00:02]w2v-weak");
        rig.play(english);
        QTRY_COMPARE(state(), u"weak"_s);
        QVERIFY(!rig.tools.isPreviewing());
        QCOMPARE(rig.timingTargets().size(), 4);
        QCOMPARE(rig.timingTargets().last(), u"w2v-bert-lyrics auto"_s);

        // GPU-pinned mode must never fall back to CPU-only HuBERT.
        rig.models.setDevice(u"gpu"_s);
        const auto gpuSong = rig.song(u"GpuPinned"_s, "[00:01]そらのうた\n[00:02]w2v-weak");
        rig.play(gpuSong);
        QTRY_COMPARE(state(), u"weak"_s);
        QVERIFY(!rig.tools.isPreviewing());
        QCOMPARE(rig.timingTargets().size(), 5);
        QCOMPARE(rig.timingTargets().last(), u"tifa-ja-st gpu"_s);

        // Manual timing also rescues Japanese tracks via HuBERT when GPU is not pinned.
        rig.settings.setAutomaticLyricsTiming(Settings::NoTiming);
        rig.models.setDevice(u"auto"_s);
        rig.models.chooseEar(rig.models.timing().first()); // w2v-bert-lyrics
        const auto manual = rig.song(u"ManualVocaloid"_s, "[00:01]ほしのうた\n[00:02]w2v-weak");
        rig.play(manual);
        const int heardBefore = rig.core.heard.size();
        rig.tools.timeLyrics();
        QTRY_VERIFY(rig.tools.isManualPreview());
        QCOMPARE(rig.core.heard.size(), heardBefore + 1);
        QCOMPARE(rig.tools.timingBackend().value(u"model"_s).toString(), u"hubert-ja"_s);
        QVERIFY(rig.tools.timingBackend().value(u"refined"_s).toBool());
    }

private:
    QTemporaryDir m_data;
};

QTEST_GUILESS_MAIN(AiTest)
#include "tst_ai.moc"
