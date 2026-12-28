// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "library/ArtistInfo.h"

#include <QByteArray>
#include <QJsonObject>
#include <QList>
#include <QString>
#include <QStringList>
#include <QUrl>

#include <optional>

/// The wordmark Apple Music shows on an artist's page, from its public search
/// and its public artist page. Neither asks for a key.
namespace swiftify::applelogo {

/// A name as both services mean it: case, width, accents and punctuation are
/// not what makes two names different, and a `$` stands for an S. The marks
/// that make another kana of one are kept.
QString matchKey(const QString &name);
/// Where to look, the likeliest first: a name in Japanese is sold in Japan.
QStringList storefronts(const QString &name, const QString &language);

QUrl searchUrl(const QString &name, const QString &storefront);
QUrl songsUrl(const QList<qint64> &artists, const QString &storefront);
QUrl pageUrl(qint64 artist, const QString &storefront);

/// The artists of a search that have the name asked for.
QList<qint64> candidates(const QJsonObject &reply, const QString &name);
/// Of several with one name, the one with most of the songs. None if none has
/// any, or two have as many.
std::optional<qint64> artist(const QJsonObject &reply, const QList<qint64> &artists, const QStringList &titles);
/// The wordmark in an artist's page, which holds what it shows as JSON.
CommonsFile logo(const QByteArray &page, qint64 artist, const QString &storefront);

} // namespace swiftify::applelogo
