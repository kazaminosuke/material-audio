// SPDX-License-Identifier: GPL-3.0-or-later
#include "audio/RemoteApproval.h"

#include <utility>

namespace swiftify {

RemoteApproval::RemoteApproval(QObject *parent)
    : RemoteApproval(Waits {}, parent)
{
}

RemoteApproval::RemoteApproval(Waits waits, QObject *parent)
    : QObject(parent), m_waits(waits)
{
    m_timeout.setSingleShot(true);
    connect(&m_timeout, &QTimer::timeout, this, [this] { decide(false); });
}

RemoteApproval::Answer RemoteApproval::ask(Kind kind, std::function<void(bool)> decided)
{
    if (kind == LyricTiming && m_timingAllowed) return Answer::Allowed;
    if (kind == None || m_kind != None || !m_refused.at(kind).hasExpired()) return Answer::Refused;
    m_kind = kind;
    m_decided = std::move(decided);
    m_timeout.start(m_waits.answerMs);
    emit changed();
    return Answer::Waiting;
}

std::function<void(bool)> RemoteApproval::finish()
{
    m_timeout.stop();
    m_kind = None;
    return std::exchange(m_decided, {});
}

void RemoteApproval::refuseFor(Kind kind)
{
    m_refused.at(kind).setRemainingTime(kind == SignIn ? m_waits.signInMs : m_waits.timingMs);
}

void RemoteApproval::decide(bool allow)
{
    if (m_kind == None) return;
    m_withdrawn = 0;
    if (!allow) refuseFor(m_kind);
    const auto decided = finish();
    emit changed();
    if (decided) decided(allow);
}

void RemoteApproval::withdraw()
{
    if (m_kind == None) return;
    if (m_withdrawnUntil.hasExpired()) m_withdrawn = 0;
    m_withdrawnUntil.setRemainingTime(m_waits.withdrawnMs);
    if (++m_withdrawn >= kMostWithdrawn) {
        m_withdrawn = 0;
        refuseFor(m_kind);
    }
    finish();
    emit changed();
}

void RemoteApproval::reset()
{
    m_refused.fill(QDeadlineTimer());
    m_withdrawn = 0;
}

} // namespace swiftify
