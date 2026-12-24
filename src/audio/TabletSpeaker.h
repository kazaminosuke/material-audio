// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <QObject>
#include <QStringList>
#include <QTimer>
#include <QtQml/qqmlregistration.h>

namespace swiftify {
class RustCore;
class LyricsTools;
class RemoteAlignServer;
class RemoteApproval;
class RequestNotifier;

/// Sound for the iPad is session-only by default: saving its private endpoint
/// and reopening it both require consent. Once a pairing is saved, the paired
/// iPad may also ask this computer for its YouTube Music sign-in and for lyric
/// timing, on the port after the pairing's. Every such request waits for the
/// person here (RemoteApproval). Without a saved pairing nothing listens.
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
    /// the paired iPad may ask this computer for something
    Q_PROPERTY(bool requests READ requests WRITE setRequests NOTIFY changed FINAL)
    /// 0 not listening, 1 waiting for the iPad to ask, 2 timing lyrics for it
    Q_PROPERTY(int requestState READ requestState NOTIFY changed FINAL)
    /// why it does not listen: 0 fine, -1 keyring, -2 no saved pairing, -3 address, -4 port
    Q_PROPERTY(int requestResult READ requestResult NOTIFY changed FINAL)
    Q_PROPERTY(QString requestAddress READ requestAddress NOTIFY changed FINAL)
    /// what waits for an answer: 0 nothing, 1 the sign-in, 2 lyric timing
    Q_PROPERTY(int pendingRequest READ pendingRequest NOTIFY requestChanged FINAL)
    /// lyric timing is given without asking
    Q_PROPERTY(bool timingAllowed READ timingAllowed WRITE setTimingAllowed NOTIFY changed FINAL)
public:
    explicit TabletSpeaker(QObject *parent = nullptr);
    static void attach(RustCore *core);
    static void attachLyricTiming(LyricsTools *tools);
    bool requests() const;
    void setRequests(bool on);
    int requestState() const;
    int requestResult() const { return m_requestResult; }
    QString requestAddress() const;
    int pendingRequest() const;
    bool timingAllowed() const;
    void setTimingAllowed(bool allowed);
    /// Listens for the paired iPad when that is on and a pairing is saved.
    /// Called once the window is up to ask in, and to try again.
    Q_INVOKABLE void listenForRequests();
    /// The answer to pendingRequest. `always` is kept for lyric timing only.
    Q_INVOKABLE void answerRequest(bool allow, bool always = false);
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
    void requestChanged();
    /// the person chose the notification about a request
    void raiseRequested();
protected:
    void updateAddresses(const QStringList &addresses);
private:
    enum class PairingAction { Save, Resume, Forget, Listen };
    /// Listens with the pairing in m_offer, and tries again later when its
    /// address or port is not to be had.
    void openRequests();
    void stopRequests();
    void setPairingSaved(bool saved);
    void announceRequest();
    void runPairing(PairingAction action);
    void activate(bool resuming);
    void stop(bool keepMuted);

    RemoteApproval *m_approval;
    RemoteAlignServer *m_server = nullptr;
    RequestNotifier *m_notifier = nullptr;
    /// the saved pairing while requests are listened for
    QByteArray m_offer;
    QTimer m_retry;
    /// what stopRequests() counts up, so nothing asked for before it starts after it
    int m_requestTurn = 0;
    int m_requestResult = 0;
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
