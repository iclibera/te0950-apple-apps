import XCTest

final class ViewerUITests: XCTestCase {
    @MainActor func testSettingsAndHTTPSValidation() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-tests"]
        app.launch()
        app.buttons["settings"].tap()
        let server = app.textFields["serverURL"]
        XCTAssertTrue(server.waitForExistence(timeout: 3))
        server.tap()
        server.typeText("http://other.local")
        app.buttons["saveSettings"].tap()
        XCTAssertTrue(app.staticTexts["settingsError"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["settingsError"].label.contains("HTTPS"))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["connectDisconnect"].waitForExistence(timeout: 3))
        app.buttons["connectDisconnect"].tap()
        XCTAssertTrue(app.textFields["serverURL"].waitForExistence(timeout: 3))
        app.buttons["Cancel"].tap()
    }

    @MainActor func testPortraitAndLandscapeLayout() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-tests"]
        app.launch()
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.staticTexts["DISCONNECTED"].waitForExistence(timeout: 3))
        let portrait = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        portrait.name = "Portrait-disconnected"
        portrait.lifetime = .keepAlways
        add(portrait)
        XCUIDevice.shared.orientation = .landscapeLeft
        let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 5), .completed)
        // Wait for the rotation animation before recording visual evidence.
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(app.buttons["connectDisconnect"].isHittable)
        XCTAssertTrue(app.buttons["settings"].isHittable)
        let landscape = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        landscape.name = "Landscape-disconnected"
        landscape.lifetime = .keepAlways
        add(landscape)
    }
}
