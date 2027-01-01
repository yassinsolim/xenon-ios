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

    /// Opens every screen of the demo, which needs no server.
    @MainActor
    func testLiveDemo() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launch()
        func text(_ part: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
        }
        XCTAssertTrue(app.buttons["XenonLive"].waitForExistence(timeout: 30))
        app.buttons["XenonLive"].tap()
        XCTAssertTrue(app.buttons["Look at a demo"].waitForExistence(timeout: 10))
        app.buttons["Look at a demo"].tap()
        XCTAssertTrue(text("Demo Player").waitForExistence(timeout: 15))
        keep("live-account")

        app.buttons["Leaderboards"].tap()
        XCTAssertTrue(text("Your rank: 4 of 8").waitForExistence(timeout: 10))
        XCTAssertTrue(text("Turbo Otter").exists)
        keep("live-leaderboard")
        text("Friends only").tap()
        XCTAssertTrue(text("You and your friends").waitForExistence(timeout: 10))
        XCTAssertFalse(text("Turbo Otter").exists, "not a friend")

        app.buttons["Lobbies"].tap()
        XCTAssertTrue(text("3 of 8 players").waitForExistence(timeout: 10))
        app.buttons["Copy code 7K3Q-M0X4"].tap()
        XCTAssertTrue(app.buttons["Copied 7K3Q-M0X4"].waitForExistence(timeout: 5))
        keep("live-lobbies")

        app.buttons["Recent Players"].tap()
        let add = app.buttons["Add Turbo Otter as a friend"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        XCTAssertTrue(text("Requested").waitForExistence(timeout: 10))
        keep("live-players")

        app.buttons["Cloud Saves"].tap()
        let verify = app.buttons["Verify Career"]
        XCTAssertTrue(verify.waitForExistence(timeout: 10))
        verify.tap()
        XCTAssertTrue(text("Verified").waitForExistence(timeout: 10))
        keep("live-saves")

        app.buttons["End demo"].tap()
        XCTAssertTrue(app.buttons["Look at a demo"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func keep(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
