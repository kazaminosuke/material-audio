// SPDX-License-Identifier: GPL-3.0-or-later
#ifdef SWIFTIFY_YOUTUBE_HAS_SECRET_STORE
#include <libsecret/secret.h>
#endif
#include "audio/TabletSpeaker.h"
#include "ai/RemoteAlignServer.h"
#include "app/Settings.h"
#include "audio/RemoteApproval.h"
#include "core/RustCore.h"
#if defined(SWIFTIFY_HAS_DBUS) && defined(Q_OS_LINUX)
#include "system/dbus/RequestNotifier.h"
#endif
#include "youtube/YouTubeMusicSession.h"
#include <QCoro/QCoroTask>
#include <QFutureWatcher>
#include <QGuiApplication>
#include <QHostAddress>
#include <QNetworkInterface>
#include <QPointer>
#include <QtConcurrentRun>
#include <algorithm>
#include <cstring>
#include <memory>

namespace swiftify {
namespace {
QPointer<RustCore> s_core;
QPointer<LyricsTools> s_lyricsTools;
const auto portKey = QStringLiteral("tabletSpeakerPort");
// Whether the iPad may ask, whether a pairing is in the keyring (so one is
// only opened when there is something in it) and whether lyric timing is given
// without asking. None of them is a secret.
const auto requestsKey = QStringLiteral("tabletRequests");
const auto savedKey = QStringLiteral("tabletPairingSaved");
const auto timingKey = QStringLiteral("tabletTimingAllowed");
constexpr int kRetryMs = 30'000;

void wipe(QByteArray &secret)
{
    secret.fill('\0');
    secret.clear();
}

QCoro::Task<QByteArray> signInHere()
{
    auto *account = YouTubeMusicSession::instance();
    if (!account) co_return QByteArray{};
    co_return co_await account->exportSession();
}

int invitationPort(const QByteArray &invitation)
{
    return invitation.split('/').first().split(':').last().toUShort();
}

QStringList privateAddresses()
{
    QStringList result;
    for (const QNetworkInterface &device : QNetworkInterface::allInterfaces()) {
        if (!device.flags().testFlag(QNetworkInterface::IsUp)
            || !device.flags().testFlag(QNetworkInterface::IsRunning)
            || device.flags().testFlag(QNetworkInterface::IsLoopBack)) continue;
        for (const auto &entry : device.addressEntries()) {
            const auto ip = entry.ip();
            if (ip.protocol() != QAbstractSocket::IPv4Protocol) continue;
            const quint32 n = ip.toIPv4Address();
            if ((n >> 24) == 10 || (n >> 20) == 0xac1 || (n >> 16) == 0xc0a8) {
                result.append(ip.toString());
            }
        }
    }
    result.removeDuplicates();
    return result;
}
}

TabletSpeaker::TabletSpeaker(QObject *parent)
    : QObject(parent), m_approval(new RemoteApproval(this)), m_port(RustCore::defaultTabletPort())
{
    if (const auto *settings = Settings::instance()) {
        m_approval->setTimingAllowed(settings->value(timingKey, false).toBool());
        const auto saved = settings->value(portKey).toString().toUShort();
        if (saved >= 1024) m_port = saved;
    }
    connect(m_approval, &RemoteApproval::changed, this, [this] {
        announceRequest();
        emit requestChanged();
    });
    m_retry.setInterval(kRetryMs);
    connect(&m_retry, &QTimer::timeout, this, &TabletSpeaker::openRequests);
    m_show.setSingleShot(true);
    connect(&m_show, &QTimer::timeout, this, &TabletSpeaker::changed);
    connect(&m_poll, &QTimer::timeout, this, [this] {
        const int next = s_core ? s_core->tabletStatus() : 0;
        if (next == 0) {
            m_invitation.clear();
            m_poll.stop();
            m_show.stop();
            m_status = -1;
        } else {
            if (m_status == next) return;
            m_status = next;
            if (next == 2) {
                m_authenticated = true;
                m_show.stop();
            }
        }
        emit changed();
    });
}

void TabletSpeaker::attach(RustCore *core) { s_core = core; }
void TabletSpeaker::attachLyricTiming(LyricsTools *tools) { s_lyricsTools = tools; }

bool TabletSpeaker::requests() const
{
    const auto *settings = Settings::instance();
    return canSavePairing() && settings && settings->value(requestsKey, true).toBool();
}

void TabletSpeaker::setRequests(bool on)
{
    auto *settings = Settings::instance();
    if (!settings || !canSavePairing() || on == requests()) return;
    settings->setValue(requestsKey, on);
    stopRequests();
    if (on) listenForRequests();
    emit changed();
}

int TabletSpeaker::requestState() const
{
    if (!m_server || !m_server->isListening()) return 0;
    return m_server->isWorking() ? 2 : 1;
}

QString TabletSpeaker::requestAddress() const { return m_server ? m_server->address() : QString(); }
int TabletSpeaker::pendingRequest() const { return m_approval->pending(); }
bool TabletSpeaker::timingAllowed() const { return m_approval->timingAllowed(); }

void TabletSpeaker::setTimingAllowed(bool allowed)
{
    if (allowed == timingAllowed()) return;
    m_approval->setTimingAllowed(allowed);
    if (auto *settings = Settings::instance()) settings->setValue(timingKey, allowed);
    emit changed();
}

void TabletSpeaker::listenForRequests()
{
    if (!s_core || !requests() || requestState() > 0 || m_pairingBusy) return;
    m_approval->reset();
    if (!m_offer.isEmpty()) {
        openRequests();
        return;
    }
    // Before this was kept, a pairing may have been saved already: look once.
    const auto saved = Settings::instance()->value(savedKey);
    if (saved.isValid() && !saved.toBool()) {
        m_requestResult = -2;
        emit changed();
        return;
    }
    runPairing(PairingAction::Listen);
}

void TabletSpeaker::answerRequest(bool allow, bool always)
{
    if (allow && always && pendingRequest() == RemoteApproval::LyricTiming) setTimingAllowed(true);
    m_approval->decide(allow);
}

void TabletSpeaker::openRequests()
{
    m_retry.stop();
    if (m_offer.isEmpty() || !requests()) return;
    if (!m_server) {
        m_server = new RemoteAlignServer(s_lyricsTools, m_approval, signInHere, this);
        connect(m_server, &RemoteAlignServer::changed, this, &TabletSpeaker::changed);
    }
    bool busy = false;
    if (!privateAddresses().contains(QString::fromLatin1(m_offer).section(':', 0, 0))) m_requestResult = -3;
    else m_requestResult = m_server->start(m_offer, busy) ? 0 : (busy ? -4 : -3);
    // The network may not be up yet, or be another one for now.
    if (m_requestResult != 0) m_retry.start();
    emit changed();
}

void TabletSpeaker::stopRequests()
{
    ++m_requestTurn;
    m_retry.stop();
    m_requestResult = 0;
    wipe(m_offer);
    if (m_server) m_server->stop();
}

void TabletSpeaker::setPairingSaved(bool saved)
{
    if (auto *settings = Settings::instance()) settings->setValue(savedKey, saved);
}

void TabletSpeaker::announceRequest()
{
#if defined(SWIFTIFY_HAS_DBUS) && defined(Q_OS_LINUX)
    const int request = pendingRequest();
    if (request == RemoteApproval::None) {
        if (m_notifier) m_notifier->close();
        return;
    }
    // the window in front asks by itself
    if (QGuiApplication::applicationState() == Qt::ApplicationActive) return;
    if (!m_notifier) {
        m_notifier = new RequestNotifier(this);
        connect(m_notifier, &RequestNotifier::opened, this, &TabletSpeaker::raiseRequested);
    }
    m_notifier->show(request == RemoteApproval::SignIn ? tr("Your iPad asks for the YouTube Music sign-in")
                                                       : tr("Your iPad asks for lyric timing"),
                     tr("Open Material Audio to allow or refuse it."));
#endif
}

bool TabletSpeaker::available() const { return !s_core.isNull(); }

bool TabletSpeaker::canSavePairing() const
{
#ifdef SWIFTIFY_YOUTUBE_HAS_SECRET_STORE
    return true;
#else
    return false;
#endif
}

void TabletSpeaker::savePairing()
{
    if (s_core && m_status == 2 && !m_invitation.isEmpty() && s_core->tabletStatus() == 2)
        runPairing(PairingAction::Save);
}

void TabletSpeaker::resumePairing()
{
    if (s_core && m_status <= 0 && m_invitation.isEmpty()) runPairing(PairingAction::Resume);
}

void TabletSpeaker::forgetPairing()
{
    if (m_pairingBusy || !canSavePairing()) return;
    // Stop immediately. A denied keyring request must not keep streaming.
    stop(m_mode == 1);
    stopRequests();
    // What was allowed was allowed to that iPad. Even if the code cannot be
    // deleted now, nothing listens with it again by itself.
    setTimingAllowed(false);
    setPairingSaved(false);
    runPairing(PairingAction::Forget);
}

void TabletSpeaker::runPairing(PairingAction action)
{
#ifdef SWIFTIFY_YOUTUBE_HAS_SECRET_STORE
    if (m_pairingBusy) return;
    m_pairingBusy = true;
    m_busyPort = 0;
    m_pairingResult = 0;
    m_pendingResume = action == PairingAction::Resume;
    const QPointer<RustCore> core = s_core;
    const auto generation = core ? core->generation() : 0;
    const int turn = m_requestTurn;
    const auto cancel = std::shared_ptr<GCancellable>(g_cancellable_new(), g_object_unref);
    struct Result {
        int status;
        QByteArray offer;
    };
    auto *watch = new QFutureWatcher<Result>(this);
    QTimer::singleShot(12000, watch, [cancel] { g_cancellable_cancel(cancel.get()); });
    connect(watch, &QObject::destroyed, [cancel] { g_cancellable_cancel(cancel.get()); });
    QByteArray payload = action == PairingAction::Save ? m_invitation.toLatin1() : QByteArray{};
    connect(watch, &QFutureWatcher<Result>::finished, this,
            [this, watch, core, generation, action, turn, saved = payload]() mutable {
        Result result = watch->result();
        watch->deleteLater();
        m_pairingBusy = false;
        m_pairingResult = result.status;
        if (action == PairingAction::Save) {
            if (result.status == 1) {
                // Another iPad, or the same one paired anew, is asked about again.
                stopRequests();
                setTimingAllowed(false);
                setPairingSaved(true);
                m_offer = std::exchange(saved, {});
                m_approval->reset();
                openRequests();
            }
            wipe(saved);
        }
        if (action == PairingAction::Listen) {
            m_pairingResult = 0;
            if (result.status == 2 || result.status == -2) setPairingSaved(result.status == 2);
            // Nothing opens if it was turned off while the keyring was waiting
            // to be unlocked.
            if (turn == m_requestTurn && requests()) {
                if (result.status == 2) {
                    m_offer = result.offer;
                    openRequests();
                } else {
                    m_requestResult = result.status == -2 ? -2 : result.status == -3 ? -3 : -1;
                }
            }
        }
        if (action == PairingAction::Resume && result.status == 2) {
            setPairingSaved(true);
            if (requests() && turn == m_requestTurn && requestState() == 0) {
                m_offer = result.offer;
                openRequests();
            }
        }
        if (action == PairingAction::Resume) {
            // A stop, core reset or new route while the keyring was waiting
            // for unlock must never cause an unexpected network listener.
            const bool pending = m_pendingResume;
            m_pendingResume = false;
            if (!pending || !core || core != s_core || core->generation() != generation || !m_invitation.isEmpty()) {
                m_pairingResult = 0;
            } else if (result.status == 2) {
                const auto address = QString::fromLatin1(result.offer).section(':', 0, 0);
                bool busy = false;
                if (privateAddresses().contains(address) && core->resumeTablet(result.offer, m_mode == 1, busy)) {
                    m_invitation = QString::fromLatin1(result.offer);
                    activate(true);
                    return;
                }
                if (busy) m_busyPort = invitationPort(result.offer);
                m_pairingResult = busy ? 0 : -3;
            }
        }
        emit changed();
    });

    // Only the new-pairing port preference is public. Never copy the saved
    // invitation into searchable attributes, QSettings or logs.
    watch->setFuture(QtConcurrent::run([action, cancel, payload = std::move(payload)]() mutable -> Result {
        static constexpr SecretSchema schema {
            "org.swiftify.TabletSpeaker", SECRET_SCHEMA_NONE,
            {{"scope", SECRET_SCHEMA_ATTRIBUTE_STRING}},
            0, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr,
        };
        constexpr auto scope = "ss01-pairing";
        GError *error = nullptr;
        Result result{-1, {}};
        switch (action) {
        case PairingAction::Save:
            if (secret_password_store_sync(&schema, SECRET_COLLECTION_DEFAULT, "Swiftify iPad pairing",
                    payload.constData(), cancel.get(), &error, "scope", scope, nullptr))
                result.status = 1;
            payload.fill('\0');
            break;
        case PairingAction::Listen:
        case PairingAction::Resume:
            if (char *stored = secret_password_lookup_sync(&schema, cancel.get(), &error, "scope", scope, nullptr)) {
                // Maximum 15 bytes IPv4, colon, 5 bytes port, slash, 32 hex.
                if (std::strlen(stored) <= 54) result = {2, QByteArray(stored)};
                else result.status = -3;
                secret_password_free(stored);
            } else if (!error) {
                result.status = -2;
            }
            break;
        case PairingAction::Forget:
            // clear_sync removes *unlocked* entries only. Verify no locked
            // item remains before claiming revocation, even on a false return.
            result.status = -4;
            secret_password_clear_sync(&schema, cancel.get(), &error, "scope", scope, nullptr);
            if (!error) {
                GList *left = secret_password_search_sync(&schema, SECRET_SEARCH_ALL,
                    cancel.get(), &error, "scope", scope, nullptr);
                if (!error && !left) result.status = 3;
                g_list_free_full(left, g_object_unref);
            }
            break;
        }
        g_clear_error(&error);
        return result;
    }));
    emit changed();
#else
    Q_UNUSED(action);
#endif
}

void TabletSpeaker::refresh()
{
    updateAddresses(privateAddresses());
}

void TabletSpeaker::updateAddresses(const QStringList &addresses)
{
    const bool listChanged = m_addresses != addresses;
    m_addresses = addresses;
    if (m_invitation.isEmpty()) {
        const int next = m_addresses.isEmpty() ? -2 : (m_status == -2 ? 0 : m_status);
        if (next != m_status) {
            m_status = next;
            emit changed();
        }
    }
    if (listChanged) emit addressesChanged();
}

int TabletSpeaker::activePort() const
{
    return invitationPort(m_invitation.toLatin1());
}

void TabletSpeaker::setPort(int port)
{
    if (m_pairingBusy || !m_invitation.isEmpty() || port < 1024 || port > 65535 || port == m_port)
        return;
    m_port = port;
    m_busyPort = 0;
    if (auto *settings = Settings::instance()) settings->setValue(portKey, port);
    emit portChanged();
    emit changed();
}

void TabletSpeaker::start(const QString &address)
{
    if (!s_core || m_pairingBusy || !m_invitation.isEmpty() || !privateAddresses().contains(address)) return;
    m_pairingResult = 0;
    bool busy = false;
    m_invitation = s_core->startTablet(QHostAddress(address).toIPv4Address(), quint16(m_port), m_mode == 1, busy);
    m_busyPort = busy ? m_port : 0;
    if (m_invitation.isEmpty()) {
        m_status = busy ? 0 : -1;
    } else {
        activate(false);
        return;
    }
    emit changed();
}

void TabletSpeaker::activate(bool resuming)
{
    if (m_mode == 0) m_mode = 2;
    m_authenticated = resuming;
    m_status = 1;
    m_poll.start(500);
    adjust(m_pc, m_tablet, m_offset);
}

void TabletSpeaker::stop(bool keepMuted)
{
    m_pendingResume = false;
    m_busyPort = 0;
    m_pairingResult = 0;
    if (s_core) s_core->stopTablet(keepMuted);
    // Forgetting credentials is not permission to unmute PC speakers.
    m_mode = keepMuted ? 1 : 0;
    m_status = 0;
    m_poll.stop();
    m_show.stop();
    m_invitation.clear();
}

void TabletSpeaker::setMode(int mode)
{
    if (!s_core || mode < 0 || mode > 2) return;
    if (mode == 0) {
        stop(false);
        emit changed();
    } else if (!m_invitation.isEmpty()) {
        m_mode = mode;
        adjust(m_pc, m_tablet, m_offset);
    }
}

void TabletSpeaker::adjust(int pc, int tablet, int offset)
{
    if (!s_core || m_invitation.isEmpty()) return;
    m_pc = std::clamp(pc, 0, 100);
    m_tablet = std::clamp(tablet, 0, 100);
    m_offset = std::clamp(offset, -80, 80);
    s_core->adjustTablet(m_mode == 1, m_pc, m_tablet, m_offset);
    emit changed();
}

void TabletSpeaker::reveal(bool show)
{
    if (show && !m_invitation.isEmpty()) m_show.start(60000);
    else m_show.stop();
    emit changed();
}
} // namespace swiftify
