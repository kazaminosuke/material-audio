// SPDX-License-Identifier: GPL-3.0-or-later
// Artist biography, logo and signature from Wikidata, Wikipedia and Commons (src/library/ArtistInfo.cpp).
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// A free picture from Wikimedia Commons and who to credit for it.
public struct CommonsFile: Codable, Hashable, Sendable {
    public var name: String
    public var url: URL?
    public var page: URL?
    public var credit: String

    public init(name: String = "", url: URL? = nil, page: URL? = nil, credit: String = "") {
        self.name = name
        self.url = url
        self.page = page
        self.credit = credit
    }
}

/// What Wikidata and Wikipedia say about an artist.
public struct ArtistFacts: Codable, Hashable, Sendable {
    public var item: String
    public var description: String
    public var summary: String
    public var article: URL?
    public var born: String
    public var died: String
    public var group: Bool
    public var origin: String
    public var genres: [String]
    public var website: URL?
    public var musicBrainzId: String
    public var signature: CommonsFile
    public var logo: CommonsFile
    public var image: CommonsFile

    public init(item: String = "", description: String = "", summary: String = "", article: URL? = nil,
                born: String = "", died: String = "", group: Bool = false, origin: String = "",
                genres: [String] = [], website: URL? = nil, musicBrainzId: String = "",
                signature: CommonsFile = CommonsFile(), logo: CommonsFile = CommonsFile(),
                image: CommonsFile = CommonsFile()) {
        self.item = item
        self.description = description
        self.summary = summary
        self.article = article
        self.born = born
        self.died = died
        self.group = group
        self.origin = origin
        self.genres = genres
        self.website = website
        self.musicBrainzId = musicBrainzId
        self.signature = signature
        self.logo = logo
        self.image = image
    }

    public func validated() -> ArtistFacts {
        guard item.isEmpty || ArtistInfoParser.isItemID(item) else { return ArtistFacts() }
        var out = ArtistFacts()
        out.item = item
        out.description = String(description.prefix(400))
        out.summary = String(summary.prefix(ArtistInfoParser.summaryLimit))
        out.article = article.flatMap { ArtistInfoParser.pageURL($0.absoluteString, host: "wikipedia.org") }
        out.born = String(born.prefix(60))
        out.died = String(died.prefix(60))
        out.group = group
        out.origin = String(origin.prefix(120))
        out.genres = Array(genres.prefix(3)).map { String($0.prefix(60)) }
        if let site = website, site.scheme == "https" || site.scheme == "http" { out.website = site }
        if ArtistInfoParser.isMusicBrainzID(musicBrainzId) { out.musicBrainzId = musicBrainzId }
        out.signature = sanitizeFile(signature)
        out.logo = sanitizeFile(logo)
        out.image = sanitizeFile(image)
        return out
    }

    private func sanitizeFile(_ file: CommonsFile) -> CommonsFile {
        CommonsFile(
            name: file.name,
            url: file.url.flatMap { ArtistInfoParser.commonsURL($0.absoluteString) },
            page: file.page.flatMap { ArtistInfoParser.pageURL($0.absoluteString, host: "wikimedia.org") },
            credit: String(file.credit.prefix(ArtistInfoParser.creditLimit))
        )
    }
}

/// Pure parsing, disambiguation and validation helpers matching `swiftify::artistinfo`.
public enum ArtistInfoParser {
    public static let summaryLimit = 2_400
    public static let creditLimit = 240

    public static func isItemID(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        guard bytes.count >= 2 && bytes.count <= 13, bytes[0] == UInt8(ascii: "Q"),
              bytes[1] >= UInt8(ascii: "1") && bytes[1] <= UInt8(ascii: "9") else { return false }
        return bytes.dropFirst(2).allSatisfy { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }
    }

    public static func isMusicBrainzID(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        guard bytes.count == 36 else { return false }
        for (i, b) in bytes.enumerated() {
            if i == 8 || i == 13 || i == 18 || i == 23 {
                guard b == UInt8(ascii: "-") else { return false }
            } else {
                guard (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9"))
                        || (b >= UInt8(ascii: "a") && b <= UInt8(ascii: "f")) else { return false }
            }
        }
        return true
    }

    public static func isYouTubeChannelID(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        guard bytes.count == 24, id.hasPrefix("UC") else { return false }
        return bytes.dropFirst(2).allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A)
                || (b >= 0x61 && b <= 0x7A) || b == 0x2D || b == 0x5F
        }
    }

    public static func isWikimediaHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "wikimedia.org" || lower.hasSuffix(".wikimedia.org")
    }

    public static func commonsURL(_ text: String) -> URL? {
        guard var components = URLComponents(string: text),
              components.scheme == "https",
              let host = components.host, isWikimediaHost(host) else { return nil }
        components.query = nil
        components.fragment = nil
        return components.url
    }

    public static func pageURL(_ text: String, host expectedHost: String) -> URL? {
        guard let url = URL(string: text),
              url.scheme == "https",
              let host = url.host?.lowercased(),
              host == expectedHost || host.hasSuffix("." + expectedHost) else { return nil }
        return url
    }

    /// `"+1983-05-04T00:00:00Z"` at Wikidata's precision: a year, else the formatted date.
    public static func formatTime(_ value: [String: Any], locale: Locale = Strings.locale) -> String {
        guard let raw = value["time"] as? String, raw.hasPrefix("+") else { return "" }
        let precision = (value["precision"] as? NSNumber)?.intValue ?? 0
        let parts = raw.dropFirst().prefix(10).split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2 else { return "" }
        if precision >= 11 {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
            if month >= 1 && month <= 12 && day >= 1 && day <= 31,
               let date = cal.date(from: DateComponents(year: year, month: month, day: day)) {
                let c = cal.dateComponents([.year, .month, .day], from: date)
                if c.year == year && c.month == month && c.day == day {
                    let fmt = DateFormatter()
                    fmt.calendar = cal
                    fmt.timeZone = cal.timeZone
                    fmt.locale = locale
                    fmt.dateStyle = .short
                    fmt.timeStyle = .none
                    return fmt.string(from: date)
                }
            }
        }
        return precision >= 9 ? String(year) : ""
    }

    /// Selects the single artist matching `name` by label or alias, or the dominant one
    /// with at least 10 Wikipedia sitelinks and 3x as many as the runner-up.
    public static func chooseArtist(name: String, entities: [String: Any]) -> String? {
        let wanted = foldName(name)
        guard !wanted.isEmpty else { return nil }
        var candidates: [(id: String, sitelinks: Int)] = []
        for (id, rawEntity) in entities {
            guard isItemID(id), let entity = rawEntity as? [String: Any] else { continue }
            var matched = false
            if let labels = entity["labels"] as? [String: Any] {
                for rawEntry in labels.values {
                    if let entry = rawEntry as? [String: Any], let val = entry["value"] as? String,
                       foldName(val) == wanted {
                        matched = true
                        break
                    }
                }
            }
            if !matched, let aliases = entity["aliases"] as? [String: Any] {
                outer: for rawList in aliases.values {
                    guard let list = rawList as? [[String: Any]] else { continue }
                    for entry in list {
                        if let val = entry["value"] as? String, foldName(val) == wanted {
                            matched = true
                            break outer
                        }
                    }
                }
            }
            guard matched else { continue }
            let count = (entity["sitelinks"] as? [String: Any])?.count ?? 0
            candidates.append((id: id, sitelinks: count))
        }
        if candidates.count == 1 { return candidates[0].id }
        candidates.sort { $0.sitelinks > $1.sitelinks }
        if candidates.count > 1 && candidates[0].sitelinks >= 10 && candidates[0].sitelinks >= 3 * candidates[1].sitelinks {
            return candidates[0].id
        }
        return nil
    }

    public static func readEntity(
        _ entity: [String: Any],
        labels: [String: Any],
        language: String,
        locale: Locale = Strings.locale
    ) -> ArtistFacts {
        guard let id = entity["id"] as? String, isItemID(id) else { return ArtistFacts() }
        var facts = ArtistFacts(item: id)
        if let descriptions = entity["descriptions"] as? [String: Any] {
            let wanted = (descriptions[language] as? [String: Any])?["value"] as? String ?? ""
            let fallback = (descriptions["en"] as? [String: Any])?["value"] as? String ?? ""
            facts.description = String((wanted.isEmpty ? fallback : wanted).prefix(400))
        }
        let claims = entity["claims"] as? [String: Any] ?? [:]
        let birth = firstValue(claims, "P569") as? [String: Any]
        facts.group = birth == nil || birth?.isEmpty == true
        let bornVal = (facts.group ? firstValue(claims, "P571") : firstValue(claims, "P569")) as? [String: Any] ?? [:]
        let diedVal = firstValue(claims, facts.group ? "P576" : "P570") as? [String: Any] ?? [:]
        facts.born = formatTime(bornVal, locale: locale)
        facts.died = formatTime(diedVal, locale: locale)

        for property in ["P740", "P19", "P495", "P27"] {
            if let place = itemValues(claims, property, limit: 1).first {
                let name = entityLabel(labels, item: place, language: language)
                if !name.isEmpty {
                    facts.origin = String(name.prefix(120))
                    break
                }
            }
        }
        for genreID in itemValues(claims, "P136", limit: 3) {
            let name = entityLabel(labels, item: genreID, language: language)
            if !name.isEmpty { facts.genres.append(String(name.prefix(60))) }
        }
        if let rawSite = firstValue(claims, "P856") as? String,
           let site = URL(string: rawSite), site.scheme == "https" || site.scheme == "http" {
            facts.website = site
        }
        if let mbid = firstValue(claims, "P434") as? String, isMusicBrainzID(mbid) {
            facts.musicBrainzId = mbid
        }
        facts.signature.name = firstValue(claims, "P109") as? String ?? ""
        facts.logo.name = firstValue(claims, "P154") as? String ?? ""
        facts.image.name = firstValue(claims, "P18") as? String ?? ""
        return facts
    }

    public static func readCommons(_ reply: [String: Any], into facts: inout ArtistFacts) {
        let pages = ((reply["query"] as? [String: Any])?["pages"] as? [[String: Any]]) ?? []
        func normalizedTitle(_ name: String) -> String {
            "File:" + name.replacingOccurrences(of: "_", with: " ")
        }
        for page in pages {
            let title = page["title"] as? String ?? ""
            guard let info = (page["imageinfo"] as? [[String: Any]])?.first else { continue }
            let metadata = info["extmetadata"] as? [String: Any] ?? [:]
            let rawAuthor = (metadata["Artist"] as? [String: Any])?["value"] as? String ?? ""
            let rawLicense = (metadata["LicenseShortName"] as? [String: Any])?["value"] as? String ?? ""
            let author = stripHTML(rawAuthor, limit: 120)
            let license = stripHTML(rawLicense, limit: 80)
            let url = commonsURL(info["thumburl"] as? String ?? "")
            let pageLink = pageURL(info["descriptionurl"] as? String ?? "", host: "wikimedia.org")
            let credit = String([author, license].filter { !$0.isEmpty }.joined(separator: " · ").prefix(creditLimit))

            if !facts.signature.name.isEmpty && normalizedTitle(facts.signature.name) == title {
                facts.signature.url = url; facts.signature.page = pageLink; facts.signature.credit = credit
            }
            if !facts.logo.name.isEmpty && normalizedTitle(facts.logo.name) == title {
                facts.logo.url = url; facts.logo.page = pageLink; facts.logo.credit = credit
            }
            if !facts.image.name.isEmpty && normalizedTitle(facts.image.name) == title {
                facts.image.url = url; facts.image.page = pageLink; facts.image.credit = credit
            }
        }
        if facts.signature.url == nil { facts.signature = CommonsFile() }
        if facts.logo.url == nil { facts.logo = CommonsFile() }
        if facts.image.url == nil { facts.image = CommonsFile() }
    }

    /// Strips HTML tags and common entities safely without platform-specific attributed strings.
    public static func stripHTML(_ html: String, limit: Int) -> String {
        var out = ""
        var inTag = false
        for char in html {
            if char == "<" { inTag = true; continue }
            if char == ">" { inTag = false; out.append(" "); continue }
            if !inTag { out.append(char) }
        }
        let decoded = decodeEntities(out)
        return String(TextMatch.collapseWhitespace(decoded).prefix(limit))
    }

    static func firstValue(_ claims: [String: Any], _ property: String) -> Any? {
        guard let list = claims[property] as? [[String: Any]] else { return nil }
        for statement in list {
            if statement["rank"] as? String == "deprecated" { continue }
            guard let snak = statement["mainsnak"] as? [String: Any],
                  snak["snaktype"] as? String == "value",
                  let datavalue = snak["datavalue"] as? [String: Any] else { continue }
            return datavalue["value"]
        }
        return nil
    }

    static func itemValues(_ claims: [String: Any], _ property: String, limit: Int) -> [String] {
        guard let list = claims[property] as? [[String: Any]] else { return [] }
        var items: [String] = []
        for statement in list {
            if statement["rank"] as? String == "deprecated" { continue }
            guard let snak = statement["mainsnak"] as? [String: Any],
                  let datavalue = snak["datavalue"] as? [String: Any],
                  let value = datavalue["value"] as? [String: Any],
                  let id = value["id"] as? String, !id.isEmpty else { continue }
            if !items.contains(id) { items.append(id) }
            if items.count >= limit { break }
        }
        return items
    }

    private static func entityLabel(_ labels: [String: Any], item: String, language: String) -> String {
        guard let obj = labels[item] as? [String: Any],
              let map = obj["labels"] as? [String: Any] else { return "" }
        let wanted = (map[language] as? [String: Any])?["value"] as? String ?? ""
        if !wanted.isEmpty { return wanted }
        return (map["en"] as? [String: Any])?["value"] as? String ?? ""
    }

    private static func foldName(_ text: String) -> String {
        TextMatch.collapseWhitespace(text.precomposedStringWithCompatibilityMapping.lowercased())
    }

    private static func decodeEntities(_ text: String) -> String {
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "&", let semi = text[index...].firstIndex(of: ";"),
               text.distance(from: index, to: semi) <= 12 {
                let entity = String(text[text.index(after: index) ..< semi])
                if let replacement = decodeEntity(entity) {
                    result += replacement
                    index = text.index(after: semi)
                    continue
                }
            }
            result.append(text[index])
            index = text.index(after: index)
        }
        return result
    }

    private static func decodeEntity(_ entity: String) -> String? {
        switch entity {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return " "
        default:
            if entity.hasPrefix("#x") || entity.hasPrefix("#X"),
               let code = UInt32(entity.dropFirst(2), radix: 16), let scalar = Unicode.Scalar(code) {
                return String(scalar)
            }
            if entity.hasPrefix("#"),
               let code = UInt32(entity.dropFirst(1)), let scalar = Unicode.Scalar(code) {
                return String(scalar)
            }
            return nil
        }
    }
}

/// The artist page's About section, from Wikidata, Wikipedia and Commons
/// (matches `src/library/ArtistInfo.h` members by name).
@MainActor
@Observable
public final class ArtistInfo {
    public typealias Fetch = @Sendable (URL) async throws -> Data

    private nonisolated static let maxReplyBytes = 4 * 1024 * 1024
    private static let foundLifetimeSeconds: TimeInterval = 30 * 24 * 60 * 60
    private static let missedLifetimeSeconds: TimeInterval = 7 * 24 * 60 * 60
    private nonisolated static let userAgent = "Swiftify/iPad (https://github.com/swiftify-org/swiftify) MaterialAudio"

    public private(set) var loading = false
    public var found: Bool { !storedFacts.item.isEmpty }
    public private(set) var artistId = ""
    public var description: String { storedFacts.description }
    public var summary: String { storedFacts.summary }
    public var articleUrl: URL? { storedFacts.article }
    public var facts: String {
        var parts: [String] = []
        if !storedFacts.born.isEmpty {
            parts.append(storedFacts.group ? tr("Formed %1", storedFacts.born) : tr("Born %1", storedFacts.born))
        }
        if !storedFacts.died.isEmpty {
            parts.append(storedFacts.group ? tr("Disbanded %1", storedFacts.died) : tr("Died %1", storedFacts.died))
        }
        if !storedFacts.origin.isEmpty { parts.append(storedFacts.origin) }
        if !storedFacts.genres.isEmpty {
            let separator = Strings.language == "ja" ? "、" : ", "
            parts.append(storedFacts.genres.joined(separator: separator))
        }
        return parts.joined(separator: "  •  ")
    }
    public var signatureUrl: URL? { storedFacts.signature.url }
    public var signatureCredit: String { storedFacts.signature.credit }
    public var signaturePage: URL? { storedFacts.signature.page }
    public var logoUrl: URL? { storedFacts.logo.url }
    public var logoCredit: String { storedFacts.logo.credit }
    public var logoPage: URL? { storedFacts.logo.page }
    public var imageUrl: URL? { storedFacts.image.url }
    public var imageCredit: String { storedFacts.image.credit }
    public var imagePage: URL? { storedFacts.image.page }
    public var website: URL? { storedFacts.website }
    public var musicBrainzUrl: URL? {
        storedFacts.musicBrainzId.isEmpty ? nil : URL(string: "https://musicbrainz.org/artist/" + storedFacts.musicBrainzId)
    }
    public var wikidataUrl: URL? {
        storedFacts.item.isEmpty ? nil : URL(string: "https://www.wikidata.org/wiki/" + storedFacts.item)
    }

    private var storedFacts = ArtistFacts()

    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let cacheDirectory: URL
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var languageOverride: String?
    @ObservationIgnored private var currentCard: Card?
    @ObservationIgnored private var lookupTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    private struct CacheRecord: Codable {
        var fetched: Int64
        var facts: ArtistFacts
    }

    public init(
        settings: Settings,
        cacheDirectory: URL,
        fetch: Fetch? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.settings = settings
        self.cacheDirectory = cacheDirectory
        self.fetch = fetch ?? { try await Self.defaultFetch($0) }
        self.now = now
    }

    deinit {
        lookupTask?.cancel()
    }

    public func setLanguage(_ language: String) {
        let trimmed = language.lowercased()
        let isCode = (2...3).contains(trimmed.utf8.count)
            && trimmed.utf8.allSatisfy { $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") }
        languageOverride = isCode ? trimmed : "en"
    }

    private var effectiveLanguage: String {
        if let languageOverride { return languageOverride }
        let chosen = settings.language.isEmpty ? Strings.language : settings.language
        let lower = chosen.lowercased()
        if (2...3).contains(lower.utf8.count),
           lower.utf8.allSatisfy({ $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") }) {
            return lower
        }
        return "en"
    }

    public func lookUp(_ card: Card) {
        if card.id == artistId && (loading || found) { return }
        lookupTask?.cancel()
        lookupTask = nil
        generation += 1
        currentCard = card
        artistId = card.id
        storedFacts = ArtistFacts()
        loading = false

        let name = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard settings.artistInfo, !card.id.isEmpty, !name.isEmpty else { return }

        let lang = effectiveLanguage
        if let known = cached(artistID: card.id, language: lang) {
            storedFacts = known
            return
        }
        let ticket = generation
        loading = true
        lookupTask = Task { [weak self, card, lang, ticket] in
            await self?.run(card: card, language: lang, ticket: ticket)
        }
    }

    public func refresh() {
        let card = currentCard
        lookupTask?.cancel()
        lookupTask = nil
        generation += 1
        currentCard = nil
        artistId = ""
        storedFacts = ArtistFacts()
        loading = false
        if let card { lookUp(card) }
    }

    public func clear() {
        lookupTask?.cancel()
        lookupTask = nil
        generation += 1
        currentCard = nil
        artistId = ""
        storedFacts = ArtistFacts()
        loading = false
    }

    public func clearCache() {
        try? FileManager.default.removeItem(at: cacheDirectory)
    }

    public func waitForLookup() async {
        await lookupTask?.value
    }

    public func cached(artistID: String, language: String) -> ArtistFacts? {
        let url = cachePath(artistID: artistID, language: language)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int, size <= 256 * 1024,
              let record = load(CacheRecord.self, from: url) else { return nil }
        let validated = record.facts.validated()
        let age = now().timeIntervalSince1970 - Double(record.fetched)
        let lifetime = validated.item.isEmpty ? Self.missedLifetimeSeconds : Self.foundLifetimeSeconds
        guard age >= 0 && age <= lifetime else { return nil }
        return validated
    }

    public func keep(artistID: String, language: String, facts: ArtistFacts) {
        let record = CacheRecord(fetched: Int64(now().timeIntervalSince1970), facts: facts.validated())
        try? save(record, to: cachePath(artistID: artistID, language: language))
    }

    private func cachePath(artistID: String, language: String) -> URL {
        let digest = SHA256.hash(data: Data("\(artistID)|\(language)".utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined().prefix(32)
        return cacheDirectory.appendingPathComponent("\(hex).json")
    }

    private func run(card: Card, language: String, ticket: Int) async {
        do {
            let item = try await resolve(card: card)
            try Task.checkCancellation()
            guard generation == ticket else { return }

            var facts = ArtistFacts()
            if let item, !item.isEmpty {
                let entityURL = Self.apiURL("https://www.wikidata.org/w/api.php", query: [
                    ("action", "wbgetentities"),
                    ("ids", item),
                    ("props", "claims|descriptions|sitelinks"),
                    ("languages", "\(language)|en"),
                    ("sitefilter", "\(language)wiki|enwiki"),
                    ("format", "json"),
                    ("formatversion", "2"),
                ])
                let entityReply = try await fetchJSON(entityURL)
                try Task.checkCancellation()
                guard generation == ticket else { return }

                let entity = ((entityReply["entities"] as? [String: Any])?[item] as? [String: Any]) ?? [:]
                let claims = entity["claims"] as? [String: Any] ?? [:]
                var referenced: [String] = []
                for property in ["P740", "P19", "P495", "P27"] {
                    referenced += ArtistInfoParser.itemValues(claims, property, limit: 1)
                }
                referenced += ArtistInfoParser.itemValues(claims, "P136", limit: 3)
                var seen = Set<String>()
                referenced = referenced.filter { seen.insert($0).inserted }

                var labels: [String: Any] = [:]
                if !referenced.isEmpty {
                    let labelsURL = Self.apiURL("https://www.wikidata.org/w/api.php", query: [
                        ("action", "wbgetentities"),
                        ("ids", referenced.joined(separator: "|")),
                        ("props", "labels"),
                        ("languages", "\(language)|en"),
                        ("format", "json"),
                        ("formatversion", "2"),
                    ])
                    labels = (try await fetchJSON(labelsURL))["entities"] as? [String: Any] ?? [:]
                    try Task.checkCancellation()
                    guard generation == ticket else { return }
                }

                facts = ArtistInfoParser.readEntity(entity, labels: labels, language: language)

                let sitelinks = entity["sitelinks"] as? [String: Any] ?? [:]
                var wiki = language
                var title = (sitelinks["\(language)wiki"] as? [String: Any])?["title"] as? String ?? ""
                if title.isEmpty {
                    wiki = "en"
                    title = (sitelinks["enwiki"] as? [String: Any])?["title"] as? String ?? ""
                }
                if !title.isEmpty, let summaryURL = Self.wikipediaSummaryURL(wiki: wiki, title: title) {
                    let page = try await fetchJSON(summaryURL)
                    try Task.checkCancellation()
                    guard generation == ticket else { return }
                    if page["type"] as? String == "standard" {
                        facts.summary = String((page["extract"] as? String ?? "").prefix(ArtistInfoParser.summaryLimit))
                        let desktop = ((page["content_urls"] as? [String: Any])?["desktop"] as? [String: Any])?["page"] as? String ?? ""
                        facts.article = ArtistInfoParser.pageURL(desktop, host: "wikipedia.org")
                    }
                }

                let files = [facts.signature, facts.logo, facts.image]
                    .map(\.name)
                    .filter { !$0.isEmpty }
                    .map { "File:" + $0 }
                if !files.isEmpty {
                    let commonsURL = Self.apiURL("https://commons.wikimedia.org/w/api.php", query: [
                        ("action", "query"),
                        ("titles", files.joined(separator: "|")),
                        ("prop", "imageinfo"),
                        ("iiprop", "url|extmetadata"),
                        ("iiurlwidth", "640"),
                        ("iiextmetadatafilter", "Artist|LicenseShortName"),
                        ("format", "json"),
                        ("formatversion", "2"),
                    ])
                    let reply = try await fetchJSON(commonsURL)
                    try Task.checkCancellation()
                    guard generation == ticket else { return }
                    ArtistInfoParser.readCommons(reply, into: &facts)
                } else {
                    ArtistInfoParser.readCommons([:], into: &facts)
                }
            }

            facts = facts.validated()
            keep(artistID: card.id, language: language, facts: facts)
            guard generation == ticket else { return }
            storedFacts = facts
            loading = false
        } catch is CancellationError {
            return
        } catch {
            guard generation == ticket else { return }
            storedFacts = ArtistFacts()
            loading = false
        }
    }

    private func resolve(card: Card) async throws -> String? {
        if ArtistInfoParser.isYouTubeChannelID(card.id) {
            let url = Self.apiURL("https://www.wikidata.org/w/api.php", query: [
                ("action", "query"),
                ("list", "search"),
                ("srsearch", "haswbstatement:P2397=" + card.id),
                ("srlimit", "2"),
                ("srinfo", ""),
                ("srprop", ""),
                ("format", "json"),
                ("formatversion", "2"),
            ])
            let reply = try await fetchJSON(url)
            let hits = ((reply["query"] as? [String: Any])?["search"] as? [[String: Any]]) ?? []
            if hits.count == 1, let id = hits[0]["title"] as? String, ArtistInfoParser.isItemID(id) {
                return id
            }
        }
        let cleanName = String(card.title.replacingOccurrences(of: "\"", with: "").prefix(120))
        let searchURL = Self.apiURL("https://www.wikidata.org/w/api.php", query: [
            ("action", "query"),
            ("list", "search"),
            ("srsearch", "\"\(cleanName)\" haswbstatement:P434|P1953"),
            ("srlimit", "8"),
            ("srinfo", ""),
            ("srprop", ""),
            ("format", "json"),
            ("formatversion", "2"),
        ])
        let searchReply = try await fetchJSON(searchURL)
        let hits = ((searchReply["query"] as? [String: Any])?["search"] as? [[String: Any]]) ?? []
        let ids = hits.compactMap { $0["title"] as? String }.filter(ArtistInfoParser.isItemID)
        guard !ids.isEmpty else { return nil }

        let entitiesURL = Self.apiURL("https://www.wikidata.org/w/api.php", query: [
            ("action", "wbgetentities"),
            ("ids", ids.joined(separator: "|")),
            ("props", "labels|aliases|sitelinks"),
            ("format", "json"),
            ("formatversion", "2"),
        ])
        let entitiesReply = try await fetchJSON(entitiesURL)
        let entities = entitiesReply["entities"] as? [String: Any] ?? [:]
        return ArtistInfoParser.chooseArtist(name: card.title, entities: entities)
    }

    private func fetchJSON(_ url: URL) async throws -> [String: Any] {
        let data = try await fetch(url)
        if data.isEmpty { return [:] }
        guard data.count <= Self.maxReplyBytes else { throw URLError(.dataLengthExceedsMaximum) }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    private static func apiURL(_ base: String, query: [(String, String)]) -> URL {
        var components = URLComponents(string: base)!
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components.url!
    }

    private static func wikipediaSummaryURL(wiki: String, title: String) -> URL? {
        let underscored = title.replacingOccurrences(of: " ", with: "_")
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        guard let encoded = underscored.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "https://\(wiki).wikipedia.org/api/rest_v1/page/summary/\(encoded)")
    }

    private nonisolated static func defaultFetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response): (Data, URLResponse)
        #if canImport(FoundationNetworking)
        final class DataTaskHolder: @unchecked Sendable {
            private let lock = NSLock()
            private var task: URLSessionDataTask?
            private var cancelled = false
            func set(_ task: URLSessionDataTask) {
                let shouldCancel = lock.withLock { () -> Bool in
                    self.task = task
                    return cancelled
                }
                if shouldCancel { task.cancel() }
            }
            func cancel() {
                let current = lock.withLock { () -> URLSessionDataTask? in
                    cancelled = true
                    return task
                }
                current?.cancel()
            }
        }
        let holder = DataTaskHolder()
        (data, response) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = URLSession.shared.dataTask(with: request) { body, resp, err in
                    if let err {
                        continuation.resume(throwing: err)
                    } else if let resp {
                        continuation.resume(returning: (body ?? Data(), resp))
                    } else {
                        continuation.resume(throwing: URLError(.badServerResponse))
                    }
                }
                holder.set(task)
                task.resume()
            }
        } onCancel: {
            holder.cancel()
        }
        #else
        (data, response) = try await URLSession.shared.data(for: request)
        #endif
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 { return Data() }
            guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        }
        guard data.count <= maxReplyBytes else { throw URLError(.dataLengthExceedsMaximum) }
        return data
    }
}
