// SPDX-License-Identifier: GPL-3.0-or-later
// Embedded Google sign-in web view driven entirely by SignInFlow.
// Uses a non-persistent WKWebsiteDataStore (cookies are copied into the Keychain
// only upon verified sign-in, and all WebKit data is discarded on close) and
// suppresses iOS Universal Links via public WKNavigationDelegate + WKUIDelegate
// programmatic reloads so pressing "Next" never jumps to the YouTube Music app.
import SwiftUI
import WebKit

struct WebSignInSheet: UIViewRepresentable {
    var flow: SignInFlow
    var finished: (YouTubeSession) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(flow: flow, finished: finished)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // InnerTube talks to the desktop web surface; desktop mode also avoids
        // mobile app-banner redirects on YouTube.
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsLinkPreview = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator

        context.coordinator.attach(to: webView)
        configuration.websiteDataStore.httpCookieStore.add(context.coordinator)

        flow.prepareProgrammaticLoad(SignInFlow.address)
        webView.load(URLRequest(url: SignInFlow.address))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.detach(from: webView)
        webView.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
        weak var view: WKWebView?
        private let flow: SignInFlow
        private var finished: ((YouTubeSession) -> Void)?
        private var urlObservation: NSKeyValueObservation?
        private var attempt: Int
        private var reloadGeneration = 0
        private var looking = false
        private var changed = false
        /// the cookies are there and the page is not
        private var settling: Task<Void, Never>?

        init(flow: SignInFlow, finished: @escaping (YouTubeSession) -> Void) {
            self.flow = flow
            self.finished = finished
            self.attempt = flow.attempt
        }

        func attach(to webView: WKWebView) {
            view = webView
            attempt = flow.attempt
            // Google's sign-in SPA advances between email, password, passkey and
            // rejection screens via history.pushState without a full navigation.
            urlObservation = webView.observe(\.url, options: [.new]) { [weak self] _, change in
                let nextURL = change.newValue ?? nil
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.flow.moved(to: nextURL)
                    if self.flow.step == .arriving { self.look() }
                }
            }
        }

        func detach(from webView: WKWebView) {
            urlObservation?.invalidate()
            urlObservation = nil
            finished = nil
            settling?.cancel()
            settling = nil
            if view === webView { view = nil }
        }

        // MARK: - WKNavigationDelegate

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            preferences: WKWebpagePreferences,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
        ) {
            preferences.preferredContentMode = .desktop
            let url = navigationAction.request.url
            let isPopup = navigationAction.targetFrame == nil
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            let isLinkActivated = navigationAction.navigationType == .linkActivated

            switch flow.decideNavigation(
                url: url,
                method: navigationAction.request.httpMethod,
                isMainFrame: isMainFrame,
                isPopup: isPopup,
                isLinkActivated: isLinkActivated
            ) {
            case .cancel:
                decisionHandler(.cancel, preferences)

            case .reloadInPlace:
                // Cancel the user-gesture navigation before WebKit queries
                // LaunchServices for Universal Links, then re-load the exact
                // request programmatically, which opens no app links.
                let request = navigationAction.request
                let ticket = attempt
                reloadGeneration &+= 1
                let reloadToken = reloadGeneration
                decisionHandler(.cancel, preferences)
                Task { @MainActor [weak self, weak webView] in
                    guard let self, let webView, self.view === webView,
                          self.attempt == ticket,
                          self.reloadGeneration == reloadToken,
                          self.flow.step == .page || self.flow.step == .arriving else { return }
                    webView.load(request)
                }

            case .allow:
                decisionHandler(.allow, preferences)
                if flow.step == .arriving { look() }
            }
        }

        func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
            flow.moved(to: webView.url)
            if flow.step == .arriving { look() }
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            flow.committed(webView.url)
            if flow.step == .arriving { look() }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            flow.moved(to: webView.url)
            flow.finishedLoading()
            look()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            flow.failed(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            flow.failed(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard flow.step == .page || flow.step == .arriving else { return }
            let target = webView.url ?? SignInFlow.address
            flow.prepareProgrammaticLoad(target)
            webView.load(URLRequest(url: target))
        }

        // MARK: - WKUIDelegate

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil,
               SignInFlow.opens(navigationAction.request.url),
               let scheme = navigationAction.request.url?.scheme?.lowercased(),
               (scheme == "https" || scheme == "http"),
               (navigationAction.request.httpMethod ?? "GET").uppercased() == "GET" {
                flow.prepareProgrammaticLoad(navigationAction.request.url)
                webView.load(navigationAction.request)
            }
            return nil
        }

        // MARK: - WKHTTPCookieStoreObserver

        /// The last YouTube cookie may arrive slightly after the page finishes.
        nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            Task { @MainActor [weak self] in self?.look() }
        }

        private func look() {
            guard flow.step == .arriving, finished != nil, view != nil else { return }
            if looking {
                changed = true
                return
            }
            looking = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    self.looking = false
                    if self.changed {
                        self.changed = false
                        self.look()
                    }
                }
                guard self.flow.step == .arriving, self.finished != nil, let webView = self.view else { return }
                guard let agent = try? await webView.evaluateJavaScript("navigator.userAgent") as? String else { return }
                let rawCookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
                let cookies = rawCookies.map { BrowserCookie(name: $0.name, value: $0.value, domain: $0.domain) }
                if let session = self.flow.session(in: cookies, userAgent: agent) {
                    let callback = self.finished
                    self.finished = nil
                    webView.stopLoading()
                    callback?(session)
                } else if self.settling == nil, self.flow.awaitsPage(with: cookies, userAgent: agent) {
                    self.settling = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: SignInFlow.settling)
                        guard !Task.isCancelled, let self else { return }
                        self.settling = nil
                        self.flow.settle()
                        self.look()
                    }
                }
            }
        }
    }
}
