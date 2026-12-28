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

#include "ViewRig.h"
#include "app/Fonts.h"
#include "spotify/SpotifyTypes.h"
#include <QLineF>
#include <QPointingDevice>
#include <QQmlComponent>
#include <QSignalSpy>
#include <QtQml/qqmlextensionplugin.h>
Q_IMPORT_QML_PLUGIN(SwiftifyPlugin)
using namespace swiftify;
class MenuTest : public QObject {
    Q_OBJECT
private slots:
    void initTestCase() { fonts::loadIconFont(); fonts::loadInterfaceFont(); }
    void menuPositionStaysStableDuringEntry_data() {
        QTest::addColumn<int>("windowHeight");
        QTest::newRow("short-window") << 400;
        QTest::newRow("full-height-window") << 780;
    }
    void menuPositionStaysStableDuringEntry() {
        QFETCH(int, windowHeight);
        testing::ViewRig rig;
        // A tiling compositor otherwise changes the initial client size
        // during menu entry, which correctly moves a viewport-clamped popup.
        const QSize viewport(1280, windowHeight);
        rig.window->setMinimumSize(viewport);
        rig.window->setMaximumSize(viewport);
        rig.window->resize(viewport);
        QQmlComponent component(&rig.engine);
        component.setData("import QtQuick\nimport Swiftify\nItem { width: 1280; height: 400; property alias loader: loader; ToolbarButton { id: anchor; x: 1220; y: 24; size: 40; effect: ToolbarButton.Spin; onClicked: loader.popupAt(anchor, 0, height) } function openMenu() { anchor.clicked() } MenuLoader { id: loader; sourceComponent: PlaybackMenu {} } }", QUrl());
        std::unique_ptr<QObject> root(component.create());
        QVERIFY2(root, qPrintable(component.errorString()));
        qobject_cast<QQuickItem *>(root.get())->setParentItem(rig.window->contentItem());
        rig.window->show();
        QVERIFY(QTest::qWaitForWindowExposed(rig.window.get()));
        QCOMPARE(rig.window->size(), viewport);
        for (int opening = 0; opening < 3; ++opening) {
            QVERIFY(QMetaObject::invokeMethod(root.get(), "openMenu"));
            auto *loader = root->property("loader").value<QObject *>();
            auto *menu = loader->property("item").value<QObject *>();
            QVERIFY(menu);
            QVERIFY2(qFuzzyCompare(menu->property("scale").toReal(), 1.0), "Popup scales its own bounds while opening");
            auto *content = menu->property("contentItem").value<QQuickItem *>();
            QVERIFY(content);
            rig.render();
            const QPointF initialPosition = content->mapToScene(QPointF(0, 0));
            const qreal initialX = menu->property("x").toReal();
            const qreal initialY = menu->property("y").toReal();
            for (int tick = 0; tick < 100; ++tick) {
                QTest::qWait(5);
                rig.render();
                QVERIFY2(QLineF(initialPosition, content->mapToScene(QPointF(0, 0))).length() < 1, "Menu follows its animated anchor across the window");
                QVERIFY2(qAbs(menu->property("x").toReal() - initialX) < 1, "Menu moves horizontally while entering");
                QVERIFY2(qAbs(menu->property("y").toReal() - initialY) < 1, "Menu jumps vertically while entering");
            }
            QVERIFY(menu->property("opened").toBool());
            const QString preview = qEnvironmentVariable("SWIFTIFY_MENU_PREVIEW");
            if (!preview.isEmpty()) QVERIFY(rig.render().save(preview));
            QVERIFY(QMetaObject::invokeMethod(root.get(), "openMenu"));
            QTRY_VERIFY(!menu->property("visible").toBool());
            QVERIFY(QMetaObject::invokeMethod(root.get(), "openMenu"));
            QTRY_VERIFY(menu->property("opened").toBool());
            QTest::mouseClick(rig.window.get(), Qt::LeftButton, Qt::NoModifier, QPoint(100, 200));
            QTRY_VERIFY(!menu->property("visible").toBool());
        }
    }

    // Adapted 2026-12-13 from Swiftify (GPL-3.0-or-later)
    // https://github.com/swiftify-org/swiftify/commit/70e387d5c19d7c252660a2735d48f55fb9e148b6
    void songMenuInput_data()
    {
        QTest::addColumn<QString>("row");
        QTest::addColumn<qreal>("zoom");
        QTest::newRow("playlist") << QStringLiteral("SongRow") << qreal(1);
        QTest::newRow("queue-zoom-in") << QStringLiteral("QueueRow") << qreal(1.5);
        QTest::newRow("immersive-zoom-out") << QStringLiteral("ImmersiveQueueRow") << qreal(0.7);
    }

    void songMenuInput()
    {
        QFETCH(QString, row);
        QFETCH(qreal, zoom);
        const bool queue = row != QStringLiteral("SongRow");
        testing::ViewRig rig(false, true, testing::ViewRig::RenderMode::Window);
        rig.settings.setZoom(zoom);
        rig.settings.setPerformanceMode(true);
        rig.playSomething();
        QSignalSpy paused(&rig.player, &PlaybackController::pauseRequested);
        QQmlComponent main(&rig.engine, QUrl(QStringLiteral("qrc:/qt/qml/Swiftify/qml/Main.qml")));
        std::unique_ptr<QObject> app(main.create());
        QVERIFY2(app, qPrintable(main.errorString()));
        auto *window = qobject_cast<QQuickWindow *>(app.get());
        QVERIFY(window);
        QVERIFY(QTest::qWaitForWindowExposed(window));
        auto *host = window->findChild<QQuickItem *>(QStringLiteral("mainViewport"));
        auto *menu = window->findChild<QObject *>(QStringLiteral("songOptionsMenu"));
        QVERIFY(host && menu);

        // Mount the three real delegates in the window's zoomed viewport,
        // above the page but below the overlay. No account or network required.
        Song song;
        song.name = QStringLiteral("Menu target");
        song.uri = QStringLiteral("file:///music/target.flac");
        QVariantMap props{{QStringLiteral("song"), QVariant::fromValue(song)}};
        if (!queue) {
            props.insert(QStringLiteral("index"), 0);
            props.insert(QStringLiteral("allowsPlaylistRemoval"), true);
        }
        QQmlComponent component(&rig.engine);
        component.loadFromModule("Swiftify", row);
        std::unique_ptr<QObject> root(component.createWithInitialProperties(props));
        QVERIFY2(root, qPrintable(component.errorString()));
        auto *item = qobject_cast<QQuickItem *>(root.get());
        QVERIFY(item);
        item->setParentItem(host);
        item->setPosition({32, 40});
        item->setWidth(520);
        item->setZ(100);
        auto *more = root->findChild<QQuickItem *>(queue ? QStringLiteral("queueMoreButton") : QStringLiteral("songMoreButton"));
        QVERIFY(more);
        QTest::mouseMove(window, QPoint(8, 8));
        testing::ViewRig::settle();
        std::unique_ptr<QPointingDevice> touch(QTest::createTouchDevice(QInputDevice::DeviceType::TouchScreen));
        const QPoint point = more->mapToScene(QPointF(more->width() / 2, more->height() / 2)).toPoint();
        const auto tap = [&] {
            QTest::touchEvent(window, touch.get()).press(0, point);
            testing::ViewRig::settle();
            QTest::touchEvent(window, touch.get()).release(0, point);
        };
        const auto anchorCorner = [&] {
            return more->parentItem()->mapToScene(more->position() + QPointF(0, more->height()));
        };
        const auto initial = anchorCorner();
        tap();
        QTRY_VERIFY(menu->property("opened").toBool());
        QCOMPARE(menu->property("queueActions").toBool(), queue);
        QCOMPARE(menu->property("allowsPlaylistRemoval").toBool(), !queue);
        QVERIFY(!menu->property("canRemove").toBool()); // no selected playlist
        QCOMPARE(menu->property("song").value<Song>().instanceId, song.instanceId);
        auto *content = menu->property("contentItem").value<QQuickItem *>();
        QVERIFY(content);
        const QPointF corner(-menu->property("leftPadding").toReal(), -menu->property("topPadding").toReal());
        QVERIFY2(QLineF(initial, content->mapToScene(corner)).length() < 4, "Menu did not open below the button");
        tap();
        QTRY_VERIFY(!menu->property("visible").toBool());

        more->forceActiveFocus(Qt::TabFocusReason);
        const auto expected = anchorCorner();
        QTest::keyClick(window, Qt::Key_Space);
        QCOMPARE(paused.count(), 0);
        QTRY_VERIFY(menu->property("opened").toBool());
        QVERIFY(QLineF(expected, content->mapToScene(corner)).length() < 4);
        QTest::keyClick(window, Qt::Key_Escape);
        QTRY_VERIFY(!menu->property("visible").toBool());

        // A secondary click must not reuse the last button as popup parent.
        QTest::mouseClick(window, Qt::RightButton, Qt::NoModifier, host->mapToScene(QPointF(120, 61)).toPoint());
        QTRY_VERIFY(menu->property("opened").toBool());
        QCOMPARE(menu->property("parent").value<QQuickItem *>(), host->parentItem());
        QCOMPARE(menu->property("queueActions").toBool(), queue);
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier, QPoint(window->width() - 3, window->height() - 3));
        QTRY_VERIFY(!menu->property("visible").toBool());

        host->forceActiveFocus();
        QTest::keyClick(window, Qt::Key_Space);
        QCOMPARE(paused.count(), 1);
    }

    void menuRefreshesMetadataOnReopen()
    {
        testing::ViewRig rig(false, true, testing::ViewRig::RenderMode::Window);
        rig.settings.setPerformanceMode(true);
        rig.library.setYoutubeSignedIn(true, false);
        Playlist playlist;
        playlist.id = QStringLiteral("PLmenu");
        playlist.uri = QStringLiteral("youtube:playlist:PLmenu");
        playlist.youtubeOwned = true;
        rig.library.selectPlaylist(playlist);
        QVERIFY(rig.library.isSelectedPlaylistEditable());
        Song initial;
        initial.name = QStringLiteral("Before");
        initial.uri = QStringLiteral("youtube:track:abcdefghijk");
        auto *songs = rig.library.playlistSongs();
        songs->setSongs({initial});

        QQmlComponent component(&rig.engine);
        component.setData(R"QML(
            import QtQuick
            import Swiftify
            Item {
                property song initial
                property alias menu: menu
                SongRow { id: row; width: 520; index: 0; song: initial; songs: Library.playlistSongs; allowsPlaylistRemoval: true }
                SongOptionsMenu { id: menu }
                Connections {
                    target: SongMenus
                    function onRequested(song: song, allowsPlaylistRemoval: bool, fromQueue: bool, anchor: Item) {
                        menu.openFor(song, allowsPlaylistRemoval, fromQueue, anchor)
                    }
                }
                function showMenu() { row.openMenu(null) }
                function closeMenu() { menu.close() }
            }
        )QML", QUrl());
        std::unique_ptr<QObject> host(component.createWithInitialProperties({{QStringLiteral("initial"), QVariant::fromValue(initial)}}));
        QVERIFY2(host, qPrintable(component.errorString()));
        qobject_cast<QQuickItem *>(host.get())->setParentItem(rig.window->contentItem());
        rig.window->show();
        auto *menu = host->property("menu").value<QObject *>();
        QVERIFY(menu);
        auto *remove = menu->findChild<QQuickItem *>(QStringLiteral("removeFromPlaylistItem"));
        QVERIFY(remove);
        const auto reopen = [&](const Song &current, bool removable) {
            QVERIFY(QMetaObject::invokeMethod(host.get(), "closeMenu"));
            QTRY_VERIFY(!menu->property("visible").toBool());
            songs->setSongs({current});
            QVERIFY(QMetaObject::invokeMethod(host.get(), "showMenu"));
            QTRY_VERIFY(menu->property("opened").toBool());
            QCOMPARE(menu->property("song").value<Song>().name, current.name);
            QCOMPARE(menu->property("song").value<Song>().playlistItemId, current.playlistItemId);
            QCOMPARE(menu->property("canRemove").toBool(), removable);
            QCOMPARE(remove->isEnabled(), removable);
        };
        Song updated = initial;
        updated.name = QStringLiteral("After");
        updated.playlistItemId = QStringLiteral("known");
        reopen(initial, false);
        reopen(updated, true);
        reopen(initial, false);
        reopen(updated, true);
        rig.library.showPlaylists();
        QVERIFY(!menu->property("canRemove").toBool());
        QVERIFY(!menu->property("allowsPlaylistRemoval").toBool());
        QVERIFY(!remove->isEnabled());
    }

    void songQueueActionsHaveDistinctDestinations()
    {
        testing::ViewRig rig(false, true, testing::ViewRig::RenderMode::Window);
        rig.playSomething();
        QQmlComponent component(&rig.engine);
        component.loadFromModule("Swiftify", "SongOptionsMenu");
        std::unique_ptr<QObject> menu(component.create());
        QVERIFY2(menu, qPrintable(component.errorString()));

        const auto trigger = [&](const QString &label, const QString &name) {
            Song song;
            song.uri = QStringLiteral("file:///music/%1.flac").arg(name);
            song.name = name;
            QVERIFY(menu->setProperty("song", QVariant::fromValue(song)));
            const int count = menu->property("count").toInt();
            for (int index = 0; index < count; ++index) {
                QQuickItem *entry = nullptr;
                QMetaObject::invokeMethod(menu.get(), "itemAt", Q_RETURN_ARG(QQuickItem *, entry), Q_ARG(int, index));
                if (entry && entry->property("text").toString() == label) {
                    QVERIFY(QMetaObject::invokeMethod(entry, "triggered"));
                    return;
                }
            }
            QFAIL(qPrintable(label));
        };
        trigger(QStringLiteral("Add to Queue"), QStringLiteral("request1"));
        trigger(QStringLiteral("Play Next"), QStringLiteral("next"));
        trigger(QStringLiteral("Add to Queue"), QStringLiteral("request2"));
        trigger(QStringLiteral("Play Last"), QStringLiteral("last"));
        QStringList names;
        for (const auto &song : rig.player.upNextSongs()) names.append(song.name);
        const QStringList expected{QStringLiteral("next"), QStringLiteral("request1"), QStringLiteral("request2"),
                                   QStringLiteral("song1"), QStringLiteral("song2"), QStringLiteral("song3"),
                                   QStringLiteral("last")};
        QCOMPARE(names, expected);
    }

    void songMenuShowsIndividualArtistsWhenMultiple()
    {
        testing::ViewRig rig(false, true, testing::ViewRig::RenderMode::Window);
        rig.settings.setPerformanceMode(true);
        QQmlComponent component(&rig.engine);
        component.loadFromModule("Swiftify", "SongOptionsMenu");
        std::unique_ptr<QObject> menu(component.createWithInitialProperties(
            {{QStringLiteral("parent"), QVariant::fromValue(rig.window->contentItem())}}));
        QVERIFY2(menu, qPrintable(component.errorString()));
        rig.window->show();
        QVERIFY(QTest::qWaitForWindowExposed(rig.window.get()));

        Artist first {QStringLiteral("UCartist1"), QStringLiteral("DECO*27"), {}, QStringLiteral("youtube:artist:UCartist1")};
        Artist second {QStringLiteral("UCartist2"), QStringLiteral("PinocchioP"), {}, QStringLiteral("youtube:artist:UCartist2")};

        Song multi;
        multi.uri = QStringLiteral("youtube:track:abcdefghijk");
        multi.name = QStringLiteral("Collab");
        multi.artists = QStringLiteral("DECO*27, PinocchioP");
        multi.artistItems = {first, second};
        QVERIFY(menu->setProperty("song", QVariant::fromValue(multi)));
        QVERIFY(QMetaObject::invokeMethod(menu.get(), "popup"));
        QTRY_VERIFY(menu->property("opened").toBool());

        auto *singleItem = menu->findChild<QQuickItem *>(QStringLiteral("goToArtistItem"));
        auto *subMenuItem = menu->findChild<QQuickItem *>(QStringLiteral("goToArtistSubMenuItem"));
        auto *subMenu = menu->property("artistsMenu").value<QObject *>();
        QVERIFY(singleItem && subMenuItem && subMenu);
        QCOMPARE(menu->property("multipleArtists").toBool(), true);
        QVERIFY(!singleItem->isVisible());
        QVERIFY(subMenuItem->isVisible());
        QCOMPARE(subMenuItem->property("symbol").toString(), QStringLiteral("person"));
        QCOMPARE(subMenu->property("count").toInt(), 2);

        QQuickItem *secondEntry = nullptr;
        QMetaObject::invokeMethod(subMenu, "itemAt", Q_RETURN_ARG(QQuickItem *, secondEntry), Q_ARG(int, 1));
        QVERIFY(secondEntry);
        QCOMPARE(secondEntry->property("text").toString(), QStringLiteral("PinocchioP"));
        QVERIFY(QMetaObject::invokeMethod(secondEntry, "triggered"));
        QCOMPARE(rig.library.page(), LibraryStore::Page::Artist);
        QCOMPARE(rig.library.currentArtist().id, QStringLiteral("UCartist2"));

        // Switching back to a single-artist track restores the single item and removes the submenu.
        Song solo;
        solo.uri = QStringLiteral("youtube:track:lmnopqrstuv");
        solo.name = QStringLiteral("Solo");
        solo.artists = QStringLiteral("DECO*27");
        solo.artistItems = {first};
        QVERIFY(menu->setProperty("song", QVariant::fromValue(solo)));
        QVERIFY(QMetaObject::invokeMethod(menu.get(), "popup"));
        QTRY_VERIFY(menu->property("opened").toBool());
        QCOMPARE(menu->property("multipleArtists").toBool(), false);
        QVERIFY(singleItem->isVisible());
        QVERIFY(!menu->findChild<QQuickItem *>(QStringLiteral("goToArtistSubMenuItem")));
        QVERIFY(QMetaObject::invokeMethod(singleItem, "triggered"));
        QCOMPARE(rig.library.currentArtist().id, QStringLiteral("UCartist1"));
    }
};
QTEST_MAIN(MenuTest)
#include "tst_menus.moc"
