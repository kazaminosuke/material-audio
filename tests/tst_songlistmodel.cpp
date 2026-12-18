// SPDX-License-Identifier: GPL-3.0-or-later
#include "library/SongListModel.h"
#include "library/SongQuery.h"

#include <QAbstractItemModelTester>
#include <QElapsedTimer>
#include <QSignalSpy>
#include <QTest>

#include <algorithm>

using namespace swiftify;
using namespace Qt::StringLiterals;

class SongListModelTest : public QObject {
    Q_OBJECT

    static QList<Song> tracks(int count)
    {
        QList<Song> songs;
        songs.reserve(count);
        for (int i = 0; i < count; ++i) {
            Song song;
            song.uri = u"youtube:track:fixture%1"_s.arg(i);
            song.name = u"Song %1"_s.arg(i);
            song.artists = i % 2 ? u"初音ミク"_s : u"鏡音リン"_s;
            song.albumName = u"Album %1"_s.arg(i / 10);
            song.artworkUrl = QUrl(u"https://example.test/%1.jpg"_s.arg(i / 10));
            song.durationMs = 180'000;
            songs.append(song);
        }
        return songs;
    }

private slots:
    void pageAlsoRefreshesKeptRows()
    {
        SongListModel model;
        QAbstractItemModelTester tester(&model);
        auto next = tracks(3);
        model.setSongs(next);
        const QPersistentModelIndex kept(model.index(1));
        QSignalSpy resets(&model, &QAbstractItemModel::modelReset);
        QSignalSpy inserts(&model, &QAbstractItemModel::rowsInserted);
        QSignalSpy changes(&model, &QAbstractItemModel::dataChanged);

        next[1].name = u"New title"_s;
        next[1].durationMs += 404;
        next[1].artworkUrl = QUrl(u"https://example.test/new.jpg"_s);
        next[1].isPlayable = false;
        next[1].playlistItemId = u"new-entry"_s;
        next.append(tracks(100));
        model.setSongs(next);

        QCOMPARE(resets.size(), 0);
        QCOMPARE(inserts.size(), 1);
        QCOMPARE(inserts.first().at(1).toInt(), 3);
        QCOMPARE(inserts.first().at(2).toInt(), 102);
        QCOMPARE(kept.data(SongListModel::NameRole).toString(), next.at(1).name);
        QCOMPARE(kept.data(SongListModel::ArtworkUrlRole).toUrl(), next.at(1).artworkUrl);
        QVERIFY(!model.at(1).isPlayable);
        QCOMPARE(model.at(1).playlistItemId, next.at(1).playlistItemId);
        QCOMPARE(model.totalDurationMs(), 103 * 180'000 + 404);
        QCOMPARE(changes.size(), 1);
        QCOMPARE(changes.first().at(0).toModelIndex().row(), 1);
        QCOMPARE(changes.first().at(1).toModelIndex().row(), 1);

        changes.clear();
        next.append(tracks(1));
        model.setSongs(next);
        QCOMPARE(changes.size(), 0);
        QCOMPARE(inserts.size(), 2);
        QCOMPARE(model.totalDurationMs(), 104 * 180'000 + 404);
    }

    void advanceRetainsOccurrencesNotJustMatchingUris()
    {
        SongListModel model;
        QAbstractItemModelTester tester(&model);
        auto queue = tracks(4);
        queue[1].uri = queue.at(0).uri;
        model.setSongs(queue);
        const QPersistentModelIndex removed(model.index(0));
        const QPersistentModelIndex kept(model.index(1));
        QSignalSpy resets(&model, &QAbstractItemModel::modelReset);
        QSignalSpy removals(&model, &QAbstractItemModel::rowsRemoved);
        QSignalSpy changes(&model, &QAbstractItemModel::dataChanged);

        queue.removeFirst();
        queue[0].name = u"Second occurrence"_s;
        queue[0].durationMs += 7;
        model.setSongs(queue);
        QVERIFY(!removed.isValid());
        QCOMPARE(kept.row(), 0);
        QCOMPARE(kept.data(SongListModel::NameRole).toString(), queue.first().name);
        QCOMPARE(kept.data(SongListModel::InstanceIdRole).toULongLong(), queue.first().instanceId);
        QCOMPARE(model.totalDurationMs(), 3 * 180'000 + 7);
        QCOMPARE(resets.size(), 0);
        QCOMPARE(removals.size(), 1);
        QCOMPARE(changes.size(), 1);

        // A non-contiguous edit is not a queue step.
        queue.removeAt(1);
        model.setSongs(queue);
        QCOMPARE(removals.size(), 2);
        QCOMPARE(removals.last().at(1).toInt(), 1);
        QCOMPARE(model.totalDurationMs(), 2 * 180'000 + 7);
        QCOMPARE(kept.row(), 0);
    }

    void largeFilterResetsButSmallEditsKeepIndices()
    {
        SongListModel model;
        QAbstractItemModelTester tester(&model);
        const auto songs = tracks(200);
        model.setSongs(songs);
        QPersistentModelIndex last(model.index(199));
        QSignalSpy resets(&model, &QAbstractItemModel::modelReset);
        model.setSongs(songs.mid(64));
        QCOMPARE(resets.size(), 0);
        QCOMPARE(last.row(), 135);
        QCOMPARE(last.data(SongListModel::InstanceIdRole).toULongLong(), songs.last().instanceId);
        QCOMPARE(model.totalDurationMs(), 136 * 180'000);
        model.setSongs(songs.mid(129));
        QCOMPARE(resets.size(), 1);
        QVERIFY(!last.isValid());
        QCOMPARE(model.totalDurationMs(), 71 * 180'000);
        model.setSongs(songs);
        QCOMPARE(resets.size(), 2);
        QCOMPARE(model.totalDurationMs(), 200 * 180'000);
    }

    void punctuationInListFilters_data()
    {
        QTest::addColumn<QString>("query");
        QTest::addColumn<bool>("accept");
        QTest::newRow("omitted-apostrophe") << u"dont"_s << true;
        QTest::newRow("artist-slash") << u"a:acdc"_s << true;
        QTest::newRow("Japanese-middle-dot") << u"al:あおぞら"_s << true;
        QTest::newRow("negation") << u"-a:acdc"_s << false;
        QTest::newRow("phrase") << u"title:\"dont stop\""_s << true;
        QTest::newRow("punctuation-only-literal") << u"/"_s << true;
        QTest::newRow("absent-punctuation") << u"!"_s << false;
        QTest::newRow("explicitly-different-punctuation") << u"a:AC.DC"_s << false;
        QTest::newRow("keep-word-boundaries") << u"title:dontstop"_s << false;
        QTest::newRow("keep-kana-voicing") << u"al:あおそら"_s << false;
    }

    void punctuationInListFilters()
    {
        QFETCH(QString, query);
        QFETCH(bool, accept);
        Song song;
        song.name = u"Don’t Stop"_s;
        song.artists = u"AC/DC"_s;
        song.albumName = u"アオ・ゾラ"_s;
        textmatch::FoldCache cache;
        const SongQuery parsed(query);
        QCOMPARE(parsed.matches(song, cache), accept);
        QCOMPARE(parsed.matches(song, cache), accept); // cached metadata
    }

    void punctuationInAlbumArtistAndPlaylistLists()
    {
        textmatch::FoldCache cache;
        QVERIFY(SongQuery(u"acdc"_s).matchesAny({u"AC/DC"_s}, cache));
        QVERIFY(!SongQuery(u"-acdc"_s).matchesAny({u"AC/DC"_s}, cache));
        QVERIFY(SongQuery(u"\"blue hour\""_s).matchesAny({u"Blue - Hour"_s}, cache));
        QVERIFY(!SongQuery(u"++"_s).matchesAny({u"AC/DC"_s}, cache));
    }

    void repeatedFilterAndQueueAdvance()
    {
        constexpr int count = 10'000;
        const auto songs = tracks(count);
        SongListModel filtered, upcoming, history;
        textmatch::FoldCache cache;
        const auto apply = [&](const QString &text) {
            const SongQuery query(text);
            QList<Song> shown;
            for (const auto &song : songs) {
                if (query.matches(song, cache)) shown.append(song);
            }
            filtered.setSongs(shown);
        };
        apply(u"song"_s);
        const auto advance = [&](int i) {
            upcoming.setSongs(songs.mid(i + 1));
            history.setSongs(songs.mid(0, i));
        };
        advance(count / 2);
        QList<qint64> filtering, stepping;
        QElapsedTimer timer;
        for (int i = 1; i <= 12; ++i) {
            timer.start();
            apply(i % 2 ? u"みく"_s : u"song"_s);
            if (i > 2) filtering.append(timer.nsecsElapsed());
            QCOMPARE(filtered.count(), i % 2 ? count / 2 : count);
            QCOMPARE(filtered.totalDurationMs(), filtered.count() * 180'000LL);

            const int current = count / 2 + i;
            timer.start();
            advance(current);
            if (i > 2) stepping.append(timer.nsecsElapsed());
            QCOMPARE(upcoming.at(0).instanceId, songs.at(current + 1).instanceId);
            QCOMPARE(history.at(current - 1).instanceId, songs.at(current - 1).instanceId);
            QCOMPARE(upcoming.totalDurationMs() + history.totalDurationMs(), (count - 1) * 180'000LL);
        }
        const auto medianUs = [](QList<qint64> ns) {
            std::sort(ns.begin(), ns.end());
            return (ns.at(4) + ns.at(5)) / 2000;
        };
        qInfo() << "10k rows, median us: filter" << medianUs(filtering) << "step" << medianUs(stepping);
    }
};

QTEST_GUILESS_MAIN(SongListModelTest)
#include "tst_songlistmodel.moc"
