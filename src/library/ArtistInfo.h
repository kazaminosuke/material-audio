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

#pragma once

#include "core/Async.h"
#include "spotify/SpotifyTypes.h"

#include <QCache>
#include <QColor>
#include <QCoroTask>
#include <QImage>
#include <QJsonObject>
#include <QObject>
#include <QSet>
#include <QUrl>
#include <QtQml/qqmlregistration.h>

class QNetworkAccessManager;
class QQmlEngine;
class QJSEngine;

namespace swiftify {

class Settings;

/// a picture, free ones from Wikimedia Commons, and who to credit for it
struct CommonsFile {
    QString name;
    QUrl url;
    QUrl page;
    QString credit;
};

/// what Wikidata and Wikipedia say about an artist. Wikidata is CC0; the
/// Wikipedia summary is CC BY-SA 4.0 and Commons files carry their own
/// licence, so both are shown with their credit.
struct ArtistFacts {
    QString item;
    QString description;
    QString summary;
    QUrl article;
    QString born;
    QString died;
    bool group = false;
    QString origin;
    QStringList genres;
    QUrl website;
    QString musicBrainzId;
    CommonsFile signature;
    CommonsFile logo;
    CommonsFile image;

    QJsonObject toJson() const;
    static ArtistFacts fromJson(const QJsonObject &json);
};

namespace artistinfo {

/// How a hero artist wordmark should be rendered on a given surface colour.
enum class LogoPresentation {
    Fallback = 0,
    Native = 1,
    MonochromeTint = 2,
};

/// Cached image metrics for an artist logo (downscaled <= 256px, alpha >= 0.25).
struct LogoMetrics {
    double aspect = 0.0;
    double luminance = 0.0;
    double meanSaturation = 0.0;
    bool valid = false;
};

struct AudioDbResult {
    CommonsFile logo;
    QString musicBrainzId;
};

/// "+1983-05-04T00:00:00Z" at Wikidata's precision: a year, else the date
QString formatTime(const QJsonObject &value, const QLocale &locale);
/// the one search hit named as the artist is (a label or an alias, in any
/// case or width); the search has kept only items MusicBrainz or Discogs
/// know as artists. of several, only one far better known than the rest by
/// its Wikipedia articles; else no one is chosen
QString chooseArtist(const QString &name, const QJsonObject &entities);
/// the item's claims and sitelinks read into facts; labels names the
/// places and genres it points at
ArtistFacts readEntity(const QJsonObject &entity, const QJsonObject &labels, const QString &language);
/// the Commons files' urls and credits from an imageinfo query
void readCommons(const QJsonObject &reply, ArtistFacts &facts);
/// validates and normalizes an artist logo URL (HTTPS, lowercased allowed host, no query/fragment)
QUrl logoImageUrl(const QString &text);
/// parses a TheAudioDB artist-mb.php or search.php response; when requireStrictName
/// is non-empty, requires a folded exact match on strArtist or strArtistAlternate
AudioDbResult readAudioDb(const QJsonObject &reply, const QString &requireStrictName = {});
/// parses a Fanart.tv v3/music/{mbid} response, picking highest-likes hdmusiclogo (fallback musiclogo)
CommonsFile readFanartTv(const QJsonObject &reply, const QString &musicBrainzId);
/// analyzes decoded logo pixels (downscaled <= 256px) over alpha >= 0.25
LogoMetrics analyzeLogo(const QImage &image);
/// classifies logo rendering mode against the hero surface color
LogoPresentation classifyLogo(const LogoMetrics &metrics, const QColor &surface);
LogoPresentation classifyLogo(const QImage &image, const QColor &surface);

} // namespace artistinfo

/// the artist page's About section, from Wikidata, Wikipedia and Commons.
/// only with the setting on: nothing is asked of Wikimedia otherwise.
/// matched by the YouTube channel id (Wikidata P2397) where it is known,
/// else by name when exactly one music artist has it. kept on disk for 30
/// days, a miss for 7, and one without the logo looked for for half a day.
class ArtistInfo : public QObject {
    Q_OBJECT
    QML_NAMED_ELEMENT(ArtistInfo)
    QML_SINGLETON

    Q_PROPERTY(bool loading READ isLoading NOTIFY changed FINAL)
    Q_PROPERTY(bool found READ isFound NOTIFY changed FINAL)
    Q_PROPERTY(bool hasLogo READ hasLogo NOTIFY changed FINAL)
    Q_PROPERTY(QString artistId READ artistId NOTIFY changed FINAL)
    Q_PROPERTY(QString description READ description NOTIFY changed FINAL)
    Q_PROPERTY(QString summary READ summary NOTIFY changed FINAL)
    Q_PROPERTY(QUrl articleUrl READ articleUrl NOTIFY changed FINAL)
    /// born or formed, the place, the genres, joined for a line
    Q_PROPERTY(QString facts READ facts NOTIFY changed FINAL)
    Q_PROPERTY(QUrl signatureUrl READ signatureUrl NOTIFY changed FINAL)
    Q_PROPERTY(QString signatureCredit READ signatureCredit NOTIFY changed FINAL)
    Q_PROPERTY(QUrl signaturePage READ signaturePage NOTIFY changed FINAL)
    Q_PROPERTY(QUrl logoUrl READ logoUrl NOTIFY changed FINAL)
    Q_PROPERTY(QString logoCredit READ logoCredit NOTIFY changed FINAL)
    Q_PROPERTY(QUrl logoPage READ logoPage NOTIFY changed FINAL)
    Q_PROPERTY(QUrl imageUrl READ imageUrl NOTIFY changed FINAL)
    Q_PROPERTY(QString imageCredit READ imageCredit NOTIFY changed FINAL)
    Q_PROPERTY(QUrl imagePage READ imagePage NOTIFY changed FINAL)
    Q_PROPERTY(QUrl website READ website NOTIFY changed FINAL)
    Q_PROPERTY(QUrl musicBrainzUrl READ musicBrainzUrl NOTIFY changed FINAL)
    Q_PROPERTY(QUrl wikidataUrl READ wikidataUrl NOTIFY changed FINAL)
    Q_PROPERTY(bool artistLogosEnabled READ artistLogosEnabled WRITE setArtistLogosEnabled NOTIFY preferencesChanged FINAL)
    Q_PROPERTY(QString fanartTvApiKey READ fanartTvApiKey WRITE setFanartTvApiKey NOTIFY preferencesChanged FINAL)
    Q_PROPERTY(int logoMetricsRevision READ logoMetricsRevision NOTIFY logoMetricsChanged FINAL)

public:
    enum LogoMode {
        LogoFallback = int(artistinfo::LogoPresentation::Fallback),
        LogoNative = int(artistinfo::LogoPresentation::Native),
        LogoMonochromeTint = int(artistinfo::LogoPresentation::MonochromeTint),
    };
    Q_ENUM(LogoMode)

    ArtistInfo(Settings *settings, QNetworkAccessManager *network, const QString &cacheDirectory,
               QObject *parent = nullptr);
    ~ArtistInfo() override;

    static ArtistInfo *create(QQmlEngine *, QJSEngine *);

    bool isLoading() const { return m_loading; }
    bool isFound() const { return !m_facts.item.isEmpty(); }
    bool hasLogo() const { return artistLogosEnabled() && !m_facts.logo.url.isEmpty(); }
    QString artistId() const { return m_artist.id; }
    QString description() const { return m_facts.description; }
    QString summary() const { return m_facts.summary; }
    QUrl articleUrl() const { return m_facts.article; }
    QString facts() const;
    QUrl signatureUrl() const { return m_facts.signature.url; }
    QString signatureCredit() const { return m_facts.signature.credit; }
    QUrl signaturePage() const { return m_facts.signature.page; }
    QUrl logoUrl() const { return artistLogosEnabled() ? m_facts.logo.url : QUrl(); }
    QString logoCredit() const { return artistLogosEnabled() ? m_facts.logo.credit : QString(); }
    QUrl logoPage() const { return artistLogosEnabled() ? m_facts.logo.page : QUrl(); }
    QUrl imageUrl() const { return m_facts.image.url; }
    QString imageCredit() const { return m_facts.image.credit; }
    QUrl imagePage() const { return m_facts.image.page; }
    QUrl website() const { return m_facts.website; }
    QUrl musicBrainzUrl() const;
    QUrl wikidataUrl() const;
    bool artistLogosEnabled() const;
    void setArtistLogosEnabled(bool enabled);
    QString fanartTvApiKey() const;
    void setFanartTvApiKey(const QString &apiKey);
    int logoMetricsRevision() const { return m_logoMetricsRevision; }

    /// returns LogoMode for `url` on `surface`; triggers async ArtworkCache decode on cache miss
    Q_INVOKABLE int logoPresentation(const QUrl &url, const QColor &surface);

    /// the About section follows the artist page: a new artist withdraws
    /// the last lookup
    Q_INVOKABLE void lookUp(const swiftify::Artist &artist);
    Q_INVOKABLE void clear();
    /// the page's songs, once they are known: an artist whose name several
    /// have at Apple Music is looked for again with them
    Q_INVOKABLE void knowSongs(const QString &artistId, const QStringList &titles);
    /// asks again for the artist last asked about: the setting or the
    /// language changed
    void refresh();
    /// forgets every artist kept on disk, for the privacy settings
    Q_INVOKABLE void clearCache();

    /// the language asked of Wikipedia: the app's, else English
    void setLanguage(const QString &language);

    /// what is kept on disk for an artist in a language, while it is fresh:
    /// an empty item is a miss
    /// `undecided`: several at Apple Music have the name, and the artist's songs
    /// were not known to tell them apart
    std::optional<ArtistFacts> cached(const QString &artistId, const QString &language, bool *undecided = nullptr) const;
    void keep(const QString &artistId, const QString &language, const ArtistFacts &facts, bool undecided = false) const;

signals:
    void changed();
    void preferencesChanged();
    void logoMetricsChanged();

private:
    QCoro::Task<> run(Artist artist, QString language, CancelToken token);
    QCoro::Task<ArtistFacts> wikimediaFacts(Artist artist, QString language, CancelToken token);
    /// false where a source could not be asked and none had it
    QCoro::Task<bool> resolveLogoSources(const Artist &artist, QString language, ArtistFacts &facts, CancelToken token);
    /// what Apple Music has; m_appleUndecided tells whether songs are needed
    /// to know which of several artists with one name is meant
    QCoro::Task<CommonsFile> appleLogo(QString name, QString language, CancelToken token);
    QCoro::Task<> decideLogo(Artist artist, QString language, CancelToken token);
    /// asks Apple Music again once both the songs and the rest are there
    void decideLogoWithSongs();
    QCoro::Task<QJsonObject> getJson(QUrl url, CancelToken token);
    QCoro::Task<QByteArray> get(QUrl url, QByteArray accept, CancelToken token);
    QCoro::Task<QString> resolve(const Artist &artist, const QString &language, CancelToken token);
    QString cachePath(const QString &artistId, const QString &language) const;
    void show(const ArtistFacts &facts);

    Settings *m_settings;
    QNetworkAccessManager *m_network;
    QString m_cacheDirectory;
    QString m_language = QStringLiteral("en");
    TaskSlot m_lookup;
    Artist m_artist;
    ArtistFacts m_facts;
    bool m_loading = false;
    QStringList m_songTitles;
    bool m_appleUndecided = false;
    /// a source did not answer, so what is shown is not kept
    bool m_unsettled = false;
    QCache<QUrl, artistinfo::LogoMetrics> m_logoMetrics {128};
    QSet<QUrl> m_pendingLogoMetrics;
    int m_logoMetricsRevision = 0;
};

} // namespace swiftify
