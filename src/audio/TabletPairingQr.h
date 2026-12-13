// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <QQuickPaintedItem>
#include <QtQml/qqmlregistration.h>

namespace swiftify {

/// No image provider, URL, or file cache: the input is the pairing secret.
class TabletPairingQr : public QQuickPaintedItem {
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(QString invitation READ invitation WRITE setInvitation NOTIFY invitationChanged FINAL)

public:
    explicit TabletPairingQr(QQuickItem *parent = nullptr);
    QString invitation() const { return m_invitation; }
    void setInvitation(const QString &invitation);
    void paint(QPainter *painter) override;

signals:
    void invitationChanged();

private:
    QString m_invitation;
};

} // namespace swiftify
