// SPDX-License-Identifier: GPL-3.0-or-later
// Bridges the shared receiver/ pairing Keychain and Receiver audio stream
// into the iPad app's @Observable environment and MaterialAudioCore.PCLink.
import Combine
import Foundation
import Observation

/// Reads and clears the PC pairing stored by `receiver/Pairing.swift` (`PairingKeychain`).
/// SA01 (PC lyric timing & encrypted sign-in handoff) listens on `speakerPort + 1`.
struct KeychainPairingSource: PairingSource {
    private let keychain = PairingKeychain()

    func endpoint() async throws -> AlignEndpoint? {
        guard let invite = try await keychain.read(), invite.port < UInt16.max else { return nil }
        return AlignEndpoint(host: invite.host, port: invite.port + 1, secret: invite.secret)
    }

    func forget() async throws {
        try await keychain.forget()
    }

    func save(_ invite: Invitation) async throws {
        try await keychain.save(invite)
    }
}

/// Owns the single `receiver/` `Receiver` instance for the app, synchronizes
/// pairing & speaker state with `PCLink`, and coordinates exclusive audio
/// ownership with `AudioController` and `Player`.
@MainActor
@Observable
final class SpeakerHost {
    let receiver = Receiver()
    private(set) var active = false
    private(set) var state = ReceiverState.disconnected
    private(set) var endpoint = ""
    private(set) var savedAddress: String?

    @ObservationIgnored private let pairingSource = KeychainPairingSource()
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private weak var pc: PCLink?
    @ObservationIgnored private var attached = false

    init() {}

    /// Connects `Receiver` state to `PCLink` and `AudioController`. Safe to call once at startup.
    func attach(pc: PCLink, onActiveChanged: @escaping @MainActor (Bool) -> Void) {
        guard !attached else { return }
        attached = true
        self.pc = pc

        pc.willForget = { [weak self] in
            self?.disconnectAndClearStore()
        }

        receiver.$active
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isActive in
                guard let self else { return }
                self.active = isActive
                self.pc?.setSpeakerActive(isActive)
                onActiveChanged(isActive)
            }
            .store(in: &cancellables)

        receiver.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] next in
                self?.state = next
            }
            .store(in: &cancellables)

        receiver.$endpoint
            .receive(on: DispatchQueue.main)
            .sink { [weak self] next in
                self?.endpoint = next
            }
            .store(in: &cancellables)

        receiver.pairing.$savedAddress
            .receive(on: DispatchQueue.main)
            .sink { [weak self] address in
                guard let self else { return }
                self.savedAddress = address
                Task { @MainActor [weak self] in
                    await self?.pc?.refresh()
                }
            }
            .store(in: &cancellables)

        Task { await pc.refresh() }
    }

    /// Stops the PC speaker stream before local or YouTube Music playback starts.
    func stopIfActive() {
        if receiver.active { receiver.stop() }
    }

    /// Reconnects a previously saved speaker pairing at launch unless local music is already playing.
    func restoreOnLaunch(isLocalPlaying: @escaping @MainActor () -> Bool) {
        receiver.pairing.restore(onLaunch: true) { [weak self] invitation in
            if !isLocalPlaying() { self?.receiver.connect(invitation) }
        }
    }

    /// Refreshes the shared `PairingStore`'s saved address from the Keychain
    /// without starting a speaker connection.
    func refreshSavedPairing() {
        receiver.pairing.refreshSavedAddress()
    }

    /// Saves a scanned or manually entered PC pairing directly to the Keychain
    /// and updates `PCLink` so SA01 sign-in handoff and lyric timing work right away.
    func savePairing(_ invite: Invitation) async throws {
        try await pairingSource.save(invite)
        savedAddress = invite.address
        receiver.pairing.refreshSavedAddress()
        await pc?.refresh()
    }

    /// Saves a pairing and connects the PC speaker stream immediately.
    func pairAndConnect(_ invite: Invitation) async throws {
        try await savePairing(invite)
        receiver.pairing.begin(remember: true)
        receiver.connect(invite)
    }

    private func disconnectAndClearStore() {
        if receiver.active { receiver.stop() }
        receiver.pairing.forget()
        savedAddress = nil
    }
}
