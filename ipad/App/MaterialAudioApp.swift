// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@main
@MainActor
struct MaterialAudioApp: App {
    @State private var app: AppModel
    @State private var ui: UiState
    @State private var theme: Theme
    @State private var playerStyle: PlayerStyle
    @State private var speaker: SpeakerHost
    @State private var audio: AudioController
    @State private var recognizer: MicrophoneRecognizer
    private let bridge: CoreBridge

    init() {
        // A connection iOS closed while the app was suspended is an error to
        // the one writing to it, not the end of the app.
        signal(SIGPIPE, SIG_IGN)

        var directory = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("MaterialAudio", isDirectory: true)
        let cacheDirectory = (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("MaterialAudio", isDirectory: true)

        #if DEBUG
        if DemoLibrary.wanted { directory = DemoLibrary.directory() }
        #endif

        // Only running out of threads or memory can stop the core starting.
        guard let bridge = CoreBridge() else { fatalError("the audio core did not start") }
        self.bridge = bridge

        let settings = Settings(directory: directory)
        // The app has no volume of its own to turn up again any more, so one
        // that was turned down before must not stay.
        settings.volume = 1
        #if DEBUG
        if DemoLibrary.wanted { DemoLibrary.prepare(settings) }
        #endif
        Self.applyLanguage(settings.language, bridge: bridge)

        let errors = Errors()
        let localFiles = LocalFiles(directory: directory, errors: errors)
        let engine = CorePlaybackEngine(bridge: bridge, fileURL: { [weak localFiles] in localFiles?.url(of: $0) })
        let aligner = PCLyricsAligner { try await NetworkStream.open(host: $0, port: $1) }

        var catalog: any CatalogService = YouTubeCatalog(bridge: bridge)
        var session: any SessionHost = bridge
        var secrets: any SecretStore = KeychainSecrets()
        var pairing: any PairingSource = KeychainPairingSource()
        var offlineService: (any OfflineService)? = bridge
        var lastFmSecrets: any SecretStore = KeychainSecrets(service: "org.swiftify.materialaudio.lastfm")
        #if DEBUG
        if DemoLibrary.wanted {
            catalog = DemoCatalog(signedIn: DemoLibrary.signedIn, folder: directory)
            session = DemoSession()
            secrets = DemoSecrets(signedIn: DemoLibrary.signedIn)
            pairing = DemoPairing()
            lastFmSecrets = DemoSecrets()
            offlineService = nil
        }
        #endif

        let model = AppModel(
            directory: directory,
            cacheDirectory: cacheDirectory,
            settings: settings,
            errors: errors,
            localFiles: localFiles,
            catalog: catalog,
            engine: engine,
            soundOutput: bridge,
            analysisSource: bridge,
            lyricsProvider: CoreLyricsProviderClient(bridge: bridge),
            session: session,
            secrets: secrets,
            aligner: aligner,
            pairing: pairing,
            audioSource: CoreAudioExtractor(bridge: bridge),
            lastFmService: bridge,
            offlineService: offlineService,
            lastFmSecrets: lastFmSecrets
        )

        ArtworkLoader.shared.setSaved(model.offline.covers)
        model.offline.onCoversChanged = { ArtworkLoader.shared.setSaved($0) }
        OfflineNetwork.shared.watch(model.offline)

        let ui = UiState()
        model.search.onOpenPage = { [weak ui] page in ui?.open(page) }
        model.lyricsTools.setAppLanguage(Self.resolveTranslationBaseLanguage(settings.language))

        let systemDark = UITraitCollection.current.userInterfaceStyle != .light
        let theme = Theme(settings: model.settings, systemDark: systemDark)
        let playerStyle = PlayerStyle(theme: theme)
        theme.onSchemeChanged = { [weak playerStyle] in playerStyle?.syncTheme() }

        let speaker = SpeakerHost()
        let audio = AudioController(engine: engine)
        audio.attach(model)
        let recognizer = MicrophoneRecognizer(
            bridge: bridge,
            player: model.player,
            audio: audio,
            locale: { MaterialAudioApp.resolveLanguage(model.settings.language) }
        )

        #if DEBUG
        if DemoLibrary.wanted {
            let songs = directory
            Task { await DemoLibrary.fill(model, ui, in: songs) }
        }
        #endif

        _app = State(initialValue: model)
        _ui = State(initialValue: ui)
        _theme = State(initialValue: theme)
        _playerStyle = State(initialValue: playerStyle)
        _speaker = State(initialValue: speaker)
        _audio = State(initialValue: audio)
        _recognizer = State(initialValue: recognizer)
    }

    var body: some Scene {
        WindowGroup {
            AppRootContainer(bridge: bridge, audio: audio)
                .environment(app)
                .environment(ui)
                .environment(theme)
                .environment(playerStyle)
                .environment(speaker)
                .environment(recognizer)
        }
        .commands {
            MacMenuBar(
                app: app,
                ui: ui,
                onFind: {
                    let hasInPageFilter: Bool
                    switch ui.page {
                    case .search, .savedSongs, .likedSongs, .playlist:
                        hasInPageFilter = true
                    default:
                        hasInPageFilter = false
                    }
                    if !hasInPageFilter {
                        ui.show(.search)
                    }
                    ui.requestSearchFocus()
                },
                onCatalogueSearch: {
                    ui.show(.search)
                    ui.requestSearchFocus()
                }
            )
        }
    }

    static func resolveLanguage(_ setting: String) -> String {
        switch setting {
        case "en":
            return "en"
        case "ja":
            return "ja"
        default:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            return preferred.hasPrefix("ja") ? "ja" : "en"
        }
    }

    static func resolveTranslationBaseLanguage(_ setting: String) -> String {
        let trimmed = setting.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return Locale.preferredLanguages.first ?? Strings.language
    }

    static func applyLanguage(_ setting: String, bridge: CoreBridge) {
        let code = resolveLanguage(setting)
        let catalogues: [URL]
        if code == "ja" {
            catalogues = [
                Bundle.main.url(forResource: "ja", withExtension: "json"),
                Bundle.main.url(forResource: "ja-ipad", withExtension: "json"),
            ].compactMap { $0 }
        } else {
            catalogues = []
        }
        Strings.use(language: code, catalogues: catalogues)
        bridge.setLocale(code)
    }
}

/// Bridges SwiftUI environment signals (system color scheme, language reloads,
/// artwork tinting, speaker handoff, lifecycle flush) into `MainView`.
private struct AppRootContainer: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(Theme.self) private var theme
    @Environment(PlayerStyle.self) private var playerStyle
    @Environment(SpeakerHost.self) private var speaker
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    let bridge: CoreBridge
    let audio: AudioController

    @State private var languageRevision = 0
    @State private var launched = false

    private var preferredScheme: ColorScheme? {
        switch app.settings.themeMode {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }

    private var stillness: Stillness {
        Stillness(
            reduceMotion: app.settings.reduceMotion,
            performance: app.settings.performanceMode,
            noShapes: app.settings.noShapes
        )
    }

    var body: some View {
        MainView()
            .id(languageRevision)
            .environment(\.scheme, theme.colors)
            .environment(\.stillness, stillness)
            .preferredColorScheme(preferredScheme)
            .onAppear {
                guard !launched else { return }
                launched = true
                theme.updateSystemColorScheme(colorScheme == .dark)
                theme.reload(settings: app.settings)
                playerStyle.updateArtwork(app.player.current?.artworkURL, crossfadeMs: 0)

                // One thing plays at a time: the PC's audio, or this iPad's.
                speaker.attach(pc: app.pc) { [audio] isSpeaker in
                    audio.isSpeaker = isSpeaker
                }
                app.player.willStartAudio = { [speaker, audio] in
                    speaker.stopIfActive()
                    audio.activate()
                }
                // A saved PC reconnects on launch unless something is already playing here.
                speaker.restoreOnLaunch { [app] in
                    app.player.playing
                }
                // Not the window's task: startup continues even if a scene closes.
                Task { await app.start() }
            }
            .onChange(of: colorScheme) { _, next in
                theme.updateSystemColorScheme(next == .dark)
            }
            .onChange(of: app.settings.themeMode) { _, _ in
                theme.reload(settings: app.settings)
            }
            .onChange(of: app.settings.themeSource) { _, _ in
                theme.reload(settings: app.settings)
            }
            .onChange(of: app.settings.language) { _, next in
                MaterialAudioApp.applyLanguage(next, bridge: bridge)
                app.lyricsTools.setAppLanguage(MaterialAudioApp.resolveTranslationBaseLanguage(next))
                app.stats.refresh()
                app.artistInfo.refresh()
                languageRevision += 1
            }
            .onChange(of: app.player.current?.artworkURL) { _, nextURL in
                playerStyle.updateArtwork(nextURL, crossfadeMs: app.player.crossfadeMs)
            }
            .onChange(of: scenePhase) { _, phase in
                OfflineNetwork.shared.setInBackground(phase == .background)
                if phase == .background {
                    app.player.flushListen()
                }
                if phase != .active {
                    app.player.savePlaybackState()
                }
                if phase != .inactive {
                    app.lyricsTools.setInBackground(phase == .background)
                }
            }
    }
}
