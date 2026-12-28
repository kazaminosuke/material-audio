// SPDX-License-Identifier: GPL-3.0-only
// The wordmark Apple Music shows on an artist's page.
//
// Modified 2026-12-29 from MusicBeatSP, https://github.com/Kdroidwin/MusicBeatSP
// revision cad0f8ce503b194fe64426c7b28bc84e91f1e8d7, GPL-3.0-only:
// app/src/main/java/com/music/bitchord/data/canvas/AppleArtistLogo.kt,
// app/src/main/java/com/music/bitchord/data/canvas/AppleArtistArt.kt and
// app/src/main/java/com/music/bitchord/data/AppleCatalogue.kt.
// Copyright (C) Kdroidwin and the MusicBeatSP contributors.
// Changed: rewritten in C++; only the public search and the public artist page
// are read, so no token of Apple's web player is taken or sent; an artist is
// also known by the name in its address, which is the one in Japanese where
// the search answers in Latin letters; of several with one name the one that
// shares most songs with the page is meant.
// (ipad/Sources/MaterialAudioCore/AppleArtistLogo.swift)
#include "library/AppleArtistLogo.h"

#include <QHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QSet>
#include <QUrlQuery>

#include <algorithm>
#include <cmath>

namespace swiftify::applelogo {

namespace {

constexpr int kTargetWidth = 1000;
constexpr int kCandidates = 6;
constexpr int kDepth = 12;

QString key(const char *name)
{
    return QString::fromLatin1(name);
}

/// A title without what one of the services adds to it. One too short to prove
/// anything is none.
QString titleKey(const QString &title)
{
    QString text = title.normalized(QString::NormalizationForm_KC);
    for (const QString &opening : {QStringLiteral("("), QStringLiteral("["), QStringLiteral("【"), QStringLiteral(" - "),
                                   QStringLiteral(" feat.")}) {
        const qsizetype at = text.indexOf(opening, 0, Qt::CaseInsensitive);
        if (at > 0) text.truncate(at);
    }
    const QString found = matchKey(text);
    const auto scalars = found.toUcs4();
    const bool wide = std::ranges::any_of(scalars, [](uint scalar) { return scalar >= 0x3040; });
    return scalars.size() >= (wide ? 2 : 4) ? found : QString();
}

QUrl itunesUrl(const char *path, const QUrlQuery &query)
{
    QUrl url(QStringLiteral("https://itunes.apple.com/") + key(path));
    url.setQuery(query);
    return url;
}

QJsonObject header(const QJsonValue &node, const QString &artist, int depth)
{
    if (depth >= kDepth) return {};
    if (node.isObject()) {
        const QJsonObject object = node.toObject();
        if (object.contains(key("artistLogo"))) {
            const QJsonValue known = object.value(key("contentDescriptor")).toObject().value(key("identifiers")).toObject()
                                         .value(key("storeAdamID"));
            if (known.isDouble() ? QString::number(known.toInteger()) == artist : known.toString() == artist) return object;
        }
        for (const QJsonValue &value : object) {
            const QJsonObject found = header(value, artist, depth + 1);
            if (!found.isEmpty()) return found;
        }
    } else if (node.isArray()) {
        for (const QJsonValue &value : node.toArray()) {
            const QJsonObject found = header(value, artist, depth + 1);
            if (!found.isEmpty()) return found;
        }
    }
    return {};
}

} // namespace

QString matchKey(const QString &name)
{
    const QString decomposed = name.normalized(QString::NormalizationForm_KC).toLower()
                                   .replace(QLatin1Char('$'), QLatin1Char('s')).normalized(QString::NormalizationForm_D);
    QString kept;
    for (const uint scalar : decomposed.toUcs4()) {
        if (scalar == 0x3099 || scalar == 0x309A || QChar::isLetterOrNumber(scalar)) {
            kept += QChar::fromUcs4(scalar);
        }
    }
    return kept.normalized(QString::NormalizationForm_C);
}

QStringList storefronts(const QString &name, const QString &language)
{
    const bool japanese = language == QLatin1StringView("ja")
        || std::ranges::any_of(name, [](QChar c) { return c.unicode() >= 0x3040 && c.unicode() <= 0x30FF; });
    return japanese ? QStringList {key("jp"), key("us")} : QStringList {key("us"), key("jp")};
}

QUrl searchUrl(const QString &name, const QString &storefront)
{
    QUrlQuery query {{key("country"), storefront}, {key("entity"), key("musicArtist")}, {key("limit"), key("10")}};
    // a plus or an ampersand of the name is not the query's
    query.addQueryItem(key("term"), QString::fromLatin1(QUrl::toPercentEncoding(name)));
    return itunesUrl("search", query);
}

QUrl songsUrl(const QList<qint64> &artists, const QString &storefront)
{
    QStringList ids;
    for (const qint64 id : artists) ids.append(QString::number(id));
    return itunesUrl("lookup", {{key("id"), ids.join(QLatin1Char(','))}, {key("entity"), key("song")},
                                {key("limit"), key("50")}, {key("country"), storefront}});
}

QUrl pageUrl(qint64 artist, const QString &storefront)
{
    return QUrl(QStringLiteral("https://music.apple.com/%1/artist/%2").arg(storefront, QString::number(artist)));
}

QList<qint64> candidates(const QJsonObject &reply, const QString &name)
{
    const QString wanted = matchKey(name);
    QList<qint64> found;
    if (wanted.isEmpty()) return found;
    for (const QJsonValue &value : reply.value(key("results")).toArray()) {
        const QJsonObject row = value.toObject();
        const qint64 id = row.value(key("artistId")).toInteger();
        if (id <= 0 || found.contains(id)) continue;
        // …/jp/artist/サカナクション/252312257, where artistName is "sakanaction"
        const QStringList parts = QUrl(row.value(key("artistLinkUrl")).toString()).path(QUrl::FullyDecoded).split(QLatin1Char('/'));
        const qsizetype at = parts.indexOf(QStringLiteral("artist"));
        const QString slug = at >= 0 && at + 2 < parts.size() ? parts[at + 1] : QString();
        if (matchKey(row.value(key("artistName")).toString()) == wanted || matchKey(slug) == wanted) found.append(id);
        if (found.size() >= kCandidates) break;
    }
    return found;
}

std::optional<qint64> artist(const QJsonObject &reply, const QList<qint64> &artists, const QStringList &titles)
{
    QSet<QString> wanted;
    for (const QString &title : titles) {
        if (const QString known = titleKey(title); !known.isEmpty()) wanted.insert(known);
    }
    QHash<qint64, QSet<QString>> shared;
    for (const QJsonValue &value : reply.value(key("results")).toArray()) {
        const QJsonObject row = value.toObject();
        const qint64 id = row.value(key("artistId")).toInteger();
        if (!artists.contains(id)) continue;
        for (const char *field : {"trackName", "collectionName"}) {
            const QString known = titleKey(row.value(key(field)).toString());
            if (!known.isEmpty() && wanted.contains(known)) shared[id].insert(known);
        }
    }
    std::optional<qint64> best;
    qsizetype most = 0;
    for (auto it = shared.cbegin(); it != shared.cend(); ++it) {
        if (it->size() > most) {
            most = it->size();
            best = it.key();
        } else if (it->size() == most) {
            best.reset();
        }
    }
    return best;
}

CommonsFile logo(const QByteArray &page, qint64 artist, const QString &storefront)
{
    const qsizetype mark = page.indexOf("id=\"serialized-server-data\"");
    const qsizetype start = mark < 0 ? -1 : page.indexOf('>', mark);
    const qsizetype end = start < 0 ? -1 : page.indexOf("</script>", start);
    if (end < 0) return {};
    const QJsonDocument document = QJsonDocument::fromJson(page.sliced(start + 1, end - start - 1));
    const QJsonValue root = document.isArray() ? QJsonValue(document.array()) : QJsonValue(document.object());
    const QJsonObject shown = header(root, QString::number(artist), 0).value(key("artistLogo")).toObject();
    const QJsonObject picture = shown.value(key("dictionary")).toObject();
    const double width = picture.value(key("width")).toDouble();
    const double height = picture.value(key("height")).toDouble();
    if (!(width >= 1) || !(height >= 1) || width > 100'000 || height > 100'000) return {};
    const int wide = std::min(kTargetWidth, int(width));
    QString crop = shown.value(key("cropStyle")).toString();
    if (crop.isEmpty() || !std::ranges::all_of(crop, [](QChar c) { return c.isLetter() && c.unicode() < 0x80; })) crop = key("bb");
    QString address = picture.value(key("url")).toString();
    address.replace(QStringLiteral("{w}"), QString::number(wide))
        .replace(QStringLiteral("{h}"), QString::number(std::max(1, int(std::lround(wide * height / width)))))
        .replace(QStringLiteral("{c}"), crop)
        .replace(QStringLiteral("{f}"), QStringLiteral("png"));
    CommonsFile file;
    file.url = artistinfo::logoImageUrl(address);
    if (!file.url.host().endsWith(QLatin1StringView(".mzstatic.com"))) return {};
    file.page = pageUrl(artist, storefront);
    file.credit = QStringLiteral("Apple Music");
    return file;
}

} // namespace swiftify::applelogo
