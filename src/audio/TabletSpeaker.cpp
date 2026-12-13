// SPDX-License-Identifier: GPL-3.0-or-later
#include "audio/TabletSpeaker.h"
#include "core/RustCore.h"
#include <QHostAddress>
#include <QNetworkInterface>
#include <QPointer>
#include <algorithm>

namespace swiftify {
namespace {
QPointer<RustCore> s_core;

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

TabletSpeaker::TabletSpeaker(QObject *parent) : QObject(parent)
{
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
            if (next == 2) m_show.stop();
        }
        emit changed();
    });
}

void TabletSpeaker::attach(RustCore *core) { s_core = core; }
bool TabletSpeaker::available() const { return !s_core.isNull(); }

void TabletSpeaker::refresh()
{
    m_addresses = privateAddresses();
    if (m_addresses.isEmpty() && m_invitation.isEmpty()) {
        m_status = -2;
        emit changed();
    }
    emit addressesChanged();
}

void TabletSpeaker::start(const QString &address)
{
    if (!s_core || !m_invitation.isEmpty() || !privateAddresses().contains(address)) return;
    m_invitation = s_core->startTablet(QHostAddress(address).toIPv4Address(), m_mode == 1);
    if (m_invitation.isEmpty()) {
        m_status = -1;
    } else {
        if (m_mode == 0) m_mode = 2;
        m_status = 1;
        m_poll.start(500);
        adjust(m_pc, m_tablet, m_offset);
        return;
    }
    emit changed();
}

void TabletSpeaker::setMode(int mode)
{
    if (!s_core || mode < 0 || mode > 2) return;
    if (mode == 0) {
        s_core->stopTablet();
        m_mode = 0;
        m_status = 0;
        m_poll.stop();
        m_show.stop();
        m_invitation.clear();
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
