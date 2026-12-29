// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// What the main sheet shows: the PC's LibraryStore::Page with what it is of.
public enum Page: Hashable, Sendable {
    case home, search, savedSongs, likedSongs, albums, artists, history, podcasts, offline
    case localFiles, localTracks, stats, smartPlaylists, pinnedPlaylists, playlists
    case playlist(Card), album(Card), artist(Card), artistSongs(Card), artistVideos(Card), podcast(Card)

    /// The album, artist, playlist or podcast it is a page of.
    public var card: Card? {
        switch self {
        case let .playlist(card), let .album(card), let .artist(card),
             let .artistSongs(card), let .artistVideos(card), let .podcast(card): card
        default: nil
        }
    }
}
