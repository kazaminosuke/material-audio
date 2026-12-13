// SPDX-License-Identifier: GPL-3.0-or-later
// Swiftify native Qt overscroll probe, 2026-12-13. Original test harness.
// Reference component: Swiftify PR #167, TheFoxyyDev (GPL-3.0-or-later),
// https://github.com/swiftify-org/swiftify/commit/70e387d5c19d7c252660a2735d48f55fb9e148b6
// Original.qml, if available, is loaded unmodified from that revision by run.sh.
#include <QDir>
#include <QElapsedTimer>
#include <QGuiApplication>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickWindow>
#include <QSGRendererInterface>
#include <QTest>
#include <QWheelEvent>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <ctime>
#include <memory>

static double cpuMs()
{
    struct timespec tv;
    clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &tv);
    return tv.tv_sec * 1000.0 + tv.tv_nsec / 1e6;
}

int main(int argc, char **argv)
{
    // Keep the render callbacks and samples on the same thread.
    qputenv("QSG_RENDER_LOOP", "basic");
    QGuiApplication app(argc, argv);
    if (argc < 2)
        return 1;
    const QByteArray mode(argv[1]);
    const bool horizontal = argc > 2 && QByteArray(argv[2]) == "h";
    const bool effect = (mode != "none" && mode != "reduced");
    QQmlEngine engine;
    engine.addImportPath(QDir::currentPath());
    QQuickWindow window;
    window.resize(1080, 680);
    window.setColor(QColor("#14141b"));
    QQmlComponent component(&engine);
    QByteArray content = R"(import QtQuick
import Swiftify
ListView {
    id: view
    property bool horizontal: HORIZ
    property bool reduced: false
    onReducedChanged: Appearance.reduceMotion = reduced
    orientation: horizontal ? ListView.Horizontal : ListView.Vertical
    model: 200
    clip: true
    spacing: 4
    cacheBuffer: 640
    topMargin: horizontal ? 0 : 36
    leftMargin: horizontal ? 36 : 0
    bottomMargin: horizontal ? 0 : 20
    rightMargin: horizontal ? 20 : 0
    reuseItems: true
    EFFECT
    delegate: Rectangle {
        required property int index
        radius: 12
        color: index % 2 === 0 ? "#202029" : "#24242a"
        width: view.horizontal ? 160 : view.width
        height: view.horizontal ? view.height : 60
        Rectangle { x: 8; y: 6; width: 48; height: 48; radius: 8; color: "#00515f" }
        Text { x: 64; y: 9; text: "Song " + index; color: "#eeeeff"; font.pixelSize: 18 }
        Text { x: 64; y: 31; text: "Album " + Math.floor(index / 12); color: "#c5c5ca"; font.pixelSize: 15 }
    }
}
)";
    QByteArray hook =
        mode == "none"
            ? "boundsBehavior: Flickable.StopAtBounds"
            : (mode == "upstream"
                   ? "Original { target: view; objectName: \"effect\" }"
                   : "OverscrollStretch { target: view; horizontal: view.horizontal; objectName: \"effect\" }");
    content.replace("EFFECT", hook);
    content.replace("HORIZ", horizontal ? "true" : "false");
    component.setData(content, QUrl::fromLocalFile(QDir::currentPath() + "/Bench.qml"));
    if (!component.isReady()) {
        qWarning() << component.errorString();
        return 1;
    }
    std::unique_ptr<QQuickItem> list(qobject_cast<QQuickItem *>(component.create()));
    if (!list) {
        qWarning() << component.errorString();
        return 1;
    }
    list->setParentItem(window.contentItem());
    list->setSize({1080, 680});
    list->setProperty("reduced", mode == "reduced");
    auto *effectObject = list->findChild<QObject *>("effect");
    auto *transform = effectObject ? effectObject->property("stretchTransform").value<QObject *>() : nullptr;
    auto *contentItem = list->property("contentItem").value<QQuickItem *>();
    if (!contentItem || (mode != "none" && !transform)) {
        qWarning("bad view");
        return 1;
    }
    auto position = [&]() { return list->property(horizontal ? "contentX" : "contentY").toDouble(); };
    auto scale = [&]() { return transform ? transform->property(horizontal ? "xScale" : "yScale").toDouble() : 1.0; };
    auto edge = [&](bool end) {
        double origin = list->property(horizontal ? "originX" : "originY").toDouble();
        return origin + (end ? list->property(horizontal ? "contentWidth" : "contentHeight").toDouble() + 20. -
                                   (horizontal ? list->width() : list->height())
                             : -36.);
    };
    auto point = [&](int n) { return horizontal ? QPoint(480 + n, 300) : QPoint(530, 320 + n); };
    auto setPos = [&](double n) { list->setProperty(horizontal ? "contentX" : "contentY", n); };
    auto overshoot = [&]() {
        return list->property(horizontal ? "horizontalOvershoot" : "verticalOvershoot").toDouble();
    };
    // Rendering signal interval, not a GPU completion fence or frame rate.
    QElapsedTimer clock;
    clock.start();
    double start = 0, phaseWall = 0, phaseCpu = 0;
    QList<double> draw;
    QObject sampleLifetime; // Disconnect before draw and the timer are destroyed.
    auto now = [&]() { return clock.nsecsElapsed() / 1e6; };
    QObject::connect(&window, &QQuickWindow::beforeRendering, &sampleLifetime, [&] { start = now(); }, Qt::DirectConnection);
    QObject::connect(
        &window, &QQuickWindow::afterRendering, &sampleLifetime, [&] { draw.push_back(now() - start); },
        Qt::DirectConnection);
    auto begin = [&]() {
        draw.clear();
        phaseWall = now();
        phaseCpu = cpuMs();
    };
    auto print = [&](const char *name) {
        double cpu = cpuMs() - phaseCpu, wall = now() - phaseWall;
        std::sort(draw.begin(), draw.end());
        auto q = [&](double fraction) {
            return draw.isEmpty() ? 0. : draw[qMax<qsizetype>(0, qsizetype(std::ceil(fraction * draw.size())) - 1)];
        };
        printf("phase=%s mode=%s axis=%c frames=%lld cpu_ms=%.2f wall_ms=%.2f cpu_pct=%.2f median_ms=%.4f "
               "p95_ms=%.4f min_ms=%.4f max_ms=%.4f\n",
               name, mode.constData(), horizontal ? 'x' : 'y', (long long)draw.size(), cpu, wall, 100 * cpu / wall,
               q(.50), q(.95), q(0), q(1));
        fflush(stdout);
    };
    window.show();
    if (!QTest::qWaitForWindowExposed(&window, 3000))
        return 2;
    QTest::qWait(150);
    qInfo() << "Platform:" << app.platformName() << "RHI:" << window.rendererInterface()->graphicsApi()
            << "Size:" << list->size();
    const auto expected =
        app.platformName() == "wayland" ? QSGRendererInterface::Vulkan : QSGRendererInterface::Software;
    if (window.rendererInterface()->graphicsApi() != expected) {
        qWarning("Unexpected graphics backend");
        return 2;
    }
    std::unique_ptr<QPointingDevice> touch(QTest::createTouchDevice(QInputDevice::DeviceType::TouchScreen));
    bool pass = true;
    double maximum = 1.0;
    auto check = [&](bool ok, const char *name) {
        if (!ok) {
            fprintf(stderr, "FAIL %s position%.1f actual(x=%.1f y=%.1f) scale%.3f overshoot%.1f edges(%.1f,%.1f)\n",
                    name, position(), contentItem->x(), contentItem->y(), scale(), overshoot(), edge(false),
                    edge(true));
            pass = false;
        }
    };
    begin();
    for (int i = 0; i < 75; ++i) {
        setPos(10 + i * 17);
        QTest::qWait(16);
    }
    print("scroll");
    check(!draw.empty(), "rendered scroll");
    setPos(750);
    QTest::qWait(90);
    QWheelEvent wheel(point(0), window.mapToGlobal(point(0)), QPoint(),
                      horizontal ? QPoint(-120, 0) : QPoint(0, -120), Qt::NoButton, Qt::NoModifier, Qt::NoScrollPhase,
                      false);
    QGuiApplication::sendEvent(&window, &wheel);
    QTest::qWait(250);
    check(position() > 750, "wheel scroll");
    QMetaObject::invokeMethod(list.get(), "cancelFlick");

    for (int k = 0; k < 4; ++k) {
        bool end = k % 2;
        const double bound = edge(end);
        setPos(bound);
        QTest::qWait(90);
        int sign = end ? -1 : 1;
        if (!k)
            begin();
        QTest::touchEvent(&window, touch.get()).press(0, point(0));
        QTest::qWait(20);
        for (int i = 1; i <= 12; ++i) {
            QTest::touchEvent(&window, touch.get()).move(0, point(sign * i * 19));
            QTest::qWait(16);
            maximum = std::max(maximum, scale());
        }
        double actual = horizontal ? -contentItem->x() : -contentItem->y();
        check(std::abs(actual - bound) < 1., "anchored transform");
        check(effect ? scale() > 1.0 && scale() < 1.07 : scale() == 1.0, "edge scale");
        check(effect ? sign * overshoot() < 0 : overshoot() == 0, "edge overshoot");
        QTest::touchEvent(&window, touch.get()).release(0, point(sign * 228));
        QTest::qWait(390);
        check(std::abs(position() - bound) < 1. && scale() == 1.0 && overshoot() == 0 &&
                  !list->property("moving").toBool(),
              "settled");
    }
    print("edge");
    check(!draw.empty(), "rendered edge");
    begin();
    QTest::qWait(240);
    print("idle");
    check(draw.empty(), "no animated idle frames");
    // Programmatic flicks on the same viewport and distance, both directions.
    auto flick = [&](int direction, double speed, int steps) {
        setPos(edge(direction < 0) + 160 * direction);
        QTest::qWait(60);
        const double velocity = speed * direction;
        check(QMetaObject::invokeMethod(list.get(), "flick", Q_ARG(qreal, horizontal ? velocity : 0.),
                                        Q_ARG(qreal, horizontal ? 0. : velocity)),
              "invoke flick");
        double top = 1.;
        for (int i = 0; i < steps; ++i) {
            QTest::qWait(14);
            top = std::max(top, scale());
        }
        return top;
    };
    const double impact = flick(1, 1700., 42);
    check(std::abs(position() - edge(false)) < 1. && scale() == 1.0, "flick settles");
    // The upstream reference can miss impacts. Report that rather than
    // requiring it to pass the fix we are measuring.
    if (mode == "upstream" && impact == 1.)
        qInfo("Reference did not animate this fling.");
    else
        check(effect ? impact > 1. : impact == 1., "fling response");
    if (mode == "adapted") {
        const double backImpact = flick(-1, 1700., 42);
        check(std::abs(position() - edge(true)) < 1. && scale() == 1.0 && backImpact > 1.0, "reverse fling");
        const double slowScale = flick(1, 190., 24);
        check(slowScale == 1.0 && position() > edge(false) + 1., "short flick stops naturally");
        setPos(edge(false));
        QTest::qWait(60);
        // Back-to-back pulls while the release is running, then turn the
        // effect off while returning to bounds. No residual scale or motion.
        for (int j = 0; j < 3; ++j) {
            QTest::touchEvent(&window, touch.get()).press(0, point(0));
            QTest::qWait(18);
            for (int d : {48, 112, 160}) {
                QTest::touchEvent(&window, touch.get()).move(0, point(d));
                QTest::qWait(18);
            }
            check(scale() > 1. && scale() <= 1.07, "repeated pulls");
            QTest::touchEvent(&window, touch.get()).release(0, point(160));
            QTest::qWait(35);
        }
        list->setProperty("reduced", true);
        QTest::qWait(64);
        check(scale() == 1.0 && overshoot() == 0., "disable mid-return");
        list->setProperty("reduced", false);
        QTest::qWait(260);
        check(scale() == 1.0 && !list->property("moving").toBool() && std::abs(position() - edge(false)) < 1.,
              "reenable and settle");
        QTest::touchEvent(&window, touch.get()).press(0, point(0));
        QTest::qWait(20);
        for (int d : {60, 120, 180}) {
            QTest::touchEvent(&window, touch.get()).move(0, point(d));
            QTest::qWait(21);
        }
        check(scale() > 1. && scale() <= 1.07, "first pull after re-enable");
        QTest::touchEvent(&window, touch.get()).release(0, point(180));
        QTest::qWait(350);
        check(scale() == 1. && overshoot() == 0 && std::abs(position() - edge(false)) < 1., "final edge recovery");
    }
    printf("check peak=%.5f fling=%.5f %s\n", maximum, impact, pass ? "PASS" : "FAIL");
    return pass ? 0 : 3;
}
