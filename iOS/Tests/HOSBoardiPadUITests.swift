import XCTest

/// Exercises the shared recorder through the native iPad touch interface.
/// Run in a disposable simulator: the test starts and saves a game in that app's sandbox.
final class HOSBoardiPadUITests: XCTestCase {
    @MainActor
    func testTouchMoveSurvivesRelaunchAndRotation() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()

        let newGame = app.buttons["start-new-game"]
        XCTAssertTrue(newGame.waitForExistence(timeout: 10))
        newGame.tap()
        app.buttons["Archive and start new game"].tap()
        let count = app.staticTexts["live-ply-count"]
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.contains("0 half-moves"), count.label)

        let e2 = app.descendants(matching: .any)["square-e2"].firstMatch
        let e4 = app.descendants(matching: .any)["square-e4"].firstMatch
        XCTAssertTrue(e2.exists)
        XCTAssertTrue(e4.exists)
        e2.tap()
        e4.tap()
        let hasMove = NSPredicate(format: "label CONTAINS %@", "1 half-moves")
        expectation(for: hasMove, evaluatedWith: count)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(e2.label.contains("empty"), e2.label)
        XCTAssertFalse(e4.label.contains("empty"), e4.label)

        app.buttons["undo"].tap()
        XCTAssertTrue(count.label.contains("0 half-moves"), count.label)
        app.buttons["redo"].tap()
        XCTAssertTrue(count.label.contains("1 half-moves"), count.label)
        app.buttons["live-save-library"].tap()
        XCTAssertTrue(app.staticTexts["Game saved in the library"].waitForExistence(timeout: 5))

        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        XCTAssertTrue(count.waitForExistence(timeout: 10))
        XCTAssertTrue(count.label.contains("1 half-moves"), count.label)
        XCTAssertTrue(e2.exists)
        XCTAssertTrue(e2.label.contains("empty"), e2.label)
        XCTAssertFalse(e4.label.contains("empty"), e4.label)
        let portrait = XCTAttachment(screenshot: app.screenshot())
        portrait.name = "iPad portrait after restoring recording"
        portrait.lifetime = .keepAlways
        add(portrait)

        // A second orientation keeps the board and controls usable.
        XCUIDevice.shared.orientation = .landscapeRight
        XCTAssertTrue(app.buttons["game-library"].waitForExistence(timeout: 5))
        app.buttons["game-library"].tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Saved recording"].firstMatch.exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(e4.waitForExistence(timeout: 5))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "iPad board after recording e2-e4"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
