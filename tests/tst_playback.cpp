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

#include "core/RustCore.h"
#include "FakeCore.h"

#include "app/ErrorCenter.h"
#include "app/Settings.h"
#include "library/LibraryStore.h"
#include "library/SongListModel.h"
#include "playback/InteractionState.h"
#include "library/LyricsSearch.h"
#include "playback/LyricsEditor.h"
#include "playback/LyricsFinder.h"
#include "stats/PlayHistory.h"
#include "playback/PlaybackController.h"
#include "playback/PlaybackState.h"
#include "spotify/CredentialStore.h"
#include "spotify/SpotifyError.h"
#include "spotify/SpotifySession.h"
#if defined(SWIFTIFY_HAS_DBUS) && defined(Q_OS_LINUX)
#include "audio/AudioShaping.h"
#include "playback/PlaybackProfiles.h"
#include "playback/Shuffle.h"
#include "stats/HistoryPause.h"
#include "playback/SongAnalysis.h"
#include "playback/WaveformItem.h"
#include "system/dbus/Mpris.h"
#include "system/dbus/SongNotifier.h"
#if defined(SWIFTIFY_DESKTOP_INTEGRATION) && defined(SWIFTIFY_HAS_DBUS) && defined(Q_OS_LINUX)
#include "system/linux/AudioDeviceMonitor.h"
#endif

#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusMessage>
#endif

#include <QElapsedTimer>
#include <QFile>
#include <QJsonDocument>
#include <QJsonArray>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QScopeGuard>
#include <QGuiApplication>
#include <QImage>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTemporaryFile>
#include <QTest>

#include <algorithm>
#include <array>
#include <limits>
#include <tuple>

using namespace swiftify;
using namespace Qt::StringLiterals;
using swiftify::testing::FakeCore;
using swiftify::testing::PendingCall;

namespace {

Song makeSong(const QString &name)
{
    Song song;
    song.name = name;
    song.artists = QStringLiteral("Artist");
    // a music file of one's own: it plays from disk, with no network, which
    // none of these rules depend on
    song.uri = QUrl::fromLocalFile(QStringLiteral("/music/") + name + QStringLiteral(".flac")).toString();
    song.durationMs = 200'000;
    return song;
}

QList<Song> makeQueue(int count)
{
    QList<Song> songs;
    for (int index = 0; index < count; ++index) {
        songs.append(makeSong(QStringLiteral("song%1").arg(index)));
    }
    return songs;
}

Song youtubeSong(int index)
{
    Song song = makeSong(QStringLiteral("Radio %1").arg(index));
    song.uri = QStringLiteral("youtube:track:radio%1").arg(index, 6, 10, u'0');
    return song;
}

QString radioPage(const QList<Song> &tracks, const QString &cursor = {})
{
    QJsonArray items;
    for (const Song &song : tracks) items.append(song.toJson());
    const QJsonDocument page(QJsonObject{{QStringLiteral("items"), items},
                                         {QStringLiteral("continuation"), cursor}});
    return QString::fromUtf8(page.toJson(QJsonDocument::Compact));
}

} // namespace

/// the player's rules, Appendix C of the plan: nothing but a person, or a queue
/// that is already playing, may start sound.
#if defined(SWIFTIFY_HAS_DBUS) && defined(Q_OS_LINUX)
/// org.freedesktop.Notifications on the test's own session bus, keeping what
/// each Notify call carried
class FakeNotificationServer : public QObject {
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.freedesktop.Notifications")

public:
    struct Call {
        QString summary;
        QString body;
        uint replaces = 0;
        QVariantMap hints;
        QString imageSignature;
    };
    QList<Call> calls;

public slots:
    QStringList GetCapabilities() { return {QStringLiteral("body"), QStringLiteral("actions")}; }
    uint Notify(const QString &, uint replaces, const QString &, const QString &summary, const QString &body,
                const QStringList &, const QVariantMap &hints, int)
    {
        Call call {summary, body, replaces, hints, {}};
        const QVariant image = hints.value(QStringLiteral("image-data"));
        if (image.canConvert<QDBusArgument>()) call.imageSignature = image.value<QDBusArgument>().currentSignature();
        calls.append(call);
        return 41 + uint(calls.size());
    }
};
#endif

class PlaybackTest : public QObject {
    Q_OBJECT

private:
    struct Rig {
        QTemporaryDir directory;
        Settings settings {directory.filePath(QStringLiteral("swiftify.conf"))};
        ErrorCenter errors {nullptr};
        MemoryCredentialStore credentials;
        QNetworkAccessManager network;
        FakeCore core;
        SpotifySession session {&core, &credentials, &network, &errors};
        PlaybackController player {&core, &session, &settings, &errors};

        explicit Rig(const QString &path = {})
            : settings(path.isEmpty() ? directory.filePath(QStringLiteral("swiftify.conf")) : path)
        {
        }

        QString playbackKey() const
        {
            return session.isEnabled() ? QStringLiteral("lastPlaybackState") : QStringLiteral("localPlaybackStateV1");
        }

        /// lets the song the player asked for finish loading
        void finishLoading()
        {
            settle();
            const auto call = core.take(QStringLiteral("playFile"));
            QVERIFY(call);
            call->succeed();
            settle();
        }

        /// qcoro resumes a coroutine waiting on a signal from the event loop
        static void settle()
        {
            for (int pass = 0; pass < 5; ++pass) {
                QCoreApplication::processEvents();
            }
        }
    };

    struct RadioRig {
        QTemporaryDir directory;
        Settings settings{directory.filePath(QStringLiteral("swiftify.conf"))};
        ErrorCenter errors{nullptr};
        QNetworkAccessManager network;
        FakeCore core;
        SpotifySession session{&core, nullptr, &network, &errors, nullptr, false};
        PlaybackController player{&core, &session, &settings, &errors, nullptr, true};
        LibraryStore library{&session, &settings, &errors, nullptr, true};

        RadioRig() { library.attachPlayer(&player); }
        ~RadioRig() { core.reset(); }

        void finishTrack()
        {
            const auto call = core.take(QStringLiteral("playTrack"));
            QVERIFY(call);
            call->succeed();
            Rig::settle();
            QVERIFY(player.isPlaying());
        }

        void providePlaylists()
        {
            Playlist mix;
            mix.id = QStringLiteral("RDAMVM00000000000");
            mix.uri = QStringLiteral("youtube:playlist:") + mix.id;
            Playlist list;
            list.id = QStringLiteral("PLtest");
            list.uri = QStringLiteral("youtube:playlist:") + list.id;
            library.recommendedPlaylists()->setItems({mix, list});
        }

        std::shared_ptr<PendingCall> takeRadio(const QString &expectedCursor = {})
        {
            return takePage(QStringLiteral("radio"), expectedCursor);
        }

        std::shared_ptr<PendingCall> takePage(const QString &operation, const QString &expectedCursor = {})
        {
            for (qsizetype index = 0; index < core.pending.size(); ++index) {
                const auto &call = core.pending.at(index);
                if (call->name != QLatin1StringView("youtubeRequest")) continue;
                const auto request = QJsonDocument::fromJson(call->argument.toUtf8()).object();
                if (request.value(QStringLiteral("operation")).toString() != operation) continue;
                if (request.value(QStringLiteral("continuation")).toString() == expectedCursor) {
                    return core.pending.takeAt(index);
                }
            }
            return nullptr;
        }
    };

private slots:
    void nativeCoreCompletionCanResetItsHandle()
    {
        RustCore core;
        const auto original = core.generation();
        int failed = 0;
        int cancelled = 0;
        const auto request = [&]() -> QCoro::Task<> {
            try {
                co_await core.lyricsJson(QStringLiteral("spotify:track:0000000000000000000000"));
            } catch (const Cancelled &) {
                ++cancelled;
            } catch (const std::exception &) {
                core.reset();
                ++failed;
            }
        };
        detach(request());
        QTRY_COMPARE(failed, 1);
        QCOMPARE(core.generation(), original + 1);
        detach(request());
        core.reset();
        QTRY_COMPARE(cancelled, 1);
        QCOMPARE(failed, 1);
        QCOMPARE(core.generation(), original + 2);
    }

    void pendingLoadCanFinishAfterPlayerShutdown()
    {
        QTemporaryDir directory;
        Settings settings(directory.filePath(QStringLiteral("settings.ini")));
        ErrorCenter errors(nullptr);
        QNetworkAccessManager network;
        FakeCore core;
        SpotifySession session(&core, nullptr, &network, &errors, nullptr, false);
        std::shared_ptr<testing::PendingCall> load;
        {
            PlaybackController player(&core, &session, &settings, &errors);
            const auto song = makeSong(QStringLiteral("local"));
            player.play(song, {song});
            QTRY_VERIFY(!core.pending.isEmpty());
            load = core.take(QStringLiteral("playFile"));
            QVERIFY(load);
        }
        load->succeed();
        QTRY_VERIFY(core.sounding);
    }

    void destroyingPlayerMidLoadDoesNotResumeIntoDeadObject()
    {
        const Song song = makeSong(QStringLiteral("ephemeral"));
        {
            Rig rig;
            rig.player.play(song, {song});
            const auto call = rig.core.take(QStringLiteral("playFile"));
            QVERIFY(call);
            call->succeed();
            rig.player.pause();
        }
        Rig fresh;
        Rig::settle();
        QVERIFY(!fresh.core.sounding);
        QVERIFY(fresh.core.log.isEmpty());
        QVERIFY(!fresh.player.isPlaying());
        fresh.player.play(song, {song});
        fresh.finishLoading();
        QVERIFY(fresh.player.isPlaying());
        QCOMPARE(fresh.player.manualQueueCount(), 0);
    }

    void lastTrackQueueAndPositionSurviveRestartWithoutStartingSound()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("settings.ini"));
        auto songs = makeQueue(3);
        songs[1].uri = songs[0].uri; // same URI, different occurrence and name
        {
            Rig rig(path);
            rig.player.play(songs[1], songs);
            rig.finishLoading();
            rig.core.duration = 200000;
            rig.player.seek(42000);
            QTRY_VERIFY(rig.settings.contains(rig.playbackKey()));
            QTRY_COMPARE(playbackstate::decode(rig.settings.value(rig.playbackKey()).toByteArray())->positionMs, 42000u);
            QVERIFY(rig.player.isPlaying());
        }
        {
            Rig rig(path);
            QVERIFY(rig.player.hasSong());
            QVERIFY(!rig.player.isPlaying());
            QVERIFY(!rig.player.isLoading());
            QVERIFY(!rig.core.sounding);
            QVERIFY(rig.core.pending.isEmpty());
            QCOMPARE(rig.player.currentSong().name, songs[1].name);
            QCOMPARE(rig.player.positionMs(), 42000);
            QCOMPARE(rig.player.durationMs(), 200000);
            QCOMPARE(rig.player.currentQueueIndex(), 1);
            QCOMPARE(rig.player.activeQueue().size(), 3);
            QCOMPARE(rig.player.upNextSongs().first().uri, songs[2].uri);
            // Seeking a restored track changes the parked position, not the
            // empty audio core. The seek is applied only after explicit Play.
            rig.player.seek(60000);
            QCOMPARE(rig.player.positionMs(), 60000);
            QCOMPARE(rig.core.position, 0u);
            QVERIFY(rig.core.pending.isEmpty());
            rig.player.resume();
            rig.finishLoading();
            QVERIFY(rig.player.isPlaying());
            QCOMPARE(rig.core.position, 60000u);
            QVERIFY(rig.core.log.contains(QStringLiteral("seek 60000")));
        }
    }

    void restoredQueueRetainsShuffleOrderAndRepeat()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("settings.ini"));
        QStringList shuffled;
        QString currentName;
        {
            Rig rig(path);
            const auto songs = makeQueue(8);
            rig.player.play(songs[3], songs);
            rig.finishLoading();
            rig.player.toggleShuffle();
            rig.player.cycleRepeatMode();
            rig.player.skipForward();
            rig.finishLoading();
            currentName = rig.player.currentSong().name;
            for (const auto &song : rig.player.activeQueue()) shuffled.append(song.uri);
        }
        {
            Rig rig(path);
            QVERIFY(!rig.player.isPlaying());
            QVERIFY(rig.player.isShuffleEnabled());
            QCOMPARE(rig.player.repeatMode(), PlaybackController::RepeatMode::All);
            QStringList restored;
            for (const auto &song : rig.player.activeQueue()) restored.append(song.uri);
            QCOMPARE(restored, shuffled);
            QVERIFY(rig.player.precedingSong());
            QVERIFY(rig.player.activeQueue().contains(*rig.player.precedingSong()));
            rig.player.toggleShuffle();
            QCOMPARE(rig.player.activeQueue().at(0).name, QStringLiteral("song0"));
            QCOMPARE(rig.player.currentSong().name, currentName);
        }
    }

    void pauseStillWinsOverRestoredPlaybackAndLogoutForgetsIt()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("settings.ini"));
        {
            Rig rig(path);
            const auto songs = makeQueue(2);
            rig.player.play(songs[0], songs);
            rig.finishLoading();
            rig.player.seek(30000);
        }
        {
            Rig rig(path);
            rig.player.resume();
            rig.player.pause();
            rig.finishLoading();
            QVERIFY(!rig.player.isPlaying());
            QVERIFY(!rig.core.sounding);
            rig.player.resume();
            rig.finishLoading();
            QCOMPARE(rig.core.position, 30000u);
            QVERIFY(QMetaObject::invokeMethod(&rig.session, "loggedOut"));
            QVERIFY(!rig.player.hasSong());
            QVERIFY(!rig.settings.contains(rig.playbackKey()));
        }
        Rig next(path);
        QVERIFY(!next.player.hasSong());
        QVERIFY(next.core.pending.isEmpty());
    }

    void playbackSnapshotsRejectCorruptionAndKeepTheCurrentTrackInLargeQueues()
    {
        QVERIFY(!playbackstate::decode(QByteArrayLiteral("bad JSON")));
        QVERIFY(!playbackstate::decode(QByteArrayLiteral("{\"version\":99}")));
        const auto songs = makeQueue(2600);
        const auto bytes = playbackstate::encode(songs, {}, {}, songs[2400], 900000, 200000, false, 0);
        const auto snapshot = playbackstate::decode(bytes);
        QVERIFY(snapshot);
        QVERIFY(snapshot->queue.size() <= playbackstate::maximumQueue);
        QCOMPARE(snapshot->queue.at(snapshot->currentIndex).name, songs[2400].name);
        QCOMPARE(snapshot->positionMs, 200000u);
        auto object = QJsonDocument::fromJson(bytes).object();
        object.insert(QStringLiteral("currentIndex"), 9000);
        QVERIFY(!playbackstate::decode(QJsonDocument(object).toJson()));
        object.insert(QStringLiteral("currentIndex"), snapshot->currentIndex);
        object.insert(QStringLiteral("shuffledOrder"), QJsonArray {0, 0});
        QVERIFY(!playbackstate::decode(QJsonDocument(object).toJson()));
        Song debug;
        debug.uri = QString::fromLatin1(PlaybackController::kLoadingTestUri);
        QVERIFY(playbackstate::encode({debug}, {}, {}, debug, 0, 0, false, 0).isEmpty());
    }

    void aSongThatCannotBeRestoredIsLeftOutOfTheSnapshotNotTheQueue()
    {
        auto songs = makeQueue(4);
        // a podcast episode, say: it plays, but a snapshot cannot bring it back
        songs[1].uri = QStringLiteral("spotify:episode:4rOoJ6Egrf8K2IrywzwOMk");
        const QList<Song> shuffled {songs[3], songs[1], songs[2], songs[0]};
        const auto bytes = playbackstate::encode(songs, shuffled, {songs[1], songs[0]}, songs[2], 1000, 200000, true, 0);
        QVERIFY(!bytes.isEmpty());
        const auto snapshot = playbackstate::decode(bytes);
        QVERIFY(snapshot);
        QCOMPARE(snapshot->queue.size(), 3);
        QCOMPARE(snapshot->queue.at(snapshot->currentIndex).name, songs[2].name);
        QCOMPARE(snapshot->queue.at(0).name, songs[0].name);
        QCOMPARE(snapshot->queue.at(1).name, songs[2].name);
        QCOMPARE(snapshot->queue.at(2).name, songs[3].name);
        // the shuffled order keeps the rest in their order
        QCOMPARE(snapshot->shuffled.size(), 3);
        QCOMPARE(snapshot->shuffled.at(0).name, songs[3].name);
        QCOMPARE(snapshot->shuffled.at(1).name, songs[2].name);
        QCOMPARE(snapshot->shuffled.at(2).name, songs[0].name);
        QCOMPARE(snapshot->history.size(), 1);
        QCOMPARE(snapshot->history.at(0).name, songs[0].name);
        QCOMPARE(snapshot->positionMs, 1000u);
    }

    void playingASongLoadsItAndStartsIt()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(3);
        rig.player.play(queue[1], queue);
        QVERIFY(rig.player.isLoading());
        QVERIFY(!rig.player.isPlaying());
        rig.finishLoading();
        QVERIFY(rig.player.isPlaying());
        QVERIFY(!rig.player.isLoading());
        QVERIFY(rig.core.sounding);
        QCOMPARE(rig.session.status(), QStringLiteral("Playing"));
        QCOMPARE(rig.player.upNextSongs().size(), 1);
        QCOMPARE(rig.player.previouslyPlayedSongs().size(), 1);
    }

    void aSongStartedElsewhereIsShownAndSkipsGoThere()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(4);
        rig.player.play(queue[0], queue);
        rig.finishLoading();

        // picked in spotify on a phone, playing through the connect device
        Song picked;
        picked.name = QStringLiteral("Picked elsewhere");
        picked.uri = QStringLiteral("spotify:track:elsewhere");
        picked.durationMs = 180'000;
        rig.core.remote = true;
        emit rig.core.remoteTrackStarted(picked);
        QCOMPARE(rig.player.currentSong().uri, picked.uri);
        QCOMPARE(rig.player.durationMs(), 180'000);
        QVERIFY(rig.player.isPlaying());
        QVERIFY(!rig.player.isLoading());
        // what follows is up to whoever picked it
        QCOMPARE(rig.player.upNext()->count(), 0);
        QVERIFY(rig.player.canSkipForward());

        rig.player.skipForward();
        rig.player.skipToPreviousSong();
        QCOMPARE(rig.core.log.mid(rig.core.log.size() - 2),
                 (QStringList{QStringLiteral("skip next"), QStringLiteral("skip previous")}));
        QCOMPARE(rig.player.currentSong().uri, picked.uri);

        emit rig.core.remotePlayingChanged(false);
        QVERIFY(!rig.player.isPlaying());
        QCOMPARE(rig.session.status(), QStringLiteral("Paused"));
        emit rig.core.remotePlayingChanged(true);
        QVERIFY(rig.player.isPlaying());

        // playing something here takes over again
        rig.player.play(queue[1], queue);
        rig.finishLoading();
        const qsizetype logged = rig.core.log.size();
        rig.player.skipForward();
        rig.finishLoading();
        QCOMPARE(rig.player.currentSong().uri, queue[2].uri);
        QVERIFY(!rig.core.log.mid(logged).contains(QStringLiteral("skip next")));
    }

    void theQueueStepsOnWithoutAReset()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(5);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        QCOMPARE(rig.player.upNext()->count(), 4);

        QSignalSpy resets(rig.player.upNext(), &QAbstractItemModel::modelReset);
        QSignalSpy removals(rig.player.upNext(), &QAbstractItemModel::rowsRemoved);
        rig.player.skipForward();
        rig.finishLoading();
        QCOMPARE(resets.count(), 0);
        QCOMPARE(removals.count(), 1);
        QCOMPARE(removals.first().at(1).toInt(), 0);
        QCOMPARE(rig.player.upNext()->count(), 3);
        QCOMPARE(rig.player.upNext()->at(0).uri, queue[2].uri);
    }

    void pauseWinsOverALoadStillInFlight()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(2);
        rig.player.play(queue[0], queue);
        rig.player.pause();
        // the core finishes the load it was given and starts the track anyway
        rig.finishLoading();
        QVERIFY(!rig.player.isPlaying());
        QVERIFY(!rig.core.sounding);
        // play starts it properly from there
        rig.player.resume();
        rig.finishLoading();
        QVERIFY(rig.player.isPlaying());
    }

    void aFailedLoadLeavesTheCorePaused()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(1);
        rig.player.play(queue[0], queue);
        rig.core.take(QStringLiteral("playFile"))->fail(QStringLiteral("no such track"));
        rig.settle();
        QVERIFY(!rig.player.isPlaying());
        QVERIFY(rig.core.log.contains(QStringLiteral("pause")));
        QCOMPARE(rig.errors.message(), QStringLiteral("no such track"));
    }

    void aReplacedLoadIsAskedForAgainWhileItsSongIsWanted()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(2);
        rig.player.play(queue[0], queue);
        // something other than a song, a reconnect for a download, replaced
        // the request in the core before it made any sound
        rig.settle();
        rig.core.take(QStringLiteral("playFile"))->fail(QString::fromLatin1(SWIFTIFY_CORE_SUPERSEDED));
        rig.settle();
        QVERIFY(rig.player.isLoading());
        QVERIFY(rig.errors.message().isEmpty());
        // the song is still the one wanted, so it is asked for again
        rig.finishLoading();
        QVERIFY(rig.player.isPlaying());
        QCOMPARE(rig.player.currentSong().uri, queue[0].uri);
    }

    void theQueuePassesOverSongsThatWillNotPlay()
    {
        Rig rig;
        QList<Song> queue = makeQueue(4);
        queue[1].isPlayable = false;
        queue[3].isPlayable = false;
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        QVERIFY(rig.player.upcomingSong()->isSameInstance(queue[2]));
        rig.player.skipForward();
        rig.finishLoading();
        QVERIFY(rig.player.currentSong().isSameInstance(queue[2]));
        QVERIFY(!rig.player.canSkipForward());
        QVERIFY(rig.player.precedingSong()->isSameInstance(queue[0]));
        rig.player.skipBackward();
        rig.finishLoading();
        QVERIFY(rig.player.currentSong().isSameInstance(queue[0]));

        // picking one starts the next that will
        rig.player.play(queue[1], queue);
        rig.finishLoading();
        QVERIFY(rig.player.currentSong().isSameInstance(queue[2]));
    }

    void aSongThatWillNotLoadIsSkipped()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(3);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.player.skipForward();
        rig.settle();
        rig.core.take(QStringLiteral("playFile"))->fail(QString::fromLatin1(SWIFTIFY_CORE_UNAVAILABLE));
        rig.finishLoading();
        QVERIFY(rig.player.isPlaying());
        QVERIFY(rig.player.currentSong().isSameInstance(queue[2]));
        QVERIFY(rig.errors.message().isEmpty());
        QVERIFY(!rig.player.previouslyPlayedSongs().at(1).isPlayable);

        // going back passes over it too
        rig.player.skipBackward();
        rig.finishLoading();
        QVERIFY(rig.player.currentSong().isSameInstance(queue[0]));
    }

    void aSongThatWillNotLoadIsSkippedBackwards()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(3);
        rig.player.play(queue[2], queue);
        rig.finishLoading();
        rig.player.skipBackward();
        rig.settle();
        rig.core.take(QStringLiteral("playFile"))->fail(QString::fromLatin1(SWIFTIFY_CORE_UNAVAILABLE));
        rig.finishLoading();
        QVERIFY(rig.player.currentSong().isSameInstance(queue[0]));
    }

    void theLastSongThatWillNotLoadShowsWhy()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(1);
        rig.player.play(queue[0], queue);
        rig.settle();
        rig.core.take(QStringLiteral("playFile"))->fail(QString::fromLatin1(SWIFTIFY_CORE_UNAVAILABLE));
        rig.settle();
        QVERIFY(!rig.player.isPlaying());
        QVERIFY(rig.core.pending.isEmpty());
        QCOMPARE(rig.errors.message(), QString::fromLatin1(SWIFTIFY_CORE_UNAVAILABLE));
    }

    void aQueueOfSongsThatWillNotLoadIsGivenUpOn()
    {
        Rig rig;
        rig.player.cycleRepeatMode();
        const QList<Song> queue = makeQueue(60);
        rig.player.play(queue[0], queue);
        int tried = 0;
        rig.settle();
        while (const auto call = rig.core.take(QStringLiteral("playFile"))) {
            QVERIFY(++tried <= 60);
            call->fail(QString::fromLatin1(SWIFTIFY_CORE_UNAVAILABLE));
            rig.settle();
        }
        QCOMPARE(tried, 20);
        QVERIFY(!rig.player.isPlaying());
        QCOMPARE(rig.errors.message(), QString::fromLatin1(SWIFTIFY_CORE_UNAVAILABLE));

        // a few of them, and it keeps at it
        rig.player.skipForward();
        for (int index = 0; index < 15; ++index) {
            rig.settle();
            const auto call = rig.core.take(QStringLiteral("playFile"));
            QVERIFY(call);
            call->fail(QString::fromLatin1(SWIFTIFY_CORE_UNAVAILABLE));
        }
        rig.finishLoading();
        QVERIFY(rig.player.isPlaying());
        QVERIFY(rig.player.currentSong().isSameInstance(queue[35]));
    }

    void youtubeAutoplayIsOptInAndKeepsManualPriority()
    {
        RadioRig rig;
        QVERIFY(!rig.settings.youtubeAutoplay());
        QCOMPARE(rig.settings.youtubeAutoplayMode(), QStringLiteral("radio"));
        rig.settings.setYoutubeAutoplayMode(QStringLiteral("library"));
        Song unavailable = youtubeSong(9);
        unavailable.isPlayable = false;
        const Song current = youtubeSong(0);
        const Song manual = youtubeSong(1);
        const Song recent = youtubeSong(2);
        const auto local = makeSong(QStringLiteral("local"));
        QList<Song> songs {current, manual, recent, local, unavailable, youtubeSong(3), youtubeSong(3)};
        for (int i = 10; i < 16; ++i) {
            auto song = youtubeSong(i);
            song.artists = song.name;
            songs.append(song);
        }
        rig.library.recommendedSongs()->setSongs(songs);
        rig.library.playHistory()->setSongs({recent});
        rig.player.play(current, {current, manual});
        rig.finishTrack();
        QCOMPARE(rig.player.activeQueue().size(), 2);
        rig.settings.setYoutubeAutoplay(true);
        Rig::settle();
        QCOMPARE(rig.player.activeQueue().size(), 8);
        QCOMPARE(rig.player.upNextSongs().first(), manual);
        QSet<QString> uris;
        for (const Song &item : rig.player.activeQueue()) {
            QVERIFY(!uris.contains(item.uri));
            uris.insert(item.uri);
            QVERIFY(item.isPlayable && item.isYoutubeMusic());
            QVERIFY(item.uri != recent.uri);
        }
        QVERIFY(!rig.takeRadio());
        const Song later = youtubeSong(44);
        rig.player.playLast(later);
        QCOMPARE(rig.player.upNextSongs().at(1), later);
        rig.player.toggleShuffle();
        const Song next = youtubeSong(55);
        rig.player.playNext(next);
        const Song queuedNext = rig.player.upNextSongs().first();
        QCOMPARE(queuedNext.uri, next.uri);
        QVERIFY(rig.player.isManuallyQueued(queuedNext));
        rig.settings.setYoutubeAutoplay(false);
        Rig::settle();
        rig.player.toggleShuffle();
        QCOMPARE(rig.player.activeQueue(), (QList<Song>{current, queuedNext, manual, later}));
        QVERIFY(rig.player.isPlaying());
    }

    void youtubeAutoplayReplenishesAtLowWaterAndBoundsItsOwnHistory()
    {
        RadioRig rig;
        rig.settings.setYoutubeAutoplayMode(QStringLiteral("library"));
        QList<Song> pool;
        for (int i = 4; i < 104; ++i) {
            Song song = youtubeSong(i);
            song.artists = QString::number(i % 8);
            pool.append(song);
        }
        rig.library.recommendedSongs()->setSongs(pool);
        rig.settings.setYoutubeAutoplay(true);
        const QList<Song> initial {youtubeSong(0), youtubeSong(1), youtubeSong(2), youtubeSong(3)};
        rig.player.play(initial.first(), initial);
        rig.finishTrack();
        QCOMPARE(rig.player.activeQueue(), initial);
        for (int step = 0; step < 64; ++step) {
            QVERIFY(rig.player.canSkipForward());
            rig.player.skipForward();
            rig.finishTrack();
            const auto upcoming = rig.player.upNextSongs();
            QVERIFY(upcoming.size() > 2 && upcoming.size() <= 8);
            QCOMPARE(rig.player.activeQueue().first(), initial.first());
            QVERIFY(rig.player.activeQueue().size() <= 52);
            QSet<QString> distinct;
            for (const auto &item : rig.player.activeQueue()) {
                QVERIFY(!distinct.contains(item.uri));
                distinct.insert(item.uri);
            }
        }
        QVERIFY(!rig.takeRadio());
        QVERIFY(!rig.takePage(QStringLiteral("playlist")));
    }

    void youtubeAutoplayBeforeHome_data()
    {
        QTest::addColumn<bool>("signedIn");
        QTest::addColumn<bool>("failed");
        QTest::newRow("guest waits for home") << false << false;
        QTest::newRow("one liked page") << true << false;
        QTest::newRow("no repeat on failure") << true << true;
    }

    void youtubeAutoplayBeforeHome()
    {
        QFETCH(bool, signedIn);
        QFETCH(bool, failed);
        RadioRig rig;
        rig.settings.setYoutubeAutoplayMode(QStringLiteral("library"));
        // Restore off Home without issuing a Home request, then play from Search.
        rig.library.showLocalFiles();
        if (signedIn) rig.library.setYoutubeSignedIn(true);
        rig.library.showSearch();
        rig.settings.setYoutubeAutoplay(true);
        const QList<Song> queue {youtubeSong(0), youtubeSong(1)};
        rig.player.play(queue.first(), queue, true);
        rig.finishTrack();
        QVERIFY(!rig.takePage(QStringLiteral("home")));
        const auto page = rig.takePage(QStringLiteral("liked"));
        QCOMPARE(bool(page), signedIn);
        if (page) {
            if (failed) page->fail();
            else page->succeed(radioPage({youtubeSong(2), youtubeSong(3), youtubeSong(4)}));
            Rig::settle();
        }
        const bool filled = signedIn && !failed;
        // This fixture has only one artist, so only two suggestions per batch.
        QCOMPARE(rig.player.activeQueue().size(), filled ? 4 : 2);
        rig.player.skipForward();
        rig.finishTrack();
        QCOMPARE(rig.player.activeQueue().size(), filled ? 5 : 2);
        QVERIFY(!rig.takePage(QStringLiteral("liked")));
        QVERIFY(!rig.takePage(QStringLiteral("home")));
        QVERIFY(!rig.takeRadio());
    }

    void youtubeAutoplayDiscardsLatePages_data()
    {
        QTest::addColumn<QString>("action");
        for (const char *action : {"pause", "disable", "repeat", "sleep", "replace", "manual"})
            QTest::newRow(action) << QString::fromLatin1(action);
    }

    void youtubeAutoplayDiscardsLatePages()
    {
        QFETCH(QString, action);
        RadioRig rig;
        rig.settings.setYoutubeAutoplayMode(QStringLiteral("library"));
        rig.providePlaylists();
        rig.settings.setYoutubeAutoplay(true);
        rig.player.playSong(youtubeSong(0));
        rig.finishTrack();
        const auto page = rig.takePage(QStringLiteral("playlist"));
        QVERIFY(page);
        QCOMPARE(QJsonDocument::fromJson(page->argument.toUtf8()).object().value(QStringLiteral("id")).toString(),
                 QStringLiteral("PLtest"));
        QVERIFY(!rig.takeRadio());
        if (action == u"pause") rig.player.pause();
        if (action == u"disable") rig.settings.setYoutubeAutoplay(false);
        if (action == u"repeat") rig.player.cycleRepeatMode();
        if (action == u"sleep") rig.player.startSleepTimer(60, {});
        if (action == u"replace") rig.player.playSong(makeSong(QStringLiteral("local")));
        if (action == u"manual") {
            for (int i = 1; i <= 3; ++i) rig.player.playLast(youtubeSong(i));
        }
        const auto expected = rig.player.activeQueue();
        page->succeed(radioPage({youtubeSong(7), youtubeSong(8)}));
        Rig::settle();
        QCOMPARE(rig.player.activeQueue(), expected);
        QVERIFY(!rig.core.take(QStringLiteral("playTrack")));
        if (action == u"pause") QVERIFY(!rig.player.isPlaying());
    }

    void youtubeAutoplayDoesNotLoopOnFailuresOrRefillRadio()
    {
        RadioRig rig;
        rig.settings.setYoutubeAutoplayMode(QStringLiteral("library"));
        rig.providePlaylists();
        rig.settings.setYoutubeAutoplay(true);
        const QList<Song> initial {youtubeSong(0), youtubeSong(1), youtubeSong(2)};
        rig.player.play(initial.first(), initial);
        for (int attempt = 0; attempt < 3; ++attempt) {
            if (attempt) rig.player.skipForward();
            rig.finishTrack();
            auto page = rig.takePage(QStringLiteral("playlist"));
            QVERIFY(page);
            page->fail();
            Rig::settle();
            QVERIFY(!rig.takePage(QStringLiteral("playlist")));
            QVERIFY(rig.player.isPlaying());
        }
        rig.player.playLast(youtubeSong(4));
        rig.player.skipForward();
        rig.finishTrack();
        QVERIFY(!rig.takePage(QStringLiteral("playlist")));
        rig.library.startRadio(youtubeSong(5));
        const auto radio = rig.takeRadio();
        QVERIFY(radio);
        radio->succeed(radioPage({youtubeSong(5)}));
        Rig::settle();
        rig.finishTrack();
        QVERIFY(rig.player.isRadioQueue());
        QVERIFY(!rig.takePage(QStringLiteral("playlist")));
        QCOMPARE(rig.player.activeQueue().size(), 1);
    }

    void youtubeAutoplayResumesOnlyAnUninterruptedTail()
    {
        RadioRig rig;
        rig.settings.setYoutubeAutoplayMode(QStringLiteral("library"));
        rig.providePlaylists();
        rig.settings.setYoutubeAutoplay(true);
        rig.player.playSong(youtubeSong(0));
        rig.finishTrack();
        const auto page = rig.takePage(QStringLiteral("playlist"));
        QVERIFY(page);
        rig.core.duration = 200'000;
        rig.core.position = 199'500;
        rig.core.endOfTrack = true;
        QTRY_COMPARE_WITH_TIMEOUT(rig.session.status(), QStringLiteral("Finished"), 2000);
        const Song next = youtubeSong(2);
        page->succeed(radioPage({next}));
        Rig::settle();
        const auto continued = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(continued);
        QCOMPARE(continued->argument, next.uri);
        continued->succeed();
        Rig::settle();
        QVERIFY(rig.player.isPlaying());
    }

    void youtubeAutoplayRadioPreservesSeedAndContinuationAcrossRefills()
    {
        RadioRig rig;
        QCOMPARE(rig.settings.youtubeAutoplayMode(), QStringLiteral("radio"));
        rig.library.showLocalFiles();
        rig.library.setYoutubeSignedIn(true);
        const Song seed = youtubeSong(0);
        const Song disliked = youtubeSong(1);
        const Song recent = youtubeSong(2);
        Song unavailable = youtubeSong(3);
        unavailable.isPlayable = false;

        rig.library.toggleDisliked(disliked);
        const auto dislikeCall = rig.takePage(QStringLiteral("dislike"));
        QVERIFY(dislikeCall);
        dislikeCall->succeed(QStringLiteral(R"({"disliked":true,"liked":false})"));
        Rig::settle();
        QVERIFY(rig.library.isDisliked(disliked.uri));

        rig.library.playHistory()->setSongs({recent});
        rig.player.playSong(seed);
        rig.finishTrack();
        rig.settings.setYoutubeAutoplay(true);
        Rig::settle();

        const auto first = rig.takeRadio();
        QVERIFY(first);
        const auto firstReq = QJsonDocument::fromJson(first->argument.toUtf8()).object();
        QCOMPARE(firstReq.value(QStringLiteral("id")).toString(), seed.uri);
        QVERIFY(firstReq.value(QStringLiteral("continuation")).toString().isEmpty());

        first->succeed(radioPage({seed, unavailable, disliked, recent, youtubeSong(10), youtubeSong(11),
                                  youtubeSong(12), youtubeSong(13)},
                                 QStringLiteral("cur1")));
        Rig::settle();
        QCOMPARE(rig.player.activeQueue().size(), 5);
        QCOMPARE(rig.player.upNextSongs().at(0).uri, youtubeSong(10).uri);
        QCOMPARE(rig.player.upNextSongs().at(3).uri, youtubeSong(13).uri);
        for (const Song &item : rig.player.activeQueue()) {
            QVERIFY(item.isPlayable);
            QVERIFY(item.uri != disliked.uri);
            QVERIFY(item.uri != recent.uri);
        }
        QVERIFY(!rig.takeRadio(QStringLiteral("cur1")));

        // Advance to youtubeSong(11) so 2 playable tracks remain (lowWater == 2).
        rig.player.skipForward();
        rig.finishTrack();
        QVERIFY(!rig.takeRadio(QStringLiteral("cur1")));
        rig.player.skipForward();
        rig.finishTrack();

        const auto second = rig.takeRadio(QStringLiteral("cur1"));
        QVERIFY(second);
        const auto secondReq = QJsonDocument::fromJson(second->argument.toUtf8()).object();
        // Seed must NOT drift to youtubeSong(11); continuation advances from the original seed.
        QCOMPARE(secondReq.value(QStringLiteral("id")).toString(), seed.uri);
        QCOMPARE(secondReq.value(QStringLiteral("continuation")).toString(), QStringLiteral("cur1"));

        second->succeed(radioPage({youtubeSong(10), youtubeSong(14), youtubeSong(15)}, QStringLiteral("cur2")));
        Rig::settle();
        QCOMPARE(rig.player.activeQueue().size(), 7);
        QCOMPARE(rig.player.activeQueue().at(5).uri, youtubeSong(14).uri);
        QCOMPARE(rig.player.activeQueue().at(6).uri, youtubeSong(15).uri);
    }

    void youtubeAutoplayRadioFollowsEmptyPagesAndReseedsOnExhaustion()
    {
        RadioRig rig;
        const Song seed = youtubeSong(0);
        rig.player.playSong(seed);
        rig.finishTrack();
        rig.settings.setYoutubeAutoplay(true);
        Rig::settle();

        const auto first = rig.takeRadio();
        QVERIFY(first);
        first->succeed(radioPage({youtubeSong(1), youtubeSong(2), youtubeSong(3)}, QStringLiteral("c1")));
        Rig::settle();
        QCOMPARE(rig.player.activeQueue().size(), 4);

        // Skip to youtubeSong(1): 2 remaining -> requests c1, which yields 0 usable tracks and continues up to 3 pages.
        rig.player.skipForward();
        rig.finishTrack();
        const auto page1 = rig.takeRadio(QStringLiteral("c1"));
        QVERIFY(page1);
        page1->succeed(radioPage({seed, youtubeSong(1)}, QStringLiteral("c2")));
        Rig::settle();
        const auto page2 = rig.takeRadio(QStringLiteral("c2"));
        QVERIFY(page2);
        page2->succeed(radioPage({youtubeSong(2)}, QStringLiteral("c3")));
        Rig::settle();
        const auto page3 = rig.takeRadio(QStringLiteral("c3"));
        QVERIFY(page3);
        page3->succeed(radioPage({youtubeSong(4), youtubeSong(5)}));
        Rig::settle();
        QCOMPARE(rig.player.activeQueue().size(), 6);
        QCOMPARE(rig.player.activeQueue().at(4).uri, youtubeSong(4).uri);
        QCOMPARE(rig.player.activeQueue().at(5).uri, youtubeSong(5).uri);

        // Advance to youtubeSong(4) (1 remaining). Previous continuation was exhausted, so radio re-seeds from youtubeSong(4).
        rig.player.playFromQueue(rig.player.activeQueue().at(4));
        rig.finishTrack();
        const auto reseeded = rig.takeRadio();
        QVERIFY(reseeded);
        const auto req = QJsonDocument::fromJson(reseeded->argument.toUtf8()).object();
        QCOMPARE(req.value(QStringLiteral("id")).toString(), youtubeSong(4).uri);
        QVERIFY(req.value(QStringLiteral("continuation")).toString().isEmpty());
        reseeded->succeed(radioPage({youtubeSong(6), youtubeSong(7)}, QStringLiteral("fresh1")));
        Rig::settle();
        QCOMPARE(rig.player.activeQueue().size(), 8);
        QCOMPARE(rig.player.activeQueue().last().uri, youtubeSong(7).uri);
    }

    void youtubeAutoplayRadioResetsOnQueueRevisionAndModeSwitch()
    {
        RadioRig rig;
        QList<Song> pool;
        for (int i = 20; i < 24; ++i) {
            Song song = youtubeSong(i);
            song.artists = song.name;
            pool.append(song);
        }
        rig.library.recommendedSongs()->setSongs(pool);

        const Song seed = youtubeSong(0);
        const Song manual = youtubeSong(1);
        rig.player.play(seed, {seed, manual});
        rig.finishTrack();
        rig.settings.setYoutubeAutoplay(true);
        Rig::settle();

        const auto radioFirst = rig.takeRadio();
        QVERIFY(radioFirst);
        radioFirst->succeed(radioPage({youtubeSong(10), youtubeSong(11), youtubeSong(12)}, QStringLiteral("c1")));
        Rig::settle();
        QCOMPARE(rig.player.activeQueue().size(), 5);
        QCOMPARE(rig.player.upNextSongs().first(), manual);

        // Switching to "library" discards unplayed radio suggestions, keeps manual track, and refills from library.
        rig.settings.setYoutubeAutoplayMode(QStringLiteral("library"));
        Rig::settle();
        QVERIFY(!rig.takeRadio());
        QCOMPARE(rig.player.activeQueue().size(), 6);
        QCOMPARE(rig.player.upNextSongs().first(), manual);
        for (int i = 2; i < rig.player.activeQueue().size(); ++i) {
            QVERIFY(rig.player.activeQueue().at(i).uri != youtubeSong(10).uri);
            QVERIFY(rig.player.activeQueue().at(i).uri != youtubeSong(11).uri);
        }

        // Switching back to "radio" discards unplayed library suggestions and starts fresh (no stale continuation).
        rig.settings.setYoutubeAutoplayMode(QStringLiteral("radio"));
        Rig::settle();
        QCOMPARE(rig.player.activeQueue().size(), 2);
        const auto freshRadio = rig.takeRadio();
        QVERIFY(freshRadio);
        QCOMPARE(QJsonDocument::fromJson(freshRadio->argument.toUtf8()).object().value(QStringLiteral("id")).toString(),
                 seed.uri);

        // Playing a different track bumps queueRevision: late radio response is discarded and new seed is requested.
        const Song other = youtubeSong(50);
        rig.player.playSong(other);
        rig.finishTrack();
        freshRadio->succeed(radioPage({youtubeSong(99)}, QStringLiteral("stale")));
        Rig::settle();
        const auto otherRadio = rig.takeRadio();
        QVERIFY(otherRadio);
        QCOMPARE(QJsonDocument::fromJson(otherRadio->argument.toUtf8()).object().value(QStringLiteral("id")).toString(),
                 other.uri);
        QCOMPARE(rig.player.activeQueue().size(), 1);
        QCOMPARE(rig.player.activeQueue().first().uri, other.uri);
    }

    void youtubeAutoplayRadioFallsBackToLibraryOnFailureAndCapsRetries()
    {
        // Part 1: radio failure falls back to the library pool when candidates exist.
        {
            RadioRig rig;
            QList<Song> pool;
            for (int i = 10; i < 14; ++i) {
                Song song = youtubeSong(i);
                song.artists = song.name;
                pool.append(song);
            }
            rig.library.recommendedSongs()->setSongs(pool);
            rig.player.playSong(youtubeSong(0));
            rig.finishTrack();
            rig.settings.setYoutubeAutoplay(true);
            Rig::settle();

            const auto radio = rig.takeRadio();
            QVERIFY(radio);
            radio->fail();
            Rig::settle();
            QCOMPARE(rig.player.activeQueue().size(), 5);
        }

        // Part 2: without library candidates, radio failures are capped at 3 consecutive attempts.
        {
            RadioRig rig;
            rig.settings.setYoutubeAutoplay(true);
            const QList<Song> initial {youtubeSong(0), youtubeSong(1), youtubeSong(2)};
            rig.player.play(initial.first(), initial);
            for (int attempt = 0; attempt < 3; ++attempt) {
                if (attempt) rig.player.skipForward();
                rig.finishTrack();
                const auto radio = rig.takeRadio();
                QVERIFY(radio);
                radio->fail();
                Rig::settle();
                QVERIFY(!rig.takeRadio());
            }
            rig.player.playLast(youtubeSong(4));
            rig.player.skipForward();
            rig.finishTrack();
            QVERIFY(!rig.takeRadio());
        }
    }

    void youtubeAutoplaySnapshotUsesOccurrenceNotUri()
    {
        const Song manual = youtubeSong(1);
        const Song suggested = manual.freshInstance();
        const auto bytes = playbackstate::encode({manual, suggested}, {}, {}, manual, 0, 0, false, 0,
                                                 {suggested.instanceId});
        const auto snapshot = playbackstate::decode(bytes);
        QVERIFY(snapshot);
        QVERIFY(!snapshot->suggestions.contains(snapshot->queue.first().instanceId));
        QVERIFY(snapshot->suggestions.contains(snapshot->queue.last().instanceId));
        QVERIFY(!snapshot->radio);
        const auto radio = playbackstate::decode(playbackstate::encode({manual}, {}, {}, manual,
                                                                        0, 0, false, 0, {}, true));
        QVERIFY(radio && radio->radio);
    }

    void disabledCollectionKeepsThePreviousOrder_data()
    {
        QTest::addColumn<bool>("shuffle");
        QTest::newRow("ordered to shuffle") << false;
        QTest::newRow("shuffled to ordered") << true;
    }

    void disabledCollectionKeepsThePreviousOrder()
    {
        QFETCH(bool, shuffle);
        RadioRig rig;
        const QList<Song> queue {youtubeSong(1), youtubeSong(2), youtubeSong(3)};
        rig.player.play(queue.first(), queue);
        rig.finishTrack();
        if (shuffle) rig.player.toggleShuffle();
        const auto order = rig.player.activeQueue();
        const auto upcoming = rig.player.upNext()->songs();
        const auto revision = rig.player.queueRevision();
        QSignalSpy changes(&rig.player, &PlaybackController::shuffleChanged);
        SongListModel disabled;
        Song station = youtubeSong(4);
        station.isPlayable = false;
        disabled.setSongs({station, station.freshInstance()});
        if (shuffle) rig.player.playInOrder(&disabled);
        else rig.player.shufflePlay(&disabled);
        Rig::settle();
        QVERIFY(changes.isEmpty());
        QCOMPARE(rig.player.isShuffleEnabled(), shuffle);
        QCOMPARE(rig.player.activeQueue(), order);
        QCOMPARE(rig.player.upNext()->songs(), upcoming);
        QCOMPARE(rig.player.queueRevision(), revision);
        QVERIFY(!rig.core.take(QStringLiteral("playTrack")));
        const Song manual = youtubeSong(5);
        rig.player.playLast(manual);
        QCOMPARE(rig.player.currentQueueIndex(), 0);
        QCOMPARE(rig.player.activeQueue().last(), manual);
        QVERIFY(rig.player.isPlaying());
    }

    void aDisabledStationDoesNotReplaceWhatIsPlaying()
    {
        RadioRig rig;
        const Song current = youtubeSong(1);
        Song station = youtubeSong(2);
        station.name = QStringLiteral("MV STATION");
        station.isPlayable = false;
        const Song next = youtubeSong(3);
        const QList<Song> queue {current, station};
        rig.player.play(current, queue);
        rig.finishTrack();
        const auto revision = rig.player.queueRevision();
        rig.player.play(station, queue);
        rig.player.playSong(station);
        rig.player.playFromQueue(station);
        Rig::settle();
        QCOMPARE(rig.player.currentSong(), current);
        QCOMPARE(rig.player.activeQueue(), queue);
        QCOMPARE(rig.player.queueRevision(), revision);
        QVERIFY(!rig.core.take(QStringLiteral("playTrack")));
        QVERIFY(rig.player.isPlaying());
        QVERIFY(!rig.errors.message().isEmpty());

        rig.player.play(station, {station, next});
        rig.finishTrack();
        QCOMPARE(rig.player.currentSong(), next);
        // An ordinary recording with a similar title is not a live stream.
        Song recording = youtubeSong(4);
        recording.name = station.name;
        rig.player.playSong(recording);
        rig.finishTrack();
        QCOMPARE(rig.player.currentSong(), recording);
    }

    void aRadioPassesOverWhatCannotBePlayed()
    {
        RadioRig rig;
        const Song seed = youtubeSong(0);
        rig.library.startRadio(seed);
        const auto initial = rig.takeRadio();
        QVERIFY(initial);
        initial->succeed(radioPage({seed, youtubeSong(1)}, QStringLiteral("next")));
        Rig::settle();
        const auto pending = rig.takeRadio(QStringLiteral("next"));
        QVERIFY(pending);
        // neither of the two there are can be played, and there are more to come
        for (int index = 0; index < 2; ++index) {
            const auto call = rig.core.take(QStringLiteral("playTrack"));
            QVERIFY(call);
            QCOMPARE(call->argument, youtubeSong(index).uri);
            call->fail(QString::fromLatin1(SWIFTIFY_CORE_UNAVAILABLE));
            Rig::settle();
        }
        QVERIFY(!rig.player.isPlaying());
        pending->succeed(radioPage({youtubeSong(2)}));
        Rig::settle();
        const auto call = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(call);
        QCOMPARE(call->argument, youtubeSong(2).uri);
        call->succeed();
        Rig::settle();
        QVERIFY(rig.player.isPlaying());
    }

    void aRadioOutlivesARequestThatFailed()
    {
        RadioRig rig;
        const Song seed = youtubeSong(0);
        rig.library.startRadio(seed);
        const auto initial = rig.takeRadio();
        QVERIFY(initial);
        initial->succeed(radioPage({seed, youtubeSong(1), youtubeSong(2)}, QStringLiteral("next")));
        Rig::settle();
        const auto pending = rig.takeRadio(QStringLiteral("next"));
        QVERIFY(pending);
        pending->fail(QStringLiteral("Could not communicate with YouTube Music."));
        Rig::settle();
        // not at once, but with the next song
        QVERIFY(!rig.takeRadio(QStringLiteral("next")));
        QVERIFY(rig.errors.message().isEmpty());
        rig.player.skipForward();
        Rig::settle();
        const auto again = rig.takeRadio(QStringLiteral("next"));
        QVERIFY(again);
        again->succeed(radioPage({youtubeSong(3)}));
        Rig::settle();
        QCOMPARE(rig.player.activeQueue().last().uri, youtubeSong(3).uri);
    }

    void seekingNeverStartsSound()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(1);
        rig.player.play(queue[0], queue);
        // ignored while the song is still loading
        rig.player.seek(10'000);
        QVERIFY(!rig.core.log.contains(QStringLiteral("seek 10000")));
        rig.finishLoading();
        rig.player.pause();
        rig.core.duration = 200'000;
        rig.player.seek(30'000);
        QVERIFY(rig.core.log.contains(QStringLiteral("seek 30000")));
        QVERIFY(!rig.core.sounding);
        QVERIFY(!rig.player.isPlaying());
    }

    void theEndOfTheQueueStopsAndPlayStartsOver()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(1);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.core.duration = 200'000;
        rig.core.position = 199'500;
        rig.core.endOfTrack = true;
        QTRY_COMPARE_WITH_TIMEOUT(rig.session.status(), QStringLiteral("Finished"), 2000);
        QVERIFY(!rig.player.isPlaying());
        QVERIFY(!rig.core.sounding);

        // scrubbing a finished song stays silent
        rig.player.seek(50'000);
        QVERIFY(!rig.core.sounding);
        // play loads it again from the start
        rig.player.resume();
        QVERIFY(rig.core.take(QStringLiteral("playFile")));
    }

    void editsUpcomingOccurrencesWithoutChangingCurrentOrHistory()
    {
        Rig rig;
        auto queue = makeQueue(5);
        queue[4].uri = queue[2].uri;
        rig.player.play(queue[1], queue);
        rig.finishLoading();

        QVERIFY(!rig.player.canMoveQueuedSong(queue[2], -1));
        QVERIFY(!rig.player.canMoveQueuedSong(queue[4], 1));
        rig.player.moveQueuedSong(queue[4], -1);
        QCOMPARE(rig.player.upNextSongs(), (QList<Song>{queue[2], queue[4], queue[3]}));

        rig.player.removeQueuedSong(queue[0]);
        rig.player.removeQueuedSong(queue[1]);
        rig.player.removeQueuedSong(queue[4]);
        QCOMPARE(rig.player.previouslyPlayedSongs(), (QList<Song>{queue[0]}));
        QCOMPARE(rig.player.currentSong(), queue[1]);
        QCOMPARE(rig.player.upNextSongs(), (QList<Song>{queue[2], queue[3]}));
        QVERIFY(rig.player.isPlaying());
        QVERIFY(!rig.core.take(QStringLiteral("playFile")));
    }

    void shuffleEditsItsVisibleOrderAndRemovesFromBothOrders()
    {
        Rig rig;
        const auto queue = makeQueue(5);
        rig.player.play(queue.first(), queue);
        rig.finishLoading();
        rig.player.toggleShuffle();
        auto expected = rig.player.upNextSongs();
        QCOMPARE(expected.size(), 4);
        const Song moved = expected.last();
        rig.player.moveQueuedSong(moved, -1);
        expected.move(3, 2);
        QCOMPARE(rig.player.upNextSongs(), expected);

        rig.player.toggleShuffle();
        QCOMPARE(rig.player.activeQueue(), queue);
        rig.player.toggleShuffle();
        rig.player.removeQueuedSong(moved);
        QVERIFY(!rig.player.activeQueue().contains(moved));
        rig.player.toggleShuffle();
        auto afterRemoval = queue;
        afterRemoval.removeOne(moved);
        QCOMPARE(rig.player.activeQueue(), afterRemoval);
        QCOMPARE(rig.player.currentSong(), queue.first());
    }

    void youtubeRadioInitialLoadCannotReplaceManualEdits_data()
    {
        QTest::addColumn<int>("where");
        QTest::newRow("play next") << 0;
        QTest::newRow("manual queue") << 1;
        QTest::newRow("play last") << 2;
    }

    void youtubeRadioInitialLoadCannotReplaceManualEdits()
    {
        QFETCH(int, where);
        RadioRig rig;
        const Song current = youtubeSong(1);
        rig.player.play(current, {current, youtubeSong(2)});
        rig.finishTrack();
        rig.library.startRadio(youtubeSong(3));
        const auto initial = rig.takeRadio();
        QVERIFY(initial);
        if (where == 0) rig.player.playNext(youtubeSong(4));
        else if (where == 1) rig.player.addToQueue(youtubeSong(4));
        else rig.player.playLast(youtubeSong(4));
        const auto edited = rig.player.activeQueue();
        QCOMPARE(edited.size(), 3);
        initial->succeed(radioPage({youtubeSong(3)}, QStringLiteral("next")));
        Rig::settle();
        QCOMPARE(rig.player.currentSong(), current);
        QCOMPARE(rig.player.activeQueue(), edited);
        QVERIFY(!rig.player.isRadioQueue());
        QVERIFY(!rig.core.take(QStringLiteral("playTrack")));
        QVERIFY(!rig.takeRadio(QStringLiteral("next")));
    }

    void youtubeRadioInitialLoadCannotUndoSleepAtQueueEnd()
    {
        RadioRig rig;
        const Song current = youtubeSong(1);
        rig.player.playSong(current);
        rig.finishTrack();
        rig.core.duration = 200'000;
        rig.core.position = 199'000;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.durationMs(), 200'000, 2000);
        rig.library.startRadio(youtubeSong(2));
        const auto initial = rig.takeRadio();
        QVERIFY(initial);
        rig.player.startSleepTimerAtSongEnd(QStringLiteral("none"));
        QVERIFY(rig.player.isSleepTimerRunning());
        rig.core.position = 199'800;
        rig.core.endOfTrack = true;
        QTRY_COMPARE_WITH_TIMEOUT(rig.session.status(), QStringLiteral("Finished"), 2000);
        initial->succeed(radioPage({youtubeSong(2)}, QStringLiteral("next")));
        Rig::settle();
        QCOMPARE(rig.player.currentSong(), current);
        QVERIFY(!rig.player.isPlaying());
        QVERIFY(!rig.player.isRadioQueue());
        QVERIFY(!rig.core.take(QStringLiteral("playTrack")));
        QVERIFY(!rig.takeRadio(QStringLiteral("next")));
    }

    void youtubeRadioInitialLoadCannotStartAfterPause()
    {
        RadioRig rig;
        const Song current = makeSong(QStringLiteral("local"));
        rig.player.playSong(current);
        const auto playing = rig.core.take(QStringLiteral("playFile"));
        QVERIFY(playing);
        playing->succeed();
        Rig::settle();
        QVERIFY(rig.player.isPlaying());

        const Song seed = youtubeSong(0);
        rig.library.startRadio(seed);
        const auto initial = rig.takeRadio();
        QVERIFY(initial);
        rig.player.pause();
        initial->succeed(radioPage({seed}, QStringLiteral("next")));
        Rig::settle();

        QCOMPARE(rig.player.activeQueue(), (QList<Song>{current}));
        QCOMPARE(rig.player.currentSong(), current);
        QVERIFY(!rig.core.sounding);
        QVERIFY(!rig.core.take(QStringLiteral("playTrack")));
        QVERIFY(!rig.takeRadio(QStringLiteral("next")));
    }

    void youtubeRadioRefillsBeyondTwoPagesAndKeepsManualQueueItems()
    {
        RadioRig rig;
        QList<Song> first;
        for (int index = 0; index < 8; ++index) first.append(youtubeSong(index));
        rig.library.startRadio(first.first());
        const auto initial = rig.takeRadio();
        QVERIFY(initial);
        initial->succeed(radioPage(first, QStringLiteral("second")));
        Rig::settle();
        QCOMPARE(rig.player.activeQueue().size(), 8);
        QVERIFY(!rig.takeRadio(QStringLiteral("second")));

        rig.player.playFromQueue(rig.player.activeQueue().at(2));
        const auto second = rig.takeRadio(QStringLiteral("second"));
        QVERIFY(second);
        const Song manual = makeSong(QStringLiteral("manual"));
        rig.player.playLast(manual);
        Song unavailable = youtubeSong(8);
        unavailable.isPlayable = false;
        second->succeed(radioPage({first.first(), unavailable, youtubeSong(9), youtubeSong(10)},
                                 QStringLiteral("third")));
        Rig::settle();
        QCOMPARE(rig.player.activeQueue().size(), 11);
        QCOMPARE(rig.player.activeQueue().at(8).uri, manual.uri);
        QCOMPARE(rig.player.activeQueue().at(9).uri, youtubeSong(9).uri);
        QVERIFY(!rig.takeRadio(QStringLiteral("third")));

        rig.player.playFromQueue(rig.player.activeQueue().at(9));
        const auto third = rig.takeRadio(QStringLiteral("third"));
        QVERIFY(third);
        third->succeed(radioPage({youtubeSong(11)}, QStringLiteral("third")));
        Rig::settle();
        QCOMPARE(rig.player.activeQueue().last().uri, youtubeSong(11).uri);
        QVERIFY(!rig.takeRadio(QStringLiteral("third")));
    }

    void youtubeRadioIgnoresAPageAfterSwitchingToAnotherQueue()
    {
        RadioRig rig;
        const Song seed = youtubeSong(0);
        rig.library.startRadio(seed);
        const auto initial = rig.takeRadio();
        QVERIFY(initial);
        initial->succeed(radioPage({seed}, QStringLiteral("second")));
        Rig::settle();
        const auto pending = rig.takeRadio(QStringLiteral("second"));
        QVERIFY(pending);

        const Song replacement = youtubeSong(3);
        rig.player.playSong(replacement);
        pending->succeed(radioPage({youtubeSong(1), youtubeSong(2)}, QStringLiteral("third")));
        Rig::settle();
        QCOMPARE(rig.player.activeQueue().size(), 1);
        QCOMPARE(rig.player.activeQueue().first().uri, replacement.uri);
        QVERIFY(!rig.takeRadio(QStringLiteral("third")));
    }

    void youtubeRadioCanContinueAfterNaturalEnd_data()
    {
        QTest::addColumn<bool>("paused");
        QTest::newRow("natural end") << false;
        QTest::newRow("explicit pause") << true;
    }

    void youtubeRadioCanContinueAfterNaturalEnd()
    {
        QFETCH(bool, paused);
        RadioRig rig;
        const Song seed = youtubeSong(0);
        rig.library.startRadio(seed);
        const auto initial = rig.takeRadio();
        QVERIFY(initial);
        initial->succeed(radioPage({seed}, QStringLiteral("next")));
        Rig::settle();
        const auto pending = rig.takeRadio(QStringLiteral("next"));
        QVERIFY(pending);
        const auto first = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(first);
        first->succeed();
        Rig::settle();

        rig.core.duration = 200'000;
        rig.core.position = 199'500;
        rig.core.endOfTrack = true;
        QTRY_COMPARE_WITH_TIMEOUT(rig.session.status(), QStringLiteral("Finished"), 2000);
        if (paused) rig.player.pause();

        const Song next = youtubeSong(1);
        pending->succeed(radioPage({next}));
        Rig::settle();
        QCOMPARE(rig.player.activeQueue().last().uri, next.uri);
        QCOMPARE(rig.player.currentSong().uri, paused ? seed.uri : next.uri);
        const auto continued = rig.core.take(QStringLiteral("playTrack"));
        if (paused) {
            QVERIFY(!continued);
            QVERIFY(!rig.core.sounding);
        } else {
            QVERIFY(continued);
            QCOMPARE(continued->argument, next.uri);
        }
    }

    void aStaleEndOfTrackDoesNotSkipMidSong()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(2);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.core.duration = 200'000;
        rig.core.position = 60'000;
        rig.core.endOfTrack = true;
        QTest::qWait(400);
        QVERIFY(rig.player.currentSong().isSameInstance(queue[0]));
        QVERIFY(rig.player.isPlaying());
    }

    void aLostDeviceStopsAndRebuildsOnlyOnPlay()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(1);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.core.duration = 200'000;
        rig.core.position = 42'000;
        rig.core.stalled = true;
        QTRY_VERIFY_WITH_TIMEOUT(!rig.player.isPlaying(), 2000);
        QVERIFY(!rig.core.sounding);
        QVERIFY(rig.core.pending.isEmpty() || !rig.core.take(QStringLiteral("restartAudioOutput")));

        rig.player.resume();
        rig.core.take(QStringLiteral("restartAudioOutput"))->succeed();
        rig.settle();
        rig.finishLoading();
        QVERIFY(rig.core.log.contains(QStringLiteral("seek 42000")));
        QVERIFY(rig.player.isPlaying());
    }

    void sleepPausesAPlayingSong()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(1);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.player.prepareForSleep();
        QVERIFY(!rig.player.isPlaying());
        QVERIFY(!rig.core.sounding);
    }

    void sleepWithdrawsAnUnfinishedLoad()
    {
        Rig rig;
        const auto queue = makeQueue(1);
        rig.player.play(queue[0], queue);
        Rig::settle();
        const auto load = rig.core.take(QStringLiteral("playFile"));
        QVERIFY(load);
        QVERIFY(rig.player.isLoading());
        rig.player.prepareForSleep();
        load->succeed();
        Rig::settle();
        QVERIFY(!rig.player.isLoading());
        QVERIFY(!rig.player.isPlaying());
        QVERIFY(!rig.core.sounding);
    }

    void aSongOutsideTheQueuePlaysAlone()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(3);
        const Song stranger = makeSong(QStringLiteral("song4"));
        rig.player.play(stranger, queue);
        QCOMPARE(rig.player.activeQueue().size(), 1);
    }

    void shufflePutsTheCurrentSongFirstAndClearsHistory()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(5);
        rig.player.play(queue[2], queue);
        rig.finishLoading();
        rig.player.skipForward();
        rig.finishLoading();
        QCOMPARE(rig.player.previouslyPlayedSongs().size(), 3);

        rig.player.toggleShuffle();
        QVERIFY(rig.player.activeQueue().first().isSameInstance(queue[3]));
        QCOMPARE(rig.player.activeQueue().size(), 5);
        QVERIFY(rig.player.previouslyPlayedSongs().isEmpty());
    }

    void playInOrderTurnsShuffleOff()
    {
        // Given
        Rig rig;
        const QList<Song> queue = makeQueue(4);
        SongListModel model;
        model.setSongs(queue);
        rig.player.toggleShuffle();

        // When
        rig.player.playInOrder(&model);

        // Then
        QVERIFY(!rig.player.isShuffleEnabled());
        QVERIFY(rig.player.activeQueue().first().isSameInstance(queue[0]));
    }

    void playingFromHistoryTrimsIt()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(4);
        rig.player.toggleShuffle();
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.player.skipForward();
        rig.finishLoading();
        rig.player.skipForward();
        rig.finishLoading();
        const QList<Song> history = rig.player.previouslyPlayedSongs();
        QCOMPARE(history.size(), 2);
        rig.player.playFromQueue(history.first());
        QVERIFY(rig.player.previouslyPlayedSongs().isEmpty() || !rig.player.previouslyPlayedSongs().first().isSameInstance(history.first()));
    }

    void manualQueueDeduplicatesRequestsNotPlaylistOrHistory()
    {
        Rig rig;
        auto list = makeQueue(5);
        list[0].uri = list[2].uri;
        list[4].uri = list[2].uri;
        rig.player.play(list[1], list);
        rig.finishLoading();
        rig.player.playNext(list[2]);
        const auto stale = rig.player.upNext()->at(0);
        QVERIFY(!stale.isSameInstance(list[2]));
        rig.player.addToQueue(list[2]);
        rig.player.playNext(list[3]);
        QCOMPARE(rig.player.manualQueueCount(), 2);
        QCOMPARE(rig.player.upNext()->at(0).uri, list[3].uri);
        QCOMPARE(rig.player.upNext()->at(1).uri, list[2].uri);
        QCOMPARE(rig.player.upNextSongs().mid(2), list.mid(2));
        rig.player.removeQueuedSong(stale);
        rig.player.moveQueuedSongTo(stale, 0);
        QCOMPARE(rig.player.manualQueueCount(), 2);
        const Song moving = rig.player.upNext()->at(1);
        rig.player.moveQueuedSongTo(moving, 0);
        QCOMPARE(rig.player.upNext()->at(0), moving);
        QVERIFY(!rig.player.canMoveQueuedSong(moving, -1));
        QSignalSpy reset(rig.player.upNext(), &QAbstractListModel::modelReset);
        rig.player.clearManualQueue();
        QCOMPARE(reset.size(), 0);
        QCOMPARE(rig.player.activeQueue(), list);
        QCOMPARE(rig.player.currentSong(), list[1]);
        QCOMPARE(rig.player.previouslyPlayedSongs(), list.mid(0, 1));
        QCOMPARE(rig.player.manualQueueCount(), 0);
    }

    void manualQueueCarriesIntoMatchingContextAndShuffle()
    {
        Rig rig;
        const auto list = makeQueue(4);
        rig.player.playSong(makeSong(u"elsewhere"_s));
        rig.finishLoading();
        rig.player.addToQueue(list[1]);
        rig.player.addToQueue(list[2]);
        rig.player.play(list[0], list);
        rig.finishLoading();
        const auto requests = rig.player.upNextSongs().mid(0, 2);
        QCOMPARE(requests.size(), 2);
        QCOMPARE(requests[0].uri, list[1].uri);
        QVERIFY(!requests[0].isSameInstance(list[1]));
        QCOMPARE(rig.player.upNextSongs().mid(2), list.mid(1));
        rig.player.toggleShuffle();
        rig.player.reshuffle();
        QCOMPARE(rig.player.upNextSongs().mid(0, 2), requests);
        rig.player.moveQueuedSong(requests[1], -1);
        rig.player.toggleShuffle();
        QCOMPARE(rig.player.upNextSongs().mid(0, 2), (QList<Song>{requests[1], requests[0]}));
        rig.player.playFromQueue(rig.player.activeQueue().at(4));
        rig.finishLoading();
        QCOMPARE(rig.player.currentSong(), list[2]);
        QCOMPARE(rig.player.upNextSongs(), (QList<Song>{requests[1], requests[0], list[3]}));
        rig.player.skipForward();
        rig.finishLoading();
        QCOMPARE(rig.player.currentSong(), requests[1]);
        QCOMPARE(rig.player.currentQueueIndex(), 3);
        rig.player.clearManualQueue();
        QCOMPARE(rig.player.upNextSongs(), (QList<Song>{list[3]}));
        QCOMPARE(rig.player.currentSong(), requests[1]);
        rig.player.skipForward();
        rig.finishLoading();
        QCOMPARE(rig.player.currentSong(), list[3]);
        rig.player.skipToPreviousSong();
        rig.finishLoading();
        QCOMPARE(rig.player.currentSong(), requests[1]);
    }

    void manualQueueKeepsHistoryReachableAfterShuffleJump()
    {
        Rig rig;
        const auto list = makeQueue(5);
        rig.player.play(list[0], list);
        rig.finishLoading();
        rig.player.toggleShuffle();
        rig.player.addToQueue(makeSong(u"request"_s));
        const auto request = rig.player.upNext()->at(0);
        rig.player.skipForward();
        rig.finishLoading();
        QCOMPARE(rig.player.currentSong(), request);
        const auto target = rig.player.upNext()->at(1);
        rig.player.playFromQueue(target);
        rig.finishLoading();
        rig.player.skipToPreviousSong();
        rig.finishLoading();
        QCOMPARE(rig.player.currentSong(), request);
        QVERIFY(rig.player.currentQueueIndex() >= 0);
        QVERIFY(rig.player.canSkipForward());
        QCOMPARE(rig.player.upcomingSong().value(), rig.player.upNext()->at(0));
        rig.player.skipToPreviousSong();
        rig.finishLoading();
        QCOMPARE(rig.player.currentSong(), list[0]);
    }

    void manualQueueHasThreeDistinctInsertionPositions()
    {
        RadioRig rig;
        const auto first = youtubeSong(0);
        const auto context = youtubeSong(1);
        const auto automatic = youtubeSong(2);
        rig.player.play(first, {first, context});
        rig.finishTrack();
        rig.player.appendQueueTracks(rig.player.queueRevision(), {automatic});
        rig.player.addToQueue(youtubeSong(3));
        rig.player.playLast(youtubeSong(4));
        rig.player.addToQueue(youtubeSong(5));
        rig.player.playNext(youtubeSong(6));
        const auto order = rig.player.upNextSongs();
        QCOMPARE(order.size(), 6);
        int row = 0;
        for (int id : {6, 3, 5, 1, 4, 2}) {
            QCOMPARE(order[row].uri, youtubeSong(id).uri);
            ++row;
        }
        rig.player.clearManualQueue();
        QCOMPARE(rig.player.upNext()->count(), 3);
        QCOMPARE(rig.player.upNext()->at(0), context);
        QCOMPARE(rig.player.upNext()->at(1).uri, youtubeSong(4).uri);
        QCOMPARE(rig.player.upNext()->at(2), automatic);
    }

    void manualQueueSurvivesPausedRestoreWithoutChangingV1()
    {
        QTemporaryDir directory;
        const auto path = directory.filePath(u"queue.ini"_s);
        const auto list = makeQueue(3);
        const auto legacy = playbackstate::encode(list, {}, {}, list[0], 0, 0, false, 0);
        const auto old = playbackstate::decode(legacy);
        QVERIFY(old && old->manual.isEmpty());
        QVERIFY(!legacy.contains("manual"));
        {
            Rig rig(path);
            rig.player.play(list[0], list);
            rig.finishLoading();
            rig.player.addToQueue(list[1]);
            rig.player.addToQueue(list[2]);
            rig.player.toggleShuffle();
            rig.player.skipForward();
            rig.finishLoading();
            rig.core.duration = 200'000;
            rig.player.seek(25'000);
            QTRY_COMPARE(rig.player.positionMs(), 25'000);
        }
        Rig restored(path);
        const auto bytes = restored.settings.value(restored.playbackKey()).toByteArray();
        QCOMPARE(QJsonDocument::fromJson(bytes).object().value(u"version"_s).toInt(), 1);
        QVERIFY(!restored.player.isPlaying());
        QVERIFY(!restored.core.sounding);
        QVERIFY(restored.player.isShuffleEnabled());
        QCOMPARE(restored.player.positionMs(), 25'000);
        QCOMPARE(restored.player.currentSong().uri, list[1].uri);
        QVERIFY(restored.player.isManuallyQueued(restored.player.currentSong()));
        QCOMPARE(restored.player.manualQueueCount(), 1);
        const auto queued = restored.player.upNext()->at(0);
        QCOMPARE(queued.uri, list[2].uri);
        QVERIFY(restored.player.isManuallyQueued(queued));
        restored.player.toggleShuffle();
        restored.player.clearManualQueue();
        QCOMPARE(restored.player.upNext()->count(), 2);
        QCOMPARE(restored.player.upNext()->at(0).uri, list[1].uri);
        QCOMPARE(restored.player.upNext()->at(1).uri, list[2].uri);
        QVERIFY(!restored.player.isManuallyQueued(restored.player.upNext()->at(1)));
    }

    void manualQueueNaturalEndAndOneShotRepeat()
    {
        Rig rig;
        const auto list = makeQueue(2);
        rig.player.play(list[0], list);
        rig.finishLoading();
        auto disabled = makeSong(u"disabled"_s);
        disabled.isPlayable = false;
        rig.player.addToQueue(disabled);
        QCOMPARE(rig.player.manualQueueCount(), 0);
        rig.player.addToQueue(makeSong(u"one"_s));
        rig.player.addToQueue(makeSong(u"two"_s));
        const auto requests = rig.player.upNextSongs();
        auto finish = [&] {
            rig.core.duration = 200'000;
            rig.core.position = 199'500;
            rig.core.endOfTrack = true;
            QTRY_VERIFY_WITH_TIMEOUT(rig.player.isLoading(), 2000);
            rig.finishLoading();
        };
        finish();
        QCOMPARE(rig.player.currentSong(), requests[0]);
        rig.player.cycleRepeatMode();
        rig.player.cycleRepeatMode();
        finish();
        QCOMPARE(rig.player.currentSong(), requests[0]);
        QCOMPARE(rig.player.manualQueueCount(), 1);
        rig.player.cycleRepeatMode();
        rig.player.cycleRepeatMode();
        finish();
        QCOMPARE(rig.player.currentSong(), requests[1]);
        finish();
        QCOMPARE(rig.player.currentSong(), list[1]);
        QCOMPARE(rig.player.manualQueueCount(), 0);
        finish();
        QCOMPARE(rig.player.currentSong(), list[0]);
        QCOMPARE(rig.player.activeQueue(), list);
    }

    void manualQueueLyricsWindowHonoursSleepAndRepeatedRecordings()
    {
        Rig rig;
        auto list = makeQueue(4);
        list[1].isPlayable = false;
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        rig.settings.setLyricsLookahead(2);
        rig.player.play(list[0], list);
        rig.finishLoading();
        rig.core.duration = 200'000;
        rig.core.position = 100'000;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.positionMs(), 100'000, 2000);
        rig.player.addToQueue(list[2]);
        const auto request = rig.player.upNext()->at(0);
        QCOMPARE(rig.player.lyricsWindow(), (QList<Song>{request, list[3]}));
        rig.player.startSleepTimerAfterSongs(3, u"none"_s);
        QCOMPARE(rig.player.sleepTimerDuration(), 500.0);
        QCOMPARE(rig.player.lyricsWindow(), (QList<Song>{request}));
        rig.player.clearManualQueue();
        QCOMPARE(rig.player.lyricsWindow(), (QList<Song>{list[2], list[3]}));
        rig.player.startSleepTimerAtSongEnd(u"none"_s);
        rig.player.playNext(list[3]);
        QVERIFY(rig.player.lyricsWindow().isEmpty());
        rig.core.position = 199'800;
        rig.core.endOfTrack = true;
        QTRY_VERIFY_WITH_TIMEOUT(!rig.player.isSleepTimerRunning(), 2000);
        QVERIFY(!rig.player.isPlaying());
        QCOMPARE(rig.player.currentSong().uri, list[3].uri);
        QVERIFY(rig.player.isManuallyQueued(rig.player.currentSong()));
        QCOMPARE(rig.player.manualQueueCount(), 0);
        QVERIFY(!rig.player.awaitingQueueExtension());
    }

    void manualQueueStillWinsOverALateAutoplayPage()
    {
        RadioRig rig;
        rig.settings.setYoutubeAutoplayMode(QStringLiteral("library"));
        rig.providePlaylists();
        rig.settings.setYoutubeAutoplay(true);
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        rig.settings.setLyricsLookahead(2);
        const auto first = youtubeSong(0);
        rig.player.playSong(first);
        rig.finishTrack();
        const auto page = rig.takePage(u"playlist"_s);
        QVERIFY(page);
        const auto manual = youtubeSong(1);
        rig.player.addToQueue(manual);
        const auto request = rig.player.upNext()->at(0);
        page->succeed(radioPage({manual, youtubeSong(2)}));
        Rig::settle();
        QCOMPARE(rig.player.upNext()->count(), 2);
        QCOMPARE(rig.player.upNext()->at(0), request);
        QCOMPARE(rig.player.upNext()->at(1).uri, youtubeSong(2).uri);
        QCOMPARE(rig.player.lyricsWindow(), rig.player.upNextSongs());
        rig.player.clearManualQueue();
        QCOMPARE(rig.player.upNext()->count(), 1);
        rig.settings.setYoutubeAutoplay(false);
        Rig::settle();
        QVERIFY(!rig.player.canSkipForward());
        QVERIFY(rig.player.lyricsWindow().isEmpty());
        QCOMPARE(rig.player.currentSong(), first);
    }

    void backRestartsAfterThreeSeconds()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(2);
        rig.player.play(queue[1], queue);
        rig.finishLoading();
        rig.core.duration = 200'000;
        rig.core.position = 10'000;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.livePositionMs(), 10'000u, 2000);
        rig.player.skipBackward();
        QVERIFY(rig.core.log.contains(QStringLiteral("seek 0")));
        QVERIFY(rig.player.currentSong().isSameInstance(queue[1]));

        rig.core.position = 1'000;
        rig.player.seek(1'000);
        rig.player.skipBackward();
        QVERIFY(rig.player.currentSong().isSameInstance(queue[0]));
    }

    void abRepeatReturnsToItsStartAndGoesWithTheSong()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(2);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.core.duration = 200'000;
        rig.core.position = 10'000;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.livePositionMs(), 10'000u, 2000);
        rig.player.markLoopPoint();
        QCOMPARE(rig.player.loopStartMs(), 10'000);
        QCOMPARE(rig.player.loopEndMs(), -1);
        QVERIFY(!rig.player.isLoopActive());

        // a second mark too close to the first is a new start
        rig.core.position = 10'200;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.livePositionMs(), 10'200u, 2000);
        rig.player.markLoopPoint();
        QCOMPARE(rig.player.loopStartMs(), 10'200);
        QCOMPARE(rig.player.loopEndMs(), -1);

        rig.core.position = 20'000;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.livePositionMs(), 20'000u, 2000);
        rig.player.markLoopPoint();
        QCOMPARE(rig.player.loopEndMs(), 20'000);
        QVERIFY(rig.player.isLoopActive());

        // reaching the end mark goes back to the start, playing on
        rig.core.log.clear();
        rig.core.position = 20'040;
        QTRY_VERIFY_WITH_TIMEOUT(rig.core.log.contains(QStringLiteral("seek 10200")), 2000);
        QVERIFY(rig.player.isPlaying());
        QVERIFY(rig.player.currentSong().isSameInstance(queue[0]));

        // the third press clears the section, and play runs past the mark
        rig.player.markLoopPoint();
        QVERIFY(!rig.player.isLoopActive());
        QCOMPARE(rig.player.loopStartMs(), -1);
        rig.core.log.clear();
        rig.core.position = 25'000;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.livePositionMs(), 25'000u, 2000);
        QVERIFY(!rig.core.log.contains(QStringLiteral("seek 10200")));

        // an end mark stays clear of the song's end, and the marks go with the song
        rig.player.markLoopPoint();
        rig.core.position = 200'000;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.livePositionMs(), 200'000u, 2000);
        rig.player.markLoopPoint();
        QCOMPARE(rig.player.loopEndMs(), 199'800);
        QSignalSpy cleared(&rig.player, &PlaybackController::loopChanged);
        rig.player.skipForward();
        QVERIFY(rig.player.currentSong().isSameInstance(queue[1]));
        QCOMPARE(rig.player.loopStartMs(), -1);
        QCOMPARE(rig.player.loopEndMs(), -1);
        QCOMPARE(cleared.count(), 1);
    }

    void longSongsStartWhereTheyWereLeft()
    {
        Rig rig;
        QList<Song> queue = makeQueue(3);
        queue[0].durationMs = 40 * 60 * 1000;
        queue[2].durationMs = 40 * 60 * 1000;
        QSignalSpy resumed(&rig.player, &PlaybackController::longSongResumed);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        QCOMPARE(resumed.count(), 0);
        rig.core.duration = 40 * 60 * 1000;
        rig.core.position = 12 * 60 * 1000;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.livePositionMs(), quint32(12 * 60 * 1000), 2000);

        // leaving it keeps the place; a short song keeps none
        rig.player.skipForward();
        rig.finishLoading();
        rig.core.duration = 200'000;
        rig.core.position = 100'000;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.livePositionMs(), 100'000u, 2000);
        rig.core.log.clear();
        rig.player.playFromQueue(queue[0]);
        rig.settle();
        const auto load = rig.core.take(QStringLiteral("playFile"));
        QVERIFY(load);
        load->succeed();
        rig.settle();
        QVERIFY(rig.core.log.contains(QStringLiteral("seek %1").arg(12 * 60 * 1000)));
        QCOMPARE(resumed.count(), 1);
        QCOMPARE(resumed.at(0).at(0).toInt(), 12 * 60 * 1000);
        QVERIFY(rig.settings.value(QStringLiteral("longSongPositions")).toByteArray().size() > 0);
        QVERIFY(!rig.settings.value(QStringLiteral("longSongPositions")).toByteArray().contains("file:"));

        // heard to its end, it starts from the beginning next time
        rig.core.position = 40 * 60 * 1000 - 100;
        rig.core.endOfTrack = true;
        QTRY_VERIFY_WITH_TIMEOUT(!rig.player.currentSong().isSameInstance(queue[0]), 2000);
        QVERIFY(!rig.settings.contains(QStringLiteral("longSongPositions")));

        // switched off, nothing is kept or resumed
        rig.settings.setResumeLongSongs(false);
        rig.finishLoading();
        rig.player.playFromQueue(queue[2]);
        rig.finishLoading();
        rig.core.duration = 40 * 60 * 1000;
        rig.core.position = 5 * 60 * 1000;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.livePositionMs(), quint32(5 * 60 * 1000), 2000);
        rig.player.skipBackward();
        rig.player.skipToPreviousSong();
        rig.settle();
        QVERIFY(!rig.settings.contains(QStringLiteral("longSongPositions")));
        QCOMPARE(resumed.count(), 1);
    }

    void replayGainTakesTheAlbumsValueWhileAWholeAlbumPlaysInOrder()
    {
        Rig rig;
        QList<Song> album = makeQueue(3);
        for (Song &song : album) song.albumName = QStringLiteral("Record");
        const auto lastGain = [&] {
            for (qsizetype index = rig.core.log.size() - 1; index >= 0; --index) {
                if (rig.core.log.at(index).startsWith(QLatin1StringView("replayGain"))) return rig.core.log.at(index);
            }
            return QString();
        };
        rig.player.play(album[0], album);
        rig.finishLoading();
        QCOMPARE(lastGain(), QStringLiteral("replayGain album 0 0"));

        // shuffled, or with a song from elsewhere queued, each track keeps its own
        rig.player.toggleShuffle();
        rig.player.skipForward();
        rig.finishLoading();
        QCOMPARE(lastGain(), QStringLiteral("replayGain track 0 0"));
        rig.player.toggleShuffle();
        rig.player.playLast(makeSong(QStringLiteral("elsewhere")));
        rig.player.skipForward();
        rig.finishLoading();
        QCOMPARE(lastGain(), QStringLiteral("replayGain track 0 0"));

        // a chosen value holds whatever plays, with the pre-amps as set
        rig.settings.setReplayGainMode(QStringLiteral("album"));
        rig.settings.setReplayGainPreampDb(3.5);
        rig.settings.setReplayGainUntaggedDb(-40);
        QCOMPARE(rig.settings.replayGainUntaggedDb(), -15.0);
        rig.player.play(album[1], {album[1]});
        rig.finishLoading();
        QCOMPARE(lastGain(), QStringLiteral("replayGain album 3.5 -15"));
        rig.settings.setReplayGainMode(QStringLiteral("nonsense"));
        QCOMPARE(rig.settings.replayGainMode(), QStringLiteral("auto"));
    }

    void filesAndYoutubeSongsCrossfadeIntoTheNextButNotWithinAnAlbum()
    {
        Rig rig;
        rig.settings.setCrossfadeEnabled(true);
        rig.settings.setCrossfadeDurationSeconds(1);
        QList<Song> queue = makeQueue(2);
        queue.append(youtubeSong(1));
        queue.append(youtubeSong(2));
        queue[3].albumName = queue[2].albumName = QStringLiteral("Record");
        queue[3].artists = queue[2].artists;
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.core.duration = 200'000;

        // a file into a file, over the last second
        rig.core.position = 198'500;
        QTest::qWait(100);
        QVERIFY(!rig.core.take(QStringLiteral("crossfadeFile")));
        rig.core.position = 199'100;
        QTRY_VERIFY_WITH_TIMEOUT(rig.core.log.contains(QStringLiteral("crossfadeFile /music/song1.flac")), 2000);
        rig.core.take(QStringLiteral("crossfadeFile"))->succeed();
        Rig::settle();
        QCOMPARE(rig.player.currentSong().uri, queue[1].uri);
        QCOMPARE(rig.player.crossfadeMs(), 1000);

        // a YouTube Music song starts sooner, for its stream to open
        rig.core.position = 0;
        QTest::qWait(1200);
        rig.core.position = 197'600;
        QTRY_VERIFY_WITH_TIMEOUT(rig.core.log.contains(QStringLiteral("crossfadeTrack ") + queue[2].uri), 2000);
        rig.core.take(QStringLiteral("crossfadeTrack"))->succeed();
        Rig::settle();
        QCOMPARE(rig.player.currentSong().uri, queue[2].uri);

        // the next song is of the same album: it follows on its own
        rig.core.position = 0;
        QTest::qWait(1200);
        rig.core.position = 199'500;
        QTest::qWait(150);
        QVERIFY(!rig.core.take(QStringLiteral("crossfadeTrack")));
        rig.settings.setCrossfadeWithinAlbums(true);
        QTRY_VERIFY_WITH_TIMEOUT(rig.core.log.contains(QStringLiteral("crossfadeTrack ") + queue[3].uri), 2000);
    }

    void automixHearsTheNextFileAheadAndLeavesOutTheQuietAtTheEnd()
    {
        Rig rig;
        rig.settings.setCrossfadeEnabled(true);
        rig.settings.setCrossfadeDurationSeconds(1);
        const QList<Song> queue = makeQueue(3);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.core.duration = 200'000;
        QVERIFY(!rig.core.automix);
        QVERIFY(!rig.core.log.contains(QStringLiteral("prepareFile /music/song1.flac")));
        rig.settings.setAutomix(true);
        QVERIFY(rig.core.automix);
        QVERIFY(rig.core.log.contains(QStringLiteral("prepareFile /music/song1.flac")));

        // the last ten seconds are silent
        rig.core.lastSound = 190'000;
        rig.core.position = 188'500;
        QTest::qWait(100);
        QVERIFY(!rig.core.take(QStringLiteral("crossfadeFile")));
        rig.core.position = 189'100;
        QTRY_VERIFY_WITH_TIMEOUT(rig.core.log.contains(QStringLiteral("crossfadeFile /music/song1.flac")), 2000);
        rig.core.take(QStringLiteral("crossfadeFile"))->succeed();
        Rig::settle();
        // and the one after that is heard in its turn
        QTRY_VERIFY_WITH_TIMEOUT(rig.core.log.contains(QStringLiteral("prepareFile /music/song2.flac")), 3000);
    }

    void seekPreviewNamesTheLineSungThere()
    {
        Rig rig;
        Song song = makeSong(QStringLiteral("sung"));
        song.uri = QUrl::fromLocalFile(rig.directory.filePath(QStringLiteral("sung.flac"))).toString();
        QFile lyrics(rig.directory.filePath(QStringLiteral("sung.lrc")));
        QVERIFY(lyrics.open(QIODevice::WriteOnly));
        lyrics.write("[00:01.00]one  line\n[00:05.00]two\n");
        lyrics.close();
        rig.player.play(song, {song});
        rig.settle();
        QVERIFY(rig.player.lyricsSynchronized());
        QCOMPARE(rig.player.lyricLineTextAt(500), QString());
        QCOMPARE(rig.player.lyricLineTextAt(1'500), QStringLiteral("one line"));
        QCOMPARE(rig.player.lyricLineTextAt(6'000), QStringLiteral("two"));
        // the song's own offset moves the preview with the panel
        rig.player.setLyricsDelayMs(1000);
        QCOMPARE(rig.player.lyricLineTextAt(5'500), QStringLiteral("one line"));
    }

    void theOffsetForEverySongAddsToTheSongsOwn()
    {
        Rig rig;
        Song song = makeSong(QStringLiteral("sung"));
        song.uri = QUrl::fromLocalFile(rig.directory.filePath(QStringLiteral("sung.flac"))).toString();
        QFile lyrics(rig.directory.filePath(QStringLiteral("sung.lrc")));
        QVERIFY(lyrics.open(QIODevice::WriteOnly));
        lyrics.write("[00:01.00]one\n[00:05.00]two\n");
        lyrics.close();
        rig.player.play(song, {song});
        rig.finishLoading();
        rig.core.duration = 200'000;
        rig.core.position = 5'500;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.activeLyricIndex(), 1, 2000);

        QSignalSpy offsets(&rig.player, &PlaybackController::lyricsDelayChanged);
        rig.settings.setLyricsGlobalOffsetMs(700);
        QCOMPARE(offsets.count(), 1);
        QCOMPARE(rig.player.lyricsOffsetMs(), 700);
        QCOMPARE(rig.player.lyricsDelayMs(), 0);
        QCOMPARE(rig.player.activeLyricIndex(), 0);
        QCOMPARE(rig.player.lyricPlayheadMs(), 4'800.0);

        // the song's own offset adds to it, and only the song's is kept with the song
        rig.player.setLyricsDelayMs(-400);
        QCOMPARE(rig.player.lyricsOffsetMs(), 300);
        QCOMPARE(rig.player.activeLyricIndex(), 1);
        rig.player.seekToLyricLine(0);
        QCOMPARE(rig.core.position, 1'300u);

        // it stays within two seconds either way and survives a restart
        rig.settings.setLyricsGlobalOffsetMs(9'000);
        QCOMPARE(rig.settings.lyricsGlobalOffsetMs(), 2'000);
        Settings reread(rig.directory.filePath(QStringLiteral("swiftify.conf")));
        QCOMPARE(reread.lyricsGlobalOffsetMs(), 2'000);
    }

    void muteRemembersTheVolume()
    {
        Rig rig;
        rig.player.setVolume(0.4);
        rig.player.toggleMute();
        QCOMPARE(rig.player.volume(), 0.0);
        QCOMPARE(rig.core.volumeValue, 0.0f);
        rig.player.toggleMute();
        QCOMPARE(rig.player.volume(), 0.4);
        QCOMPARE(rig.settings.value(QStringLiteral("playerVolume")).toDouble(), 0.4);
    }

    void theSleepTimerPausesAndRestoresTheVolume()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(1);
        rig.player.setVolume(0.8);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.player.startSleepTimer(1, QStringLiteral("entire"));
        QVERIFY(rig.player.isSleepTimerRunning());
        QVERIFY(rig.player.isVolumeManagedBySleepTimer());
        QTRY_VERIFY_WITH_TIMEOUT(!rig.player.isSleepTimerRunning(), 3000);
        QVERIFY(!rig.player.isPlaying());
        QCOMPARE(rig.player.volume(), 0.8);
    }

    void theSongEndTimerCuesTheNextSongPausedAndRestoresTheVolume()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(3);
        rig.player.setVolume(0.8);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.core.duration = 200'000;
        rig.core.position = 50'000;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.durationMs(), 200'000, 2000);
        rig.player.startSleepTimerAtSongEnd(QStringLiteral("finalSeconds"));
        QVERIFY(rig.player.isSleepTimerRunning());
        QVERIFY(rig.player.isSleepTimerAtSongEnd());
        QCOMPARE(rig.player.sleepTimerDuration(), 150.0);
        QTest::qWait(300);
        QCOMPARE(rig.player.volume(), 0.8);
        // the deadline follows the position to where the song ends, and the
        // last seconds fade
        rig.core.position = 192'000;
        QTRY_VERIFY_WITH_TIMEOUT(QDateTime::currentDateTimeUtc().msecsTo(rig.player.sleepTimerDeadline()) <= 8'000, 2000);
        const qint64 left = QDateTime::currentDateTimeUtc().msecsTo(rig.player.sleepTimerDeadline());
        QVERIFY2(left > 6'000, qPrintable(QString::number(left)));
        QTRY_VERIFY_WITH_TIMEOUT(rig.player.volume() < 0.8, 2000);
        // a pause holds the end back rather than letting the timer run out
        rig.player.pause();
        QTest::qWait(1200);
        QVERIFY(rig.player.isSleepTimerRunning());
        QVERIFY(QDateTime::currentDateTimeUtc().msecsTo(rig.player.sleepTimerDeadline()) > 6'000);
        rig.player.resume();
        QTRY_VERIFY(rig.player.isPlaying());

        rig.core.position = 199'800;
        rig.core.endOfTrack = true;
        QTRY_VERIFY_WITH_TIMEOUT(!rig.player.isSleepTimerRunning(), 2000);
        QVERIFY(!rig.player.isPlaying());
        QVERIFY(rig.player.currentSong().isSameInstance(queue[1]));
        QCOMPARE(rig.player.volume(), 0.8);
        // play starts the cued song from its beginning
        while (rig.core.take(QStringLiteral("playFile"))) {
        }
        rig.player.resume();
        const auto load = rig.core.take(QStringLiteral("playFile"));
        QVERIFY(load);
        QCOMPARE(load->argument, QUrl(queue[1].uri).toLocalFile());
    }

    void theSongCountTimerStopsAfterThatManySongsHaveEnded()
    {
        Rig rig;
        QList<Song> queue = makeQueue(5);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.core.duration = 200'000;
        rig.core.position = 150'000;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.durationMs(), 200'000, 2000);
        rig.player.startSleepTimerAfterSongs(3, QStringLiteral("none"));
        QVERIFY(rig.player.isSleepTimerAtSongEnd());
        QCOMPARE(rig.player.sleepTimerSongsLeft(), 3);
        // what is left of this one, then the two after it
        QCOMPARE(rig.player.sleepTimerDuration(), 450.0);

        // a shorter song queued in place of one moves the end with it
        queue[2].durationMs = 60'000;
        rig.player.removeQueuedSong(queue[1]);
        rig.player.removeQueuedSong(queue[2]);
        rig.player.playNext(queue[2]);
        const qint64 left = QDateTime::currentDateTimeUtc().msecsTo(rig.player.sleepTimerDeadline());
        QVERIFY2(left > 300'000 && left <= 310'000, qPrintable(QString::number(left)));

        // each song heard to its end counts, and the queue goes on playing
        rig.core.position = 199'800;
        rig.core.endOfTrack = true;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.currentSong().uri, queue[2].uri, 2000);
        rig.finishLoading();
        QCOMPARE(rig.player.sleepTimerSongsLeft(), 2);
        QVERIFY(rig.player.isSleepTimerRunning());
        QVERIFY(rig.player.isPlaying());
        rig.core.position = 199'800;
        rig.core.endOfTrack = true;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.currentSong().uri, queue[3].uri, 2000);
        rig.finishLoading();
        QCOMPARE(rig.player.sleepTimerSongsLeft(), 1);
        QVERIFY(rig.player.isSleepTimerAtSongEnd());

        // the last one ends, and the next is cued paused as the song-end timer does
        rig.core.position = 199'800;
        rig.core.endOfTrack = true;
        QTRY_VERIFY_WITH_TIMEOUT(!rig.player.isSleepTimerRunning(), 2000);
        QVERIFY(!rig.player.isPlaying());
        QCOMPARE(rig.player.currentSong().uri, queue[4].uri);
        QCOMPARE(rig.player.sleepTimerSongsLeft(), 0);
    }

    void theSongCountTimerEndsWithTheQueue()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(2);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.core.duration = 200'000;
        rig.core.position = 100'000;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.durationMs(), 200'000, 2000);
        rig.player.startSleepTimerAfterSongs(5, QStringLiteral("none"));
        // only one song follows, so the wait is what the queue holds
        QCOMPARE(rig.player.sleepTimerDuration(), 300.0);
        rig.core.position = 199'800;
        rig.core.endOfTrack = true;
        QTRY_VERIFY_WITH_TIMEOUT(rig.player.currentSong().isSameInstance(queue[1]), 2000);
        rig.finishLoading();
        QCOMPARE(rig.player.sleepTimerSongsLeft(), 4);
        rig.core.position = 199'800;
        rig.core.endOfTrack = true;
        QTRY_COMPARE_WITH_TIMEOUT(rig.session.status(), QStringLiteral("Finished"), 2000);
        QVERIFY(!rig.player.isSleepTimerRunning());
        QVERIFY(!rig.player.isPlaying());
        // nothing to count, nothing to start
        rig.player.startSleepTimerAfterSongs(0, QStringLiteral("none"));
        QVERIFY(!rig.player.isSleepTimerRunning());
    }

    void theSongEndTimerStopsARepeatedSong()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(2);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.player.cycleRepeatMode();
        rig.player.cycleRepeatMode();
        QCOMPARE(rig.player.repeatMode(), PlaybackController::RepeatMode::One);
        rig.core.duration = 200'000;
        rig.core.position = 199'000;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.durationMs(), 200'000, 2000);
        rig.player.startSleepTimerAtSongEnd(QStringLiteral("none"));
        rig.core.position = 199'800;
        rig.core.endOfTrack = true;
        QTRY_COMPARE_WITH_TIMEOUT(rig.session.status(), QStringLiteral("Finished"), 2000);
        QVERIFY(!rig.player.isSleepTimerRunning());
        QVERIFY(!rig.player.isPlaying());
        QVERIFY(rig.player.currentSong().isSameInstance(queue[0]));
    }

    void cancellingTheSleepTimerRestoresTheVolume()
    {
        Rig rig;
        rig.player.setVolume(0.6);
        rig.player.startSleepTimer(60, QStringLiteral("entire"));
        QTest::qWait(300);
        QVERIFY(rig.player.volume() < 0.6);
        rig.player.cancelSleepTimer();
        QCOMPARE(rig.player.volume(), 0.6);
    }

    void sleepFadeLevels()
    {
        QCOMPARE(sleepFadeLevel(SleepFade::None, 1, 60), 1.0);
        QCOMPARE(sleepFadeLevel(SleepFade::FinalSeconds, 20, 60), 1.0);
        QCOMPARE(sleepFadeLevel(SleepFade::FinalSeconds, 5, 60), 0.5);
        QCOMPARE(sleepFadeLevel(SleepFade::FinalSeconds, 2, 4), 0.5);
        QCOMPARE(sleepFadeLevel(SleepFade::Entire, 30, 60), 0.5);
        QCOMPARE(sleepFadeLevel(SleepFade::Entire, 0, 60), 0.0);
    }

    void enhancedLrcPreservesTextAndWordBoundaries()
    {
        const auto lyrics = Lyrics::fromLrc(QStringLiteral(
            "[offset:+100]\n[00:01.00][00:04.00]<00:01.00>Hello <00:01.50>& <00:02.00>world<00:02.50>"));
        QVERIFY(lyrics.has_value());
        QCOMPARE(lyrics->lines.size(), 2);
        QCOMPARE(lyrics->lines[0].words, QStringLiteral("Hello & world"));
        QCOMPARE(lyrics->lines[0].startTimeMs, 900u);
        QCOMPARE(lyrics->lines[0].endTimeMs, 2400u);
        QCOMPARE(lyrics->wordIndex(0, 1550), 1);
        QCOMPARE(lyrics->wordIndex(0, 2700), -1);
        QCOMPARE(lyrics->lines[1].timings[2].startTimeMs, 4900u);

        LyricsModel model;
        model.setLines(lyrics->lines);
        QCOMPARE(model.data(model.index(0), LyricsModel::WordsRole).toString(), QStringLiteral("Hello & world"));
    }

    void ttmlUsesRelativeWordTimesAndRoundTripsLocalEdits()
    {
        const QString source = QStringLiteral(
            "<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div begin=\"1s\">"
            "<p begin=\"500ms\" dur=\"3s\"><span begin=\"0s\" end=\"500ms\">歌</span> "
            "<span begin=\"1s\" end=\"2s\">う</span></p>"
            "</div></body></tt>");
        auto lyrics = Lyrics::fromTtml(source);
        QVERIFY(lyrics.has_value());
        QCOMPARE(lyrics->lines[0].startTimeMs, 1500u);
        QCOMPARE(lyrics->lines[0].timings[1].startTimeMs, 2500u);
        QCOMPARE(lyrics->wordIndex(0, 2000), -1);
        lyrics->lines[0] = LyricsEditor::begunAt(lyrics->lines[0], 3000);
        const auto edited = Lyrics::fromTtml(QString::fromUtf8(lyrics->toTtml()));
        QVERIFY(edited.has_value());
        QCOMPARE(edited->lines[0].words, QStringLiteral("歌 う"));
        QCOMPARE(edited->lines[0].timings[1].endTimeMs, 5000u);
        QCOMPARE(edited->wordIndex(0, 4100), 1);
        QVERIFY(!Lyrics::fromTtml(QStringLiteral("<!DOCTYPE tt><tt><body><p>Bad</p></body></tt>")));
    }

    void ttmlKeepsBackingVocalsAndDuetSingersApartFromTheLead()
    {
        // Apple's word-timed lyrics, and Swiftify's LyricsPlus conversion,
        // put a backing vocal inside the lead's line and name each singer.
        const auto lyrics = Lyrics::fromTtml(QStringLiteral(
            "<tt xmlns=\"http://www.w3.org/ns/ttml\" xmlns:ttm=\"http://www.w3.org/ns/ttml#metadata\">"
            "<head><metadata><ttm:agent type=\"person\" xml:id=\"v1\"/><ttm:agent type=\"person\" xml:id=\"v2\"/>"
            "<ttm:agent type=\"group\" xml:id=\"v1000\"/></metadata></head><body><div>"
            "<p begin=\"153154ms\" end=\"156038ms\" ttm:agent=\"v1\"><span begin=\"0ms\" end=\"195ms\">Move</span> "
            "<span begin=\"195ms\" end=\"331ms\">it</span> <span begin=\"1688ms\" end=\"2168ms\">oh</span> "
            "<span ttm:role=\"x-bg\"><span begin=\"751ms\" end=\"1063ms\">(Move</span> "
            "<span begin=\"1063ms\" end=\"1202ms\">it</span> <span begin=\"2245ms\" end=\"2884ms\">oh)</span></span></p>"
            "<p begin=\"157000ms\" end=\"158000ms\" ttm:agent=\"v2\"><span begin=\"0ms\" end=\"500ms\">Answer</span></p>"
            "<p begin=\"159000ms\" end=\"160000ms\" ttm:agent=\"v1000\">Together</p>"
            "<p begin=\"161000ms\" end=\"162000ms\"><span ttm:role=\"x-bg\">"
            "<span begin=\"0ms\" end=\"400ms\">(Ooh)</span></span></p>"
            "</div></body></tt>"));
        QVERIFY(lyrics && lyrics->synchronized);
        QCOMPARE(lyrics->lines.size(), 4);
        const auto &first = lyrics->lines[0];
        QCOMPARE(first.words, QStringLiteral("Move it oh"));
        // the echo overlaps the lead, yet both keep every word's timing
        QCOMPARE(first.timings.size(), 3);
        QCOMPARE(first.background, QStringLiteral("Move it oh"));
        QCOMPARE(first.backgroundTimings.size(), 3);
        QCOMPARE(first.backgroundTimings[0].startTimeMs, 153905u);
        QCOMPARE(first.backgroundTimings[0].offset, 0);
        QCOMPARE(first.backgroundTimings[0].length, 4);
        QCOMPARE(first.backgroundTimings[2].offset, 8);
        QCOMPARE(first.backgroundTimings[2].length, 2);
        QCOMPARE(first.backgroundTimings[2].endTimeMs, 156038u);
        QVERIFY(!first.alternate);
        QVERIFY(lyrics->lines[1].alternate);
        QVERIFY(!lyrics->lines[2].alternate);
        // a line of nothing but a backing vocal is shown as the line
        QCOMPARE(lyrics->lines[3].words, QStringLiteral("Ooh"));
        QVERIFY(lyrics->lines[3].background.isEmpty());
        QCOMPARE(lyrics->lines[3].timings.size(), 1);
        QCOMPARE(lyrics->wordIndex(0, 153400), 1);
        QCOMPARE(lyrics->wordIndex(0, 154000), -1);

        LyricsModel model;
        model.setLines(lyrics->lines);
        QCOMPARE(model.data(model.index(0), LyricsModel::BackgroundRole).toString(), QStringLiteral("Move it oh"));
        QVERIFY(model.data(model.index(0), LyricsModel::HasBackgroundTimingsRole).toBool());
        QVERIFY(model.data(model.index(1), LyricsModel::AlternateRole).toBool());
        QVERIFY(!model.data(model.index(2), LyricsModel::HasBackgroundTimingsRole).toBool());

        // an edited sidecar keeps the backing vocal and the duet
        auto edited = *lyrics;
        edited.lines[0] = LyricsEditor::begunAt(first, 153654);
        const auto saved = Lyrics::fromTtml(QString::fromUtf8(edited.toTtml()));
        QVERIFY(saved.has_value());
        QCOMPARE(saved->lines[0].background, QStringLiteral("Move it oh"));
        QCOMPARE(saved->lines[0].backgroundTimings[0].startTimeMs, 154405u);
        QCOMPARE(saved->lines[0].timings[2].startTimeMs, 155342u);
        QVERIFY(saved->lines[1].alternate);
        QVERIFY(!saved->lines[2].alternate);
    }

    void ttmlWithoutDeclaredSingersLetsTheFirstNamedOneLead()
    {
        const auto lyrics = Lyrics::fromTtml(QStringLiteral(
            "<tt xmlns=\"http://www.w3.org/ns/ttml\" xmlns:ttm=\"http://www.w3.org/ns/ttml#metadata\"><body>"
            "<div ttm:agent=\"v2\"><p begin=\"1s\" end=\"2s\">first</p></div>"
            "<div><p begin=\"3s\" end=\"4s\" ttm:agent=\"v1\">second</p>"
            "<p begin=\"5s\" end=\"6s\">third (with parentheses) inside</p>"
            "<p begin=\"7s\" end=\"8s\">lead <span ttm:role=\"x-bg\">(one) and (two)</span></p></div>"
            "</body></tt>"));
        QVERIFY(lyrics && lyrics->synchronized);
        QVERIFY(!lyrics->lines[0].alternate);
        QVERIFY(lyrics->lines[1].alternate);
        QVERIFY(!lyrics->lines[2].alternate);
        QCOMPARE(lyrics->lines[2].words, QStringLiteral("third (with parentheses) inside"));
        // only parentheses wrapping the whole backing vocal are dropped
        QCOMPARE(lyrics->lines[3].background, QStringLiteral("(one) and (two)"));
    }

    void appleTtmlUsesTrackRelativeWordTimes()
    {
        const auto lyrics = Lyrics::fromTtml(QStringLiteral(
            "<tt xmlns=\"http://www.w3.org/ns/ttml\" xmlns:itunes=\"http://music.apple.com/lyric-ttml-internal\">"
            "<body><div><p begin=\"0:04.500\" end=\"0:06.500\">"
            "<span begin=\"0:05.000\" end=\"0:05.750\">声</span>"
            "</p></div></body></tt>"));
        QVERIFY(lyrics.has_value());
        QCOMPARE(lyrics->lines[0].timings[0].startTimeMs, 5000u);
    }

    void nestedTtmlUsesMediaTimeFramesAndTicks()
    {
        const auto lyrics = Lyrics::fromTtml(QStringLiteral(
            "<tt xmlns=\"http://www.w3.org/ns/ttml\" xmlns:ttp=\"http://www.w3.org/ns/ttml#parameter\""
            " ttp:frameRate=\"25\" ttp:tickRate=\"1000\">"
            "<body begin=\"100t\"><div begin=\"1s\"><p begin=\"00:00:00:10\" dur=\"2s\">"
            "<span begin=\"250ms\" dur=\"50f\">"
            "<span begin=\"100t\" dur=\"250ms\">母</span><br/>"
            "<span begin=\"500t\" end=\"1s\">Hello</span></span></p></div></body></tt>"));
        QVERIFY(lyrics && lyrics->synchronized);
        const auto &line = lyrics->lines.first();
        QCOMPARE(line.words, QStringLiteral("母\nHello"));
        QCOMPARE(line.startTimeMs, 1500u);
        QCOMPARE(line.endTimeMs, 3500u);
        QVERIFY(line.hasKnownEnd);
        QCOMPARE(line.timings.size(), 2);
        QCOMPARE(line.timings.first().startTimeMs, 1850u);
        QCOMPARE(line.timings.first().endTimeMs, 2100u);
        QCOMPARE(line.timings.last().startTimeMs, 2250u);
        QCOMPARE(line.timings.last().endTimeMs, 2750u);
        QCOMPARE(line.timings.last().offset, 2);
    }

    void collapsedTimestampsPreserveLyricsButNeverActivateTheLastLine()
    {
        const auto ttml = QStringLiteral(
            "<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div>"
            "<p begin=\"0ms\" dur=\"100ms\">first</p>"
            "<p begin=\"0ms\" dur=\"100ms\">second</p>"
            "<p begin=\"0ms\" dur=\"100ms\">last</p></div></body></tt>");
        const QJsonDocument response(QJsonObject{{QStringLiteral("provider"), QStringLiteral("LyricsPlus")},
                                                 {QStringLiteral("syncedLyrics"), ttml}});
        const auto lyrics = Lyrics::fromLrclib(response.toJson(), 200'000);
        QVERIFY(lyrics);
        QVERIFY(!lyrics->synchronized);
        QCOMPARE(lyrics->lines.size(), 3);
        QCOMPARE(lyrics->lines.last().words, QStringLiteral("last"));
        QCOMPARE(lyrics->lineIndex(0), -1);
        QCOMPARE(lyrics->lineIndex(120'000), -1);

        const auto lrc = Lyrics::fromLrc(QStringLiteral("[00:00]first\n[00:00]last"));
        QVERIFY(lrc && !lrc->synchronized);
        QCOMPARE(lrc->lineIndex(0), -1);
        const auto simultaneous = Lyrics::fromLrc(QStringLiteral("[00:01]first\n[00:01]backing\n[00:02]last"));
        QVERIFY(simultaneous && simultaneous->synchronized);
        QCOMPARE(simultaneous->lineIndex(1000), 0);
        QCOMPARE(simultaneous->lineIndex(2000), 2);
    }

    void lyricBoundariesAreFoundAhead()
    {
        auto lyrics = Lyrics::fromLrc(QStringLiteral("[00:01]first\n[00:02]second"));
        QVERIFY(lyrics && lyrics->synchronized);
        QCOMPARE(lyrics->nextChange(-1, 0), 1000);
        QCOMPARE(lyrics->nextChange(0, 1000), 2000);
        QCOMPARE(lyrics->nextChange(1, 2000), -1);
        // a line's words, and a line timed to run on over the next
        lyrics->lines[0].timings = {{1000, 1200, 0, 2}, {1300, 1500, 3, 2}};
        lyrics->lines[0].hasKnownEnd = true;
        lyrics->lines[0].endTimeMs = 2800;
        QCOMPARE(lyrics->nextChange(0, 1000), 1200);
        QCOMPARE(lyrics->nextChange(0, 1250), 1300);
        QCOMPARE(lyrics->nextChange(0, 1500), 2000);
        QCOMPARE(lyrics->nextChange(1, 2000), 2800);
        // every answer is where lineIndex, sungLines or wordIndex next changes
        const auto state = [&](qint64 ms) {
            const int row = lyrics->lineIndex(ms);
            return std::tuple{row, lyrics->sungLines(row, ms), lyrics->wordIndex(row, ms)};
        };
        for (qint64 at = 0; at < 3000;) {
            const qint64 next = lyrics->nextChange(lyrics->lineIndex(at), at);
            const qint64 until = next < 0 ? 3000 : next;
            for (qint64 ms = at + 1; ms < until; ++ms) QVERIFY(state(ms) == state(at));
            if (next >= 0) QVERIFY(state(next) != state(at));
            at = until;
        }

        lyrics->lines[0].timings = {{1000, 1600, 0, 2}, {1200, 1800, 3, 2}};
        QCOMPARE(lyrics->nextChange(0, 1300), 1800);
    }

    void recomputingRestsDoesNotSerializeGuessedLineEnds()
    {
        auto lyrics = Lyrics::fromLrc(QStringLiteral("[00:01]short\n[00:20]next"));
        QVERIFY(lyrics);
        lyrics->markRests(30'000);
        QVERIFY(lyrics->lines.at(1).rest);
        QVERIFY(!lyrics->lines.first().hasKnownEnd);
        const auto original = lyrics->toTtml();

        // Preload, actual playback and duration updates may all mark the same lyrics.
        lyrics->markRests(30'000);
        QCOMPARE(lyrics->toTtml(), original);
        lyrics->markRests(29'800);
        QVERIFY(!lyrics->lines.first().hasKnownEnd);
        QCOMPARE(lyrics->lines.last().endTimeMs, 29'800u);
        QCOMPARE(lyrics->toTtml(), original);

        // An explicit instrumental break from the lyric provider does set the end.
        auto withCue = Lyrics::fromLrc(QStringLiteral("[00:01]short\n[00:04]♪\n[00:20]next"));
        QVERIFY(withCue);
        withCue->markRests(30'000);
        withCue->markRests(30'000);
        QVERIFY(withCue->lines.first().hasKnownEnd);
        QCOMPARE(withCue->lines.first().endTimeMs, 4000u);

        // Synthetic +5000 ms end on a final line near track end is clamped to durationMs.
        auto nearEnd = Lyrics::fromLrc(QStringLiteral("[00:01]first\n[00:06]final"));
        QVERIFY(nearEnd);
        QCOMPARE(nearEnd->lines.last().endTimeMs, 11'000u);
        nearEnd->markRests(8'000);
        QCOMPARE(nearEnd->lines.last().endTimeMs, 8'000u);
        QVERIFY(!nearEnd->lines.last().hasKnownEnd);
    }

    void simultaneousCuesShareOneGapWithoutLosingTextOrder()
    {
        Lyrics lyrics;
        lyrics.synchronized = true;
        for (quint32 i = 0; i < 128; ++i) {
            LyricLine line;
            line.words = QString::number(i);
            line.startTimeMs = 1000;
            line.endTimeMs = 2000 + i;
            line.hasKnownEnd = true;
            lyrics.lines.append(line);
        }
        lyrics.lines.append({10'000, 12'000, QStringLiteral("tail"), {}, true});
        lyrics.markRests(12'000);
        QCOMPARE(lyrics.lines.size(), 130);
        for (int i = 0; i < 128; ++i) QCOMPARE(lyrics.lines.at(i).words, QString::number(i));
        const auto &rest = lyrics.lines.at(128);
        QVERIFY(rest.rest);
        QCOMPARE(rest.startTimeMs, 2127u);
        QCOMPARE(rest.endTimeMs, 10'000u);
        QCOMPARE(lyrics.lines.last().words, QStringLiteral("tail"));
    }

    void restsAreWhereNothingIsSung()
    {
        const auto rests = [](const Lyrics &lyrics) {
            QList<std::pair<quint32, quint32>> found;
            for (const auto &line : lyrics.lines) {
                if (line.rest) found.append({line.startTimeMs, line.endTimeMs});
            }
            return found;
        };
        auto lyrics = Lyrics::fromTtml(QStringLiteral(
            "<tt><body><div>"
            "<p begin=\"5s\" end=\"7s\">one</p>"
            "<p begin=\"12s\" end=\"14s\">two</p>"
            "<p begin=\"16s\">three</p>"
            "<p begin=\"23s\" end=\"26s\">♪</p>"
            "<p begin=\"31s\" end=\"33s\">four</p>"
            "</div></body></tt>"));
        QVERIFY(lyrics);
        lyrics->markRests(45'000);
        using Rests = QList<std::pair<quint32, quint32>>;
        const Rests expected{{0, 5000}, {7000, 12'000}, {23'000, 31'000}, {33'000, 45'000}};
        QCOMPARE(rests(*lyrics), expected);
        QCOMPARE(lyrics->lines.size(), 8);
        QCOMPARE(lyrics->lines.at(lyrics->lineIndex(15'000)).words, QStringLiteral("two"));
        // doing it again changes nothing
        lyrics->markRests(45'000);
        QCOMPARE(rests(*lyrics), expected);
        // and they aren't written out with the lyrics, being worked out anew
        auto again = Lyrics::fromTtml(QString::fromUtf8(lyrics->toTtml()));
        QVERIFY(again);
        QCOMPARE(again->lines.size(), 4);
        again->markRests(45'000);
        QCOMPARE(rests(*again), expected);

        // lyrics that don't say when their lines end have them too
        auto lrc = Lyrics::fromLrc(QStringLiteral(
            "[00:10.00]きみのこえがきこえる\n[00:13.00]とおいそらのむこうで\n[00:16.00]あしたをまっている\n"
            "[00:19.00]もういちどだけ\n[00:22.00]きみにあいたい\n[00:50.00]きみのこえがきこえる\n[00:53.00]とおいそらのむこうで\n"));
        QVERIFY(lrc);
        lrc->markRests(90'000);
        auto found = rests(*lrc);
        QCOMPARE(found.size(), 3);
        QCOMPARE(found.at(0), (std::pair<quint32, quint32>{0, 10'000}));
        QVERIFY2(found.at(1).first > 24'000 && found.at(1).first < 30'000, qPrintable(QString::number(found.at(1).first)));
        QCOMPARE(found.at(1).second, 50'000u);
        QVERIFY(found.at(2).first > 55'000 && found.at(2).second == 90'000);

        // a pause too short to be one isn't, even where the lyrics say so; nor
        // is a slow song full of them; nor, perhaps, what has no lyrics
        auto brief = Lyrics::fromLrc(QStringLiteral(
            "[00:01.00]one two three\n[00:03.00]\n[00:05.00]four five six\n[00:07.00]♪\n[00:09.00]seven eight nine\n[00:11.00]"));
        QVERIFY(brief);
        brief->markRests(0);
        QCOMPARE(rests(*brief), Rests{});
        QCOMPARE(brief->lines.size(), 3);
        auto slow = Lyrics::fromLrc(QStringLiteral(
            "[00:01.00]so long ago\n[00:09.00]so far away\n[00:17.00]the sea is calm\n[00:25.00]the night is long\n"
            "[00:33.00]and I am here\n[00:41.00]with only you\n"));
        QVERIFY(slow);
        slow->markRests(48'000);
        QCOMPARE(rests(*slow), Rests{});
        slow->markRests(400'000);
        QCOMPARE(rests(*slow), Rests{});
    }

    void aProvidersNameForAnInterludeIsNotSung()
    {
        // as words of the song they would be highlighted, and end no line
        auto lyrics = Lyrics::fromLrc(QStringLiteral(
            "[00:00.00](Intro)\n[00:08.00]one two\n[00:10.00]three four\n[00:12.00]【間奏】\n[00:30.00]five six\n"
            "[00:32.00]music is here\n[00:34.00]- Guitar Solo -\n[00:50.00]intro to you\n[00:52.00][Instrumental]\n"));
        QVERIFY(lyrics);
        lyrics->markRests(70'000);
        QList<std::pair<quint32, quint32>> found;
        QStringList sung;
        for (const auto &line : lyrics->lines) {
            if (line.rest) found.append({line.startTimeMs, line.endTimeMs});
            else sung.append(line.words);
        }
        QCOMPARE(sung, (QStringList {u"one two"_s, u"three four"_s, u"five six"_s, u"music is here"_s, u"intro to you"_s}));
        QCOMPARE(found, (QList<std::pair<quint32, quint32>> {{0, 8000}, {12'000, 30'000}, {34'000, 50'000}, {52'000, 70'000}}));
    }

    void aLineSungAgainTakesAsLongAsBefore()
    {
        // held far longer than its syllables would tell
        auto lyrics = Lyrics::fromLrc(QStringLiteral(
            "[00:10.00]one two three four\n[00:12.00]five six seven eight\n[00:14.00]ah\n[00:23.00]one two three four\n"
            "[00:25.00]five six seven eight\n[00:27.00]nine ten eleven\n[00:29.00]Ah\n[01:00.00]one two three four\n"));
        QVERIFY(lyrics);
        lyrics->markRests(63'000);
        const auto rest = std::ranges::find_if(lyrics->lines, [](const auto &line) { return line.rest && line.startTimeMs > 20'000; });
        QVERIFY(rest != lyrics->lines.end());
        QCOMPARE(rest->startTimeMs, 38'000u);
        QCOMPARE(rest->endTimeMs, 60'000u);
    }

    void instrumentalCuesAreIndependentOfTheLyricsSource()
    {
        for (auto lyrics : {
                Lyrics::fromYoutubeMusic(R"({"timed":true,"lines":[{"text":"one","startMs":6000},{"text":"two","startMs":24000}]})"),
                Lyrics::fromJson(R"({"syncType":"lineSynced","lines":[{"words":"one","startTimeMs":6000},{"words":"two","startTimeMs":24000}]})"),
                Lyrics::fromLrclib(R"({"syncedLyrics":"[00:06]one\n[00:24]two"})", 42'000),
                Lyrics::fromLrc(QStringLiteral("[00:06]<00:06.00>one<00:07.00>\n[00:24]<00:24.00>two<00:25.00>")),
                Lyrics::fromTtml(QStringLiteral("<tt><body><p begin=\"6s\" end=\"7s\">one</p>"
                                                "<p begin=\"24s\" end=\"25s\">two</p></body></tt>"))}) {
            QVERIFY(lyrics && lyrics->synchronized);
            lyrics->markRests(42'000);
            QCOMPARE(lyrics->lines.size(), 5);
            for (int i = 0; i < 5; ++i) QCOMPARE(lyrics->lines.at(i).rest, i % 2 == 0);
            QCOMPARE(lyrics->lineIndex(2000), 0);
            QCOMPARE(lyrics->lineIndex(20'000), 2);
            QCOMPARE(lyrics->lineIndex(40'000), 4);
        }
        auto plain = Lyrics::fromLrclib(R"({"plainLyrics":"one\ntwo"})", 42'000);
        QVERIFY(plain && !plain->synchronized);
        plain->markRests(42'000);
        QCOMPARE(plain->lines.size(), 2);
        QVERIFY(!plain->lines.first().rest && !plain->lines.last().rest);
    }

    void linesSungOverOneAnotherAreSungTogether()
    {
        auto lyrics = Lyrics::fromTtml(QStringLiteral(
            "<tt><body><div>"
            "<p begin=\"1s\" end=\"6s\">one</p>"
            "<p begin=\"3s\" end=\"5s\">two</p>"
            "<p begin=\"8s\" end=\"10s\">three</p>"
            "<p begin=\"9.8s\" end=\"12s\">four</p>"
            "<p begin=\"13s\" end=\"14s\">five</p>"
            "<p begin=\"13s\" end=\"14s\">six</p>"
            "</div></body></tt>"));
        QVERIFY(lyrics);
        const auto sung = [&](qint64 at) { return lyrics->sungLines(lyrics->lineIndex(at), at); };
        QCOMPARE(sung(500), (std::pair{-1, -1}));
        QCOMPARE(sung(2000), (std::pair{0, 0}));
        QCOMPARE(sung(4000), (std::pair{0, 1}));
        // the first ended, and the second is the last begun
        QCOMPARE(sung(6500), (std::pair{1, 1}));
        // running on a little is only loose timing
        QCOMPARE(sung(9900), (std::pair{3, 3}));
        QCOMPARE(sung(13'500), (std::pair{4, 5}));
    }

    void wordsWithNoEndHaveNoTimes()
    {
        const auto missingEnd = Lyrics::fromTtml(QStringLiteral(
            "<tt><body><p begin=\"1000ms\"><span begin=\"100ms\">one</span></p></body></tt>"));
        QVERIFY(missingEnd);
        LyricsModel model;
        model.setLines(missingEnd->lines);
        QVERIFY(!model.data(model.index(0), LyricsModel::HasWordTimingsRole).toBool());
        QCOMPARE(missingEnd->wordIndex(0, 2100), -1);
    }

    void lrcOffsetsApplyToEveryCue()
    {
        const auto advanced = Lyrics::fromLrc(QStringLiteral("\ufeff[00:00.20]one\n[00:01.00][00:03.00]two\n[OFFSET: +400]\n"));
        QVERIFY(advanced);
        QVERIFY(advanced->synchronized);
        QCOMPARE(advanced->lines.size(), 3);
        QCOMPARE(advanced->lines[0].startTimeMs, 0u);
        QCOMPARE(advanced->lines[1].startTimeMs, 600u);
        QCOMPARE(advanced->lines[1].endTimeMs, 2600u);
        QCOMPARE(advanced->lineIndex(-1), -1);
        QCOMPARE(advanced->lineIndex(600), 1);

        const auto delayed = Lyrics::fromLrc(QStringLiteral("[offset:-500]\n[00:00.10]one"));
        QVERIFY(delayed);
        QCOMPARE(delayed->lineIndex(599), -1);
        QCOMPARE(delayed->lineIndex(600), 0);
    }

    void lyricsFollowThePosition()
    {
        Rig rig;
        // a file with a .lrc beside it
        Song song = makeSong(QStringLiteral("sung"));
        song.uri = QUrl::fromLocalFile(rig.directory.filePath(QStringLiteral("sung.flac"))).toString();
        QFile lyrics(rig.directory.filePath(QStringLiteral("sung.lrc")));
        QVERIFY(lyrics.open(QIODevice::WriteOnly));
        lyrics.write("[00:01.00]one\n[00:05.00]two\n");
        lyrics.close();
        rig.player.play(song, {song});
        rig.settle();
        QVERIFY(rig.player.hasLyrics());
        QCOMPARE(rig.player.activeLyricIndex(), -1);
        rig.finishLoading();
        rig.core.duration = 200'000;
        rig.core.position = 5'500;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.activeLyricIndex(), 1, 2000);
        rig.player.setLyricsDelayMs(1000);
        QCOMPARE(rig.player.activeLyricIndex(), 0);
        rig.player.seekToLyricLine(1);
        QCOMPARE(rig.core.position, 6000u);
        QCOMPARE(rig.player.activeLyricIndex(), 1);
    }

    void lyricOffsetsFollowTheTrackAcrossRestartsAndQueueEntries()
    {
        QTemporaryDir directory;
        QVERIFY(directory.isValid());
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        const Song first = makeSong(QStringLiteral("first"));
        const Song second = makeSong(QStringLiteral("second"));
        const Song repeated = first.freshInstance();
        const QList<Song> queue {first, second, repeated};
        {
            Settings settings(path);
            settings.setValue(QStringLiteral("lyricsDelayMs"), -125);
            settings.sync();
        }
        {
            Rig rig(path);
            rig.player.play(first, queue);
            rig.finishLoading();
            QCOMPARE(rig.player.lyricsDelayMs(), -125);
            rig.player.setLyricsDelayMs(75);

            rig.player.play(second, queue);
            rig.finishLoading();
            QCOMPARE(rig.player.lyricsDelayMs(), -125);
            rig.player.setLyricsDelayMs(0);

            rig.player.play(repeated, queue);
            rig.finishLoading();
            QCOMPARE(rig.player.lyricsDelayMs(), 75);
        }
        {
            Rig rig(path);
            QCOMPARE(rig.player.lyricsDelayMs(), 75);
            rig.player.play(second, queue);
            rig.finishLoading();
            QCOMPARE(rig.player.lyricsDelayMs(), 0);
            QCOMPARE(rig.settings.value(QStringLiteral("lyricsDelayMs")).toInt(), -125);
        }
    }

    void missingLyricsShowThePhrase()
    {
        Rig rig;
        QVERIFY(rig.directory.isValid());
        Song song = makeSong(QStringLiteral("No lyrics"));
        song.uri = QUrl::fromLocalFile(rig.directory.filePath(QStringLiteral("missing.flac"))).toString();
        rig.player.play(song, {song});
        // Reading embedded lyrics runs on the worker pool. Draining the GUI
        // event queue a fixed number of times does not wait for that read.
        QTRY_VERIFY(!rig.player.lyricsPending());
        QVERIFY(!rig.player.hasLyrics());
        QCOMPARE(rig.player.lyricsMessage(), QStringLiteral("i mean i guess bro"));
        QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));
        QVERIFY(!rig.core.take(QStringLiteral("lyrics")));
    }

    void alignmentResultBelongsToItsOriginalRecording()
    {
        Rig rig;
        QVERIFY(rig.directory.isValid());
        const QByteArray previousData = qgetenv("XDG_DATA_HOME");
        const auto restore = qScopeGuard([&] {
            if (previousData.isNull()) qunsetenv("XDG_DATA_HOME");
            else qputenv("XDG_DATA_HOME", previousData);
        });
        qputenv("XDG_DATA_HOME", QFile::encodeName(rig.directory.path()));
        Song first = makeSong(QStringLiteral("First"));
        first.uri = QUrl::fromLocalFile(rig.directory.filePath(QStringLiteral("First.flac"))).toString();
        const auto second = makeSong(QStringLiteral("Second"));
        const QString lrcPath = rig.directory.filePath(QStringLiteral("First.lrc"));
        {
            QFile sidecar(lrcPath);
            QVERIFY(sidecar.open(QIODevice::WriteOnly));
            const QByteArray original("[00:02.00]Original first\n[00:04.00]Original second\n");
            QCOMPARE(sidecar.write(original), original.size());
        }

        rig.player.play(second, {first, second});
        rig.finishLoading();
        const QByteArray synced("<tt><body><div><p begin=\"1000ms\" end=\"2000ms\">Aligned first</p>"
                                "<p begin=\"3000ms\" end=\"4000ms\">Aligned second</p></div></body></tt>");
        QVERIFY(!rig.player.keptLyrics(first));
        QVERIFY(!rig.player.keepLyrics(first, QByteArray("not lyrics")));
        QVERIFY(rig.player.keepLyrics(first, synced));
        QCOMPARE(rig.player.keptLyrics(first), synced);
        QVERIFY(!rig.player.hasLyrics());

        const auto words = [&] {
            QStringList lines;
            for (const auto &line : rig.player.shownLyrics()->lines) lines.append(line.words);
            return lines;
        };
        rig.player.play(first, {first, second});
        rig.finishLoading();
        QVERIFY(rig.player.hasLocalLyrics());
        QCOMPARE(words(), QStringList({QStringLiteral("Aligned first"), QStringLiteral("Aligned second")}));
        // others can be tried out in their place
        Lyrics other = *rig.player.shownLyrics();
        other.lines[0].words = QStringLiteral("Tried out");
        rig.player.previewLyrics(other);
        QVERIFY(rig.player.isPreviewingLyrics());
        QCOMPARE(words().constFirst(), QStringLiteral("Tried out"));
        rig.player.endLyricsPreview();
        QVERIFY(!rig.player.isPreviewingLyrics());
        QCOMPARE(words().constFirst(), QStringLiteral("Aligned first"));
        rig.player.detachLocalLyrics();
        QVERIFY(!rig.player.hasLocalLyrics());
        QVERIFY(QFile::exists(lrcPath));
        QCOMPARE(words(), QStringList({QStringLiteral("Original first"), QStringLiteral("Original second")}));
    }

    void youtubeLyricsFallback_data()
    {
        QTest::addColumn<bool>("enabled");
        QTest::addColumn<QString>("primary");
        QTest::addColumn<QString>("fallback");
        QTest::addColumn<QString>("provider");
        QTest::addColumn<bool>("timed");
        QTest::addColumn<bool>("secondary");
        const auto absent = QStringLiteral(R"({"lines":[],"timed":false})");
        const auto plain = QStringLiteral(R"({"lines":[{"text":"primary lyric"}],"timed":false,"source":"Primary"})");
        const auto synced = QStringLiteral(R"({"lines":[{"text":"primary lyric","startMs":500}],"timed":true,"source":"Primary"})");
        const auto alternate = QStringLiteral(R"({"syncedLyrics":"[00:01.00]alternate lyric"})");
        QTest::newRow("disabled") << false << absent << QString{} << QString{} << false << true;
        QTest::newRow("primary denied") << true << QString{} << alternate << QStringLiteral("LRCLIB") << true << true;
        QTest::newRow("primary timed") << true << synced << QStringLiteral("{}") << QStringLiteral("Primary") << true << true;
        QTest::newRow("primary timed, another by the word") << true << synced
            << QStringLiteral(R"({"syncedLyrics":"[00:00.50]<00:00.50>primary <00:00.90>lyric","provider":"Kugou"})")
            << QStringLiteral("Kugou") << true << true;
        QTest::newRow("alternate timed") << true << plain << alternate << QStringLiteral("LRCLIB") << true << true;
        QTest::newRow("alternate plaintext") << true << absent << QStringLiteral(R"({"plainLyrics":"alternate lyric"})")
            << QStringLiteral("LRCLIB") << false << true;
        QTest::newRow("alternate timing for a different length") << true << plain
            << QStringLiteral(R"({"syncedLyrics":"[09:00.00]unusable lyric","plainLyrics":"alternate lyric"})")
            << QStringLiteral("Primary") << false << true;
        QTest::newRow("alternate unavailable") << true << plain << QStringLiteral("{}") << QStringLiteral("Primary") << false << true;
        QTest::newRow("secondary provider answers") << true << plain
            << QStringLiteral(R"({"syncedLyrics":"[00:01.00]alternate lyric","provider":"Kugou"})")
            << QStringLiteral("Kugou") << true << true;
        QTest::newRow("secondary provider off") << true << plain << alternate << QStringLiteral("LRCLIB") << true << false;
    }

    void youtubeLyricsFallback()
    {
        QFETCH(bool, enabled);
        QFETCH(QString, primary);
        QFETCH(QString, fallback);
        QFETCH(QString, provider);
        QFETCH(bool, timed);
        QFETCH(bool, secondary);

        RadioRig rig;
        rig.settings.setExternalLyricsEnabled(enabled);
        rig.settings.setExternalLyricsSecondary(secondary);
        Song song = youtubeSong(1);
        song.albumName = QStringLiteral("The album");
        rig.player.play(song, {song});
        const auto native = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(native);
        QCOMPARE(QJsonDocument::fromJson(native->argument.toUtf8()).object().value(QStringLiteral("operation")).toString(),
                 QStringLiteral("lyrics"));
        if (primary.isNull()) native->fail(QStringLiteral("YouTube Music refused this request."));
        else native->succeed(primary);
        Rig::settle();

        const auto request = rig.core.take(QStringLiteral("youtubeRequest"));
        QCOMPARE(bool(request), !fallback.isNull());
        if (request) {
            const auto payload = QJsonDocument::fromJson(request->argument.toUtf8()).object();
            QJsonObject expected{{QStringLiteral("operation"), QStringLiteral("fallback_lyrics")},
                                       {QStringLiteral("title"), song.name},
                                       {QStringLiteral("artist"), song.artists},
                                       {QStringLiteral("album"), song.albumName},
                                       {QStringLiteral("durationMs"), song.durationMs},
                                       {QStringLiteral("videoId"), song.spotifyId()},
                                       {QStringLiteral("providers"), secondary
                                            ? QJsonArray::fromStringList(Settings::defaultExternalLyricsProviders())
                                            : QJsonArray {QStringLiteral("lrclib")}}};
            // what YouTube Music has goes with it, for others' to be held up to
            const auto known = QJsonDocument::fromJson(primary.toUtf8()).object();
            if (!known.value(QStringLiteral("lines")).toArray().isEmpty()) {
                expected.insert(QStringLiteral("known"), known);
            }
            QCOMPARE(payload, expected);
            // and shows while they answer
            QCOMPARE(rig.player.lyricsSynchronized(), known.value(QStringLiteral("timed")).toBool());
            request->succeed(fallback);
        }
        QTRY_VERIFY(!rig.player.isLoadingLyrics());
        QCOMPARE(rig.player.hasLyrics(), !provider.isEmpty());
        QTRY_COMPARE(rig.player.lyricsProvider(), provider);
        QCOMPARE(rig.player.lyricsSynchronized(), timed);
    }

    void youtubeQualityAndStreamedFormatAreShown()
    {
        RadioRig rig;
        QCOMPARE(rig.core.youtubeQuality, 0);
        rig.settings.setYoutubeAudioQuality(QStringLiteral("aac"));
        QCOMPARE(rig.core.youtubeQuality, 1);
        rig.settings.setYoutubeAudioQuality(QStringLiteral("low"));
        QCOMPARE(rig.core.youtubeQuality, 2);
        rig.core.streamFormat = QJsonObject {{QStringLiteral("itag"), 251}, {QStringLiteral("codec"), QStringLiteral("Opus")},
                                             {QStringLiteral("bitrate"), 135'400}, {QStringLiteral("sampleRate"), 48'000}};
        const Song song = youtubeSong(1);
        rig.player.play(song, {song});
        Rig::settle();
        const auto load = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(load);
        QVERIFY(rig.player.streamFormat().isEmpty());
        load->succeed();
        QTRY_VERIFY(rig.player.isPlaying());
        QCOMPARE(rig.player.streamFormat(), QStringLiteral("Opus · 135 kbps · 48 kHz · itag 251"));

        // the loudness that normalisation follows is shown with its sign
        rig.core.streamFormat.insert(QStringLiteral("loudnessDb"), 5.26);
        const Song next = youtubeSong(2);
        rig.player.play(next, {next});
        Rig::settle();
        auto second = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(second);
        second->succeed();
        QTRY_COMPARE(rig.player.streamFormat(), QStringLiteral("Opus · 135 kbps · 48 kHz · itag 251 · loudness +5.3 dB"));
        rig.core.streamFormat.insert(QStringLiteral("loudnessDb"), -1.78);
        const Song quiet = youtubeSong(3);
        rig.player.play(quiet, {quiet});
        Rig::settle();
        auto third = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(third);
        third->succeed();
        QTRY_COMPARE(rig.player.streamFormat(), QStringLiteral("Opus · 135 kbps · 48 kHz · itag 251 · loudness -1.8 dB"));
    }

    void exhaustedCdnRetriesShowTheTranslatedStreamError()
    {
        RadioRig rig;
        const auto song = youtubeSong(1);
        rig.player.play(song, {song});
        for (int attempt = 0; attempt <= 4; ++attempt) {
            if (attempt) rig.player.resume(); // take the retry now instead of waiting
            Rig::settle();
            auto pending = rig.core.take(QStringLiteral("playTrack"));
            QVERIFY(pending);
            pending->fail(QStringLiteral("temporary audio fetch failure: CDN returned HTTP 503"));
            Rig::settle();
            QCOMPARE(rig.player.isReconnecting(), attempt < 4);
        }
        QCOMPARE(rig.errors.message(), PlaybackController::tr("The audio input stopped responding."));
        QVERIFY(!rig.player.isPlaying());
    }

    void aManualYoutubeRetryOwnsThePendingLoad_data()
    {
        QTest::addColumn<QString>("failure");
        QTest::newRow("catalogue") << QStringLiteral("Could not communicate with YouTube Music.");
        QTest::newRow("CDN gateway") << QStringLiteral("temporary audio fetch failure: CDN returned HTTP 503");
        QTest::newRow("CDN timeout") << QStringLiteral("temporary audio fetch failure: timed out");
    }

    void aManualYoutubeRetryOwnsThePendingLoad()
    {
        QFETCH(QString, failure);
        RadioRig rig;
        const auto song = youtubeSong(1);
        rig.player.play(song, {song});
        Rig::settle();
        auto first = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(first);
        first->fail(failure);
        Rig::settle();
        QVERIFY(rig.player.isReconnecting());

        rig.player.resume();
        Rig::settle();
        auto manual = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(manual);
        QVERIFY(!rig.player.isReconnecting());
        // Repeated Play commands while this request is pending don't enqueue a
        // second load, even though the track isn't audible yet.
        rig.player.resume();
        Rig::settle();
        QVERIFY(!rig.core.take(QStringLiteral("playTrack")));
        manual->succeed();
        QTRY_VERIFY(rig.player.isPlaying());
    }

    void sleepWithdrawsAPendingYoutubeRetry()
    {
        RadioRig rig;
        const auto song = youtubeSong(1);
        rig.player.play(song, {song});
        Rig::settle();
        auto first = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(first);
        first->fail(QStringLiteral("Could not communicate with YouTube Music."));
        Rig::settle();
        QVERIFY(rig.player.isReconnecting());
        rig.player.prepareForSleep();
        QVERIFY(!rig.player.isReconnecting());
        QVERIFY(!rig.player.isPlaying());
    }

    void aDroppedYoutubeConnectionIsRetriedUntilPaused()
    {
        RadioRig rig;
        const Song song = youtubeSong(1);
        rig.player.play(song, {song});
        Rig::settle();
        auto load = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(load);
        load->fail(QStringLiteral("Could not communicate with YouTube Music."));
        Rig::settle();
        QVERIFY(!rig.player.isPlaying());
        QVERIFY(rig.player.isReconnecting());
        // the first retry asks for the same song again, from where it was
        std::shared_ptr<PendingCall> again;
        QTRY_VERIFY_WITH_TIMEOUT(again || (again = rig.core.take(QStringLiteral("playTrack"))), 4000);
        QCOMPARE(again->argument, song.uri);
        again->fail(QStringLiteral("Could not communicate with YouTube Music."));
        Rig::settle();
        QVERIFY(rig.player.isReconnecting());
        // a pause stops trying
        rig.player.pause();
        QVERIFY(!rig.player.isReconnecting());
        QTest::qWait(4500);
        QVERIFY(!rig.core.take(QStringLiteral("playTrack")));

        // a refusal is not a dropped connection: it is shown, not retried
        const Song other = youtubeSong(2);
        rig.player.play(other, {other});
        Rig::settle();
        load = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(load);
        load->fail(QStringLiteral("YouTube Music refused this request."));
        Rig::settle();
        QVERIFY(!rig.player.isReconnecting());
        QCOMPARE(rig.errors.message(), QStringLiteral("YouTube Music refused this request."));
    }

    void aRefusedStreamIsAskedForOnceMore()
    {
        RadioRig rig;
        const Song song = youtubeSong(1);
        rig.player.play(song, {song});
        Rig::settle();
        auto load = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(load);
        load->succeed();
        QTRY_VERIFY(rig.player.isPlaying());
        rig.core.position = 57'000;
        rig.core.inputError = true;
        rig.core.refused = true;
        // its address may have expired: a new one is asked for
        QTRY_VERIFY_WITH_TIMEOUT(rig.player.isReconnecting(), 4000);
        std::shared_ptr<PendingCall> again;
        QTRY_VERIFY_WITH_TIMEOUT(again || (again = rig.core.take(QStringLiteral("playTrack"))), 4000);
        again->succeed();
        // refused again, it is said and left at that
        QTRY_VERIFY_WITH_TIMEOUT(rig.errors.message().startsWith(QLatin1StringView("YouTube Music stopped sending this song.")), 4000);
        QVERIFY(!rig.player.isReconnecting());
        QVERIFY(!rig.player.isPlaying());
    }

    void disablingFallbackWhilePrimaryIsVisibleRevokesTheOldRequest_data()
    {
        QTest::addColumn<bool>("duringSignal");
        QTest::newRow("while publishing primary") << true;
        QTest::newRow("while awaiting fallback") << false;
    }

    void disablingFallbackWhilePrimaryIsVisibleRevokesTheOldRequest()
    {
        QFETCH(bool, duringSignal);
        RadioRig rig;
        rig.settings.setExternalLyricsEnabled(true);
        rig.settings.setWordLyrics(true);
        const auto song = youtubeSong(1);
        const auto words = QStringLiteral(R"({"lines":[{"text":"primary","startMs":500}],"timed":true,"source":"Primary"})");
        const QObject observer;
        if (duringSignal) connect(&rig.player, &PlaybackController::lyricsChanged, &observer, [&] {
            if (rig.player.hasLyrics()) rig.settings.setExternalLyricsEnabled(false);
        });
        rig.player.play(song, {song});
        const auto initial = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(initial);
        initial->succeed(words);
        Rig::settle();
        if (!duringSignal) {
            QCOMPARE(rig.player.lyricsProvider(), QStringLiteral("Primary"));
            const auto late = rig.core.take(QStringLiteral("youtubeRequest"));
            QVERIFY(late && late->argument.contains(QStringLiteral("fallback_lyrics")));
            rig.settings.setExternalLyricsEnabled(false);
            late->succeed(QStringLiteral(R"({"syncedLyrics":"[00:00.50]stale","provider":"Kugou"})"));
        }
        Rig::settle();
        const auto onlyNative = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(onlyNative && !onlyNative->argument.contains(QStringLiteral("fallback_lyrics")));
        onlyNative->succeed(words);
        Rig::settle();
        QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));
        QCOMPARE(rig.player.lyricsProvider(), QStringLiteral("Primary"));
        QVERIFY(!rig.player.lyricsPending());
    }

    void lateYoutubeLyricsFallbackDoesNotReplaceTheNextTrack()
    {
        RadioRig rig;
        rig.settings.setExternalLyricsEnabled(true);
        const Song first = youtubeSong(1);
        const Song second = youtubeSong(2);

        rig.player.play(first, {first});
        const auto missing = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(missing);
        missing->succeed(QStringLiteral(R"({"lines":[],"timed":false})"));
        Rig::settle();
        const auto delayed = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(delayed);

        rig.player.play(second, {second});
        const auto next = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(next);
        next->succeed(QStringLiteral(R"({"lines":[{"text":"next song","startMs":500}],"timed":true,"source":"Primary"})"));
        QTRY_COMPARE(rig.player.lyricsProvider(), QStringLiteral("Primary"));
        delayed->succeed(QStringLiteral(R"({"syncedLyrics":"[00:01.00]first song"})"));
        Rig::settle();
        QCOMPARE(rig.player.currentSong().uri, second.uri);
        QCOMPARE(rig.player.lyricsProvider(), QStringLiteral("Primary"));
    }

    void lateLyricsUseTheNewTrackClockAndFollowSeeks()
    {
        RadioRig rig;
        rig.settings.setExternalLyricsEnabled(true);
        rig.settings.setWordLyrics(false);
        const Song first = youtubeSong(6);
        const Song second = youtubeSong(7);
        rig.player.play(first, {first});
        auto play = rig.core.take(QStringLiteral("playTrack"));
        auto native = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(play && native);
        native->succeed(QStringLiteral(R"({"lines":[{"text":"done","startMs":180000}],"timed":true,"source":"Primary"})"));
        rig.core.position = 180'500;
        rig.core.duration = 200'000;
        play->succeed();
        QTRY_COMPARE(rig.player.activeLyricIndex(), 0);

        connect(&rig.player, &PlaybackController::currentSongChanged, this, [&] {
            if (rig.player.currentSong().uri == second.uri) {
                QCOMPARE(rig.player.activeLyricIndex(), -1);
                QCOMPARE(rig.player.lyrics()->count(), 0);
            }
        });
        rig.player.play(second, {second});
        native = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(native);
        native->succeed(QStringLiteral("{}"));
        Rig::settle();
        const auto fallback = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(fallback);
        const QString ttml = QStringLiteral(
            "<tt><body><p begin=\"1s\" end=\"3s\">first</p>"
            "<p begin=\"6s\" end=\"8s\">next</p></body></tt>");
        fallback->succeed(QString::fromUtf8(QJsonDocument(QJsonObject{
            {QStringLiteral("provider"), QStringLiteral("LyricsPlus")}, {QStringLiteral("syncedLyrics"), ttml}
        }).toJson()));
        QTRY_COMPARE(rig.player.lyricsProvider(), QStringLiteral("LyricsPlus"));
        QCOMPARE(rig.player.activeLyricIndex(), -1);
        QCOMPARE(rig.player.livePositionMs(), 0u);

        play = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(play);
        rig.core.position = 0;
        play->succeed();
        QTRY_VERIFY(rig.player.isPlaying());
        rig.player.seek(6500);
        QTRY_COMPARE(rig.player.activeLyricIndex(), 1);
        QCOMPARE(rig.player.lyrics()->lineAt(1)->words, QStringLiteral("next"));
        rig.player.pause();
        rig.player.seek(1500);
        QTRY_COMPARE(rig.player.activeLyricIndex(), 0);
        QCOMPARE(rig.player.lyricPlayheadMs(), 1500.);
    }

    void localLyricsRespectTheStartupMode_data()
    {
        QTest::addColumn<bool>("youtube");
        QTest::addColumn<bool>("spotify");
        QTest::newRow("local-only") << false << false;
        QTest::newRow("youtube") << true << false;
#ifdef SWIFTIFY_HAS_SPOTIFY
        QTest::newRow("spotify") << false << true;
#endif
    }

    void localLyricsRespectTheStartupMode()
    {
        QFETCH(bool, youtube);
        QFETCH(bool, spotify);
        QTemporaryDir directory;
        QVERIFY(directory.isValid());
        const QByteArray previousData = qgetenv("XDG_DATA_HOME");
        const auto restore = qScopeGuard([&] {
            if (previousData.isNull()) qunsetenv("XDG_DATA_HOME");
            else qputenv("XDG_DATA_HOME", previousData);
        });
        qputenv("XDG_DATA_HOME", QFile::encodeName(directory.path()));
        const auto path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            Settings saved(path);
            saved.setExternalLyricsEnabled(true);
            saved.setExternalLyricsForFiles(true);
            saved.setAutomaticLyricsTiming(Settings::UntimedOnly);
            saved.setLyricsLookahead(3);
            saved.sync();
        }
        Settings settings(path);
        ErrorCenter errors(nullptr);
        QNetworkAccessManager network;
        MemoryCredentialStore credentials;
        FakeCore core;
        SpotifySession session(&core, &credentials, &network, &errors, nullptr, spotify);
        PlaybackController player(&core, &session, &settings, &errors, nullptr, youtube);
        player.setLyricsDirectory(directory.filePath(QStringLiteral("lyrics")));
        auto local = [&](const QString &name) {
            Song song = makeSong(name);
            song.uri = QUrl::fromLocalFile(directory.filePath(name + QStringLiteral(".flac"))).toString();
            return song;
        };
        const Song active = local(QStringLiteral("playing"));
        const Song next = local(QStringLiteral("next"));
        const Song last = local(QStringLiteral("last"));
        QFile sidecar(directory.filePath(QStringLiteral("last.lrc")));
        QVERIFY(sidecar.open(QIODevice::WriteOnly));
        sidecar.write("prepared locally");
        sidecar.close();
        QCOMPARE(player.canRequestLyricsFor(active), youtube || spotify);
        QCOMPARE(player.canRequestLyricsFor(youtubeSong(55)), youtube);
        QList<Song> queue{active, next, last};
        if (!youtube && !spotify) queue.insert(2, youtubeSong(55)); // e.g. an obsolete entry
        player.play(active, queue);
        const auto play = core.take(QStringLiteral("playFile"));
        QVERIFY(play);
        play->succeed();
        if (youtube || spotify) {
            for (const Song &song : {active, next}) {
                std::shared_ptr<PendingCall> lookup;
                QVERIFY(QTest::qWaitFor([&] { return (lookup = core.take(QStringLiteral("youtubeRequest"))) != nullptr; }));
                const auto request = QJsonDocument::fromJson(lookup->argument.toUtf8()).object();
                QCOMPARE(request.value(QStringLiteral("operation")).toString(), QStringLiteral("fallback_lyrics"));
                QCOMPARE(request.value(QStringLiteral("title")).toString(), song.name);
                lookup->succeed(QStringLiteral("{}"));
            }
        }
        // Seeing the last local entry proves the earlier asynchronous reads
        // completed. A blocked request cannot masquerade as a passing test.
        QTRY_COMPARE(player.preparedLyrics().size(), 1);
        QCOMPARE(player.preparedLyrics().first().song.uri, last.uri);
        QVERIFY(!player.isLoadingLyrics());
        if (!youtube && !spotify) {
            LyricsFinder finder(&player, &core, &settings);
            finder.find(active.name, active.artists);
            QVERIFY(!finder.isSearching());
        }
        QVERIFY(!core.take(QStringLiteral("youtubeRequest")));
        QVERIFY(!core.take(QStringLiteral("lyrics")));
        const auto edit = Lyrics::fromLrc(QStringLiteral("[00:01]hand edit"));
        QVERIFY(edit && player.keepLyrics(last, edit->toTtml()));
        QVERIFY(player.preparedLyrics().isEmpty());
        QVERIFY(player.keptLyrics(last));
        QVERIFY(player.keepLyrics(last, std::nullopt));
        core.reset();
    }

    void anEpisodeShowsItsCaptionsAndNoSongsLyrics()
    {
        RadioRig rig;
        rig.settings.setExternalLyricsEnabled(true);
        rig.settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
        rig.settings.setLyricsLookahead(2);
        // one is told by its flag, the other by its show
        Song first = youtubeSong(81);
        first.isEpisode = true;
        first.durationMs = 5'400'000;
        Song second = youtubeSong(82);
        second.albumUri = QStringLiteral("youtube:podcast:MPSPPLshow");
        QVERIFY(Song::fromJson(first.toJson()).isPodcastEpisode() && second.isPodcastEpisode());
        const Song song = youtubeSong(83);
        QVERIFY(!Song::fromJson(song.toJson()).isPodcastEpisode());

        const auto operation = [](const std::shared_ptr<PendingCall> &call) {
            return QJsonDocument::fromJson(call->argument.toUtf8()).object().value(QStringLiteral("operation")).toString();
        };
        rig.player.play(first, {first, second});
        rig.finishTrack();
        const auto captions = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(captions);
        QCOMPARE(operation(captions), QStringLiteral("captions"));
        captions->succeed(QStringLiteral(R"({"timed":true,"source":"YouTube Captions","language":"ja","lines":[
            {"text":"one","startMs":1000,"endMs":2000},{"text":"two","startMs":60000,"endMs":61000},
            {"text":"last","startMs":5300000,"endMs":5301000}]})"));
        Rig::settle();
        QVERIFY(rig.player.shownLyrics());
        QCOMPARE(rig.player.shownLyrics()->provider, QStringLiteral("YouTube Captions"));
        QVERIFY(rig.player.shownLyrics()->synchronized);
        // a minute without words is no interlude, and nothing else is asked
        QCOMPARE(rig.player.shownLyrics()->lines.size(), 3);
        QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));

        rig.player.play(second, {second});
        rig.finishTrack();
        const auto none = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(none);
        QCOMPARE(operation(none), QStringLiteral("captions"));
        none->succeed(QStringLiteral(R"({"timed":false,"source":"","lines":[]})"));
        Rig::settle();
        QVERIFY(!rig.player.shownLyrics());
        QCOMPARE(rig.player.lyricsMessage(), QStringLiteral("This episode has no captions."));
        QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));

        rig.player.play(song, {song});
        rig.finishTrack();
        const auto lyrics = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(lyrics);
        QCOMPARE(operation(lyrics), QStringLiteral("lyrics"));
    }

    void lyricsLookaheadIsBoundedSerialAndCancellable()
    {
        RadioRig rig;
        QCOMPARE(rig.settings.automaticLyricsTiming(), 0);
        QCOMPARE(rig.settings.lyricsLookahead(), 1);
        rig.settings.setLyricsLookahead(99);
        QCOMPARE(rig.settings.lyricsLookahead(), 3);
        rig.settings.setLyricsLookahead(2);
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        // Native lyrics only: the automatic option must not opt into external services.
        QVERIFY(!rig.settings.externalLyricsEnabled());
        const Song current = youtubeSong(71);
        Song skipped = youtubeSong(72);
        skipped.isPlayable = false;
        const Song next = youtubeSong(73);
        const Song later = youtubeSong(74);
        const Song beyond = youtubeSong(75);
        rig.player.play(current, {current, skipped, next, next, later, beyond});
        const auto play = rig.core.take(QStringLiteral("playTrack"));
        const auto active = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(play && active);
        play->succeed();
        Rig::settle();
        QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));
        const QString words = QStringLiteral(R"({"lines":[{"text":"plain"}],"timed":false})");
        active->succeed(words);
        Rig::settle();
        const auto one = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(one);
        QVERIFY(one->argument.contains(next.spotifyId()));
        QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));
        one->succeed(words);
        Rig::settle();
        QCOMPARE(rig.player.preparedLyrics().size(), 1);
        const auto two = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(two);
        QVERIFY(two->argument.contains(later.spotifyId()));
        two->succeed(words);
        Rig::settle();
        QCOMPARE(rig.player.preparedLyrics().size(), 2);
        QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));

        rig.settings.setLyricsLookahead(3);
        Rig::settle();
        const auto stale = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(stale);
        QVERIFY(stale->argument.contains(beyond.spotifyId()));
        rig.player.removeQueuedSong(rig.player.upNextSongs().last());
        Rig::settle();
        stale->succeed(words);
        Rig::settle();
        QCOMPARE(rig.player.preparedLyrics().size(), 2);
        QCOMPARE(rig.player.preparedLyrics().last().song.uri, later.uri);
        rig.settings.setLyricsLookahead(-1);
        QCOMPARE(rig.settings.lyricsLookahead(), 0);
        QVERIFY(rig.player.preparedLyrics().isEmpty());
        QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));
    }

    void prefetchReusesTheNextSongsLyricsFromMemory()
    {
        RadioRig rig;
        rig.settings.setExternalLyricsEnabled(true);
        rig.settings.setWordLyrics(false);
        const Song first = youtubeSong(10);
        const Song next = youtubeSong(11);
        rig.player.play(first, {first, next});
        const auto play = rig.core.take(QStringLiteral("playTrack"));
        const auto active = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(play && active);
        play->succeed();
        Rig::settle();
        QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));
        active->succeed(QStringLiteral(R"({"lines":[{"text":"first","startMs":1000}],"timed":true})"));
        Rig::settle();

        const auto prefetchNative = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(prefetchNative);
        QCOMPARE(QJsonDocument::fromJson(prefetchNative->argument.toUtf8()).object().value(QStringLiteral("id")).toString(),
                 next.spotifyId());
        prefetchNative->succeed(QStringLiteral("{}"));
        Rig::settle();
        const auto prefetchExternal = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(prefetchExternal);
        QCOMPARE(QJsonDocument::fromJson(prefetchExternal->argument.toUtf8()).object().value(QStringLiteral("videoId")).toString(),
                 next.spotifyId());
        prefetchExternal->succeed(QStringLiteral(R"({"provider":"LRCLIB","syncedLyrics":"[00:01.00]prefetched"})"));
        Rig::settle();
        QCOMPARE(rig.player.lyrics()->lineAt(0)->words, QStringLiteral("first"));

        rig.player.skipForward();
        Rig::settle();
        QCOMPARE(rig.player.currentSong().uri, next.uri);
        QVERIFY(rig.player.lyrics()->lineAt(0));
        QCOMPARE(rig.player.lyrics()->lineAt(0)->words, QStringLiteral("prefetched"));
        QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));
        const auto nextPlay = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(nextPlay);
        nextPlay->succeed();

        // Both recordings now have cached lyrics. Fresh selections must reach
        // the visible model synchronously without starting lyrics I/O.
        std::array<qint64, 40> warmNs{};
        for (size_t index = 0; index < warmNs.size(); ++index) {
            const Song &track = index % 2 == 0 ? first : next;
            QElapsedTimer timer;
            timer.start();
            rig.player.play(track, {track});
            warmNs[index] = timer.nsecsElapsed();
            QVERIFY(rig.player.hasLyrics());
            QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));
            const auto cachedPlay = rig.core.take(QStringLiteral("playTrack"));
            QVERIFY(cachedPlay);
            cachedPlay->succeed();
        }
        std::sort(warmNs.begin(), warmNs.end());
        qInfo().nospace() << "Lyrics selection to cached model (n=40): p50 " << warmNs[19] / 1000
                          << " us, p95 " << warmNs[37] / 1000 << " us, 0 lyric requests";
    }

    void largeLyricsEvictOlderResponsesBeforeTheCountLimit()
    {
        RadioRig rig;
        rig.settings.setExternalLyricsEnabled(false);
        const QString words(300'000, u'a');
        const QString response = QString::fromUtf8(QJsonDocument(QJsonObject{
            {QStringLiteral("lines"), QJsonArray{QJsonObject{
                {QStringLiteral("text"), words}, {QStringLiteral("startMs"), 1000}}}},
            {QStringLiteral("timed"), true},
        }).toJson(QJsonDocument::Compact));
        constexpr int tracks = 16;
        for (int index = 0; index < tracks; ++index) {
            const auto song = youtubeSong(index);
            rig.player.play(song, {song});
            const auto play = rig.core.take(QStringLiteral("playTrack"));
            const auto request = rig.core.take(QStringLiteral("youtubeRequest"));
            QVERIFY(play && request);
            play->succeed();
            request->succeed(response);
            QTRY_VERIFY(!rig.player.isLoadingLyrics());
            QVERIFY(rig.player.hasLyrics());
        }

        const auto oldest = youtubeSong(0);
        rig.player.play(oldest, {oldest});
        const auto request = rig.core.take(QStringLiteral("youtubeRequest"));
        const auto play = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(play && request);
        request->succeed(QStringLiteral("{}"));
        play->succeed();
        Rig::settle();

        const auto newest = youtubeSong(tracks - 1);
        rig.player.play(newest, {newest});
        QVERIFY(rig.player.hasLyrics());
        QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));
        QVERIFY(rig.player.lyrics()->lineAt(0));
        QCOMPARE(rig.player.lyrics()->lineAt(0)->words, words);
    }

    void aScrubOnlyCommitsForTheSameSong()
    {
        ScrubSession session;
        session.begin(7);
        QVERIFY(session.acceptsChanges(7));
        QCOMPARE(session.finish(7, 0.5), 0.5);
        session.begin(7);
        QCOMPARE(session.finish(8, 0.5), -1.0);
        session.begin(7);
        session.cancel();
        QCOMPARE(session.finish(7, 0.5), -1.0);
        QVERIFY(!session.isEditing());
    }

    /// debugging: a song that loads for ever, for the visualizers' loading
    /// animation, asking the core and spotify for nothing
    void theLoadingTestLoadsUntilWithdrawn()
    {
        Rig rig;
        rig.player.playLoadingTest();
        QTest::qWait(700);
        QVERIFY(rig.player.hasSong());
        QCOMPARE(rig.player.currentSong().name, QStringLiteral("Loading Test"));
        QVERIFY(rig.player.isLoading());
        QVERIFY(!rig.player.isPlaying());
        QVERIFY(!rig.player.isLoadingLyrics() || !rig.core.take(QStringLiteral("lyrics")));
        for (const QString &call : {QStringLiteral("playTrack"), QStringLiteral("playFile"),
                                    QStringLiteral("connect"), QStringLiteral("lyrics")}) {
            QVERIFY2(!rig.core.take(call), qPrintable(call));
        }

        // paused, it stops loading; played again, it loads again
        rig.player.pause();
        QVERIFY(!rig.player.isLoading());
        rig.player.togglePlayback();
        Rig::settle();
        QVERIFY(rig.player.isLoading());

        // a real song takes its place
        const QList<Song> queue = makeQueue(1);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        QVERIFY(!rig.player.isLoading());
        QVERIFY(rig.player.isPlaying());
        QCOMPARE(rig.player.currentSong().name, queue[0].name);
    }

    void logOutForgetsTheQueue()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(2);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        QSignalSpy loggedOut(&rig.session, &SpotifySession::loggedOut);
        rig.session.logOut();
        if (!rig.session.isEnabled()) {
            QCOMPARE(loggedOut.count(), 0);
            QVERIFY(rig.player.isPlaying());
            QCOMPARE(rig.player.activeQueue().size(), 2);
            return;
        }
        QTRY_COMPARE(loggedOut.count(), 1);
        QVERIFY(!rig.player.hasSong());
        QVERIFY(!rig.player.isPlaying());
        QVERIFY(rig.player.activeQueue().isEmpty());
    }

    // The core bounds tempo, pitch and gains itself, but the panel and MPRIS
    // read these values. A stored tempo of 3 was reported as the rate while
    // the core played at 2, and a NaN reached the D-Bus property.
    // spread: an artist's songs come apart, as evenly as their share allows
    void theSpreadShuffleKeepsAnArtistsSongsApart()
    {
        QList<Song> songs;
        const QStringList artists {QStringLiteral("Aimer"), QStringLiteral("LiSA"), QStringLiteral("Eve, Suis")};
        for (int index = 0; index < 12; ++index) {
            Song song;
            song.uri = QStringLiteral("s%1").arg(index);
            song.artists = artists.at(index % 3);
            songs.append(song);
        }
        // bunched up the way an artist's page lists them
        std::sort(songs.begin(), songs.end(), [](const Song &a, const Song &b) { return a.artists < b.artists; });
        QCOMPARE(shuffle::spreadKey(songs.first()), QStringLiteral("aimer"));
        QCOMPARE(shuffle::spreadKey(songs.last()), QStringLiteral("lisa"));
        int randomRuns = 0;
        int spreadRuns = 0;
        for (quint32 seed = 1; seed <= 200; ++seed) {
            const auto runs = [](const QList<Song> &order) {
                int count = 0;
                for (int at = 1; at < order.size(); ++at) count += shuffle::spreadKey(order[at]) == shuffle::spreadKey(order[at - 1]);
                return count;
            };
            QRandomGenerator random(seed);
            const QList<Song> spread = shuffle::shuffled(songs, shuffle::Mode::Spread, {}, 0, random);
            QCOMPARE(spread.size(), songs.size());
            spreadRuns += runs(spread);
            randomRuns += runs(shuffle::shuffled(songs, shuffle::Mode::Random, {}, 0, random));
        }
        // three even artists: a plain shuffle puts the same one twice in a
        // row about 2.75 times a queue; spread almost never does
        qInfo() << "same artist twice in a row, per queue: random" << randomRuns / 200.0 << "spread" << spreadRuns / 200.0;
        QVERIFY(spreadRuns * 10 < randomRuns);
    }

    // favourites (MusicBeatSP's weighting): what was played often and lately
    // comes sooner, and everything still comes
    void theFavouritesShuffleLeansOnWhatWasPlayed()
    {
        const qint64 now = QDateTime(QDate(2026, 12, 10), QTime(12, 0)).toMSecsSinceEpoch();
        QCOMPARE(shuffle::favouriteWeight({}, now), 1.0);
        const double loved = shuffle::favouriteWeight({50, now - 60'000}, now);
        QVERIFY(loved > 3.0 && loved <= 3.15);
        QVERIFY(shuffle::favouriteWeight({50, now - 365LL * 24 * 3600 * 1000}, now) < 2.41);
        QList<Song> songs;
        for (int index = 0; index < 10; ++index) {
            Song song;
            song.uri = QStringLiteral("s%1").arg(index);
            songs.append(song);
        }
        const shuffle::PlayCounts plays {{QStringLiteral("s9"), {50, now - 60'000}}};
        int lovedFirst = 0;
        for (quint32 seed = 1; seed <= 1000; ++seed) {
            QRandomGenerator random(seed);
            const QList<Song> order = shuffle::shuffled(songs, shuffle::Mode::Favourites, plays, now, random);
            QCOMPARE(order.size(), songs.size());
            lovedFirst += order.first().uri == QStringLiteral("s9");
        }
        // weight 3.1 against nine of 1: first about a quarter of the time,
        // rather than a tenth
        qInfo() << "the loved song came first" << lovedFirst << "times in 1000";
        QVERIFY(lovedFirst > 200 && lovedFirst < 350);
        // never handed back unchanged
        QCOMPARE(shuffle::avoidingIdentity({0, 1, 2}), (QList<int> {1, 2, 0}));
        QCOMPARE(shuffle::avoidingIdentity({2, 0, 1}), (QList<int> {2, 0, 1}));
    }

    void theShuffleModeReordersWhatIsToCome()
    {
        Rig rig;
        rig.settings.setShuffleMode(QStringLiteral("spread"));
        QList<Song> queue = makeQueue(8);
        for (int index = 0; index < queue.size(); ++index) {
            queue[index].artists = index < 4 ? QStringLiteral("One") : QStringLiteral("Two");
        }
        int asked = 0;
        rig.player.setPlayCounts([&asked] {
            ++asked;
            return shuffle::PlayCounts();
        });
        SongListModel model;
        model.setSongs(queue);
        rig.player.shufflePlay(&model);
        rig.finishLoading();
        QCOMPARE(rig.player.activeQueue().size(), 8);
        // spread asks nothing of the history; favourites does
        QCOMPARE(asked, 0);
        const QString playing = rig.player.currentSong().uri;
        rig.settings.setShuffleMode(QStringLiteral("favourites"));
        QCOMPARE(asked, 1);
        QCOMPARE(rig.player.currentSong().uri, playing);
        QCOMPARE(rig.player.activeQueue().first().uri, playing);
    }

#if defined(SWIFTIFY_HAS_DBUS) && defined(Q_OS_LINUX)
    // an album's or playlist's own speed, curve, crossfade and silence
    // skipping play over the settings while it plays, and only then
    void aPlaylistPlaysWithItsOwnProfile()
    {
        Rig rig;
        rig.settings.setCrossfadeEnabled(true);
        rig.settings.setCrossfadeDurationSeconds(4);
        SongListModel playlist;
        playlist.setSongs(makeQueue(3));
        playlist.setCollection(QStringLiteral("playlist:road"), QStringLiteral("Road Trip"));
        const QString collection = playlist.collection();
        const QList<double> bright {0, 0, 0, 2, 4, 6};
        {
            AudioShaping sound(&rig.core, &rig.settings, &rig.session);
            PlaybackProfiles profiles(&rig.settings, &sound, &rig.player, &rig.core);
            sound.setTempo(0.9);
            profiles.setProfile(collection, QStringLiteral("Road Trip"),
                                {{QStringLiteral("tempo"), 1.25},
                                 {QStringLiteral("gains"), QVariantList(bright.begin(), bright.end())},
                                 {QStringLiteral("crossfade"), 0},
                                 {QStringLiteral("skipSilence"), 1}});
            QVERIFY(!profiles.isActive());
            QCOMPARE(sound.tempo(), 0.9);

            rig.player.playFromModel(&playlist, 0);
            rig.finishLoading();
            QCOMPARE(rig.player.playingCollection(), collection);
            QVERIFY(profiles.isActive());
            QCOMPARE(profiles.activeName(), QStringLiteral("Road Trip"));
            QCOMPARE(sound.tempo(), 1.25);
            QVERIFY(sound.tempoFromProfile());
            QCOMPARE(sound.gains().mid(0, 6), QList<qreal>(bright.begin(), bright.end()));
            QVERIFY(rig.core.skipSilence);
            QVERIFY(!rig.player.crossfadeEnabled());

            // moved while it plays, the profile keeps it and the user's own
            // speed stays as it was
            sound.setTempo(1.1);
            QCOMPARE(profiles.profile(collection).value(QStringLiteral("tempo")).toDouble(), 1.1);
            QCOMPARE(rig.settings.value(QStringLiteral("audioPlaybackTempo")).toDouble(), 0.9);

            // a song played on its own goes back to the settings
            rig.player.playSong(makeQueue(1).first());
            rig.finishLoading();
            QVERIFY(!profiles.isActive());
            QCOMPARE(sound.tempo(), 0.9);
            QVERIFY(!sound.equalizerFromProfile());
            QVERIFY(!rig.core.skipSilence);
            QVERIFY(rig.player.crossfadeEnabled());
            QCOMPARE(rig.player.crossfadeSeconds(), 4);
            rig.settings.setSkipSilence(true);
            QVERIFY(rig.core.skipSilence);
        }
        // kept with the settings, cleaned of what is out of range
        rig.settings.setValue(QStringLiteral("playbackProfiles"),
                              QStringLiteral("{\"album:x\":{\"tempo\":9,\"crossfade\":40,\"skipSilence\":3},"
                                             "\"album:y\":{\"name\":\"only a name\"}}")
                                  .toUtf8());
        AudioShaping sound(&rig.core, &rig.settings, &rig.session);
        PlaybackProfiles profiles(&rig.settings, &sound, &rig.player, &rig.core);
        QCOMPARE(profiles.profile(QStringLiteral("album:x")).value(QStringLiteral("tempo")).toDouble(), AudioShaping::kMaximumTempo);
        QCOMPARE(profiles.profile(QStringLiteral("album:x")).value(QStringLiteral("crossfade")).toInt(), 12);
        QCOMPARE(profiles.profile(QStringLiteral("album:x")).value(QStringLiteral("skipSilence")).toInt(), -1);
        QVERIFY(!profiles.hasProfile(QStringLiteral("album:y")));
        // a profile left to the settings in everything is let go
        profiles.setProfile(QStringLiteral("album:x"), QStringLiteral("X"), {{QStringLiteral("crossfade"), -1}});
        QVERIFY(!profiles.hasProfile(QStringLiteral("album:x")));

        // curveName persists with gains, is dropped without gains, matchedPresetName
        // resolves preset curves, revision increments, and crossfade toggles notify activeChanged
        const int revBefore = profiles.revision();
        const QList<qreal> rockGains = sound.presetGains(QStringLiteral("Rock"));
        QVERIFY(!rockGains.isEmpty());
        QVariantList rockList;
        for (qreal g : rockGains) rockList.append(g);
        QCOMPARE(profiles.matchedPresetName(rockList), QStringLiteral("Rock"));
        QCOMPARE(profiles.matchedPresetName({1.0, -1.0, 2.0, -2.0, 3.0, -3.0}), QString());

        profiles.setProfile(QStringLiteral("playlist:rock"), QStringLiteral("Rock List"),
                            {{QStringLiteral("tempo"), 1.25},
                             {QStringLiteral("gains"), rockList},
                             {QStringLiteral("curveName"), QStringLiteral("Rock")},
                             {QStringLiteral("crossfade"), 4},
                             {QStringLiteral("skipSilence"), 1}});
        QCOMPARE(profiles.revision(), revBefore + 1);
        QCOMPARE(profiles.profile(QStringLiteral("playlist:rock")).value(QStringLiteral("curveName")).toString(),
                 QStringLiteral("Rock"));
        const QString summary = profiles.summary(QStringLiteral("playlist:rock"));
        QVERIFY(summary.contains(QStringLiteral("1.25×")));
        QVERIFY(summary.contains(QStringLiteral("Rock")));
        QVERIFY(summary.contains(QStringLiteral("4")));

        // stray curveName without gains is discarded
        profiles.setProfile(QStringLiteral("playlist:nogains"), QStringLiteral("No Gains"),
                            {{QStringLiteral("tempo"), 1.1}, {QStringLiteral("curveName"), QStringLiteral("Rock")}});
        QVERIFY(!profiles.profile(QStringLiteral("playlist:nogains")).contains(QStringLiteral("curveName")));

        // global crossfade changes emit activeChanged so SoundPanel stays reactive
        QSignalSpy activeSpy(&profiles, &PlaybackProfiles::activeChanged);
        rig.settings.setCrossfadeEnabled(!rig.settings.crossfadeEnabled());
        QVERIFY(activeSpy.count() >= 1);

        // live preset and manual edits keep curveName in sync
        SongListModel rockPlaylist;
        rockPlaylist.setSongs(makeQueue(1));
        rockPlaylist.setCollection(QStringLiteral("playlist:rock"), QStringLiteral("Rock List"));
        rig.player.playFromModel(&rockPlaylist, 0);
        rig.finishLoading();
        sound.applyPreset(QStringLiteral("Jazz"));
        QCOMPARE(profiles.profile(QStringLiteral("playlist:rock")).value(QStringLiteral("curveName")).toString(),
                 QStringLiteral("Jazz"));
        sound.setGain(0, -11.5);
        QVERIFY(!profiles.profile(QStringLiteral("playlist:rock")).contains(QStringLiteral("curveName")));
    }

    void autoEqProfilesAreReadKeptAndBypassed()
    {
        // AutoEq's ParametricEQ.txt, with a comment, a filter switched off,
        // one without gain, kHz and a decimal comma as other writers use
        const QString profile = QStringLiteral(
            "# Sennheiser HD 600\n"
            "Preamp: -6.4 dB\n"
            "Filter 1: ON LSC Fc 105 Hz Gain 6.5 dB Q 0.70\n"
            "Filter 2: ON PK Fc 2,2 kHz Gain -2.1 dB Q 1.41\n"
            "Filter 3: OFF PK Fc 4000 Hz Gain 3.0 dB Q 2.00\n"
            "Filter 4: ON PK Fc 6000 Hz Gain 0.0 dB Q 2.00\n"
            "Filter 5: ON HSC Fc 10000 Hz Gain -3.0 dB Q 0.70\n");
        const ParametricProfile parsed = parseParametricProfile(profile);
        QVERIFY2(parsed.error.isEmpty(), qPrintable(parsed.error));
        QCOMPARE(parsed.preampDb, -6.4);
        QCOMPARE(parsed.filters.size(), 3);
        QCOMPARE(parsed.filters.at(0).kind, ParametricFilter::LowShelf);
        QCOMPARE(parsed.filters.at(1).frequency, 2200.0);
        QCOMPARE(parsed.filters.at(1).gainDb, -2.1);
        QCOMPARE(parsed.filters.at(2).kind, ParametricFilter::HighShelf);
        QVERIFY(!parseParametricProfile(QStringLiteral("GraphicEQ: 20 -3; 40 -2")).error.isEmpty());

        Rig rig;
        QTemporaryFile file(rig.directory.filePath(QStringLiteral("HD 600 ParametricEQ.XXXXXX.txt")));
        QVERIFY(file.open());
        file.write(profile.toUtf8());
        file.close();
        {
            AudioShaping sound(&rig.core, &rig.settings, &rig.session);
            QVERIFY(sound.isNeutral());
            QCOMPARE(sound.importParametricEq(QUrl::fromLocalFile(file.fileName())), QString());
            QCOMPARE(sound.parametricFilterCount(), 3);
            QCOMPARE(rig.core.parametric.size(), 3);
            QCOMPARE(rig.core.parametricPreamp, -6.4f);
            QVERIFY(!sound.isNeutral());
            sound.setParametricEnabled(false);
            QVERIFY(rig.core.parametric.isEmpty());
            QVERIFY(sound.isNeutral());
            sound.setParametricEnabled(true);
            sound.setBalance(-0.5);
            sound.setCrossfeed(7);
            sound.setMono(true);
            QCOMPARE(rig.core.channelMix, QStringLiteral("-0.5 1 0 3"));
            QCOMPARE(rig.core.vocalReduction, 0.0f);
            sound.setKaraoke(true);
            QCOMPARE(rig.core.vocalReduction, 1.0f);
            sound.setVocalReduction(0.75);
            QVERIFY(!sound.importParametricEq(QUrl::fromLocalFile(rig.directory.filePath(QStringLiteral("none.txt")))).isEmpty());
        }
        // a new start plays through what was chosen
        rig.core.parametric.clear();
        rig.core.channelMix.clear();
        rig.core.vocalReduction = 0;
        AudioShaping restored(&rig.core, &rig.settings, &rig.session);
        QCOMPARE(rig.core.parametric.size(), 3);
        QCOMPARE(rig.core.channelMix, QStringLiteral("-0.5 1 0 3"));
        QCOMPARE(rig.core.vocalReduction, 0.75f);
        QVERIFY(restored.parametricName().startsWith(QLatin1StringView("HD 600 ParametricEQ")));
        restored.clearParametricEq();
        QVERIFY(rig.core.parametric.isEmpty());
        QCOMPARE(restored.parametricFilterCount(), 0);
    }

    void storedShapingStaysInItsRange()
    {
        Rig rig;
        rig.settings.setValue(QStringLiteral("audioPlaybackTempo"), 3.0);
        rig.settings.setValue(QStringLiteral("audioPlaybackPitch"), qQNaN());
        rig.settings.setValue(QStringLiteral("audioEqualizerPreamp"), qQNaN());
        QVariantList gains(RustCore::equalizerFrequencies().size(), 30.0);
        gains[0] = qQNaN();
        rig.settings.setValue(QStringLiteral("audioEqualizerGains"), gains);
        QList<double> presetGains(gains.size(), 2.0);
        presetGains[1] = 40.0;
        QJsonArray presetJson;
        for (double gain : presetGains) {
            presetJson.append(gain);
        }
        rig.settings.setValue(QStringLiteral("audioEqualizerPresets"),
                              QJsonDocument(QJsonArray {QJsonObject {{QStringLiteral("name"), QStringLiteral("Loud")},
                                                                     {QStringLiteral("gains"), presetJson}}})
                                  .toJson(QJsonDocument::Compact));

        AudioShaping sound(&rig.core, &rig.settings, &rig.session);
        QCOMPARE(sound.tempo(), AudioShaping::kMaximumTempo);
        QCOMPARE(sound.pitch(), 0.0);
        QCOMPARE(sound.preampGain(), 0.0);
        QCOMPARE(sound.gains().first(), 0.0);
        QCOMPARE(sound.gains().last(), AudioShaping::kMaximumGain);

        sound.applyPreset(QStringLiteral("Loud"));
        QCOMPARE(sound.gains().at(1), AudioShaping::kMaximumGain);
        QCOMPARE(sound.gains().at(0), 2.0);

        QSignalSpy shaped(&sound, &AudioShaping::shapingChanged);
        sound.setTempo(qQNaN());
        sound.setPitch(qQNaN());
        QCOMPARE(shaped.count(), 0);
        QCOMPARE(sound.tempo(), AudioShaping::kMaximumTempo);
        QCOMPARE(sound.pitch(), 0.0);
    }
#endif

    void storedVolumeThatIsNotANumberStartsAtTheDefault()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            QSettings store(path, QSettings::IniFormat);
            store.setValue(QStringLiteral("playerVolume"), qQNaN());
            store.setValue(QStringLiteral("playerVolumeBeforeMute"), qQNaN());
        }
        Rig rig(path);
        QCOMPARE(rig.player.volume(), 0.75);
        rig.player.toggleMute();
        QCOMPARE(rig.player.volume(), 0.0);
        rig.player.toggleMute();
        QCOMPARE(rig.player.volume(), 0.75);
    }

#if defined(SWIFTIFY_HAS_DBUS) && defined(Q_OS_LINUX)
    void songNotificationsNameTheSongAndCarryItsCover()
    {
        Song song = makeSong(QStringLiteral("a <b> & c"));
        song.artists = QStringLiteral("X & Y");
        song.albumName = QStringLiteral("Album");
        // the summary is plain text; the body is escaped for markup servers
        QCOMPARE(SongNotifier::summaryFor(song), QStringLiteral("a <b> & c"));
        QCOMPARE(SongNotifier::bodyFor(song, true), QStringLiteral("X &amp; Y — Album"));
        QCOMPARE(SongNotifier::bodyFor(song, false), QStringLiteral("X & Y — Album"));
        song.albumName = song.name;
        QCOMPARE(SongNotifier::bodyFor(song, true), QStringLiteral("X &amp; Y"));

        const QVariantMap plain = SongNotifier::hintsFor({});
        QVERIFY(!plain.contains(QStringLiteral("image-data")));
        QCOMPARE(plain.value(QStringLiteral("transient")).toBool(), true);
        QCOMPARE(plain.value(QStringLiteral("desktop-entry")).toString(), QGuiApplication::desktopFileName());

        QImage cover(4, 2, QImage::Format_RGB32);
        cover.fill(Qt::red);
        const QVariantMap hints = SongNotifier::hintsFor(cover);
        QVERIFY(hints.value(QStringLiteral("image-data")).canConvert<QDBusArgument>());
    }

    void songNotificationsGoToTheServerOncePerSongAndOnlyWhenWanted()
    {
        QDBusConnection bus = QDBusConnection::sessionBus();
        if (!bus.isConnected()) QSKIP("no session bus");
        FakeNotificationServer server;
        QVERIFY(bus.registerObject(QStringLiteral("/org/freedesktop/Notifications"), &server,
                                   QDBusConnection::ExportAllSlots));
        if (!bus.registerService(QStringLiteral("org.freedesktop.Notifications"))) {
            bus.unregisterObject(QStringLiteral("/org/freedesktop/Notifications"));
            QSKIP("a notification server already runs on this bus");
        }
        const auto cleanup = qScopeGuard([&] {
            bus.unregisterService(QStringLiteral("org.freedesktop.Notifications"));
            bus.unregisterObject(QStringLiteral("/org/freedesktop/Notifications"));
        });

        Rig rig;
        SongNotifier notifier(&rig.player, &rig.settings, nullptr);
        QList<Song> queue = makeQueue(3);
        queue[0].artists = QStringLiteral("Singer");
        queue[0].albumName = QStringLiteral("Record");
        queue[1].artists = QStringLiteral("A & B");
        // off by default: nothing is sent
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        QVERIFY(rig.player.isPlaying());
        QTest::qWait(200);
        QCOMPARE(server.calls.size(), 0);

        rig.settings.setSongNotifications(true);
        rig.player.skipForward();
        rig.finishLoading();
        QTRY_COMPARE_WITH_TIMEOUT(server.calls.size(), 1, 3000);
        QCOMPARE(server.calls[0].summary, queue[1].name);
        QCOMPARE(server.calls[0].replaces, 0u);
        // this server reads no markup, so the body comes as it is
        QCOMPARE(server.calls[0].body, QStringLiteral("A & B"));
        QCOMPARE(server.calls[0].hints.value(QStringLiteral("transient")).toBool(), true);

        // a pause and play of the same song is not a new song
        rig.player.pause();
        rig.player.resume();
        rig.settle();
        QTest::qWait(200);
        QCOMPARE(server.calls.size(), 1);

        // the next song replaces the last notification
        rig.player.skipForward();
        rig.finishLoading();
        QTRY_COMPARE_WITH_TIMEOUT(server.calls.size(), 2, 3000);
        QCOMPARE(server.calls[1].summary, queue[2].name);
        QCOMPARE(server.calls[1].replaces, 42u);
    }

    void songNotificationsMarshalTheCoverAsTheSpecificationAsks()
    {
        QDBusConnection bus = QDBusConnection::sessionBus();
        if (!bus.isConnected()) QSKIP("no session bus");
        FakeNotificationServer server;
        QVERIFY(bus.registerObject(QStringLiteral("/org/freedesktop/Notifications"), &server,
                                   QDBusConnection::ExportAllSlots));
        if (!bus.registerService(QStringLiteral("org.freedesktop.Notifications"))) {
            bus.unregisterObject(QStringLiteral("/org/freedesktop/Notifications"));
            QSKIP("a notification server already runs on this bus");
        }
        const auto cleanup = qScopeGuard([&] {
            bus.unregisterService(QStringLiteral("org.freedesktop.Notifications"));
            bus.unregisterObject(QStringLiteral("/org/freedesktop/Notifications"));
        });
        QImage cover(3, 2, QImage::Format_RGB32);
        cover.fill(Qt::blue);
        QDBusMessage call = QDBusMessage::createMethodCall(QStringLiteral("org.freedesktop.Notifications"),
                                                           QStringLiteral("/org/freedesktop/Notifications"),
                                                           QStringLiteral("org.freedesktop.Notifications"),
                                                           QStringLiteral("Notify"));
        call << QStringLiteral("Swiftify") << 0u << QString() << QStringLiteral("s") << QString() << QStringList()
             << SongNotifier::hintsFor(cover) << 5000;
        const QDBusMessage reply = bus.call(call, QDBus::Block, 3000);
        QCOMPARE(reply.type(), QDBusMessage::ReplyMessage);
        QCOMPARE(server.calls.size(), 1);
        QCOMPARE(server.calls[0].imageSignature, QStringLiteral("(iiibiiay)"));
    }

    void mprisCancelsAPendingYoutubeRetry_data()
    {
        QTest::addColumn<QString>("command");
        QTest::newRow("Pause") << QStringLiteral("Pause");
        QTest::newRow("Stop") << QStringLiteral("Stop");
        QTest::newRow("PlayPause") << QStringLiteral("PlayPause");
    }

    void mprisCancelsAPendingYoutubeRetry()
    {
        QFETCH(QString, command);
        RadioRig rig;
        Mpris mpris(&rig.player);
        auto *controls = mpris.findChild<MprisPlayerAdaptor *>();
        QVERIFY(controls);
        const auto song = youtubeSong(1);
        rig.player.play(song, {song});
        Rig::settle();
        auto first = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(first);
        first->fail(QStringLiteral("Could not communicate with YouTube Music."));
        Rig::settle();
        QVERIFY(rig.player.isReconnecting());
        if (command == QStringLiteral("Stop")) controls->Stop();
        else if (command == QStringLiteral("PlayPause")) controls->PlayPause();
        else controls->Pause();
        QVERIFY(!rig.player.isReconnecting());
        QVERIFY(!rig.player.isPlaying());
        QVERIFY(!rig.player.isLoading());
    }

    void mediaToggleWhileLoadingWithdrawsPlay()
    {
        Rig rig;
        Mpris mpris(&rig.player);
        auto *controls = mpris.findChild<MprisPlayerAdaptor *>();
        QVERIFY(controls);
        const auto queue = makeQueue(1);
        rig.player.play(queue[0], queue);
        Rig::settle();
        auto pending = rig.core.take(QStringLiteral("playFile"));
        QVERIFY(pending);
        controls->PlayPause();
        pending->succeed();
        Rig::settle();
        QVERIFY(!rig.player.isPlaying());
        QVERIFY(!rig.core.sounding);
        controls->PlayPause();
        rig.finishLoading();
        QVERIFY(rig.core.sounding);
    }

    void mediaNextWhileLoadingKeepsTheRequestToPlay()
    {
        Rig rig;
        Mpris mpris(&rig.player);
        auto *controls = mpris.findChild<MprisPlayerAdaptor *>();
        QVERIFY(controls);
        const auto queue = makeQueue(3);
        rig.player.play(queue[0], queue);
        Rig::settle();
        auto first = rig.core.take(QStringLiteral("playFile"));
        QVERIFY(first);
        controls->Next();
        Rig::settle();
        auto second = rig.core.take(QStringLiteral("playFile"));
        QVERIFY(second);
        controls->Next();
        Rig::settle();
        auto last = rig.core.take(QStringLiteral("playFile"));
        QVERIFY(last);
        QCOMPARE(rig.player.currentSong().uri, queue[2].uri);
        QVERIFY(rig.player.isLoading());
        second->succeed();
        first->succeed();
        Rig::settle();
        QVERIFY(rig.player.isLoading());
        last->succeed();
        QTRY_VERIFY(rig.player.isPlaying());
        QCOMPARE(rig.player.currentSong().uri, queue[2].uri);
    }

    void mprisCanBrowseTheQueueWithoutStartingAudio()
    {
        Rig rig;
        Mpris mpris(&rig.player);
        auto *controls = mpris.findChild<MprisPlayerAdaptor *>();
        QVERIFY(controls);
        const auto queue = makeQueue(3);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.player.seek(5'000);
        controls->Pause();

        controls->Next();
        Rig::settle();
        QCOMPARE(rig.player.currentSong().uri, queue[1].uri);
        QCOMPARE(mpris.playbackStatus(), QStringLiteral("Paused"));
        QVERIFY(!rig.player.isLoading());
        QVERIFY(!rig.core.take(QStringLiteral("playFile")));
        QVERIFY(!rig.core.sounding);

        controls->Next();
        controls->Previous();
        Rig::settle();
        QCOMPARE(rig.player.currentSong().uri, queue[1].uri);
        QVERIFY(!rig.core.take(QStringLiteral("playFile")));
        QVERIFY(!rig.core.sounding);
        // Seek is parked on the selected occurrence, not sent to the old decoder.
        rig.player.seek(7'000);
        QCOMPARE(rig.core.position, 5'000u);
        controls->Play();
        rig.finishLoading();
        QCOMPARE(rig.core.position, 7'000u);
        QCOMPARE(mpris.playbackStatus(), QStringLiteral("Playing"));

        controls->Next();
        rig.finishLoading();
        QCOMPARE(rig.player.currentSong().uri, queue[2].uri);
        QVERIFY(rig.core.sounding);
    }

    void mprisReflectsPlaybackStateAndControls()
    {
        Rig rig;
        AudioShaping sound(&rig.core, &rig.settings, &rig.session);
        Mpris mpris(&rig.player, &sound);
        QCOMPARE(mpris.playbackStatus(), QStringLiteral("Stopped"));
        QVERIFY(!mpris.hasSong());

        const QList<Song> queue = makeQueue(3);
        rig.player.play(queue[0], queue);
        rig.finishLoading();

        QCOMPARE(mpris.playbackStatus(), QStringLiteral("Playing"));
        QVERIFY(mpris.hasSong());
        QVERIFY(mpris.canGoNext());
        QVERIFY(mpris.canSeek());
        const QVariantMap metadata = mpris.metadata();
        QCOMPARE(metadata.value(QStringLiteral("xesam:title")).toString(), queue[0].name);
        QCOMPARE(metadata.value(QStringLiteral("xesam:artist")).toStringList(), QStringList {queue[0].artists});
        QVERIFY(!metadata.contains(QStringLiteral("xesam:url")));
        mpris.setPlaybackRate(1.25);
        QCOMPARE(sound.tempo(), 1.25);
        QCOMPARE(mpris.playbackRate(), 1.25);

        rig.player.pause();
        QCOMPARE(mpris.playbackStatus(), QStringLiteral("Paused"));

        rig.player.resume();
        QCOMPARE(mpris.playbackStatus(), QStringLiteral("Playing"));
    }

    void mprisSeeksOnlyTheRequestedQueueOccurrence()
    {
        Rig rig;
        Mpris mpris(&rig.player);
        auto *controls = mpris.findChild<MprisPlayerAdaptor *>();
        QVERIFY(controls);
        const auto track = [&] {
            return mpris.metadata().value(u"mpris:trackid"_s).value<QDBusObjectPath>();
        };
        QSignalSpy seeks(&rig.player, &PlaybackController::seeked);
        const auto absent = track();
        QCOMPARE(absent.path(), u"/org/mpris/MediaPlayer2/TrackList/NoTrack"_s);
        controls->SetPosition(absent, 1'000'000);
        QCOMPARE(mpris.positionMicroseconds(), 0);
        QVERIFY(seeks.isEmpty());

        const auto list = makeQueue(2);
        rig.player.play(list.first(), list);
        rig.finishLoading();
        rig.player.addToQueue(list.last());
        controls->Next();
        rig.finishLoading();
        const auto request = track();
        QVERIFY(!request.path().isEmpty() && request != absent);
        QVERIFY(controls->canGoNext());
        QCOMPARE(rig.player.currentSong().uri, list.last().uri);
        controls->Next();
        rig.finishLoading();
        const auto playlist = track();
        QVERIFY(!playlist.path().isEmpty() && playlist != absent && playlist != request);
        QCOMPARE(rig.player.currentSong(), list.last());
        QVERIFY(!controls->canGoNext());
        controls->SetPosition(request, 5'000'000);
        Rig::settle();
        QVERIFY(seeks.isEmpty());
        QCOMPARE(mpris.positionMicroseconds(), 0);
        controls->SetPosition(playlist, 1'250'000);
        QTRY_COMPARE(seeks.count(), 1);
        QCOMPARE(mpris.positionMicroseconds(), 1'250'000);
        QCOMPARE(track().path(), playlist.path());
        controls->Previous();
        rig.finishLoading();
        QCOMPARE(track().path(), request.path());

        auto unknown = makeSong(u"unidentified"_s);
        unknown.instanceId = 0;
        rig.player.playSong(unknown);
        rig.finishLoading();
        QCOMPARE(track().path(), absent.path());
        controls->SetPosition(absent, 2'000'000);
        controls->SetPosition(playlist, 2'000'000);
        Rig::settle();
        QCOMPARE(seeks.count(), 1);
    }

    void mprisSeeksStayWithinTheTrack()
    {
        Rig rig;
        Mpris mpris(&rig.player, nullptr);
        auto *adaptor = mpris.findChild<MprisPlayerAdaptor *>();
        QVERIFY(adaptor);
        const QList<Song> queue = makeQueue(2);
        rig.core.duration = quint32(queue[0].durationMs);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        QVERIFY(mpris.canSeek());
        QTRY_COMPARE(rig.player.durationMs(), queue[0].durationMs);
        const qlonglong lengthUs = qlonglong(queue[0].durationMs) * 1000;
        const auto lastSeek = [&rig] {
            for (qsizetype i = rig.core.log.size() - 1; i >= 0; --i) {
                if (rig.core.log.at(i).startsWith(QLatin1StringView("seek "))) return rig.core.log.at(i);
            }
            return QString();
        };
        const auto seekCount = [&rig] {
            return std::count_if(rig.core.log.cbegin(), rig.core.log.cend(),
                                 [](const QString &entry) { return entry.startsWith(QLatin1StringView("seek ")); });
        };

        adaptor->Seek(30'000'000);
        QTRY_COMPARE(lastSeek(), QStringLiteral("seek 30000"));
        // an offset too large for an int seeks to the end, not somewhere before
        adaptor->Seek(std::numeric_limits<qlonglong>::max());
        QTRY_COMPARE(lastSeek(), QStringLiteral("seek %1").arg(queue[0].durationMs));
        adaptor->Seek(std::numeric_limits<qlonglong>::min());
        QTRY_COMPARE(lastSeek(), QStringLiteral("seek 0"));

        const QDBusObjectPath track = mpris.metadata().value(QStringLiteral("mpris:trackid")).value<QDBusObjectPath>();
        adaptor->SetPosition(track, 45'000'000);
        QTRY_COMPARE(lastSeek(), QStringLiteral("seek 45000"));
        // positions outside the track are ignored, as the specification asks
        const auto before = seekCount();
        adaptor->SetPosition(track, -1);
        adaptor->SetPosition(track, lengthUs + 1);
        adaptor->SetPosition(track, lengthUs + 999);
        adaptor->SetPosition(track, lengthUs + 1000);
        adaptor->SetPosition(track, std::numeric_limits<qlonglong>::max());
        adaptor->SetPosition(QDBusObjectPath(QStringLiteral("/org/mpris/MediaPlayer2/TrackList/NoTrack")), 1'000'000);
        QCoreApplication::processEvents();
        QCOMPARE(seekCount(), before);
        adaptor->SetPosition(track, lengthUs);
        QTRY_COMPARE(lastSeek(), QStringLiteral("seek %1").arg(queue[0].durationMs));
    }
#endif

    void lyricsSayWhoseTheyAreAndLeaveOutWhatIsNotSung()
    {
        const auto parsed = Lyrics::fromTtml(QStringLiteral(
            "<tt xmlns=\"http://www.w3.org/ns/ttml\" xmlns:ttm=\"http://www.w3.org/ns/ttml#metadata\"><body><div>"
            "<p begin=\"1s\" end=\"3s\"><span begin=\"1s\" end=\"2s\">夢</span><span begin=\"2s\" end=\"3s\">を</span>"
            "<span ttm:role=\"x-translation\" xml:lang=\"zh-CN\">梦</span><span ttm:role=\"x-roman\">yume wo</span>"
            "<span ttm:role=\"x-bg\"><span begin=\"2s\" end=\"3s\">(ah)</span><span ttm:role=\"x-roman\">aa</span></span>"
            "</p></div></body></tt>"));
        QVERIFY(parsed);
        QCOMPARE(parsed->lines.size(), 1);
        QCOMPARE(parsed->lines.first().words, QStringLiteral("夢を"));
        QCOMPARE(parsed->lines.first().background, QStringLiteral("ah"));

        // lyrics kept on this computer still say where they are from
        Lyrics kept = *parsed;
        kept.provider = QStringLiteral("AMLL TTML Database");
        QCOMPARE(Lyrics::fromTtml(QString::fromUtf8(kept.toTtml()))->provider, kept.provider);
        QCOMPARE(Lyrics::fromTtml(QString::fromUtf8(parsed->toTtml()))->provider, parsed->provider);

        // a gap between verses stays
        const auto plain = Lyrics::fromLrc(QStringLiteral("one\n\n\ntwo\n\n"));
        QVERIFY(plain && !plain->synchronized);
        QStringList lines;
        for (const auto &line : plain->lines) lines.append(line.words);
        QCOMPARE(lines, QStringList({QStringLiteral("one"), QString(), QStringLiteral("two")}));
    }

    void lyricsStartWhereTheSongIsSung_data()
    {
        QTest::addColumn<QString>("title");
        QTest::addColumn<QString>("artists");
        QTest::addColumn<QStringList>("lines");
        QTest::addColumn<QStringList>("sung");
        const auto list = [](auto... lines) { return QStringList {QString::fromUtf8(lines)...}; };
        QTest::newRow("a heading") << u"フォニイ"_s << u"ツミキ feat. 可不"_s
            << list("フォニイ - ツミキ/可不 (KAFU)", "この世で", "造花より") << list("この世で", "造花より");
        QTest::newRow("the other way round") << u"Lemon"_s << u"米津玄師"_s << list("米津玄師 - Lemon", "夢ならば")
            << list("夢ならば");
        QTest::newRow("under another spelling") << u"丸ノ内サディスティック"_s << u"椎名林檎"_s
            << list("丸の内サディスティック (丸内虐待狂) - 椎名林檎 (しいな りんご)", "词：椎名林檎", "報酬は") << list("報酬は");
        QTest::newRow("who made it") << u"Dynamite"_s << u"BTS (방탄소년단)"_s
            << list("Dynamite - BTS (防弹少年团)", "Lyrics by：David Stewart/Jessica Agombar", "Composed by：David Stewart",
                    "Fender Rhodes：David Stewart", "Synth Bass：David Stewart", "'Cause I-I-I'm in the stars tonight", "Life is dynamite",
                    "OP: Sony Music Publishing", "未经著作权人许可 不得翻唱翻录或使用")
            << list("'Cause I-I-I'm in the stars tonight", "Life is dynamite");
        QTest::newRow("in brackets") << u"うた"_s << u"ひと"_s << list("（作詞・作曲：ひと）", "うたう") << list("うたう");
        QTest::newRow("what is sung stays") << u"Duet"_s << u"A, B"_s
            << list("A: I said hello", "B: you said goodbye", "Music, music: play on", "Stay - with me")
            << list("A: I said hello", "B: you said goodbye", "Music, music: play on", "Stay - with me");
        QTest::newRow("nothing else") << u"Song"_s << u"Singer"_s << list("作曲：Singer") << list("作曲：Singer");
    }

    void lyricsStartWhereTheSongIsSung()
    {
        QFETCH(QString, title);
        QFETCH(QString, artists);
        QFETCH(QStringList, lines);
        QFETCH(QStringList, sung);
        Lyrics lyrics;
        for (const auto &line : lines) lyrics.lines.append({0, 0, line, {}});
        lyrics.dropCredits(title, artists);
        QStringList left;
        for (const auto &line : lyrics.lines) left.append(line.words);
        QCOMPARE(left, sung);
    }

    void lyricsThatWereFoundAreKeptOnDisk()
    {
        RadioRig rig;
        rig.settings.setExternalLyricsEnabled(true);
        const QString directory = rig.directory.filePath(QStringLiteral("lyrics"));
        rig.player.setLyricsDirectory(directory);
        const Song song = youtubeSong(21);
        const auto answer = [&rig](const QString &reply) {
            const auto request = rig.core.take(QStringLiteral("youtubeRequest"));
            QVERIFY(request);
            if (reply.isNull()) request->fail(QStringLiteral("offline"));
            else request->succeed(reply);
            Rig::settle();
        };
        const auto found = QStringLiteral(R"({"provider":"Kugou","syncedLyrics":"[00:01.00]<00:01.00>kept <00:01.50>words"})");

        // not while someone gave no answer
        rig.player.play(song, {song});
        answer(QString());
        answer(QStringLiteral("{}"));
        QTRY_VERIFY(!rig.player.isLoadingLyrics());
        QVERIFY(QDir(directory).isEmpty());

        rig.player.play(youtubeSong(22), {youtubeSong(22)});
        answer(QStringLiteral("{}"));
        answer(QStringLiteral("{}"));
        rig.player.play(song, {song});
        answer(QStringLiteral("{}"));
        answer(found);
        QTRY_COMPARE(rig.player.lyricsProvider(), QStringLiteral("Kugou"));
        QCOMPARE(QDir(directory).entryList(QDir::Files).size(), 2);

        // by another run of the app
        PlaybackController again(&rig.core, &rig.session, &rig.settings, &rig.errors, nullptr, true);
        again.setLyricsDirectory(directory);
        again.play(song, {song});
        QCOMPARE(again.lyricsProvider(), QStringLiteral("Kugou"));
        QVERIFY(again.lyricsSynchronized());
        // and that there are none
        again.play(youtubeSong(22), {youtubeSong(22)});
        QVERIFY(!again.isLoadingLyrics());
        QVERIFY(!again.hasLyrics());
        QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));

        // but not under other settings, nor once they are to be found again
        again.play(song, {song});
        rig.settings.setWordLyrics(false);
        QVERIFY(again.isLoadingLyrics());
        LyricsStore store;
        store.setDirectory(directory);
        store.store(QStringLiteral("key"), song, {"{}", true, 1000});
        QVERIFY(store.load(QStringLiteral("key"), song.uri));
        QVERIFY(!store.load(QStringLiteral("other"), song.uri));
        store.forget(song.uri);
        QVERIFY(!store.load(QStringLiteral("key"), song.uri));
        QCOMPARE(QDir(directory).entryList(QDir::Files).size(), 1);
        store.clear();
        QVERIFY(QDir(directory).isEmpty());
    }

    void songsAreFoundByALineOfTheirLyrics()
    {
        QCOMPARE(LyricsSearch::plain(QStringLiteral("Don’t  stop—Me, now!")), QStringLiteral("dont stop me now"));
        QCOMPARE(LyricsSearch::plain(QStringLiteral("夢ならば どれほど、よかった ラララ OK go")),
                 QStringLiteral("夢ならばどれほどよかったらららok go"));
        QVERIFY(LyricsSearch::isEnough(QStringLiteral("夢な")));
        QVERIFY(!LyricsSearch::isEnough(QStringLiteral("the")));

        Lyrics lyrics;
        lyrics.synchronized = true;
        for (const auto &words : {"First, the line", "Dreams & <you>", "", "ただ 夢を", "見ていた"}) {
            LyricLine line;
            line.words = QString::fromUtf8(words);
            line.startTimeMs = quint32(1000 * (lyrics.lines.size() + 1));
            line.rest = line.words.isEmpty();
            lyrics.lines.append(line);
        }
        const auto document = LyricsSearch::document(youtubeSong(1), lyrics);
        const auto find = [&](const char *query) {
            return LyricsSearch::match(document, LyricsSearch::plain(QString::fromUtf8(query)));
        };
        auto match = find("FIRST THE");
        QVERIFY(match);
        QCOMPARE(match->hit, QStringLiteral("First, the"));
        QCOMPARE(match->after, QStringLiteral(" line"));
        // over the end of a line, and not from the middle of a word
        match = find("line dreams");
        QVERIFY(match);
        QCOMPARE(match->before + u'|' + match->hit + u'|' + match->after, QStringLiteral("First, the |line|"));
        QVERIFY(!find("reams"));
        match = find("ダ夢ヲ見て");
        QVERIFY(match);
        QCOMPARE(match->before + u'|' + match->hit + u'|' + match->after, QStringLiteral("た|だ 夢を|"));
        QCOMPARE(document.lines.at(match->line).startMs, 4000u);

        Rig rig;
        const QString directory = rig.directory.filePath(QStringLiteral("lyrics"));
        LyricsStore store;
        store.setDirectory(directory);
        store.store(QStringLiteral("youtube:track:") + youtubeSong(1).spotifyId() + QStringLiteral("|1"), youtubeSong(1),
                    {R"({"provider":"Kugou","syncedLyrics":"[00:01.00]Nothing\n[00:20.00]Like a <river> runs"})", true, 60'000});
        // kept by a version that didn't say whose they were
        QFile old(directory + QStringLiteral("/old.lyrics"));
        QVERIFY(old.open(QIODevice::WriteOnly));
        old.write(qCompress(QJsonDocument(QJsonObject {
            {QStringLiteral("key"), QString(youtubeSong(2).uri + QStringLiteral("|1"))}, {QStringLiteral("at"), 1},
            {QStringLiteral("external"), true},
            {QStringLiteral("reply"), QStringLiteral(R"({"provider":"LRCLIB","plainLyrics":"River\nof dreams"})")},
        }).toJson()));
        old.close();

        PlayHistory history {QString {}};
        LyricsSearch search(&rig.player, nullptr, &history, directory);
        search.setQuery(QStringLiteral("river"));
        QTRY_COMPARE(search.count(), 1);
        QCOMPARE(search.songs()->at(0).uri, youtubeSong(1).uri);
        const auto line = search.lines().first().toMap();
        QCOMPARE(line.value(QStringLiteral("before")).toString(), QStringLiteral("Like a &lt;"));
        QCOMPARE(line.value(QStringLiteral("hit")).toString(), QStringLiteral("river"));
        QVERIFY(line.value(QStringLiteral("timed")).toBool());

        // the line plays, half a second ahead
        search.playLine(0);
        QCOMPARE(rig.player.currentSong().uri, youtubeSong(1).uri);
        QCOMPARE(rig.player.livePositionMs(), 19'500);

        // a song that was heard is known by its uri alone
        history.record(youtubeSong(2), QDateTime::currentDateTime(), 60'000);
        search.setQuery({});
        QCOMPARE(search.count(), 0);
        search.setQuery(QStringLiteral("rive"));
        QTRY_COMPARE(search.count(), 2);
        QCOMPARE(search.songs()->at(0).uri, youtubeSong(2).uri);
        QVERIFY(!search.lines().first().toMap().value(QStringLiteral("timed")).toBool());
        search.setQuery(QStringLiteral("r"));
        QCOMPARE(search.count(), 0);
    }

    void otherLyricsCanBeChosen()
    {
        RadioRig rig;
        const QByteArray previousData = qgetenv("XDG_DATA_HOME");
        const auto restore = qScopeGuard([&] {
            if (previousData.isNull()) qunsetenv("XDG_DATA_HOME");
            else qputenv("XDG_DATA_HOME", previousData);
        });
        qputenv("XDG_DATA_HOME", QFile::encodeName(rig.directory.path()));
        LyricsFinder finder(&rig.player, &rig.core, &rig.settings);
        const Song song = youtubeSong(31);
        rig.player.play(song, {song});
        rig.core.take(QStringLiteral("youtubeRequest"))->succeed(
            QStringLiteral(R"({"lines":[{"text":"shown","startMs":500}],"timed":true,"source":"Primary"})"));
        QTRY_VERIFY(rig.player.hasLyrics());

        // the sources are asked only once they are turned on
        finder.find(song.name, song.artists);
        QVERIFY(!finder.isSearching());
        QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));
        rig.settings.setExternalLyricsEnabled(true);
        Rig::settle();
        while (const auto request = rig.core.take(QStringLiteral("youtubeRequest"))) request->succeed(QStringLiteral("{}"));
        rig.settings.setWordLyrics(false);
        Rig::settle();
        rig.core.take(QStringLiteral("youtubeRequest"))->succeed(
            QStringLiteral(R"({"lines":[{"text":"shown","startMs":500}],"timed":true,"source":"Primary"})"));
        QTRY_VERIFY(rig.player.hasLyrics());

        finder.find(QStringLiteral(" Another name "), song.artists);
        QVERIFY(finder.isSearching());
        const auto request = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(request);
        const auto query = QJsonDocument::fromJson(request->argument.toUtf8()).object();
        QCOMPARE(query.value(QStringLiteral("operation")).toString(), QStringLiteral("lyrics_candidates"));
        QCOMPARE(query.value(QStringLiteral("title")).toString(), QStringLiteral("Another name"));
        QCOMPARE(query.value(QStringLiteral("known")).toObject().value(QStringLiteral("lines")).toArray().size(), 1);
        request->succeed(QStringLiteral(R"({"items":[
            {"provider":"LyricsPlus","sync":"line","syncedLyrics":"[00:01.00]chosen\n[00:02.00]words"},
            {"provider":"LRCLIB","sync":"none","plainLyrics":"only\n\nwords","different":true},
            {"provider":"Kugou","sync":"none"}],"unreachable":["NetEase"]})"));
        QTRY_VERIFY(finder.hasSearched());
        QCOMPARE(finder.results().size(), 2);
        QCOMPARE(finder.results().at(0).toMap().value(QStringLiteral("sync")).toString(), QStringLiteral("line"));
        QCOMPARE(finder.results().at(0).toMap().value(QStringLiteral("preview")).toString(), QStringLiteral("chosen\nwords"));
        QVERIFY(finder.results().at(1).toMap().value(QStringLiteral("different")).toBool());
        QCOMPARE(finder.unreachable(), QStringList(QStringLiteral("NetEase")));

        QVERIFY(finder.use(0));
        QTRY_COMPARE(rig.player.lyricsProvider(), QStringLiteral("LyricsPlus"));
        QVERIFY(rig.player.hasLocalLyrics());
        QCOMPARE(rig.player.shownLyrics()->lines.first().words, QStringLiteral("chosen"));
        QVERIFY(finder.use(1));
        QTRY_VERIFY(!rig.player.lyricsSynchronized());
        QCOMPARE(rig.player.shownLyrics()->lines.size(), 3);
        rig.player.detachLocalLyrics();
        QVERIFY(!rig.player.hasLocalLyrics());

        // they were of the song that played
        rig.player.play(youtubeSong(32), {youtubeSong(32)});
        QVERIFY(!finder.hasSearched());
        QVERIFY(!finder.use(0));
    }

    void externalLyricsReloadsAndReusesCachedWordTimings()
    {
        const QByteArray ttmlJson = QByteArrayLiteral(
            "{\"provider\":\"PetitLyrics\",\"syncedLyrics\":"
            "\"<tt xmlns=\\\"http://www.w3.org/ns/ttml\\\"><body><div>"
            "<p begin=\\\"1000ms\\\" end=\\\"2500ms\\\">"
            "<span begin=\\\"0ms\\\" end=\\\"500ms\\\">夢</span>"
            "<span begin=\\\"500ms\\\" end=\\\"1500ms\\\">を見る</span>"
            "</p></div></body></tt>\"}");
        const auto parsed = Lyrics::fromLrclib(ttmlJson, 200'000);
        QVERIFY(parsed.has_value());
        QCOMPARE(parsed->provider, QStringLiteral("PetitLyrics"));
        QVERIFY(parsed->synchronized);
        QCOMPARE(parsed->lines.size(), 1);
        QCOMPARE(parsed->lines.first().timings.size(), 2);

        LyricsModel model;
        model.setLines(parsed->lines);
        QCOMPARE(model.data(model.index(0), LyricsModel::HasWordTimingsRole).toBool(), true);
        QCOMPARE(parsed->wordIndex(0, 1250), 0);
        QCOMPARE(parsed->wordIndex(0, 1750), 1);

        RadioRig rig;
        rig.settings.setExternalLyricsEnabled(true);
        rig.settings.setExternalLyricsSecondary(false);
        Song song = youtubeSong(7);
        rig.player.play(song, {song});

        auto primary = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(primary);
        primary->succeed(QStringLiteral(R"({"lines":[{"text":"Plain only"}],"timed":false,"source":"YouTube Music"})"));
        Rig::settle();
        auto fallback1 = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(fallback1);
        fallback1->succeed(QStringLiteral(R"({"plainLyrics":"Plain alt","provider":"LRCLIB"})"));
        QTRY_VERIFY(!rig.player.isLoadingLyrics());
        QCOMPARE(rig.player.lyricsSynchronized(), false);

        // Turning secondary providers on reloads even when LRCLIB had answered before.
        rig.settings.setExternalLyricsSecondary(true);
        Rig::settle();
        auto primary2 = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(primary2);
        primary2->succeed(QStringLiteral(R"({"lines":[{"text":"Plain only"}],"timed":false,"source":"YouTube Music"})"));
        Rig::settle();
        auto fallback2 = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(fallback2);
        fallback2->succeed(QString::fromUtf8(ttmlJson));
        QTRY_COMPARE(rig.player.lyricsProvider(), QStringLiteral("PetitLyrics"));
        QVERIFY(rig.player.lyricsSynchronized());

        // Playing the same song again reuses in-memory cache without re-querying providers.
        Song other = youtubeSong(8);
        rig.player.play(other, {other});
        if (auto pOther = rig.core.take(QStringLiteral("youtubeRequest"))) pOther->succeed(QStringLiteral("{}"));
        Rig::settle();
        if (auto fOther = rig.core.take(QStringLiteral("youtubeRequest"))) fOther->succeed(QStringLiteral("{}"));
        QTRY_VERIFY(!rig.player.isLoadingLyrics());

        rig.player.play(song, {song});
        Rig::settle();
        QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));
        QCOMPARE(rig.player.lyricsProvider(), QStringLiteral("PetitLyrics"));
        QVERIFY(rig.player.lyricsSynchronized());
    }

    void moveQueuedSongToReordersUpcomingPreservingShuffleAndCurrent()
    {
        Rig rig;
        const QList<Song> queue = makeQueue(4);
        rig.player.play(queue[0], queue);
        rig.finishLoading();

        QCOMPARE(rig.player.upNext()->count(), 3);
        QVERIFY(rig.player.canMoveQueuedSongTo(queue[3], 0));
        rig.player.moveQueuedSongTo(queue[3], 0);
        QCOMPARE(rig.player.currentSong().instanceId, queue[0].instanceId);
        QCOMPARE(rig.player.upNext()->at(0).instanceId, queue[3].instanceId);
        QCOMPARE(rig.player.upNext()->at(1).instanceId, queue[1].instanceId);
        QCOMPARE(rig.player.upNext()->at(2).instanceId, queue[2].instanceId);

        const QList<Song> baseOrder = rig.player.activeQueue();
        rig.player.toggleShuffle();
        QVERIFY(rig.player.isShuffleEnabled());
        const Song lastUpNext = rig.player.upNext()->at(2);
        rig.player.moveQueuedSongTo(lastUpNext, 0);
        QCOMPARE(rig.player.upNext()->at(0).instanceId, lastUpNext.instanceId);
        QCOMPARE(rig.player.currentSong().instanceId, queue[0].instanceId);
        // Editing the shuffled order leaves the underlying linear queue intact.
        rig.player.toggleShuffle();
        QCOMPARE(rig.player.activeQueue(), baseOrder);
    }

    void youtubePlaybackArtworkUpgradeAndHistoryTracking()
    {
        RadioRig rig;
#if defined(SWIFTIFY_HAS_DBUS) && defined(Q_OS_LINUX)
        Mpris mpris(&rig.player);
#endif
        rig.player.setYoutubeSignedIn(true);
        rig.player.setYoutubeHistoryDelayMs(25);
        Song song = youtubeSong(42);
        song.artworkUrl = QUrl(QStringLiteral("https://i.ytimg.com/vi/video_42/default.jpg"));
        QSignalSpy songChanged(&rig.player, &PlaybackController::currentSongChanged);
        QSignalSpy artworkChanged(&rig.player, &PlaybackController::currentArtworkChanged);
        QSignalSpy historyRecorded(&rig.player, &PlaybackController::youtubeHistoryRecorded);

        rig.player.play(song, {song});
        QCOMPARE(songChanged.count(), 1);
        QCOMPARE(rig.player.currentArtworkUrl(), song.artworkUrl);

        if (auto lyricReq = rig.core.take(QStringLiteral("youtubeRequest"))) {
            lyricReq->succeed(QStringLiteral("{}"));
        }
        const QUrl videoArtwork(QStringLiteral("https://lh3.googleusercontent.com/hi-res=w640-h360-l90-rj"));
        rig.core.streamFormat = QJsonObject {
            {QStringLiteral("codec"), QStringLiteral("Opus")},
            {QStringLiteral("bitrate"), 135000},
            {QStringLiteral("sampleRate"), 48000},
            {QStringLiteral("itag"), 251},
            {QStringLiteral("artworkUrl"), videoArtwork.toString()},
        };
        const auto playCall = rig.core.take(QStringLiteral("playTrack"));
        QVERIFY(playCall);
        playCall->succeed();
        Rig::settle();

        QCOMPARE(songChanged.count(), 1);
        QVERIFY(artworkChanged.count() >= 2);
        QCOMPARE(rig.player.currentArtworkUrl(), videoArtwork);
#if defined(SWIFTIFY_HAS_DBUS) && defined(Q_OS_LINUX)
        QCOMPARE(mpris.metadata().value(QStringLiteral("mpris:artUrl")).toString(), videoArtwork.toString());
#endif

        QTRY_VERIFY(std::any_of(rig.core.pending.cbegin(), rig.core.pending.cend(), [](const auto &call) {
            return call->name == QLatin1StringView("youtubeRequest");
        }));
        const auto historyReq = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(historyReq);
        const QJsonObject payload = QJsonDocument::fromJson(historyReq->argument.toUtf8()).object();
        QCOMPARE(payload.value(QStringLiteral("operation")).toString(), QStringLiteral("recordHistory"));
        QCOMPARE(payload.value(QStringLiteral("id")).toString(), song.spotifyId());
        historyReq->succeed(QStringLiteral(R"({"recorded":true})"));
        QTRY_COMPARE(historyRecorded.count(), 1);

        // Pausing and resuming the same playback instance must not record twice.
        rig.player.pause();
        rig.player.resume();
        QTest::qWait(40);
        QCOMPARE(historyRecorded.count(), 1);
    }

#if defined(SWIFTIFY_HAS_DBUS) && defined(Q_OS_LINUX)
    // the waveform and tempo follow the song playing, not the one before;
    // a YouTube Music song heard whole is kept and shows whole next time
    void theWaveformFollowsTheSongAndIsKeptOnceWhole()
    {
        RadioRig rig;
        const auto reply = [&rig](qint64 generation, const QByteArray &peaks, double bpm, bool complete) {
            rig.core.analysisReply = QString::fromUtf8(QJsonDocument(QJsonObject {
                {QStringLiteral("generation"), generation},
                {QStringLiteral("bucketMs"), 50},
                {QStringLiteral("peaks"), QString::fromLatin1(peaks.toBase64())},
                {QStringLiteral("bpm"), bpm > 0 ? QJsonValue(bpm) : QJsonValue()},
                {QStringLiteral("complete"), complete},
                {QStringLiteral("tempoComplete"), complete && bpm > 0},
            }).toJson(QJsonDocument::Compact));
        };
        // the song before, still in the core
        reply(5, QByteArray(40, char(200)), 90, true);
        SongAnalysis analysis(&rig.player, &rig.core, &rig.settings, rig.directory.filePath(QStringLiteral("waveforms")));
        QVERIFY(rig.core.analysesWaveform && rig.core.analysesTempo);
        Song song = youtubeSong(1);
        song.durationMs = 10'000;
        rig.player.play(song, {song});
        analysis.poll();
        QVERIFY(!analysis.isAvailable());

        // the core begins this one: the first two seconds heard
        QByteArray peaks(200, 0);
        for (int at = 0; at < 40; ++at) peaks[at] = char(100 + at);
        reply(6, peaks, 0, false);
        analysis.poll();
        QVERIFY(analysis.isAvailable());
        QVERIFY(!analysis.isComplete());
        QCOMPARE(analysis.bpm(), 0.0);
        // a waveform that cannot be this song's is passed over
        reply(7, QByteArray(400, char(9)), 0, false);
        analysis.poll();
        QCOMPARE(analysis.peaks(), peaks);

        peaks.fill(char(180));
        reply(6, peaks, 128.4, true);
        analysis.poll();
        QVERIFY(analysis.isComplete());
        QCOMPARE(analysis.bpm(), 128.4);

        // another song, then this one again: whole from the start
        Song other = youtubeSong(2);
        other.durationMs = 5'000;
        rig.player.play(other, {other});
        QVERIFY(!analysis.isAvailable());
        rig.player.play(song, {song});
        QVERIFY(analysis.isComplete());
        QCOMPARE(analysis.peaks(), peaks);
        QVERIFY(std::abs(analysis.bpm() - 128.4) < 0.01);

        // either goes without the other
        QSignalSpy changed(&analysis, &SongAnalysis::changed);
        rig.settings.setWaveform(false);
        QCOMPARE(changed.count(), 1);
        QVERIFY(!rig.core.analysesWaveform && rig.core.analysesTempo);
        QVERIFY(!analysis.isAvailable());
        QVERIFY(analysis.bpm() > 0);
        rig.settings.setWaveform(true);
        rig.settings.setTempoAnalysis(false);
        QVERIFY(rig.core.analysesWaveform && !rig.core.analysesTempo);
        QCOMPARE(analysis.peaks(), peaks);
        QCOMPARE(analysis.bpm(), 0.0);

        // a song heard whole without its tempo is kept all the same, and
        // once the tempo is asked for, it is found the next time
        rig.player.play(other, {other});
        const QByteArray others(100, char(50));
        reply(8, others, 0, true);
        analysis.poll();
        QVERIFY(analysis.isComplete());
        rig.settings.setTempoAnalysis(true);
        rig.player.play(song, {song});
        rig.player.play(other, {other});
        QVERIFY(analysis.isComplete());
        QCOMPARE(analysis.bpm(), 0.0);
        // the waveform kept stays whole while the song plays anew
        QByteArray start(100, 0);
        start[0] = char(50);
        reply(9, start, 0, false);
        analysis.poll();
        QCOMPARE(analysis.peaks(), others);
        reply(9, others, 99, true);
        analysis.poll();
        QCOMPARE(analysis.bpm(), 99.0);
        rig.player.play(song, {song});
        rig.player.play(other, {other});
        QCOMPARE(analysis.bpm(), 99.0);

        // with both off, nothing is shown and nothing is worked out
        rig.settings.setWaveform(false);
        rig.settings.setTempoAnalysis(false);
        QVERIFY(!rig.core.analysesWaveform && !rig.core.analysesTempo);
        QVERIFY(!analysis.isAvailable());
    }

    void waveformBarsTakeTheLoudestStepUnderThem()
    {
        QByteArray peaks;
        peaks.append(char(0)).append(char(0)).append(char(255)).append(char(1)).append(char(128)).append(char(0));
        // three bars over six steps of 50 ms
        const QList<double> bars = WaveformItem::bars(peaks, 50, 0, 3);
        QCOMPARE(bars.size(), 3);
        QCOMPARE(bars[0], -1.0);
        QCOMPARE(bars[1], 1.0);
        QVERIFY(std::abs(bars[2] - std::pow(127 / 254.0, 2)) < 1e-9);
        // a song longer than what is known leaves the rest unheard
        const QList<double> longer = WaveformItem::bars(peaks, 50, 600, 4);
        QCOMPARE(longer.last(), -1.0);
        QVERIFY(WaveformItem::bars({}, 50, 0, 3).isEmpty());
    }

    // nothing heard while history is paused, or with it turned off, goes
    // to YouTube Music, not even once it resumes before the song ends
    void youtubeHistoryWaitsOutAPause()
    {
        RadioRig rig;
        rig.player.setYoutubeSignedIn(true);
        rig.player.setYoutubeHistoryDelayMs(25);
        HistoryPause pause(&rig.settings);
        QSignalSpy historyRecorded(&rig.player, &PlaybackController::youtubeHistoryRecorded);
        const auto sentHistory = [&rig] {
            return std::any_of(rig.core.pending.cbegin(), rig.core.pending.cend(), [](const auto &call) {
                return call->name == QLatin1StringView("youtubeRequest")
                    && call->argument.contains(QLatin1StringView("recordHistory"));
            });
        };
        const auto start = [&rig](const Song &song) {
            rig.player.play(song, {song});
            if (auto lyrics = rig.core.take(QStringLiteral("youtubeRequest"))) lyrics->succeed(QStringLiteral("{}"));
            const auto playCall = rig.core.take(QStringLiteral("playTrack"));
            QVERIFY(playCall);
            playCall->succeed();
            Rig::settle();
        };

        pause.pauseFor(60);
        start(youtubeSong(1));
        QTest::qWait(80);
        QVERIFY(!sentHistory());
        // resumed before the song ends: this play still stays out
        pause.resume();
        QTest::qWait(80);
        QVERIFY(!sentHistory());

        // turned off in the settings: the same
        rig.settings.setYoutubeHistory(false);
        start(youtubeSong(2));
        QTest::qWait(80);
        QVERIFY(!sentHistory());
        QCOMPARE(historyRecorded.count(), 0);

        // back on, the next song is sent as before
        rig.settings.setYoutubeHistory(true);
        start(youtubeSong(3));
        QTRY_VERIFY(sentHistory());
    }
#endif

    void incrementalPlaylistAppendScalesCleanly()
    {
        QList<Song> initial;
        QList<Song> extra;
        for (int i = 0; i < 1000; ++i) initial.append(makeSong(QStringLiteral("A%1").arg(i)));
        for (int i = 0; i < 1000; ++i) extra.append(makeSong(QStringLiteral("B%1").arg(i)));

        SongListModel resetModel;
        resetModel.setSongs(initial);
        QElapsedTimer resetTimer;
        resetTimer.start();
        resetModel.setSongs(initial + extra);
        const qint64 resetNs = resetTimer.nsecsElapsed();
        QCOMPARE(resetModel.count(), 2000);

        SongListModel appendModel;
        appendModel.setSongs(initial);
        QSignalSpy insertSpy(&appendModel, &QAbstractItemModel::rowsInserted);
        QSignalSpy appendResetSpy(&appendModel, &QAbstractItemModel::modelReset);
        QElapsedTimer appendTimer;
        appendTimer.start();
        appendModel.appendSongs(extra);
        const qint64 appendNs = appendTimer.nsecsElapsed();
        qInfo().nospace() << "Playlist 1k->2k update: setSongs=" << resetNs / 1000 << "us, appendSongs=" << appendNs / 1000 << "us";
        SongListModel resetPages;
        QElapsedTimer resetPageTimer;
        resetPageTimer.start();
        QList<Song> cumulative;
        for (int p = 0; p < 20; ++p) {
            for (int j = 0; j < 100; ++j) cumulative.append(makeSong(QStringLiteral("P%1").arg(p * 100 + j)));
            resetPages.setSongs(cumulative);
        }
        const qint64 multiPageResetUs = resetPageTimer.nsecsElapsed() / 1000;

        SongListModel appendPages;
        QElapsedTimer appendPageTimer;
        appendPageTimer.start();
        for (int p = 0; p < 20; ++p) {
            QList<Song> page;
            for (int j = 0; j < 100; ++j) page.append(makeSong(QStringLiteral("Q%1").arg(p * 100 + j)));
            appendPages.appendSongs(page);
        }
        const qint64 multiPageAppendUs = appendPageTimer.nsecsElapsed() / 1000;
        qInfo().nospace() << "Playlist 20x100->2k pages: setSongs=" << multiPageResetUs << "us, appendSongs=" << multiPageAppendUs << "us";
        QCOMPARE(resetPages.count(), 2000);
        QCOMPARE(appendPages.count(), 2000);
        QCOMPARE(appendModel.count(), 2000);
        QCOMPARE(insertSpy.count(), 1);
        QCOMPARE(appendResetSpy.count(), 0);
        QCOMPARE(appendModel.at(1999).name, QStringLiteral("B999"));
    }

    void externalLyricsProviderOrderBareSecondsTtmlAndSeekSignal()
    {
        // Bare-seconds TTML (Apple Music / lrc.red) parses word timings cleanly,
        // while timing="None" stays unsynchronized.
        const auto bare = Lyrics::fromTtml(QStringLiteral(
            "<tt xmlns=\"http://www.w3.org/ns/ttml\" xmlns:itunes=\"http://lrc.red\" itunes:timing=\"Word\"><body><div>"
            "<p begin=\"0.789\" end=\"3.500\">"
            "<span begin=\"0.789\" end=\"1.500\">Hello </span>"
            "<span begin=\"1.500\" end=\"3.500\">world</span>"
            "</p></div></body></tt>"));
        QVERIFY(bare.has_value());
        QVERIFY(bare->synchronized);
        QCOMPARE(bare->lines.size(), 1);
        QCOMPARE(bare->lines.first().startTimeMs, 789u);
        QCOMPARE(bare->lines.first().timings.size(), 2);
        QCOMPARE(bare->lines.first().timings.first().startTimeMs, 789u);
        QCOMPARE(bare->lines.first().timings.last().endTimeMs, 3500u);

        const auto untimed = Lyrics::fromTtml(QStringLiteral(
            "<tt xmlns=\"http://www.w3.org/ns/ttml\" timing=\"None\"><body><div>"
            "<p>Plain line only</p></div></body></tt>"));
        QVERIFY(untimed.has_value());
        QVERIFY(!untimed->synchronized);

        RadioRig rig;
        // Reordering and toggling individual providers updates activeExternalLyricsProviders().
        const QStringList usual = Settings::defaultExternalLyricsProviders();
        QCOMPARE(rig.settings.externalLyricsOrder().size(), Settings::allExternalLyricsProviders().size());
        QCOMPARE(rig.settings.activeExternalLyricsProviders(), usual);
        const QString second = usual.at(1);
        rig.settings.moveExternalLyricsProvider(second, -1);
        QCOMPARE(rig.settings.activeExternalLyricsProviders().first(), second);
        rig.settings.setExternalLyricsProviderEnabled(QStringLiteral("paxsenix"), true);
        QVERIFY(rig.settings.activeExternalLyricsProviders().contains(QStringLiteral("paxsenix")));
        rig.settings.setExternalLyricsProviderEnabled(second, false);
        QVERIFY(!rig.settings.activeExternalLyricsProviders().contains(second));
        rig.settings.resetExternalLyricsProviders();
        QCOMPARE(rig.settings.activeExternalLyricsProviders(), usual);

        // Seek emits seeked() so lyrics panels immediately resume auto-follow.
        Song song = youtubeSong(9);
        rig.player.play(song, {song});
        if (auto playReq = rig.core.take(QStringLiteral("playTrack"))) playReq->succeed();
        if (auto pReq = rig.core.take(QStringLiteral("youtubeRequest"))) pReq->succeed(QStringLiteral("{}"));
        Rig::settle();
        if (auto fReq = rig.core.take(QStringLiteral("youtubeRequest"))) fReq->succeed(QStringLiteral("{}"));
        QTRY_VERIFY(rig.player.isPlaying());

        QSignalSpy seekSpy(&rig.player, &PlaybackController::seeked);
        rig.player.seek(30'000);
        if (auto seekReq = rig.core.take(QStringLiteral("seek"))) seekReq->succeed();
        QTRY_COMPARE(seekSpy.count(), 1);
    }

    void localSeekSyncsClockRevisionAndTempoBoundary()
    {
        Rig rig;
        rig.core.localClock = true;
        rig.core.clockRevision = 1;
        rig.core.duration = 200'000;
        Song song = makeSong(QStringLiteral("clocked"));
        song.uri = QUrl::fromLocalFile(rig.directory.filePath(QStringLiteral("clocked.flac"))).toString();
        QFile lyrics(rig.directory.filePath(QStringLiteral("clocked.lrc")));
        QVERIFY(lyrics.open(QIODevice::WriteOnly));
        lyrics.write("[00:01.00]one\n[00:05.05]two\n");
        lyrics.close();

        rig.player.play(song, {song});
        rig.finishLoading();
        QVERIFY(rig.player.hasLyrics());

        // Seek advances local clock revision; lyricPlayheadMs must immediately track
        // the new revision without waiting for the 33 ms poll tick.
        rig.player.seek(5'000);
        QCOMPARE(rig.core.clockRevision, 2u);
        rig.core.position = 5'025;
        QCOMPARE(rig.player.lyricPlayheadMs(), 5025.0);

        // At 2.0x tempo, a 50 ms media boundary is 25 ms wall-time away (<= 33 ms poll),
        // so m_lyricBoundary arms and fires promptly when the audible clock crosses it.
        rig.player.setPlaybackTempo(2.0);
        QCOMPARE(rig.player.playbackTempo(), 2.0);
        rig.core.position = 5'060;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.activeLyricIndex(), 1, 500);
    }

    void invalidatingAudioOutputMidLoadOrReconnectClearsLoadingAndRetry()
    {
        // Case 1: unplug while loading must clear spinner and never auto-play.
        {
            Rig rig;
            const auto queue = makeQueue(1);
            rig.player.play(queue[0], queue);
            Rig::settle();
            auto load = rig.core.take(QStringLiteral("playFile"));
            QVERIFY(load);
            QVERIFY(rig.player.isLoading());

            rig.player.invalidateAudioOutput();
            QVERIFY(!rig.player.isLoading());
            QVERIFY(!rig.player.isPlaying());
            QCOMPARE(rig.session.status(), QStringLiteral("Paused"));
            load->succeed();
            Rig::settle();
            QVERIFY(!rig.player.isPlaying());
            QVERIFY(!rig.core.sounding);

            rig.player.resume();
            Rig::settle();
            auto restart = rig.core.take(QStringLiteral("restartAudioOutput"));
            QVERIFY(restart);
            restart->succeed();
            rig.finishLoading();
            QVERIFY(rig.player.isPlaying());
        }

        // Case 2: unplug while reconnecting must cancel the retry timer.
        {
            RadioRig rig;
            const auto song = youtubeSong(1);
            rig.player.play(song, {song});
            Rig::settle();
            auto load = rig.core.take(QStringLiteral("playTrack"));
            QVERIFY(load);
            load->fail(QStringLiteral("Could not communicate with YouTube Music."));
            Rig::settle();
            QVERIFY(rig.player.isReconnecting());

            rig.player.invalidateAudioOutput();
            QVERIFY(!rig.player.isReconnecting());
            QVERIFY(!rig.player.isLoading());
            QVERIFY(!rig.player.isPlaying());
            QCOMPARE(rig.session.status(), QStringLiteral("Paused"));
        }
    }

    void audioOutputRestartFailureRemainsReloadable()
    {
        Rig rig;
        const auto queue = makeQueue(1);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.core.duration = 200'000;
        rig.core.position = 42'000;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.livePositionMs(), 42'000u, 2000);

        rig.player.invalidateAudioOutput();
        QVERIFY(!rig.player.isPlaying());

        // First resume tears down the old output, then fails while reloading.
        rig.player.resume();
        Rig::settle();
        auto restart = rig.core.take(QStringLiteral("restartAudioOutput"));
        QVERIFY(restart);
        restart->succeed();
        Rig::settle();
        auto firstLoad = rig.core.take(QStringLiteral("playFile"));
        QVERIFY(firstLoad);
        firstLoad->fail(QStringLiteral("transient failure"));
        Rig::settle();
        QVERIFY(!rig.player.isPlaying());

        // Second resume must reload the track at 42s, not call play() on an empty output.
        rig.core.log.clear();
        rig.player.resume();
        Rig::settle();
        auto secondLoad = rig.core.take(QStringLiteral("playFile"));
        QVERIFY(secondLoad);
        secondLoad->succeed();
        Rig::settle();
        QVERIFY(rig.player.isPlaying());
        QVERIFY(rig.core.log.contains(QStringLiteral("seek 42000")));
    }

    void songEndTimerCuesNextSongParkedWithoutLoading()
    {
        Rig rig;
        const auto queue = makeQueue(2);
        rig.player.play(queue[0], queue);
        rig.finishLoading();
        rig.core.duration = 200'000;
        rig.core.position = 199'000;
        QTRY_COMPARE_WITH_TIMEOUT(rig.player.durationMs(), 200'000u, 2000);
        rig.player.startSleepTimerAtSongEnd(QStringLiteral("none"));
        rig.core.position = 199'800;
        rig.core.endOfTrack = true;
        QTRY_VERIFY_WITH_TIMEOUT(!rig.player.isSleepTimerRunning(), 2000);
        QVERIFY(!rig.player.isPlaying());
        QVERIFY(!rig.player.isLoading());
        QVERIFY(rig.player.currentSong().isSameInstance(queue[1]));
        // Parked cue must NOT dispatch playFile until the user presses Play.
        QVERIFY(!rig.core.take(QStringLiteral("playFile")));
        QVERIFY(!rig.core.sounding);

        rig.player.resume();
        rig.finishLoading();
        QVERIFY(rig.player.isPlaying());
        QVERIFY(rig.player.currentSong().isSameInstance(queue[1]));
    }

    void youtubeQualityAndSessionChangesRefreshPreload()
    {
        RadioRig rig;
        const Song first = youtubeSong(1);
        const Song second = youtubeSong(2);
        rig.player.play(first, {first, second});
        rig.finishTrack();
        QCOMPARE(rig.core.youtubePreloads.last(), second.uri);
        const qsizetype before = rig.core.youtubePreloads.size();

        rig.settings.setYoutubeAudioQuality(QStringLiteral("aac"));
        QCOMPARE(rig.core.youtubeQuality, 1);
        QCOMPARE(rig.core.youtubePreloads.size(), before + 1);
        QCOMPARE(rig.core.youtubePreloads.last(), second.uri);

        // Switching sessions while a local song plays must clear and re-warm the queued YTM track.
        const Song local = makeSong(QStringLiteral("local"));
        rig.player.play(local, {local, second});
        const auto fileCall = rig.core.take(QStringLiteral("playFile"));
        QVERIFY(fileCall);
        fileCall->succeed();
        Rig::settle();
        const qsizetype beforeSession = rig.core.youtubePreloads.size();
        rig.player.youtubeSessionChanged(false);
        QCOMPARE(rig.core.youtubePreloads.size(), beforeSession + 1);
        QCOMPARE(rig.core.youtubePreloads.last(), second.uri);
    }

    void slidingLyricsWindowPreservesPreparedEntries()
    {
        RadioRig rig;
        rig.settings.setAutomaticLyricsTiming(Settings::UntimedOnly);
        rig.settings.setLyricsLookahead(2);
        const Song a = youtubeSong(81);
        const Song b = youtubeSong(82);
        const Song c = youtubeSong(83);
        const Song inserted = youtubeSong(84);
        const QString words = QStringLiteral(R"({"lines":[{"text":"plain"}],"timed":false})");

        rig.player.play(a, {a, b, c});
        const auto play = rig.core.take(QStringLiteral("playTrack"));
        const auto active = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(play && active);
        play->succeed();
        Rig::settle();
        active->succeed(words);
        Rig::settle();
        const auto reqB = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(reqB);
        reqB->succeed(words); // b
        Rig::settle();
        const auto reqC = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(reqC);
        reqC->succeed(words); // c
        Rig::settle();
        QCOMPARE(rig.player.preparedLyrics().size(), 2);

        // Insert a manual next track: window becomes [inserted, b].
        // `c` must be dropped immediately, `b` kept without re-fetching, and `inserted`
        // placed first in preparedLyrics once ready.
        rig.player.playNext(inserted);
        Rig::settle();
        QCOMPARE(rig.player.preparedLyrics().size(), 1);
        QCOMPARE(rig.player.preparedLyrics().first().song.uri, b.uri);
        auto req = rig.core.take(QStringLiteral("youtubeRequest"));
        QVERIFY(req && req->argument.contains(inserted.spotifyId()));
        req->succeed(words);
        Rig::settle();
        QCOMPARE(rig.player.preparedLyrics().size(), 2);
        QCOMPARE(rig.player.preparedLyrics().at(0).song.uri, inserted.uri);
        QCOMPARE(rig.player.preparedLyrics().at(1).song.uri, b.uri);
        QVERIFY(!rig.core.take(QStringLiteral("youtubeRequest")));
    }

#if defined(SWIFTIFY_DESKTOP_INTEGRATION) && defined(SWIFTIFY_HAS_DBUS) && defined(Q_OS_LINUX)
    void preferredAudioOutputLossFollowsChosenSink()
    {
        const QString speakers = QStringLiteral("alsa_speakers");
        const QString dac = QStringLiteral("usb_dac");
        const QString prev = QStringLiteral("bt_old");

        // Following system default: only default (or recent handover default) triggers loss.
        QVERIFY(AudioDeviceMonitor::shouldReportSinkLoss(speakers, {}, false, speakers, prev, false));
        QVERIFY(!AudioDeviceMonitor::shouldReportSinkLoss(dac, {}, false, speakers, prev, false));
        QVERIFY(AudioDeviceMonitor::shouldReportSinkLoss(prev, {}, false, speakers, prev, true));

        // Chosen non-default sink present: unplugging DAC triggers loss; unplugging speakers does not.
        QVERIFY(AudioDeviceMonitor::shouldReportSinkLoss(dac, dac, true, speakers, prev, false));
        QVERIFY(!AudioDeviceMonitor::shouldReportSinkLoss(speakers, dac, true, speakers, prev, false));

        // Chosen sink disconnected (stream fell back to default): unplugging default triggers loss.
        QVERIFY(AudioDeviceMonitor::shouldReportSinkLoss(speakers, dac, false, speakers, prev, false));
    }
#endif
};

QTEST_GUILESS_MAIN(PlaybackTest)
#include "tst_playback.moc"
