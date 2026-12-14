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

        // Leading-edge drag opens sidebar, tapping dimmed scrim closes it cleanly
        let edgeStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.50))
        let edgeEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.50))
        edgeStart.press(forDuration: 0.05, thenDragTo: edgeEnd)
        if app.otherElements["sessions.sidebar"].waitForExistence(timeout: 3) {
            let scrimTap = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.50))
            scrimTap.tap()
        }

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

        // Scroll native insetGrouped list to materialize lower sections (Build 16 adds Voice & Notifications)
        let settingsList = app.collectionViews.firstMatch
        for _ in 0..<4 where !app.staticTexts["Appearance"].exists {
            if settingsList.exists {
                settingsList.swipeUp()
            } else {
                app.swipeUp()
            }
        }
        XCTAssertTrue(app.staticTexts["Appearance"].waitForExistence(timeout: 5))
        for _ in 0..<4 where !app.staticTexts["About"].exists {
            if settingsList.exists {
                settingsList.swipeUp()
            } else {
                app.swipeUp()
            }
        }
        XCTAssertTrue(app.staticTexts["About"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testSettingsNativeLayoutAndModelNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "settings"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["alessandro@zdr.sh"].waitForExistence(timeout: 5))
        XCTAssertTrue(
            app.staticTexts["Zero retention active"].exists
                || app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Zero retention active'")).firstMatch.exists
        )
        XCTAssertTrue(
            app.staticTexts["settings.creditBalanceLabel"].exists
                || app.staticTexts.matching(NSPredicate(format: "label CONTAINS '€24.50 credit'")).firstMatch.exists
        )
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
        let reasoningMenu = app.buttons["modelPicker.reasoningMenu"]
        if reasoningMenu.waitForExistence(timeout: 3) {
            reasoningMenu.tap()
            let highOption = app.buttons["High"].firstMatch
            if highOption.waitForExistence(timeout: 2) {
                highOption.tap()
            }
        }
        let secondModel = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'settings.model.'")).element(boundBy: 1)
        if secondModel.waitForExistence(timeout: 3) {
            secondModel.tap()
        } else {
            app.navigationBars.buttons.firstMatch.tap()
        }

        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))

        // Scroll to verify Lock with Face ID, Private keyboard, Haptics, Burn, Appearance, About, and Sign out
        let settingsList = app.collectionViews.firstMatch
        let burnAllBtn = app.buttons["settings.burnAllDataButton"]
        for _ in 0..<3 where !burnAllBtn.exists {
            if settingsList.exists {
                settingsList.swipeUp()
            } else {
                app.swipeUp()
            }
        }
        let faceIDToggle = app.switches["settings.lockWithFaceIDToggle"].firstMatch
        if faceIDToggle.waitForExistence(timeout: 2), faceIDToggle.isHittable, (faceIDToggle.value as? String) == "0" {
            faceIDToggle.tap()
        }
        let privateKeyboardToggle = app.switches["Private keyboard"].firstMatch
        if privateKeyboardToggle.waitForExistence(timeout: 2), privateKeyboardToggle.isHittable {
            privateKeyboardToggle.tap()
            privateKeyboardToggle.tap()
        }
        let hapticsToggle = app.switches["Haptic feedback"].firstMatch
        if hapticsToggle.waitForExistence(timeout: 2), hapticsToggle.isHittable {
            hapticsToggle.tap()
            hapticsToggle.tap()
        }
        for _ in 0..<2 where !burnAllBtn.isHittable {
            if settingsList.exists {
                settingsList.swipeUp()
            } else {
                app.swipeUp()
            }
        }
        XCTAssertTrue(burnAllBtn.waitForExistence(timeout: 5))
        burnAllBtn.tap()
        let burnQuery = app.buttons.matching(NSPredicate(format: "label == 'Burn all local data'"))
        if burnQuery.count >= 2 {
            let confirmBurn = burnQuery.element(boundBy: burnQuery.count - 1)
            if confirmBurn.waitForExistence(timeout: 3) {
                confirmBurn.tap()
            }
        } else if app.sheets.buttons["Burn all local data"].waitForExistence(timeout: 2) {
            app.sheets.buttons["Burn all local data"].tap()
        }
        for _ in 0..<4 where !app.staticTexts["Appearance"].exists {
            if settingsList.exists {
                settingsList.swipeUp()
            } else {
                app.swipeUp()
            }
        }
        XCTAssertTrue(app.staticTexts["Appearance"].waitForExistence(timeout: 5))
        let lightSegment = app.segmentedControls["settings.appearancePicker"].buttons["Light"]
        if lightSegment.waitForExistence(timeout: 3), lightSegment.isHittable {
            lightSegment.tap()
            let systemSegment = app.segmentedControls["settings.appearancePicker"].buttons["System"]
            if systemSegment.waitForExistence(timeout: 2), systemSegment.isHittable {
                systemSegment.tap()
            }
        }
        for _ in 0..<4 where !app.staticTexts["About"].exists {
            if settingsList.exists {
                settingsList.swipeUp()
            } else {
                app.swipeUp()
            }
        }
        XCTAssertTrue(app.staticTexts["About"].waitForExistence(timeout: 5))
        let signOutBtn = app.buttons["settings.signOutButton"]
        for _ in 0..<3 where !signOutBtn.exists {
            if settingsList.exists {
                settingsList.swipeUp()
            } else {
                app.swipeUp()
            }
        }
        if signOutBtn.waitForExistence(timeout: 3), signOutBtn.isHittable {
            signOutBtn.tap()
            // Build 16 gates Sign out behind a confirmation dialog
            let signOutQuery = app.buttons.matching(NSPredicate(format: "label == 'Sign out'"))
            if signOutQuery.count >= 2 {
                let confirmSignOut = signOutQuery.element(boundBy: signOutQuery.count - 1)
                if confirmSignOut.waitForExistence(timeout: 3) {
                    confirmSignOut.tap()
                }
            } else if app.sheets.buttons["Sign out"].waitForExistence(timeout: 2) {
                app.sheets.buttons["Sign out"].tap()
            } else if app.buttons["Cancel"].firstMatch.waitForExistence(timeout: 2) {
                app.buttons["Cancel"].firstMatch.tap()
            }
        }
        let closeSettings = app.buttons["Close"].firstMatch
        if closeSettings.waitForExistence(timeout: 3) {
            closeSettings.tap()
        }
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
        let copyCmd = app.buttons["Copy command"].firstMatch
        if copyCmd.waitForExistence(timeout: 3) {
            copyCmd.tap()
        }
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

    @MainActor
    func testEmptyCanvasCreatePictureStarterAndExit() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "canvas-empty"]
        app.launch()

        let pictureStarter = app.buttons["canvas.starter.cloud-picture"]
        XCTAssertTrue(pictureStarter.waitForExistence(timeout: 8))
        pictureStarter.tap()

        let modePill = app.otherElements["composer.imageModePill"].exists
            ? app.otherElements["composer.imageModePill"]
            : app.buttons["Exit image creation mode"]
        XCTAssertTrue(modePill.waitForExistence(timeout: 5))

        // Open Image style menu and pick a style
        let stylePicker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Image style:'")).firstMatch
        if stylePicker.waitForExistence(timeout: 3) {
            stylePicker.tap()
            let sketchOption = app.buttons["Sketch"].firstMatch
            if sketchOption.waitForExistence(timeout: 3) {
                sketchOption.tap()
            }
        }

        let exitButton = app.buttons["Exit image creation mode"]
        XCTAssertTrue(exitButton.waitForExistence(timeout: 5))
        exitButton.tap()
        XCTAssertTrue(exitButton.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testTargetsExpandModelsAndSelectCloudModel() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "harness-switcher"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Targets"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Where it runs"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Cloud sandboxes"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["targets.sandbox.dev-sandbox-eu"].waitForExistence(timeout: 5))

        // Scroll to Model and reasoning section, expand models, and switch model on paired computer without disconnecting
        let listView = app.collectionViews.firstMatch
        for _ in 0..<3 where !app.buttons["targets.toggleAllModelsButton"].isHittable {
            if listView.exists {
                listView.swipeUp()
            } else {
                app.swipeUp()
            }
        }
        let toggleAll = app.buttons["targets.toggleAllModelsButton"]
        if toggleAll.waitForExistence(timeout: 5) {
            toggleAll.tap()
            for _ in 0..<3 where !app.staticTexts["Show fewer models"].exists {
                if listView.exists {
                    listView.swipeUp()
                } else {
                    app.swipeUp()
                }
            }
            XCTAssertTrue(app.staticTexts["Show fewer models"].waitForExistence(timeout: 5))
            if toggleAll.exists && toggleAll.isHittable {
                toggleAll.tap()
            }
        }

        // Scroll back up to Where it runs and switch cleanly to ZDR Cloud
        for _ in 0..<3 where !app.buttons["targets.zdrCloudRow"].isHittable {
            if listView.exists {
                listView.swipeDown()
            } else {
                app.swipeDown()
            }
        }
        let cloudRow = app.buttons["targets.zdrCloudRow"]
        XCTAssertTrue(cloudRow.waitForExistence(timeout: 5))
        cloudRow.tap()
        XCTAssertTrue(app.navigationBars["Targets"].waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testStreamingCanvasActionsAndImageGenScene() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "canvas-streaming-tools"]
        app.launch()

        let copyButton = app.buttons["message.copyButton"].firstMatch
        XCTAssertTrue(copyButton.waitForExistence(timeout: 8))
        copyButton.tap()
        XCTAssertTrue(app.buttons["message.shareButton"].firstMatch.waitForExistence(timeout: 5))

        // Open composer attach menu on harness target to exercise Switch to Plan mode and Create image
        let attachMenu = app.buttons["composer.attachMenu"]
        if attachMenu.waitForExistence(timeout: 5) {
            attachMenu.tap()
            let planModeOption = app.buttons["Switch to Plan mode"].firstMatch
            if planModeOption.waitForExistence(timeout: 3) {
                planModeOption.tap()
            } else {
                let reasoningMenu = app.buttons["Reasoning"].firstMatch
                if reasoningMenu.waitForExistence(timeout: 2) {
                    reasoningMenu.tap()
                    let mediumOption = app.buttons["Medium"].firstMatch
                    if mediumOption.waitForExistence(timeout: 2) {
                        mediumOption.tap()
                    }
                }
            }
            attachMenu.tap()
            let createImageOption = app.buttons["Create image"].firstMatch
            if createImageOption.waitForExistence(timeout: 3) {
                createImageOption.tap()
                let exitImgBtn = app.buttons["Exit image creation mode"]
                if exitImgBtn.waitForExistence(timeout: 3) {
                    exitImgBtn.tap()
                }
            }
        }

        app.terminate()
        app.launchArguments = ["--qa-scene", "canvas-image-gen"]
        app.launch()
        XCTAssertTrue(app.buttons["topBar.sessionsButton"].waitForExistence(timeout: 8))

        // Open full-screen image lightbox when image card is visible, double-tap zoom, copy image, and close
        let generatedImageBtn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Generated '")).firstMatch
        if generatedImageBtn.waitForExistence(timeout: 5) {
            // Scroll down slightly so the completed image card clears the floating top bar
            app.swipeDown()
            generatedImageBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)).tap()
            let lightboxClose = app.buttons["lightbox.closeButton"]
            if lightboxClose.waitForExistence(timeout: 4) {
                let lightboxCopy = app.buttons["lightbox.copyButton"]
                if lightboxCopy.waitForExistence(timeout: 3) {
                    lightboxCopy.tap()
                }
                let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                // Single tap hides chrome, second single tap restores chrome
                center.tap()
                _ = lightboxClose.waitForNonExistence(timeout: 2)
                center.tap()
                _ = lightboxClose.waitForExistence(timeout: 3)
                // Double tap zooms in, pan while zoomed, double tap resets to 1x
                center.doubleTap()
                let panEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: 0.52))
                center.press(forDuration: 0.05, thenDragTo: panEnd)
                center.doubleTap()
                // Small drag below dismiss threshold snaps back
                let smallDragEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.51))
                center.press(forDuration: 0.05, thenDragTo: smallDragEnd)
                if lightboxClose.waitForExistence(timeout: 3) {
                    lightboxClose.tap()
                }
                // Re-open lightbox and tap Regenerate
                if generatedImageBtn.waitForExistence(timeout: 4) {
                    generatedImageBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)).tap()
                    let regenBtn = app.buttons["lightbox.regenerateButton"]
                    if regenBtn.waitForExistence(timeout: 4) {
                        regenBtn.tap()
                    } else if lightboxClose.waitForExistence(timeout: 2) {
                        lightboxClose.tap()
                    }
                }
            }
        }
    }

    @MainActor
    func testApprovalDenyAndPairingManualEntryFlow() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "approval-standard"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Approve action"].waitForExistence(timeout: 8))
        let denyButton = app.buttons["approval.denyButton"]
        XCTAssertTrue(denyButton.waitForExistence(timeout: 5))
        denyButton.tap()
        XCTAssertTrue(
            app.staticTexts["Denied"].waitForExistence(timeout: 3)
                || app.navigationBars["Approve action"].waitForNonExistence(timeout: 5)
        )

        app.terminate()
        app.launchArguments = ["--qa-scene", "canvas-empty"]
        app.launch()
        let targetPill = app.buttons["topBar.targetPill"]
        XCTAssertTrue(targetPill.waitForExistence(timeout: 8))
        targetPill.tap()
        let pairButton = app.buttons["targets.pairNewButton"]
        XCTAssertTrue(pairButton.waitForExistence(timeout: 5))
        pairButton.tap()

        let copyCommandBtn = app.buttons["pairing.copyCommandButton"]
        if copyCommandBtn.waitForExistence(timeout: 3) {
            copyCommandBtn.tap()
        }

        let enterManual = app.buttons["pairing.enterManualButton"]
        XCTAssertTrue(enterManual.waitForExistence(timeout: 5))
        enterManual.tap()
        let pasteManualBtn = app.buttons["pairing.pasteButton"]
        if pasteManualBtn.waitForExistence(timeout: 3) {
            pasteManualBtn.tap()
        }
        let manualField = app.textViews["pairing.manualTextField"].exists
            ? app.textViews["pairing.manualTextField"]
            : app.textFields["pairing.manualTextField"]
        XCTAssertTrue(manualField.waitForExistence(timeout: 5))
        manualField.tap()
        manualField.typeText("zdr://pair/v1?invalid=1")
        let continueBtn = app.buttons["Continue"].firstMatch
        if continueBtn.waitForExistence(timeout: 3) {
            continueBtn.tap()
            // Build 16 preserves manual entry input and displays an inline error notice
            let manualError = app.otherElements["pairing.manualErrorNotice"].exists
                ? app.otherElements["pairing.manualErrorNotice"]
                : app.staticTexts["pairing.manualErrorNotice"]
            if !manualError.waitForExistence(timeout: 3) {
                let tryAgainBtn = app.buttons["Try again"].firstMatch
                if tryAgainBtn.waitForExistence(timeout: 2) {
                    tryAgainBtn.tap()
                    XCTAssertTrue(enterManual.waitForExistence(timeout: 5))
                    enterManual.tap()
                }
            }
        }

        let scanInstead = app.buttons["Scan QR code instead"]
        if scanInstead.waitForExistence(timeout: 5) {
            scanInstead.tap()
        }
        XCTAssertTrue(enterManual.waitForExistence(timeout: 5))
    }

    @MainActor
    func testSidebarSearchPinRenameAndDeleteFlow() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "session-drawer"]
        app.launch()

        XCTAssertTrue(app.otherElements["sessions.sidebar"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Private"].exists)

        // Pin via context menu on first conversation row before invoking keyboard
        let firstRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sessions.row.'")).firstMatch
        XCTAssertTrue(firstRow.waitForExistence(timeout: 5))
        firstRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.0)

        let pinAction = app.buttons["Pin"].firstMatch
        if pinAction.waitForExistence(timeout: 5) {
            pinAction.tap()
            XCTAssertTrue(app.staticTexts["Pinned"].waitForExistence(timeout: 5))
        }

        // Rename via context menu and verify inline Rename conversation alert saves
        let pinnedRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sessions.row.'")).firstMatch
        XCTAssertTrue(pinnedRow.waitForExistence(timeout: 5))
        pinnedRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.0)
        let renameAction = app.buttons["Rename"].firstMatch
        if renameAction.waitForExistence(timeout: 5) {
            renameAction.tap()
            let renameAlert = app.alerts["Rename conversation"]
            XCTAssertTrue(renameAlert.waitForExistence(timeout: 5))
            let titleField = renameAlert.textFields.firstMatch
            titleField.tap()
            titleField.typeText(" V6")
            renameAlert.buttons["Save"].tap()
            XCTAssertTrue(renameAlert.waitForNonExistence(timeout: 5))
        }

        // Tap a conversation row to switch active session (before opening search keyboard)
        let selectableRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sessions.row.'")).firstMatch
        if selectableRow.waitForExistence(timeout: 4) {
            selectableRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        let sessionsButton = app.buttons["topBar.sessionsButton"]
        if sessionsButton.waitForExistence(timeout: 5) {
            sessionsButton.tap()
            XCTAssertTrue(app.otherElements["sessions.sidebar"].waitForExistence(timeout: 5))
        }

        // Inline search filtering + clear
        let searchField = app.textFields["sessions.searchField"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 5))
        searchField.tap()
        searchField.typeText("zzzz-no-match")
        XCTAssertTrue(app.staticTexts["No matching conversations"].waitForExistence(timeout: 5))

        let clearButton = app.buttons["Clear search"].firstMatch
        XCTAssertTrue(clearButton.waitForExistence(timeout: 5))
        clearButton.tap()
        XCTAssertTrue(app.staticTexts["No matching conversations"].waitForNonExistence(timeout: 5))
        // Dismiss search keyboard so lower sidebar actions (Delete, Burn All, Account row) are unhindered
        if app.keyboards.count > 0 {
            searchField.typeText("\n")
        }

        // Delete a conversation via context menu (Build 16 requires destructive confirmation)
        let rowCountBeforeDelete = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sessions.row.'")).count
        if rowCountBeforeDelete >= 1 {
            let rowToDelete = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sessions.row.'")).firstMatch
            if rowToDelete.waitForExistence(timeout: 3) {
                rowToDelete.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.0)
                let deleteAction = app.buttons["Delete"].firstMatch
                if deleteAction.waitForExistence(timeout: 3) {
                    deleteAction.tap()
                    let confirmDelete = app.buttons["Delete conversation"].firstMatch
                    if confirmDelete.waitForExistence(timeout: 3) {
                        confirmDelete.tap()
                    } else if app.buttons["Cancel"].firstMatch.waitForExistence(timeout: 2) {
                        app.buttons["Cancel"].firstMatch.tap()
                    }
                }
            }
        }

        // Open Burn all confirmation dialog and cancel cleanly
        let burnAllButton = app.buttons["sessions.burnAllButton"]
        if burnAllButton.waitForExistence(timeout: 5) {
            burnAllButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let cancelBtn = app.buttons["Cancel"].firstMatch
            if cancelBtn.waitForExistence(timeout: 5) {
                cancelBtn.tap()
            }
        }

        // Swipe left across the sidebar header/scrim to test interactive close drag gesture
        let startDrag = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.12))
        let endDrag = app.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.12))
        startDrag.press(forDuration: 0.05, thenDragTo: endDrag)

        // Reopen sidebar via top bar button, test scrim drag close, then reopen for New Chat + Burn All confirm
        if sessionsButton.waitForExistence(timeout: 4) {
            sessionsButton.tap()
            XCTAssertTrue(app.otherElements["sessions.sidebar"].waitForExistence(timeout: 4))
            // Drag left on the dimmed scrim at right edge
            let scrimStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.50))
            let scrimEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: 0.50))
            scrimStart.press(forDuration: 0.05, thenDragTo: scrimEnd)
        }
        if sessionsButton.waitForExistence(timeout: 4) {
            sessionsButton.tap()
            XCTAssertTrue(app.otherElements["sessions.sidebar"].waitForExistence(timeout: 4))
            let newChatInSidebar = app.buttons["sessions.newChatButton"]
            if newChatInSidebar.waitForExistence(timeout: 3) {
                newChatInSidebar.tap()
            }
        }
        if sessionsButton.waitForExistence(timeout: 4) {
            sessionsButton.tap()
            XCTAssertTrue(app.otherElements["sessions.sidebar"].waitForExistence(timeout: 4))
            if burnAllButton.waitForExistence(timeout: 3) {
                burnAllButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                let confirmBurnAll = app.buttons["Burn all sessions"].firstMatch
                if confirmBurnAll.waitForExistence(timeout: 3) {
                    confirmBurnAll.tap()
                }
            }
        }
        if sessionsButton.waitForExistence(timeout: 4) {
            sessionsButton.tap()
            XCTAssertTrue(app.otherElements["sessions.sidebar"].waitForExistence(timeout: 4))
            let accountRow = app.buttons["sessions.accountRow"]
            if accountRow.waitForExistence(timeout: 3) {
                accountRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                // Build 16: bottom account row opens Account Hub while the gear button opens Settings
                XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 5))
            }
        }
    }

    @MainActor
    func testDeviceLoginAndManualAPIKeySheetFlow() throws {
        let app = XCUIApplication()
        app.launch()
        // Fresh cold launch presents Onboarding; skip cleanly to reach signed-out empty canvas
        let onboardingSkipForNow = app.buttons["onboarding.skipForNowButton"]
        if onboardingSkipForNow.waitForExistence(timeout: 4) {
            onboardingSkipForNow.tap()
        } else if app.buttons["onboarding.skipButton"].waitForExistence(timeout: 1) {
            app.buttons["onboarding.skipButton"].tap()
        }
        // Signed-out empty canvas shows Sign in to ZDR.sh button
        let signInButton = app.buttons["canvas.signInButton"]
        if signInButton.waitForExistence(timeout: 5) {
            signInButton.tap()
            let manualKeyBtn = app.buttons["deviceLogin.manualKeyButton"]
            if manualKeyBtn.waitForExistence(timeout: 5) {
                manualKeyBtn.tap()
                let pasteBtn = app.buttons["manualAPIKey.pasteButton"]
                if pasteBtn.waitForExistence(timeout: 3) {
                    pasteBtn.tap()
                }
                let keyField = app.secureTextFields.firstMatch
                if keyField.waitForExistence(timeout: 5) {
                    keyField.tap()
                    keyField.typeText("zdr-invalid")
                    let saveBtn = app.buttons["Save key"].firstMatch
                    if saveBtn.waitForExistence(timeout: 3) {
                        saveBtn.tap()
                    }
                }
                let closeKey = app.buttons["Close"].firstMatch
                if closeKey.waitForExistence(timeout: 3) {
                    closeKey.tap()
                }
            }
            let closeLogin = app.buttons["Close"].firstMatch
            if closeLogin.waitForExistence(timeout: 3) {
                closeLogin.tap()
            }
        }
        // Exercise "Pair a local computer" button on signed-out empty canvas
        let pairLocalBtn = app.buttons["canvas.pairLocalButton"]
        if pairLocalBtn.waitForExistence(timeout: 4) {
            pairLocalBtn.tap()
            if app.navigationBars["Pair device"].waitForExistence(timeout: 4) {
                app.buttons["Close"].firstMatch.tap()
            }
        }
    }

    @MainActor
    func testSettingsPairedDeviceDetailAndBurnCancelFlow() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "settings"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))

        // Exercise native Reasoning & History menus
        let reasoningPicker = app.buttons["settings.reasoningPicker"].firstMatch
        if reasoningPicker.waitForExistence(timeout: 3) {
            reasoningPicker.tap()
            let highOption = app.buttons["High"].firstMatch
            if highOption.waitForExistence(timeout: 3) {
                highOption.tap()
            }
        }

        let deviceRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'settings.pairedDevice.'")).firstMatch
        if deviceRow.waitForExistence(timeout: 5) {
            deviceRow.tap()
            XCTAssertTrue(app.staticTexts["Device"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["Connection"].waitForExistence(timeout: 5))
            let connSegment = app.segmentedControls.firstMatch.buttons.element(boundBy: 1)
            if connSegment.waitForExistence(timeout: 2) {
                connSegment.tap()
            }
            let revokeBtn = app.buttons["Revoke device"].firstMatch
            if revokeBtn.waitForExistence(timeout: 3) {
                revokeBtn.tap()
                let cancelRevoke = app.buttons["Cancel"].firstMatch
                if cancelRevoke.waitForExistence(timeout: 2) {
                    cancelRevoke.tap()
                } else {
                    // iOS 26/27 confirmationDialog popover dismisses on outside tap
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
                }
                // Confirm revoke to exercise full device revocation path
                if revokeBtn.waitForExistence(timeout: 3) {
                    revokeBtn.tap()
                    let revokeQuery = app.buttons.matching(NSPredicate(format: "label == 'Revoke device'"))
                    if revokeQuery.count >= 2 {
                        let confirmRevoke = revokeQuery.element(boundBy: revokeQuery.count - 1)
                        if confirmRevoke.waitForExistence(timeout: 3) {
                            confirmRevoke.tap()
                        }
                    } else if app.sheets.buttons["Revoke device"].waitForExistence(timeout: 2) {
                        app.sheets.buttons["Revoke device"].tap()
                    }
                }
            }
            if !app.navigationBars["Settings"].waitForExistence(timeout: 3) {
                let backBtn = app.navigationBars.buttons.firstMatch
                if backBtn.waitForExistence(timeout: 3) {
                    backBtn.tap()
                }
            }
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        }

        let historyPicker = app.buttons["settings.historyPolicyPicker"].firstMatch
        if historyPicker.waitForExistence(timeout: 3) {
            historyPicker.tap()
            let encryptedOption = app.buttons["On-device encrypted"].firstMatch
            if encryptedOption.waitForExistence(timeout: 3) {
                encryptedOption.tap()
            }
        }

        let settingsList = app.collectionViews.firstMatch
        let burnButton = app.buttons["settings.burnAllDataButton"]
        for _ in 0..<3 where !burnButton.isHittable {
            if settingsList.exists {
                settingsList.swipeUp()
            } else {
                app.swipeUp()
            }
        }
        XCTAssertTrue(burnButton.waitForExistence(timeout: 5))
        burnButton.tap()
        let cancelBtn = app.buttons["Cancel"].firstMatch
        if cancelBtn.waitForExistence(timeout: 5) {
            cancelBtn.tap()
        }
    }

    @MainActor
    func testAX2DynamicTypeSanityAndComposerDraftReset() throws {
        // 1. AX2 streaming tools scene sanity
        let app = XCUIApplication()
        app.launchArguments = [
            "--qa-scene", "canvas-streaming-tools",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"
        ]
        app.launch()
        XCTAssertTrue(app.buttons["topBar.sessionsButton"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["topBar.targetPill"].exists)
        XCTAssertTrue(app.buttons["message.copyButton"].firstMatch.waitForExistence(timeout: 5))

        // 2. AX2 Settings scene sanity
        app.terminate()
        app.launchArguments = [
            "--qa-scene", "settings",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"
        ]
        app.launch()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["alessandro@zdr.sh"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Model"].waitForExistence(timeout: 5))

        // 3. Composer draft enables Send action, New Chat resets draft, model capsule, Cloud Reasoning & starter send/stop
        app.terminate()
        app.launchArguments = ["--qa-scene", "canvas-empty"]
        app.launch()
        let textField = app.textViews["composer.textField"].exists
            ? app.textViews["composer.textField"]
            : app.textFields["composer.textField"]
        XCTAssertTrue(textField.waitForExistence(timeout: 8))
        textField.tap()
        textField.typeText("Audit draft reset")
        XCTAssertTrue(app.buttons["composer.actionButton"].waitForExistence(timeout: 5))
        let newChatButton = app.buttons["topBar.newChatButton"]
        XCTAssertTrue(newChatButton.waitForExistence(timeout: 5))
        newChatButton.tap()
        XCTAssertTrue(app.buttons["composer.micButton"].waitForExistence(timeout: 5))

        // Redesigned empty canvas uses quiet non-button status subtitle (zero duplicate model capsule button)
        XCTAssertFalse(app.buttons["canvas.modelCapsule"].exists)
        XCTAssertTrue(
            app.staticTexts["canvas.statusSubtitle"].waitForExistence(timeout: 5)
                || app.otherElements["canvas.statusSubtitle"].exists
        )

        // Exercise Cloud Reasoning submenu inside composer attach menu
        let cloudAttachMenu = app.buttons["composer.attachMenu"]
        if cloudAttachMenu.waitForExistence(timeout: 4) {
            cloudAttachMenu.tap()
            let reasoningSubmenu = app.buttons["Reasoning"].firstMatch
            if reasoningSubmenu.waitForExistence(timeout: 3) {
                reasoningSubmenu.tap()
                let mediumChoice = app.buttons["Medium"].firstMatch
                if mediumChoice.waitForExistence(timeout: 3) {
                    mediumChoice.tap()
                }
            } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
            }
        }

        // Balanced 2x2 starter grid keeps both cloud-picture and cloud-review directly visible and tappable
        let reviewStarter = app.buttons["canvas.starter.cloud-review"]
        XCTAssertTrue(reviewStarter.waitForExistence(timeout: 5))
        if reviewStarter.isHittable {
            reviewStarter.tap()
            let stopBtn = app.buttons["composer.actionButton"]
            if stopBtn.waitForExistence(timeout: 3) {
                stopBtn.tap()
            }
        }
    }

    @MainActor
    func testFirstRunOnboardingWalkthroughAndSkipToCanvas() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "onboarding"]
        app.launch()

        // Step 0: Welcome (clean single bottom "Skip for now", zero redundant top-right Skip)
        XCTAssertTrue(app.staticTexts["Fast AI. Zero retention."].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Zero data retention"].exists)
        XCTAssertTrue(app.staticTexts["Encrypted on this device"].exists)
        XCTAssertTrue(app.staticTexts["Control your computer"].exists)
        XCTAssertTrue(app.buttons["onboarding.skipForNowButton"].exists)
        XCTAssertFalse(app.buttons["onboarding.skipButton"].exists)

        let getStarted = app.buttons["onboarding.getStartedButton"]
        XCTAssertTrue(getStarted.waitForExistence(timeout: 5))
        getStarted.tap()

        // Step 1: Connect Account or API Key
        XCTAssertTrue(app.staticTexts["Connect to ZDR.sh"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["onboarding.signInButton"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["onboarding.backButton"].exists)
        XCTAssertTrue(app.buttons["onboarding.skipButton"].exists)

        // Expand inline API key card right in place; auto-scroll reveals Verify CTA above keyboard
        let expandAPIKey = app.buttons["onboarding.apiKeyExpandButton"]
        XCTAssertTrue(expandAPIKey.waitForExistence(timeout: 5))
        expandAPIKey.tap()

        let apiKeyField = app.secureTextFields["onboarding.apiKeyField"]
        XCTAssertTrue(apiKeyField.waitForExistence(timeout: 5))
        apiKeyField.tap()
        apiKeyField.typeText("zdr-invalid")
        let verifyButton = app.buttons["onboarding.verifyAPIKeyButton"]
        XCTAssertTrue(verifyButton.waitForExistence(timeout: 5))
        XCTAssertTrue(verifyButton.isHittable)

        // Collapse API key card and test Continue without signing in -> Step 2 Ready
        expandAPIKey.tap()
        let continueWithoutSignIn = app.buttons["onboarding.continueWithoutSignInButton"]
        if continueWithoutSignIn.waitForExistence(timeout: 4) {
            continueWithoutSignIn.tap()
            XCTAssertTrue(app.staticTexts["You're all set"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["Ready for local pairing"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["onboarding.startChattingButton"].exists)

            // Navigate back to Step 1 and tap Skip -> dissolves cleanly into live empty canvas
            app.buttons["onboarding.backButton"].tap()
            XCTAssertTrue(app.staticTexts["Connect to ZDR.sh"].waitForExistence(timeout: 5))
        }

        let skipButton = app.buttons["onboarding.skipButton"]
        XCTAssertTrue(skipButton.waitForExistence(timeout: 5))
        skipButton.tap()

        // Live empty canvas appears smoothly once onboarding completes
        XCTAssertTrue(app.buttons["topBar.sessionsButton"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["topBar.targetPill"].exists)
    }

    @MainActor
    func testComposerSlashCommandBarFlow() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "canvas-empty"]
        app.launch()

        let textField = app.textViews["composer.textField"].exists
            ? app.textViews["composer.textField"]
            : app.textFields["composer.textField"]
        XCTAssertTrue(textField.waitForExistence(timeout: 8))
        textField.tap()
        textField.typeText("/")

        let imageCmd = app.buttons["slashCommand.image"]
        XCTAssertTrue(imageCmd.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["slashCommand.new"].exists)
        XCTAssertTrue(app.buttons["slashCommand.models"].exists)
        XCTAssertTrue(app.buttons["slashCommand.burn"].exists)

        // Filter to /image and execute -> activates image creation mode pill
        textField.typeText("im")
        XCTAssertTrue(imageCmd.waitForExistence(timeout: 3))
        imageCmd.tap()

        let exitImageMode = app.buttons["Exit image creation mode"]
        XCTAssertTrue(exitImageMode.waitForExistence(timeout: 5))
        exitImageMode.tap()
        XCTAssertTrue(exitImageMode.waitForNonExistence(timeout: 5))

        // Type /models -> opens Targets sheet
        textField.tap()
        textField.typeText("/models")
        let modelsCmd = app.buttons["slashCommand.models"]
        XCTAssertTrue(modelsCmd.waitForExistence(timeout: 4))
        modelsCmd.tap()
        XCTAssertTrue(app.navigationBars["Targets"].waitForExistence(timeout: 5))
        app.buttons["Close"].firstMatch.tap()

        // Type /burn -> opens confirmation dialog and cancels cleanly
        textField.tap()
        textField.typeText("/burn")
        let burnCmd = app.buttons["slashCommand.burn"]
        XCTAssertTrue(burnCmd.waitForExistence(timeout: 4))
        burnCmd.tap()
        let cancelBtn = app.buttons["Cancel"].firstMatch
        if cancelBtn.waitForExistence(timeout: 4) {
            cancelBtn.tap()
        }
    }

    @MainActor
    private func saveOptionalCapture(named filename: String) {
        guard let dir = ProcessInfo.processInfo.environment["ZDR_SHOTS_DIR"], !dir.isEmpty else {
            return
        }
        let prefix = ProcessInfo.processInfo.environment["ZDR_SHOTS_PREFIX"] ?? "b11"
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("\(prefix)-\(filename).png")
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: target)
    }

    @MainActor
    func testConversationFindDirectSlashAndSetupGuideReplay() throws {
        let appearanceArg = ProcessInfo.processInfo.environment["ZDR_APPEARANCE"] ?? "dark"
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "canvas-streaming-tools", "--appearance", appearanceArg]
        app.launch()

        // Stop live QA generation so direct Send button and Edit & Resend become active
        let actionBtn = app.buttons["composer.actionButton"]
        XCTAssertTrue(actionBtn.waitForExistence(timeout: 8))
        actionBtn.tap()

        // Type `/find RelayClient` and tap Send directly -> opens floating Find bar with live matches
        let textField = app.textViews["composer.textField"].exists
            ? app.textViews["composer.textField"]
            : app.textFields["composer.textField"]
        XCTAssertTrue(textField.waitForExistence(timeout: 5))
        textField.tap()
        textField.typeText("/find RelayClient")
        XCTAssertTrue(actionBtn.waitForExistence(timeout: 4))
        actionBtn.tap()

        let findClose = app.buttons["canvas.findCloseButton"]
        XCTAssertTrue(findClose.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["canvas.findCounterLabel"].waitForExistence(timeout: 4))
        saveOptionalCapture(named: "find-bar-\(appearanceArg)")

        let prevBtn = app.buttons["canvas.findPreviousButton"]
        let nextBtn = app.buttons["canvas.findNextButton"]
        if prevBtn.exists && prevBtn.isEnabled {
            prevBtn.tap()
        }
        if nextBtn.exists && nextBtn.isEnabled {
            nextBtn.tap()
        }
        findClose.tap()
        XCTAssertTrue(findClose.waitForNonExistence(timeout: 5))

        // Long-press user bubble -> tap "Edit and resend" -> verifies Editing message pill & cancel
        let userBubbleText = app.staticTexts["Fix the reconnect timeout when returning from sleep on Wi-Fi."].firstMatch
        if userBubbleText.waitForExistence(timeout: 4) {
            userBubbleText.press(forDuration: 0.9)
            let editAction = app.buttons["Edit and resend"].firstMatch
            if editAction.waitForExistence(timeout: 4) {
                editAction.tap()
                let cancelEdit = app.buttons["composer.cancelEditButton"]
                XCTAssertTrue(cancelEdit.waitForExistence(timeout: 5))
                saveOptionalCapture(named: "edit-resend-pill-\(appearanceArg)")
                cancelEdit.tap()
                XCTAssertTrue(cancelEdit.waitForNonExistence(timeout: 5))
            }
        }

        // Open Settings -> tap Setup guide -> replays animated onboarding flow cleanly
        app.terminate()
        app.launchArguments = ["--qa-scene", "settings", "--appearance", appearanceArg]
        app.launch()

        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        let setupGuide = app.buttons["settings.setupGuideButton"]
        for _ in 0..<4 where !setupGuide.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(setupGuide.waitForExistence(timeout: 6))
        saveOptionalCapture(named: "settings-setup-guide-\(appearanceArg)")
        setupGuide.tap()

        XCTAssertTrue(app.staticTexts["Fast AI. Zero retention."].waitForExistence(timeout: 6))
        let skipForNow = app.buttons["onboarding.skipForNowButton"]
        XCTAssertTrue(skipForNow.waitForExistence(timeout: 5))
        skipForNow.tap()
        XCTAssertTrue(app.buttons["topBar.sessionsButton"].waitForExistence(timeout: 6))
    }

    @MainActor
    func testBuild12AgentPlanControlsChangesSheetWorkspaceFilesAndRemoteSidebar() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "canvas-agent-plan"]
        app.launch()

        // 1. Agent Control Bar + Plan Tasks Strip rendered on active paired computer
        let controlBar = app.scrollViews["agent.controlBar"].exists
            ? app.scrollViews["agent.controlBar"]
            : app.descendants(matching: .any)["agent.controlBar"]
        XCTAssertTrue(controlBar.waitForExistence(timeout: 8))
        let modeMenu = app.buttons["agent.modeMenu"]
        XCTAssertTrue(modeMenu.waitForExistence(timeout: 5))
        modeMenu.tap()
        let buildOption = app.buttons["Build"].firstMatch
        if buildOption.waitForExistence(timeout: 3) {
            buildOption.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        let permissionMenu = app.buttons["agent.permissionMenu"]
        XCTAssertTrue(permissionMenu.exists)
        permissionMenu.tap()
        let workspaceWriteOption = app.buttons["Workspace write"].firstMatch
        if workspaceWriteOption.waitForExistence(timeout: 3) {
            workspaceWriteOption.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        let changesButton = app.buttons["agent.changesButton"]
        XCTAssertTrue(changesButton.waitForExistence(timeout: 5))

        XCTAssertTrue(app.otherElements["agent.planStrip"].waitForExistence(timeout: 5))
        let approveButton = app.buttons["agent.planApproveButton"]
        let reviseButton = app.buttons["agent.planReviseButton"]
        XCTAssertTrue(approveButton.waitForExistence(timeout: 5))
        XCTAssertTrue(reviseButton.exists)

        // 2. Open Session Changes Sheet -> inspect diffs & checkpoints + rewind confirmation dialog
        changesButton.tap()
        XCTAssertTrue(app.navigationBars["Session changes"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Changed files"].waitForExistence(timeout: 5))
        let rewindBtn = app.buttons["changes.rewindButton.chk-qa-2"]
        for _ in 0..<4 where !rewindBtn.isHittable {
            app.swipeUp()
        }
        if rewindBtn.waitForExistence(timeout: 4), rewindBtn.isHittable {
            rewindBtn.tap()
            let confirmRewind = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Rewind to'")).firstMatch
            if confirmRewind.waitForExistence(timeout: 3) {
                confirmRewind.tap()
            } else {
                let cancelRewind = app.buttons["Cancel"].firstMatch
                if cancelRewind.waitForExistence(timeout: 2) {
                    cancelRewind.tap()
                }
            }
        }
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Session changes"].waitForNonExistence(timeout: 5))

        // 3. Approve plan via ZDRPlanTasksStrip native CTA
        if approveButton.waitForExistence(timeout: 4) {
            approveButton.tap()
        }

        // 4. Inline @file workspace autocomplete inside composer
        let textField = app.textViews["composer.textField"].exists
            ? app.textViews["composer.textField"]
            : app.textFields["composer.textField"]
        XCTAssertTrue(textField.waitForExistence(timeout: 5))
        textField.tap()
        textField.typeText("@Rel")
        let workspaceFileRow = app.buttons["workspaceFile.Sources/RelayClient.swift"]
        XCTAssertTrue(workspaceFileRow.waitForExistence(timeout: 5))
        workspaceFileRow.tap()
        XCTAssertTrue(workspaceFileRow.waitForNonExistence(timeout: 4))

        // 5. Sidebar displays On <computer> remote sessions section with Rename + Open
        let sessionsButton = app.buttons["topBar.sessionsButton"]
        XCTAssertTrue(sessionsButton.waitForExistence(timeout: 5))
        sessionsButton.tap()
        XCTAssertTrue(app.otherElements["sessions.sidebar"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["On macbook-pro"].waitForExistence(timeout: 5))
        let remoteRow1 = app.buttons["sessions.remoteRow.remote-qa-1"]
        XCTAssertTrue(remoteRow1.waitForExistence(timeout: 5))
        remoteRow1.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.0)
        let renameRemote = app.buttons["Rename"].firstMatch
        if renameRemote.waitForExistence(timeout: 4) {
            renameRemote.tap()
            let renameAlert = app.alerts["Rename remote session"]
            if renameAlert.waitForExistence(timeout: 4) {
                let field = renameAlert.textFields.firstMatch
                if field.exists {
                    field.tap()
                    field.typeText(" B12")
                }
                renameAlert.buttons["Save"].tap()
                _ = renameAlert.waitForNonExistence(timeout: 4)
            }
        }
        // Exercise remote session delete confirmation dialog (Build 16)
        if remoteRow1.waitForExistence(timeout: 3) {
            remoteRow1.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.0)
            let deleteRemote = app.buttons["Delete"].firstMatch
            if deleteRemote.waitForExistence(timeout: 3) {
                deleteRemote.tap()
                let confirmRemoteDelete = app.buttons["Delete conversation"].firstMatch
                if confirmRemoteDelete.waitForExistence(timeout: 3) {
                    confirmRemoteDelete.tap()
                } else if app.buttons["Cancel"].firstMatch.waitForExistence(timeout: 2) {
                    app.buttons["Cancel"].firstMatch.tap()
                }
            }
        }
        let remoteRow2 = app.buttons["sessions.remoteRow.remote-qa-2"]
        if remoteRow2.waitForExistence(timeout: 4) {
            remoteRow2.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = app.otherElements["sessions.sidebar"].waitForNonExistence(timeout: 5)
        }
    }

    @MainActor
    func testBuild12CloudSandboxActiveTargetModelSwitchAndPairingCountdown() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "cloud-sandbox"]
        app.launch()

        // 1. Cloud Sandbox top bar pill + ZDRAgentControlBar with lifecycle button
        let targetPill = app.buttons["topBar.targetPill"]
        XCTAssertTrue(targetPill.waitForExistence(timeout: 8))
        XCTAssertTrue(targetPill.label.contains("dev-sandbox-eu"))
        let controlBar = app.scrollViews["agent.controlBar"].exists
            ? app.scrollViews["agent.controlBar"]
            : app.descendants(matching: .any)["agent.controlBar"]
        XCTAssertTrue(controlBar.waitForExistence(timeout: 5))
        let lifecycleButton = app.buttons["agent.sandboxLifecycleButton"]
        XCTAssertTrue(lifecycleButton.waitForExistence(timeout: 5))
        lifecycleButton.tap()
        let suspendMenuItem = app.buttons["Suspend"].firstMatch
        if suspendMenuItem.waitForExistence(timeout: 2) {
            suspendMenuItem.tap()
        }

        // 2. Open Targets -> verify Refresh + Reasoning picker + switch model without disconnecting sandbox
        targetPill.tap()
        XCTAssertTrue(app.navigationBars["Targets"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["targets.sandbox.dev-sandbox-eu"].waitForExistence(timeout: 5))
        let refreshSandboxes = app.buttons["targets.refreshSandboxesButton"]
        if refreshSandboxes.waitForExistence(timeout: 3) {
            refreshSandboxes.tap()
        }

        let listView = app.collectionViews.firstMatch
        let pairNewButton = app.buttons["targets.pairNewButton"]
        let reasoningPicker = app.buttons["targets.reasoningPicker"].firstMatch
        for _ in 0..<4 {
            let clearOfBottomBar = !pairNewButton.exists
                || (reasoningPicker.exists && reasoningPicker.frame.maxY < pairNewButton.frame.minY - 12)
            if reasoningPicker.isHittable && clearOfBottomBar {
                break
            }
            if listView.exists {
                listView.swipeUp()
            } else {
                app.swipeUp()
            }
        }
        if reasoningPicker.waitForExistence(timeout: 3), reasoningPicker.isHittable {
            let clearOfBottomBar = !pairNewButton.exists
                || reasoningPicker.frame.maxY < pairNewButton.frame.minY - 12
            if clearOfBottomBar {
                reasoningPicker.tap()
                let highOption = app.buttons["High"].firstMatch
                if highOption.waitForExistence(timeout: 3) {
                    highOption.tap()
                }
            }
        }

        let modelButton = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'targets.model.'")).element(boundBy: 1)
        for _ in 0..<4 {
            let clearOfBottomBar = !pairNewButton.exists
                || (modelButton.exists && modelButton.frame.maxY < pairNewButton.frame.minY - 12)
            if modelButton.isHittable && clearOfBottomBar {
                break
            }
            if listView.exists {
                listView.swipeUp()
            } else {
                app.swipeUp()
            }
        }
        XCTAssertTrue(modelButton.waitForExistence(timeout: 5))
        modelButton.tap()
        XCTAssertTrue(app.navigationBars["Targets"].waitForNonExistence(timeout: 5))
        // Still on dev-sandbox-eu after changing model!
        XCTAssertTrue(targetPill.waitForExistence(timeout: 5))
        XCTAssertTrue(targetPill.label.contains("dev-sandbox-eu"))

        // 3. Verify Pairing verification countdown and guidance
        app.terminate()
        app.launchArguments = ["--qa-scene", "pairing-verify"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Pair device"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["pairing.countdownLabel"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["pairing.confirmButton"].exists)
    }

    @MainActor
    func testBuild13CloudSandboxDetailManagerFlow() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "cloud-sandbox-detail"]
        app.launch()

        // 1. Overview header, status pill, and lifecycle action
        XCTAssertTrue(app.navigationBars["dev-sandbox-eu"].waitForExistence(timeout: 8))
        XCTAssertTrue(
            app.otherElements["sandbox.detail.statusPill"].waitForExistence(timeout: 5)
                || app.staticTexts["sandbox.detail.statusPill"].waitForExistence(timeout: 5)
        )
        XCTAssertTrue(app.buttons["sandbox.detail.primaryAction"].waitForExistence(timeout: 5))

        let list = app.collectionViews.firstMatch

        // 2. Push into Quick Shell, run quick chip, verify exit badge, return
        let shellLink = app.buttons["sandbox.detail.quickShellLink"]
        for _ in 0..<2 where !shellLink.isHittable {
            if list.exists { list.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(shellLink.waitForExistence(timeout: 5))
        shellLink.tap()
        XCTAssertTrue(app.navigationBars["Quick Shell"].waitForExistence(timeout: 5))
        let lsChip = app.buttons["sandbox.shell.chip.ls -la"]
        if lsChip.waitForExistence(timeout: 3) {
            lsChip.tap()
            XCTAssertTrue(app.staticTexts["sandbox.shell.exitBadge"].waitForExistence(timeout: 4))
        }
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["dev-sandbox-eu"].waitForExistence(timeout: 5))

        // 3. Push into Files, open New file modal & cancel, return
        let filesLink = app.buttons["sandbox.detail.filesLink"]
        XCTAssertTrue(filesLink.waitForExistence(timeout: 5))
        filesLink.tap()
        XCTAssertTrue(app.navigationBars["Files"].waitForExistence(timeout: 5))
        let newFileBtn = app.buttons["sandbox.files.newFileButton"]
        XCTAssertTrue(newFileBtn.waitForExistence(timeout: 4))
        newFileBtn.tap()
        if app.navigationBars["New file"].waitForExistence(timeout: 3) {
            app.buttons["Cancel"].firstMatch.tap()
        }
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["dev-sandbox-eu"].waitForExistence(timeout: 5))

        // 4. Push into Activity and Logs, verify metrics & log filter, return
        let telemetryLink = app.buttons["sandbox.detail.telemetryLink"]
        XCTAssertTrue(telemetryLink.waitForExistence(timeout: 5))
        telemetryLink.tap()
        XCTAssertTrue(app.navigationBars["Activity and Logs"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Memory and CPU"].waitForExistence(timeout: 4))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["dev-sandbox-eu"].waitForExistence(timeout: 5))

        // 5. Push into Snapshots, Ports, Network Access, and verify Rename/Upgrade/Delete sheets
        for _ in 0..<3 where !app.buttons["sandbox.detail.deleteButton"].exists {
            if list.exists { list.swipeUp() } else { app.swipeUp() }
        }

        let snapshotsLink = app.buttons["sandbox.detail.snapshotsLink"]
        XCTAssertTrue(snapshotsLink.exists)
        snapshotsLink.tap()
        XCTAssertTrue(app.navigationBars["Snapshots"].waitForExistence(timeout: 5))
        let takeSnapBtn = app.buttons["sandbox.snapshots.takeButton"]
        XCTAssertTrue(takeSnapBtn.waitForExistence(timeout: 4))
        takeSnapBtn.tap()
        let cancelSnapAlert = app.alerts.buttons["Cancel"].firstMatch
        if cancelSnapAlert.waitForExistence(timeout: 3) {
            cancelSnapAlert.tap()
        }
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["dev-sandbox-eu"].waitForExistence(timeout: 5))

        let portsLink = app.buttons["sandbox.detail.portsLink"]
        XCTAssertTrue(portsLink.exists)
        portsLink.tap()
        XCTAssertTrue(app.navigationBars["Ports"].waitForExistence(timeout: 5))
        let exposeBtn = app.buttons["sandbox.ports.exposeButton"]
        if exposeBtn.waitForExistence(timeout: 3) {
            exposeBtn.tap()
            if app.navigationBars["Expose port"].waitForExistence(timeout: 3) {
                app.buttons["Cancel"].firstMatch.tap()
            }
        }
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["dev-sandbox-eu"].waitForExistence(timeout: 5))

        let networkLink = app.buttons["sandbox.detail.networkLink"]
        XCTAssertTrue(networkLink.exists)
        networkLink.tap()
        XCTAssertTrue(app.navigationBars["Network Access"].waitForExistence(timeout: 5))
        let saveNetBtn = app.buttons["sandbox.network.saveButton"]
        if saveNetBtn.waitForExistence(timeout: 3) {
            saveNetBtn.tap()
        }
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["dev-sandbox-eu"].waitForExistence(timeout: 5))

        // Open Rename and Upgrade Size modals and cancel cleanly, then verify Delete button
        let renameBtn = app.buttons["sandbox.detail.renameButton"]
        if renameBtn.waitForExistence(timeout: 3), renameBtn.isHittable {
            renameBtn.tap()
            if app.navigationBars["Rename sandbox"].waitForExistence(timeout: 3) {
                app.buttons["Cancel"].firstMatch.tap()
            }
        }
        let resizeBtn = app.buttons["sandbox.detail.resizeButton"]
        if resizeBtn.waitForExistence(timeout: 3), resizeBtn.isHittable {
            resizeBtn.tap()
            if app.navigationBars["Upgrade size"].waitForExistence(timeout: 3) {
                app.buttons["Cancel"].firstMatch.tap()
            }
        }
        let deleteBtn = app.buttons["sandbox.detail.deleteButton"]
        XCTAssertTrue(deleteBtn.exists)
        if deleteBtn.isHittable {
            deleteBtn.tap()
            let cancelDelete = app.buttons["Cancel"].firstMatch
            if cancelDelete.waitForExistence(timeout: 3) {
                cancelDelete.tap()
            }
        }
    }

    @MainActor
    func testBuild13CreateCloudSandboxAndSuspendedResumeFlow() throws {
        // Part A: Create Cloud Sandbox sheet validation, image/snapshot toggle, and cancel
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "create-cloud-sandbox"]
        app.launch()

        XCTAssertTrue(app.navigationBars["New sandbox"].waitForExistence(timeout: 8))
        let nameField = app.textFields["sandbox.create.nameField"]
        let submitButton = app.buttons["sandbox.create.submitButton"]
        let cancelButton = app.buttons["sandbox.create.cancelButton"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        XCTAssertTrue(submitButton.exists)
        XCTAssertTrue(cancelButton.exists)
        XCTAssertTrue(submitButton.isEnabled)

        // Invalid uppercase name disables Create
        nameField.tap()
        nameField.typeText("Bad_Name")
        XCTAssertFalse(submitButton.isEnabled)

        // Clear and enter valid lowercase name -> re-enables Create
        let clearString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8)
        nameField.typeText(clearString)
        nameField.typeText("dev-box-13")
        XCTAssertTrue(submitButton.isEnabled)

        // Switch to Snapshot segment and back to Image segment
        let snapshotSegment = app.segmentedControls["sandbox.create.startingPointPicker"].buttons["Snapshot"]
        if snapshotSegment.waitForExistence(timeout: 3) {
            snapshotSegment.tap()
            let imageSegment = app.segmentedControls["sandbox.create.startingPointPicker"].buttons["Image"]
            if imageSegment.waitForExistence(timeout: 3) {
                imageSegment.tap()
            }
        }

        // Select Python image + Medium size, then Cancel cleanly
        let pythonImage = app.buttons["sandbox.create.image.python"]
        if pythonImage.waitForExistence(timeout: 3) {
            pythonImage.tap()
        }
        cancelButton.tap()
        XCTAssertTrue(app.navigationBars["New sandbox"].waitForNonExistence(timeout: 5))

        // Part B: Targets sheet `+ New`, info button, and suspended sandbox Resume flow
        app.terminate()
        app.launchArguments = ["--qa-scene", "harness-switcher"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Targets"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["targets.newSandboxButton"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["targets.sandboxInfo.box-dev-sandbox-eu"].waitForExistence(timeout: 5))

        // Select suspended sandbox `py-research-eu` and verify Resume control + Detail manager
        let suspendedRow = app.buttons["targets.sandbox.py-research-eu"]
        XCTAssertTrue(suspendedRow.waitForExistence(timeout: 5))
        suspendedRow.tap()
        XCTAssertTrue(app.navigationBars["Targets"].waitForNonExistence(timeout: 5))

        let lifecycleButton = app.buttons["agent.sandboxLifecycleButton"]
        XCTAssertTrue(lifecycleButton.waitForExistence(timeout: 5))
        XCTAssertTrue(lifecycleButton.label.localizedCaseInsensitiveContains("Resume"))
        lifecycleButton.tap()

        let manageButton = app.buttons["agent.sandboxManageButton"]
        XCTAssertTrue(manageButton.waitForExistence(timeout: 5))
        manageButton.tap()
        XCTAssertTrue(app.navigationBars["py-research-eu"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["sandbox.detail.primaryAction"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testBuild14HostedAgentSheetAndControls() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "hosted-agent"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Agent"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Atlas"].waitForExistence(timeout: 5))

        let statusLabel = app.staticTexts["agent.statusLabel"]
        XCTAssertTrue(statusLabel.waitForExistence(timeout: 5))
        XCTAssertTrue(statusLabel.label.localizedCaseInsensitiveContains("Waiting for your approval"))

        // Verify pending approval card & controls are immediately visible above the fold
        XCTAssertTrue(app.staticTexts["Fetch release notes from zdr.sh"].waitForExistence(timeout: 5))
        let denyButton = app.buttons["agent.denyButton"]
        XCTAssertTrue(denyButton.waitForExistence(timeout: 5))
        XCTAssertTrue(
            app.otherElements["agent.holdToAllowButton"].exists
                || app.buttons["agent.holdToAllowButton"].exists
        )

        // Deny pending approval so the approval section resolves cleanly
        if denyButton.isHittable {
            denyButton.tap()
        }

        // Scroll to verify conversation message, Control section, and Runs navigation row
        let list = app.collectionViews.firstMatch
        for _ in 0..<4 where !app.buttons["Pause agent"].exists {
            if list.exists { list.swipeUp() } else { app.swipeUp() }
        }
        let pauseButton = app.buttons["Pause agent"]
        if pauseButton.waitForExistence(timeout: 3), pauseButton.isHittable {
            pauseButton.tap()
            let resumeButton = app.buttons["Resume agent"]
            if resumeButton.waitForExistence(timeout: 4) {
                resumeButton.tap()
            }
        }
        let rebuildButton = app.buttons["agent.rebuildButton"].exists
            ? app.buttons["agent.rebuildButton"]
            : app.buttons["Rebuild agent"]
        if rebuildButton.waitForExistence(timeout: 3), rebuildButton.isHittable {
            rebuildButton.tap()
            // Build 16 gates Rebuild behind a confirmation dialog
            let rebuildQuery = app.buttons.matching(NSPredicate(format: "label == 'Rebuild agent'"))
            if rebuildQuery.count >= 2 {
                let confirmRebuild = rebuildQuery.element(boundBy: rebuildQuery.count - 1)
                if confirmRebuild.waitForExistence(timeout: 3) {
                    confirmRebuild.tap()
                }
            } else if app.buttons["Cancel"].firstMatch.waitForExistence(timeout: 2) {
                app.buttons["Cancel"].firstMatch.tap()
            } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
            }
        }
        let refreshButton = app.buttons["Refresh"]
        if refreshButton.waitForExistence(timeout: 3), refreshButton.isHittable {
            refreshButton.tap()
        }
        let deleteButton = app.buttons["Delete agent"]
        if deleteButton.waitForExistence(timeout: 3), deleteButton.isHittable {
            deleteButton.tap()
            let keepButton = app.buttons["Keep it"].firstMatch
            if keepButton.waitForExistence(timeout: 2) {
                keepButton.tap()
            } else {
                // iOS 26/27 confirmationDialog popover dismisses on outside tap
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
            }
        }

        for _ in 0..<4 where !app.buttons["agent.runsRow"].exists {
            if list.exists { list.swipeUp() } else { app.swipeUp() }
        }

        let runsRow = app.buttons["agent.runsRow"]
        XCTAssertTrue(runsRow.waitForExistence(timeout: 5))
        runsRow.tap()
        XCTAssertTrue(app.navigationBars["Runs"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Finished"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Agent"].waitForExistence(timeout: 5))

        // Composer field morphs cleanly from idle mic to append-mic + send on input
        let composerField = app.textViews["agent.composerField"].exists
            ? app.textViews["agent.composerField"]
            : app.textFields["agent.composerField"]
        XCTAssertTrue(composerField.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["agent.micButton"].waitForExistence(timeout: 3))
        composerField.tap()
        composerField.typeText("Status update")
        XCTAssertTrue(app.buttons["agent.appendMicButton"].waitForExistence(timeout: 3))
        let sendButton = app.buttons["agent.sendButton"]
        XCTAssertTrue(sendButton.waitForExistence(timeout: 4))
        if sendButton.isEnabled {
            sendButton.tap()
        }

        // Dismiss sheet cleanly
        let closeButton = app.buttons["Close"].firstMatch
        XCTAssertTrue(closeButton.waitForExistence(timeout: 5))
        closeButton.tap()
        XCTAssertTrue(app.navigationBars["Agent"].waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testBuild14AccountHubSheet() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "account-hub"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Alessandro"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["alessandro@zdr.sh"].exists)

        // Balance & Usage rows (calm read-only, zero external dashboard link)
        XCTAssertTrue(
            app.otherElements["account.balanceRow"].exists
                || app.staticTexts["account.balanceRow"].exists
                || app.staticTexts["Balance"].exists
        )
        XCTAssertTrue(
            app.otherElements["account.requestsTodayRow"].exists
                || app.staticTexts["account.requestsTodayRow"].exists
                || app.staticTexts["Requests today"].exists
        )
        XCTAssertTrue(
            app.otherElements["account.tokensTodayRow"].exists
                || app.staticTexts["account.tokensTodayRow"].exists
                || app.staticTexts["Tokens today"].exists
        )
        XCTAssertTrue(
            app.otherElements["account.spendTodayRow"].exists
                || app.staticTexts["account.spendTodayRow"].exists
                || app.staticTexts["Spend today"].exists
        )

        // App Store Guideline 3.1.1 & copy hygiene: zero external dashboard CTA, zero MicroVM jargon
        XCTAssertFalse(app.buttons["Open the full dashboard"].exists)
        XCTAssertFalse(app.staticTexts["Open the full dashboard"].exists)
        XCTAssertFalse(app.staticTexts["MicroVM boxes"].exists)

        // Scroll to Beta client (Cloud sandboxes count) and Hosted agent navigation
        let list = app.collectionViews.firstMatch
        for _ in 0..<3 where !app.buttons["account.hostedAgentRow"].exists {
            if list.exists { list.swipeUp() } else { app.swipeUp() }
        }
        let sandboxesPredicate = NSPredicate(format: "label CONTAINS 'Cloud sandboxes' AND label CONTAINS '2'")
        XCTAssertTrue(
            app.staticTexts.matching(sandboxesPredicate).firstMatch.waitForExistence(timeout: 5)
                || app.buttons["account.cloudSandboxesRow"].exists
                || app.otherElements["account.cloudSandboxesRow"].exists
                || app.staticTexts["Cloud sandboxes"].exists
        )
        XCTAssertFalse(app.staticTexts["MicroVM boxes"].exists)

        let hostedAgentRow = app.buttons["account.hostedAgentRow"]
        XCTAssertTrue(hostedAgentRow.waitForExistence(timeout: 5))
        hostedAgentRow.tap()
        XCTAssertTrue(app.navigationBars["Hosted agent"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 5))

        // Open Sign out dialog and cancel cleanly
        for _ in 0..<3 where !app.buttons["account.signOutButton"].exists {
            if list.exists { list.swipeDown() } else { app.swipeDown() }
        }
        let signOutButton = app.buttons["account.signOutButton"]
        if signOutButton.waitForExistence(timeout: 3), signOutButton.isHittable {
            signOutButton.tap()
            let cancelButton = app.buttons["Cancel"].firstMatch
            if cancelButton.waitForExistence(timeout: 2) {
                cancelButton.tap()
            } else {
                // iOS 26/27 confirmationDialog popover dismisses on outside tap
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
            }
        }

        // Tap Cloud sandboxes row to verify navigation to Targets (Build 16)
        let sandboxesRow = app.buttons["account.cloudSandboxesRow"]
        for _ in 0..<3 where !sandboxesRow.isHittable {
            if list.exists { list.swipeUp() } else { app.swipeUp() }
        }
        if sandboxesRow.waitForExistence(timeout: 3), sandboxesRow.isHittable {
            sandboxesRow.tap()
            if app.navigationBars["Targets"].waitForExistence(timeout: 4) {
                app.buttons["Close"].firstMatch.tap()
            }
        } else {
            // Dismiss sheet cleanly
            let closeButton = app.buttons["Close"].firstMatch
            XCTAssertTrue(closeButton.waitForExistence(timeout: 5))
            closeButton.tap()
            XCTAssertTrue(app.navigationBars["Account"].waitForNonExistence(timeout: 5))
        }
    }

    @MainActor
    func testBuild16UpdateGateAndSettingsVoiceNotifications() throws {
        // 1. Update-required gate (--qa-scene app-update-required)
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "app-update-required"]
        app.launch()

        let gateRoot = app.otherElements["updateGate.root"].exists
            ? app.otherElements["updateGate.root"]
            : app.descendants(matching: .any)["updateGate.root"]
        XCTAssertTrue(gateRoot.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["updateGate.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["updateGate.updateButton"].waitForExistence(timeout: 5))
        let recheckButton = app.buttons["updateGate.recheckButton"]
        XCTAssertTrue(recheckButton.waitForExistence(timeout: 5))
        let burnButton = app.buttons["updateGate.burnButton"]
        XCTAssertTrue(burnButton.waitForExistence(timeout: 5))

        // Exercise Check again button and Burn local data confirmation dialog on update gate
        if recheckButton.isHittable {
            recheckButton.tap()
        }
        if burnButton.isHittable {
            burnButton.tap()
            let cancelBurn = app.buttons["Cancel"].firstMatch
            if cancelBurn.waitForExistence(timeout: 3) {
                cancelBurn.tap()
            } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
            }
        }

        // 2. Settings renders Voice & Dictation, Notifications, Check for updates, and History downgrade confirmation
        app.terminate()
        app.launchArguments = ["--qa-scene", "settings"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        let settingsList = app.collectionViews.firstMatch

        // Trigger destructive history downgrade confirmation dialogs and cancel cleanly
        let historyPicker = app.buttons["settings.historyPolicyPicker"].firstMatch
        for _ in 0..<4 where !historyPicker.isHittable {
            if settingsList.exists { settingsList.swipeUp() } else { app.swipeUp() }
        }
        if historyPicker.waitForExistence(timeout: 4), historyPicker.isHittable {
            historyPicker.tap()
            let tempOption = app.buttons["Temporary (RAM only)"].firstMatch
            if tempOption.waitForExistence(timeout: 3) {
                tempOption.tap()
                let cancelDowngrade = app.buttons["Cancel"].firstMatch
                if cancelDowngrade.waitForExistence(timeout: 3) {
                    cancelDowngrade.tap()
                } else {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
                }
            }
            if historyPicker.isHittable {
                historyPicker.tap()
                let autoBurnOption = app.buttons["Auto-burn after 24 hours"].firstMatch
                if autoBurnOption.waitForExistence(timeout: 3) {
                    autoBurnOption.tap()
                    let cancelDowngrade = app.buttons["Cancel"].firstMatch
                    if cancelDowngrade.waitForExistence(timeout: 3) {
                        cancelDowngrade.tap()
                    } else {
                        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
                    }
                }
            }
        }

        let voicePicker = app.buttons["settings.voiceLanguagePicker"]
        for _ in 0..<5 where !voicePicker.exists {
            if settingsList.exists { settingsList.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(voicePicker.waitForExistence(timeout: 5))
        if voicePicker.isHittable {
            voicePicker.tap()
            let autoOption = app.buttons["Automatic (All languages)"].firstMatch
            if autoOption.waitForExistence(timeout: 3) {
                autoOption.tap()
            } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
            }
        }

        let notificationsToggle = app.switches["settings.notificationsToggle"].firstMatch
        for _ in 0..<4 where !notificationsToggle.exists {
            if settingsList.exists { settingsList.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(notificationsToggle.waitForExistence(timeout: 5))

        let liveActivitiesToggle = app.switches["settings.liveActivitiesToggle"].firstMatch
        for _ in 0..<4 where !liveActivitiesToggle.exists {
            if settingsList.exists { settingsList.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(liveActivitiesToggle.waitForExistence(timeout: 5))

        let checkUpdatesRow = app.buttons["settings.checkForUpdatesRow"]
        for _ in 0..<5 where !checkUpdatesRow.exists {
            if settingsList.exists { settingsList.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(checkUpdatesRow.waitForExistence(timeout: 5))
        if checkUpdatesRow.isHittable {
            checkUpdatesRow.tap()
        }

        // 3. Plan "Request changes" opens inline feedback banner and sends revision feedback
        app.terminate()
        app.launchArguments = ["--qa-scene", "canvas-agent-plan"]
        app.launch()

        let reviseButton = app.buttons["agent.planReviseButton"]
        XCTAssertTrue(reviseButton.waitForExistence(timeout: 8))
        reviseButton.tap()
        let feedbackBanner = app.otherElements["composer.planFeedbackBanner"].exists
            ? app.otherElements["composer.planFeedbackBanner"]
            : app.descendants(matching: .any)["composer.planFeedbackBanner"]
        XCTAssertTrue(feedbackBanner.waitForExistence(timeout: 5))

        let textField = app.textViews["composer.textField"].exists
            ? app.textViews["composer.textField"]
            : app.textFields["composer.textField"]
        XCTAssertTrue(textField.waitForExistence(timeout: 5))
        textField.tap()
        textField.typeText("Add a unit test for timeout recovery")
        let sendFeedbackBtn = app.buttons["composer.actionButton"]
        XCTAssertTrue(sendFeedbackBtn.waitForExistence(timeout: 4))
        sendFeedbackBtn.tap()
    }

    @MainActor
    func testBuild17PopulatedChatRemainsVisibleOnSendAndActionsClean() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-scene", "canvas-streaming-tools"]
        app.launch()

        // 1. Existing conversation messages and clean icon-only assistant action buttons are visible
        let copyButton = app.buttons["message.copyButton"].firstMatch
        let shareButton = app.buttons["message.shareButton"].firstMatch
        XCTAssertTrue(copyButton.waitForExistence(timeout: 8))
        XCTAssertTrue(shareButton.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(copyButton.frame.width, 40)
        XCTAssertGreaterThanOrEqual(copyButton.frame.height, 40)
        XCTAssertGreaterThanOrEqual(shareButton.frame.width, 40)
        XCTAssertGreaterThanOrEqual(shareButton.frame.height, 40)
        XCTAssertLessThanOrEqual(copyButton.frame.maxX, shareButton.frame.minX + 2)
        XCTAssertGreaterThan(copyButton.frame.maxY, 0)
        XCTAssertLessThan(copyButton.frame.minY, app.frame.maxY)

        // Tap Copy button and confirm it stays cleanly interactive
        copyButton.tap()

        // 2. Stop QA streaming generation so the composer switches to Send mode and Regenerate appears
        let actionButton = app.buttons["composer.actionButton"]
        XCTAssertTrue(actionButton.waitForExistence(timeout: 5))
        actionButton.tap()

        let regenerateButton = app.buttons["message.regenerateButton"].firstMatch
        if regenerateButton.waitForExistence(timeout: 4) {
            XCTAssertGreaterThanOrEqual(regenerateButton.frame.width, 40)
            XCTAssertGreaterThanOrEqual(regenerateButton.frame.height, 40)
            XCTAssertLessThanOrEqual(copyButton.frame.maxX, regenerateButton.frame.minX + 2)
            XCTAssertLessThanOrEqual(regenerateButton.frame.maxX, shareButton.frame.minX + 2)
        }

        // 3. Send a new message in the populated conversation and assert NO blank screen occurs
        let textField = app.textViews["composer.textField"].exists
            ? app.textViews["composer.textField"]
            : app.textFields["composer.textField"]
        XCTAssertTrue(textField.waitForExistence(timeout: 5))
        textField.tap()
        let followUp = "Confirm Build 17 scroll stability"
        textField.typeText(followUp)

        XCTAssertTrue(actionButton.waitForExistence(timeout: 4))
        actionButton.tap()

        // Conversation stream stays visibly populated on screen (never blanks or scrolls above viewport)
        let scrollView = app.scrollViews.firstMatch
        XCTAssertTrue(scrollView.waitForExistence(timeout: 5))
        let sentText = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", followUp)
        ).firstMatch
        let streamStillVisible = sentText.waitForExistence(timeout: 5)
            || app.buttons["message.copyButton"].firstMatch.waitForExistence(timeout: 3)
        XCTAssertTrue(streamStillVisible, "Conversation stream must remain visibly populated after sending.")

        if sentText.exists {
            XCTAssertGreaterThan(sentText.frame.height, 0)
            XCTAssertGreaterThan(sentText.frame.maxY, 0)
            XCTAssertLessThan(sentText.frame.minY, app.frame.maxY)
        }
        XCTAssertTrue(app.buttons["topBar.sessionsButton"].exists)
        XCTAssertTrue(app.buttons["topBar.targetPill"].exists)
    }
}
