/*
 * Swiftify, a spotify player for desktop
 * Copyright (C) 2026  Swiftify contributors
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

#include "FakeCore.h"

#include "app/ErrorCenter.h"
#include "app/Settings.h"
#include "audio/MicrophoneCapture.h"
#include "audio/SongRecognizer.h"
#include "library/LibraryStore.h"
#include "playback/PlaybackController.h"
#include "spotify/CredentialStore.h"
#include "spotify/SpotifySession.h"

#include <QNetworkAccessManager>
#include <QTemporaryDir>
#include <QTest>

using namespace swiftify;
using namespace swiftify::testing;

namespace {

class FakeMicrophoneSource : public MicrophoneSource {
    Q_OBJECT

public:
    using MicrophoneSource::MicrophoneSource;

    bool shouldStart = true;
    bool denied = false;
    QString startError;
    bool active = false;
    int startCalls = 0;
    int stopCalls = 0;
    QList<float> buffer;

    bool start() override
    {
        ++startCalls;
        if (!shouldStart) {
            active = false;
            return false;
        }
        active = true;
        return true;
    }

    void stop() override
    {
        ++stopCalls;
        if (active) {
            active = false;
            clearBuffer();
        }
    }

    bool isActive() const override { return active; }
    QList<float> snapshotSamples() const override { return buffer; }
    void clearBuffer() override { buffer.clear(); }
    QString errorString() const override { return startError; }
    bool permissionDenied() const override { return denied; }

    void emitLevel(double lvl) { emit levelChanged(lvl); }
    void emitFailure(const QString &msg, bool isDenied) { emit captureFailed(msg, isDenied); }
};

class FakeRecognitionCore : public FakeCore {
    Q_OBJECT

public:
    using FakeCore::FakeCore;

    struct Call {
        std::shared_ptr<PendingCall> pending;
        qsizetype sampleCount = 0;
        quint32 sampleRate = 0;
        QString locale;
        bool cancelled = false;
    };

    QList<std::shared_ptr<Call>> recognitionCalls;
    int cancelledLookups = 0;

    QCoro::Task<QString> recognizeAudio(QList<float> samples, quint32 sampleRate, QString locale,
                                        CancelToken token) override
    {
        throwIfCancelled(token);
        auto call = std::make_shared<Call>();
        call->pending = std::make_shared<PendingCall>(QStringLiteral("recognizeAudio"), locale);
        call->sampleCount = samples.size();
        call->sampleRate = sampleRate;
        call->locale = locale;
        recognitionCalls.append(call);

        std::shared_ptr<std::function<void()>> watcher;
        if (token) {
            watcher = std::make_shared<std::function<void()>>([this, call] {
                if (!call->cancelled) {
                    call->cancelled = true;
                    ++cancelledLookups;
                    call->pending->cancel();
                }
            });
            token->watch(watcher);
        }

        const auto [ok, cancelled, payload] = co_await qCoro(call->pending.get(), &PendingCall::finished);
        if (cancelled || isCancelled(token)) {
            throw Cancelled();
        }
        if (!ok) {
            throw SpotifyError(SpotifyError::Kind::Core, payload);
        }
        co_return payload;
    }
};

struct Harness {
    QTemporaryDir dir;
    Settings settings {dir.filePath(QStringLiteral("swiftify.conf"))};
    ErrorCenter errors {nullptr};
    MemoryCredentialStore credentials;
    QNetworkAccessManager network;
    FakeRecognitionCore core;
    SpotifySession session {&core, &credentials, &network, &errors, nullptr, false};
    PlaybackController player {&core, &session, &settings, &errors, nullptr, true};
    LibraryStore library {&session, &settings, &errors, nullptr, true};
    FakeMicrophoneSource *mic = nullptr;
    std::unique_ptr<SongRecognizer> recognizer;

    Harness()
    {
        library.attachPlayer(&player);
        auto owned = std::make_unique<FakeMicrophoneSource>();
        mic = owned.get();
        mic->buffer = QList<float>(16000, 0.25f);
        recognizer = std::make_unique<SongRecognizer>(&core, &player, &library, std::move(owned));
        recognizer->setStepIntervalMs(60);
        recognizer->setLocale(QStringLiteral("ja"));
    }

    ~Harness()
    {
        if (recognizer) {
            recognizer->cancel();
        }
        core.reset();
    }
};

} // namespace

class RecognitionTest : public QObject {
    Q_OBJECT

private slots:
    void computeLevelClampsAndHandlesInvalidSamples()
    {
        QCOMPARE(MicrophoneCapture::computeLevel(nullptr, 0), 0.0);
        const QList<float> silence(128, 0.0f);
        QCOMPARE(MicrophoneCapture::computeLevel(silence.constData(), silence.size()), 0.0);

        const QList<float> loud {1.0f, -1.0f, 5.0f, std::numeric_limits<float>::quiet_NaN()};
        QCOMPARE(MicrophoneCapture::computeLevel(loud.constData(), loud.size()), 1.0);

        const QList<float> quiet(128, 0.05f);
        const double quietLevel = MicrophoneCapture::computeLevel(quiet.constData(), quiet.size());
        QVERIFY(quietLevel > 0.0 && quietLevel < 1.0);
    }

    void pausesActivePlaybackAndCancelsSupersededLookupsBeforeMatching()
    {
        Harness h;

        // Start a song so the player is actively playing before recognition starts.
        Song playing;
        playing.uri = QStringLiteral("youtube:track:test1234567");
        playing.name = QStringLiteral("Current Song");
        playing.artists = QStringLiteral("Current Artist");
        h.player.play(playing, {playing});
        if (auto playCall = h.core.take(QStringLiteral("playTrack"))) {
            playCall->succeed();
        }
        QTRY_VERIFY(h.player.isPlaying());

        h.recognizer->start();
        QVERIFY(!h.player.isPlaying());
        QCOMPARE(h.recognizer->state(), QStringLiteral("listening"));
        QVERIFY(h.mic->isActive());

        // RMS updates clamp to 0..1 while active.
        h.mic->emitLevel(0.65);
        QCOMPARE(h.recognizer->level(), 0.65);

        // Wait for step 1 (3 s), leave it unresolved so step 2 (6 s) supersedes and cancels it.
        QTRY_COMPARE(h.core.recognitionCalls.size(), 1);
        QCOMPARE(h.recognizer->state(), QStringLiteral("matching"));
        QCOMPARE(h.core.recognitionCalls[0]->locale, QStringLiteral("ja"));

        QTRY_COMPARE(h.core.recognitionCalls.size(), 2);
        QVERIFY(h.core.recognitionCalls[0]->cancelled);
        QCOMPARE(h.core.cancelledLookups, 1);

        // Resolve step 2 with a match: capture stops, RAM buffer clears, search handoff works.
        h.core.recognitionCalls[1]->pending->succeed(QStringLiteral(
            "{\"matched\":true,\"title\":\"Idol\",\"artist\":\"YOASOBI\","
            "\"coverUrl\":\"https://example.com/art.jpg\","
            "\"shareUrl\":\"https://www.shazam.com/track/1\","
            "\"query\":\"Idol YOASOBI\"}"));
        QTRY_COMPARE(h.recognizer->state(), QStringLiteral("matched"));
        QVERIFY(!h.mic->isActive());
        QVERIFY(h.mic->buffer.isEmpty());
        QCOMPARE(h.recognizer->title(), QStringLiteral("Idol"));
        QCOMPARE(h.recognizer->artist(), QStringLiteral("YOASOBI"));
        QCOMPARE(h.recognizer->query(), QStringLiteral("Idol YOASOBI"));
        QCOMPARE(h.recognizer->coverUrl(), QUrl(QStringLiteral("https://example.com/art.jpg")));

        h.recognizer->openInSearch();
        QCOMPARE(h.library.page(), LibraryStore::Page::Search);
        QCOMPARE(h.library.searchQuery(), QStringLiteral("Idol YOASOBI"));
    }

    void transitionsToNoMatchAfterAllFourProgressiveStepsFailToMatch()
    {
        Harness h;
        h.recognizer->start();
        QCOMPARE(h.recognizer->state(), QStringLiteral("listening"));

        // Reply "matched": false to each of the 4 progressive steps.
        int answered = 0;
        QTRY_VERIFY_WITH_TIMEOUT(([&] {
            while (answered < h.core.recognitionCalls.size()) {
                h.core.recognitionCalls[answered]->pending->succeed(QStringLiteral("{\"matched\":false}"));
                ++answered;
            }
            return h.recognizer->state() == QLatin1StringView("noMatch");
        }()), 2000);

        QCOMPARE(h.core.recognitionCalls.size(), 4);
        QVERIFY(!h.mic->isActive());
        QVERIFY(h.mic->buffer.isEmpty());
    }

    void handlesPermissionDeniedAndErrorsCleanly()
    {
        Harness h;
        h.mic->shouldStart = false;
        h.mic->denied = true;
        h.mic->startError = QStringLiteral("Access denied");
        h.recognizer->start();
        QCOMPARE(h.recognizer->state(), QStringLiteral("permissionDenied"));
        QCOMPARE(h.recognizer->errorMessage(), QStringLiteral("Access denied"));

        // Core failure transitions to error and stops capture.
        h.mic->shouldStart = true;
        h.mic->denied = false;
        h.mic->buffer = QList<float>(16000, 0.1f);
        h.recognizer->start();
        QTRY_COMPARE(h.core.recognitionCalls.size(), 1);
        h.core.recognitionCalls[0]->pending->fail(QStringLiteral("song recognition rate limited"));
        QTRY_COMPARE(h.recognizer->state(), QStringLiteral("error"));
        QCOMPARE(h.recognizer->errorMessage(), QStringLiteral("song recognition rate limited"));
        QVERIFY(!h.mic->isActive());
        QVERIFY(h.mic->buffer.isEmpty());
    }
};

QTEST_MAIN(RecognitionTest)
#include "tst_recognition.moc"
