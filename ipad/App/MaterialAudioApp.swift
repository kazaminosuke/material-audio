// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@main
struct MaterialAudioApp: App {
    @State private var model: AppModel
    @State private var engine: DeviceAudioEngine
    @StateObject private var receiver = Receiver()
    private let catalog: DemoCatalog

    init() {
        let directory = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("MaterialAudio", isDirectory: true)
        let catalog = DemoCatalog()
        let engine = DeviceAudioEngine(musicDirectory: directory.appendingPathComponent("Music", isDirectory: true))
        let model = AppModel(
            directory: directory, catalog: catalog, engine: engine,
            aligner: PCLyricsAligner { try await NetworkStream.open(host: $0, port: $1) },
            extractor: DeviceAudioExtractor(), endpoint: { await pairedEndpoint() })
        engine.attach(model)
        self.catalog = catalog
        _model = State(initialValue: model)
        _engine = State(initialValue: engine)
    }

    var body: some Scene {
        WindowGroup {
            RootView(receiver: receiver, catalog: catalog)
                .environment(model)
                .onAppear {
                    // One thing plays at a time: the PC's audio, or this iPad's.
                    model.player.willStartAudio = { [receiver] in
                        if receiver.active { receiver.stop() }
                    }
                    // A saved PC reconnects on launch, as the pairing option
                    // says, unless something is already playing here.
                    receiver.pairing.restore(onLaunch: true) { [receiver] invitation in
                        if !model.player.isPlaying { receiver.connect(invitation) }
                    }
                }
                .onReceive(receiver.$active) { active in
                    if active {
                        model.player.pause()
                        engine.clearNowPlaying()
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
