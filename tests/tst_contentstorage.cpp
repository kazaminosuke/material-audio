// SPDX-License-Identifier: GPL-3.0-or-later
#include "app/Paths.h"

#include <QDir>
#include <QFile>
#include <QLockFile>
#include <QScopeGuard>
#include <QTemporaryDir>
#include <QTest>
#include <sys/stat.h>

using namespace swiftify::paths;

namespace {
bool put(const QString &path, const QByteArray &bytes)
{
    if (!QDir().mkpath(QFileInfo(path).absolutePath())) return false;
    QFile file(path);
    return file.open(QIODevice::WriteOnly) && file.write(bytes) == bytes.size();
}

QByteArray get(const QString &path)
{
    QFile file(path);
    return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray{};
}
}

class ContentStorageTest : public QObject {
    Q_OBJECT
    QTemporaryDir fixture;
    QString old, active, backup;

private slots:
    void init()
    {
        QVERIFY(fixture.isValid());
        const auto root = fixture.filePath(QString::fromLatin1(QTest::currentTestFunction()));
        QVERIFY(QDir().mkpath(root));
        QVERIFY(qputenv("XDG_DATA_HOME", QFile::encodeName(root)));
        old = root + "/Swiftify";
        active = root + "/material-audio";
        backup = root + "/.material-audio-backup-v1";
    }

    void copiesTheWholeLyricFamilyTogetherWithoutSharingFiles()
    {
        const auto local = "/lyrics/local-" + QString(64, 'b') + ".swiftify.ttml";
        QVERIFY(put(old + local, "local edit"));
        QVERIFY(put(old + "/lyrics/mixed.TTML", "case variant"));
        QVERIFY(put(old + "/lyrics/song.lrc", "attachment"));
        QVERIFY(put(old + "/smart-playlists.json", "old lists"));
        QVERIFY(put(old + "/listening-history.jsonl", "history"));
        QVERIFY(put(old + "/local-playlists.json", "library"));
        QCOMPARE(prepareContentStorage(), ContentStorage::Ready);
        QCOMPARE(contentDirectory(), active);
        QCOMPARE(dataDirectory(), old);
        for (const auto &root : {active, backup}) {
            struct stat attributes{};
            QVERIFY(::stat(QFile::encodeName(root).constData(), &attributes) == 0);
            QCOMPARE(attributes.st_mode & 0777, 0700u);
            QCOMPARE(get(root + local), "local edit");
            QCOMPARE(get(root + "/lyrics/mixed.TTML"), "case variant");
            QCOMPARE(get(root + "/smart-playlists.json"), "old lists");
            QVERIFY(!QFileInfo::exists(root + "/listening-history.jsonl"));
            QVERIFY(!QFileInfo::exists(root + "/local-playlists.json"));
        }
        QVERIFY(put(active + local, "new edit"));
        QVERIFY(put(active + "/smart-playlists.json", "new lists"));
        QVERIFY(QFile::rename(active + "/lyrics/song.lrc", fixture.filePath("detached.lrc")));
        QCOMPARE(prepareContentStorage(), ContentStorage::Ready);
        QVERIFY(!QFileInfo::exists(contentDirectory() + "/lyrics/song.lrc"));
        QCOMPARE(get(old + "/lyrics/song.lrc"), "attachment");
        QCOMPARE(get(old + local), "local edit");
        QVERIFY(put(old + local, "edit in old build"));
        QCOMPARE(prepareContentStorage(), ContentStorage::Changed);
        QCOMPARE(get(contentDirectory() + local), "new edit");
        QCOMPARE(get(contentDirectory() + "/smart-playlists.json"), "new lists");
        QCOMPARE(get(old + local), "edit in old build");
        QCOMPARE(get(backup + local), "local edit");
    }

    void foreignFolderIsNeitherAdoptedNorOverwritten()
    {
        QVERIFY(put(active + "/lyrics/other.lrc", "unknown"));
        QCOMPARE(prepareContentStorage(), ContentStorage::Legacy);
        QCOMPARE(contentDirectory(), old);
        QVERIFY(put(old + "/lyrics/song.lrc", "original"));
        QCOMPARE(prepareContentStorage(), ContentStorage::Legacy);
        QCOMPARE(get(active + "/lyrics/other.lrc"), "unknown");
        QVERIFY(!QFileInfo::exists(active + "/lyrics/song.lrc"));
        QVERIFY(!QFileInfo::exists(backup));
    }

    void interruptedCopyOrMissingDestinationDoesNotReimportDeletedContent()
    {
        const auto stale = QFileInfo(old).dir().filePath(".material-audio-copy-abcdef");
        QVERIFY(put(stale + "/lyrics/song.lrc", "incomplete"));
        QVERIFY(put(old + "/lyrics/song.lrc", "original"));
        QCOMPARE(prepareContentStorage(), ContentStorage::Ready);
        QCOMPARE(get(contentDirectory() + "/lyrics/song.lrc"), "original");
        QCOMPARE(get(stale + "/lyrics/song.lrc"), "incomplete");
        QVERIFY(QDir().rename(active, fixture.filePath("moved-aside")));
        QCOMPARE(prepareContentStorage(), ContentStorage::Legacy);
        QVERIFY(!QFileInfo::exists(active));
        QCOMPARE(get(backup + "/lyrics/song.lrc"), "original");
    }

    void unreadableLyricsDirectoryDoesNotBecomeASuccessfulEmptyCopy()
    {
        const auto lyrics = old + "/lyrics";
        QVERIFY(put(lyrics + "/song.lrc", "original"));
        QVERIFY(QFile::setPermissions(lyrics, {}));
        const auto restore = qScopeGuard([&] {
            QFile::setPermissions(lyrics, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        });
        if (QFileInfo(lyrics).isReadable()) QSKIP("This account can read private folders.");
        QCOMPARE(prepareContentStorage(), ContentStorage::Legacy);
        QVERIFY(!QFileInfo::exists(active));
        QVERIFY(!QFileInfo::exists(backup));
    }

    void incompleteReadAbortsBothStagedCopies()
    {
        QVERIFY(put(old + "/lyrics/a.lrc", "first"));
        const auto locked = old + "/lyrics/z.lrc";
        QVERIFY(put(locked, "last"));
        QVERIFY(QFile::setPermissions(locked, {}));
        const auto restore = qScopeGuard([&] {
            QFile::setPermissions(locked, QFile::ReadOwner | QFile::WriteOwner);
        });
        if (QFileInfo(locked).isReadable()) QSKIP("This account can read private files.");
        QCOMPARE(prepareContentStorage(), ContentStorage::Legacy);
        QCOMPARE(contentDirectory(), old);
        QCOMPARE(get(old + "/lyrics/a.lrc"), "first");
        QVERIFY(!QFileInfo::exists(backup));
        QVERIFY(!QFileInfo::exists(active));
        QVERIFY(QFile::setPermissions(locked, QFile::ReadOwner | QFile::WriteOwner));
        QCOMPARE(prepareContentStorage(), ContentStorage::Ready);
        QCOMPARE(get(active + "/lyrics/z.lrc"), "last");
    }

    void concurrentPreparationDoesNotSplitWrites()
    {
        QLockFile lock(QFileInfo(old).dir().filePath(".material-audio-content.lock"));
        QVERIFY(lock.tryLock());
        QCOMPARE(prepareContentStorage(), ContentStorage::Busy);
        QVERIFY(!QFileInfo::exists(active));
        lock.unlock();
        QCOMPARE(prepareContentStorage(), ContentStorage::Ready);
        QCOMPARE(contentDirectory(), active);
        QVERIFY(put(active + "/lyrics/new.lrc", "new"));
        QCOMPARE(prepareContentStorage(), ContentStorage::Ready);
        QCOMPARE(get(contentDirectory() + "/lyrics/new.lrc"), "new");
    }
};

QTEST_GUILESS_MAIN(ContentStorageTest)
#include "tst_contentstorage.moc"
