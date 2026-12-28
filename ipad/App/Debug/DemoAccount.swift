// SPDX-License-Identifier: GPL-3.0-or-later
#if DEBUG
import UIKit

/// A made-up service for the demo library, so that the tests neither need nor
/// reach the network: with `signedIn` it has an account and pages to open,
/// without it cannot be reached.
final class DemoCatalog: CatalogService {
    private let signedIn: Bool
    private let covers: [String]

    static let longTitle = "とても長い題名のプレイリスト 夜明け前に聴きたい静かな曲と遠くの海を思い出す曲を集めたもの The Long Way Home (Deluxe Edition)"

    init(signedIn: Bool, folder: URL) {
        self.signedIn = signedIn
        covers = signedIn ? Self.draw(in: folder) : []
    }

    private func check() throws { if !signedIn { throw CatalogError.unreachable } }

    /// Pictures with light, dark and strong colours, for the text on them.
    private static func draw(in folder: URL) -> [String] {
        let colours: [(UIColor, UIColor)] = [
            (.systemIndigo, .black), (.white, .systemYellow), (.systemPink, .systemOrange), (.systemTeal, .systemBlue), (.black, .darkGray),
        ]
        return colours.enumerated().compactMap { number, pair in
            let picture = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 320)).pngData { context in
                pair.0.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 320, height: 320))
                pair.1.setFill()
                context.cgContext.fillEllipse(in: CGRect(x: 60 + number * 12, y: 80, width: 180, height: 180))
            }
            let file = folder.appendingPathComponent("cover\(number).png")
            return (try? picture.write(to: file)).map { file.path }
        }
    }

    private func cover(_ number: Int) -> String? { covers.isEmpty ? nil : covers[number % covers.count] }

    private func songs(_ range: ClosedRange<Int>, playlist: Bool = false) -> [Track] {
        range.map { number in
            Track(id: "demo-song-\(number)",
                  title: number % 7 == 2 ? "Such a very long title that no row on any page could ever show all of it, not even in landscape \(number)" : "配信の曲 \(number)",
                  artist: number % 7 == 3 ? "" : "配信のアーティスト \(number % 4 + 1)",
                  album: number % 3 == 0 ? "" : "配信のアルバム \(number % 5 + 1)",
                  albumID: "demo-album-\(number % 5 + 1)", artistID: "demo-artist-\(number % 4 + 1)",
                  durationMs: number % 11 == 4 ? 0 : 61_000 * (number % 9 + 1), artworkURL: number % 6 == 5 ? nil : cover(number),
                  source: .youtube("demo-song-\(number)"), isExplicit: number % 4 == 1, isPlayable: number % 9 != 6,
                  playlistItemID: playlist ? "item\(number)" : nil, liked: number % 3 == 0, saved: number % 2 == 0)
        }
    }

    private func cards(_ kind: Card.Kind, _ count: Int) -> [Card] {
        (1 ... count).map { number in
            switch kind {
            case .album:
                Card(kind: .album, id: "demo-album-\(number)", title: "配信のアルバム \(number)", detail: "配信のアーティスト \(number % 4 + 1)",
                     artworkURL: cover(number), releaseDate: "\(2010 + number)")
            case .artist:
                Card(kind: .artist, id: "demo-artist-\(number)", title: "配信のアーティスト \(number)", artworkURL: cover(number + 2))
            case .playlist:
                Card(kind: .playlist, id: number == 3 ? "demo-empty" : "demo-playlist-\(number)",
                     title: number == 2 ? Self.longTitle : number == 3 ? "空のプレイリスト" : "配信のプレイリスト \(number)", detail: "見本の利用者",
                     artworkURL: number == 3 ? nil : cover(number + 1), owned: number < 4, songCount: number == 3 ? 0 : 24)
            case .podcast:
                Card(kind: .podcast, id: "MPSPPLdemo\(number)",
                     title: "配信のポッドキャスト \(number)", detail: "配信のホスト \(number)",
                     artworkURL: cover(number + 3))
            }
        }
    }

    func home(continuation: String?) async throws -> HomePage {
        try check()
        return HomePage(shelves: [
            CatalogShelf(id: "songs", title: "おすすめ", items: songs(1 ... 12).map(CatalogItem.track)),
            CatalogShelf(id: "playlists", title: "プレイリスト", items: cards(.playlist, 6).map(CatalogItem.card)),
            CatalogShelf(id: "recent", title: "もう一度聴く", items: songs(13 ... 20).map(CatalogItem.track)),
            CatalogShelf(id: "artists", title: "アーティスト", items: cards(.artist, 8).map(CatalogItem.card)),
            CatalogShelf(id: "albums", title: "アルバム", items: cards(.album, 8).map(CatalogItem.card)),
        ])
    }

    func search(_ query: String) async throws -> SearchResults {
        try check()
        return SearchResults(tracks: songs(1 ... 20), albums: cards(.album, 9), artists: cards(.artist, 6), playlists: cards(.playlist, 6))
    }

    func moreSongs(_ query: String, continuation: String) async throws -> (tracks: [Track], continuation: String?) { ([], nil) }

    func page(_ route: CatalogRoute, continuation: String?) async throws -> CollectionPage {
        try check()
        switch route {
        case let .album(id):
            var page = CollectionPage(title: "配信のアルバム " + id.suffix(1), detail: "配信のアーティスト 2", artworkURL: cover(3), tracks: songs(1 ... 14))
            page.albumCategory = "album"
            page.albumYear = "2024"
            page.albumArtists = "配信のアーティスト 2"
            page.saved = true
            return page
        case let .artist(id):
            var page = CollectionPage(title: "配信のアーティスト " + id.suffix(1), artworkURL: cover(2), tracks: [])
            page.topSongs = songs(1 ... 5)
            page.videos = songs(21 ... 24)
            page.releases = cards(.album, 11)
            page.subscribed = false
            page.subscribers = "12.3万"
            page.songsPlaylistID = "demo-playlist-1"
            return page
        case let .playlist(id):
            let empty = id == "demo-empty"
            var page = CollectionPage(title: empty ? "空のプレイリスト" : Self.longTitle, detail: "見本の利用者",
                                      artworkURL: empty ? nil : cover(4), tracks: empty ? [] : songs(1 ... 24, playlist: true))
            page.owned = true
            page.itemIDs = Dictionary(uniqueKeysWithValues: page.tracks.map { ($0.id, $0.playlistItemID ?? "") })
            page.songCount = page.tracks.count
            page.completePlaylistOrder = true
            return page
        case let .podcast(id):
            var page = CollectionPage(title: "配信のポッドキャスト " + id.suffix(1), detail: "見本のポッドキャスト説明",
                                      artworkURL: cover(3), tracks: songs(1 ... 10))
            page.albumArtists = "配信のホスト"
            page.saved = false
            return page
        case .liked, .saved, .history:
            return CollectionPage(title: "", tracks: songs(1 ... 24))
        }
    }

    func radio(after track: Track, excluding: Set<String>) async throws -> [Track] { throw CatalogError.unreachable }
    func lyrics(for track: Track) async -> CatalogLyrics? { nil }
    func betterLyrics(for track: Track, than known: CatalogLyrics?) async -> CatalogLyrics? { nil }

    func account() async throws -> AccountInfo {
        try check()
        return AccountInfo(name: "見本の利用者", handle: "@demo", artworkURL: cover(0))
    }

    func library(_ kind: LibraryKind, continuation: String?) async throws -> (cards: [Card], continuation: String?) {
        try check()
        return switch kind {
        case .playlists: (cards(.playlist, 9), nil)
        case .albums: (cards(.album, 13), nil)
        case .artists: (cards(.artist, 9), nil)
        }
    }

    func podcasts(continuation: String?) async throws -> PodcastHubPage {
        try check()
        return PodcastHubPage(shows: cards(.podcast, 6), episodes: songs(1 ... 6), continuation: nil)
    }

    func libraryPodcasts(continuation: String?) async throws -> (cards: [Card], continuation: String?) {
        try check()
        return (cards(.podcast, 4), nil)
    }

    func perform(_ action: CatalogAction) async throws -> String? {
        try check()
        return nil
    }
}

/// Takes any session and tells nobody.
struct DemoSession: SessionHost {
    func setSession(_ json: String) async throws {}
}

/// Secrets for one start: the simulator's unsigned app has no Keychain.
final class DemoSecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: Data?

    /// With an account, one that opens nothing.
    init(signedIn: Bool = false) {
        guard signedIn else { return }
        kept = try? JSONEncoder().encode(YouTubeSession(cookies: ["SAPISID": "demo"], userAgent: "Demo/1234567"))
    }

    func read() throws -> Data? { lock.withLock { kept } }
    func write(_ data: Data) throws { lock.withLock { kept = data } }
    func delete() throws { lock.withLock { kept = nil } }
}

struct DemoPairing: PairingSource {
    func endpoint() async throws -> AlignEndpoint? { nil }
    func forget() async throws {}
}
#endif
