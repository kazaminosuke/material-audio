// SPDX-License-Identifier: GPL-3.0-or-later
#include "audio/TabletPairingQr.h"

#include <QPainter>
#include <qrcodegen.h>

namespace swiftify {

TabletPairingQr::TabletPairingQr(QQuickItem *parent) : QQuickPaintedItem(parent)
{
    setSmooth(false);
}

void TabletPairingQr::setInvitation(const QString &invitation)
{
    if (m_invitation == invitation) return;
    m_invitation = invitation;
    update();
    emit invitationChanged();
}

void TabletPairingQr::paint(QPainter *painter)
{
    painter->fillRect(boundingRect(), Qt::white);
    // IPv4:port/32hex is at most 54 ASCII bytes. Version 5-Q fits 60 bytes.
    // Encode the complete manual invitation, not a link or a shortened PIN.
    if (m_invitation.isEmpty() || m_invitation.size() > 54) return;
    constexpr int maxVersion = 5;
    uint8_t data[qrcodegen_BUFFER_LEN_FOR_VERSION(maxVersion)];
    uint8_t symbol[qrcodegen_BUFFER_LEN_FOR_VERSION(maxVersion)];
    for (qsizetype i = 0; i < m_invitation.size(); ++i) {
        const auto c = m_invitation[i].unicode();
        if (c < 0x21 || c > 0x7e) return;
        data[i] = static_cast<uint8_t>(c);
    }
    if (!qrcodegen_encodeBinary(data, m_invitation.size(), symbol, qrcodegen_Ecc_QUARTILE,
                                1, maxVersion, qrcodegen_Mask_AUTO, true)) return;

    constexpr int quietZone = 4;
    const int side = qrcodegen_getSize(symbol);
    const int scale = int(qMin(width(), height())) / (side + 2 * quietZone);
    if (scale < 1) return;
    const int left = (int(width()) - side * scale) / 2;
    const int top = (int(height()) - side * scale) / 2;
    painter->setRenderHint(QPainter::Antialiasing, false);
    for (int y = 0; y < side; ++y) {
        for (int x = 0; x < side; ++x) {
            if (qrcodegen_getModule(symbol, x, y))
                painter->fillRect(left + x * scale, top + y * scale, scale, scale, Qt::black);
        }
    }
}

} // namespace swiftify
