// SPDX-License-Identifier: GPL-3.0-or-later

#include "ai/AiModels.h"
#include "app/Settings.h"
#include "playback/Lyrics.h"

#include <QDir>
#include <QFile>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>

using namespace swiftify;
using namespace Qt::StringLiterals;

namespace {

Lyrics sung(const QString &text, const QString &lang = {})
{
    Lyrics lyrics;
    lyrics.language = lang;
    LyricLine line;
    line.words = text;
    lyrics.lines.append(line);
    return lyrics;
}

// Sparse placeholders for registry availability only. No weights or inference.
bool installFixtures(Settings *settings, const QString &dir)
{
    AiModels empty(settings, dir);
    for (auto *model : empty.timing()) {
        if (model->modelId() != "w2v-bert-lyrics"_L1 && model->modelId() != "hubert-ja"_L1
            && model->modelId() != "mms-300m"_L1) continue;
        QFile file(model->path());
        if (!file.open(QIODevice::WriteOnly) || !file.resize(qint64(model->size()))) return false;
    }
    return true;
}

} // namespace

class TimingPolicyTest : public QObject {
    Q_OBJECT

private slots:
    void initTestCase()
    {
        QVERIFY(m_data.isValid());
        Settings settings(m_data.filePath(u"setup.conf"_s));
        QVERIFY(installFixtures(&settings, m_data.path()));
    }

    void routesByScriptDurationAndDevice_data()
    {
        QTest::addColumn<QString>("text");
        QTest::addColumn<QString>("tag");
        QTest::addColumn<int>("duration");
        QTest::addColumn<QString>("device");
        QTest::addColumn<QString>("expected");
        const QString music = u"w2v-bert-lyrics"_s;
        const QString ja = u"hubert-ja"_s;
        const QString japanese = u"君のうた"_s;
        const QString none;
        QTest::newRow("missing duration") << japanese << none << 0 << u"cpu"_s << none;
        QTest::newRow("too short") << japanese << none << 999 << u"cpu"_s << none;
        QTest::newRow("speech minimum") << japanese << none << 1000 << u"cpu"_s << ja;
        QTest::newRow("below music minimum") << u"hello"_s << none << 1014 << u"auto"_s << none;
        QTest::newRow("music minimum") << u"hello"_s << none << 1015 << u"auto"_s << music;
        QTest::newRow("too long") << japanese << none << 900001 << u"cpu"_s << none;
        QTest::newRow("at limit") << japanese << u"ja"_s << 900000 << u"cpu"_s << ja;
        QTest::newRow("last music frame in budget") << japanese << none << 364320 << u"cpu"_s << music;
        QTest::newRow("next frame over budget") << japanese << u"ja_JP"_s << 364321 << u"cpu"_s << ja;
        QTest::newRow("automatic device") << japanese << none << 400000 << u"auto"_s << music;
        QTest::newRow("forced gpu") << japanese << none << 400000 << u"gpu"_s << music;
        QTest::newRow("mixed") << u"君のうた hello"_s << u"ja"_s << 400000 << u"cpu"_s << music;
        QTest::newRow("mixed Hangul") << u"君のうた 사랑"_s << none << 400000 << u"cpu"_s << music;
        QTest::newRow("han only") << u"春風"_s << u"ja"_s << 400000 << u"cpu"_s << music;
        QTest::newRow("contradictory tag") << japanese << u"zh-TW"_s << 400000 << u"cpu"_s << music;
        QTest::newRow("jpn tag") << japanese << u"jpn"_s << 400000 << u"cpu"_s << ja;
        QTest::newRow("script common marks") << u"君のうた〆ｰﾞﾟ〳〵ʼː"_s << none << 400000 << u"cpu"_s << ja;
        QTest::newRow("unsupported script") << u"गीत"_s << none << 400000 << u"cpu"_s << none;
        QTest::newRow("symbols only") << u"♪ ー"_s << u"ja"_s << 400000 << u"cpu"_s << none;
    }

    void routesByScriptDurationAndDevice()
    {
        QFETCH(QString, text);
        QFETCH(QString, tag);
        QFETCH(int, duration);
        QFETCH(QString, device);
        QFETCH(QString, expected);
        Settings settings(m_data.filePath(u"matrix.conf"_s));
        AiModels models(&settings, m_data.path());
        models.setAutomaticTimingModel(true);
        models.setDevice(device);
        auto lyrics = sung(text, tag);
        LyricLine rest;
        rest.words = u"instrumental"_s;
        rest.rest = true;
        lyrics.lines.prepend(rest);
        const auto *chosen = models.timingFor(lyrics, duration);
        QCOMPARE(chosen ? chosen->modelId() : QString(), expected);
        if (chosen) {
            QVERIFY(chosen->isReady());
            QCOMPARE(models.timingDevice(chosen), expected == "hubert-ja"_L1 ? u"cpu"_s : device);
        }
    }

    void switchIsOptInAndPreservesManualChoice()
    {
        const auto path = m_data.filePath(u"manual.conf"_s);
        const auto lyrics = sung(u"hello"_s);
        {
            Settings settings(path);
            AiModels models(&settings, m_data.path());
            QVERIFY(!models.automaticTimingModel());
            for (auto *model : models.timing()) {
                if (model->modelId() == "mms-300m"_L1) models.chooseEar(model);
            }
            models.setDevice(u"gpu"_s);
            QCOMPARE(models.timingFor(lyrics, 5000)->modelId(), u"mms-300m"_s);
            QCOMPARE(models.timingDevice(models.ear()), u"cpu"_s);
            QSignalSpy changes(&models, &AiModels::earChanged);
            models.setAutomaticTimingModel(true);
            models.setAutomaticTimingModel(true);
            QCOMPARE(changes.count(), 1);
            QCOMPARE(models.timingFor(lyrics, 5000)->modelId(), u"w2v-bert-lyrics"_s);
        }
        Settings settings(path);
        AiModels restored(&settings, m_data.path());
        QVERIFY(restored.automaticTimingModel());
        QCOMPARE(restored.ear()->modelId(), u"mms-300m"_s);
        restored.setAutomaticTimingModel(false);
        QCOMPARE(restored.timingFor(lyrics, 5000), restored.ear());
    }

    void changesToAvailableModelsReevaluateWithoutDownloading()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Settings settings(dir.filePath(u"settings.conf"_s));
        const auto japanese = sung(u"きみ"_s);
        {
            AiModels empty(&settings, dir.path());
            empty.setAutomaticTimingModel(true);
            QVERIFY(!empty.timingFor(japanese, 9000));
            for (auto *model : empty.timing()) QCOMPARE(model->state(), AiModel::Absent);
        }
        QVERIFY(installFixtures(&settings, dir.path()));
        AiModels models(&settings, dir.path());
        for (auto *model : models.timing()) {
            if (model->modelId() == "mms-300m"_L1) models.chooseEar(model);
        }
        QSignalSpy changed(&models, &AiModels::earChanged);
        auto *music = models.timingFor(japanese, 9000);
        QVERIFY(music);
        music->remove();
        QCOMPARE(changed.count(), 1);
        auto *speech = models.timingFor(japanese, 9000);
        QVERIFY(speech);
        QCOMPARE(speech->modelId(), u"hubert-ja"_s);
        QVERIFY(!models.timingFor(sung(u"English"_s), 9000));
        models.setDevice(u"gpu"_s);
        QVERIFY(!models.timingFor(japanese, 9000));
        models.setDevice(u"cpu"_s);
        speech->remove();
        QVERIFY(!models.timingFor(japanese, 9000));
        QCOMPARE(models.ear()->modelId(), u"mms-300m"_s);
        QVERIFY(models.ear()->isReady());
    }

    void singingRefinerEligibilityAndFallbackDevice()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Settings settings(dir.filePath(u"tifa.conf"_s));
        AiModels init(&settings, dir.path(), nullptr, true);
        for (auto *model : init.timing()) {
            if (model->modelId() == "hubert-ja"_L1 || model->modelId() == "tifa-ja-st"_L1) {
                QFile file(model->path());
                QVERIFY(file.open(QIODevice::WriteOnly));
                QVERIFY(file.resize(qint64(model->size())));
            }
        }
        AiModels models(&settings, dir.path(), nullptr, true);
        QVERIFY(models.supportsSingingRefiner(sung(u"君の歌 hello"_s, u"ja"_s)));
        QVERIFY(models.supportsSingingRefiner(sung(u"君の歌 α"_s, u"jpn"_s)));
        QVERIFY(!models.supportsSingingRefiner(sung(u"君の歌 αγάπη"_s)));
        QVERIFY(!models.supportsSingingRefiner(sung(u"未来"_s, u"ja"_s)));
        QVERIFY(!models.supportsSingingRefiner(sung(u"English only"_s)));
        QVERIFY(!models.supportsSingingRefiner(sung(u"君の歌"_s, u"zh-CN"_s)));
        auto *tifa = models.timing().last();
        QCOMPARE(tifa->modelId(), u"tifa-ja-st"_s);
        models.setDevice(u"auto"_s);
        // Without w2v-bert installed, TIFA runs Stage 1 on CPU HuBERT.
        QCOMPARE(models.timingDevice(tifa), u"cpu"_s);
        models.chooseEar(tifa);
        QCOMPARE(models.ear(), tifa);
        // Japanese tracks use TIFA (backed by HuBERT); English tracks fall back to missing w2v-bert.
        QCOMPARE(models.timingFor(sung(u"きみのうた"_s), 5000), tifa);
        QCOMPARE(models.timingFor(sung(u"English"_s), 5000)->modelId(), u"w2v-bert-lyrics"_s);
        QVERIFY(!models.timingFor(sung(u"English"_s), 5000)->isReady());
    }

private:
    QTemporaryDir m_data;
};

QTEST_GUILESS_MAIN(TimingPolicyTest)
#include "tst_timingpolicy.moc"
