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

#include "app/Settings.h"
#include "artwork/ArtworkCache.h"
#include "library/ArtistInfo.h"
#include "ArtistInfoFixtures.h"

#include <QColor>
#include <QElapsedTimer>
#include <QImage>
#include <QJsonArray>
#include <QJsonDocument>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>

#include <algorithm>
#include <cstring>
#include <functional>

using namespace swiftify;

namespace {

QJsonObject json(const char *text)
{
    QJsonParseError error;
    const QJsonDocument document = QJsonDocument::fromJson(QByteArray(text), &error);
    if (error.error != QJsonParseError::NoError) qFatal("bad fixture: %s", qPrintable(error.errorString()));
    return document.object();
}

/// every request is counted and sent nowhere, so a test can tell whether
/// Wikimedia would have been asked
class CountingNetwork : public QNetworkAccessManager {
public:
    int requests = 0;
    QList<QUrl> urls;

protected:
    QNetworkReply *createRequest(Operation operation, const QNetworkRequest &request, QIODevice *data) override
    {
        ++requests;
        urls.append(request.url());
        QNetworkRequest nowhere(request);
        nowhere.setUrl(QUrl(QStringLiteral("http://127.0.0.1:9/")));
        return QNetworkAccessManager::createRequest(operation, nowhere, data);
    }
};





/// in-memory HTTP reply for deterministic multi-source ArtistInfo tests
class FakeReply : public QNetworkReply {
public:
    FakeReply(const QNetworkRequest &req, int status, QByteArray body, QObject *parent = nullptr)
        : QNetworkReply(parent)
        , m_body(std::move(body))
    {
        setRequest(req);
        setUrl(req.url());
        setOperation(QNetworkAccessManager::GetOperation);
        setAttribute(QNetworkRequest::HttpStatusCodeAttribute, status);
        open(QIODevice::ReadOnly);
        QTimer::singleShot(0, this, [this] {
            if (!m_aborted && !m_finished) {
                m_finished = true;
                emit readyRead();
                emit finished();
            }
        });
    }

    void abort() override
    {
        if (m_aborted || m_finished) return;
        m_aborted = true;
        m_finished = true;
        setError(QNetworkReply::OperationCanceledError, QStringLiteral("Cancelled"));
        emit finished();
    }
    qint64 bytesAvailable() const override { return m_body.size() - m_pos + QNetworkReply::bytesAvailable(); }
    bool isSequential() const override { return true; }

protected:
    qint64 readData(char *data, qint64 maxSize) override
    {
        if (m_pos >= m_body.size()) return 0;
        const qint64 count = std::min(maxSize, qint64(m_body.size() - m_pos));
        std::memcpy(data, m_body.constData() + m_pos, size_t(count));
        m_pos += count;
        return count;
    }

private:
    QByteArray m_body;
    qint64 m_pos = 0;
    bool m_aborted = false;
    bool m_finished = false;
};

class StubNetwork : public QNetworkAccessManager {
public:
    std::function<std::pair<int, QByteArray>(const QUrl &)> responder;
    QList<QUrl> urls;

protected:
    QNetworkReply *createRequest(Operation operation, const QNetworkRequest &request, QIODevice *data) override
    {
        Q_UNUSED(operation)
        Q_UNUSED(data)
        urls.append(request.url());
        const auto [status, body] = responder ? responder(request.url())
                                              : std::pair<int, QByteArray>(404, QByteArray("{}"));
        return new FakeReply(request, status, body, this);
    }
};

QImage makeSolidLogo(int width, int height, const QColor &color)
{
    QImage image(width, height, QImage::Format_RGBA8888);
    image.fill(color);
    return image;
}

} // namespace

class ArtistInfoTest : public QObject {
    Q_OBJECT

private slots:
    void wikidataTimesKeepTheirPrecision();
    void anArtistIsChosenByNameOnlyWhenOneHasIt();
    void anItemIsReadIntoFacts();
    void commonsFilesComeWithTheirCredit();
    void keptFactsAreCheckedWhenRead();
    void wikimediaIsAskedOnlyWhenTurnedOn();
    void audioDbAndFanartParsersValidateAndNormalize();
    void logoContrastAndMonochromeClassification();
    void multiSourceLogoPriorityAndSettings();
    void theLiveServicesAnswerAsExpected();
};

void ArtistInfoTest::wikidataTimesKeepTheirPrecision()
{
    const QLocale locale(QLocale::English, QLocale::UnitedStates);
    QCOMPARE(artistinfo::formatTime(json(R"({"time": "+2000-00-00T00:00:00Z", "precision": 9})"), locale),
             QStringLiteral("2000"));
    QCOMPARE(artistinfo::formatTime(json(R"({"time": "+1983-05-04T00:00:00Z", "precision": 11})"), locale),
             locale.toString(QDate(1983, 5, 4), QLocale::ShortFormat));
    // a century, or no time at all, says nothing worth showing
    QCOMPARE(artistinfo::formatTime(json(R"({"time": "+1900-00-00T00:00:00Z", "precision": 7})"), locale), QString());
    QCOMPARE(artistinfo::formatTime(json(R"({"time": "yesterday"})"), locale), QString());
}

// a name finds the artist only when one music artist has it
void ArtistInfoTest::anArtistIsChosenByNameOnlyWhenOneHasIt()
{
    const QJsonObject one = json(kOneNamed);
    // width and case aside
    QCOMPARE(artistinfo::chooseArtist(QStringLiteral("ＹＯＡＳＯＢＩ"), one), QStringLiteral("Q1"));
    QCOMPARE(artistinfo::chooseArtist(QStringLiteral("yoasobi"), one), QStringLiteral("Q1"));
    const QJsonObject two = json(kTwoNamed);
    QCOMPARE(artistinfo::chooseArtist(QStringLiteral("Perfume"), two), QString());
    // of several, one written up in many more Wikipedias than the others
    QJsonObject famous = two;
    QJsonObject sitelinks;
    for (int wiki = 0; wiki < 40; ++wiki) sitelinks.insert(QStringLiteral("wiki%1").arg(wiki), QJsonObject {});
    QJsonObject first = famous.value(QStringLiteral("Q10")).toObject();
    first.insert(QStringLiteral("sitelinks"), sitelinks);
    famous.insert(QStringLiteral("Q10"), first);
    QCOMPARE(artistinfo::chooseArtist(QStringLiteral("Perfume"), famous), QStringLiteral("Q10"));
    QCOMPARE(artistinfo::chooseArtist(QStringLiteral("Nobody"), two), QString());
    // only item ids, whatever the search let through
    QCOMPARE(artistinfo::chooseArtist(QStringLiteral("x"), json(R"({"P5": {"labels": {"en": {"value": "x"}}}})")), QString());
}

void ArtistInfoTest::anItemIsReadIntoFacts()
{
    const ArtistFacts facts = artistinfo::readEntity(json(kEntity), json(kLabels), QStringLiteral("ja"));
    QCOMPARE(facts.item, QStringLiteral("Q26897"));
    QCOMPARE(facts.description, QStringLiteral("Japanese electropop girl group"));
    QVERIFY(facts.group);
    QCOMPARE(facts.born, QStringLiteral("2000"));
    QCOMPARE(facts.origin, QStringLiteral("広島市"));
    // the deprecated genre is passed over, the rest named in English
    // where there is no Japanese
    QCOMPARE(facts.genres, (QStringList {QStringLiteral("electropop"), QStringLiteral("J-POP")}));
    QCOMPARE(facts.website, QUrl(QStringLiteral("https://www.perfume-web.jp/")));
    QCOMPARE(facts.musicBrainzId, QStringLiteral("dab5a2e1-9c4b-4d46-b2b1-8c3b6c1fbe86"));
    QCOMPARE(facts.logo.name, QStringLiteral("Perfume logo.svg"));
    // "some value" names no file
    QVERIFY(facts.signature.name.isEmpty());
}

void ArtistInfoTest::commonsFilesComeWithTheirCredit()
{
    ArtistFacts facts;
    facts.logo.name = QStringLiteral("Perfume_logo.svg");
    facts.signature.name = QStringLiteral("Signature.svg");
    facts.image.name = QStringLiteral("Elsewhere.jpg");
    artistinfo::readCommons(json(kCommons), facts);
    // where Commons now serves thumbnails, without its campaign tags
    QCOMPARE(facts.logo.url, QUrl(QStringLiteral("https://thumb.wikimedia.org/wikipedia/commons/thumb/a/ab/Perfume_logo.svg/960px-Perfume_logo.svg.png")));
    QCOMPARE(facts.logo.page, QUrl(QStringLiteral("https://commons.wikimedia.org/wiki/File:Perfume_logo.svg")));
    QCOMPARE(facts.logo.credit, QStringLiteral("Some Designer · Public domain"));
    // a picture from anywhere but Commons, or none at all, is left out
    QVERIFY(facts.signature.url.isEmpty());
    QVERIFY(facts.signature.name.isEmpty());
    QVERIFY(facts.image.url.isEmpty());
}

void ArtistInfoTest::keptFactsAreCheckedWhenRead()
{
    ArtistFacts facts = artistinfo::readEntity(json(kEntity), json(kLabels), QStringLiteral("en"));
    facts.summary = QStringLiteral("Perfume is a Japanese pop girl group.");
    facts.article = QUrl(QStringLiteral("https://en.wikipedia.org/wiki/Perfume_(Japanese_band)"));
    facts.logo.url = QUrl(QStringLiteral("https://upload.wikimedia.org/x.png"));
    const ArtistFacts again = ArtistFacts::fromJson(facts.toJson());
    QCOMPARE(again.toJson(), facts.toJson());

    QJsonObject tampered = facts.toJson();
    tampered.insert(QStringLiteral("article"), QStringLiteral("https://evil.example/wiki"));
    tampered.insert(QStringLiteral("logo"), QJsonObject {{QStringLiteral("url"), QStringLiteral("https://evil.example/x.png")}});
    tampered.insert(QStringLiteral("musicBrainz"), QStringLiteral("../../etc"));
    const ArtistFacts cleaned = ArtistFacts::fromJson(tampered);
    QVERIFY(cleaned.article.isEmpty());
    QVERIFY(cleaned.logo.url.isEmpty());
    QVERIFY(cleaned.musicBrainzId.isEmpty());
    QVERIFY(ArtistFacts::fromJson({{QStringLiteral("item"), QStringLiteral("not an item")}}).item.isEmpty());
}

// nothing is asked of Wikimedia until the user turns it on; what was
// found before is shown again without asking
void ArtistInfoTest::wikimediaIsAskedOnlyWhenTurnedOn()
{
    QTemporaryDir directory;
    Settings settings(directory.filePath(QStringLiteral("swiftify.conf")));
    CountingNetwork network;
    ArtistInfo info(&settings, &network, directory.filePath(QStringLiteral("artist-info")));
    Artist artist;
    artist.id = QStringLiteral("UCaaaaaaaaaaaaaaaaaaaaaa");
    artist.name = QStringLiteral("Perfume");

    info.lookUp(artist);
    QVERIFY(!info.isLoading());
    QCOMPARE(network.requests, 0);
    QVERIFY(!ArtworkCache::allowsRemote(QUrl(QStringLiteral("https://upload.wikimedia.org/a.png")),
                                        ArtworkCache::Remote::YouTube));

    ArtistFacts known = artistinfo::readEntity(json(kEntity), json(kLabels), QStringLiteral("en"));
    info.keep(artist.id, QStringLiteral("en"), known);
    settings.setArtistInfo(true);
    QVERIFY(ArtworkCache::allowsRemote(QUrl(QStringLiteral("https://upload.wikimedia.org/a.png")),
                                       ArtworkCache::Remote::YouTube));
    info.lookUp(artist);
    QVERIFY(info.isFound());
    QCOMPARE(info.artistId(), artist.id);
    QVERIFY(info.facts().contains(QStringLiteral("2000")));
    QCOMPARE(info.wikidataUrl(), QUrl(QStringLiteral("https://www.wikidata.org/wiki/Q26897")));
    QCOMPARE(network.requests, 0);

    // another artist is asked for by its channel, and an unreachable
    // Wikimedia leaves the section empty rather than stuck loading
    Artist other = artist;
    other.id = QStringLiteral("UCbbbbbbbbbbbbbbbbbbbbbb");
    info.lookUp(other);
    QVERIFY(info.isLoading());
    QTRY_VERIFY(!info.isLoading());
    QVERIFY(!info.isFound());
    QVERIFY(network.requests >= 1);
    QVERIFY(network.urls.first().query(QUrl::FullyDecoded).contains(QStringLiteral("haswbstatement:P2397=UCbbbbbbbbbbbbbbbbbbbbbb")));
    // nothing about the listener goes with it
    QVERIFY(!network.urls.first().query().contains(QStringLiteral("swiftify.conf")));

    settings.setArtistInfo(false);
    QVERIFY(!info.isFound());
    QVERIFY(!ArtworkCache::allowsRemote(QUrl(QStringLiteral("https://upload.wikimedia.org/a.png")),
                                        ArtworkCache::Remote::YouTube));
    info.clearCache();
    QVERIFY(!info.cached(artist.id, QStringLiteral("en")));
}

void ArtistInfoTest::audioDbAndFanartParsersValidateAndNormalize()
{
    // TheAudioDB host lowercasing + MBID harvest + strict name matching
    const QJsonObject adbReply = json(R"({
        "artists": [
            {
                "idArtist": "111222",
                "strArtist": "Perfume Genius",
                "strArtistAlternate": "",
                "strMusicBrainzID": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
                "strArtistLogo": "https://r2.TheAudioDB.com/images/media/artist/logo/wrong.png"
            },
            {
                "idArtist": "123456",
                "strArtist": "Perfume",
                "strArtistAlternate": "パフューム, Perfume JP",
                "strMusicBrainzID": "DAB5A2E1-9C4B-4D46-B2B1-8C3B6C1FBE86",
                "strArtistLogo": "https://r2.TheAudioDB.com/images/media/artist/logo/perfume.png?utm=1"
            }
        ]
    })");

    const auto byName = artistinfo::readAudioDb(adbReply, QStringLiteral("ｐｅｒｆｕｍｅ"));
    QCOMPARE(byName.logo.url, QUrl(QStringLiteral("https://r2.theaudiodb.com/images/media/artist/logo/perfume.png")));
    QCOMPARE(byName.logo.credit, QStringLiteral("TheAudioDB"));
    QCOMPARE(byName.logo.page, QUrl(QStringLiteral("https://www.theaudiodb.com/artist/123456")));
    QCOMPARE(byName.musicBrainzId, QStringLiteral("dab5a2e1-9c4b-4d46-b2b1-8c3b6c1fbe86"));

    const auto byAlt = artistinfo::readAudioDb(adbReply, QStringLiteral("パフューム"));
    QCOMPARE(byAlt.logo.url, QUrl(QStringLiteral("https://r2.theaudiodb.com/images/media/artist/logo/perfume.png")));

    const auto unmatched = artistinfo::readAudioDb(adbReply, QStringLiteral("Perf"));
    QVERIFY(unmatched.logo.url.isEmpty());
    QVERIFY(unmatched.musicBrainzId.isEmpty());

    const auto nullArtists = artistinfo::readAudioDb(json(R"({"artists": null})"), QStringLiteral("Perfume"));
    QVERIFY(nullArtists.logo.url.isEmpty());

    // Fanart.tv picks highest-likes hdmusiclogo, falls back to musiclogo, rejects bad hosts
    const QJsonObject fanartReply = json(R"({
        "hdmusiclogo": [
            {"url": "https://evil.example/fake.png", "likes": "999"},
            {"url": "https://ASSETS.FANART.TV/fanart/music/x/hdmusiclogo/low.png", "likes": "3"},
            {"url": "https://assets.fanart.tv/fanart/music/x/hdmusiclogo/high.png", "likes": "14"}
        ],
        "musiclogo": [
            {"url": "https://assets.fanart.tv/fanart/music/x/musiclogo/sd.png", "likes": "50"}
        ]
    })");
    const CommonsFile hd = artistinfo::readFanartTv(fanartReply, QStringLiteral("dab5a2e1-9c4b-4d46-b2b1-8c3b6c1fbe86"));
    QCOMPARE(hd.url, QUrl(QStringLiteral("https://assets.fanart.tv/fanart/music/x/hdmusiclogo/high.png")));
    QCOMPARE(hd.credit, QStringLiteral("Fanart.tv"));
    QCOMPARE(hd.page, QUrl(QStringLiteral("https://fanart.tv/artist/dab5a2e1-9c4b-4d46-b2b1-8c3b6c1fbe86")));

    const CommonsFile sd = artistinfo::readFanartTv(json(R"({
        "musiclogo": [{"url": "https://assets.fanart.tv/fanart/music/x/musiclogo/sd.png", "likes": 4}]
    })"), QStringLiteral("dab5a2e1-9c4b-4d46-b2b1-8c3b6c1fbe86"));
    QCOMPARE(sd.url, QUrl(QStringLiteral("https://assets.fanart.tv/fanart/music/x/musiclogo/sd.png")));

    // Cached ArtistFacts round-trips allowed logo hosts and rejects untrusted ones
    ArtistFacts cachedAdb;
    cachedAdb.logo = byName.logo;
    const ArtistFacts reloaded = ArtistFacts::fromJson(cachedAdb.toJson());
    QCOMPARE(reloaded.logo.url, byName.logo.url);
    QCOMPARE(reloaded.logo.page, byName.logo.page);

    // ArtworkCache host allowlist is gated by allowWikimedia (artistInfo opt-in)
    ArtworkCache::allowWikimedia(false);
    QVERIFY(!ArtworkCache::allowsRemote(QUrl(QStringLiteral("https://r2.theaudiodb.com/logo.png")),
                                        ArtworkCache::Remote::YouTube));
    QVERIFY(!ArtworkCache::allowsRemote(QUrl(QStringLiteral("https://assets.fanart.tv/logo.png")),
                                        ArtworkCache::Remote::YouTube));
    ArtworkCache::allowWikimedia(true);
    QVERIFY(ArtworkCache::isArtistLogoHost(QStringLiteral("r2.TheAudioDB.com")));
    QVERIFY(ArtworkCache::isArtistLogoHost(QStringLiteral("ASSETS.FANART.TV")));
    QVERIFY(ArtworkCache::allowsRemote(QUrl(QStringLiteral("https://r2.theaudiodb.com/logo.png")),
                                       ArtworkCache::Remote::YouTube));
    QVERIFY(ArtworkCache::allowsRemote(QUrl(QStringLiteral("https://assets.fanart.tv/logo.png")),
                                       ArtworkCache::Remote::YouTube));
    QVERIFY(!ArtworkCache::allowsRemote(QUrl(QStringLiteral("https://evil.example/logo.png")),
                                        ArtworkCache::Remote::YouTube));
    ArtworkCache::allowWikimedia(false);
}

void ArtistInfoTest::logoContrastAndMonochromeClassification()
{
    const QColor darkSurface(QStringLiteral("#121212"));
    const QColor lightSurface(QStringLiteral("#fafafa"));

    const QImage whiteLogo = makeSolidLogo(300, 100, QColor(255, 255, 255, 255));
    const QImage blackLogo = makeSolidLogo(300, 100, QColor(0, 0, 0, 255));
    const QImage goldLogo = makeSolidLogo(800, 310, QColor(255, 210, 0, 255));
    const QImage darkRedLogo = makeSolidLogo(300, 100, QColor(90, 8, 8, 255));
    const QImage portraitLogo = makeSolidLogo(100, 200, QColor(255, 255, 255, 255));
    const QImage hairlineLogo = makeSolidLogo(1300, 100, QColor(255, 255, 255, 255));
    const QImage transparentLogo = makeSolidLogo(300, 100, QColor(255, 255, 255, 30));

    QCOMPARE(artistinfo::classifyLogo(whiteLogo, darkSurface), artistinfo::LogoPresentation::Native);
    QCOMPARE(artistinfo::classifyLogo(blackLogo, darkSurface), artistinfo::LogoPresentation::MonochromeTint);
    QCOMPARE(artistinfo::classifyLogo(whiteLogo, lightSurface), artistinfo::LogoPresentation::MonochromeTint);
    QCOMPARE(artistinfo::classifyLogo(blackLogo, lightSurface), artistinfo::LogoPresentation::Native);
    QCOMPARE(artistinfo::classifyLogo(goldLogo, darkSurface), artistinfo::LogoPresentation::Native);
    QCOMPARE(artistinfo::classifyLogo(darkRedLogo, darkSurface), artistinfo::LogoPresentation::Fallback);
    QCOMPARE(artistinfo::classifyLogo(portraitLogo, darkSurface), artistinfo::LogoPresentation::Fallback);
    QCOMPARE(artistinfo::classifyLogo(hairlineLogo, darkSurface), artistinfo::LogoPresentation::Fallback);
    QCOMPARE(artistinfo::classifyLogo(transparentLogo, darkSurface), artistinfo::LogoPresentation::Fallback);
}

void ArtistInfoTest::multiSourceLogoPriorityAndSettings()
{
    QTemporaryDir directory;
    Settings settings(directory.filePath(QStringLiteral("swiftify.conf")));
    settings.setArtistInfo(true);
    QVERIFY(settings.artistLogos());
    QVERIFY(settings.fanartTvApiKey().isEmpty());

    QByteArray adbResponse;
    QByteArray fanartResponse;
    bool wikidataFound = true;

    StubNetwork network;
    network.responder = [&](const QUrl &url) -> std::pair<int, QByteArray> {
        const QString s = url.toString();
        if (s.contains(QStringLiteral("wikidata.org")) && s.contains(QStringLiteral("list=search"))) {
            return {200, wikidataFound ? QByteArray(R"({"query":{"search":[{"title":"Q26897"}]}})")
                                       : QByteArray(R"({"query":{"search":[]}})")};
        }
        if (s.contains(QStringLiteral("wikidata.org")) && s.contains(QStringLiteral("props=claims"))) {
            return {200, QByteArray(R"({"entities":{"Q26897":)") + QByteArray(kEntity) + QByteArray("}}")};
        }
        if (s.contains(QStringLiteral("wikidata.org")) && s.contains(QStringLiteral("props=labels"))) {
            return {200, QByteArray(R"({"entities":)") + QByteArray(kLabels) + QByteArray("}")};
        }
        if (s.contains(QStringLiteral("wikipedia.org"))) {
            return {200, QByteArray(R"({"type":"standard","extract":"Bio","content_urls":{"desktop":{"page":"https://en.wikipedia.org/wiki/Perfume"}}})")};
        }
        if (s.contains(QStringLiteral("commons.wikimedia.org"))) {
            return {200, QByteArray(kCommons)};
        }
        if (s.contains(QStringLiteral("theaudiodb.com"))) {
            return {200, adbResponse};
        }
        if (s.contains(QStringLiteral("fanart.tv"))) {
            return {200, fanartResponse};
        }
        return {404, QByteArray("{}")};
    };

    ArtistInfo info(&settings, &network, directory.filePath(QStringLiteral("artist-info")));
    Artist artist;
    artist.id = QStringLiteral("UCaaaaaaaaaaaaaaaaaaaaaa");
    artist.name = QStringLiteral("Perfume");

    // 1. TheAudioDB wins over Wikimedia Commons; blank fanartTvApiKey makes zero Fanart.tv requests
    adbResponse = QByteArray(R"({"artists":[{"idArtist":"123","strArtist":"Perfume","strArtistLogo":"https://r2.TheAudioDB.com/images/media/artist/logo/adb.png"}]})");
    info.lookUp(artist);
    QTRY_VERIFY(!info.isLoading());
    QCOMPARE(info.logoUrl(), QUrl(QStringLiteral("https://r2.theaudiodb.com/images/media/artist/logo/adb.png")));
    QVERIFY(std::ranges::none_of(network.urls, [](const QUrl &u) { return u.host().contains(QStringLiteral("fanart.tv")); }));

    // 2. When TheAudioDB has no logo and fanartTvApiKey is set, Fanart.tv wins over Commons
    info.clearCache();
    info.clear();
    network.urls.clear();
    adbResponse = QByteArray(R"({"artists":null})");
    fanartResponse = QByteArray(R"({"hdmusiclogo":[{"url":"https://assets.fanart.tv/fanart/music/x/hdmusiclogo/hi.png","likes":"9"}]})");
    settings.setFanartTvApiKey(QStringLiteral("secret-test-key"));
    info.lookUp(artist);
    QTRY_VERIFY(!info.isLoading());
    QCOMPARE(info.logoUrl(), QUrl(QStringLiteral("https://assets.fanart.tv/fanart/music/x/hdmusiclogo/hi.png")));

    // 3. When TheAudioDB has no logo and fanartTvApiKey is blank, Wikimedia Commons P154 is fallback
    info.clearCache();
    info.clear();
    network.urls.clear();
    settings.setFanartTvApiKey(QString());
    info.lookUp(artist);
    QTRY_VERIFY(!info.isLoading());
    QCOMPARE(info.logoUrl(), QUrl(QStringLiteral("https://thumb.wikimedia.org/wikipedia/commons/thumb/a/ab/Perfume_logo.svg/960px-Perfume_logo.svg.png")));
    QVERIFY(std::ranges::none_of(network.urls, [](const QUrl &u) { return u.host().contains(QStringLiteral("fanart.tv")); }));

    // 4. Wikidata miss still resolves logo + MBID from TheAudioDB strict name match
    info.clearCache();
    info.clear();
    network.urls.clear();
    wikidataFound = false;
    adbResponse = QByteArray(R"({"artists":[{"idArtist":"99","strArtist":"Perfume","strMusicBrainzID":"dab5a2e1-9c4b-4d46-b2b1-8c3b6c1fbe86","strArtistLogo":"https://r2.theaudiodb.com/images/media/artist/logo/only-adb.png"}]})");
    info.lookUp(artist);
    QTRY_VERIFY(!info.isLoading());
    QVERIFY(!info.isFound());
    QVERIFY(info.hasLogo());
    QCOMPARE(info.logoUrl(), QUrl(QStringLiteral("https://r2.theaudiodb.com/images/media/artist/logo/only-adb.png")));
    QCOMPARE(info.musicBrainzUrl(), QUrl(QStringLiteral("https://musicbrainz.org/artist/dab5a2e1-9c4b-4d46-b2b1-8c3b6c1fbe86")));

    // 5. Disabling artistLogos suppresses hero logo display and skips TheAudioDB/Fanart.tv
    settings.setArtistLogos(false);
    QVERIFY(!info.hasLogo());
    QVERIFY(info.logoUrl().isEmpty());
    info.clearCache();
    info.clear();
    network.urls.clear();
    info.lookUp(artist);
    QTRY_VERIFY(!info.isLoading());
    QVERIFY(std::ranges::none_of(network.urls, [](const QUrl &u) {
        return u.host().contains(QStringLiteral("theaudiodb.com")) || u.host().contains(QStringLiteral("fanart.tv"));
    }));
}

// against Wikimedia itself, when asked for: SWIFTIFY_LIVE_WIKIMEDIA=1. an
// artist found by its YouTube channel, and one by name with a signature
void ArtistInfoTest::theLiveServicesAnswerAsExpected()
{
    if (!qEnvironmentVariableIsSet("SWIFTIFY_LIVE_WIKIMEDIA")) QSKIP("set SWIFTIFY_LIVE_WIKIMEDIA=1 to ask Wikimedia");
    QTemporaryDir directory;
    Settings settings(directory.filePath(QStringLiteral("swiftify.conf")));
    settings.setArtistInfo(true);
    QNetworkAccessManager network;
    ArtistInfo info(&settings, &network, directory.filePath(QStringLiteral("artist-info")));
    info.setLanguage(QStringLiteral("ja"));

    Artist channel;
    channel.id = QStringLiteral("UCvpredjG93ifbCP1Y77JyFA");
    channel.name = QStringLiteral("YOASOBI");
    QElapsedTimer timer;
    timer.start();
    info.lookUp(channel);
    QTRY_VERIFY_WITH_TIMEOUT(!info.isLoading(), 30'000);
    qInfo() << "by channel:" << timer.elapsed() << "ms" << info.wikidataUrl() << info.facts();
    QCOMPARE(info.wikidataUrl(), QUrl(QStringLiteral("https://www.wikidata.org/wiki/Q95688943")));
    QVERIFY(!info.summary().isEmpty());
    QCOMPARE(info.articleUrl().host(), QStringLiteral("ja.wikipedia.org"));

    Artist named;
    named.id = QStringLiteral("local:michael-jackson");
    named.name = QStringLiteral("Michael Jackson");
    timer.restart();
    info.lookUp(named);
    QTRY_VERIFY_WITH_TIMEOUT(!info.isLoading(), 30'000);
    qInfo() << "by name:" << timer.elapsed() << "ms" << info.wikidataUrl() << info.signatureUrl() << info.signatureCredit();
    QCOMPARE(info.wikidataUrl(), QUrl(QStringLiteral("https://www.wikidata.org/wiki/Q2831")));
    QVERIFY(ArtworkCache::isWikimediaHost(info.signatureUrl().host()));
    QVERIFY(!info.signatureCredit().isEmpty());

    // the second time comes from the disk
    info.clear();
    timer.restart();
    info.lookUp(named);
    QVERIFY(info.isFound());
    qInfo() << "from the cache:" << timer.elapsed() << "ms";
}

QTEST_MAIN(ArtistInfoTest)
#include "tst_artistinfo.moc"
