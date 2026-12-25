// SPDX-License-Identifier: GPL-3.0-or-later
// The PC this iPad is paired with, for what it does beside playing through the
// iPad: handing over its YouTube Music sign-in, and timing lyrics.
import Foundation
import Observation

/// Where the app keeps the pairing: the receiver's Keychain item.
public protocol PairingSource: Sendable {
    /// The PC's service for this link, or nil while no PC is saved. Throws when
    /// the saved one cannot be read.
    func endpoint() async throws -> AlignEndpoint?
    func forget() async throws
}

@MainActor
@Observable
public final class PCLink {
    /// The saved PC. A pairing knows only its address.
    public private(set) var name = ""
    public var paired: Bool { !name.isEmpty }
    /// The PC's sign-in is asked for, or being checked.
    public private(set) var receiving = false
    /// The PC is asking its person whether the sign-in may be handed over.
    public private(set) var awaitingApproval = false
    /// Why the last thing asked of the link was not done, in words.
    public private(set) var problem = ""
    /// Whether this iPad is currently acting as the paired PC's speaker.
    public private(set) var speakerActive = false

    @ObservationIgnored public let aligner: RemoteLyricsAligner
    @ObservationIgnored private let account: Account
    @ObservationIgnored private let pairing: PairingSource
    @ObservationIgnored private var asking: Task<YouTubeSession, Error>?
    /// Called before forgetting the pairing, so an active speaker session stops first.
    @ObservationIgnored public var willForget: () -> Void = {}

    public init(account: Account, aligner: RemoteLyricsAligner, pairing: PairingSource) {
        self.account = account
        self.aligner = aligner
        self.pairing = pairing
    }

    /// Look which PC is saved: at the start, and when a pairing came or went.
    public func refresh() async {
        // One that cannot be read just now is not gone.
        do {
            name = (try await pairing.endpoint())?.host ?? ""
        } catch {}
    }

    /// For a request to the PC. Never log it.
    public func endpoint() async -> AlignEndpoint? { try? await pairing.endpoint() }

    /// Updated by the iOS receiver host when speaker playback starts or stops.
    public func setSpeakerActive(_ active: Bool) { speakerActive = active }

    /// Sign in with what the PC hands over once its person allows it there.
    /// False says why in `problem`.
    @discardableResult
    public func receiveSignIn() async -> Bool {
        guard !receiving else { return false }
        receiving = true
        problem = ""
        var port = Self.defaultPort
        defer {
            receiving = false
            awaitingApproval = false
            asking = nil
        }
        do {
            guard let endpoint = try await pairing.endpoint() else { throw AlignError.notPaired }
            name = endpoint.host
            port = endpoint.port
            let task = Task { [aligner, weak self] in
                try await aligner.session(endpoint: endpoint) { [weak self] in
                    Task { @MainActor [weak self] in
                        if self?.asking != nil { self?.awaitingApproval = true }
                    }
                }
            }
            asking = task
            let session = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            asking = nil
            awaitingApproval = false
            await account.signIn(session)
            problem = account.problem
            return account.isSignedIn && problem.isEmpty
        } catch is CancellationError {
        } catch {
            problem = Self.explanation(of: error, port: port)
        }
        // An account from before may still be signed in.
        return false
    }

    /// Stop asking. The PC takes its question away too.
    public func cancelSignIn() { asking?.cancel() }

    /// Take the pairing off this iPad. The PC keeps its own until told.
    @discardableResult
    public func forget() -> Task<Void, Never> {
        willForget()
        return Task {
            do {
                try await pairing.forget()
                name = ""
                problem = ""
            } catch {
                problem = tr("Could not remove the saved PC from the Keychain. Try again.")
            }
        }
    }

    public func clearProblem() { problem = "" }

    /// The port after the speaker's own, where the PC takes requests.
    public nonisolated static let defaultPort: UInt16 = 24864

    /// Nothing answered: what to look at, with the port that was tried.
    nonisolated static func unreachable(port: UInt16) -> String {
        tr("The PC does not answer on port %1/tcp. Check that both are on the same network, that the pairing is saved on the PC with requests from the iPad turned on, and that the PC’s firewall allows this port.",
           "\(port)")
    }

    nonisolated static func explanation(of error: Error, port: UInt16 = defaultPort) -> String {
        switch error as? AlignError {
        case .notPaired: return tr("Pair this iPad with the PC first.")
        case .unreachable: return unreachable(port: port)
        case .authentication:
            return tr("The PC did not accept the pairing. Save the pairing on the PC, or pair again.")
        case .refused("denied"):
            return tr("The PC did not allow it. Choose “Allow” on the PC when it asks. After a refusal, wait half a minute before trying again.")
        case .refused("noSignIn"): return tr("Sign in to YouTube Music on the PC first.")
        // a PC from before it asked by itself
        case .refused("notArmed"):
            return tr("Press “%1” on the PC first, then try again within two minutes.", tr("Share sign-in with the iPad"))
        case .refused, .invalidReply: return tr("The PC could not hand over its sign-in. Update Material Audio on both.")
        case .timedOut: return tr("The PC took too long.")
        case .disconnected: return tr("The connection to the PC broke.")
        case nil: return tr("Could not read the saved PC from the Keychain. Try again.")
        }
    }
}
