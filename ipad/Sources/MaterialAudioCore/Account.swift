// SPDX-License-Identifier: GPL-3.0-or-later
// The YouTube Music sign-in. The session is the account's cookies: it lives in
// the Keychain and in the core's memory, and is never logged or written
// anywhere else.
import Foundation
import Observation

public struct BrowserCookie: Equatable, Sendable {
    public var name: String
    public var value: String
    public var domain: String
    public init(name: String, value: String, domain: String) {
        self.name = name
        self.value = value
        self.domain = domain
    }
}

public struct YouTubeSession: Codable, Equatable, Sendable {
    public var cookies: [String: String]
    public var userAgent: String

    /// The cookies the core accepts, which are the ones the PC's sign-in keeps.
    static let names: Set<String> = [
        "APISID", "HSID", "SAPISID", "SID", "SIDCC", "SSID", "LOGIN_INFO", "PREF", "VISITOR_INFO1_LIVE",
        "VISITOR_PRIVACY_METADATA", "YSC", "__Secure-ROLLOUT_TOKEN", "__Secure-YNID", "__Secure-1PAPISID",
        "__Secure-1PSID", "__Secure-1PSIDCC", "__Secure-1PSIDTS", "__Secure-3PAPISID", "__Secure-3PSID",
        "__Secure-3PSIDCC", "__Secure-3PSIDTS",
    ]

    public init(cookies: [String: String], userAgent: String) {
        self.cookies = cookies
        self.userAgent = userAgent
    }

    /// From a browser's cookies, once they belong to a signed-in YouTube.
    public init?(browser cookies: [BrowserCookie], userAgent: String) {
        var kept: [String: String] = [:]
        for cookie in cookies where Self.names.contains(cookie.name) && !cookie.value.isEmpty {
            let lowered = cookie.domain.lowercased()
            let domain = lowered.hasPrefix(".") ? String(lowered.dropFirst()) : lowered
            if domain == "music.youtube.com" || (domain == "youtube.com" && kept[cookie.name] == nil) {
                kept[cookie.name] = cookie.value
            }
        }
        guard kept["SAPISID"] != nil || kept["__Secure-3PAPISID"] != nil, kept["LOGIN_INFO"] != nil,
              (10...250).contains(userAgent.utf8.count) else { return nil }
        self.init(cookies: kept, userAgent: Self.completed(userAgent))
    }

    /// A web view that stands in for a desktop names WebKit but no browser, and
    /// YouTube Music answers that with its "browser not supported" page, which
    /// carries no account: every fresh sign-in then looked expired. Safari's own
    /// name on the same engine ends with these two words.
    static func completed(_ userAgent: String) -> String {
        guard userAgent.contains("AppleWebKit/"), userAgent.hasSuffix("(KHTML, like Gecko)") else { return userAgent }
        return userAgent + " Version/18.5 Safari/605.1.15"
    }

    var json: String {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

/// The Keychain on an iPad.
public protocol SecretStore: Sendable {
    func read() throws -> Data?
    func write(_ data: Data) throws
    func delete() throws
}

/// The part of the core that takes a session.
public protocol SessionHost: Sendable {
    func setSession(_ json: String) async throws
}

extension CoreBridge: SessionHost {}

@MainActor
@Observable
public final class Account {
    public enum State: Equatable, Sendable {
        case signedOut
        case checking
        case signedIn(AccountInfo)
        /// a saved sign-in could not be checked; it is kept
        case unreachable
        /// the service no longer accepts it
        case expired
        case failed
    }

    public private(set) var state = State.signedOut
    public var isSignedIn: Bool { if case .signedIn = state { return true }; return false }
    public var info: AccountInfo? { if case let .signedIn(info) = state { return info }; return nil }
    /// What is wrong, in words; empty when nothing is.
    public var problem: String {
        switch state {
        case .signedOut, .checking, .signedIn: return ""
        case .unreachable: return tr("Could not check the sign-in. It is kept.")
        case .expired: return tr("Your sign-in has expired. Sign in again.")
        case .failed: return tr("Could not sign in.")
        }
    }

    @ObservationIgnored private let host: SessionHost
    @ObservationIgnored private let store: SecretStore
    @ObservationIgnored private let whose: @Sendable () async throws -> AccountInfo
    @ObservationIgnored private var generation = 0
    /// what `didChange` was last called with
    @ObservationIgnored private var announced = false
    /// a new sign-in that could not be checked yet, and so is not saved
    @ObservationIgnored private var unsaved: YouTubeSession?
    /// the account came or went: what it showed is stale
    @ObservationIgnored public var didChange: () -> Void = {}
    /// what goes through the account is about to lose it
    @ObservationIgnored public var willSignOut: () -> Void = {}

    /// `whose` asks the service, with the session the host was given.
    public init(host: SessionHost, store: SecretStore, whose: @escaping @Sendable () async throws -> AccountInfo) {
        self.host = host
        self.store = store
        self.whose = whose
    }

    /// The saved sign-in, at launch.
    public func restore() async {
        let ticket = generation
        // The Keychain may take its time, which the first screen should not wait for.
        let read = await Task.detached { [store] in Result { try store.read() } }.value
        guard generation == ticket else { return }
        switch read {
        case .failure:
            state = .unreachable
        case let .success(data):
            guard let data, let session = try? JSONDecoder().decode(YouTubeSession.self, from: data) else {
                state = .signedOut
                return
            }
            await use(session, saving: false)
        }
    }

    /// Check again what could not be checked.
    public func retry() async {
        if let unsaved { await use(unsaved, saving: true) } else { await restore() }
    }

    public func signIn(_ session: YouTubeSession) async { await use(session, saving: true) }

    private func use(_ session: YouTubeSession, saving: Bool) async {
        generation += 1
        let ticket = generation
        state = .checking
        unsaved = saving ? session : nil
        var taken = false
        do {
            try await host.setSession(session.json)
            taken = true
            let info = try await whose()
            guard generation == ticket else { return }
            if saving { try store.write(Data(session.json.utf8)) }
            unsaved = nil
            state = .signedIn(info)
            announce()
        } catch {
            guard generation == ticket else { return }
            let found = (error as? CoreError)?.catalogError ?? error as? CatalogError
            if found == .unreachable {
                state = .unreachable
                // Switching gave up the account from before.
                if announced { announce() }
                return
            }
            unsaved = nil
            if taken {
                // The core must not go on as an account that is not shown.
                try? await host.setSession("")
                guard generation == ticket else { return }
            }
            // A saved one is still there, to be tried again or removed.
            state = found == .sessionExpired ? .expired : saving ? .failed : .unreachable
            if announced { announce() }
        }
    }

    public func signOut() async {
        willSignOut()
        generation += 1
        unsaved = nil
        state = .signedOut
        try? store.delete()
        try? await host.setSession("")
        announce()
    }

    private func announce() {
        announced = isSignedIn
        didChange()
    }
}
