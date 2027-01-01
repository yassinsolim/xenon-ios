import XCTest

/// Plays the test pattern by touch, from the library to an achievement and back.
final class TestPatternUITests: XCTestCase {
    @MainActor
    func testPlays() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launch()
        let play = app.buttons["Play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 30))
        keep("library")
        play.tap()

        let menu = app.buttons["Menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        sleep(2)
        // The middle of A in the default layout.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.72)).press(forDuration: 0.3)
        let toast = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'First Press'")).firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "pressing A unlocks an achievement")
        keep("game")

        menu.tap()
        app.buttons["Touch controls"].tap()
        XCTAssertTrue(app.buttons["4-Finger Claw"].waitForExistence(timeout: 5))
        keep("editor")
        app.buttons["Done"].tap()
        menu.tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        keep("settings")
        app.buttons["Done"].tap()
        app.buttons["Quit"].tap()
        XCTAssertTrue(play.waitForExistence(timeout: 10), "back in the library")
    }

    @MainActor
    private func keep(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
