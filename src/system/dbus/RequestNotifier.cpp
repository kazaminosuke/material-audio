// SPDX-License-Identifier: GPL-3.0-or-later
#include "system/dbus/RequestNotifier.h"

#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QGuiApplication>

#include <utility>

namespace swiftify {

namespace {
const QString kService = QStringLiteral("org.freedesktop.Notifications");
const QString kPath = QStringLiteral("/org/freedesktop/Notifications");

void closeNotification(quint32 id)
{
    QDBusMessage call = QDBusMessage::createMethodCall(kService, kPath, kService, QStringLiteral("CloseNotification"));
    call << id;
    QDBusConnection::sessionBus().asyncCall(call);
}
} // namespace

RequestNotifier::RequestNotifier(QObject *parent)
    : QObject(parent)
{
    auto bus = QDBusConnection::sessionBus();
    bus.connect(kService, kPath, kService, QStringLiteral("ActionInvoked"), this,
                SLOT(onActionInvoked(uint, QString)));
    bus.connect(kService, kPath, kService, QStringLiteral("ActivationToken"), this,
                SLOT(onActivationToken(uint, QString)));
}

QVariantMap RequestNotifier::hints()
{
    return {
        {QStringLiteral("desktop-entry"), QGuiApplication::desktopFileName()},
        {QStringLiteral("transient"), true},
        {QStringLiteral("urgency"), QVariant::fromValue(uchar(1))},
        {QStringLiteral("category"), QStringLiteral("x-swiftify.request")},
    };
}

void RequestNotifier::show(const QString &summary, const QString &body)
{
    const int turn = ++m_turn;
    QDBusMessage call = QDBusMessage::createMethodCall(kService, kPath, kService, QStringLiteral("Notify"));
    // 0: it stays until it is answered or close() takes it away
    call << QGuiApplication::applicationDisplayName() << m_id << QGuiApplication::desktopFileName() << summary << body
         << QStringList {QStringLiteral("default"), tr("Open")} << hints() << 0;
    auto *watcher = new QDBusPendingCallWatcher(QDBusConnection::sessionBus().asyncCall(call), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, turn](QDBusPendingCallWatcher *finished) {
        const QDBusPendingReply<quint32> reply = *finished;
        finished->deleteLater();
        if (!reply.isValid()) return;
        // answered in the window before the server had shown it
        if (turn != m_turn) closeNotification(reply.value());
        else m_id = reply.value();
    });
}

void RequestNotifier::close()
{
    ++m_turn;
    if (m_id != 0) closeNotification(std::exchange(m_id, 0));
}

void RequestNotifier::onActionInvoked(uint id, const QString &)
{
    if (id != 0 && id == m_id) emit opened();
}

void RequestNotifier::onActivationToken(uint id, const QString &token)
{
    // Qt's Wayland windows take it from here when they ask to be raised
    if (id != 0 && id == m_id) qputenv("XDG_ACTIVATION_TOKEN", token.toUtf8());
}

} // namespace swiftify
