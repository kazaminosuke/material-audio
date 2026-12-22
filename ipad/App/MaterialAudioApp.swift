// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@main
struct MaterialAudioApp: App {
    @State private var model: AppModel
    @State private var audio: AudioController
    @StateObject private var receiver = Receiver()

    init() {
        let directory = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("MaterialAudio", isDirectory: true)
        // Only running out of threads or memory can stop the core starting.
        guard let bridge = CoreBridge() else { fatalError("the audio core did not start") }
        bridge.setLocale(Locale.preferredLanguages.first?.split(separator: "-").first.map(String.init) ?? "en")
        let engine = CorePlaybackEngine(
            bridge: bridge, musicDirectory: directory.appendingPathComponent("Music", isDirectory: true))
        let model = AppModel(
            directory: directory, catalog: YouTubeCatalog(bridge: bridge), engine: engine, session: bridge,
            secrets: KeychainSecrets(), aligner: PCLyricsAligner { try await NetworkStream.open(host: $0, port: $1) },
            extractor: CoreAudioExtractor(bridge: bridge), endpoint: { await pairedEndpoint() },
            embeddedLyrics: { LocalFiles.lyrics(of: $0) })
        let audio = AudioController(engine: engine)
        audio.attach(model)
        _model = State(initialValue: model)
        _audio = State(initialValue: audio)
    }

    var body: some Scene {
        WindowGroup {
            RootView(receiver: receiver)
                .environment(model)
                .onAppear {
                    // One thing plays at a time: the PC's audio, or this iPad's.
                    model.player.willStartAudio = { [receiver, audio] in
                        if receiver.active { receiver.stop() }
                        audio.activate()
                    }
                    // A saved PC reconnects on launch, as the pairing option
                    // says, unless something is already playing here.
                    receiver.pairing.restore(onLaunch: true) { [receiver] invitation in
                        if !model.player.isPlaying { receiver.connect(invitation) }
                    }
                }
                .task {
                    #if targetEnvironment(simulator)
                    if SmokeTest.wanted { return await SmokeTest.run(model) }
                    #endif
                    await model.account.restore()
                }
                .onReceive(receiver.$active) { active in
                    if active {
                        model.player.pause()
                        audio.clearNowPlaying()
                    }
                }
        }
    }
}

/// The PC saved by the receiver. Lyric timing listens on the next port.
@MainActor
func pairedEndpoint() async -> AlignEndpoint? {
    guard let invite = try? await PairingKeychain().read(), invite.port < UInt16.max else { return nil }
    return AlignEndpoint(host: invite.host, port: invite.port + 1, secret: invite.secret)
}

extension AppModel {
    /// The cover: beside an imported file, or on the service.
    func picture(of track: Track) -> URL? {
        track.isLocalFile ? library.pictureURL(of: track) : artworkAddress(track.artworkURL)
    }
}
