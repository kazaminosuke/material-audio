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
    /// Why the last thing asked of the link was not done, in words.
    public private(set) var problem = ""
    /// Whether this iPad is currently acting as the paired PC's speaker.
    public private(set) var speakerActive = false

    @ObservationIgnored public let aligner: RemoteLyricsAligner
    @ObservationIgnored private let account: Account
    @ObservationIgnored private let pairing: PairingSource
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

    /// Sign in with what the PC hands over, which it does once and only just
    /// after its person asked it to. False says why in `problem`.
    @discardableResult
    public func receiveSignIn() async -> Bool {
        guard !receiving else { return false }
        receiving = true
        problem = ""
        defer { receiving = false }
        do {
            guard let endpoint = try await pairing.endpoint() else { throw AlignError.notPaired }
            name = endpoint.host
            await account.signIn(try await aligner.session(endpoint: endpoint))
            problem = account.problem
        } catch is CancellationError {
        } catch {
            problem = Self.explanation(of: error)
        }
        return account.isSignedIn && problem.isEmpty
    }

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

    static func explanation(of error: Error) -> String {
        let share = tr("Share sign-in with the iPad")
        switch error as? AlignError {
        case .notPaired: return tr("Pair this iPad with the PC first.")
        // The PC listens only once it was asked to share, or to time lyrics.
        case .unreachable: return tr("The PC does not answer. Press “%1” on it, and have both on the same network.", share)
        case .authentication: return tr("The PC did not accept the pairing. Pair again.")
        case .refused("notArmed"): return tr("Press “%1” on the PC first, then try again within two minutes.", share)
        case .refused, .invalidReply: return tr("The PC could not hand over its sign-in. Update Material Audio on both.")
        case .timedOut: return tr("The PC took too long.")
        case .disconnected: return tr("The connection to the PC broke.")
        case nil: return tr("Could not read the saved PC from the Keychain. Try again.")
        }
    }
}
