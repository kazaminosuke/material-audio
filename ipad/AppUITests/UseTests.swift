// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// The app used with fingers, over a library of made-up songs
/// (App/Debug/DemoLibrary.swift).
@MainActor
final class UseTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    /// What DemoLibrary has under this name; with "@" before it signed in, with
    /// "!" in dark colours.
    private func open(_ place: String) {
        app = XCUIApplication()
        app.launchEnvironment["MATERIAL_AUDIO_DEMO"] = place.trimmingCharacters(in: ["@", "!"])
        if place.contains("@") { app.launchEnvironment["MATERIAL_AUDIO_DEMO_ACCOUNT"] = "1" }
        if place.contains("!") { app.launchEnvironment["MATERIAL_AUDIO_DEMO_DARK"] = "1" }
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 60))
    }

    private func picture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The first whose label has these words in it; a song of a file without
    /// tags is called by the file's name, number and all.
    private func element(having words: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    /// The seek bar, of the player bar or of the immersive player.
    private var seekBar: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "再生位置")).firstMatch
    }

    private func pause(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func middle(_ element: XCUIElement) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }

    /// A finger that goes down at `start` and drags it, without a fling.
    private func drag(from start: XCUICoordinate, by offset: CGVector) {
        start.press(forDuration: 0.02, thenDragTo: start.withOffset(offset), withVelocity: 500, thenHoldForDuration: 0.15)
    }

    private func waitUntil(_ what: String, _ seconds: TimeInterval = 8, _ passes: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if passes() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        picture("failed")
        XCTFail(what)
    }

    func testAListScrollsFromTheMiddleOfItsRows() {
        open("songs")
        XCTAssertTrue(element(having: "02 見本の曲 2").waitForExistence(timeout: 60))
        pause(1)
        picture("songs")
        // the songs up from under the player's bar first
        let screen = app.windows.firstMatch
        drag(from: screen.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.6)), by: CGVector(dx: 0, dy: -300))
        pause(1)
        let height = screen.frame.height
        guard let row = (4 ... 12).map({ element(having: String(format: "%02d 見本の曲 %d", $0, $0)) })
            .first(where: { $0.exists && $0.frame.midY > height * 0.5 && $0.frame.midY < height * 0.75 }) else {
            picture("failed")
            return XCTFail("the list did not follow the finger beside its rows")
        }
        let before = row.frame.minY
        drag(from: middle(row), by: CGVector(dx: 0, dy: -260))
        waitUntil("the list did not follow the finger") { !row.exists || row.frame.minY < before - 120 }
        picture("songs-scrolled")
    }

    func testSettingsScrollFromTheirRowsAndControls() {
        for page in ["player", "appearance", "lyrics"] {
            open("settings:\(page)")
            let pages = app.scrollViews
            XCTAssertTrue(pages.firstMatch.waitForExistence(timeout: 60), page)
            pause(1.5)
            picture("settings-\(page)")
            // the pane right of the pages, from its middle and from its right edge, where the controls are
            let screen = app.windows.firstMatch
            for (index, x) in [0.6, 0.8].enumerated() {
                let shown = visibleTexts()
                drag(from: screen.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.62)), by: CGVector(dx: 0, dy: index == 0 ? -220 : 160))
                waitUntil("\(page) did not scroll from \(x)") { visibleTexts() != shown }
            }
        }
    }

    /// the labels in the settings' pane with where they stand
    private func visibleTexts() -> [String] {
        let left = app.windows.firstMatch.frame.width * 0.38
        return app.staticTexts.allElementsBoundByIndex.prefix(60).compactMap {
            let frame = $0.frame
            return frame.minX.isFinite && frame.minY.isFinite && frame.minX > left ? "\($0.label) \(Int(frame.minY / 8))" : nil
        }
    }

    func testThePillFollowsAFingerAndATapChooses() {
        open("settings:appearance")
        let light = app.buttons["ライト"], dark = app.buttons["ダーク"]
        XCTAssertTrue(light.waitForExistence(timeout: 60))
        pause(1)
        middle(light).tap()
        waitUntil("a tap chooses") { light.isSelected }
        middle(light).press(forDuration: 0.3, thenDragTo: middle(dark), withVelocity: 300, thenHoldForDuration: 0.1)
        waitUntil("the pill went with the finger") { dark.isSelected && !light.isSelected }
        picture("settings-dark")
        // from the pill straight up the page scrolls, and nothing else is chosen
        let before = dark.frame.minY
        drag(from: middle(dark), by: CGVector(dx: 0, dy: -200))
        waitUntil("the page scrolls from the pill") { !dark.exists || dark.frame.minY < before - 60 }
        XCTAssertTrue(!dark.exists || dark.isSelected)
    }

    func testTheImmersivePlayer() {
        open("immersive:artwork")
        let close = app.buttons["再生画面を閉じる"]
        XCTAssertTrue(close.waitForExistence(timeout: 60))
        pause(3)
        picture("immersive")
        // the menu at the top stays without a touch
        pause(6)
        XCTAssertTrue(close.isHittable)
        XCTAssertFalse(app.buttons["全画面表示"].exists)
        XCTAssertFalse(app.sliders["音量"].exists)
        app.buttons["歌詞"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        pause(3)
        picture("immersive-lyrics")
        let screen = app.windows.firstMatch
        let cover = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.3))
        cover.press(forDuration: 0.02, thenDragTo: cover.withOffset(CGVector(dx: 0, dy: 420)), withVelocity: 900, thenHoldForDuration: 0)
        waitUntil("a swipe down closes the player") { !close.exists }
        pause(1)
        picture("home-after-immersive")
        // the lyrics are in the player alone, and the page has the whole width
        XCTAssertFalse(app.buttons["歌詞ツール"].exists)
        // one up from the bar opens it again: from the song's name, and from the
        // seek bar, which must not take it for a place in the song
        let playPause = app.buttons["一時停止"].firstMatch
        if playPause.exists { playPause.tap() }
        pause(1)
        let bar = seekBar
        XCTAssertTrue(bar.waitForExistence(timeout: 10))
        let place = bar.value as? String
        let beside = app.buttons["再生画面を開く"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: 60, dy: 0))
        for (name, start) in [("name", beside), ("seek bar", bar.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)))] {
            start.press(forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -260)), withVelocity: 900, thenHoldForDuration: 0)
            waitUntil("a swipe up on the \(name) opens the player") { close.exists }
            pause(1)
            close.tap()
            waitUntil("the button closes the player") { !close.exists }
            pause(1)
        }
        XCTAssertEqual(seekBar.value as? String, place, "the swipe moved the song")
        // a tap and a slide along it do
        seekBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        waitUntil("a tap on the seek bar seeks") { seekBar.value as? String != place }
        let half = seekBar.value as? String
        drag(from: seekBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), by: CGVector(dx: -120, dy: 0))
        waitUntil("a slide on the seek bar seeks") { seekBar.value as? String != half }
    }

    /// Fingers faster than anything loads, and the app left and come back to.
    func testHurriedFingersAndLeavingTheApp() {
        open("songs")
        XCTAssertTrue(element(having: "見本の曲 3").waitForExistence(timeout: 60))
        let next = app.buttons["次の曲"].firstMatch
        XCTAssertTrue(next.exists)
        for _ in 0 ..< 3 {
            next.tap(withNumberOfTaps: 5, numberOfTouches: 1)
            element(having: "見本の曲 5").tap(withNumberOfTaps: 3, numberOfTouches: 1)
        }
        let cover = app.buttons["再生画面を開く"].firstMatch
        cover.tap(withNumberOfTaps: 2, numberOfTouches: 1)
        pause(2)
        let close = app.buttons["再生画面を閉じる"]
        if close.exists { close.tap() }
        waitUntil("the player closes after it was opened twice") { !close.exists }
        XCTAssertEqual(app.state, .runningForeground)
        XCUIDevice.shared.press(.home)
        pause(3)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        XCTAssertTrue(seekBar.waitForExistence(timeout: 20))
        picture("back-in-the-app")
    }

    /// Nothing on a page may push the player bar past the edges of the window.
    private func checkTheBar(_ place: String) {
        let bar = seekBar
        guard bar.exists else { return }
        let window = app.windows.firstMatch.frame
        let cover = app.buttons["再生画面を開く"].firstMatch
        XCTAssertGreaterThanOrEqual(cover.exists ? cover.frame.minX : 0, 0, place)
        XCTAssertLessThanOrEqual(bar.frame.maxX, window.maxX, place)
        XCTAssertGreaterThan(bar.frame.width, 100, place)
    }

    func testPlacesInBothOrientations() {
        for place in [
            "home", "search", "songs", "local", "stats", "smart", "rules",
            "settings:account", "settings:playback", "settings:sound", "settings:ai", "settings:library", "settings:privacy",
            "settings:pclink", "settings:about",
            "dialog:finder", "dialog:editor", "dialog:tools", "dialog:profile", "dialog:track", "dialog:eq", "dialog:pair", "dialog:speaker",
            "immersive:audio", "immersive:queue", "immersive:sleep", "immersive:lyrics:tools", "immersive:artwork:settings",
        ] { see(place) }
    }

    func testAnAccountsPlacesInBothOrientations() {
        for place in [
            "@home", "@search:海", "@liked", "@albums", "@artists", "@history", "@playlists", "@album", "@artist",
            "@playlist", "@playlist:demo-empty", "@dialog:playlist", "@settings:account",
            "!@home", "!@artist", "!songs", "!stats", "!settings:appearance", "!settings:lyrics", "!settings:player", "!dialog:tools",
        ] { see(place) }
    }

    private func see(_ place: String) {
        open(place)
        pause(5)
        let name = place.replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "@", with: "account-")
            .replacingOccurrences(of: "!", with: "dark-")
        picture(name + "-landscape")
        checkTheBar(name + "-landscape")
        // the rest of a page that is longer than the window
        if ["settings:", "@home", "@artist", "!stats"].contains(where: { place.contains($0) }) {
            let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            drag(from: start, by: CGVector(dx: 0, dy: -420))
            pause(1)
            picture(name + "-scrolled")
        }
        XCUIDevice.shared.orientation = .portrait
        pause(2.5)
        picture(name + "-portrait")
        checkTheBar(name + "-portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
    }
}
