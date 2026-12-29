// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One row of a StyledMenu.
struct MenuItem {
    var text: String
    var symbol = ""
    var trailingSymbol = ""
    var destructive = false
    /// nil for a row that is not a choice
    var checked: Bool?
    var enabled = true
    var submenu: [MenuEntry] = []
    var action: @MainActor () -> Void = {}
}

enum MenuEntry {
    case item(MenuItem)
    case separator
}

/// What the window shows, as opposed to what the player and library hold
/// (qml/design/UiState.qml, and the PC library's page history).
@MainActor
@Observable
final class UiState {
    static let space = NamedCoordinateSpace.named("root")

    // MARK: Pages

    /// Where a page was left: the scroll offset it comes back to.
    struct Place: Identifiable, Equatable {
        let id: Int
        var page: Page
        var offset: CGFloat = 0
    }
    /// How the page host moves to the page that is now on top.
    enum Move { case forward, back, jump }

    private(set) var places = [Place(id: 0, page: .home)]
    private(set) var move = Move.jump
    private var nextPlace = 1
    var page: Page { places[places.count - 1].page }
    var canGoBack: Bool { places.count > 1 }
    /// how many pages are under the one shown
    var historyDepth: Int { places.count - 1 }

    /// A page of the sidebar: back leads to where this was opened from.
    func show(_ page: Page) { go(to: page, move: .jump) }
    /// A page opened from another: an album from a card, an artist from a song.
    func open(_ page: Page) { go(to: page, move: .forward) }

    private func go(to page: Page, move: Move) {
        guard page != self.page else { return }
        self.move = move
        places.append(Place(id: nextPlace, page: page))
        nextPlace += 1
        if places.count > 50 { places.remove(at: 1) }
    }

    func goBack() {
        guard canGoBack else { return }
        move = .back
        places.removeLast()
    }

    /// Kept as it scrolls; not observed, so that scrolling draws nothing else.
    @ObservationIgnored private var offsets: [Int: CGFloat] = [:]
    func offset(of place: Int) -> CGFloat { offsets[place] ?? 0 }
    func keep(offset: CGFloat, of place: Int) { offsets[place] = offset }

    /// The immersive player closes first, as on the PC.
    func goToAlbum(of track: Track) {
        guard !track.albumID.isEmpty else { return }
        immersiveOpen = false
        open(.album(Card(kind: .album, id: track.albumID, title: track.album, detail: track.artist, artworkURL: track.artworkURL)))
    }

    func goToArtist(_ card: Card) {
        let id = card.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        immersiveOpen = false
        open(.artist(Card(
            kind: .artist,
            id: id,
            title: card.title,
            detail: card.detail,
            artworkURL: card.artworkURL
        )))
    }

    func goToArtist(of track: Track) {
        if let first = track.navigableArtists.first {
            goToArtist(first)
            return
        }
        guard !track.artistID.isEmpty else { return }
        immersiveOpen = false
        open(.artist(Card(kind: .artist, id: track.artistID, title: track.artist)))
    }

    /// Menu rows for choosing among multiple artists (reused by `SongOptionsMenu`
    /// and `openArtists(_:at:)`).
    func artistMenuEntries(for artists: [Card]) -> [MenuEntry] {
        Card.navigableArtists(from: artists).map { artist in
            .item(MenuItem(
                text: artist.title.isEmpty ? artist.id : artist.title,
                symbol: "person",
                action: { self.goToArtist(artist) }
            ))
        }
    }

    /// Jumps straight to the artist when there is one, or opens a compact artist
    /// picker menu anchored at `anchor` when there are multiple artists.
    func openArtists(_ artists: [Card], at anchor: CGRect) {
        let targets = Card.navigableArtists(from: artists)
        guard !targets.isEmpty else { return }
        if targets.count == 1 {
            goToArtist(targets[0])
            return
        }
        popup(artistMenuEntries(for: targets), at: anchor)
    }

    func openArtists(of track: Track, at anchor: CGRect) {
        openArtists(track.navigableArtists, at: anchor)
    }

    // MARK: The immersive player

    var immersiveOpen = false
    /// The cover it opens from, in the root's coordinates; nil for the reveal
    /// from a shape that every other way of opening it has.
    var immersiveOrigin: CGRect?

    /// With "lyrics", "queue", "sleep", "sound" or "artwork" in it; else as it
    /// was left. The iPad has these nowhere but there: its pages always have the
    /// window's whole width.
    func openImmersive(_ panel: String? = nil, from origin: CGRect? = nil, settings: Settings) {
        if let panel { settings.immersivePlayerPanel = panel == "sound" ? "audio" : panel }
        if !immersiveOpen { immersiveOrigin = origin }
        immersiveOpen = true
    }

    /// Bumped by ⌘F / ⌘K to focus the active search or in-page filter field.
    var searchFocusTrigger = 0

    func requestSearchFocus() {
        searchFocusTrigger += 1
    }

    // MARK: Dialogs

    /// Songs kept offline that are about to be deleted.
    enum OfflineSongs: Hashable { case pinned, smart, all }

    enum Dialog: Hashable, Identifiable {
        case settings
        case lyricsTools, lyricsFinder, lyricsEditor(line: Int)
        case playbackProfile(id: String, name: String)
        case newPlaylist(first: Track?), newLocalPlaylist(first: Track?), editPlaylist(Card), deletePlaylist(Card)
        /// a new one's rules, from a template or empty, or an existing one's
        case smartPlaylist(id: String?, template: String?)
        case editTrack(Track)
        case saveEqPreset
        case recognizeSong
        case signIn, pairPC, speaker
        case removeOffline(OfflineSongs)
        var id: Self { self }
    }

    var dialog: Dialog? {
        didSet {
            if dialog == nil { dialogReturnStack.removeAll() }
            // one that leads to the next stays where the first was opened
            if oldValue == nil { dialogOverImmersive = immersiveOpen }
        }
    }
    /// Opened from the immersive player, and so in the cover's colours. Others
    /// are in the theme's.
    private(set) var dialogOverImmersive = false
    @ObservationIgnored private var dialogReturnStack: [Dialog] = []
    /// the page the settings open at, and were last left at
    var settingsPage = "playback"

    /// Opens a child dialog on top of the current one so dismissing it returns
    /// cleanly (for example, SignIn -> Pair PC -> SignIn, or Settings -> SignIn).
    func pushDialog(_ next: Dialog) {
        if let current = dialog, current != next {
            dialogReturnStack.append(current)
        }
        dialog = next
    }

    /// Closes the current dialog, restoring the parent dialog if one pushed it.
    func dismissDialog() {
        if let previous = dialogReturnStack.popLast() {
            dialog = previous
        } else {
            dialog = nil
        }
    }

    func openSettings(_ page: String? = nil) {
        if let page { settingsPage = page }
        dialogReturnStack.removeAll()
        dialog = .settings
    }

    /// What the + in the sidebar and the new-playlist tile do.
    func beginCreatePlaylist(first: Track? = nil, signedIn: Bool) {
        if signedIn { dialog = .newPlaylist(first: first) } else { openSettings("account") }
    }

    // MARK: Menus

    struct OpenMenu: Identifiable {
        let id = UUID()
        var entries: [MenuEntry]
        /// what it opens beside, in the root's coordinates; an empty rectangle for a point
        var anchor: CGRect
        var immersive: Bool
    }
    var menu: OpenMenu?
    @ObservationIgnored var lastMenuCenter: CGPoint = .zero

    func popup(_ entries: [MenuEntry], at anchor: CGRect) {
        guard !entries.isEmpty else { return }
        lastMenuCenter = CGPoint(x: anchor.midX, y: anchor.midY)
        menu = OpenMenu(entries: entries, anchor: anchor, immersive: dialog == nil ? immersiveOpen : dialogOverImmersive)
    }

    // MARK: Small signs

    struct Message: Equatable {
        var text = ""
        var serial = 0
    }
    private(set) var message = Message()
    static var catchphrase: String { tr("i mean i guess bro") }

    func toast(_ text: String) { message = Message(text: text, serial: message.serial + 1) }
    func showCatchphrase(_ text: String = "") { toast(text.isEmpty ? Self.catchphrase : text) }

    struct Burst: Identifiable, Equatable {
        let id: Int
        /// "hearts", "play", "pin" or "playlist"
        var kind: String
        var center: CGPoint
    }
    private(set) var bursts: [Burst] = []
    private var nextBurst = 0

    func burst(_ kind: String, at center: CGPoint) {
        bursts.append(Burst(id: nextBurst, kind: kind, center: center))
        nextBurst += 1
    }
    func burstEnded(_ id: Int) { bursts.removeAll { $0.id == id } }

    // MARK: Covers in flight

    /// A cover that was touched, flying to the hero of the page it opens
    /// (HeroFlight). Going back, the hero's cover flies home to its card.
    struct Hero: Equatable {
        var artworkURL: String
        var circular: Bool
        var from: CGRect
        var fromRadius: CGFloat
        /// the card it belongs to, which waits hidden while it flies home
        var card: String
        var returning = false
    }
    var hero: Hero? {
        didSet {
            heroExpiryTask?.cancel()
            heroExpiryTask = nil
            guard let active = hero else { return }
            heroExpiryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled, let self, self.hero == active else { return }
                self.hero = nil
            }
        }
    }
    @ObservationIgnored private var heroExpiryTask: Task<Void, Never>?
}
