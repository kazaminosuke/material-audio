// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The replies of the core's catalogue operations, as values.
enum CoreReply {
    typealias Object = [String: Any]

    static func object(_ text: String) throws -> Object {
        guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object else {
            throw CatalogError.failed
        }
        return value
    }

    static func rows(_ value: Any?) -> [Object] { value as? [Object] ?? [] }

    static func text(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        // the service's lists of artist names
        if let names = value as? [Object] {
            return names.map { text($0["name"]) }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
        return ""
    }

    static func optional(_ value: Any?) -> String? {
        let found = text(value)
        return found.isEmpty ? nil : found
    }

    static func artistCards(_ value: Any?) -> [Card] {
        var seen = Set<String>()
        return rows(value).compactMap { item -> Card? in
            let artistID = text(item["id"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let artistName = text(item["name"]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !artistID.isEmpty || !artistName.isEmpty else { return nil }
            let key = artistID.isEmpty ? "name:" + artistName.lowercased() : "id:" + artistID
            guard seen.insert(key).inserted else { return nil }
            return Card(kind: .artist, id: artistID, title: artistName)
        }
    }

    static func track(_ row: Object) -> Track? {
        let id = text(row["id"])
        guard !id.isEmpty, row["isPlayable"] as? Bool != false else { return nil }
        let artistList = artistCards(row["artistItems"])
        let primaryArtistID = artistList.first(where: { !$0.id.isEmpty })?.id ?? ""
        return Track(id: id, title: text(row["name"]), artist: text(row["artists"]),
                     album: text(row["albumName"]), albumID: text(row["albumID"]),
                     artistID: primaryArtistID,
                     durationMs: (row["durationMs"] as? NSNumber)?.intValue ?? 0,
                     artworkURL: optional(row["artworkURL"]), source: .youtube(id),
                     artists: artistList,
                     isExplicit: row["isExplicit"] as? Bool ?? false,
                     isPlayable: row["isPlayable"] as? Bool ?? true,
                     isEpisode: row["isEpisode"] as? Bool ?? false,
                     playlistItemID: optional(row["playlistItemId"]),
                     historyToken: optional(row["historyToken"]),
                     liked: row["liked"] as? Bool,
                     disliked: row["disliked"] as? Bool,
                     saved: row["saved"] as? Bool)
    }

    /// Each song once: a list that names one twice cannot be shown or played from.
    static func tracks(_ value: Any?) -> [Track] {
        var seen = Set<String>()
        return rows(value).compactMap(track).filter { seen.insert($0.id).inserted }
    }

    static func card(_ row: Object, kind: Card.Kind? = nil) -> Card? {
        guard let kind = Card.Kind(rawValue: text(row["kind"])) ?? kind else { return nil }
        var id = text(row["id"])
        if kind == .playlist && id.hasPrefix("VL") { id.removeFirst(2) }
        guard !id.isEmpty else { return nil }
        let title = text(row["name"]).isEmpty ? text(row["title"]) : text(row["name"])
        var detail = text(row["artists"])
        if detail.isEmpty { detail = text(row["ownerName"]) }
        if detail.isEmpty { detail = text(row["subscribers"]) }
        if detail.isEmpty { detail = text(row["releaseDate"]) }
        let songCount = (row["songCount"] as? NSNumber)?.intValue ?? -1
        let visibility = optional(row["privacy"]).flatMap(PlaylistDraft.Visibility.init(rawValue:))
        return Card(kind: kind, id: id, title: title, detail: detail, artworkURL: optional(row["artworkURL"]),
                    owned: row["owned"] as? Bool ?? false,
                    description: text(row["description"]),
                    songCount: songCount,
                    releaseDate: text(row["releaseDate"]),
                    visibility: visibility)
    }

    static func cards(_ value: Any?, kind: Card.Kind) -> [Card] {
        var seen = Set<String>()
        return rows(value).compactMap { card($0, kind: kind) }.filter { seen.insert($0.id).inserted }
    }

    static func home(_ reply: Object, offset: String) -> HomePage {
        let shelves = rows(reply["shelves"]).enumerated().compactMap { index, shelf -> CatalogShelf? in
            var seen = Set<String>()
            let items = rows(shelf["items"]).compactMap { item -> CatalogItem? in
                if text(item["kind"]) == "song" {
                    return (item["song"] as? Object).flatMap(track).map(CatalogItem.track)
                }
                return card(item).map(CatalogItem.card)
            }.filter { seen.insert($0.id).inserted }
            guard !items.isEmpty else { return nil }
            return CatalogShelf(id: "\(offset)#\(index)", title: text(shelf["title"]),
                                subtitle: text(shelf["subtitle"]), items: items)
        }
        return HomePage(shelves: shelves, continuation: optional(reply["continuation"]))
    }

    static func podcasts(_ reply: Object) -> PodcastHubPage {
        PodcastHubPage(
            shows: cards(reply["shows"], kind: .podcast),
            episodes: tracks(reply["episodes"]),
            continuation: optional(reply["continuation"])
        )
    }

    static func page(_ reply: Object, route: CatalogRoute) -> CollectionPage {
        let primaryTracks = tracks(reply["items"])
        var page = CollectionPage(title: text(reply["title"]), artworkURL: optional(reply["artworkURL"]),
                                  tracks: primaryTracks, continuation: optional(reply["continuation"]))
        page.owned = reply["owned"] as? Bool ?? false
        page.saved = reply["saved"] as? Bool
        page.subscribed = reply["subscribed"] as? Bool
        page.songCount = (reply["songCount"] as? NSNumber)?.intValue
        page.privacy = optional(reply["privacy"]).flatMap(PlaylistDraft.Visibility.init(rawValue:))
        page.completePlaylistOrder = reply["completePlaylistOrder"] as? Bool ?? false
        for row in rows(reply["items"]) {
            if let item = optional(row["playlistItemId"]) { page.itemIDs[text(row["id"])] = item }
        }
        switch route {
        case .album:
            let explicitLinks = artistCards(reply["artistItems"])
            let artistLinks = explicitLinks.isEmpty ? artistCards(reply["artists"]) : explicitLinks
            let rawArtists = text(reply["artists"])
            let artists: String
            if !artistLinks.isEmpty && (reply["artists"] is [Object] || rawArtists.isEmpty) {
                artists = artistLinks.map(\.title).filter { !$0.isEmpty }.joined(separator: ", ")
            } else {
                artists = rawArtists
            }
            let year = text(reply["year"])
            page.albumArtists = artists
            page.albumArtistItems = artistLinks
            page.albumYear = year
            page.albumCategory = text(reply["category"])
            page.detail = [artists, year].filter { !$0.isEmpty }.joined(separator: " · ")
        case .artist:
            let subscribers = text(reply["subscribers"])
            page.subscribers = String(subscribers.prefix(64))
            page.detail = subscribers
            page.releases = cards(reply["albums"], kind: .album)
            page.topSongs = primaryTracks
            page.videos = tracks(reply["videos"])
            let seen = Set(primaryTracks.map(\.id))
            page.tracks = primaryTracks + page.videos.filter { !seen.contains($0.id) }
            page.songsPlaylistID = optional(reply["songsPlaylistID"])
            page.videosPlaylistID = optional(reply["videosPlaylistID"])
            page.albumsParams = optional(reply["albumsParams"])
            page.singlesParams = optional(reply["singlesParams"])
        case .podcast:
            page.albumArtists = text(reply["ownerName"])
            page.detail = text(reply["description"])
        case .playlist, .liked, .saved, .history:
            page.detail = text(reply["description"])
        }
        return page
    }

    /// The service's own lyrics as LRC, or plain text when they are not timed.
    static func lyrics(_ reply: String) -> CatalogLyrics? {
        guard let object = try? object(reply) else { return nil }
        let timed = object["timed"] as? Bool ?? false
        let lines = rows(object["lines"])
        guard lines.contains(where: { !text($0["text"]).trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return nil
        }
        let body = lines.map { line -> String in
            guard timed, let ms = (line["startMs"] as? NSNumber)?.intValue else { return text(line["text"]) }
            return "[\(stamp(ms))]" + text(line["text"])
        }.joined(separator: "\n")
        return CatalogLyrics(text: body, source: text(object["source"]), reference: reply)
    }

    static func stamp(_ ms: Int) -> String {
        func pad(_ value: Int, _ width: Int) -> String {
            let text = String(value)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        return "\(pad(ms / 60_000, 2)):\(pad(ms / 1000 % 60, 2)).\(pad(ms % 1000, 3))"
    }

    /// What another source answered. Times made for a different recording
    /// (`originalVersion`) or running past this song are not followed.
    static func externalLyrics(_ reply: String, durationMs: Int) -> CatalogLyrics? {
        guard let object = try? object(reply) else { return nil }
        let synced = text(object["syncedLyrics"])
        let plain = text(object["plainLyrics"])
        let source = text(object["provider"])
        if !synced.isEmpty, object["originalVersion"] as? Bool != true,
           let parsed = Lyrics.parse(synced, durationMs: durationMs), parsed.timing != .none,
           durationMs <= 0 || (parsed.lines.last?.startMs ?? 0) <= durationMs + 15_000 {
            return CatalogLyrics(text: synced, source: source)
        }
        guard !plain.isEmpty else { return nil }
        return CatalogLyrics(text: plain, source: source)
    }
}

/// YouTube Music through the Rust core: the same requests the PC app makes.
public struct YouTubeCatalog: CatalogService {
    /// The PC's default external sources, best measured first.
    static let lyricsProviders = [
        "lyricsplus", "amll", "betterlyrics", "portato", "paxsenix", "petitlyrics", "qqmusic", "netease",
        "kugou", "lrclib", "lrcred", "binilyrics", "unison", "vocadb", "mytyping", "followlyrics",
    ]
    private let bridge: CoreBridge
    public init(bridge: CoreBridge) { self.bridge = bridge }

    private func send(_ body: [String: Any]) async throws -> CoreReply.Object {
        do {
            return try CoreReply.object(await bridge.request(body))
        } catch let error as CoreError {
            throw error.catalogError
        }
    }

    private func body(_ operation: String, _ fields: [String: Any] = [:], continuation: String? = nil)
        -> [String: Any] {
        var body = fields
        body["operation"] = operation
        if let continuation { body["continuation"] = continuation }
        return body
    }

    public func home(continuation: String?) async throws -> HomePage {
        let reply = try await send(body("home", continuation: continuation))
        return CoreReply.home(reply, offset: continuation.map { String(stableHash($0), radix: 16) } ?? "")
    }

    public func search(_ query: String) async throws -> SearchResults {
        try await search(query, filter: .all, continuation: nil)
    }

    public func search(_ query: String, filter: CatalogSearchFilter, continuation: String?) async throws
        -> SearchResults {
        let fields: [String: Any] = ["query": query, "filter": filter.rawValue]
        let reply = try await send(body("search", fields, continuation: continuation))
        let next = CoreReply.optional(reply["continuation"])
        switch filter {
        case .all:
            return SearchResults(tracks: CoreReply.tracks(reply["items"]),
                                 albums: CoreReply.cards(reply["albums"], kind: .album),
                                 artists: CoreReply.cards(reply["artists"], kind: .artist),
                                 playlists: CoreReply.cards(reply["playlists"], kind: .playlist),
                                 podcasts: CoreReply.cards(reply["podcasts"], kind: .podcast),
                                 continuation: next)
        case .songs, .episodes:
            return SearchResults(tracks: CoreReply.tracks(reply["items"]), continuation: next)
        case .albums:
            return SearchResults(albums: CoreReply.cards(reply["items"], kind: .album), continuation: next)
        case .artists:
            return SearchResults(artists: CoreReply.cards(reply["items"], kind: .artist), continuation: next)
        case .playlists:
            return SearchResults(playlists: CoreReply.cards(reply["items"], kind: .playlist), continuation: next)
        case .podcasts:
            return SearchResults(podcasts: CoreReply.cards(reply["items"], kind: .podcast), continuation: next)
        }
    }

    public func moreSongs(_ query: String, continuation: String) async throws
        -> (tracks: [Track], continuation: String?) {
        let reply = try await send(body("search", ["query": query, "filter": "songs"], continuation: continuation))
        return (CoreReply.tracks(reply["items"]), CoreReply.optional(reply["continuation"]))
    }

    public func searchSuggestions(_ query: String) async throws -> [String] {
        let reply = try await send(body("searchSuggestions", ["query": query]))
        return (reply["items"] as? [String]) ?? []
    }

    public func track(_ id: String) async throws -> Track? {
        let reply = try await send(body("track", ["id": id]))
        return CoreReply.tracks(reply["items"]).first
    }

    public func page(_ route: CatalogRoute, continuation: String?) async throws -> CollectionPage {
        let request: [String: Any]
        switch route {
        case let .album(id): request = body("album", ["id": id])
        case let .artist(id): request = body("artist", ["id": id])
        case let .playlist(id): request = body("playlist", ["id": id], continuation: continuation)
        case let .podcast(id): request = body("podcast", ["id": id], continuation: continuation)
        case .liked: request = body("liked", continuation: continuation)
        case .saved: request = body("library", continuation: continuation)
        case .history: request = body("history")
        }
        return CoreReply.page(try await send(request), route: route)
    }

    public func artistReleases(id: String, params: String) async throws -> [Card] {
        let reply = try await send(body("artistReleases", ["id": id, "params": params]))
        return CoreReply.cards(reply["items"], kind: .album)
    }

    public func playlistCounts(ids: [String]) async throws -> [String: Int] {
        guard !ids.isEmpty else { return [:] }
        let reply = try await send(body("playlistCounts", ["ids": Array(ids.prefix(16))]))
        guard let map = reply["counts"] as? [String: Any] else { return [:] }
        var out: [String: Int] = [:]
        for (id, value) in map {
            if let count = (value as? NSNumber)?.intValue, count >= 0 { out[id] = count }
        }
        return out
    }

    public func artistArtworks(_ artists: [(id: String, name: String)]) async throws -> [ResolvedArtistArtwork] {
        guard !artists.isEmpty else { return [] }
        let rows = artists.prefix(20).map { ["id": $0.id, "name": $0.name] }
        let reply = try await send(body("artistArtworks", ["artists": rows]))
        return CoreReply.rows(reply["items"]).map { row in
            ResolvedArtistArtwork(id: CoreReply.text(row["id"]).trimmingCharacters(in: .whitespacesAndNewlines),
                                  name: CoreReply.text(row["name"]).trimmingCharacters(in: .whitespacesAndNewlines),
                                  artworkURL: CoreReply.optional(row["artworkURL"]))
        }
    }

    public func radio(after track: Track, excluding: Set<String>) async throws -> [Track] {
        let page = try await radioPage(after: track, continuation: nil)
        return page.tracks.filter { $0.id != track.id && !excluding.contains($0.id) }
    }

    public func radioPage(after track: Track, continuation: String?) async throws
        -> (tracks: [Track], continuation: String?) {
        guard let id = track.videoID else { return ([], nil) }
        let reply = try await send(body("radio", ["id": id], continuation: continuation))
        return (CoreReply.tracks(reply["items"]), CoreReply.optional(reply["continuation"]))
    }

    public func lyrics(for track: Track) async -> CatalogLyrics? {
        guard let id = track.videoID,
              let reply = try? await bridge.request(body("lyrics", ["id": id])) else { return nil }
        return CoreReply.lyrics(reply)
    }

    public func betterLyrics(for track: Track, than known: CatalogLyrics?) async -> CatalogLyrics? {
        guard !track.title.isEmpty, !track.artist.isEmpty, track.durationMs > 0 else { return nil }
        var fields: [String: Any] = ["title": track.title, "artist": track.artist, "album": track.album,
                                     "durationMs": track.durationMs, "providers": Self.lyricsProviders]
        if let id = track.videoID { fields["videoId"] = id }
        if let reference = known?.reference, let object = try? CoreReply.object(reference) {
            fields["known"] = object
        }
        guard let reply = try? await bridge.request(body("fallback_lyrics", fields)),
              let found = CoreReply.externalLyrics(reply, durationMs: track.durationMs) else { return nil }
        // Untimed words never replace what is already there.
        if known != nil, Lyrics.parse(found.text, durationMs: track.durationMs)?.timing == Lyrics.Timing.none {
            return nil
        }
        return found
    }

    public func account() async throws -> AccountInfo {
        let reply = try await send(body("account"))
        return AccountInfo(name: CoreReply.text(reply["name"]), handle: CoreReply.text(reply["handle"]),
                           artworkURL: CoreReply.optional(reply["photoURL"]) ?? CoreReply.optional(reply["artworkURL"]))
    }

    public func library(_ kind: LibraryKind, continuation: String?) async throws
        -> (cards: [Card], continuation: String?) {
        let operation: String
        let cardKind: Card.Kind
        switch kind {
        case .playlists: (operation, cardKind) = ("playlists", .playlist)
        case .albums: (operation, cardKind) = ("libraryAlbums", .album)
        case .artists: (operation, cardKind) = ("libraryArtists", .artist)
        }
        let reply = try await send(body(operation, continuation: continuation))
        return (CoreReply.cards(reply["items"], kind: cardKind), CoreReply.optional(reply["continuation"]))
    }

    public func podcasts(continuation: String?) async throws -> PodcastHubPage {
        let reply = try await send(body("podcasts", continuation: continuation))
        return CoreReply.podcasts(reply)
    }

    public func libraryPodcasts(continuation: String?) async throws
        -> (cards: [Card], continuation: String?) {
        let reply = try await send(body("libraryPodcasts", continuation: continuation))
        return (CoreReply.cards(reply["items"], kind: .podcast), CoreReply.optional(reply["continuation"]))
    }

    static func request(for action: CatalogAction) -> [String: Any] {
        switch action {
        case let .like(id, on): return ["operation": on ? "like" : "unlike", "id": id]
        case let .dislike(id, on): return ["operation": on ? "dislike" : "unlike", "id": id]
        case let .saveSong(videoID, albumID, on):
            return ["operation": on ? "save" : "unsave", "id": videoID, "albumID": albumID]
        case let .saveAlbum(id, on): return ["operation": on ? "albumSave" : "albumUnsave", "id": id]
        case let .savePlaylist(id, on): return ["operation": on ? "playlistSave" : "playlistUnsave", "id": id]
        case let .savePodcast(id, on): return ["operation": on ? "podcastSave" : "podcastUnsave", "id": id]
        case let .subscribe(id, on): return ["operation": on ? "artistSubscribe" : "artistUnsubscribe", "id": id]
        case let .createPlaylist(title):
            return ["operation": "playlistCreate", "title": title, "description": ""]
        case let .createYouTubePlaylist(title, description, visibility):
            return ["operation": "playlistCreate", "title": title, "description": description,
                    "privacy": visibility.rawValue]
        case let .renamePlaylist(id, title):
            return ["operation": "playlistUpdate", "id": id, "title": title, "description": ""]
        case let .updatePlaylist(id, title, description, visibility):
            var body: [String: Any] = ["operation": "playlistUpdate", "id": id, "title": title,
                                       "description": description]
            if let visibility { body["privacy"] = visibility.rawValue }
            return body
        case let .deletePlaylist(id): return ["operation": "playlistDelete", "id": id]
        case let .addToPlaylist(id, video): return ["operation": "playlistAdd", "id": id, "videoId": video]
        case let .removeFromPlaylist(id, video, item):
            return ["operation": "playlistRemove", "id": id, "videoId": video, "occurrence": item]
        case let .moveInPlaylist(id, item, before):
            var body: [String: Any] = ["operation": "playlistMove", "id": id, "occurrence": item]
            if let before { body["before"] = before }
            return body
        case let .removeFromHistory(token):
            return ["operation": "historyRemove", "token": token]
        case let .recordHistory(videoID):
            return ["operation": "recordHistory", "id": videoID]
        }
    }

    @discardableResult
    public func perform(_ action: CatalogAction) async throws -> String? {
        try await performAction(action).playlistID
    }

    public func performAction(_ action: CatalogAction) async throws -> CatalogActionOutcome {
        let reply = try await send(Self.request(for: action))
        let playlistID = CoreReply.optional(reply["playlistId"])
        let confirmed = reply["confirmed"] as? Bool
        let updated = reply["updated"] as? Bool ?? (playlistID != nil || reply["removed"] as? Bool == true || true)
        return CatalogActionOutcome(playlistID: playlistID, confirmed: confirmed, updated: updated)
    }
}
