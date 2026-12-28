// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

@MainActor
final class ArtistInfoTests: XCTestCase {
    func testParserTimeFormattingAndCandidateSelection() {
        XCTAssertEqual(ArtistInfoParser.formatTime(["time": "+1994-00-00T00:00:00Z", "precision": 9]), "1994")
        XCTAssertEqual(ArtistInfoParser.formatTime(["time": "+1994-07-00T00:00:00Z", "precision": 10]), "1994")
        let full = ArtistInfoParser.formatTime(
            ["time": "+1994-07-15T00:00:00Z", "precision": 11],
            locale: Locale(identifier: "en_US")
        )
        XCTAssertTrue(full.contains("94"))
        XCTAssertEqual(ArtistInfoParser.formatTime(["time": "-0044-00-00T00:00:00Z", "precision": 9]), "")
        XCTAssertEqual(ArtistInfoParser.formatTime(["time": "invalid", "precision": 9]), "")

        // Dominant sitelink entity wins (12 >= 10 and 12 >= 3 * 2)
        let entities: [String: Any] = [
            "Q1": [
                "labels": ["en": ["value": "Oasis"]],
                "sitelinks": ["enwiki": [:], "frwiki": [:]],
            ],
            "Q2": [
                "labels": ["en": ["value": "Oasis"]],
                "sitelinks": Dictionary(uniqueKeysWithValues: (1...12).map { ("w\($0)", [:] as [String: Any]) }),
            ],
        ]
        XCTAssertEqual(ArtistInfoParser.chooseArtist(name: "Oasis", entities: entities), "Q2")

        // Ambiguous close candidates return nil
        let ambiguous: [String: Any] = [
            "Q1": [
                "labels": ["en": ["value": "Oasis"]],
                "sitelinks": Dictionary(uniqueKeysWithValues: (1...10).map { ("w\($0)", [:] as [String: Any]) }),
            ],
            "Q2": [
                "labels": ["en": ["value": "Oasis"]],
                "sitelinks": Dictionary(uniqueKeysWithValues: (1...12).map { ("w\($0)", [:] as [String: Any]) }),
            ],
        ]
        XCTAssertNil(ArtistInfoParser.chooseArtist(name: "Oasis", entities: ambiguous))
    }

    func testParserSanitizesHTMLAndValidatesWikimediaURLs() {
        XCTAssertEqual(ArtistInfoParser.stripHTML("<a href=\"https://x\">John &amp; Jane</a>", limit: 120), "John & Jane")

        // Non-Wikimedia host is rejected
        var rejectedFacts = ArtistFacts(item: "Q10", image: CommonsFile(name: "A.jpg"))
        let badCommons: [String: Any] = [
            "query": [
                "pages": [[
                    "title": "File:A.jpg",
                    "imageinfo": [[
                        "thumburl": "https://evil.example/a.jpg",
                        "descriptionurl": "https://commons.wikimedia.org/wiki/File:A.jpg",
                        "extmetadata": [:],
                    ]],
                ]],
            ],
        ]
        ArtistInfoParser.readCommons(badCommons, into: &rejectedFacts)
        XCTAssertNil(rejectedFacts.image.url)

        // Valid Wikimedia Commons reply is parsed and credited
        var goodFacts = ArtistFacts(item: "Q10", image: CommonsFile(name: "A.jpg"))
        let goodCommons: [String: Any] = [
            "query": [
                "pages": [[
                    "title": "File:A.jpg",
                    "imageinfo": [[
                        "thumburl": "https://upload.wikimedia.org/wikipedia/commons/thumb/a.jpg",
                        "descriptionurl": "https://commons.wikimedia.org/wiki/File:A.jpg",
                        "extmetadata": [
                            "Artist": ["value": "<span>Photo Author</span>"],
                            "LicenseShortName": ["value": "CC BY-SA 4.0"],
                        ],
                    ]],
                ]],
            ],
        ]
        ArtistInfoParser.readCommons(goodCommons, into: &goodFacts)
        XCTAssertEqual(goodFacts.image.url?.absoluteString, "https://upload.wikimedia.org/wikipedia/commons/thumb/a.jpg")
        XCTAssertEqual(goodFacts.image.credit, "Photo Author · CC BY-SA 4.0")
        XCTAssertEqual(goodFacts.image.page?.absoluteString, "https://commons.wikimedia.org/wiki/File:A.jpg")
    }

    func testLookUpRespectsSettingCachesAndClears() async {
        let dir = libraryTempDirectory()
        let settings = Settings(directory: dir)
        let cacheDir = dir.appendingPathComponent("artist-info-cache", isDirectory: true)
        let fetchCount = Counter()
        let mockFetch: ArtistInfo.Fetch = { url in
            fetchCount.add()
            let s = url.absoluteString
            if s.contains("list=search") {
                return Data("""
                {"query":{"search":[{"title":"Q100"}]}}
                """.utf8)
            }
            if s.contains("props=labels%7Caliases%7Csitelinks") || s.contains("props=labels|aliases|sitelinks") {
                return Data("""
                {"entities":{"Q100":{"labels":{"en":{"value":"Harbor Index"}},"sitelinks":{"enwiki":{}}}}}
                """.utf8)
            }
            if s.contains("props=claims") {
                return Data("""
                {"entities":{"Q100":{
                    "id":"Q100",
                    "descriptions":{"en":{"value":"Japanese indie band"}},
                    "sitelinks":{"enwiki":{"title":"Harbor Index"}},
                    "claims":{
                        "P740":[{"mainsnak":{"snaktype":"value","datavalue":{"value":{"id":"Q1490"}}}}],
                        "P136":[{"mainsnak":{"snaktype":"value","datavalue":{"value":{"id":"Q200"}}}}],
                        "P571":[{"mainsnak":{"snaktype":"value","datavalue":{"value":{"time":"+2020-00-00T00:00:00Z","precision":9}}}}],
                        "P856":[{"mainsnak":{"snaktype":"value","datavalue":{"value":"https://harborindex.example"}}}],
                        "P434":[{"mainsnak":{"snaktype":"value","datavalue":{"value":"11111111-2222-3333-4444-555555555555"}}}]
                    }
                }}}
                """.utf8)
            }
            if s.contains("props=labels") {
                return Data("""
                {"entities":{
                    "Q1490":{"labels":{"en":{"value":"Tokyo"}}},
                    "Q200":{"labels":{"en":{"value":"Indie Pop"}}}
                }}
                """.utf8)
            }
            if s.contains("wikipedia.org") {
                return Data("""
                {"type":"standard","extract":"Harbor Index is an indie band from Tokyo.","content_urls":{"desktop":{"page":"https://en.wikipedia.org/wiki/Harbor_Index"}}}
                """.utf8)
            }
            return Data("{}".utf8)
        }

        let info = ArtistInfo(settings: settings, cacheDirectory: cacheDir, fetch: mockFetch)
        let card = Card(kind: .artist, id: "UC" + String(repeating: "a", count: 22), title: "Harbor Index")

        // Disabled by default -> makes zero requests
        info.lookUp(card)
        await info.waitForLookup()
        XCTAssertEqual(fetchCount.value, 0)
        XCTAssertFalse(info.found)

        // Enable and look up
        settings.artistInfo = true
        info.lookUp(card)
        await info.waitForLookup()
        XCTAssertTrue(info.found)
        XCTAssertEqual(info.artistId, card.id)
        XCTAssertEqual(info.description, "Japanese indie band")
        XCTAssertTrue(info.facts.contains("2020"))
        XCTAssertTrue(info.facts.contains("Tokyo"))
        XCTAssertTrue(info.facts.contains("Indie Pop"))
        XCTAssertTrue(info.summary.contains("Tokyo"))
        XCTAssertEqual(info.articleUrl?.absoluteString, "https://en.wikipedia.org/wiki/Harbor_Index")
        XCTAssertEqual(info.website?.absoluteString, "https://harborindex.example")
        XCTAssertEqual(info.musicBrainzUrl?.absoluteString,
                       "https://musicbrainz.org/artist/11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(info.wikidataUrl?.absoluteString, "https://www.wikidata.org/wiki/Q100")
        let firstFetches = fetchCount.value
        XCTAssertGreaterThan(firstFetches, 0)

        // Second lookup hits disk cache (zero network calls)
        let again = ArtistInfo(settings: settings, cacheDirectory: cacheDir, fetch: mockFetch)
        again.lookUp(card)
        await again.waitForLookup()
        XCTAssertTrue(again.found)
        XCTAssertEqual(again.description, "Japanese indie band")
        XCTAssertEqual(fetchCount.value, firstFetches)

        again.clear()
        XCTAssertFalse(again.found)
        XCTAssertEqual(again.artistId, "")

        again.clearCache()
        again.lookUp(card)
        await again.waitForLookup()
        XCTAssertGreaterThan(fetchCount.value, firstFetches)
    }

    func testAudioDBAndFanartTVParsersAndHostAllowlist() {
        let adbReply: [String: Any] = [
            "artists": [
                [
                    "idArtist": "111222",
                    "strArtist": "Perfume Genius",
                    "strArtistAlternate": "",
                    "strMusicBrainzID": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
                    "strArtistLogo": "https://r2.TheAudioDB.com/images/media/artist/logo/wrong.png",
                ],
                [
                    "idArtist": "123456",
                    "strArtist": "Perfume",
                    "strArtistAlternate": "パフューム, Perfume JP",
                    "strMusicBrainzID": "DAB5A2E1-9C4B-4D46-B2B1-8C3B6C1FBE86",
                    "strArtistLogo": "https://r2.TheAudioDB.com/images/media/artist/logo/perfume.png?utm=1",
                ],
            ],
        ]
        let byName = ArtistInfoParser.readAudioDB(adbReply, requireStrictName: "ｐｅｒｆｕｍｅ")
        XCTAssertEqual(byName.logo.url?.absoluteString, "https://r2.theaudiodb.com/images/media/artist/logo/perfume.png")
        XCTAssertEqual(byName.logo.credit, "TheAudioDB")
        XCTAssertEqual(byName.logo.page?.absoluteString, "https://www.theaudiodb.com/artist/123456")
        XCTAssertEqual(byName.musicBrainzId, "dab5a2e1-9c4b-4d46-b2b1-8c3b6c1fbe86")

        let byAlt = ArtistInfoParser.readAudioDB(adbReply, requireStrictName: "パフューム")
        XCTAssertEqual(byAlt.logo.url?.absoluteString, "https://r2.theaudiodb.com/images/media/artist/logo/perfume.png")

        let unmatched = ArtistInfoParser.readAudioDB(adbReply, requireStrictName: "Perf")
        XCTAssertNil(unmatched.logo.url)
        XCTAssertEqual(unmatched.musicBrainzId, "")

        let nullReply = ArtistInfoParser.readAudioDB(["artists": NSNull()], requireStrictName: "Perfume")
        XCTAssertNil(nullReply.logo.url)

        let fanartReply: [String: Any] = [
            "hdmusiclogo": [
                ["url": "https://evil.example/fake.png", "likes": "999"],
                ["url": "https://ASSETS.FANART.TV/fanart/music/x/hdmusiclogo/low.png", "likes": "3"],
                ["url": "https://assets.fanart.tv/fanart/music/x/hdmusiclogo/high.png", "likes": "14"],
            ],
            "musiclogo": [
                ["url": "https://assets.fanart.tv/fanart/music/x/musiclogo/sd.png", "likes": "50"],
            ],
        ]
        let hd = ArtistInfoParser.readFanartTV(fanartReply, musicBrainzId: "dab5a2e1-9c4b-4d46-b2b1-8c3b6c1fbe86")
        XCTAssertEqual(hd.url?.absoluteString, "https://assets.fanart.tv/fanart/music/x/hdmusiclogo/high.png")
        XCTAssertEqual(hd.credit, "Fanart.tv")
        XCTAssertEqual(hd.page?.absoluteString, "https://fanart.tv/artist/dab5a2e1-9c4b-4d46-b2b1-8c3b6c1fbe86")

        let sd = ArtistInfoParser.readFanartTV(
            ["musiclogo": [["url": "https://assets.fanart.tv/fanart/music/x/musiclogo/sd.png", "likes": 4]]],
            musicBrainzId: "dab5a2e1-9c4b-4d46-b2b1-8c3b6c1fbe86"
        )
        XCTAssertEqual(sd.url?.absoluteString, "https://assets.fanart.tv/fanart/music/x/musiclogo/sd.png")

        XCTAssertTrue(ArtistInfoParser.isArtistLogoHost("r2.TheAudioDB.com"))
        XCTAssertTrue(ArtistInfoParser.isArtistLogoHost("ASSETS.FANART.TV"))
        XCTAssertTrue(ArtistInfoParser.isArtistLogoHost("upload.wikimedia.org"))
        XCTAssertFalse(ArtistInfoParser.isArtistLogoHost("evil.example"))

        var facts = ArtistFacts(logo: byName.logo)
        facts = facts.validated()
        XCTAssertEqual(facts.logo.url?.absoluteString, "https://r2.theaudiodb.com/images/media/artist/logo/perfume.png")
    }

    func testLogoContrastMonochromeTintAndAspectClassification() {
        func solidRGBA(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) -> [UInt8] {
            var buf = [UInt8](repeating: 0, count: width * height * 4)
            for p in 0 ..< (width * height) {
                buf[p * 4] = r
                buf[p * 4 + 1] = g
                buf[p * 4 + 2] = b
                buf[p * 4 + 3] = a
            }
            return buf
        }

        let darkSurface = ColorValue(0xff12_1212)
        let lightSurface = ColorValue(0xfffa_fafa)

        let white = solidRGBA(width: 60, height: 20, r: 255, g: 255, b: 255)
        let black = solidRGBA(width: 60, height: 20, r: 0, g: 0, b: 0)
        let gold = solidRGBA(width: 60, height: 20, r: 255, g: 210, b: 0)
        let darkRed = solidRGBA(width: 60, height: 20, r: 90, g: 8, b: 8)
        let portrait = solidRGBA(width: 20, height: 40, r: 255, g: 255, b: 255)
        let hairline = solidRGBA(width: 130, height: 10, r: 255, g: 255, b: 255)
        let faint = solidRGBA(width: 60, height: 20, r: 255, g: 255, b: 255, a: 30)

        XCTAssertEqual(ArtistInfoParser.classifyLogo(rgba: white, width: 60, height: 20, against: darkSurface), .native)
        XCTAssertEqual(ArtistInfoParser.classifyLogo(rgba: black, width: 60, height: 20, against: darkSurface), .monochromeTint)
        XCTAssertEqual(ArtistInfoParser.classifyLogo(rgba: white, width: 60, height: 20, against: lightSurface), .monochromeTint)
        XCTAssertEqual(ArtistInfoParser.classifyLogo(rgba: black, width: 60, height: 20, against: lightSurface), .native)
        XCTAssertEqual(ArtistInfoParser.classifyLogo(rgba: gold, width: 60, height: 20, against: darkSurface), .native)
        XCTAssertEqual(ArtistInfoParser.classifyLogo(rgba: darkRed, width: 60, height: 20, against: darkSurface), .fallback)
        XCTAssertEqual(ArtistInfoParser.classifyLogo(rgba: portrait, width: 20, height: 40, against: darkSurface), .fallback)
        XCTAssertEqual(ArtistInfoParser.classifyLogo(rgba: hairline, width: 130, height: 10, against: darkSurface), .fallback)
        XCTAssertEqual(ArtistInfoParser.classifyLogo(rgba: faint, width: 60, height: 20, against: darkSurface), .fallback)
    }

    func testMultiSourceLogoPriorityPrivacyAndSettings() async {
        let dir = libraryTempDirectory()
        let settings = Settings(directory: dir)
        XCTAssertTrue(settings.artistLogos)
        XCTAssertEqual(settings.fanartTvApiKey, "")
        settings.artistInfo = true
        let cacheDir = dir.appendingPathComponent("artist-info-priority", isDirectory: true)

        final class MockState: @unchecked Sendable {
            private let lock = NSLock()
            var wikidataFound = true
            var adbJSON = "{}"
            var fanartJSON = "{}"
            var requestedHosts: [String] = []
            func record(_ url: URL) -> (Bool, String, String) {
                lock.withLock {
                    requestedHosts.append(url.host?.lowercased() ?? "")
                    return (wikidataFound, adbJSON, fanartJSON)
                }
            }
            func configure(wikidata: Bool, adb: String, fanart: String) {
                lock.withLock {
                    wikidataFound = wikidata
                    adbJSON = adb
                    fanartJSON = fanart
                    requestedHosts.removeAll()
                }
            }
            func hosts() -> [String] { lock.withLock { requestedHosts } }
        }

        let state = MockState()
        let mockFetch: ArtistInfo.Fetch = { url in
            let (wikidataFound, adbJSON, fanartJSON) = state.record(url)
            let s = url.absoluteString
            if s.contains("wikidata.org") && s.contains("list=search") {
                return Data((wikidataFound ? #"{"query":{"search":[{"title":"Q100"}]}}"# : #"{"query":{"search":[]}}"#).utf8)
            }
            if s.contains("wikidata.org") && s.contains("props=claims") {
                return Data("""
                {"entities":{"Q100":{
                    "id":"Q100",
                    "claims":{
                        "P434":[{"mainsnak":{"snaktype":"value","datavalue":{"value":"11111111-2222-3333-4444-555555555555"}}}],
                        "P154":[{"mainsnak":{"snaktype":"value","datavalue":{"value":"Commons_Logo.svg"}}}]
                    }
                }}}
                """.utf8)
            }
            if s.contains("commons.wikimedia.org") {
                return Data("""
                {"query":{"pages":[{"title":"File:Commons Logo.svg","imageinfo":[{
                    "thumburl":"https://thumb.wikimedia.org/wikipedia/commons/thumb/c/c0/Commons_Logo.svg/640px-Commons_Logo.svg.png",
                    "descriptionurl":"https://commons.wikimedia.org/wiki/File:Commons_Logo.svg",
                    "extmetadata":{}
                }]}]}}
                """.utf8)
            }
            if s.contains("theaudiodb.com") {
                return Data(adbJSON.utf8)
            }
            if s.contains("fanart.tv") {
                return Data(fanartJSON.utf8)
            }
            return Data("{}".utf8)
        }

        let info = ArtistInfo(settings: settings, cacheDirectory: cacheDir, fetch: mockFetch)
        let card = Card(kind: .artist, id: "UC" + String(repeating: "b", count: 22), title: "Harbor Index")

        // 1. TheAudioDB wins over Commons; blank API key makes zero Fanart.tv calls
        state.configure(
            wikidata: true,
            adb: #"{"artists":[{"idArtist":"55","strArtist":"Harbor Index","strArtistLogo":"https://r2.TheAudioDB.com/images/media/artist/logo/adb.png"}]}"#,
            fanart: "{}"
        )
        info.lookUp(card)
        await info.waitForLookup()
        XCTAssertEqual(info.logoUrl?.absoluteString, "https://r2.theaudiodb.com/images/media/artist/logo/adb.png")
        XCTAssertFalse(state.hosts().contains("webservice.fanart.tv"))

        // 2. When TheAudioDB misses and fanartTvApiKey is set, Fanart.tv wins over Commons
        info.clearCache()
        info.clear()
        settings.fanartTvApiKey = "test-fanart-key"
        state.configure(
            wikidata: true,
            adb: #"{"artists":null}"#,
            fanart: #"{"hdmusiclogo":[{"url":"https://assets.fanart.tv/fanart/music/x/hdmusiclogo/hi.png","likes":"8"}]}"#
        )
        info.lookUp(card)
        await info.waitForLookup()
        XCTAssertEqual(info.logoUrl?.absoluteString, "https://assets.fanart.tv/fanart/music/x/hdmusiclogo/hi.png")

        // 3. When TheAudioDB misses and fanartTvApiKey is blank, Wikimedia Commons P154 fallback wins
        info.clearCache()
        info.clear()
        settings.fanartTvApiKey = ""
        state.configure(wikidata: true, adb: #"{"artists":null}"#, fanart: "{}")
        info.lookUp(card)
        await info.waitForLookup()
        XCTAssertEqual(info.logoUrl?.absoluteString,
                       "https://thumb.wikimedia.org/wikipedia/commons/thumb/c/c0/Commons_Logo.svg/640px-Commons_Logo.svg.png")
        XCTAssertFalse(state.hosts().contains("webservice.fanart.tv"))

        // 4. Wikidata miss still resolves logo + MBID from TheAudioDB strict name match
        info.clearCache()
        info.clear()
        state.configure(
            wikidata: false,
            adb: #"{"artists":[{"idArtist":"77","strArtist":"Harbor Index","strMusicBrainzID":"11111111-2222-3333-4444-555555555555","strArtistLogo":"https://r2.theaudiodb.com/images/media/artist/logo/name-only.png"}]}"#,
            fanart: "{}"
        )
        info.lookUp(card)
        await info.waitForLookup()
        XCTAssertFalse(info.found)
        XCTAssertTrue(info.hasLogo)
        XCTAssertEqual(info.logoUrl?.absoluteString, "https://r2.theaudiodb.com/images/media/artist/logo/name-only.png")
        XCTAssertEqual(info.musicBrainzUrl?.absoluteString,
                       "https://musicbrainz.org/artist/11111111-2222-3333-4444-555555555555")

        // 5. Turning artistLogos OFF hides logo and avoids TheAudioDB/Fanart.tv requests
        settings.artistLogos = false
        XCTAssertFalse(info.hasLogo)
        XCTAssertNil(info.logoUrl)
        info.clearCache()
        info.clear()
        state.configure(wikidata: false, adb: #"{"artists":null}"#, fanart: "{}")
        info.lookUp(card)
        await info.waitForLookup()
        XCTAssertFalse(state.hosts().contains("www.theaudiodb.com"))
        XCTAssertFalse(state.hosts().contains("webservice.fanart.tv"))
    }
}
