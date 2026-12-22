// SPDX-License-Identifier: GPL-3.0-or-later
// Google's own sign-in page, only to obtain the session. Nothing is played or
// browsed here, and the page's data is thrown away when it closes: the session
// goes to the Keychain.
import SwiftUI
import WebKit

struct SignInView: View {
    var finished: (YouTubeSession) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SignInPage { session in
                finished(session)
                dismiss()
            }
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("Sign in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

private struct SignInPage: UIViewRepresentable {
    var finished: (YouTubeSession) -> Void

    static let address = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube"
        + "&continue=https%3A%2F%2Fmusic.youtube.com%2F")!

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // the site the core talks to is the desktop one
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: Self.address))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private var finished: ((YouTubeSession) -> Void)?
        init(finished: @escaping (YouTubeSession) -> Void) { self.finished = finished }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            // Google may end on another YouTube page than the one asked for.
            guard let host = view.url?.host, host == "youtube.com" || host.hasSuffix(".youtube.com"),
                  host != "accounts.youtube.com" else { return }
            Task { @MainActor in
                guard let agent = try? await view.evaluateJavaScript("navigator.userAgent") as? String else { return }
                let cookies = await view.configuration.websiteDataStore.httpCookieStore.allCookies()
                    .map { BrowserCookie(name: $0.name, value: $0.value, domain: $0.domain) }
                if let session = YouTubeSession(browser: cookies, userAgent: agent) {
                    finished?(session)
                    finished = nil
                }
            }
        }
    }
}
