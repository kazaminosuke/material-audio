// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// Decodes 16 kHz mono s16le PCM through the Rust core, so what is timed is what plays.
public struct CoreAudioExtractor: TimingAudioSource {
    private let bridge: CoreBridge

    public init(bridge: CoreBridge) {
        self.bridge = bridge
    }

    public func pcm16kMono(for track: Track, file: URL?) async throws -> Data {
        if let id = track.videoID {
            return try await bridge.hear("youtube:track:" + id)
        }
        guard let file else { throw CocoaError(.fileNoSuchFile) }
        return try await bridge.hear(file.path)
    }
}

/// The app's whole core model, exposing the fixed subsystem layout of `contract.md` §3.
/// Views read and call these subsystems through `@Environment(AppModel.self)`.
@MainActor
@Observable
public final class AppModel {
    public let settings: Settings
    public let player: Player
    public let sound: Sound
    public let profiles: Profiles
    public let analysis: Analysis
    public let lyrics: SongLyrics
    public let lyricsTools: LyricsTools
    public let timingModel: TimingModel
    public let latinTimingModel: TimingModel
    public let lyricsFinder: LyricsFinder
    public let lyricsSearch: LyricsSearch
    public let lyricsEditor: LyricsEditor
    public let library: Library
    public let search: Search
    public let smartPlaylists: SmartPlaylists
    public let stats: Stats
    public let lastFm: LastFm
    public let historyPause: HistoryPause
    public let localFiles: LocalFiles
    /// songs kept on this iPad to be played without a connection
    public let offline: Offline
    public let artistInfo: ArtistInfo
    public let account: Account
    public let pc: PCLink
    public let errors: Errors

    public let catalog: any CatalogService
    public let playHistory: PlayHistory
    public let lyricsStore: LyricsStore

    @ObservationIgnored private var started = false
    @ObservationIgnored private var alive = true

    public init(
        directory: URL,
        cacheDirectory: URL? = nil,
        settings: Settings? = nil,
        errors: Errors? = nil,
        localFiles: LocalFiles? = nil,
        catalog: any CatalogService,
        engine: PlaybackEngine,
        soundOutput: SoundOutput? = nil,
        analysisSource: AnalysisSource,
        lyricsProvider: LyricsProviderClient,
        session: SessionHost,
        secrets: SecretStore,
        aligner: RemoteLyricsAligner,
        pairing: PairingSource,
        audioSource: TimingAudioSource,
        deviceTiming: DeviceTimingEngine = DeviceTiming(),
        lastFmService: LastFmService? = nil,
        offlineService: OfflineService? = nil,
        lastFmSecrets: SecretStore? = nil,
        timingModel: TimingModel? = nil,
        queue: PlayQueue = PlayQueue(),
        embeddedLyrics: @escaping @Sendable (URL) -> String? = { LocalFiles.embeddedLyrics(at: $0) },
        searchDelayMs: Int = Search.defaultSearchDelayMs,
        suggestionDelayMs: Int = Search.defaultSuggestionDelayMs,
        autoPollAnalysis: Bool = true,
        autoTickSleepTimer: Bool = true,
        retrySleep: @escaping @Sendable (Int) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        }
    ) {
        let caches = cacheDirectory ?? directory.appendingPathComponent("Caches", isDirectory: true)
        let peaksDir = caches.appendingPathComponent("peaks", isDirectory: true)

        let settings = settings ?? Settings(directory: directory)
        let errors = errors ?? Errors()
        let localFiles = localFiles ?? LocalFiles(directory: directory, errors: errors)

        self.settings = settings
        self.errors = errors
        self.localFiles = localFiles
        self.catalog = catalog

        let historyPause = HistoryPause(settings: settings)
        let playHistory = PlayHistory(directory: directory)
        let smartPlaylists = SmartPlaylists(
            history: playHistory,
            localFiles: localFiles,
            directory: directory,
            tempoOf: { Analysis.keptTempo(cacheDirectory: peaksDir, for: $0) }
        )
        let library = Library(
            catalog: catalog,
            localFiles: localFiles,
            smartPlaylists: smartPlaylists,
            errors: errors,
            directory: directory
        )
        let search = Search(
            catalog: catalog,
            settings: settings,
            historyPause: historyPause,
            errors: errors,
            directory: directory,
            searchDelayMs: searchDelayMs,
            suggestionDelayMs: suggestionDelayMs
        )
        let stats = Stats(
            settings: settings,
            history: playHistory,
            historyPause: historyPause,
            catalog: catalog,
            directory: directory,
            exportDirectory: FileManager.default.temporaryDirectory
        )
        let artistInfo = ArtistInfo(
            settings: settings,
            cacheDirectory: caches.appendingPathComponent("artist-info", isDirectory: true)
        )

        let account = Account(host: session, store: secrets) {
            try await catalog.account()
        }
        let pc = PCLink(account: account, aligner: aligner, pairing: pairing)

        let player = Player(
            engine: engine,
            catalog: catalog,
            settings: settings,
            directory: directory,
            queue: queue,
            autoTickSleepTimer: autoTickSleepTimer,
            sleep: retrySleep
        )
        let lastFm = LastFm(
            service: lastFmService,
            secrets: lastFmSecrets,
            settings: settings,
            directory: directory,
            listening: { [weak player] in player?.currentListen },
            durationMs: { [weak player] in player?.durationMs ?? 0 },
            holdsBack: { [weak pc, weak historyPause] in
                (pc?.speakerActive ?? false) || (historyPause?.paused ?? false)
            }
        )
        let sound = Sound(output: soundOutput, directory: directory)
        let profiles = Profiles(
            settings: settings,
            sound: sound,
            player: player,
            directory: directory,
            setSkipSilence: { [weak player] enabled in player?.setSkipSilenceOverride(enabled) }
        )
        let analysis = Analysis(
            player: player,
            source: analysisSource,
            settings: settings,
            cacheDirectory: peaksDir,
            autoPoll: autoPollAnalysis
        )

        let offline = Offline(
            service: offlineService,
            settings: settings,
            history: playHistory,
            liked: { [weak library] in
                guard let library, library.signedIn else { return [] }
                let liked = library.collection(.likedSongs)
                if liked.songs.isEmpty && !liked.failed { liked.load() }
                return liked.songs
            },
            reportError: { [weak errors] message in errors?.show(message) }
        )
        let lyricsStore = LyricsStore(directory: directory.appendingPathComponent("Lyrics", isDirectory: true))
        let lyrics = SongLyrics(
            settings: settings,
            store: lyricsStore,
            providerClient: lyricsProvider,
            exactPositionMs: { [weak player] in player?.exactPositionMs() ?? 0 },
            seek: { [weak player] ms in player?.seek(ms: ms) },
            fileURL: { [weak localFiles] track in localFiles?.url(of: track) },
            embeddedLyrics: embeddedLyrics,
            offline: offline,
            reportError: { [weak errors] message in errors?.show(message) }
        )
        let timingModel = timingModel ?? TimingModel(
            directory: directory.appendingPathComponent("Models", isDirectory: true)
        )
        let latinTimingModel = TimingModel(directory: timingModel.directory, spec: .mms300m)
        let lyricsTools = LyricsTools(
            lyrics: lyrics,
            settings: settings,
            timingModel: timingModel,
            latinTimingModel: latinTimingModel,
            deviceTiming: deviceTiming,
            pcAligner: aligner,
            audioSource: audioSource,
            isPCPaired: { [weak pc] in pc?.paired ?? false },
            pcEndpoint: { [weak pc] in await pc?.endpoint() },
            fileURL: { [weak localFiles] track in localFiles?.url(of: track) },
            providerClient: lyricsProvider,
            translationCacheDirectory: caches.appendingPathComponent("translations", isDirectory: true)
        )
        let lyricsFinder = LyricsFinder(
            lyrics: lyrics,
            settings: settings,
            providerClient: lyricsProvider
        )
        let lyricsSearch = LyricsSearch(
            store: lyricsStore,
            recentTracks: { [weak playHistory] in playHistory?.recentTracks ?? [] },
            localTracks: { [weak localFiles] in
                guard let localFiles else { return [] }
                return localFiles.songs.compactMap { track in
                    localFiles.url(of: track).map { (track, $0) }
                }
            },
            embeddedLyrics: embeddedLyrics,
            playFrom: { [weak player] track, ms in
                player?.playFrom(track, positionMs: ms)
            }
        )
        let lyricsEditor = LyricsEditor(
            lyrics: lyrics,
            tools: lyricsTools,
            seek: { [weak player] ms in player?.seek(ms: ms) },
            isPlaying: { [weak player] in player?.playing ?? false },
            togglePlayback: { [weak player] in player?.togglePlayback() }
        )

        self.historyPause = historyPause
        self.playHistory = playHistory
        self.smartPlaylists = smartPlaylists
        self.library = library
        self.search = search
        self.stats = stats
        self.offline = offline
        self.lastFm = lastFm
        self.artistInfo = artistInfo
        self.account = account
        self.pc = pc
        self.player = player
        self.sound = sound
        self.profiles = profiles
        self.analysis = analysis
        self.lyricsStore = lyricsStore
        self.lyrics = lyrics
        self.timingModel = timingModel
        self.latinTimingModel = latinTimingModel
        self.lyricsTools = lyricsTools
        self.lyricsFinder = lyricsFinder
        self.lyricsSearch = lyricsSearch
        self.lyricsEditor = lyricsEditor

        wireSubsystems(in: directory)
    }

    deinit {
        alive = false
    }

    private func wireSubsystems(in directory: URL) {
        // Sound <-> Player tempo sync
        player.setPlaybackTempo(sound.tempo)
        sound.onTempoChanged = { [weak player] tempo in
            player?.setPlaybackTempo(tempo)
        }

        // Player <-> Account / Stats / Library / Lyrics
        player.isSignedIn = { [weak account] in account?.isSignedIn ?? false }
        player.onListen = { [weak stats, weak lastFm] listen in
            stats?.record(listen)
            lastFm?.follow(finished: listen)
        }
        player.playStatsProvider = { [weak playHistory] in
            guard let playHistory else { return [:] }
            var out: [String: TrackPlayStats] = [:]
            for (id, info) in playHistory.songPlays() {
                out[id] = TrackPlayStats(count: info.count, lastPlayedAt: info.lastPlayed)
            }
            return out
        }
        player.isDisliked = { [weak library] track in
            library?.isDisliked(track) ?? false
        }
        player.autoplayLibrarySnapshot = { [weak library, weak playHistory, weak historyPause] in
            guard let library else { return AutoplayLibrarySnapshot() }
            let history = (playHistory?.recentTracks ?? []) + library.recentlyPlayed
            return AutoplayLibrarySnapshot(
                recommendedSongs: library.recommendedSongs,
                likedSongs: library.collection(.likedSongs).songs,
                savedSongs: library.collection(.savedSongs).songs,
                recentHistory: history,
                historyPaused: historyPause?.paused ?? false
            )
        }
        player.autoplayLibraryReplenish = { [weak library, catalog] tried in
            guard let library, tried.count < 32 else { return nil }
            for playlist in library.recommendedPlaylists {
                guard !playlist.id.isEmpty, !playlist.id.hasPrefix("RD") else { continue }
                let key = "playlist:\(playlist.id)"
                if tried.contains(key) { continue }
                let page = try await catalog.page(.playlist(playlist.id), continuation: nil)
                return (key, page.tracks)
            }
            if library.signedIn, !tried.contains("liked"), library.collection(.likedSongs).songs.isEmpty {
                let page = try await catalog.page(.liked, continuation: nil)
                return ("liked", page.tracks)
            }
            if library.signedIn, !tried.contains("saved"), library.collection(.savedSongs).songs.isEmpty {
                let page = try await catalog.page(.saved, continuation: nil)
                return ("saved", page.tracks)
            }
            for album in library.recommendedAlbums {
                guard !album.id.isEmpty else { continue }
                let key = "album:\(album.id)"
                if tried.contains(key) { continue }
                let page = try await catalog.page(.album(album.id), continuation: nil)
                return (key, page.tracks)
            }
            if library.recommendedSongs.isEmpty, !tried.contains("home") {
                let page = try await catalog.home(continuation: nil)
                let tracks = page.shelves.flatMap(\.tracks)
                return ("home", tracks)
            }
            return nil
        }
        player.onTrackChange { [weak self] in
            self?.handleTrackChanged()
        }
        player.onPlayingChange { [weak self] in
            self?.syncLyricsPlayback()
        }

        // Account <-> Player / Library
        account.willSignOut = { [weak player] in
            guard let player else { return }
            if player.current?.videoID != nil {
                player.pause()
            }
            player.flushListen()
        }
        account.didChange = { [weak self] in
            guard let self else { return }
            self.library.setSignedIn(self.account.isSignedIn)
        }

        // Library / LocalFiles / SmartPlaylists / PlayHistory / Search
        localFiles.onScanned = { [weak smartPlaylists, weak library, weak lyricsSearch] in
            smartPlaylists?.refresh()
            library?.syncDeviceCollections()
            lyricsSearch?.invalidateIndex()
        }
        localFiles.onPlaylistsChanged = { [weak library] in
            library?.syncDeviceCollections()
        }
        localFiles.onTagsEdited = { [weak library, weak smartPlaylists, weak player] updated in
            player?.refreshTracks([updated])
            library?.syncDeviceCollections()
            smartPlaylists?.refresh()
        }
        smartPlaylists.onChange = { [weak library] in
            library?.syncDeviceCollections()
        }
        playHistory.onRecorded = { [weak smartPlaylists, weak lyricsSearch, weak offline] in
            offline?.listeningChanged()
            smartPlaylists?.refresh()
            lyricsSearch?.invalidateIndex()
        }
        library.playSerial = { [weak player] in player?.playSerial ?? 0 }
        library.onPlayRadio = { [weak player] tracks, seed in
            let index = tracks.firstIndex(of: seed) ?? 0
            player?.play(tracks, at: index)
        }
        search.onPlayTrack = { [weak player] track in
            player?.playSong(track)
        }
        search.onResultsLoaded = { [weak library] tracks in
            library?.syncRatings(from: tracks)
        }

        observeLyricsSourceSettings()
        observeLyricsOffsetSetting()
        observeLyricsToolSettings()
        observeSearchSettings()
        observeArtistInfoSettings()
        observePCLink()
        observeOfflineSettings()
        observeLikedSongs()

        // Before the player: what it takes up again may be kept here.
        offline.open(directory.appendingPathComponent("offline", isDirectory: true))

        // Last, with everything that follows the player there. Lyrics that are
        // to be asked for wait until the song is played.
        player.restorePlaybackState()
        if let track = player.current, !track.isYouTubeMusic {
            lyrics.trackChanged(to: track, durationMs: player.durationMs)
            syncLyricsPlayback()
        }
    }

    /// Once per launch, however often the system makes a new window: taking up
    /// the sign-in again would stop what plays.
    public func start() async {
        guard !started else { return }
        started = true
        await pc.refresh()
        lyricsTools.pcLinkChanged()
        // a Keychain that takes its time holds nothing else up
        Task { [lastFm] in await lastFm.restore() }
        await account.restore()
        // Nothing is fetched as a guest while the account is on its way.
        offline.setReady(true)
        if !account.isSignedIn {
            library.refreshHome()
        }
    }

    /// Drives the player and keeps lyrics synchronized with the engine clock.
    public func tick() {
        player.tick()
        lastFm.follow()
        syncLyricsPlayback()
    }

    private func handleTrackChanged() {
        let track = player.current
        lyrics.trackChanged(to: track, durationMs: player.durationMs)
        lyricsFinder.trackChanged(to: track)
        syncLyricsPlayback()
        if let track, track.isYouTubeMusic, settings.youtubeHistory, !historyPause.paused {
            library.recordAccountHistory(for: track)
        }
    }

    private func syncLyricsPlayback() {
        lyrics.playbackUpdated(
            positionMs: player.positionMs,
            durationMs: player.durationMs,
            playing: player.state == .playing,
            loading: player.state == .loading,
            upcoming: player.upNext.map(\.track)
        )
    }

    private func observeLyricsSourceSettings() {
        guard alive else { return }
        withObservationTracking {
            _ = settings.wordLyrics
            _ = settings.externalLyricsEnabled
            _ = settings.externalLyricsForFiles
            _ = settings.externalLyricsOrder
            _ = settings.externalLyricsEnabledProviders
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.alive else { return }
                self.lyrics.settingsChanged()
                self.lyricsTools.settingsChanged()
                self.observeLyricsSourceSettings()
            }
        }
    }

    private func observeLyricsOffsetSetting() {
        guard alive else { return }
        withObservationTracking {
            _ = settings.lyricsGlobalOffsetMs
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.alive else { return }
                self.lyrics.updateActiveLine()
                self.observeLyricsOffsetSetting()
            }
        }
    }

    private func observeLyricsToolSettings() {
        guard alive else { return }
        withObservationTracking {
            _ = settings.smoothLyrics
            _ = settings.lyricsReading
            _ = settings.lyricsTranslation
            _ = settings.lyricsTranslationLanguage
            _ = settings.lyricsLookahead
            _ = settings.lyricsTimingMode
            _ = settings.lyricsTimingScope
            _ = settings.lyricsTimingPlace
            _ = settings.latinTimingModel
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.alive else { return }
                self.lyrics.refreshPrefetch()
                self.lyricsTools.settingsChanged()
                self.observeLyricsToolSettings()
            }
        }
    }

    private func observeSearchSettings() {
        guard alive else { return }
        withObservationTracking {
            _ = settings.saveSearchHistory
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.alive else { return }
                self.search.syncSaveSearchHistory()
                self.observeSearchSettings()
            }
        }
    }

    private func observeArtistInfoSettings() {
        guard alive else { return }
        withObservationTracking {
            _ = settings.artistInfo
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.alive else { return }
                self.artistInfo.refresh()
                self.observeArtistInfoSettings()
            }
        }
    }

    private func observeOfflineSettings() {
        guard alive else { return }
        withObservationTracking {
            _ = settings.offlineFormat
            _ = settings.offlinePodcastsSmall
            _ = settings.offlineSmart
            _ = settings.offlineSmartLiked
            _ = settings.offlineSmartMegabytes
            _ = settings.offlineWifiOnly
            _ = settings.wordLyrics
            _ = settings.externalLyricsEnabled
            _ = settings.externalLyricsOrder
            _ = settings.externalLyricsEnabledProviders
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.alive else { return }
                self.offline.settingsChanged()
                self.observeOfflineSettings()
            }
        }
    }

    /// Liked songs are among those kept by themselves, when that is wanted.
    private func observeLikedSongs() {
        guard alive else { return }
        withObservationTracking {
            _ = library.collection(.likedSongs).songs
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.alive else { return }
                if self.settings.offlineSmartLiked { self.offline.listeningChanged() }
                self.observeLikedSongs()
            }
        }
    }

    private func observePCLink() {
        guard alive else { return }
        withObservationTracking {
            _ = pc.name
            _ = pc.paired
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.alive else { return }
                self.lyricsTools.pcLinkChanged()
                self.observePCLink()
            }
        }
    }
}
