// SPDX-License-Identifier: GPL-3.0-or-later
#include "audio/TabletPairingQr.h"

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
