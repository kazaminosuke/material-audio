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

    private func open(_ place: String) {
        app = XCUIApplication()
        app.launchEnvironment["MATERIAL_AUDIO_DEMO"] = place
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 60))
    }

    private func picture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(_ label: String, prefix: Bool = false) -> XCUIElement {
        let match = prefix ? NSPredicate(format: "label BEGINSWITH %@", label) : NSPredicate(format: "label == %@", label)
        return app.descendants(matching: .any).matching(match).firstMatch
    }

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
        let row = element("見本の曲 6", prefix: true)
        XCTAssertTrue(row.waitForExistence(timeout: 60))
        picture("songs")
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
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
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
            return frame.minX > left ? "\($0.label) \(Int(frame.minY / 8))" : nil
        }
    }

    func testThePillFollowsAFingerAndATapChooses() {
        open("settings:appearance")
        let light = app.buttons["ライト"], dark = app.buttons["ダーク"]
        XCTAssertTrue(light.waitForExistence(timeout: 60))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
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
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        picture("immersive")
        // the menu at the top stays without a touch
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        XCTAssertTrue(close.isHittable)
        XCTAssertFalse(app.buttons["全画面表示"].exists)
        XCTAssertFalse(app.sliders["音量"].exists)
        app.buttons["歌詞"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        picture("immersive-lyrics")
        let screen = app.windows.firstMatch
        let cover = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.3))
        cover.press(forDuration: 0.02, thenDragTo: cover.withOffset(CGVector(dx: 0, dy: 420)), withVelocity: 900, thenHoldForDuration: 0)
        waitUntil("a swipe down closes the player") { !close.exists }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        picture("home-after-immersive")
        // and one up from the bar opens it again
        let bar = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.94))
        let name = element("メイドノココロハ", prefix: true)
        let start = name.exists ? middle(name) : bar
        start.press(forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -160)), withVelocity: 900, thenHoldForDuration: 0)
        waitUntil("a swipe up on the bar opens the player") { close.exists }
    }

    func testPlacesInBothOrientations() {
        for place in [
            "home", "search", "songs", "local", "stats", "smart", "rules", "panel:queue", "panel:sound",
            "settings:account", "settings:playback", "settings:sound", "settings:ai", "settings:library", "settings:privacy",
            "settings:pclink", "settings:about",
            "immersive:audio", "immersive:queue", "immersive:sleep", "immersive:lyrics:tools", "immersive:artwork:settings",
        ] {
            open(place)
            RunLoop.current.run(until: Date().addingTimeInterval(6))
            let name = place.replacingOccurrences(of: ":", with: "-")
            picture(name + "-landscape")
            XCUIDevice.shared.orientation = .portrait
            RunLoop.current.run(until: Date().addingTimeInterval(2.5))
            picture(name + "-portrait")
            XCUIDevice.shared.orientation = .landscapeLeft
        }
    }
}
