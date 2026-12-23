// SPDX-License-Identifier: GPL-3.0-or-later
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
}
