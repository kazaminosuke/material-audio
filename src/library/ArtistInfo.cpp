/*
 * Swiftify, a spotify player for desktop
 * Copyright (C) 2026  shred0s
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

#include "library/ArtistInfo.h"

#include "app/Settings.h"
#include "artwork/ArtworkCache.h"
#include "core/BoundedRead.h"
#include "library/AppleArtistLogo.h"
#include "network/BoundedReply.h"

#include <QCoroNetworkReply>
#include <QCryptographicHash>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QJSEngine>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLocale>
#include <QLoggingCategory>
#include <QNetworkAccessManager>
#include <QNetworkRequest>
#include <QPointer>
#include <QRegularExpression>
#include <QSaveFile>
#include <QScopeGuard>
#include <QTextDocumentFragment>
#include <QUrlQuery>

#include <algorithm>
#include <cmath>

namespace swiftify {

Q_LOGGING_CATEGORY(lcArtistInfo, "swiftify.artistinfo")

namespace {

ArtistInfo *s_instance = nullptr;

/// Wikimedia asks every client to say what it is and where it lives
constexpr auto kUserAgent = "Swiftify/" SWIFTIFY_VERSION " (https://github.com/swiftify-org/swiftify) Qt";
constexpr qint64 kMaxReplyBytes = 4 * 1024 * 1024;
constexpr qint64 kHour = 60 * 60;
constexpr qint64 kFoundSeconds = 30 * 24 * kHour;
constexpr qint64 kMissedSeconds = 7 * 24 * kHour;
/// a logo not found is looked for again soon: a source may get one any day
constexpr qint64 kMissedLogoSeconds = 12 * kHour;
/// 2: Apple Music was asked first. what was kept before is asked for anew
constexpr int kCacheVersion = 2;
constexpr int kSummaryCharacters = 2'400;
constexpr int kCreditCharacters = 240;
constexpr int kMaxLogoAnalyzePixels = 256;
constexpr double kMinLogoAspect = 0.8;
constexpr double kMaxLogoAspect = 12.0;
constexpr double kLogoContrastThreshold = 3.0;
constexpr double kLogoMonochromeSaturation = 0.15;

double linearizeSrgb(double channel)
{
    const double c = std::clamp(channel, 0.0, 1.0);
    return c <= 0.04045 ? c / 12.92 : std::pow((c + 0.055) / 1.055, 2.4);
}

double relativeLuminance(double r, double g, double b)
{
    return 0.2126 * linearizeSrgb(r) + 0.7152 * linearizeSrgb(g) + 0.0722 * linearizeSrgb(b);
}

bool isValidMbid(const QString &id)
{
    static const QRegularExpression mbid(QStringLiteral("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"));
    return mbid.match(id).hasMatch();
}

QString key(const char *name)
{
    return QString::fromLatin1(name);
}

/// a name as people mean it: width, case and spacing aside
QString folded(const QString &text)
{
    return text.normalized(QString::NormalizationForm_KC).toCaseFolded().simplified();
}

QString plain(const QString &html, int limit)
{
    return QTextDocumentFragment::fromHtml(html).toPlainText().simplified().left(limit);
}

/// a claim's first value of a kind, for the item or string it holds
QJsonValue firstValue(const QJsonObject &claims, const char *property)
{
    for (const QJsonValue &claim : claims.value(key(property)).toArray()) {
        const QJsonObject statement = claim.toObject();
        if (statement.value(key("rank")).toString() == QLatin1StringView("deprecated")) continue;
        const QJsonObject snak = statement.value(key("mainsnak")).toObject();
        if (snak.value(key("snaktype")).toString() != QLatin1StringView("value")) continue;
        return snak.value(key("datavalue")).toObject().value(key("value"));
    }
    return {};
}

QStringList itemValues(const QJsonObject &claims, const char *property, int limit)
{
    QStringList items;
    for (const QJsonValue &claim : claims.value(key(property)).toArray()) {
        const QJsonObject statement = claim.toObject();
        if (statement.value(key("rank")).toString() == QLatin1StringView("deprecated")) continue;
        const QString id = statement.value(key("mainsnak")).toObject().value(key("datavalue")).toObject()
                               .value(key("value")).toObject().value(key("id")).toString();
        if (!id.isEmpty() && !items.contains(id)) items.append(id);
        if (items.size() >= limit) break;
    }
    return items;
}

QString label(const QJsonObject &labels, const QString &item, const QString &language)
{
    const QJsonObject names = labels.value(item).toObject().value(key("labels")).toObject();
    const QString wanted = names.value(language).toObject().value(key("value")).toString();
    return wanted.isEmpty() ? names.value(key("en")).toObject().value(key("value")).toString() : wanted;
}

bool isItemId(const QString &id)
{
    static const QRegularExpression pattern(QStringLiteral("^Q[1-9][0-9]{0,11}$"));
    return pattern.match(id).hasMatch();
}

/// a Commons thumbnail, and only from where Commons keeps them, without
/// the campaign tags Commons adds to the link
QUrl commonsUrl(const QString &text)
{
    QUrl url(text);
    const QString lowerHost = url.host().toLower();
    if (url.scheme() != QLatin1StringView("https") || !ArtworkCache::isWikimediaHost(lowerHost)) return {};
    url.setHost(lowerHost);
    url.setQuery(QString());
    url.setFragment(QString());
    return url;
}

QUrl pageUrl(const QString &text, const QString &host)
{
    const QUrl url(text);
    const QString lowerHost = url.host().toLower();
    return url.scheme() == QLatin1StringView("https") && (lowerHost == host || lowerHost.endsWith(QLatin1Char('.') + host))
        ? url
        : QUrl();
}

QUrl logoPageUrl(const QString &text)
{
    for (const QString &host : {QStringLiteral("wikimedia.org"), QStringLiteral("theaudiodb.com"), QStringLiteral("fanart.tv"),
                                QStringLiteral("music.apple.com")}) {
        const QUrl url = pageUrl(text, host);
        if (!url.isEmpty()) return url;
    }
    return {};
}

QJsonObject fileJson(const CommonsFile &file)
{
    return {{key("name"), file.name}, {key("url"), file.url.toString()}, {key("page"), file.page.toString()},
            {key("credit"), file.credit}};
}

CommonsFile fileFromJson(const QJsonObject &json)
{
    return {json.value(key("name")).toString(), commonsUrl(json.value(key("url")).toString()),
            pageUrl(json.value(key("page")).toString(), QStringLiteral("wikimedia.org")),
            json.value(key("credit")).toString().left(kCreditCharacters)};
}

CommonsFile logoFileFromJson(const QJsonObject &json)
{
    return {json.value(key("name")).toString(), artistinfo::logoImageUrl(json.value(key("url")).toString()),
            logoPageUrl(json.value(key("page")).toString()),
            json.value(key("credit")).toString().left(kCreditCharacters)};
}

} // namespace

QJsonObject ArtistFacts::toJson() const
{
    return {{key("item"), item}, {key("description"), description}, {key("summary"), summary},
            {key("article"), article.toString()}, {key("born"), born}, {key("died"), died}, {key("group"), group},
            {key("origin"), origin}, {key("genres"), QJsonArray::fromStringList(genres)},
            {key("website"), website.toString()}, {key("musicBrainz"), musicBrainzId},
            {key("signature"), fileJson(signature)}, {key("logo"), fileJson(logo)}, {key("image"), fileJson(image)}};
}

ArtistFacts ArtistFacts::fromJson(const QJsonObject &json)
{
    ArtistFacts facts;
    facts.item = json.value(key("item")).toString();
    if (!facts.item.isEmpty() && !isItemId(facts.item)) return {};
    facts.description = json.value(key("description")).toString().left(400);
    facts.summary = json.value(key("summary")).toString().left(kSummaryCharacters);
    facts.article = pageUrl(json.value(key("article")).toString(), QStringLiteral("wikipedia.org"));
    facts.born = json.value(key("born")).toString().left(60);
    facts.died = json.value(key("died")).toString().left(60);
    facts.group = json.value(key("group")).toBool();
    facts.origin = json.value(key("origin")).toString().left(120);
    for (const QJsonValue &genre : json.value(key("genres")).toArray()) {
        if (facts.genres.size() < 3) facts.genres.append(genre.toString().left(60));
    }
    const QUrl website(json.value(key("website")).toString());
    if (website.scheme() == QLatin1StringView("https") || website.scheme() == QLatin1StringView("http")) facts.website = website;
    const QString musicBrainz = json.value(key("musicBrainz")).toString();
    if (isValidMbid(musicBrainz)) facts.musicBrainzId = musicBrainz;
    facts.signature = fileFromJson(json.value(key("signature")).toObject());
    facts.logo = logoFileFromJson(json.value(key("logo")).toObject());
    facts.image = fileFromJson(json.value(key("image")).toObject());
    return facts;
}

namespace artistinfo {

QString formatTime(const QJsonObject &value, const QLocale &locale)
{
    static const QRegularExpression pattern(QStringLiteral("^\\+(\\d{4})-(\\d{2})-(\\d{2})T"));
    const QRegularExpressionMatch match = pattern.match(value.value(key("time")).toString());
    if (!match.hasMatch()) return {};
    const int precision = value.value(key("precision")).toInt();
    const int year = match.captured(1).toInt();
    if (precision >= 11) {
        const QDate date(year, match.captured(2).toInt(), match.captured(3).toInt());
        if (date.isValid()) return locale.toString(date, QLocale::ShortFormat);
    }
    return precision >= 9 ? QString::number(year) : QString();
}

QString chooseArtist(const QString &name, const QJsonObject &entities)
{
    const QString wanted = folded(name);
    if (wanted.isEmpty()) return {};
    QList<std::pair<QString, qsizetype>> candidates;
    for (auto it = entities.begin(); it != entities.end(); ++it) {
        const QJsonObject entity = it.value().toObject();
        bool named = false;
        for (const QJsonValue &entry : entity.value(key("labels")).toObject()) {
            named = named || folded(entry.toObject().value(key("value")).toString()) == wanted;
        }
        for (const QJsonValue &language : entity.value(key("aliases")).toObject()) {
            for (const QJsonValue &entry : language.toArray()) {
                named = named || folded(entry.toObject().value(key("value")).toString()) == wanted;
            }
        }
        if (!named || !isItemId(it.key())) continue;
        candidates.append({it.key(), entity.value(key("sitelinks")).toObject().size()});
    }
    if (candidates.size() == 1) return candidates.first().first;
    // several share the name: the one far better known, if one is (written
    // up in three times as many Wikipedias, and in ten at least)
    std::sort(candidates.begin(), candidates.end(), [](const auto &a, const auto &b) { return a.second > b.second; });
    if (candidates.size() > 1 && candidates[0].second >= 10 && candidates[0].second >= 3 * candidates[1].second) {
        return candidates[0].first;
    }
    return {};
}

ArtistFacts readEntity(const QJsonObject &entity, const QJsonObject &labels, const QString &language)
{
    ArtistFacts facts;
    facts.item = entity.value(key("id")).toString();
    if (!isItemId(facts.item)) return {};
    const QJsonObject descriptions = entity.value(key("descriptions")).toObject();
    facts.description = descriptions.value(language).toObject().value(key("value")).toString();
    if (facts.description.isEmpty()) {
        facts.description = descriptions.value(key("en")).toObject().value(key("value")).toString();
    }
    facts.description = facts.description.left(400);

    const QJsonObject claims = entity.value(key("claims")).toObject();
    const QLocale locale;
    const QJsonObject birth = firstValue(claims, "P569").toObject();
    facts.group = birth.isEmpty();
    facts.born = formatTime(facts.group ? firstValue(claims, "P571").toObject() : birth, locale);
    facts.died = formatTime(firstValue(claims, facts.group ? "P576" : "P570").toObject(), locale);
    for (const char *property : {"P740", "P19", "P495", "P27"}) {
        const QStringList places = itemValues(claims, property, 1);
        if (!places.isEmpty()) {
            facts.origin = label(labels, places.first(), language).left(120);
            if (!facts.origin.isEmpty()) break;
        }
    }
    for (const QString &genre : itemValues(claims, "P136", 3)) {
        const QString name = label(labels, genre, language);
        if (!name.isEmpty()) facts.genres.append(name.left(60));
    }
    const QUrl website(firstValue(claims, "P856").toString());
    if (website.scheme() == QLatin1StringView("https") || website.scheme() == QLatin1StringView("http")) facts.website = website;
    static const QRegularExpression mbid(QStringLiteral("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"));
    const QString musicBrainz = firstValue(claims, "P434").toString();
    if (mbid.match(musicBrainz).hasMatch()) facts.musicBrainzId = musicBrainz;
    facts.signature.name = firstValue(claims, "P109").toString();
    facts.logo.name = firstValue(claims, "P154").toString();
    facts.image.name = firstValue(claims, "P18").toString();
    return facts;
}

void readCommons(const QJsonObject &reply, ArtistFacts &facts)
{
    // titles come back normalized: "File:" and spaces for underscores
    const auto title = [](const QString &name) { return QStringLiteral("File:") + QString(name).replace(QLatin1Char('_'), QLatin1Char(' ')); };
    for (const QJsonValue &value : reply.value(key("query")).toObject().value(key("pages")).toArray()) {
        const QJsonObject page = value.toObject();
        const QJsonObject info = page.value(key("imageinfo")).toArray().first().toObject();
        const QJsonObject metadata = info.value(key("extmetadata")).toObject();
        const QString author = plain(metadata.value(key("Artist")).toObject().value(key("value")).toString(), 120);
        const QString licence = plain(metadata.value(key("LicenseShortName")).toObject().value(key("value")).toString(), 80);
        CommonsFile found;
        found.url = commonsUrl(info.value(key("thumburl")).toString());
        found.page = pageUrl(info.value(key("descriptionurl")).toString(), QStringLiteral("wikimedia.org"));
        QStringList credit;
        if (!author.isEmpty()) credit.append(author);
        if (!licence.isEmpty()) credit.append(licence);
        found.credit = credit.join(QStringLiteral(" · ")).left(kCreditCharacters);
        for (CommonsFile *file : {&facts.signature, &facts.logo, &facts.image}) {
            if (!file->name.isEmpty() && title(file->name) == page.value(key("title")).toString()) {
                file->url = found.url;
                file->page = found.page;
                file->credit = found.credit;
            }
        }
    }
    // a file Commons could not show is left out rather than shown broken
    for (CommonsFile *file : {&facts.signature, &facts.logo, &facts.image}) {
        if (file->url.isEmpty()) *file = {};
    }
}

QUrl logoImageUrl(const QString &text)
{
    QUrl url(text.trimmed());
    if (!url.isValid() || url.scheme() != QLatin1StringView("https") || !url.userInfo().isEmpty()
        || url.port(443) != 443) {
        return {};
    }
    const QString lowerHost = url.host().toLower();
    if (!ArtworkCache::isArtistLogoHost(lowerHost)) return {};
    url.setHost(lowerHost);
    url.setQuery(QString());
    url.setFragment(QString());
    if (url.toEncoded().size() > 4096) return {};
    return url;
}

AudioDbResult readAudioDb(const QJsonObject &reply, const QString &requireStrictName)
{
    const QJsonValue artistsVal = reply.value(key("artists"));
    if (!artistsVal.isArray()) return {};
    const QString wanted = folded(requireStrictName);
    const bool strict = !requireStrictName.trimmed().isEmpty();
    if (strict && wanted.isEmpty()) return {};

    static const QRegularExpression altSplit(QStringLiteral("[,;/|]"));
    static const QRegularExpression numericId(QStringLiteral("^[0-9]{1,12}$"));
    AudioDbResult result;

    for (const QJsonValue &item : artistsVal.toArray()) {
        const QJsonObject entry = item.toObject();
        if (strict) {
            bool matched = folded(entry.value(key("strArtist")).toString()) == wanted;
            if (!matched) {
                const QString alt = entry.value(key("strArtistAlternate")).toString();
                if (folded(alt) == wanted) {
                    matched = true;
                } else if (!alt.isEmpty()) {
                    for (const QString &part : alt.split(altSplit, Qt::SkipEmptyParts)) {
                        if (folded(part) == wanted) {
                            matched = true;
                            break;
                        }
                    }
                }
            }
            if (!matched) continue;
        }
        const QString mbid = entry.value(key("strMusicBrainzID")).toString().trimmed().toLower();
        if (result.musicBrainzId.isEmpty() && isValidMbid(mbid)) {
            result.musicBrainzId = mbid;
        }
        const QUrl logo = logoImageUrl(entry.value(key("strArtistLogo")).toString());
        if (!logo.isEmpty()
            && (logo.host() == QLatin1StringView("r2.theaudiodb.com")
                || logo.host() == QLatin1StringView("www.theaudiodb.com"))) {
            result.logo.url = logo;
            result.logo.credit = QStringLiteral("TheAudioDB");
            const QString id = entry.value(key("idArtist")).toString().trimmed();
            if (numericId.match(id).hasMatch()) {
                result.logo.page = QUrl(QStringLiteral("https://www.theaudiodb.com/artist/") + id);
            }
            return result;
        }
    }
    return result;
}

CommonsFile readFanartTv(const QJsonObject &reply, const QString &musicBrainzId)
{
    for (const char *field : {"hdmusiclogo", "musiclogo"}) {
        const QJsonArray list = reply.value(key(field)).toArray();
        QUrl bestUrl;
        int bestLikes = -1;
        for (const QJsonValue &item : list) {
            const QJsonObject obj = item.toObject();
            const QUrl url = logoImageUrl(obj.value(key("url")).toString());
            if (url.isEmpty() || url.host() != QLatin1StringView("assets.fanart.tv")) continue;
            const QJsonValue likesVal = obj.value(key("likes"));
            const int likes = likesVal.isString() ? likesVal.toString().toInt() : likesVal.toInt(0);
            if (bestUrl.isEmpty() || likes > bestLikes) {
                bestUrl = url;
                bestLikes = likes;
            }
        }
        if (!bestUrl.isEmpty()) {
            CommonsFile file;
            file.url = bestUrl;
            file.credit = QStringLiteral("Fanart.tv");
            if (isValidMbid(musicBrainzId)) {
                file.page = QUrl(QStringLiteral("https://fanart.tv/artist/") + musicBrainzId);
            }
            return file;
        }
    }
    return {};
}

LogoMetrics analyzeLogo(const QImage &image)
{
    LogoMetrics metrics;
    if (image.isNull() || image.width() <= 0 || image.height() <= 0) return metrics;
    metrics.aspect = double(image.width()) / double(image.height());
    if (!std::isfinite(metrics.aspect) || metrics.aspect < kMinLogoAspect || metrics.aspect > kMaxLogoAspect) {
        return metrics;
    }

    QImage sample = image;
    if (std::max(sample.width(), sample.height()) > kMaxLogoAnalyzePixels) {
        sample = sample.scaled(kMaxLogoAnalyzePixels, kMaxLogoAnalyzePixels,
                               Qt::KeepAspectRatio, Qt::SmoothTransformation);
    }
    if (sample.format() != QImage::Format_RGBA8888) {
        sample = std::move(sample).convertToFormat(QImage::Format_RGBA8888);
    }
    if (sample.isNull()) return metrics;

    double alphaWeight = 0.0;
    double lumSum = 0.0;
    double satSum = 0.0;
    for (int y = 0; y < sample.height(); ++y) {
        const uchar *row = sample.constScanLine(y);
        for (int x = 0; x < sample.width(); ++x) {
            const double a = row[x * 4 + 3] / 255.0;
            if (a < 0.25) continue;
            const double r = row[x * 4 + 0] / 255.0;
            const double g = row[x * 4 + 1] / 255.0;
            const double b = row[x * 4 + 2] / 255.0;
            const double lum = relativeLuminance(r, g, b);
            const double cmax = std::max({r, g, b});
            const double cmin = std::min({r, g, b});
            alphaWeight += a;
            lumSum += a * lum;
            satSum += a * (cmax - cmin);
        }
    }
    if (alphaWeight <= 0.0) return metrics;
    metrics.luminance = lumSum / alphaWeight;
    metrics.meanSaturation = satSum / alphaWeight;
    metrics.valid = true;
    return metrics;
}

LogoPresentation classifyLogo(const LogoMetrics &metrics, const QColor &surface)
{
    if (!metrics.valid || !surface.isValid() || metrics.aspect < kMinLogoAspect || metrics.aspect > kMaxLogoAspect) {
        return LogoPresentation::Fallback;
    }
    const double surfLum = relativeLuminance(surface.redF(), surface.greenF(), surface.blueF());
    const double lighter = std::max(metrics.luminance, surfLum);
    const double darker = std::min(metrics.luminance, surfLum);
    const double contrast = (lighter + 0.05) / (darker + 0.05);
    if (contrast >= kLogoContrastThreshold) return LogoPresentation::Native;
    if (metrics.meanSaturation < kLogoMonochromeSaturation) return LogoPresentation::MonochromeTint;
    return LogoPresentation::Fallback;
}

LogoPresentation classifyLogo(const QImage &image, const QColor &surface)
{
    return classifyLogo(analyzeLogo(image), surface);
}

} // namespace artistinfo

ArtistInfo::ArtistInfo(Settings *settings, QNetworkAccessManager *network, const QString &cacheDirectory,
                       QObject *parent)
    : QObject(parent)
    , m_settings(settings)
    , m_network(network)
    , m_cacheDirectory(cacheDirectory)
{
    s_instance = this;
    ArtworkCache::allowWikimedia(m_settings->artistInfo());
    connect(m_settings, &Settings::artistInfoChanged, this, [this] {
        ArtworkCache::allowWikimedia(m_settings->artistInfo());
        refresh();
    });
    connect(m_settings, &Settings::artistLogosChanged, this, [this] {
        emit preferencesChanged();
        emit changed();
        if (m_settings->artistLogos() && m_settings->artistInfo()
            && !m_artist.id.isEmpty() && m_facts.logo.url.isEmpty()) {
            QFile::remove(cachePath(m_artist.id, m_language));
            refresh();
        }
    });
    connect(m_settings, &Settings::fanartTvApiKeyChanged, this, [this] {
        emit preferencesChanged();
        if (!m_settings->fanartTvApiKey().isEmpty() && m_settings->artistInfo()
            && m_settings->artistLogos() && !m_artist.id.isEmpty() && m_facts.logo.url.isEmpty()) {
            QFile::remove(cachePath(m_artist.id, m_language));
            refresh();
        }
    });
}

ArtistInfo::~ArtistInfo()
{
    m_lookup.cancel();
    if (s_instance == this) s_instance = nullptr;
}

ArtistInfo *ArtistInfo::create(QQmlEngine *, QJSEngine *)
{
    QJSEngine::setObjectOwnership(s_instance, QJSEngine::CppOwnership);
    return s_instance;
}

void ArtistInfo::setLanguage(const QString &language)
{
    static const QRegularExpression code(QStringLiteral("^[a-z]{2,3}$"));
    m_language = code.match(language).hasMatch() ? language : QStringLiteral("en");
}

bool ArtistInfo::artistLogosEnabled() const
{
    return m_settings->artistLogos();
}

void ArtistInfo::setArtistLogosEnabled(bool enabled)
{
    m_settings->setArtistLogos(enabled);
}

QString ArtistInfo::fanartTvApiKey() const
{
    return m_settings->fanartTvApiKey();
}

void ArtistInfo::setFanartTvApiKey(const QString &apiKey)
{
    m_settings->setFanartTvApiKey(apiKey);
}

int ArtistInfo::logoPresentation(const QUrl &url, const QColor &surface)
{
    if (!artistLogosEnabled() || url.isEmpty() || !surface.isValid()) {
        return LogoFallback;
    }
    if (!url.isLocalFile() && !ArtworkCache::allowsRemote(url, ArtworkCache::Remote::YouTube)) {
        return LogoFallback;
    }
    if (const auto *cached = m_logoMetrics.object(url)) {
        return int(artistinfo::classifyLogo(*cached, surface));
    }
    if (m_pendingLogoMetrics.contains(url)) {
        return LogoFallback;
    }
    auto *cache = ArtworkCache::instance();
    if (!cache) return LogoFallback;
    m_pendingLogoMetrics.insert(url);
    const QPointer<ArtistInfo> self(this);
    bool synchronous = true;
    cache->image(url, kMaxLogoAnalyzePixels, [self, url, &synchronous](const QImage &image) {
        if (!self) return;
        self->m_pendingLogoMetrics.remove(url);
        self->m_logoMetrics.insert(url, new artistinfo::LogoMetrics(artistinfo::analyzeLogo(image)));
        ++self->m_logoMetricsRevision;
        if (!synchronous) emit self->logoMetricsChanged();
    });
    synchronous = false;
    if (const auto *ready = m_logoMetrics.object(url)) {
        return int(artistinfo::classifyLogo(*ready, surface));
    }
    return LogoFallback;
}

QString ArtistInfo::facts() const
{
    QStringList parts;
    if (!m_facts.born.isEmpty()) parts.append((m_facts.group ? tr("Formed %1") : tr("Born %1")).arg(m_facts.born));
    if (!m_facts.died.isEmpty()) parts.append((m_facts.group ? tr("Disbanded %1") : tr("Died %1")).arg(m_facts.died));
    if (!m_facts.origin.isEmpty()) parts.append(m_facts.origin);
    if (!m_facts.genres.isEmpty()) parts.append(QLocale().createSeparatedList(m_facts.genres));
    return parts.join(QStringLiteral("  •  "));
}

QUrl ArtistInfo::musicBrainzUrl() const
{
    return m_facts.musicBrainzId.isEmpty() ? QUrl() : QUrl(QStringLiteral("https://musicbrainz.org/artist/") + m_facts.musicBrainzId);
}

QUrl ArtistInfo::wikidataUrl() const
{
    return m_facts.item.isEmpty() ? QUrl() : QUrl(QStringLiteral("https://www.wikidata.org/wiki/") + m_facts.item);
}

void ArtistInfo::lookUp(const Artist &artist)
{
    if (artist.id == m_artist.id && (m_loading || isFound() || hasLogo())) return;
    m_lookup.cancel();
    if (artist.id != m_artist.id) m_songTitles.clear();
    m_appleUndecided = false;
    m_unsettled = false;
    // the artist asked about is kept while the setting is off, so turning
    // it on shows the page's artist at once
    m_artist = artist;
    m_facts = {};
    m_loading = false;
    if (!m_settings->artistInfo() || artist.id.isEmpty() || artist.name.trimmed().isEmpty()) {
        emit changed();
        return;
    }
    if (const std::optional<ArtistFacts> known = cached(artist.id, m_language, &m_appleUndecided)) {
        show(*known);
        decideLogoWithSongs();
        return;
    }
    m_loading = true;
    emit changed();
    detach(run(artist, m_language, m_lookup.renew()));
}

void ArtistInfo::refresh()
{
    const Artist artist = m_artist;
    const QStringList titles = m_songTitles;
    m_artist = {};
    m_lookup.cancel();
    m_facts = {};
    m_loading = false;
    lookUp(artist);
    // the lookup starts at once, but reads the songs only after an answer
    m_songTitles = titles;
    decideLogoWithSongs();
}

void ArtistInfo::clear()
{
    m_lookup.cancel();
    const bool had = !m_artist.id.isEmpty() || m_loading || isFound() || !m_facts.logo.url.isEmpty();
    m_artist = {};
    m_facts = {};
    m_loading = false;
    if (had) emit changed();
}

void ArtistInfo::clearCache()
{
    QDir(m_cacheDirectory).removeRecursively();
    m_logoMetrics.clear();
    ++m_logoMetricsRevision;
    emit logoMetricsChanged();
}

void ArtistInfo::show(const ArtistFacts &facts)
{
    m_facts = facts;
    m_loading = false;
    emit changed();
}

QCoro::Task<ArtistFacts> ArtistInfo::wikimediaFacts(Artist artist, QString language, CancelToken token)
{
    const QPointer<ArtistInfo> self(this);
    const QString item = co_await resolve(artist, language, token);
    if (!self) throw Cancelled();
    ArtistFacts facts;
    if (!item.isEmpty()) {
        QUrl url(QStringLiteral("https://www.wikidata.org/w/api.php"));
        url.setQuery(QUrlQuery {{key("action"), key("wbgetentities")}, {key("ids"), item},
                                {key("props"), key("claims|descriptions|sitelinks")},
                                {key("languages"), language + QStringLiteral("|en")},
                                {key("sitefilter"), language + QStringLiteral("wiki|enwiki")},
                                {key("format"), key("json")}, {key("formatversion"), key("2")}});
        const QJsonObject entity = (co_await getJson(url, token)).value(key("entities")).toObject().value(item).toObject();
        if (!self) throw Cancelled();
        // the places and genres it points at, named in one more request
        const QJsonObject claims = entity.value(key("claims")).toObject();
        QStringList referenced;
        for (const char *property : {"P740", "P19", "P495", "P27"}) referenced += itemValues(claims, property, 1);
        referenced += itemValues(claims, "P136", 3);
        referenced.removeDuplicates();
        QJsonObject labels;
        if (!referenced.isEmpty()) {
            QUrl names(QStringLiteral("https://www.wikidata.org/w/api.php"));
            names.setQuery(QUrlQuery {{key("action"), key("wbgetentities")}, {key("ids"), referenced.join(QLatin1Char('|'))},
                                      {key("props"), key("labels")}, {key("languages"), language + QStringLiteral("|en")},
                                      {key("format"), key("json")}, {key("formatversion"), key("2")}});
            labels = (co_await getJson(names, token)).value(key("entities")).toObject();
            if (!self) throw Cancelled();
        }
        facts = artistinfo::readEntity(entity, labels, language);

        // the article in the app's language, else the English one
        const QJsonObject sitelinks = entity.value(key("sitelinks")).toObject();
        QString wiki = language;
        QString title = sitelinks.value(language + QStringLiteral("wiki")).toObject().value(key("title")).toString();
        if (title.isEmpty()) {
            wiki = QStringLiteral("en");
            title = sitelinks.value(key("enwiki")).toObject().value(key("title")).toString();
        }
        if (!title.isEmpty()) {
            // a title with a slash in it (AC/DC) is one segment of the path
            const QUrl summary = QUrl::fromEncoded(
                "https://" + wiki.toLatin1() + ".wikipedia.org/api/rest_v1/page/summary/"
                + QUrl::toPercentEncoding(QString(title).replace(QLatin1Char(' '), QLatin1Char('_'))));
            const QJsonObject page = co_await getJson(summary, token);
            if (!self) throw Cancelled();
            if (page.value(key("type")).toString() == QLatin1StringView("standard")) {
                facts.summary = page.value(key("extract")).toString().left(kSummaryCharacters);
                facts.article = pageUrl(page.value(key("content_urls")).toObject().value(key("desktop")).toObject()
                                            .value(key("page")).toString(),
                                        QStringLiteral("wikipedia.org"));
            }
        }

        QStringList files;
        for (const CommonsFile *file : {&facts.signature, &facts.logo, &facts.image}) {
            if (!file->name.isEmpty()) files.append(QStringLiteral("File:") + file->name);
        }
        if (!files.isEmpty()) {
            QUrl commons(QStringLiteral("https://commons.wikimedia.org/w/api.php"));
            commons.setQuery(QUrlQuery {{key("action"), key("query")}, {key("titles"), files.join(QLatin1Char('|'))},
                                        {key("prop"), key("imageinfo")}, {key("iiprop"), key("url|extmetadata")},
                                        {key("iiurlwidth"), key("640")},
                                        {key("iiextmetadatafilter"), key("Artist|LicenseShortName")},
                                        {key("format"), key("json")}, {key("formatversion"), key("2")}});
            artistinfo::readCommons(co_await getJson(commons, token), facts);
            if (!self) throw Cancelled();
        } else {
            artistinfo::readCommons({}, facts);
        }
    }
    co_return facts;
}

QCoro::Task<> ArtistInfo::run(Artist artist, QString language, CancelToken token)
{
    const QPointer<ArtistInfo> self(this);
    try {
        // Wikimedia out of reach leaves the logo to the others
        ArtistFacts facts;
        bool reached = true;
        try {
            facts = co_await wikimediaFacts(artist, language, token);
        } catch (const Cancelled &) {
            throw;
        } catch (const std::exception &error) {
            qCDebug(lcArtistInfo) << "Wikimedia could not be read:" << error.what();
            reached = false;
        }
        if (!self) co_return;
        if (artistLogosEnabled()) {
            const bool settled = co_await resolveLogoSources(artist, language, facts, token);
            if (!self) co_return;
            reached = reached && settled;
        }
        // kept once all is answered
        m_unsettled = !reached;
        if (reached) keep(artist.id, language, facts, m_appleUndecided);
        m_lookup.finish(token);
        if (m_artist.id == artist.id) {
            show(facts);
            decideLogoWithSongs();
        }
    } catch (const Cancelled &) {
    } catch (const std::exception &error) {
        qCDebug(lcArtistInfo) << "Artist information could not be read:" << error.what();
        if (self && m_artist.id == artist.id) {
            m_lookup.finish(token);
            show({});
        }
    }
}

QCoro::Task<CommonsFile> ArtistInfo::appleLogo(QString name, QString language, CancelToken token)
{
    const QPointer<ArtistInfo> self(this);
    m_appleUndecided = false;
    for (const QString &storefront : applelogo::storefronts(name, language)) {
        const QList<qint64> artists = applelogo::candidates(
            co_await getJson(applelogo::searchUrl(name, storefront), token), name);
        if (!self) throw Cancelled();
        if (artists.isEmpty()) continue;
        qint64 artist = artists.first();
        if (artists.size() > 1) {
            if (m_songTitles.isEmpty()) {
                m_appleUndecided = true;
                co_return CommonsFile();
            }
            const QStringList titles = m_songTitles;
            const std::optional<qint64> meant = applelogo::artist(
                co_await getJson(applelogo::songsUrl(artists, storefront), token), artists, titles);
            if (!self) throw Cancelled();
            if (!meant) break;
            artist = *meant;
        }
        const QByteArray page = co_await get(applelogo::pageUrl(artist, storefront), "text/html", token);
        if (!self) throw Cancelled();
        co_return applelogo::logo(page, artist, storefront);
    }
    co_return CommonsFile();
}

void ArtistInfo::knowSongs(const QString &artistId, const QStringList &titles)
{
    if (titles.isEmpty() || artistId != m_artist.id || !m_songTitles.isEmpty()) return;
    m_songTitles = titles.first(std::min<qsizetype>(titles.size(), 50));
    decideLogoWithSongs();
}

void ArtistInfo::decideLogoWithSongs()
{
    if (!m_appleUndecided || m_songTitles.isEmpty() || m_loading || !artistLogosEnabled()) return;
    m_appleUndecided = false;
    detach(decideLogo(m_artist, m_language, m_lookup.renew()));
}

QCoro::Task<> ArtistInfo::decideLogo(Artist artist, QString language, CancelToken token)
{
    const QPointer<ArtistInfo> self(this);
    try {
        const CommonsFile found = co_await appleLogo(artist.name.trimmed().left(120), language, token);
        if (!self) co_return;
        m_lookup.finish(token);
        if (m_artist.id != artist.id) co_return;
        if (!found.url.isEmpty()) {
            m_facts.logo = found;
            emit changed();
        }
        if (!m_unsettled) keep(artist.id, language, m_facts);
    } catch (const Cancelled &) {
    } catch (const std::exception &error) {
        qCDebug(lcArtistInfo) << "Apple Music could not be read:" << error.what();
        if (self) m_lookup.finish(token);
    }
}

QCoro::Task<bool> ArtistInfo::resolveLogoSources(const Artist &artist, QString language, ArtistFacts &facts, CancelToken token)
{
    const QPointer<ArtistInfo> self(this);
    const CommonsFile commonsLogo = std::exchange(facts.logo, {});
    const QString name = artist.name.trimmed().left(120);
    // one source not answering leaves the others
    bool settled = true;

    // 1. Apple Music, without a key
    if (!name.isEmpty()) {
        try {
            facts.logo = co_await appleLogo(name, language, token);
        } catch (const Cancelled &) {
            throw;
        } catch (const std::exception &) {
            settled = false;
        }
        if (!self) co_return false;
        if (!facts.logo.url.isEmpty()) co_return true;
    }

    const auto audioDb = [this, self, token, &facts, &settled](const char *path, QString item, QString value,
                                                                QString strictName) -> QCoro::Task<CommonsFile> {
        artistinfo::AudioDbResult found;
        try {
            QUrl url(QStringLiteral("https://www.theaudiodb.com/api/v1/json/123/") + key(path));
            url.setQuery(QUrlQuery {{item, value}});
            found = artistinfo::readAudioDb(co_await getJson(url, token), strictName);
        } catch (const Cancelled &) {
            throw;
        } catch (const std::exception &) {
            settled = false;
        }
        if (!self) throw Cancelled();
        if (facts.musicBrainzId.isEmpty()) facts.musicBrainzId = found.musicBrainzId;
        co_return found.logo;
    };
    CommonsFile byName;
    bool askedByName = name.isEmpty();

    // 2. Fanart.tv (only with an API key and a MusicBrainz ID; never log the key)
    const QString fanartKey = fanartTvApiKey();
    if (!fanartKey.isEmpty()) {
        if (facts.musicBrainzId.isEmpty() && !askedByName) {
            byName = co_await audioDb("search.php", key("s"), name, name);
            askedByName = true;
        }
        if (isValidMbid(facts.musicBrainzId)) {
            try {
                QUrl url(QStringLiteral("https://webservice.fanart.tv/v3/music/") + facts.musicBrainzId);
                url.setQuery(QUrlQuery {{key("api_key"), fanartKey}});
                facts.logo = artistinfo::readFanartTv(co_await getJson(url, token), facts.musicBrainzId);
            } catch (const Cancelled &) {
                throw;
            } catch (const std::exception &) {
                settled = false;
            }
            if (!self) co_return false;
            if (!facts.logo.url.isEmpty()) co_return true;
        }
    }

    // 3. Wikidata P154 on Wikimedia Commons
    if (!commonsLogo.url.isEmpty()) {
        facts.logo = commonsLogo;
        co_return true;
    }

    // 4. TheAudioDB (public key 123): by MusicBrainz ID, else by the very name
    if (!facts.musicBrainzId.isEmpty() && byName.url.isEmpty()) {
        facts.logo = co_await audioDb("artist-mb.php", key("i"), facts.musicBrainzId, QString());
        if (!facts.logo.url.isEmpty()) co_return true;
    }
    if (!askedByName) byName = co_await audioDb("search.php", key("s"), name, name);
    facts.logo = byName;
    co_return settled || !facts.logo.url.isEmpty();
}

QCoro::Task<QString> ArtistInfo::resolve(const Artist &artist, const QString &language, CancelToken token)
{
    // the channel the YouTube Music page is, where Wikidata knows it
    static const QRegularExpression channel(QStringLiteral("^UC[A-Za-z0-9_-]{22}$"));
    if (channel.match(artist.id).hasMatch()) {
        QUrl url(QStringLiteral("https://www.wikidata.org/w/api.php"));
        url.setQuery(QUrlQuery {{key("action"), key("query")}, {key("list"), key("search")},
                                {key("srsearch"), QStringLiteral("haswbstatement:P2397=") + artist.id},
                                {key("srlimit"), key("2")}, {key("srinfo"), QString()}, {key("srprop"), QString()},
                                {key("format"), key("json")}, {key("formatversion"), key("2")}});
        const QJsonArray hits = (co_await getJson(url, token)).value(key("query")).toObject().value(key("search")).toArray();
        if (hits.size() == 1 && isItemId(hits.first().toObject().value(key("title")).toString())) {
            co_return hits.first().toObject().value(key("title")).toString();
        }
    }
    // by name, among items MusicBrainz or Discogs know as artists
    QUrl search(QStringLiteral("https://www.wikidata.org/w/api.php"));
    search.setQuery(QUrlQuery {{key("action"), key("query")}, {key("list"), key("search")},
                               {key("srsearch"), QStringLiteral("\"%1\" haswbstatement:P434|P1953").arg(QString(artist.name).remove(QLatin1Char('"')).left(120))},
                               {key("srlimit"), key("8")}, {key("srinfo"), QString()}, {key("srprop"), QString()},
                               {key("format"), key("json")}, {key("formatversion"), key("2")}});
    QStringList ids;
    for (const QJsonValue &hit : (co_await getJson(search, token)).value(key("query")).toObject().value(key("search")).toArray()) {
        const QString id = hit.toObject().value(key("title")).toString();
        if (isItemId(id)) ids.append(id);
    }
    if (ids.isEmpty()) co_return QString();
    QUrl names(QStringLiteral("https://www.wikidata.org/w/api.php"));
    names.setQuery(QUrlQuery {{key("action"), key("wbgetentities")}, {key("ids"), ids.join(QLatin1Char('|'))},
                              {key("props"), key("labels|aliases|sitelinks")},
                              {key("format"), key("json")}, {key("formatversion"), key("2")}});
    Q_UNUSED(language)
    co_return artistinfo::chooseArtist(artist.name, (co_await getJson(names, token)).value(key("entities")).toObject());
}

QCoro::Task<QJsonObject> ArtistInfo::getJson(QUrl url, CancelToken token)
{
    co_return QJsonDocument::fromJson(co_await get(url, "application/json", token)).object();
}

QCoro::Task<QByteArray> ArtistInfo::get(QUrl url, QByteArray accept, CancelToken token)
{
    throwIfCancelled(token);
    QNetworkRequest request(url);
    privateRequest(request);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::SameOriginRedirectPolicy);
    request.setHeader(QNetworkRequest::UserAgentHeader, QByteArray(kUserAgent));
    request.setRawHeader("Accept", accept);
    request.setTransferTimeout(15'000);
    const QPointer<QNetworkReply> reply(boundReply(m_network->get(request), kMaxReplyBytes, 20'000));
    const auto dispose = qScopeGuard([reply] { if (reply) reply->deleteLater(); });
    if (token) token->watch(reply.data());
    co_await qCoro(reply.data()).waitForFinished();
    if (!reply) throw Cancelled();
    throwIfCancelled(token);
    const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    if (replyLimit(*reply, kMaxReplyBytes) != ReplyLimit::None || status == 0) {
        throw std::runtime_error("Service could not be reached");
    }
    if (status == 404) co_return QByteArray();
    if (status != 200) throw std::runtime_error("Service answered " + std::to_string(status));
    co_return readBounded(*reply, kMaxReplyBytes).value_or(QByteArray());
}

QString ArtistInfo::cachePath(const QString &artistId, const QString &language) const
{
    const QByteArray name = QCryptographicHash::hash((artistId + QLatin1Char('|') + language).toUtf8(),
                                                     QCryptographicHash::Sha256).toHex().left(32);
    return m_cacheDirectory + QLatin1Char('/') + QString::fromLatin1(name) + QStringLiteral(".json");
}

std::optional<ArtistFacts> ArtistInfo::cached(const QString &artistId, const QString &language, bool *undecided) const
{
    QFile file(cachePath(artistId, language));
    if (!file.open(QIODevice::ReadOnly) || file.size() > 256 * 1024) return std::nullopt;
    const QJsonObject json = QJsonDocument::fromJson(file.readAll()).object();
    const ArtistFacts facts = ArtistFacts::fromJson(json.value(key("facts")).toObject());
    const qint64 age = QDateTime::currentSecsSinceEpoch() - json.value(key("fetched")).toInteger();
    const bool logos = json.value(key("logos")).toBool();
    if (json.value(key("version")).toInt() != kCacheVersion || (artistLogosEnabled() && !logos)) return std::nullopt;
    const bool noLogo = facts.logo.url.isEmpty();
    const qint64 lifetime = artistLogosEnabled() && noLogo ? kMissedLogoSeconds
        : facts.item.isEmpty() && noLogo ? kMissedSeconds
                                         : kFoundSeconds;
    if (age < 0 || age > lifetime) return std::nullopt;
    if (undecided) *undecided = json.value(key("undecided")).toBool();
    return facts;
}

void ArtistInfo::keep(const QString &artistId, const QString &language, const ArtistFacts &facts,
                      bool undecided) const
{
    if (!QDir().mkpath(m_cacheDirectory)) return;
    QSaveFile file(cachePath(artistId, language));
    if (!file.open(QIODevice::WriteOnly)) return;
    const QJsonObject json {{key("version"), kCacheVersion}, {key("logos"), artistLogosEnabled()},
                            {key("undecided"), undecided},
                            {key("fetched"), QDateTime::currentSecsSinceEpoch()}, {key("facts"), facts.toJson()}};
    file.write(QJsonDocument(json).toJson(QJsonDocument::Compact));
    file.commit();
}

} // namespace swiftify
