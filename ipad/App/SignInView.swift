// SPDX-License-Identifier: GPL-3.0-or-later
// Google's own sign-in page, only to obtain the session. Nothing is played or
// browsed here, and the page's data is thrown away when it closes: the session
// goes to the Keychain.
import SwiftUI
import WebKit

struct SignInView: View {
    var finished: (YouTubeSession) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if failed {
                    Notice(symbol: "wifi.exclamationmark", title: "Could not open the sign-in page",
                           detail: "Check the connection and try again.") { failed = false }
                } else {
                    SignInPage(failed: { failed = true }) { session in
                        finished(session)
                        dismiss()
                    }
                    .ignoresSafeArea(edges: .bottom)
                }
            }
            .navigationTitle("Sign in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

private struct SignInPage: UIViewRepresentable {
    var failed: () -> Void
    var finished: (YouTubeSession) -> Void

    static let address = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube"
        + "&continue=https%3A%2F%2Fmusic.youtube.com%2F")!

    func makeCoordinator() -> Coordinator { Coordinator(failed: failed, finished: finished) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // the site the core talks to is the desktop one
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        context.coordinator.view = view
        configuration.websiteDataStore.httpCookieStore.add(context.coordinator)
        view.load(URLRequest(url: Self.address))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
        view.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
        weak var view: WKWebView?
        private let failed: () -> Void
        private var finished: ((YouTubeSession) -> Void)?
        private var looking = false
        private var changed = false

        init(failed: @escaping () -> Void, finished: @escaping (YouTubeSession) -> Void) {
            self.failed = failed
            self.finished = finished
        }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) { look() }

        /// The last cookie may come after the page.
        nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            Task { @MainActor [weak self] in self?.look() }
        }

        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            // Only no connection: a page that went on to another one is no failure.
            let error = error as NSError
            if error.domain == NSURLErrorDomain && error.code != NSURLErrorCancelled { failed() }
        }

        func webViewWebContentProcessDidTerminate(_ view: WKWebView) { view.reload() }

        private func look() {
            guard finished != nil, let view else { return }
            // Google may end on another YouTube page than the one asked for.
            guard let host = view.url?.host, host == "youtube.com" || host.hasSuffix(".youtube.com"),
                  host != "accounts.youtube.com" else { return }
            if looking {
                changed = true
                return
            }
            looking = true
            Task { @MainActor in
                defer {
                    looking = false
                    if changed {
                        changed = false
                        look()
                    }
                }
                guard let agent = try? await view.evaluateJavaScript("navigator.userAgent") as? String else { return }
                let cookies = await view.configuration.websiteDataStore.httpCookieStore.allCookies()
                    .map { BrowserCookie(name: $0.name, value: $0.value, domain: $0.domain) }
                if let session = YouTubeSession(browser: cookies, userAgent: agent) {
                    let finish = finished
                    finished = nil
                    finish?(session)
                }
            }
        }
    }
}
