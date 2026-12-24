// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <QObject>
#include <QString>
#include <QVariantMap>

namespace swiftify {

/// A freedesktop notification that something waits for an answer in the
/// window. It never answers by itself: choosing it only opens the window.
class RequestNotifier : public QObject {
    Q_OBJECT

public:
    explicit RequestNotifier(QObject *parent = nullptr);

    /// Shows it, in place of the last one.
    void show(const QString &summary, const QString &body);
    void close();
    static QVariantMap hints();

signals:
    void opened();

private slots:
    void onActionInvoked(uint id, const QString &action);
    void onActivationToken(uint id, const QString &token);

private:
    quint32 m_id = 0;
    /// counts up on every show() and close(), for a reply that comes late
    int m_turn = 0;
};

} // namespace swiftify
