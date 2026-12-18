// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <QObject>
#include <QStringList>
#include <QTimer>
#include <QtQml/qqmlregistration.h>

namespace swiftify {
class RustCore;

/// Session-only by default. Saving and reopening a private endpoint both
/// require consent; never contact the keyring or start listening on launch.
class TabletSpeaker : public QObject {
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON
    Q_PROPERTY(bool available READ available CONSTANT FINAL)
    Q_PROPERTY(int port READ port NOTIFY portChanged FINAL)
    Q_PROPERTY(int activePort READ activePort NOTIFY changed FINAL)
    Q_PROPERTY(int busyPort READ busyPort NOTIFY changed FINAL)
    Q_PROPERTY(int mode READ mode NOTIFY changed FINAL)
    Q_PROPERTY(int status READ status NOTIFY changed FINAL)
    Q_PROPERTY(bool awaitingReconnect READ awaitingReconnect NOTIFY changed FINAL)
    Q_PROPERTY(bool canSavePairing READ canSavePairing CONSTANT FINAL)
    Q_PROPERTY(bool pairingBusy READ pairingBusy NOTIFY changed FINAL)
    Q_PROPERTY(int pairingResult READ pairingResult NOTIFY changed FINAL)
    Q_PROPERTY(QString invitation READ invitation NOTIFY changed FINAL)
    Q_PROPERTY(QStringList addresses READ addresses NOTIFY addressesChanged FINAL)
    Q_PROPERTY(int pcVolume READ pcVolume NOTIFY changed FINAL)
    Q_PROPERTY(int tabletVolume READ tabletVolume NOTIFY changed FINAL)
    Q_PROPERTY(int offset READ offset NOTIFY changed FINAL)
public:
    explicit TabletSpeaker(QObject *parent = nullptr);
    static void attach(RustCore *core);
    bool available() const;
    int port() const { return m_port; }
    int activePort() const;
    int busyPort() const { return m_busyPort; }
    int mode() const { return m_mode; }
    int status() const { return m_status; }
    bool awaitingReconnect() const { return m_status == 1 && m_authenticated; }
    bool canSavePairing() const;
    bool pairingBusy() const { return m_pairingBusy; }
    int pairingResult() const { return m_pairingResult; }
    QString invitation() const { return m_show.isActive() ? m_invitation : QString(); }
    QStringList addresses() const { return m_addresses; }
    int pcVolume() const { return m_pc; }
    int tabletVolume() const { return m_tablet; }
    int offset() const { return m_offset; }

    Q_INVOKABLE void savePairing();
    Q_INVOKABLE void resumePairing();
    Q_INVOKABLE void forgetPairing();
    Q_INVOKABLE void refresh();
    Q_INVOKABLE void setPort(int port);
    Q_INVOKABLE void start(const QString &address);
    Q_INVOKABLE void setMode(int mode);
    Q_INVOKABLE void adjust(int pc, int tablet, int offset);
    Q_INVOKABLE void reveal(bool show);
signals:
    void changed();
    void addressesChanged();
    void portChanged();
protected:
    void updateAddresses(const QStringList &addresses);
private:
    enum class PairingAction { Save, Resume, Forget };
    void runPairing(PairingAction action);
    void activate(bool resuming);
    void stop(bool keepMuted);

    bool m_authenticated = false;
    bool m_pairingBusy = false;
    bool m_pendingResume = false;
    int m_pairingResult = 0;
    QTimer m_poll;
    QTimer m_show;
    QString m_invitation;
    QStringList m_addresses;
    int m_port;
    int m_busyPort = 0;
    int m_mode = 0;
    int m_status = 0;
    int m_pc = 100;
    int m_tablet = 100;
    int m_offset = 0;
};
} // namespace swiftify
