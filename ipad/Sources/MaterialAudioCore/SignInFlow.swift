// SPDX-License-Identifier: GPL-3.0-or-later
// Google's sign-in as the app goes through it: where it starts, which of its
// pages may open, how Universal Links are kept inside the web view, what the
// person is told on the way, and when there is a session. The web view
// (App/SignIn) reports what happens to it and shows the step; it decides
// nothing.
import Foundation
import Observation

@MainActor
@Observable
public final class SignInFlow {
    public enum Step: Equatable, Sendable {
        /// the two ways are offered: the PC's sign-in, or the page here
        case choice
        /// Google's page is open
        case page
        /// YouTube was reached: its cookies are awaited, its page is not shown
        case arriving
        /// the session was given out
        case finished
        /// YouTube was reached without an account
        case signedOut
        /// the page did not open
        case offline
    }

    /// Said above Google's page, which can still be used.
    public enum Advice: Equatable, Sendable {
        /// a passkey or security key is asked for, which only a browser can answer
        case passkey
        /// Google does not take sign-ins from this window
        case refused
    }

    /// Policy returned to `WKNavigationDelegate` for each navigation action.
    public enum NavigationDecision: Equatable, Sendable {
        /// Allow the navigation inside the web view.
        case allow
        /// Cancel the user-triggered navigation and re-load the same request
        /// programmatically via `WKWebView.load(_:)`. Programmatic loads carry
        /// WebKit's `ShouldNotAllow` external-URL policy, preventing Universal
        /// Links (YouTube Music / YouTube / Google apps) from hijacking sign-in.
        case reloadInPlace
        /// Drop the navigation (custom app schemes or inactive flow).
        case cancel
    }

    /// By way of YouTube's own sign-in address, as YouTube Music's button goes:
    /// that is what turns a Google sign-in into a YouTube one. Sent straight to
    /// YouTube Music, a person can arrive there without an account.
    public static let address = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&uilel=3"
        + "&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26app%3Ddesktop"
        + "%26next%3Dhttps%253A%252F%252Fmusic.youtube.com%252F")!

    public private(set) var step = Step.choice
    public private(set) var advice: Advice?
    /// Each one is a new page that knows nothing of the last.
    public private(set) var attempt = 0
    private var loaded = false
    /// True once a sign-in page has finished loading and can trigger user gestures
    /// (such as pressing "Next"), which WebKit would otherwise permit to launch
    /// Universal Links.
    @ObservationIgnored private var pageInteractive = false
    /// One-shot URL of a programmatic `WKWebView.load(_:)` we initiated so the
    /// immediate `decidePolicyFor` callback allows it without looping.
    @ObservationIgnored private var pendingProgrammaticURL: URL?
    /// Last URL allowed through a programmatic load; prevents an identical-URL
    /// redirect loop while the load is still in flight.
    @ObservationIgnored private var lastAllowedProgrammaticURL: URL?

    public init() {}

    /// Open Google's page, also to start again.
    public func begin() {
        attempt += 1
        step = .page
        advice = nil
        loaded = false
        pageInteractive = false
        pendingProgrammaticURL = Self.address
        lastAllowedProgrammaticURL = nil
    }

    /// Back to the two ways.
    public func reconsider() {
        step = .choice
        advice = nil
        loaded = false
        pageInteractive = false
        pendingProgrammaticURL = nil
        lastAllowedProgrammaticURL = nil
    }

    /// Whether the page, or a frame in it, may go there. An address made for
    /// another app is dropped: signing in needs none, and leaving ends it.
    public static func opens(_ url: URL?) -> Bool {
        switch url?.scheme?.lowercased() {
        case "https", "http", "about", "blob", "data": return true
        default: return false
        }
    }

    /// Hosts that installed YouTube / YouTube Music / Google iOS apps may claim
    /// through Apple Universal Links.
    public static func isUniversalLinkHost(_ host: String) -> Bool {
        let lowered = host.lowercased()
        return isYouTubeUniversalLinkHost(lowered)
            || lowered == "google.com"
            || lowered.hasSuffix(".google.com")
            || lowered == "g.co"
            || lowered == "goo.gl"
    }

    /// Arm the one-shot programmatic load gate before calling `WKWebView.load(_:)`
    /// (for example, from `WKUIDelegate.createWebViewWith` on `window.open`).
    public func prepareProgrammaticLoad(_ url: URL?) {
        pendingProgrammaticURL = url
        pageInteractive = false
    }

    /// Decide how the web view's navigation delegate must handle a navigation.
    /// Keeps all YouTube/Google hops and popups inside `WKWebView` without using
    /// private WebKit APIs and without losing POST request bodies or 302 cookies.
    public func decideNavigation(url: URL?, method: String? = "GET", isMainFrame: Bool = true,
                                 isPopup: Bool = false, isLinkActivated: Bool = false) -> NavigationDecision {
        guard step == .page || step == .arriving else { return .cancel }
        guard Self.opens(url), let url else { return .cancel }

        let scheme = url.scheme?.lowercased() ?? ""
        let isWebHTTP = scheme == "https" || scheme == "http"
        let isGet = (method ?? "GET").uppercased() == "GET"

        // Popups (`target="_blank"` / `window.open`): load HTTP(S) GET inline in
        // the same web view as a programmatic load; drop everything else.
        if isPopup {
            guard isWebHTTP && isGet else { return .cancel }
            pendingProgrammaticURL = url
            pageInteractive = false
            return .reloadInPlace
        }

        // Subframes (reCAPTCHA, BotGuard, etc.) cannot trigger Universal Links
        // and must not overwrite the main frame.
        if !isMainFrame { return .allow }

        // Non-HTTP main-frame schemes (`about:`, `blob:`, `data:`) never trigger Universal Links.
        if !isWebHTTP { return .allow }

        // Our own programmatic `WKWebView.load(_:)` arriving at `decidePolicyFor`:
        // WebKit already sets `ShouldNotAllow` on it, so allow it straight through.
        if pendingProgrammaticURL == url {
            pendingProgrammaticURL = nil
            lastAllowedProgrammaticURL = url
            moved(to: url)
            return .allow
        }

        // Never cancel and re-load a POST or non-GET request: `WKNavigationAction.request`
        // drops `httpBody` across WebKit IPC. Any 302 redirect after a POST arrives here
        // as a GET; YouTube Universal-Link hosts are still intercepted below.
        if !isGet {
            lastAllowedProgrammaticURL = nil
            pageInteractive = false
            moved(to: url)
            return .allow
        }

        // Guard against an identical-URL self-redirect loop while a programmatic load is in flight.
        if !pageInteractive && lastAllowedProgrammaticURL == url {
            moved(to: url)
            return .allow
        }

        let host = url.host?.lowercased() ?? ""
        // Always convert user-tapped links, any YouTube Universal-Link host
        // (`music.youtube.com`, `www.youtube.com`, `m.youtube.com`, `youtube.com`, `youtu.be`),
        // and post-interaction Google hops (e.g. pressing "Next" -> `CheckCookie`) into
        // a programmatic `WKWebView.load(_:)` so iOS never launches the YouTube Music app.
        // Mid-chain 302 hops on `accounts.google.com` / `accounts.youtube.com` while a
        // programmatic load is already running stay `.allow` so their 302 Set-Cookie headers
        // are never interrupted.
        let mustReload = isLinkActivated
            || Self.isYouTubeUniversalLinkHost(host)
            || (pageInteractive && Self.isUniversalLinkHost(host))

        if mustReload {
            pendingProgrammaticURL = url
            pageInteractive = false
            return .reloadInPlace
        }

        lastAllowedProgrammaticURL = nil
        moved(to: url)
        return .allow
    }

    /// The window is at another address, or on its way there. Google changes
    /// the address between its steps without loading a page.
    public func moved(to url: URL?) {
        guard step == .page || step == .arriving, let url, let host = url.host?.lowercased() else { return }
        let arrived = Self.isYouTube(host)
        if arrived != (step == .arriving) {
            step = arrived ? .arriving : .page
            loaded = false
        }
        advice = Self.advice(at: host, url.pathComponents)
    }

    /// The page at that address is all there.
    public func finishedLoading() {
        if step == .arriving {
            loaded = true
        } else if step == .page {
            pageInteractive = true
        }
        lastAllowedProgrammaticURL = nil
    }

    /// How long the session is awaited from now; nil while nothing is awaited.
    /// Its cookies come with the page, so once that is there it is not long.
    public var patience: Duration? { step == .arriving ? .seconds(loaded ? 3 : 25) : nil }

    /// That time is over.
    public func gaveUp() {
        if step == .arriving { step = .signedOut }
    }

    /// The session, once, as soon as YouTube is reached and its cookies are complete.
    public func session(in cookies: [BrowserCookie], userAgent: String) -> YouTubeSession? {
        guard step == .arriving, let session = YouTubeSession(browser: cookies, userAgent: userAgent) else { return nil }
        step = .finished
        pendingProgrammaticURL = nil
        lastAllowedProgrammaticURL = nil
        return session
    }

    /// The page could not be loaded. Going on to another one before it was
    /// there, or being stopped from it, is no failure.
    public func failed(_ error: Error) {
        guard step == .page || step == .arriving, let error = error as? URLError, error.code != .cancelled else { return }
        step = .offline
        pendingProgrammaticURL = nil
        lastAllowedProgrammaticURL = nil
    }

    /// YouTube itself, not the hops on the way that belong to the sign-in or
    /// ask the person something.
    private static func isYouTube(_ host: String) -> Bool {
        (host == "youtube.com" || host.hasSuffix(".youtube.com"))
            && host != "accounts.youtube.com" && host != "consent.youtube.com"
    }

    private static func isYouTubeUniversalLinkHost(_ host: String) -> Bool {
        if host == "youtu.be" || host.hasSuffix(".youtu.be") { return true }
        return isYouTube(host)
    }

    private static func advice(at host: String, _ path: [String]) -> Advice? {
        guard host == "accounts.google.com" else { return nil }
        let parts = path.map { $0.lowercased() }
        // /v3/signin/rejected, /signin/v2/deniedsigninrejected
        if parts.contains(where: { $0.hasSuffix("rejected") }) { return .refused }
        // /v3/signin/challenge/pk/presend, /v3/signin/challenge/sk/webauthn
        if let at = parts.firstIndex(of: "challenge"), at + 1 < parts.count,
           ["pk", "sk", "webauthn"].contains(parts[at + 1]) {
            return .passkey
        }
        return nil
    }
}
