import XCTest

/// Captures the model-selection surfaces so the visual review can compare
/// before/after layouts on the simulator. Kept as a lightweight design audit
/// smoke test; screenshots are attachments only and never fail the run.
final class DesignAuditScreenshots: XCTestCase {
    @MainActor
    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testModelPickerAndTargetsScreens() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "settings"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        let modelRow = app.buttons["settings.defaultModelRow"].exists
            ? app.buttons["settings.defaultModelRow"]
            : app.staticTexts["Model"]
        XCTAssertTrue(modelRow.waitForExistence(timeout: 5))
        modelRow.tap()
        XCTAssertTrue(app.navigationBars["Models"].waitForExistence(timeout: 5))
        attachScreenshot(named: "models-screen")

        app.terminate()
        app.launchArguments = ["--qa-scene", "harness-switcher"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Targets"].waitForExistence(timeout: 10))
        let listView = app.collectionViews.firstMatch
        for _ in 0..<3 {
            if listView.exists {
                listView.swipeUp()
            } else {
                app.swipeUp()
            }
        }
        attachScreenshot(named: "targets-model-section")
    }
}
