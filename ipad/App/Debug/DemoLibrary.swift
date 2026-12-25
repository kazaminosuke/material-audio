// SPDX-License-Identifier: GPL-3.0-or-later
#if DEBUG
import Foundation

/// A library of made-up songs in a folder of its own, for the tests that use
/// the app as a person does (AppUITests). Never in a released app.
@MainActor
enum DemoLibrary {
    private static let environment = ProcessInfo.processInfo.environment
    static var wanted: Bool { environment["MATERIAL_AUDIO_DEMO"] != nil }
    /// With an account and pages to open (DemoCatalog); else as with no network.
    static var signedIn: Bool { environment["MATERIAL_AUDIO_DEMO_ACCOUNT"] != nil }

    static let firstTitle = "メイドノココロハ アヤツリドール"

    /// Empty at every start.
    static func directory() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Demo", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        listen(PlayHistory(directory: folder))
        return folder
    }

    /// A year of plays, for the statistics.
    private static func listen(_ history: PlayHistory) {
        for play in (0 ..< 160).reversed() {
            let number = play * play % 17 + 1
            let track = Track(id: "demo\(number)", title: number == 1 ? firstTitle : "見本の曲 \(number)",
                              artist: "見本のアーティスト \(number % 5 + 1)", durationMs: 200_000, source: .youtube("demo\(number)"))
            history.record(track, startedAt: Date().addingTimeInterval(-Double(play) * 187_000 - 3600), listenedMs: 180_000)
        }
    }

    static func prepare(_ settings: Settings) {
        settings.language = "ja"
        settings.lyricsReading = .furigana
        settings.externalLyricsEnabled = false
        settings.artistInfoAsked = true
        if environment["MATERIAL_AUDIO_DEMO_DARK"] != nil { settings.themeMode = .dark }
    }

    /// Adds the songs, plays the first, and opens what `MATERIAL_AUDIO_DEMO` names.
    static func fill(_ app: AppModel, _ ui: UiState, in directory: URL) async {
        let songs = directory.appendingPathComponent("songs", isDirectory: true)
        try? FileManager.default.createDirectory(at: songs, withIntermediateDirectories: true)
        for number in 1 ... 40 {
            let name = number == 1 ? "01 \(firstTitle)" : String(format: "%02d 見本の曲 %d", number, number)
            try? tone(seconds: number == 1 ? 90 : 4, hertz: 220 + 10 * Double(number))
                .write(to: songs.appendingPathComponent(name + ".wav"))
            if number == 1 { try? lyrics.write(to: songs.appendingPathComponent(name + ".lrc"), atomically: true, encoding: .utf8) }
        }
        app.localFiles.addSources([songs])
        await app.localFiles.waitForScan()
        let tracks = app.localFiles.songs.sorted { $0.title < $1.title }
        if !tracks.isEmpty { app.player.play(tracks, at: 0) }
        let parts = (environment["MATERIAL_AUDIO_DEMO"] ?? "").split(separator: ":").map(String.init)
        switch parts.first {
        case "songs": ui.show(.localTracks)
        case "local": ui.show(.localFiles)
        case "stats": ui.show(.stats)
        case "smart": ui.show(.smartPlaylists)
        case "rules": ui.dialog = .smartPlaylist(id: nil, template: nil)
        case "search":
            ui.show(.search)
            if parts.count > 1 { app.search.query = parts[1] }
        case "liked": ui.show(.likedSongs)
        case "albums": ui.show(.albums)
        case "artists": ui.show(.artists)
        case "history": ui.show(.history)
        case "playlists": ui.show(.playlists)
        case "album": ui.open(.album(Card(kind: .album, id: "demo-album-1", title: "")))
        case "artist": ui.open(.artist(Card(kind: .artist, id: "demo-artist-1", title: "")))
        case "playlist":
            ui.open(.playlist(Card(kind: .playlist, id: parts.count > 1 ? parts[1] : "demo-playlist-1", title: "")))
        case "dialog":
            // the lyrics' dialogs show those of the song
            for _ in 0 ..< 50 where !app.lyrics.has { try? await Task.sleep(for: .milliseconds(100)) }
            ui.dialog = dialog(parts.count > 1 ? parts[1] : "", tracks.first)
        case "settings": ui.openSettings(parts.count > 1 ? parts[1] : nil)
        case "immersive":
            ui.openImmersive(parts.count > 1 ? parts[1] : "artwork", settings: app.settings)
            // a dialog over it, in the artwork's colours
            if parts.count > 2 {
                try? await Task.sleep(for: .seconds(2))
                ui.dialog = parts[2] == "tools" ? .lyricsTools : .settings
            }
        default: break
        }
    }

    private static func dialog(_ name: String, _ song: Track?) -> UiState.Dialog? {
        switch name {
        case "finder": .lyricsFinder
        case "editor": .lyricsEditor(line: 2)
        case "tools": .lyricsTools
        case "profile": .playbackProfile(id: "playlist:demo", name: DemoCatalog.longTitle)
        case "playlist": .newPlaylist(first: nil)
        case "track": song.map { .editTrack($0) }
        case "eq": .saveEqPreset
        case "signin": .signIn
        case "pair": .pairPC
        case "speaker": .speaker
        default: nil
        }
    }

    /// Lines of words, a line without, kanji for the readings and a long one.
    private static let lyrics = """
    [00:00.00]<00:00.00>夜<00:01.00>明<00:02.00>け<00:03.00>の<00:04.00>空<00:06.00>
    [00:07.00]<00:07.00>君<00:08.00>の<00:09.00>名<00:10.00>前<00:11.00>を<00:12.00>呼<00:13.00>ぶ<00:14.00>
    [00:15.00]Every word of this line is long enough that it has to break somewhere near the middle
    [00:25.00]静かな朝に歩き出す
    [00:35.00]遠くの海が光っている
    [00:45.00]もう一度だけ笑って
    [00:55.00]夜明けの空
    [01:05.00]君の名前を呼ぶ
    [01:15.00]静かな朝に歩き出す
    """

    /// A quiet sine, 16 bits, one channel, 8 kHz.
    private static func tone(seconds: Int, hertz: Double) -> Data {
        let rate = 8000
        let samples = (0 ..< seconds * rate).map { Int16(sin(Double($0) / Double(rate) * hertz * 2 * .pi) * 1200) }
        func bytes<Value: FixedWidthInteger>(_ value: Value) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var data = Data("RIFF".utf8)
        data += bytes(UInt32(36 + samples.count * 2)) + Data("WAVEfmt ".utf8) + bytes(UInt32(16))
        data += bytes(UInt16(1)) + bytes(UInt16(1)) + bytes(UInt32(rate)) + bytes(UInt32(rate * 2))
        data += bytes(UInt16(2)) + bytes(UInt16(16)) + Data("data".utf8) + bytes(UInt32(samples.count * 2))
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}
#endif
