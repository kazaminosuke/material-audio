// SPDX-License-Identifier: GPL-3.0-or-later
#include "audio/TabletPairingQr.h"
#include "audio/TabletSpeaker.h"
#include "app/Settings.h"
#include "core/RustCore.h"
#include <QTemporaryDir>

#include <QCryptographicHash>
#include <QImage>
#include <QPainter>
#include <QSignalSpy>
#include <QTest>

using swiftify::TabletPairingQr;

class TabletQrTest : public QObject {
    Q_OBJECT

    static QImage render(TabletPairingQr &qr, int width)
    {
        qr.setSize(QSizeF(width, width));
        QImage image(width, width, QImage::Format_ARGB32_Premultiplied);
        image.fill(Qt::red);
        QPainter painter(&image);
        qr.paint(&painter);
        painter.end();
        return image;
    }

private slots:
    void addressRefreshRecoversAfterConnectingToWifi()
    {
        struct TestSpeaker : swiftify::TabletSpeaker {
            using TabletSpeaker::updateAddresses;
        } speaker;
        QSignalSpy changed(&speaker, &swiftify::TabletSpeaker::changed);
        QSignalSpy addresses(&speaker, &swiftify::TabletSpeaker::addressesChanged);
        speaker.updateAddresses({});
        QCOMPARE(speaker.status(), -2);
        QCOMPARE(changed.size(), 1);
        const QStringList available{QStringLiteral("192.168.1.4")};
        speaker.updateAddresses(available);
        QCOMPARE(speaker.addresses(), available);
        QCOMPARE(speaker.status(), 0);
        QCOMPARE(changed.size(), 2);
        speaker.updateAddresses(available);
        QCOMPARE(changed.size(), 2);
        QCOMPARE(addresses.size(), 1);
        speaker.updateAddresses({});
        QCOMPARE(speaker.status(), -2);
        QCOMPARE(changed.size(), 3);
        QCOMPARE(addresses.size(), 2);
    }

    void portIsPersistentButNeverStartsAListener()
    {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        const auto path = temp.filePath(QStringLiteral("speaker.ini"));
        {
            swiftify::Settings settings(path);
            swiftify::TabletSpeaker speaker;
            QCOMPARE(speaker.port(), 24863);
            QSignalSpy changed(&speaker, &swiftify::TabletSpeaker::portChanged);
            for (int bad : {-1, 0, 1023, 65536, 100000}) speaker.setPort(bad);
            QCOMPARE(changed.size(), 0);
            speaker.setPort(1024);
            speaker.setPort(65535);
            QCOMPARE(changed.size(), 2);
            QCOMPARE(speaker.status(), 0);
        }
        swiftify::Settings settings(path);
        swiftify::TabletSpeaker reopened;
        QCOMPARE(reopened.port(), 65535);
        QCOMPARE(reopened.status(), 0);
        QCOMPARE(reopened.activePort(), 0);
        QVERIFY(reopened.invitation().isEmpty());
        settings.setValue(QStringLiteral("tabletSpeakerPort"), 65536);
        swiftify::TabletSpeaker invalid;
        QCOMPARE(invalid.port(), 24863);
    }

    void requestsAreOnByDefaultButNothingListensByItself()
    {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        swiftify::Settings settings(temp.filePath(QStringLiteral("speaker.ini")));
        swiftify::TabletSpeaker speaker;
        if (!speaker.canSavePairing()) QSKIP("no secret store here");
        QVERIFY(speaker.requests());
        QVERIFY(!speaker.timingAllowed());
        speaker.listenForRequests(); // no core to play with either
        QCOMPARE(speaker.requestState(), 0);
        QVERIFY(!speaker.pairingBusy());
        speaker.setRequests(false);
        speaker.setTimingAllowed(true);
        swiftify::TabletSpeaker reopened;
        QVERIFY(!reopened.requests());
        QVERIFY(reopened.timingAllowed());

        // no saved pairing: the keyring is not even opened
        swiftify::RustCore core;
        swiftify::TabletSpeaker::attach(&core);
        settings.setValue(QStringLiteral("tabletPairingSaved"), false);
        reopened.setRequests(true);
        QVERIFY(!reopened.pairingBusy());
        QCOMPARE(reopened.requestState(), 0);
        QCOMPARE(reopened.requestResult(), -2);
        swiftify::TabletSpeaker::attach(nullptr);
    }

    void invitationIsCompleteAndFramed()
    {
        TabletPairingQr qr;
        const QString invitation = QStringLiteral("192.168.255.254:65535/0123456789abcdef0123456789abcdef");
        QSignalSpy spy(&qr, &TabletPairingQr::invitationChanged);
        qr.setInvitation(invitation);
        qr.setInvitation(invitation);
        QCOMPARE(spy.size(), 1);

        // Version 5-Q plus a 4-module white border. Fixture independently
        // decoded with ZXing-C++ and compared byte-for-byte to the invitation.
        const QImage image = render(qr, 270);
        QByteArray modules;
        for (int y = 0; y < 45; ++y) {
            for (int x = 0; x < 45; ++x) {
                const QColor color = image.pixelColor(6 * x + 3, 6 * y + 3);
                QVERIFY(color == Qt::black || color == Qt::white);
                if (x < 4 || x >= 41 || y < 4 || y >= 41) QCOMPARE(color, QColor(Qt::white));
                modules.append(color == Qt::black ? '1' : '0');
            }
        }
        QCOMPARE(QCryptographicHash::hash(modules, QCryptographicHash::Sha256).toHex(),
                 QByteArray("a841ebba9caf93403118d863c2a23a6ced5d89b1d228b7d4ccc4423c475aeb7a"));

        qr.setInvitation(invitation.chopped(1) + QLatin1Char('e'));
        QVERIFY(render(qr, 270) != image);
    }

    void neverDrawAStaleOrTruncatedSecret()
    {
        TabletPairingQr qr;
        const QString invitation = QStringLiteral("10.0.0.1:1/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee");
        QImage blank(180, 180, QImage::Format_ARGB32_Premultiplied);
        blank.fill(Qt::white);
        QCOMPARE(render(qr, 180), blank);
        qr.setInvitation(invitation);
        QVERIFY(render(qr, 180) != blank);
        qr.setInvitation({});
        QCOMPARE(render(qr, 180), blank);
        qr.setInvitation(QString(55, QLatin1Char('a')));
        QCOMPARE(render(qr, 180), blank);
        qr.setInvitation(invitation + QChar::Null);
        QCOMPARE(render(qr, 180), blank);
    }
};

QTEST_MAIN(TabletQrTest)
#include "tst_tabletqr.moc"
