// SPDX-License-Identifier: GPL-3.0-or-later
// The YouTube Music sign-in. The session is the account's cookies: it lives in
// the Keychain and in the core's memory, and is never logged or written
// anywhere else.
import Foundation
import Observation

public struct BrowserCookie: Sendable {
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
            let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            if domain == "youtube.com" || domain == "music.youtube.com" { kept[cookie.name] = cookie.value }
        }
        guard kept["SAPISID"] != nil || kept["__Secure-3PAPISID"] != nil, kept["LOGIN_INFO"] != nil,
              (10...250).contains(userAgent.utf8.count) else { return nil }
        self.init(cookies: kept, userAgent: userAgent)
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
public final class AccountModel {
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

    @ObservationIgnored private let host: SessionHost
    @ObservationIgnored private let catalog: CatalogService
    @ObservationIgnored private let store: SecretStore
    @ObservationIgnored private var generation = 0
    /// the account came or went: what it showed is stale
    @ObservationIgnored public var didChange: () -> Void = {}

    public init(host: SessionHost, catalog: CatalogService, store: SecretStore) {
        self.host = host
        self.catalog = catalog
        self.store = store
    }

    /// At launch, and to try again.
    public func restore() async {
        guard let data = try? store.read(),
              let session = try? JSONDecoder().decode(YouTubeSession.self, from: data) else { return }
        await use(session, saving: false)
    }

    public func signIn(_ session: YouTubeSession) async { await use(session, saving: true) }

    private func use(_ session: YouTubeSession, saving: Bool) async {
        generation += 1
        let ticket = generation
        state = .checking
        do {
            try await host.setSession(session.json)
            let info = try await catalog.account()
            guard generation == ticket else { return }
            if saving { try store.write(Data(session.json.utf8)) }
            state = .signedIn(info)
            didChange()
        } catch {
            guard generation == ticket else { return }
            let found = (error as? CoreError)?.catalogError ?? error as? CatalogError
            state = found == .unreachable ? .unreachable : found == .sessionExpired ? .expired : .failed
        }
    }

    public func signOut() async {
        generation += 1
        state = .signedOut
        try? store.delete()
        try? await host.setSession("")
        didChange()
    }
}
