// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <QObject>
#include <QStringList>
#include <QTimer>
#include <QtQml/qqmlregistration.h>

namespace swiftify {
class RustCore;

/// Session-only control. No saved address, pairing secret, automatic
/// discovery, launch-time network request or global audio routing.
class TabletSpeaker : public QObject {
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON
    Q_PROPERTY(bool available READ available CONSTANT FINAL)
    Q_PROPERTY(int mode READ mode NOTIFY changed FINAL)
    Q_PROPERTY(int status READ status NOTIFY changed FINAL)
    Q_PROPERTY(QString invitation READ invitation NOTIFY changed FINAL)
    Q_PROPERTY(QStringList addresses READ addresses NOTIFY addressesChanged FINAL)
    Q_PROPERTY(int pcVolume READ pcVolume NOTIFY changed FINAL)
    Q_PROPERTY(int tabletVolume READ tabletVolume NOTIFY changed FINAL)
    Q_PROPERTY(int offset READ offset NOTIFY changed FINAL)
public:
    explicit TabletSpeaker(QObject *parent = nullptr);
    static void attach(RustCore *core);
    bool available() const;
    int mode() const { return m_mode; }
    int status() const { return m_status; }
    QString invitation() const { return m_show.isActive() ? m_invitation : QString(); }
    QStringList addresses() const { return m_addresses; }
    int pcVolume() const { return m_pc; }
    int tabletVolume() const { return m_tablet; }
    int offset() const { return m_offset; }

    Q_INVOKABLE void refresh();
    Q_INVOKABLE void start(const QString &address);
    Q_INVOKABLE void setMode(int mode);
    Q_INVOKABLE void adjust(int pc, int tablet, int offset);
    Q_INVOKABLE void reveal(bool show);
signals:
    void changed();
    void addressesChanged();
private:
    QTimer m_poll;
    QTimer m_show;
    QString m_invitation;
    QStringList m_addresses;
    int m_mode = 0;
    int m_status = 0;
    int m_pc = 100;
    int m_tablet = 100;
    int m_offset = 0;
};
} // namespace swiftify
