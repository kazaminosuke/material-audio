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

#pragma once

#include "FakeCore.h"

#include "app/AppController.h"
#include "app/ErrorCenter.h"
#include "app/Settings.h"
#include "artwork/ArtworkCache.h"
#include "audio/AudioShaping.h"
#include "audio/SongRecognizer.h"
#include "playback/PlaybackProfiles.h"
#include "library/ArtistInfo.h"
#include "stats/HistoryPause.h"
#include "FakeLastFm.h"
#include "ai/AiHelper.h"
#include "ai/AiModels.h"
#include "ai/LyricsTools.h"
#include "playback/LyricsEditor.h"
#include "playback/SongAnalysis.h"
#include "library/LibraryStore.h"
#include "library/LyricsSearch.h"
#include "library/OfflineStore.h"
#include "library/SmartPlaylists.h"
#include "library/LocalLibrary.h"
#include "playback/PlaybackController.h"
#include "render/SpectrumSource.h"
#include "stats/PlayHistory.h"
#include "stats/StatsStore.h"
#include "spotify/CredentialStore.h"
#include "spotify/SpotifySession.h"
#include "theme/PlayerStyle.h"
#include "theme/Theme.h"
#include "system/DiscordPresence.h"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QImage>
#include <QNetworkAccessManager>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickRenderControl>
#include <QQuickRenderTarget>
#include <QQuickWindow>
#include <QTemporaryDir>
#include <QTest>
#if QT_CONFIG(vulkan) && __has_include(<vulkan/vulkan.h>)
#include <QVulkanInstance>
#endif
#include <rhi/qrhi.h>

#include <memory>

namespace swiftify::testing {

/// everything main() builds, around a core that plays nothing
struct ViewRig {
    QTemporaryDir directory;
    Settings settings {directory.filePath(QStringLiteral("swiftify.conf"))};
    Theme theme {&settings};
    ErrorCenter errors {nullptr};
    MemoryCredentialStore credentials;
    QNetworkAccessManager network;
    class TimingCore : public FakeCore {
    public:
        bool timingFixture = false;
        QCoro::Task<QByteArray> hear(QString, CancelToken token) override
        {
            throwIfCancelled(token);
            co_return timingFixture ? QByteArray(32'000, '\1') : QByteArray{};
        }
    };
    TimingCore core;
    SpotifySession session;
    PlaybackController player;
    DiscordPresence discord {&player, &settings};
    LibraryStore library;
    SongRecognizer songRecognizer {&core, &player, &library};
    AudioShaping sound {&core, &settings, &session};
    PlaybackProfiles profiles {&settings, &sound, &player, &core};
    // nothing is asked of Wikimedia: the setting starts off
    ArtistInfo artistInfo {&settings, &network, directory.filePath(QStringLiteral("artist-info"))};
    HistoryPause historyPause {&settings};
    SongAnalysis songAnalysis {&player, &core, &settings, directory.filePath(QStringLiteral("waveforms"))};
    AiModels aiModels {&settings, directory.filePath(QStringLiteral("models"))};
    AiHelper aiHelper;
    class ViewLyricsTools : public LyricsTools {
    public:
        using LyricsTools::LyricsTools;
        bool timingFixture = false;
    protected:
        std::function<bool()> preparationGuard(bool useGpu) const override
        {
            if (timingFixture) return [] { return true; };
            return LyricsTools::preparationGuard(useGpu);
        }
    };
    ViewLyricsTools lyricsTools {&player, &core, &settings, &aiModels, &aiHelper,
                             directory.filePath(QStringLiteral("translations"))};
    LyricsEditor lyricsEditor {&player, &lyricsTools};
    LocalLibrary localFiles {&settings, nullptr, directory.path()};
    AppController app {nullptr};
    ArtworkCache artwork {&network};
    PlayerStyle style {&player, &theme, &artwork};
    SpectrumSource spectrum {&core, &player};
    // the plays are kept in memory only, so a run leaves nothing behind
    PlayHistory listeningHistory {QString {}};
    PlayTracker listeningTracker {&player, &listeningHistory};
    LyricsSearch lyricsSearch {&player, &localFiles, &listeningHistory, directory.filePath(QStringLiteral("lyrics"))};
    StatsStore stats {&settings, &session, &listeningHistory, &listeningTracker};
    FakeLastFm lastFmService;
    LastFm lastFm {lastFmService.send(), lastFmService.vault(), &settings, directory.path()};
    OfflineStore offline {&core, &settings, &errors};
    SmartPlaylists smartPlaylists {&listeningHistory, &localFiles, directory.filePath(QStringLiteral("smart.json"))};
    QQmlEngine engine;

    static constexpr QSize kSize {1280, 780};
#if QT_CONFIG(vulkan) && __has_include(<vulkan/vulkan.h>)
    std::unique_ptr<QVulkanInstance> vulkan;
#endif
    std::unique_ptr<QQuickRenderControl> control;
    std::unique_ptr<QQuickWindow> window;
    std::unique_ptr<QRhiTexture> texture;
    std::unique_ptr<QRhiRenderBuffer> depthStencil;
    std::unique_ptr<QRhiTextureRenderTarget> target;
    std::unique_ptr<QRhiRenderPassDescriptor> pass;
    bool gpu = false;

    enum class RenderMode { OffscreenRhi, Window };

    static QString viewTimingModels(const QTemporaryDir &temp, Settings &settings, bool timingFixture)
    {
        const auto directory = temp.filePath(QStringLiteral("models"));
        if (!timingFixture || !QDir().mkpath(directory)) return directory;
        const AiModels absent(&settings, directory);
        const auto *model = absent.ear();
        QFile placeholder(model->path());
        if (placeholder.open(QIODevice::WriteOnly)) placeholder.resize(qint64(model->size()));
        return directory;
    }

    static QString viewTimingHelper(const QTemporaryDir &temp, bool timingFixture)
    {
        if (!timingFixture) return {};
        const auto path = temp.filePath(QStringLiteral("view-timing-helper"));
        QFile script(path);
        if (!script.open(QIODevice::WriteOnly)) return {};
        script.write(R"(#!/usr/bin/env python3
import json, os, sys, time
for line in sys.stdin.buffer:
    job = json.loads(line)
    id = job["id"]
    if job["job"] != "timing":
        print(json.dumps(dict(id=id, result={})), flush=True)
        continue
    pcm = sys.stdin.buffer.read(job["samples"] * 2)
    phase_ms = 10 if pcm[:320] == bytes(320) else 0
    for _ in range(500):
        if os.path.isfile(sys.argv[0] + ".release"):
            break
        time.sleep(0.01)
    def boundary(i, words):
        at = 500 + 1000 * i + phase_ms
        return dict(start=at, end=at+400, heard=True, confidence=0.94,
                    words=[dict(at=0, length=len(words.encode("utf-16-le")) // 2, start=at, end=at+400)])
    lines = [boundary(i, words) for i, words in enumerate(job["lines"])]
    print(json.dumps(dict(id=id, result=dict(lines=lines, confidence=0.9, agreement=1,
                                          anchored=True, offset=1200))), flush=True)
)");
        script.close();
        if (!script.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner)) return {};
        return path;
    }

    explicit ViewRig(bool spotifyEnabled = true, bool youtubeMusic = false,
                     RenderMode mode = RenderMode::OffscreenRhi, bool singingWorker = false, bool timingFixture = false)
        : session(&core, &credentials, &network, &errors, nullptr, spotifyEnabled)
        , player(&core, &session, &settings, &errors, nullptr, youtubeMusic)
        , library(&session, &settings, &errors, nullptr, youtubeMusic)
        , aiModels(&settings, viewTimingModels(directory, settings, timingFixture), nullptr, singingWorker)
        , aiHelper(viewTimingHelper(directory, timingFixture))
    {
        core.timingFixture = timingFixture;
        lyricsTools.timingFixture = timingFixture;
        // the tray's menu is native, and the platform tests run on has none
        settings.setTrayIcon(false);
        // Fallback sleeves use the same image provider as ordinary covers.
        // Install it just as main() does, even when a fixture has no remote art.
        engine.addImageProvider(QStringLiteral("art"), new ArtworkImageProvider);
        library.attachPlayer(&player);
        library.attachLocalFiles(&localFiles);
        library.attachSmartPlaylists(&smartPlaylists);
        if (mode == RenderMode::OffscreenRhi) {
            control = std::make_unique<QQuickRenderControl>();
            window = std::make_unique<QQuickWindow>(control.get());
            window->resize(kSize);
#if QT_CONFIG(vulkan) && __has_include(<vulkan/vulkan.h>)
            if (QQuickWindow::graphicsApi() == QSGRendererInterface::Vulkan
                || qEnvironmentVariable("QSG_RHI_BACKEND") == QStringLiteral("vulkan")) {
                vulkan = std::make_unique<QVulkanInstance>();
                if (vulkan->create()) window->setVulkanInstance(vulkan.get());
            }
#endif
            gpu = control->initialize() && attachTexture();
        }
        if (!gpu) {
            window = std::make_unique<QQuickWindow>();
#if QT_CONFIG(vulkan) && __has_include(<vulkan/vulkan.h>)
            if (vulkan && vulkan->isValid()) window->setVulkanInstance(vulkan.get());
#endif
            control.reset();
            window->resize(kSize);
        }
    }

    ~ViewRig()
    {
        // a request still waiting on the core finishes, cancelled, while
        // the player it belongs to is still here, not in the next test
        core.reset();
        settle();
        // the target goes before the window that draws into it
        window.reset();
        pass.reset();
        target.reset();
        depthStencil.reset();
        texture.reset();
        control.reset();
    }

    bool attachTexture()
    {
        QRhi *rhi = control->rhi();
        // as many pixels a point as the window has (QT_SCALE_FACTOR): one,
        // unless a run asks to see what a retina screen costs
        const qreal ratio = window->devicePixelRatio();
        const QSize pixels = (QSizeF(kSize) * ratio).toSize();
        texture.reset(rhi->newTexture(QRhiTexture::RGBA8, pixels, 1,
                                      QRhiTexture::RenderTarget | QRhiTexture::UsedAsTransferSource));
        depthStencil.reset(rhi->newRenderBuffer(QRhiRenderBuffer::DepthStencil, pixels, 1));
        if (!texture->create() || !depthStencil->create()) {
            return false;
        }
        QRhiTextureRenderTargetDescription description {QRhiColorAttachment(texture.get())};
        description.setDepthStencilBuffer(depthStencil.get());
        target.reset(rhi->newTextureRenderTarget(description));
        pass.reset(target->newCompatibleRenderPassDescriptor());
        target->setRenderPassDescriptor(pass.get());
        if (!target->create()) {
            return false;
        }
        QQuickRenderTarget renderTarget = QQuickRenderTarget::fromRhiRenderTarget(target.get());
        renderTarget.setDevicePixelRatio(ratio);
        window->setRenderTarget(renderTarget);
        return true;
    }

    QImage render()
    {
        if (!gpu) {
            window->show();
            settle();
            return window->grabWindow();
        }
        control->polishItems();
        control->beginFrame();
        control->sync();
        control->render();
        QRhiReadbackResult result;
        QRhiResourceUpdateBatch *readback = control->rhi()->nextResourceUpdateBatch();
        readback->readBackTexture(texture.get(), &result);
        control->commandBuffer()->resourceUpdate(readback);
        control->endFrame();
        const QImage image(reinterpret_cast<const uchar *>(result.data.constData()), result.pixelSize.width(),
                           result.pixelSize.height(), QImage::Format_RGBA8888_Premultiplied);
        return control->rhi()->isYUpInFramebuffer() ? image.flipped() : image.copy();
    }

    void playSomething()
    {
        QList<Song> queue;
        for (int index = 0; index < 4; ++index) {
            Song song;
            song.name = QStringLiteral("song%1").arg(index);
            song.artists = QStringLiteral("Artist");
            song.albumName = QStringLiteral("Album");
            // a music file of one's own: it plays from disk, with no login
            song.uri = QUrl::fromLocalFile(QStringLiteral("/music/song%1.flac").arg(index)).toString();
            song.durationMs = 200'000;
            queue.append(song);
        }
        player.play(queue[0], queue);
        settle();
        const auto call = core.take(QStringLiteral("playFile"));
        QVERIFY(call);
        call->succeed();
        settle();
        QVERIFY(player.isPlaying());
    }

    /// builds a view into the window, draws a frame of it, and hands it back
    std::unique_ptr<QQuickItem> show(const QString &type)
    {
        QQmlComponent component(&engine);
        component.loadFromModule("Swiftify", type);
        std::unique_ptr<QObject> object(component.create());
        if (!object) {
            qWarning().noquote() << component.errorString();
            return {};
        }
        std::unique_ptr<QQuickItem> item(qobject_cast<QQuickItem *>(object.release()));
        item->setParentItem(window->contentItem());
        item->setSize(kSize);
        settle();
        // twice: the first frame lays out what the second shows
        render();
        settle();
        frame = render();
        return item;
    }

    static void settle()
    {
        for (int pass = 0; pass < 5; ++pass) {
            QCoreApplication::processEvents();
        }
    }

    QImage frame;
};

} // namespace swiftify::testing
