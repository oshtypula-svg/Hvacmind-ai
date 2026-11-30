import XCTest

/// Smoke test of the main flow that also captures screenshots (kept in the test result bundle,
/// exported by CI as an artifact) so the UI can be reviewed without a Mac.
final class ScreenshotTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func runFlow(appearance: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-pref.appearance", appearance]
        app.launch()

        XCTAssertTrue(app.staticTexts["What are we working on?"].waitForExistence(timeout: 10))
        snap(app, "\(appearance)-1-home")

        let field = app.textFields["Message"].exists ? app.textFields["Message"] : app.textViews["Message"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Furnace inducer runs but no ignition, flashing code")
        snap(app, "\(appearance)-2-composing")

        app.buttons["Send"].tap()
        // Let the mock finish streaming.
        let regenerate = app.buttons["Regenerate"]
        XCTAssertTrue(regenerate.waitForExistence(timeout: 30))
        snap(app, "\(appearance)-3-reply")

        app.buttons["Open sidebar"].tap()
        sleep(1)
        snap(app, "\(appearance)-4-sidebar")

        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        snap(app, "\(appearance)-5-settings")
        app.terminate()
    }

    func testMainFlowLight() { runFlow(appearance: "light") }
    func testMainFlowDark() { runFlow(appearance: "dark") }
}
