// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import MaterialAudioCore

@MainActor
final class SignInFlowTests: XCTestCase {
    private let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)"
    private var validCookies: [BrowserCookie] {
        [
            BrowserCookie(name: "SAPISID", value: "sapi", domain: ".youtube.com"),
            BrowserCookie(name: "LOGIN_INFO", value: "login", domain: ".youtube.com"),
        ]
    }

    func testInitialStateBeginAndReconsider() {
        let flow = SignInFlow()
        XCTAssertEqual(flow.step, .choice)
        XCTAssertNil(flow.advice)
        XCTAssertEqual(flow.attempt, 0)
        XCTAssertNil(flow.patience)

        flow.begin()
        XCTAssertEqual(flow.step, .page)
        XCTAssertEqual(flow.attempt, 1)
        XCTAssertNil(flow.advice)

        flow.reconsider()
        XCTAssertEqual(flow.step, .choice)
        XCTAssertNil(flow.advice)

        flow.begin()
        XCTAssertEqual(flow.step, .page)
        XCTAssertEqual(flow.attempt, 2)
    }

    func testSchemeFilteringDropsExternalAppSchemes() {
        for allowed in [
            "https://accounts.google.com/ServiceLogin",
            "HTTP://example.com/",
            "about:blank",
            "blob:https://accounts.google.com/123",
            "data:text/html,ok",
        ] {
            XCTAssertTrue(SignInFlow.opens(URL(string: allowed)), allowed)
        }

        XCTAssertFalse(SignInFlow.opens(nil))
        for blocked in [
            "youtubemusic://watch?v=abc",
            "youtube://www.youtube.com/",
            "vnd.youtube://abc",
            "googleapp://open",
            "googlechrome://music.youtube.com/",
            "intent://music.youtube.com/#Intent;end",
            "itms-apps://itunes.apple.com/app/id1017492454",
            "mailto:test@example.com",
            "tel:123456",
            "file:///etc/passwd",
        ] {
            let url = URL(string: blocked)
            XCTAssertFalse(SignInFlow.opens(url), blocked)
        }

        let flow = SignInFlow()
        flow.begin()
        XCTAssertEqual(flow.decideNavigation(url: URL(string: "youtubemusic://open")), .cancel)
        XCTAssertEqual(flow.decideNavigation(url: URL(string: "vnd.youtube://abc")), .cancel)
        XCTAssertEqual(flow.decideNavigation(url: URL(string: "googleapp://signin")), .cancel)
    }

    func testUniversalLinkPreventionAcrossNextPressAndYouTubeRedirects() {
        let flow = SignInFlow()
        flow.begin()

        // 1. Initial programmatic load of SignInFlow.address is allowed once and starts
        //    a protected provisional programmatic chain (no app links).
        XCTAssertEqual(flow.decideNavigation(url: SignInFlow.address), .allow)
        XCTAssertEqual(flow.step, .page)

        // 2. Initial server 302 on accounts.google.com stays .allow (preserves 302 Set-Cookie).
        let identifierURL = URL(string: "https://accounts.google.com/v3/signin/identifier?service=youtube")!
        XCTAssertEqual(flow.decideNavigation(url: identifierURL), .allow)
        flow.committed(identifierURL)
        flow.finishedLoading()

        // 3. User presses "Next" (次へ): GET navigation on accounts.google.com is converted
        //    ONCE to a programmatic reload so WebKit opens no Universal Links.
        let checkCookieURL = URL(string: "https://accounts.google.com/CheckCookie?continue=https%3A%2F%2Fwww.youtube.com%2Fsignin")!
        XCTAssertEqual(flow.decideNavigation(url: checkCookieURL), .reloadInPlace)
        // Immediate programmatic callback for CheckCookie is allowed and enters the protected chain.
        XCTAssertEqual(flow.decideNavigation(url: checkCookieURL), .allow)

        // 4. Mid-chain 302 hops (CheckCookie -> SetSID -> www.youtube.com/signin -> music.youtube.com)
        //    all inherit WebKit's no-app-links policy from the programmatic load and MUST stay `.allow`
        //    so one-time sign-in tokens and Set-Cookie chains are never broken or looped.
        let setSIDURL = URL(string: "https://accounts.youtube.com/accounts/SetSID?osidt=123")!
        XCTAssertEqual(flow.decideNavigation(url: setSIDURL), .allow)
        XCTAssertEqual(flow.step, .page)

        let ytSigninURL = URL(string: "https://www.youtube.com/signin?action_handle_signin=true&app=desktop&next=https%3A%2F%2Fmusic.youtube.com%2F")!
        XCTAssertEqual(flow.decideNavigation(url: ytSigninURL), .allow)
        XCTAssertEqual(flow.step, .arriving)

        let ytmURL = URL(string: "https://music.youtube.com/")!
        XCTAssertEqual(flow.decideNavigation(url: ytmURL), .allow)
        XCTAssertEqual(flow.step, .arriving)

        // 5. After commit/finish, any new user-triggered or post-commit navigation to a
        //    YouTube Universal-Link host is converted once to `.reloadInPlace`.
        flow.committed(ytmURL)
        XCTAssertEqual(flow.decideNavigation(url: URL(string: "https://m.youtube.com/")!), .reloadInPlace)
        XCTAssertEqual(flow.decideNavigation(url: URL(string: "https://m.youtube.com/")!), .allow)

        flow.committed(URL(string: "https://m.youtube.com/")!)
        XCTAssertEqual(flow.decideNavigation(url: URL(string: "https://youtu.be/dQw4w9WgXcQ")!), .reloadInPlace)
    }

    func testLoopBreakerPreventsMultiHopReloadInfiniteLoops() {
        let flow = SignInFlow()
        flow.begin()
        _ = flow.decideNavigation(url: SignInFlow.address)
        flow.committed(SignInFlow.address)

        // Repeated ping-pong hops without committing must never reload the same URL twice.
        let hopA = URL(string: "https://www.youtube.com/signin?step=1")!
        let hopB = URL(string: "https://music.youtube.com/?hl=ja")!
        XCTAssertEqual(flow.decideNavigation(url: hopA), .reloadInPlace)
        // Suppose an unexpected redirect arrives before the programmatic load starts:
        XCTAssertEqual(flow.decideNavigation(url: hopB), .reloadInPlace)
        // Bouncing back to hopA without a commit is allowed through instead of looping.
        XCTAssertEqual(flow.decideNavigation(url: hopA), .allow)
    }

    func testPostFormSubmissionsAndSubframesAreNotClobbered() {
        let flow = SignInFlow()
        flow.begin()
        _ = flow.decideNavigation(url: SignInFlow.address)
        flow.finishedLoading()

        // POST form submission must be allowed directly (reloading drops httpBody).
        let postURL = URL(string: "https://accounts.google.com/v3/signin/challenge/pwd")!
        XCTAssertEqual(flow.decideNavigation(url: postURL, method: "POST"), .allow)

        // Even after a POST, landing on music.youtube.com via 302 GET is still neutralized!
        let ytmURL = URL(string: "https://music.youtube.com/")!
        XCTAssertEqual(flow.decideNavigation(url: ytmURL, method: "GET"), .reloadInPlace)
        XCTAssertEqual(flow.decideNavigation(url: ytmURL, method: "GET"), .allow)

        // Subframes (reCAPTCHA / BotGuard) must stay .allow and never reload the main frame.
        let iframeURL = URL(string: "https://www.google.com/recaptcha/api2/anchor")!
        XCTAssertEqual(flow.decideNavigation(url: iframeURL, method: "GET", isMainFrame: false), .allow)

        // Non-HTTP main-frame schemes never trigger Universal Links.
        XCTAssertEqual(flow.decideNavigation(url: URL(string: "about:blank")!), .allow)
    }

    func testPopupsAndUserTappedLinksStayInsideWebView() {
        let flow = SignInFlow()
        flow.begin()
        _ = flow.decideNavigation(url: SignInFlow.address)

        // target="_blank" popup to music.youtube.com reloads in place in the same web view.
        let popupURL = URL(string: "https://music.youtube.com/library")!
        XCTAssertEqual(flow.decideNavigation(url: popupURL, method: "GET", isMainFrame: true, isPopup: true), .reloadInPlace)
        XCTAssertEqual(flow.decideNavigation(url: popupURL, method: "GET", isMainFrame: true, isPopup: false), .allow)
        XCTAssertEqual(flow.step, .arriving)

        // Non-GET or custom-scheme popups are cancelled.
        XCTAssertEqual(flow.decideNavigation(url: popupURL, method: "POST", isPopup: true), .cancel)
        XCTAssertEqual(flow.decideNavigation(url: URL(string: "youtubemusic://open"), isPopup: true), .cancel)

        // User-tapped links on any HTTP(S) domain reload programmatically to suppress Universal Links.
        let helpURL = URL(string: "https://support.google.com/accounts/answer/123")!
        XCTAssertEqual(flow.decideNavigation(url: helpURL, isLinkActivated: true), .reloadInPlace)
        XCTAssertEqual(flow.decideNavigation(url: helpURL, isLinkActivated: false), .allow)

        // Explicit prepareProgrammaticLoad (used by WKUIDelegate.createWebViewWith) allows its target once.
        let createdURL = URL(string: "https://accounts.google.com/AccountChooser")!
        flow.prepareProgrammaticLoad(createdURL)
        XCTAssertEqual(flow.decideNavigation(url: createdURL), .allow)
    }

    func testInactiveFlowCancelsNavigations() {
        let flow = SignInFlow()
        XCTAssertEqual(flow.decideNavigation(url: SignInFlow.address), .cancel)

        flow.begin()
        flow.moved(to: URL(string: "https://music.youtube.com/"))
        flow.finishedLoading()
        XCTAssertNotNil(flow.session(in: validCookies, userAgent: userAgent))
        XCTAssertEqual(flow.step, .finished)
        XCTAssertEqual(flow.decideNavigation(url: URL(string: "https://music.youtube.com/")), .cancel)
    }

    func testAdviceDetectsPasskeySecurityKeyAndRefusedScreens() {
        let flow = SignInFlow()
        flow.begin()

        flow.moved(to: URL(string: "https://accounts.google.com/v3/signin/challenge/pk/presend"))
        XCTAssertEqual(flow.advice, .passkey)

        flow.moved(to: URL(string: "https://accounts.google.com/v3/signin/challenge/sk/webauthn"))
        XCTAssertEqual(flow.advice, .passkey)

        flow.moved(to: URL(string: "https://accounts.google.com/v3/signin/challenge/webauthn"))
        XCTAssertEqual(flow.advice, .passkey)

        flow.moved(to: URL(string: "https://accounts.google.com/v3/signin/challenge/pwd"))
        XCTAssertNil(flow.advice)

        flow.moved(to: URL(string: "https://accounts.google.com/v3/signin/rejected"))
        XCTAssertEqual(flow.advice, .refused)

        flow.moved(to: URL(string: "https://accounts.google.com/signin/v2/deniedsigninrejected"))
        XCTAssertEqual(flow.advice, .refused)

        // Non-Google host clears advice.
        flow.moved(to: URL(string: "https://accounts.youtube.com/accounts/SetSID"))
        XCTAssertNil(flow.advice)
    }

    func testArrivalPatienceSessionCompletionAndReturnToGoogle() {
        let flow = SignInFlow()
        flow.begin()

        // Intermediate YouTube auth/consent hosts do not trigger arrival.
        flow.moved(to: URL(string: "https://accounts.youtube.com/accounts/SetSID"))
        XCTAssertEqual(flow.step, .page)
        XCTAssertNil(flow.patience)
        XCTAssertNil(flow.session(in: validCookies, userAgent: userAgent))

        flow.moved(to: URL(string: "https://consent.youtube.com/m"))
        XCTAssertEqual(flow.step, .page)

        // Arriving at music.youtube.com starts the 25s wait, then 3s after page finish.
        flow.moved(to: URL(string: "https://music.youtube.com/"))
        XCTAssertEqual(flow.step, .arriving)
        XCTAssertEqual(flow.patience, .seconds(25))

        flow.finishedLoading()
        XCTAssertEqual(flow.patience, .seconds(3))

        // Bouncing back to Google returns to .page and resets patience.
        flow.moved(to: URL(string: "https://accounts.google.com/AccountChooser"))
        XCTAssertEqual(flow.step, .page)
        XCTAssertNil(flow.patience)

        // Returning to YouTube, the cookies wait for the page, which may bring more of them.
        flow.moved(to: URL(string: "https://music.youtube.com/"))
        XCTAssertEqual(flow.step, .arriving)
        XCTAssertFalse(flow.awaitsPage(with: [], userAgent: userAgent))
        XCTAssertTrue(flow.awaitsPage(with: validCookies, userAgent: userAgent))
        XCTAssertNil(flow.session(in: validCookies, userAgent: userAgent))
        flow.finishedLoading()
        XCTAssertFalse(flow.awaitsPage(with: validCookies, userAgent: userAgent))
        let first = flow.session(in: validCookies, userAgent: userAgent)
        XCTAssertEqual(first?.cookies["SAPISID"], "sapi")
        XCTAssertEqual(flow.step, .finished)
        XCTAssertNil(flow.patience)
        XCTAssertNil(flow.session(in: validCookies, userAgent: userAgent))
    }

    func testSessionIsTakenWithoutAPageThatNeverFinishes() {
        let flow = SignInFlow()
        flow.settle()
        XCTAssertEqual(flow.step, .choice)
        flow.begin()
        flow.moved(to: URL(string: "https://music.youtube.com/"))
        XCTAssertNil(flow.session(in: validCookies, userAgent: userAgent))
        flow.settle()
        XCTAssertNotNil(flow.session(in: validCookies, userAgent: userAgent))
        XCTAssertEqual(flow.step, .finished)
    }

    func testTimeoutErrorCancellationAndRetry() {
        let flow = SignInFlow()
        flow.begin()

        // Policy cancellations and URLError.cancelled are NOT failures.
        flow.failed(URLError(.cancelled))
        XCTAssertEqual(flow.step, .page)
        flow.failed(NSError(domain: "WebKitErrorDomain", code: 102))
        XCTAssertEqual(flow.step, .page)

        // Real network errors move to .offline; retry via begin() recovers.
        flow.failed(URLError(.notConnectedToInternet))
        XCTAssertEqual(flow.step, .offline)
        flow.begin()
        XCTAssertEqual(flow.step, .page)
        XCTAssertEqual(flow.attempt, 2)

        // Giving up while arriving without cookies enters .signedOut.
        flow.gaveUp()
        XCTAssertEqual(flow.step, .page)
        flow.moved(to: URL(string: "https://music.youtube.com/"))
        flow.gaveUp()
        XCTAssertEqual(flow.step, .signedOut)
        XCTAssertNil(flow.patience)
    }
}
