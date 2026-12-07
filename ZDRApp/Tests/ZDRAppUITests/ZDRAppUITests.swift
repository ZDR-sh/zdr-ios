import XCTest

final class ZDRAppUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testEmptyCanvasAndPrimarySheetsFlow() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "canvas-empty"]
        app.launch()

        let sessionsButton = app.buttons["topBar.sessionsButton"]
        let targetPill = app.buttons["topBar.targetPill"]
        let attachMenu = app.buttons["composer.attachMenu"]
        let textField = app.textViews["composer.textField"].exists
            ? app.textViews["composer.textField"]
            : app.textFields["composer.textField"]

        XCTAssertTrue(sessionsButton.waitForExistence(timeout: 8))
        XCTAssertTrue(targetPill.exists)
        XCTAssertTrue(attachMenu.exists)
        XCTAssertTrue(textField.exists)

        // Open Curated Targets sheet from the top glass target pill
        targetPill.tap()
        XCTAssertTrue(app.navigationBars["Targets"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["targets.zdrCloudRow"].waitForExistence(timeout: 5))
        let pairButton = app.buttons["targets.pairNewButton"]
        XCTAssertTrue(pairButton.waitForExistence(timeout: 5))

        // Open Pair device sheet from Targets
        pairButton.tap()
        XCTAssertTrue(app.navigationBars["Pair device"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["pairing.enterManualButton"].waitForExistence(timeout: 5))
        app.buttons["Close"].firstMatch.tap()

        // Open Interactive Slide-Over Sessions Sidebar and navigate to Curated Settings
        XCTAssertTrue(sessionsButton.waitForExistence(timeout: 5))
        sessionsButton.tap()
        XCTAssertTrue(app.otherElements["sessions.sidebar"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["sessions.newChatButton"].waitForExistence(timeout: 5))
        let settingsButton = app.buttons["sessions.settingsButton"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 5))
        settingsButton.tap()

        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(
            app.buttons["settings.defaultModelRow"].waitForExistence(timeout: 5)
                || app.staticTexts["Model"].waitForExistence(timeout: 5)
        )
        XCTAssertTrue(app.staticTexts["Paired devices"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Privacy and security"].waitForExistence(timeout: 5))

        // Scroll native insetGrouped list to materialize lower sections
        let settingsList = app.collectionViews.firstMatch
        if settingsList.exists {
            settingsList.swipeUp()
        } else {
            app.swipeUp()
        }
        XCTAssertTrue(app.staticTexts["Appearance"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["About"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testSettingsNativeLayoutAndModelNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "settings"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["alessandro@zdr.sh"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Zero retention active"].exists)
        XCTAssertTrue(app.staticTexts["Paired devices"].exists)
        XCTAssertTrue(app.staticTexts["Privacy and security"].exists)

        // Push into redesigned native Models screen and return
        let modelRow = app.buttons["settings.defaultModelRow"].exists
            ? app.buttons["settings.defaultModelRow"]
            : app.staticTexts["Model"]
        XCTAssertTrue(modelRow.waitForExistence(timeout: 5))
        modelRow.tap()

        XCTAssertTrue(app.navigationBars["Models"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["ZDR Cloud models"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()

        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))

        // Scroll to verify Appearance, About, and Burn action
        let settingsList = app.collectionViews.firstMatch
        if settingsList.exists {
            settingsList.swipeUp()
        } else {
            app.swipeUp()
        }
        XCTAssertTrue(app.buttons["settings.burnAllDataButton"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Appearance"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["About"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testStandardApprovalMinimizeAndRestore() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "approval-standard"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Approve action"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["approval.denyButton"].exists)
        XCTAssertTrue(app.buttons["approval.allowOnceButton"].exists)

        // Minimize approval and verify the floating warning pill appears above composer
        let minimizeButton = app.buttons["approval.minimizeButton"]
        XCTAssertTrue(minimizeButton.exists)
        minimizeButton.tap()

        let minimizedPill = app.buttons["canvas.minimizedApprovalPill"]
        XCTAssertTrue(minimizedPill.waitForExistence(timeout: 5))
        minimizedPill.tap()
        XCTAssertTrue(app.navigationBars["Approve action"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testDestructiveApprovalShowsRiskBannerAndHoldControl() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "approval-destructive"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Approve action"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["High risk. Cannot be undone."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["approval.denyButton"].exists)
        XCTAssertTrue(app.otherElements["approval.holdToAllowButton"].exists || app.buttons["approval.holdToAllowButton"].exists)
    }

    @MainActor
    func testPairingVerificationDisplaysCodeAndActions() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "pairing-verify"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Pair device"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["pairing.confirmButton"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["pairing.mismatchButton"].exists)
    }
}
