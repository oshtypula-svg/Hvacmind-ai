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

    /// Offline field flow: add equipment by hand, start a diagnostic session from it, record a reading.
    /// Uses synthetic TEST values only.
    func testFieldFlow() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-pref.appearance", "light"]
        app.launch()
        XCTAssertTrue(app.buttons["Open sidebar"].waitForExistence(timeout: 10))
        app.buttons["Open sidebar"].tap()
        sleep(1)
        app.buttons["Equipment library"].tap()
        XCTAssertTrue(app.buttons["Enter manually"].waitForExistence(timeout: 5))
        snap(app, "field-1-equipment-empty")
        app.buttons["Enter manually"].tap()

        let nickname = app.textFields["Nickname (e.g. Rooftop 2)"]
        XCTAssertTrue(nickname.waitForExistence(timeout: 5))
        nickname.tap()
        nickname.typeText("TEST Unit 1")
        let model = app.textFields["Model number"]
        model.tap()
        model.typeText("TEST-MODEL-0001")
        snap(app, "field-2-equipment-editor")
        app.buttons["Save"].tap()

        let row = app.staticTexts["TEST Unit 1"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.buttons["Start diagnostic session"].waitForExistence(timeout: 5))
        snap(app, "field-3-equipment-detail")
        app.buttons["Start diagnostic session"].tap()

        let symptoms = app.textFields["Symptoms, one per line"].exists ? app.textFields["Symptoms, one per line"] : app.textViews["Symptoms, one per line"]
        XCTAssertTrue(symptoms.waitForExistence(timeout: 5))
        symptoms.tap()
        symptoms.typeText("TEST symptom")
        app.buttons["Start"].tap()

        XCTAssertTrue(app.buttons["Add reading"].waitForExistence(timeout: 5))
        snap(app, "field-4-session")
        app.terminate()
    }

    func testMainFlowLight() { runFlow(appearance: "light") }
    func testMainFlowDark() { runFlow(appearance: "dark") }
}
