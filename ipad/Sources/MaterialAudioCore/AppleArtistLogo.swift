// SPDX-License-Identifier: GPL-3.0-only
// The wordmark Apple Music shows on an artist's page.
//
// Modified 2026-12-29 from MusicBeatSP, https://github.com/Kdroidwin/MusicBeatSP
// revision cad0f8ce503b194fe64426c7b28bc84e91f1e8d7, GPL-3.0-only:
// app/src/main/java/com/music/bitchord/data/canvas/AppleArtistLogo.kt,
// app/src/main/java/com/music/bitchord/data/canvas/AppleArtistArt.kt and
// app/src/main/java/com/music/bitchord/data/AppleCatalogue.kt.
// Copyright (C) Kdroidwin and the MusicBeatSP contributors.
// Changed: rewritten in Swift; only the public search and the public artist
// page are read, so no token of Apple's web player is taken or sent; an artist
// is also known by the name in its address, which is the one in Japanese where
// the search answers in Latin letters; of several with one name the one that
// shares most songs with the page is meant.
// (src/library/AppleArtistLogo.cpp)
import Foundation

public enum AppleArtistLogo {
    static let targetWidth = 1000
    private static let candidateLimit = 6

    /// A name as both services mean it: case, width, accents and punctuation
    /// are not what makes two names different, and a `$` stands for an S.
    /// The marks that make another kana of one are kept.
    public static func matchKey(_ name: String) -> String {
        let decomposed = name.precomposedStringWithCompatibilityMapping.lowercased()
            .replacingOccurrences(of: "$", with: "s").decomposedStringWithCanonicalMapping
        var kept = String.UnicodeScalarView()
        for scalar in decomposed.unicodeScalars {
            if scalar.value == 0x3099 || scalar.value == 0x309A {
                kept.append(scalar)
                continue
            }
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber:
                kept.append(scalar)
            default:
                break
            }
        }
        return String(kept).precomposedStringWithCanonicalMapping
    }

    /// A title without what one of the services adds to it. One too short to
    /// prove anything is none.
    static func titleKey(_ title: String) -> String? {
        var text = title.precomposedStringWithCompatibilityMapping
        for opening in ["(", "[", "【", " - ", " feat."] {
            if let range = text.range(of: opening, options: .caseInsensitive), range.lowerBound > text.startIndex {
                text = String(text[..<range.lowerBound])
            }
        }
        let key = matchKey(text)
        let wide = key.unicodeScalars.contains { $0.value >= 0x3040 }
        return key.unicodeScalars.count >= (wide ? 2 : 4) ? key : nil
    }

    /// Where to look, the likeliest first: a name in Japanese is sold in Japan.
    static func storefronts(name: String, language: String) -> [String] {
        let japanese = language == "ja" || name.unicodeScalars.contains { (0x3040 ... 0x30FF).contains($0.value) }
        return japanese ? ["jp", "us"] : ["us", "jp"]
    }

    static func searchURL(name: String, storefront: String) -> URL? {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: name), URLQueryItem(name: "country", value: storefront),
            URLQueryItem(name: "entity", value: "musicArtist"), URLQueryItem(name: "limit", value: "10"),
        ]
        return components?.url
    }

    static func songsURL(artists: [Int64], storefront: String) -> URL? {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")
        components?.queryItems = [
            URLQueryItem(name: "id", value: artists.map(String.init).joined(separator: ",")),
            URLQueryItem(name: "entity", value: "song"), URLQueryItem(name: "limit", value: "50"),
            URLQueryItem(name: "country", value: storefront),
        ]
        return components?.url
    }

    static func pageURL(artist: Int64, storefront: String) -> URL? {
        URL(string: "https://music.apple.com/\(storefront)/artist/\(artist)")
    }

    /// The artists of a search that have the name asked for.
    static func candidates(_ reply: [String: Any], name: String) -> [Int64] {
        let wanted = matchKey(name)
        guard !wanted.isEmpty else { return [] }
        var found: [Int64] = []
        for row in reply["results"] as? [[String: Any]] ?? [] {
            guard let id = (row["artistId"] as? NSNumber)?.int64Value, id > 0, !found.contains(id) else { continue }
            // …/jp/artist/サカナクション/252312257, where artistName is "sakanaction"
            let parts = URL(string: row["artistLinkUrl"] as? String ?? "")?.pathComponents ?? []
            let slug = parts.firstIndex(of: "artist").flatMap { $0 + 2 < parts.count ? parts[$0 + 1] : nil } ?? ""
            if matchKey(row["artistName"] as? String ?? "") == wanted || matchKey(slug) == wanted { found.append(id) }
        }
        return Array(found.prefix(candidateLimit))
    }

    /// Of several with one name, the one with most of the songs. None if none
    /// has any, or two have as many.
    static func artist(_ reply: [String: Any], among artists: [Int64], titles: [String]) -> Int64? {
        let wanted = Set(titles.compactMap(titleKey))
        guard !wanted.isEmpty else { return nil }
        var shared: [Int64: Set<String>] = [:]
        for row in reply["results"] as? [[String: Any]] ?? [] {
            guard let id = (row["artistId"] as? NSNumber)?.int64Value, artists.contains(id) else { continue }
            for field in ["trackName", "collectionName"] {
                if let key = titleKey(row[field] as? String ?? ""), wanted.contains(key) { shared[id, default: []].insert(key) }
            }
        }
        let ranked = shared.sorted { $0.value.count > $1.value.count }
        guard let best = ranked.first, ranked.count < 2 || best.value.count > ranked[1].value.count else { return nil }
        return best.key
    }

    /// The wordmark in an artist's page, which holds what it shows as JSON.
    static func logo(page: Data, artist: Int64, storefront: String) -> CommonsFile {
        let html = String(decoding: page, as: UTF8.self)
        guard let mark = html.range(of: "id=\"serialized-server-data\""),
              let start = html.range(of: ">", range: mark.upperBound ..< html.endIndex),
              let end = html.range(of: "</script>", range: start.upperBound ..< html.endIndex),
              let json = try? JSONSerialization.jsonObject(with: Data(html[start.upperBound ..< end.lowerBound].utf8)),
              let header = header(json, artist: String(artist), depth: 0),
              let logo = header["artistLogo"] as? [String: Any], let picture = logo["dictionary"] as? [String: Any],
              let template = picture["url"] as? String,
              let width = (picture["width"] as? NSNumber)?.doubleValue, width >= 1,
              let height = (picture["height"] as? NSNumber)?.doubleValue, height >= 1 else { return CommonsFile() }
        let wide = min(targetWidth, Int(width))
        let crop = (logo["cropStyle"] as? String).flatMap { $0.allSatisfy { $0.isASCII && $0.isLetter } ? $0 : nil } ?? "bb"
        let address = template.replacingOccurrences(of: "{w}", with: String(wide))
            .replacingOccurrences(of: "{h}", with: String(max(1, Int((Double(wide) * height / width).rounded()))))
            .replacingOccurrences(of: "{c}", with: crop).replacingOccurrences(of: "{f}", with: "png")
        guard let url = ArtistInfoParser.logoURL(address), let host = url.host, isImageHost(host) else { return CommonsFile() }
        return CommonsFile(url: url, page: pageURL(artist: artist, storefront: storefront), credit: "Apple Music")
    }

    public static func isImageHost(_ host: String) -> Bool {
        host.lowercased().hasSuffix(".mzstatic.com")
    }

    private static func header(_ node: Any, artist: String, depth: Int) -> [String: Any]? {
        guard depth < 12 else { return nil }
        if let object = node as? [String: Any] {
            if object["artistLogo"] != nil,
               let identifiers = (object["contentDescriptor"] as? [String: Any])?["identifiers"] as? [String: Any],
               let known = identifiers["storeAdamID"], "\(known)" == artist { return object }
            for value in object.values {
                if let found = header(value, artist: artist, depth: depth + 1) { return found }
            }
        } else if let list = node as? [Any] {
            for value in list {
                if let found = header(value, artist: artist, depth: depth + 1) { return found }
            }
        }
        return nil
    }
}
