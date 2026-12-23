// SPDX-License-Identifier: GPL-3.0-or-later
// Searches enabled external lyrics sources for candidate lyrics for the playing song.
// Port of PC `src/playback/LyricsFinder.h/.cpp`.
import Foundation
import Observation

@MainActor
@Observable
public final class LyricsFinder {
    public struct Found: Identifiable, Equatable, Hashable, Sendable {
        public var id: Int
        public var provider: String
        public var timing: Lyrics.Timing
        public var original: Bool
        public var different: Bool
        public var preview: [String]

        public var previewText: String { preview.joined(separator: "\n") }

        public init(id: Int, provider: String, timing: Lyrics.Timing, original: Bool = false,
                    different: Bool = false, preview: [String]) {
            self.id = id
            self.provider = provider
            self.timing = timing
            self.original = original
            self.different = different
            self.preview = preview
        }
    }

    public private(set) var searching = false
    public private(set) var searched = false
    public private(set) var results: [Found] = []
    public private(set) var unreachable: [String] = []

    @ObservationIgnored private let lyrics: SongLyrics
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let providerClient: LyricsProviderClient
    @ObservationIgnored private var targetTrack: Track?
    @ObservationIgnored private var storedLyrics: [Lyrics] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0

    public init(lyrics: SongLyrics, settings: Settings, providerClient: LyricsProviderClient) {
        self.lyrics = lyrics
        self.settings = settings
        self.providerClient = providerClient

        let prevTrack = lyrics.onTrackChanged
        lyrics.onTrackChanged = { [weak self] in
            prevTrack?()
            self?.trackChanged(to: self?.lyrics.currentTrack)
        }
    }

    public func trackChanged(to track: Track?) {
        if track == nil || track?.id != targetTrack?.id {
            clear()
        }
    }

    public func clear() {
        generation &+= 1
        task?.cancel()
        task = nil
        targetTrack = nil
        storedLyrics = []
        results = []
        unreachable = []
        searching = false
        searched = false
    }

    public func find(title: String, artist: String) {
        clear()
        let providers = settings.externalLyricsEnabled ? settings.activeExternalLyricsProviders : []
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !providers.isEmpty, lyrics.canAttach, let song = lyrics.currentTrack,
              !trimmedTitle.isEmpty, !trimmedArtist.isEmpty else {
            return
        }
        targetTrack = song
        let durationMs = song.durationMs > 0 ? song.durationMs : lyrics.liveDurationMs
        let album = trimmedTitle == song.title.trimmingCharacters(in: .whitespacesAndNewlines) && !song.album.isEmpty
            ? song.album : nil
        let knownLines = lyrics.shown?.lines.filter { !$0.rest }.map {
            ExternalLyricsQuery.KnownLine(text: $0.text, startMs: $0.startMs)
        }
        let query = ExternalLyricsQuery(
            title: trimmedTitle,
            artist: trimmedArtist,
            album: album,
            durationMs: durationMs,
            providers: providers,
            videoID: song.videoID,
            knownLines: knownLines,
            knownTimed: lyrics.shown?.synchronized ?? false
        )

        searching = true
        generation &+= 1
        let ticket = generation
        task = Task { [weak self, providerClient] in
            await self?.run(query: query, providers: providers, song: song,
                            durationMs: durationMs, ticket: ticket, client: providerClient)
        }
    }

    private func run(query: ExternalLyricsQuery, providers: [String], song: Track, durationMs: Int,
                     ticket: UInt64, client: LyricsProviderClient) async {
        var replyObject: [String: Any] = [:]
        var failedProviders: [String] = []
        do {
            let response = try await client.lyricsCandidates(query: query)
            try Task.checkCancellation()
            guard generation == ticket else { return }
            replyObject = (try? JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any]) ?? [:]
        } catch is CancellationError {
            return
        } catch {
            guard generation == ticket else { return }
            failedProviders = providers
        }
        guard generation == ticket else { return }

        var nextLyrics: [Lyrics] = []
        var nextResults: [Found] = []
        for item in replyObject["items"] as? [[String: Any]] ?? [] {
            guard let itemData = try? JSONSerialization.data(withJSONObject: item),
                  var parsed = Lyrics.fromLrclib(itemData, durationMs: durationMs),
                  !parsed.lines.isEmpty else { continue }
            parsed.dropCredits(title: song.title, artists: song.artist)
            let different = item["different"] as? Bool ?? false
            let preview = Self.previewLines(of: parsed)
            nextResults.append(Found(
                id: nextResults.count,
                provider: parsed.provider,
                timing: parsed.timing,
                original: parsed.originalVersion,
                different: different,
                preview: preview
            ))
            nextLyrics.append(parsed)
        }
        var nextUnreachable = failedProviders
        for name in replyObject["unreachable"] as? [String] ?? [] {
            nextUnreachable.append(name)
        }
        storedLyrics = nextLyrics
        results = nextResults
        unreachable = nextUnreachable
        searching = false
        searched = true
        task = nil
    }

    @discardableResult
    public func use(_ index: Int) -> Bool {
        guard storedLyrics.indices.contains(index),
              let current = lyrics.currentTrack,
              current.id == targetTrack?.id else { return false }
        return lyrics.use(storedLyrics[index])
    }

    public func waitForSearch() async {
        await task?.value
    }

    nonisolated static func previewLines(of lyrics: Lyrics) -> [String] {
        var lines: [String] = []
        for line in lyrics.lines where !line.rest {
            let words = Lyrics.simplified(line.text)
            if words.isEmpty { continue }
            lines.append(words)
            if lines.count == 3 { break }
        }
        return lines
    }
}
