// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <QString>
#include <QStringList>

namespace swiftify::launcherIcon {

enum class Result { Applied, NotRegistered, Unmanaged, WriteFailed, ExternalLauncher };
QString resource(bool alternate);
Result applyLinux(bool alternate, const QString &userData, const QStringList &dataDirs);

} // namespace swiftify::launcherIcon
