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

#include "app/Paths.h"
#include "app/Settings.h"
#include "app/Translations.h"

#include <QDir>
#include <QFile>
#include <QSettings>
#include <QScopeGuard>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>

#ifdef Q_OS_UNIX
#include <sys/stat.h>
#endif

using swiftify::Settings;
namespace paths = swiftify::paths;

namespace {

bool write(const QString &path, const QByteArray &contents)
{
    QDir().mkpath(QFileInfo(path).absolutePath());
    QFile file(path);
    return file.open(QIODevice::WriteOnly) && file.write(contents) == contents.size();
}

QByteArray read(const QString &path)
{
    QFile file(path);
    return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray("<missing>");
}

/// what a migration left beside the folders: nothing, once it has finished
QStringList leftovers(const QString &parent)
{
    return QDir(parent).entryList({QStringLiteral(".material-audio-migration-*")},
                                  QDir::AllEntries | QDir::Hidden | QDir::NoDotAndDotDot);
}

/// a Swiftify folder as an older version left it
void makeLegacy(const QString &legacy)
{
    QVERIFY(write(legacy + QStringLiteral("/listening-history.jsonl"), "{\"song\":1}\n"));
    QVERIFY(write(legacy + QStringLiteral("/lyrics/abc.track.lrc"), "[00:01.00]line\n"));
    QVERIFY(write(legacy + QStringLiteral("/.hidden"), "kept"));
}

} // namespace

class SettingsTest : public QObject {
    Q_OBJECT

private slots:
    void iconPreferenceSurvivesRestartWithoutChangingExistingPreferences()
    {
        QTemporaryDir directory;
        const auto path = directory.filePath(QStringLiteral("Swiftify.ini"));
        // Do not touch a desktop locator, even when this test is run outside CI.
        const auto original = qgetenv("APPIMAGE");
        const auto restore = qScopeGuard([original] {
            if (original.isNull()) qunsetenv("APPIMAGE");
            else qputenv("APPIMAGE", original);
        });
        qputenv("APPIMAGE", "branding-test-fixture");
        {
            Settings settings(path);
            settings.setValue(QStringLiteral("existingPreference"), true);
            QVERIFY(!settings.alternateAppIcon());
            QSignalSpy changed(&settings, &Settings::appIconChanged);
            settings.chooseAppIcon(true);
            settings.chooseAppIcon(true);
            QCOMPARE(changed.count(), 1);
            QVERIFY(settings.appIconSource().endsWith(QStringLiteral("material-audio-alternate.png")));
        }
        {
            Settings settings(path);
            QVERIFY(settings.alternateAppIcon());
            QVERIFY(settings.value(QStringLiteral("existingPreference")).toBool());
            settings.chooseAppIcon(false);
        }
        Settings settings(path);
        QVERIFY(!settings.alternateAppIcon());
        QVERIFY(settings.appIconSource().endsWith(QStringLiteral("swiftify-icon.png")));
    }

    void lyricsTimingModePreservesScopeAndLegacyOptIn()
    {
        QTemporaryDir directory;
        const auto path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            Settings settings(path);
            QCOMPARE(settings.lyricsTimingMode(), Settings::TimingOff);
            settings.setLyricsTimingMode(Settings::TimingVisible);
            QCOMPARE(settings.automaticLyricsTiming(), Settings::UntimedOnly);
            settings.setAutomaticLyricsTiming(Settings::IncludeLineTiming);
            settings.setLyricsTimingMode(Settings::TimingOff);
            QCOMPARE(settings.automaticLyricsTiming(), Settings::NoTiming);
        }
        {
            Settings settings(path);
            QCOMPARE(settings.lyricsTimingMode(), Settings::TimingOff);
            QSignalSpy changed(&settings, &Settings::lyricsPreparationChanged);
            settings.setLyricsTimingMode(Settings::TimingVisible);
            settings.setLyricsTimingMode(Settings::TimingVisible);
            settings.setLyricsTimingMode(-1);
            settings.setLyricsTimingMode(3);
            QCOMPARE(changed.count(), 1);
            QCOMPARE(settings.automaticLyricsTiming(), Settings::IncludeLineTiming);
        }
        {
            Settings settings(path);
            QCOMPARE(settings.lyricsTimingMode(), Settings::TimingVisible);
            QCOMPARE(settings.automaticLyricsTiming(), Settings::IncludeLineTiming);
        }
        {
            QSettings legacy(path, QSettings::IniFormat);
            legacy.clear();
            legacy.setValue(QStringLiteral("automaticLyricsTiming"), Settings::IncludeLineTiming);
        }
        {
            Settings legacy(path);
            QCOMPARE(legacy.lyricsTimingMode(), Settings::TimingAlways);
            QCOMPARE(legacy.automaticLyricsTiming(), Settings::IncludeLineTiming);
            // word timings are put right only when chosen, and the choice
            // comes back after timing is turned off and on again
            legacy.setAutomaticLyricsTiming(Settings::IncludeWordTiming);
            legacy.setAutomaticLyricsTiming(Settings::IncludeWordTiming + 1);
            QCOMPARE(legacy.automaticLyricsTiming(), Settings::IncludeWordTiming);
            legacy.setLyricsTimingMode(Settings::TimingOff);
            legacy.setLyricsTimingMode(Settings::TimingAlways);
            QCOMPARE(legacy.automaticLyricsTiming(), Settings::IncludeWordTiming);
        }
        Settings reopened(path);
        QCOMPARE(reopened.automaticLyricsTiming(), Settings::IncludeWordTiming);
    }

    void lyricsFallbackOptInPersists()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            Settings settings(path);
            QVERIFY(!settings.externalLyricsEnabled());
            settings.setExternalLyricsEnabled(true);
        }
        Settings reopened(path);
        QVERIFY(reopened.externalLyricsEnabled());
    }

    void lyricsSourcesLeftAsTheyCameFollowTheNewOnes()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        const QString order = QStringLiteral("externalLyricsOrder");
        const QString enabled = QStringLiteral("externalLyricsEnabledProviders");
        const QStringList before {QStringLiteral("petitlyrics"), QStringLiteral("lyricsplus"), QStringLiteral("lrclib"),
                                  QStringLiteral("netease"), QStringLiteral("qqmusic"), QStringLiteral("kugou")};
        const QStringList now = Settings::defaultExternalLyricsProviders();
        const QString chosen = QStringLiteral("unison");
        const auto save = [&](const QStringList &order_, const QStringList &enabled_) {
            QSettings settings(path, QSettings::IniFormat);
            settings.clear();
            settings.setValue(order, order_);
            settings.setValue(enabled, enabled_);
        };
        save(before + QStringList(chosen), before + QStringList(chosen));
        {
            Settings settings(path);
            QCOMPARE(settings.activeExternalLyricsProviders(), now + QStringList(chosen));
            settings.setExternalLyricsProviderEnabled(now.last(), false);
        }
        // once
        QVERIFY(!Settings(path).isExternalLyricsProviderEnabled(now.last()));

        // what was arranged or turned off is as it was
        const QStringList few {QStringLiteral("lrclib"), QStringLiteral("petitlyrics")};
        save(few, few);
        QCOMPARE(Settings(path).activeExternalLyricsProviders(), few);
        QCOMPARE(Settings(directory.filePath(QStringLiteral("new.conf"))).activeExternalLyricsProviders(), now);
    }

    void theWaveformAndTheTempoAreSetApart()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            // turned off when one setting was for both
            QSettings before(path, QSettings::IniFormat);
            before.setValue(QStringLiteral("songAnalysis"), false);
        }
        {
            Settings settings(path);
            QVERIFY(!settings.waveform());
            QVERIFY(!settings.tempoAnalysis());
            settings.setTempoAnalysis(true);
        }
        Settings reopened(path);
        QVERIFY(!reopened.waveform());
        QVERIFY(reopened.tempoAnalysis());
    }

    void lyricsHighlightingPreferencePersists()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            Settings settings(path);
            QVERIFY(settings.smoothLyrics());
            settings.setSmoothLyrics(false);
        }
        Settings reopened(path);
        QVERIFY(!reopened.smoothLyrics());
    }

    void lyricsPanelWidthPersistsWithinBounds()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            Settings settings(path);
            QCOMPARE(settings.lyricsPanelWidth(), 320);
            QSignalSpy changed(&settings, &Settings::lyricsPanelWidthChanged);
            settings.setLyricsPanelWidth(100);
            QCOMPARE(settings.lyricsPanelWidth(), settings.minimumLyricsPanelWidth());
            settings.setLyricsPanelWidth(1000);
            QCOMPARE(settings.lyricsPanelWidth(), settings.maximumLyricsPanelWidth());
            settings.setLyricsPanelWidth(1000);
            QCOMPARE(changed.count(), 2);
            settings.setLyricsPanelWidth(460);
            QCOMPARE(settings.sidebarWidth(), 232);
            settings.setSidebarWidth(1000);
            QCOMPARE(settings.sidebarWidth(), 270);
            settings.setSidebarWidth(0);
        }
        Settings reopened(path);
        QCOMPARE(reopened.lyricsPanelWidth(), 460);
        QCOMPARE(reopened.sidebarWidth(), 0);
    }

    void discordPreferencesPersist()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            Settings settings(path);
            QVERIFY(!settings.discordEnabled());
            QVERIFY(settings.discordApplicationId().isEmpty());
            QSignalSpy discord(&settings, &Settings::discordEnabledChanged);
            QSignalSpy id(&settings, &Settings::discordApplicationIdChanged);
            settings.setDiscordEnabled(true);
            settings.setDiscordEnabled(true);
            QCOMPARE(discord.count(), 1);
            settings.setDiscordApplicationId(QStringLiteral(" 123456789012345678 "));
            settings.setDiscordApplicationId(QStringLiteral("invalid"));
            QCOMPARE(id.count(), 1);
            QCOMPARE(settings.discordApplicationId(), QStringLiteral("123456789012345678"));
        }
        Settings reopened(path);
        QVERIFY(reopened.discordEnabled());
        QCOMPARE(reopened.discordApplicationId(), QStringLiteral("123456789012345678"));
        reopened.setDiscordApplicationId(QString());
        QVERIFY(reopened.discordApplicationId().isEmpty());
    }

    void languagePreferencePersists()
    {
        if (!swiftify::kRussianTranslationEnabled) {
            QSKIP("Russian translation is disabled.");
        }
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            Settings settings(path);
            QCOMPARE(settings.language(), QStringLiteral("system"));
            QSignalSpy language(&settings, &Settings::languageChanged);
            settings.setLanguage(QStringLiteral("ru"));
            settings.setLanguage(QStringLiteral("ru"));
            QCOMPARE(language.count(), 1);
        }
        Settings reopened(path);
        QCOMPARE(reopened.language(), QStringLiteral("ru"));
        reopened.setLanguage(QStringLiteral("unknown"));
        QCOMPARE(reopened.language(), QStringLiteral("system"));
    }

    void germanLanguagePreferencePersists()
    {
        if (!swiftify::kGermanTranslationEnabled) {
            QSKIP("German translation is disabled.");
        }
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            Settings settings(path);
            QSignalSpy language(&settings, &Settings::languageChanged);
            settings.setLanguage(QStringLiteral("de"));
            settings.setLanguage(QStringLiteral("de"));
            QCOMPARE(language.count(), 1);
        }
        Settings reopened(path);
        QCOMPARE(reopened.language(), QStringLiteral("de"));
        QVERIFY(reopened.isLanguageEnabled(QStringLiteral("de")));
    }

    void loggingPreferencePersists()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            Settings settings(path);
            QVERIFY(!settings.isLoggingEnabled());
            QSignalSpy loggingSpy(&settings, &Settings::loggingEnabledChanged);
            settings.setLoggingEnabled(true);
            settings.setLoggingEnabled(true);
            QCOMPARE(loggingSpy.count(), 1);
            QVERIFY(settings.isLoggingEnabled());
        }
        Settings reopened(path);
        QVERIFY(reopened.isLoggingEnabled());
        reopened.setLoggingEnabled(false);
        QVERIFY(!reopened.isLoggingEnabled());
    }

    void defaultsMatchTheMacApp()
    {
        QTemporaryDir directory;
        Settings settings(directory.filePath(QStringLiteral("swiftify.conf")));
        QCOMPARE(settings.isLoggingEnabled(), false);
        QCOMPARE(settings.visualizersEnabled(), true);
        QCOMPARE(settings.playerBarVisualizer(), true);
        QCOMPARE(settings.trackListVisualizer(), true);
        QCOMPARE(settings.immersiveVisualizer(), true);
        QCOMPARE(settings.circularVisualizer(), false);
        QCOMPARE(settings.continuousVisualizer(), false);
        QCOMPARE(settings.visualizerShape(), QStringLiteral("bars"));
        QCOMPARE(settings.visualizerSensitivity(), 1.0);
        QCOMPARE(settings.streamingQuality(), 160);
        QCOMPARE(settings.normalizeVolume(), false);
        QCOMPARE(settings.songCacheMegabytes(), 1000);
        QCOMPARE(settings.livingBackdrop(), true);
        QCOMPARE(settings.backdropBlur(), 16.0);
        QCOMPARE(settings.backdropReactivity(), 0.3);
        QCOMPARE(settings.immersivePlayerPanel(), QStringLiteral("lyrics"));
        QCOMPARE(settings.sleepTimerFade(), QStringLiteral("finalSeconds"));
        QCOMPARE(settings.themeSource(), QStringLiteral("spotify"));
        QCOMPARE(settings.themeMode(), QStringLiteral("system"));
        QCOMPARE(settings.windowControlsOnRight(), false);
#ifdef Q_OS_WIN
        QVERIFY(!settings.nativeTitleBar());
#else
        QVERIFY(settings.nativeTitleBar());
#endif
    }

    void savedThemeOverridesTheDefault_data()
    {
        QTest::addColumn<QString>("source");
        for (const char *source : {"system", "builtin", "spotify", "catppuccin-mocha"}) {
            QTest::newRow(source) << QString::fromLatin1(source);
        }
    }

    void savedThemeOverridesTheDefault()
    {
        QFETCH(QString, source);
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            QSettings store(path, QSettings::IniFormat);
            store.setValue(QStringLiteral("themeSource"), source);
        }
        Settings settings(path);
        QCOMPARE(settings.themeSource(), source);
    }

    void titleBarPreferencePersists_data()
    {
        QTest::addColumn<bool>("nativeTitleBar");
        QTest::newRow("native") << true;
        QTest::newRow("in-app") << false;
    }

    void titleBarPreferencePersists()
    {
        QFETCH(bool, nativeTitleBar);
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            Settings settings(path);
            settings.setNativeTitleBar(!nativeTitleBar);
            QSignalSpy changed(&settings, &Settings::nativeTitleBarChanged);
            settings.setNativeTitleBar(nativeTitleBar);
            settings.setNativeTitleBar(nativeTitleBar);
            QCOMPARE(changed.count(), 1);
        }
        Settings reopened(path);
        QCOMPARE(reopened.nativeTitleBar(), nativeTitleBar);
    }

    void valuesAreSanitized()
    {
        QTemporaryDir directory;
        Settings settings(directory.filePath(QStringLiteral("swiftify.conf")));
        settings.setVisualizerSensitivity(4.0);
        QCOMPARE(settings.visualizerSensitivity(), 1.8);
        settings.setStreamingQuality(128);
        QCOMPARE(settings.streamingQuality(), 160);
        settings.setVisualizerShape(QStringLiteral("spiral"));
        QCOMPARE(settings.visualizerShape(), QStringLiteral("bars"));
        settings.setBackdropBlur(-3);
        QCOMPARE(settings.backdropBlur(), 0.0);
        // only the sizes offered: anything else is the default
        settings.setSongCacheMegabytes(750);
        QCOMPARE(settings.songCacheMegabytes(), 1000);
    }

    // QSettings writes NaN as "nan" and reads it back as a double, and
    // std::clamp passes NaN through. A stored NaN zoom broke every size in the
    // window on each start.
    void notANumberKeepsTheDefault()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            QSettings store(path, QSettings::IniFormat);
            for (const char *key : {"zoom", "visualizerSensitivity", "backdropBlur", "backdropReactivity"}) {
                store.setValue(QLatin1StringView(key), qQNaN());
            }
        }
        const Settings defaults(directory.filePath(QStringLiteral("defaults.conf")));
        Settings settings(path);
        QCOMPARE(settings.zoom(), defaults.zoom());
        QCOMPARE(settings.visualizerSensitivity(), defaults.visualizerSensitivity());
        QCOMPARE(settings.backdropBlur(), defaults.backdropBlur());
        QCOMPARE(settings.backdropReactivity(), defaults.backdropReactivity());

        settings.setZoom(1.25);
        settings.setBackdropBlur(12);
        QSignalSpy zoomed(&settings, &Settings::zoomChanged);
        QSignalSpy blurred(&settings, &Settings::backdropBlurChanged);
        settings.setZoom(qQNaN());
        settings.setBackdropBlur(qQNaN());
        settings.setVisualizerSensitivity(qQNaN());
        settings.setBackdropReactivity(qQNaN());
        QCOMPARE(zoomed.count(), 0);
        QCOMPARE(blurred.count(), 0);
        QCOMPARE(settings.zoom(), 1.25);
        QCOMPARE(settings.backdropBlur(), 12.0);
        QCOMPARE(settings.visualizerSensitivity(), defaults.visualizerSensitivity());
        QCOMPARE(settings.backdropReactivity(), defaults.backdropReactivity());
        settings.sync();
        QCOMPARE(QSettings(path, QSettings::IniFormat).value(QStringLiteral("zoom")).toDouble(), 1.25);
    }

    void changesNotifyOnceAndPersistUnderTheMacKeys()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            Settings settings(path);
            QSignalSpy spy(&settings, &Settings::visualizerShapeChanged);
            settings.setVisualizerShape(QStringLiteral("wave"));
            settings.setVisualizerShape(QStringLiteral("wave"));
            QCOMPARE(spy.count(), 1);
            QSignalSpy playerBarSpy(&settings, &Settings::playerBarVisualizerChanged);
            settings.setPlayerBarVisualizer(false);
            settings.setPlayerBarVisualizer(false);
            QCOMPARE(playerBarSpy.count(), 1);
            QSignalSpy trackListSpy(&settings, &Settings::trackListVisualizerChanged);
            settings.setTrackListVisualizer(false);
            settings.setTrackListVisualizer(false);
            QCOMPARE(trackListSpy.count(), 1);
            QSignalSpy immersiveSpy(&settings, &Settings::immersiveVisualizerChanged);
            settings.setImmersiveVisualizer(false);
            settings.setImmersiveVisualizer(false);
            QCOMPARE(immersiveSpy.count(), 1);
            QSignalSpy continuousSpy(&settings, &Settings::continuousVisualizerChanged);
            settings.setContinuousVisualizer(true);
            settings.setContinuousVisualizer(true);
            QCOMPARE(continuousSpy.count(), 1);
            settings.setStreamingQuality(96);
            QSignalSpy normalizeSpy(&settings, &Settings::normalizeVolumeChanged);
            settings.setNormalizeVolume(true);
            settings.setNormalizeVolume(true);
            QCOMPARE(normalizeSpy.count(), 1);
            settings.setSongCacheMegabytes(2000);
            settings.setPerformanceMode(true);
            settings.setNoShapes(true);
        }
        QSettings raw(path, QSettings::IniFormat);
        QCOMPARE(raw.value(QStringLiteral("circularVisualizerShape")).toString(), QStringLiteral("wave"));
        QCOMPARE(raw.value(QStringLiteral("playerBarVisualizer")).toBool(), false);
        QCOMPARE(raw.value(QStringLiteral("trackListVisualizer")).toBool(), false);
        QCOMPARE(raw.value(QStringLiteral("immersiveVisualizer")).toBool(), false);
        QCOMPARE(raw.value(QStringLiteral("continuousVisualizer")).toBool(), true);

        Settings reopened(path);
        QCOMPARE(reopened.visualizerShape(), QStringLiteral("wave"));
        QCOMPARE(reopened.playerBarVisualizer(), false);
        QCOMPARE(reopened.trackListVisualizer(), false);
        QCOMPARE(reopened.immersiveVisualizer(), false);
        QCOMPARE(reopened.continuousVisualizer(), true);
        QCOMPARE(reopened.streamingQuality(), 96);
        QCOMPARE(reopened.normalizeVolume(), true);
        QCOMPARE(reopened.songCacheMegabytes(), 2000);
        QVERIFY(reopened.performanceMode());
        QVERIFY(reopened.noShapes());
        QVERIFY(!reopened.reduceMotion());
    }

    void windowControlsOnRightPersists()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            Settings settings(path);
            QSignalSpy spy(&settings, &Settings::windowControlsOnRightChanged);
            settings.setWindowControlsOnRight(true);
            settings.setWindowControlsOnRight(true);
            QCOMPARE(spy.count(), 1);
            QVERIFY(settings.windowControlsOnRight());
        }
        Settings reopened(path);
        QVERIFY(reopened.windowControlsOnRight());
    }

    void migrationCopiesWhenOnlyTheOldFolderIsThere()
    {
        QTemporaryDir root;
        const QString legacy = root.filePath(QStringLiteral("Swiftify"));
        const QString target = root.filePath(QStringLiteral("material-audio"));
        makeLegacy(legacy);
        // before the copy, everything is read where it always was
        QCOMPARE(paths::resolved(legacy, target), legacy);

        QCOMPARE(paths::copyLegacyDirectory(legacy, target), paths::Migration::Copied);
        QCOMPARE(read(target + QStringLiteral("/listening-history.jsonl")), QByteArray("{\"song\":1}\n"));
        QCOMPARE(read(target + QStringLiteral("/lyrics/abc.track.lrc")), QByteArray("[00:01.00]line\n"));
        QCOMPARE(read(target + QStringLiteral("/.hidden")), QByteArray("kept"));
        // the old folder is only read
        QCOMPARE(read(legacy + QStringLiteral("/listening-history.jsonl")), QByteArray("{\"song\":1}\n"));
        QCOMPARE(read(legacy + QStringLiteral("/lyrics/abc.track.lrc")), QByteArray("[00:01.00]line\n"));
        QVERIFY(leftovers(root.path()).isEmpty());
        QCOMPARE(paths::resolved(legacy, target), target);
    }

    void migrationNeverWritesOverTheNewFolder()
    {
        QTemporaryDir root;
        const QString legacy = root.filePath(QStringLiteral("Swiftify"));
        const QString target = root.filePath(QStringLiteral("material-audio"));
        makeLegacy(legacy);
        QVERIFY(write(target + QStringLiteral("/listening-history.jsonl"), "newer"));

        QCOMPARE(paths::copyLegacyDirectory(legacy, target), paths::Migration::AlreadyThere);
        QCOMPARE(read(target + QStringLiteral("/listening-history.jsonl")), QByteArray("newer"));
        QVERIFY(!QFileInfo::exists(target + QStringLiteral("/lyrics")));
        QCOMPARE(paths::resolved(legacy, target), target);
        // and nothing to copy is not a failure
        QCOMPARE(paths::copyLegacyDirectory(root.filePath(QStringLiteral("none")), root.filePath(QStringLiteral("new"))),
                 paths::Migration::NothingToCopy);
        QVERIFY(!QFileInfo::exists(root.filePath(QStringLiteral("new"))));
    }

    void migrationThatStopsHalfwayLeavesNothingAndKeepsTheOldFolder()
    {
        QTemporaryDir root;
        const QString legacy = root.filePath(QStringLiteral("Swiftify"));
        const QString target = root.filePath(QStringLiteral("material-audio"));
        makeLegacy(legacy);

        bool sawCopy = false;
        const auto outcome = paths::copyLegacyDirectory(legacy, target, [&](const QString &staging) {
            sawCopy = QFileInfo::exists(staging + QStringLiteral("/lyrics/abc.track.lrc"));
            return false; // as if the disk filled up before the copy was finished
        });
        QVERIFY(sawCopy);
        QCOMPARE(outcome, paths::Migration::Failed);
        QVERIFY(!QFileInfo::exists(target));
        QVERIFY(leftovers(root.path()).isEmpty());
        QCOMPARE(read(legacy + QStringLiteral("/lyrics/abc.track.lrc")), QByteArray("[00:01.00]line\n"));
        // this run goes on with the old folder, and the next start tries again
        QCOMPARE(paths::resolved(legacy, target), legacy);
        QCOMPARE(paths::copyLegacyDirectory(legacy, target), paths::Migration::Copied);
        QCOMPARE(read(target + QStringLiteral("/lyrics/abc.track.lrc")), QByteArray("[00:01.00]line\n"));
    }

    void migrationSharesDownloadedModelsInsteadOfCopyingThem()
    {
#ifdef Q_OS_UNIX
        QTemporaryDir root;
        const QString legacy = root.filePath(QStringLiteral("Swiftify"));
        const QString target = root.filePath(QStringLiteral("material-audio"));
        makeLegacy(legacy);
        QVERIFY(write(legacy + QStringLiteral("/models/w2v-bert-lyrics.gguf"), "model"));
        QVERIFY(write(legacy + QStringLiteral("/models/tifa-ja-st.onnx.part"), "half"));

        QCOMPARE(paths::copyLegacyDirectory(legacy, target), paths::Migration::Copied);
        const auto node = [](const QString &path) {
            struct stat about{};
            return ::stat(QFile::encodeName(path).constData(), &about) == 0 ? about.st_ino : ino_t(0);
        };
        // a whole model is one file under two names, taking no more space
        QCOMPARE(read(target + QStringLiteral("/models/w2v-bert-lyrics.gguf")), QByteArray("model"));
        QCOMPARE(node(target + QStringLiteral("/models/w2v-bert-lyrics.gguf")),
                 node(legacy + QStringLiteral("/models/w2v-bert-lyrics.gguf")));
        // a download still being appended to is copied, so the old one is untouched
        QCOMPARE(read(target + QStringLiteral("/models/tifa-ja-st.onnx.part")), QByteArray("half"));
        QVERIFY(node(target + QStringLiteral("/models/tifa-ja-st.onnx.part"))
                != node(legacy + QStringLiteral("/models/tifa-ja-st.onnx.part")));
        // and so is everything else
        QVERIFY(node(target + QStringLiteral("/listening-history.jsonl"))
                != node(legacy + QStringLiteral("/listening-history.jsonl")));
#else
        QSKIP("Hard links are checked through stat, a Unix call.");
#endif
    }

    void migrationOfAnUnreadableFileFallsBackToTheOldFolder()
    {
#ifdef Q_OS_UNIX
        QTemporaryDir root;
        const QString legacy = root.filePath(QStringLiteral("Swiftify"));
        const QString target = root.filePath(QStringLiteral("material-audio"));
        makeLegacy(legacy);
        const QString locked = legacy + QStringLiteral("/lyrics/locked.lrc");
        QVERIFY(write(locked, "secret"));
        QVERIFY(QFile::setPermissions(locked, {}));
        const auto unlock = qScopeGuard([&] { QFile::setPermissions(locked, QFile::ReadOwner | QFile::WriteOwner); });
        if (QFile(locked).open(QIODevice::ReadOnly)) QSKIP("Running with privileges that read any file.");

        QCOMPARE(paths::copyLegacyDirectory(legacy, target), paths::Migration::Failed);
        QVERIFY(!QFileInfo::exists(target));
        QVERIFY(leftovers(root.path()).isEmpty());
        QCOMPARE(paths::resolved(legacy, target), legacy);
        QCOMPARE(read(legacy + QStringLiteral("/listening-history.jsonl")), QByteArray("{\"song\":1}\n"));
#else
        QSKIP("File permissions are a Unix check.");
#endif
    }

    void migrationCopiesSettingsDataAndCacheOnce()
    {
#ifdef Q_OS_LINUX
        QTemporaryDir root;
        QVERIFY(root.isValid());
        const QByteArray previousData = qgetenv("XDG_DATA_HOME");
        const QByteArray previousCache = qgetenv("XDG_CACHE_HOME");
        const auto restore = qScopeGuard([&] {
            if (previousData.isNull()) qunsetenv("XDG_DATA_HOME");
            else qputenv("XDG_DATA_HOME", previousData);
            if (previousCache.isNull()) qunsetenv("XDG_CACHE_HOME");
            else qputenv("XDG_CACHE_HOME", previousCache);
        });
        qputenv("XDG_DATA_HOME", QFile::encodeName(root.filePath(QStringLiteral("data"))));
        qputenv("XDG_CACHE_HOME", QFile::encodeName(root.filePath(QStringLiteral("cache"))));
        QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, root.filePath(QStringLiteral("config")));

        const QString legacySettings = root.filePath(QStringLiteral("config/Swiftify/Swiftify.ini"));
        {
            QSettings old(QSettings::IniFormat, QSettings::UserScope, QStringLiteral("Swiftify"), QStringLiteral("Swiftify"));
            QCOMPARE(old.fileName(), legacySettings);
            old.setValue(QStringLiteral("windowControlsOnRight"), true);
        }
        makeLegacy(root.filePath(QStringLiteral("data/Swiftify")));
        QVERIFY(write(root.filePath(QStringLiteral("cache/Swiftify/lyrics/cached.json")), "cached"));
        QCOMPARE(paths::settingsFilePath(), legacySettings);
        QCOMPARE(paths::dataDirectory(), root.filePath(QStringLiteral("data/Swiftify")));

        const QStringList report = paths::migrateLegacyStorage();
        QCOMPARE(report.size(), 3);
        const QString currentSettings = root.filePath(QStringLiteral("config/material-audio/material-audio.ini"));
        QCOMPARE(paths::settingsFilePath(), currentSettings);
        QVERIFY(Settings(currentSettings).windowControlsOnRight());
        QCOMPARE(paths::dataDirectory(), root.filePath(QStringLiteral("data/material-audio")));
        QCOMPARE(paths::cacheDirectory(), root.filePath(QStringLiteral("cache/material-audio")));
        QCOMPARE(read(paths::dataDirectory() + QStringLiteral("/listening-history.jsonl")), QByteArray("{\"song\":1}\n"));
        QCOMPARE(read(paths::cacheDirectory() + QStringLiteral("/lyrics/cached.json")), QByteArray("cached"));
        // the cache is moved rather than copied: it can all be fetched again
        QVERIFY(!QFileInfo::exists(root.filePath(QStringLiteral("cache/Swiftify"))));
        // Swiftify's own files stay, for an older version or a way back
        QVERIFY(QFileInfo::exists(legacySettings));
        QVERIFY(QFileInfo::exists(root.filePath(QStringLiteral("data/Swiftify/listening-history.jsonl"))));

        // a later start copies nothing over what has changed since
        QVERIFY(write(paths::dataDirectory() + QStringLiteral("/listening-history.jsonl"), "newer"));
        {
            Settings(currentSettings).setWindowControlsOnRight(false);
        }
        paths::migrateLegacyStorage();
        QCOMPARE(read(paths::dataDirectory() + QStringLiteral("/listening-history.jsonl")), QByteArray("newer"));
        QVERIFY(!Settings(currentSettings).windowControlsOnRight());
#else
        QSKIP("The folders are pointed elsewhere through XDG variables, which only Linux reads.");
#endif
    }
};

QTEST_GUILESS_MAIN(SettingsTest)
#include "tst_settings.moc"
