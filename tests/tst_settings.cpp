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

#include "app/Settings.h"
#include "app/Translations.h"

#include <QSettings>
#include <QScopeGuard>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>

using swiftify::Settings;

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
        Settings legacy(path);
        QCOMPARE(legacy.lyricsTimingMode(), Settings::TimingAlways);
        QCOMPARE(legacy.automaticLyricsTiming(), Settings::IncludeLineTiming);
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
        const QStringList v1 {QStringLiteral("petitlyrics"), QStringLiteral("lyricsplus"), QStringLiteral("lrclib"),
                              QStringLiteral("netease"), QStringLiteral("qqmusic"), QStringLiteral("kugou")};
        const QStringList v2 {QStringLiteral("lyricsplus"), QStringLiteral("amll"), QStringLiteral("petitlyrics"),
                              QStringLiteral("kugou"), QStringLiteral("netease"), QStringLiteral("lrclib"),
                              QStringLiteral("qqmusic"), QStringLiteral("vocadb")};
        const QStringList now = Settings::defaultExternalLyricsProviders();
        const QStringList all = Settings::allExternalLyricsProviders();
        const QStringList optIn {QStringLiteral("genius"), QStringLiteral("utaten"),
                                 QStringLiteral("utanet"), QStringLiteral("jlyric")};
        // All 16 core alternative providers are enabled by default (synced first,
        // plain/auxiliary at tail), while the 4 optional web scrapers stay OFF by default.
        QCOMPARE(now.size(), 16);
        QCOMPARE(all, now + optIn);
        QVERIFY(now.contains(QStringLiteral("portato")));
        QVERIFY(now.contains(QStringLiteral("mytyping")));
        for (const QString &id : optIn) {
            QVERIFY(!now.contains(id));
            QVERIFY(all.contains(id));
        }
        QVERIFY(now.indexOf(QStringLiteral("portato")) == now.indexOf(QStringLiteral("betterlyrics")) + 1);
        QVERIFY(now.indexOf(QStringLiteral("mytyping")) == now.indexOf(QStringLiteral("vocadb")) + 1);
        QVERIFY(now.indexOf(QStringLiteral("unison")) < now.indexOf(QStringLiteral("vocadb")));
        QVERIFY(now.indexOf(QStringLiteral("mytyping")) < now.indexOf(QStringLiteral("followlyrics")));

        const auto save = [&](const QStringList &order_, const QStringList &enabled_, int version = 0) {
            QSettings settings(path, QSettings::IniFormat);
            settings.clear();
            if (version > 0) settings.setValue(QStringLiteral("externalLyricsSources"), version);
            settings.setValue(order, order_);
            settings.setValue(enabled, enabled_);
        };
        // v1 default setup migrates to the 16 default-ON providers without auto-enabling opt-in web sources
        save(v1 + QStringList(QStringLiteral("unison")), v1 + QStringList(QStringLiteral("unison")));
        {
            Settings settings(path);
            QCOMPARE(settings.activeExternalLyricsProviders(), now);
            QCOMPARE(settings.externalLyricsOrder(), all);
            for (const QString &id : optIn) {
                QVERIFY(!settings.isExternalLyricsProviderEnabled(id));
            }
            settings.setExternalLyricsProviderEnabled(now.last(), false);
        }
        // migration runs once; subsequent opt-out stays off
        QVERIFY(!Settings(path).isExternalLyricsProviderEnabled(now.last()));

        // v2 default setup migrates to the 16 default-ON providers; v3 keeps user opt-outs and appends opt-in sources unchecked
        save(v2 + QStringList {QStringLiteral("paxsenix"), QStringLiteral("followlyrics")}, v2, 2);
        {
            Settings settings(path);
            QCOMPARE(settings.activeExternalLyricsProviders(), now);
            settings.setExternalLyricsProviderEnabled(QStringLiteral("mytyping"), false);
            settings.setExternalLyricsProviderEnabled(QStringLiteral("genius"), true);
        }
        {
            Settings reopened(path);
            QVERIFY(!reopened.isExternalLyricsProviderEnabled(QStringLiteral("mytyping")));
            QVERIFY(reopened.isExternalLyricsProviderEnabled(QStringLiteral("genius")));
            QVERIFY(!reopened.isExternalLyricsProviderEnabled(QStringLiteral("utaten")));
        }

        // v3 config preserves existing enabled list and appends the 4 opt-in sources unchecked
        QStringList v3Enabled = now;
        v3Enabled.removeAll(QStringLiteral("followlyrics"));
        save(now, v3Enabled, 3);
        {
            Settings settings(path);
            QCOMPARE(settings.activeExternalLyricsProviders(), v3Enabled);
            QCOMPARE(settings.externalLyricsOrder(), all);
            for (const QString &id : optIn) {
                QVERIFY(!settings.isExternalLyricsProviderEnabled(id));
            }
        }

        // YouTube's captions were a source of songs' lyrics: left out as the file is read
        const QString captions = QStringLiteral("youtube_captions");
        for (int version : {0, 3, 4}) {
            save(QStringList(captions) + now, {QStringLiteral("lrclib"), captions}, version);
            Settings settings(path);
            QVERIFY(!settings.externalLyricsOrder().contains(captions));
            QVERIFY(!settings.externalLyricsEnabledProviders().contains(captions));
            QCOMPARE(settings.activeExternalLyricsProviders(), QStringList(QStringLiteral("lrclib")));
            settings.setExternalLyricsProviderEnabled(captions, true);
            QVERIFY(!settings.isExternalLyricsProviderEnabled(captions));
        }

        // what was arranged or turned off is preserved, while new providers remain visible in order
        const QStringList few {QStringLiteral("lrclib"), QStringLiteral("petitlyrics")};
        save(few, few);
        {
            Settings settings(path);
            QCOMPARE(settings.activeExternalLyricsProviders(), few);
            QVERIFY(settings.externalLyricsOrder().contains(QStringLiteral("portato")));
            QVERIFY(settings.externalLyricsOrder().contains(QStringLiteral("mytyping")));
            for (const QString &id : optIn) {
                QVERIFY(settings.externalLyricsOrder().contains(id));
                QVERIFY(!settings.isExternalLyricsProviderEnabled(id));
            }
        }
        Settings fresh(directory.filePath(QStringLiteral("new.conf")));
        QCOMPARE(fresh.activeExternalLyricsProviders(), now);
        QCOMPARE(fresh.externalLyricsOrder(), all);
        for (const QString &id : optIn) {
            QVERIFY(!fresh.isExternalLyricsProviderEnabled(id));
        }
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
            QVERIFY(!settings.lyricsRestDots());
            settings.setLyricsRestDots(true);
            settings.setSmoothLyrics(false);
        }
        Settings reopened(path);
        QVERIFY(!reopened.smoothLyrics());
        QVERIFY(reopened.lyricsRestDots());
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

    void malformedNumbersKeepPreferencesAtTheirDefaults()
    {
        QTemporaryDir directory;
        QVERIFY(directory.isValid());
        const auto path = directory.filePath(QStringLiteral("Swiftify.ini"));
        {
            QSettings ini(path, QSettings::IniFormat);
            for (const char *key : {"zoom", "lyricsLookahead", "crossfadeDurationSeconds"}) {
                ini.setValue(QLatin1StringView(key), QStringLiteral("invalid"));
            }
            ini.setValue(QStringLiteral("lyricsGlobalOffsetMs"), QStringLiteral("-275"));
        }
        const Settings defaults(directory.filePath(QStringLiteral("defaults.ini")));
        Settings restored(path);
        QCOMPARE(restored.zoom(), defaults.zoom());
        QCOMPARE(restored.lyricsLookahead(), defaults.lyricsLookahead());
        QCOMPARE(restored.crossfadeDurationSeconds(), defaults.crossfadeDurationSeconds());
        QCOMPARE(restored.lyricsGlobalOffsetMs(), -275);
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

    void statsSourcePersistsAndFallsBackFromLegacyStatsFm()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            Settings settings(path);
            QCOMPARE(settings.statsSource(), QStringLiteral("local"));
            QSignalSpy spy(&settings, &Settings::statsSourceChanged);
            settings.setStatsSource(QStringLiteral("lastfm"));
            settings.setStatsSource(QStringLiteral("lastfm"));
            QCOMPARE(spy.count(), 1);
            QCOMPARE(settings.statsSource(), QStringLiteral("lastfm"));
            // legacy or unknown source values are safely ignored
            settings.setStatsSource(QStringLiteral("statsfm"));
            settings.setStatsSource(QStringLiteral("unknown"));
            QCOMPARE(spy.count(), 1);
            QCOMPARE(settings.statsSource(), QStringLiteral("lastfm"));
        }
        {
            Settings reopened(path);
            QCOMPARE(reopened.statsSource(), QStringLiteral("lastfm"));
        }
        // legacy config containing statsSource = "statsfm" falls back safely to "local"
        {
            QSettings raw(path, QSettings::IniFormat);
            raw.setValue(QStringLiteral("statsSource"), QStringLiteral("statsfm"));
            raw.setValue(QStringLiteral("statsFmUsername"), QStringLiteral("legacy-user"));
        }
        {
            Settings migrated(path);
            QCOMPARE(migrated.statsSource(), QStringLiteral("local"));
        }
        {
            QSettings raw(path, QSettings::IniFormat);
            raw.setValue(QStringLiteral("statsSource"), QStringLiteral("unrecognized"));
        }
        Settings fallback(path);
        QCOMPARE(fallback.statsSource(), QStringLiteral("local"));
    }

    void youtubeAutoplayModePersistsAndFallsBackToRadio()
    {
        QTemporaryDir directory;
        const QString path = directory.filePath(QStringLiteral("swiftify.conf"));
        {
            Settings settings(path);
            QCOMPARE(settings.youtubeAutoplayMode(), QStringLiteral("radio"));
            QSignalSpy spy(&settings, &Settings::youtubeAutoplayModeChanged);
            settings.setYoutubeAutoplayMode(QStringLiteral("library"));
            settings.setYoutubeAutoplayMode(QStringLiteral("library"));
            QCOMPARE(spy.count(), 1);
            QCOMPARE(settings.youtubeAutoplayMode(), QStringLiteral("library"));
            // invalid mode values are safely ignored without crashing or emitting
            settings.setYoutubeAutoplayMode(QStringLiteral("bogus"));
            settings.setYoutubeAutoplayMode(QString());
            QCOMPARE(spy.count(), 1);
            QCOMPARE(settings.youtubeAutoplayMode(), QStringLiteral("library"));
        }
        {
            Settings reopened(path);
            QCOMPARE(reopened.youtubeAutoplayMode(), QStringLiteral("library"));
        }
        {
            QSettings raw(path, QSettings::IniFormat);
            raw.setValue(QStringLiteral("youtubeAutoplayMode"), QStringLiteral("unrecognized"));
        }
        Settings fallback(path);
        QCOMPARE(fallback.youtubeAutoplayMode(), QStringLiteral("radio"));
    }
};

QTEST_GUILESS_MAIN(SettingsTest)
#include "tst_settings.moc"
