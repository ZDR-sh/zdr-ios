import XCTest

/// The live pass: the app against a running platform, with a real account key.
///
/// It is opt-in. The key comes from `ZDR_TEST_API_KEY` (xcodebuild passes
/// `TEST_RUNNER_ZDR_TEST_API_KEY` through to the runner), and the deployment
/// from `ZDR_APP_ORIGIN` / `ZDR_API_ORIGIN` (the development stack by default).
/// Without a key the test skips rather than failing, so a machine with no
/// account keeps its suite green.
///
/// Screenshots are written to the runner's temporary directory, one per screen,
/// named `ios-<screen>.png`, so the host can collect them with a glob.
final class ZDRAppLiveUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    private var key: String? {
        ProcessInfo.processInfo.environment["ZDR_TEST_API_KEY"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The screenshot of the current screen, filed under its name on the host.
    private func shoot(_ screen: String) {
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = screen
        attachment.lifetime = .keepAlways
        add(attachment)
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ios-\(screen).png")
        try? image.pngRepresentation.write(to: url)
    }

    @MainActor
    func testLiveAccountAndAgentFlow() throws {
        guard let key else {
            throw XCTSkip("ZDR_TEST_API_KEY is not set: start the platform and pass a key")
        }
        let environment = ProcessInfo.processInfo.environment
        app.launchEnvironment["ZDR_APP_ORIGIN"] = environment["ZDR_APP_ORIGIN"] ?? "http://localhost:5173"
        app.launchEnvironment["ZDR_API_ORIGIN"] = environment["ZDR_API_ORIGIN"] ?? "http://api.localhost:8080"
        app.launch()

        // Onboarding: the first run's gate, photographed before it is dismissed.
        if app.buttons["Skip for now"].waitForExistence(timeout: 6) {
            shoot("onboarding")
            app.buttons["Skip for now"].tap()
        }

        XCTAssertTrue(app.buttons["topBar.sessionsButton"].waitForExistence(timeout: 10))
        shoot("chat")

        // Settings, then the account hub inside it.
        app.buttons["topBar.sessionsButton"].tap()
        XCTAssertTrue(app.buttons["sessions.settingsButton"].waitForExistence(timeout: 5))
        app.buttons["sessions.settingsButton"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        shoot("settings")

        let accountRow = app.buttons["settings.accountHubRow"]
        if accountRow.waitForExistence(timeout: 3) {
            accountRow.tap()
        }
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 5))
        shoot("account-hub")

        // Sign in with the account key through the manual path. A second run
        // of the test finds the key already in the Keychain and skips it.
        let signedOut = app.buttons["account.apiKeyButton"].waitForExistence(timeout: 3)
        if signedOut {
            app.buttons["account.apiKeyButton"].tap()
            let field = app.secureTextFields.firstMatch.exists
                ? app.secureTextFields.firstMatch
                : app.textFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText(key)
            shoot("device-login-key")
            let save = app.buttons["Save key"].firstMatch
            if save.exists { save.tap() }
            // The sheet closes on its own once the key verifies.
            XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 15))
            XCTAssertTrue(app.buttons["account.signOutButton"].waitForExistence(timeout: 15))
        }
        shoot("account-signed-in")

        // The hosted agent. The row sits under the fold on a phone; scroll it in.
        let list = app.collectionViews.firstMatch
        for _ in 0..<4 where !app.buttons["account.hostedAgentRow"].exists {
            if list.exists { list.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(app.buttons["account.hostedAgentRow"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["account.hostedAgentRow"].tap()
        XCTAssertTrue(app.navigationBars["Hosted agent"].waitForExistence(timeout: 10))
        shoot("agent-empty")

        // Create the agent from its configuration: the name is required, the
        // purpose optional, and the button is the only control.
        if app.textFields["agent.nameField"].waitForExistence(timeout: 3) {
            app.textFields["agent.nameField"].tap()
            app.textFields["agent.nameField"].typeText("Atlas")
            if let purpose = app.textFields["agent.purposeField"].exists
                ? app.textFields["agent.purposeField"]
                : nil {
                purpose.tap()
                purpose.typeText("Keep the iOS repo green")
            }
            app.buttons["agent.createButton"].tap()
            // Provisioning takes about a minute; the status label is the first
            // state the surface renders.
            XCTAssertTrue(
                app.staticTexts["agent.statusLabel"].waitForExistence(timeout: 180),
                "the agent surface never showed a lifecycle state"
            )
        }
        shoot("agent")
        // Let the lifecycle settle, then photograph it.
        if let status = app.staticTexts["agent.statusLabel"].firstMatch as XCUIElement? {
            let ready = NSPredicate(format: "label CONTAINS[c] 'Ready' OR label CONTAINS[c] 'Running'")
            _ = status.waitForExistence(timeout: 1)
            expectation(for: ready, evaluatedWith: status)
            waitForExpectations(timeout: 120)
        }
        shoot("agent-ready")

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["topBar.sessionsButton"].waitForExistence(timeout: 5))

        // The cloud target: the account's sandboxes, read from the platform's
        // /v1 surface. An account with none is an honest empty state, not a
        // fabricated list.
        app.buttons["topBar.targetPill"].tap()
        XCTAssertTrue(app.navigationBars["Targets"].waitForExistence(timeout: 5))
        shoot("targets")
        if app.buttons["targets.zdrCloudRow"].waitForExistence(timeout: 3) {
            app.buttons["targets.zdrCloudRow"].tap()
            sleep(3)
            shoot("cloud")
        }
    }
}
