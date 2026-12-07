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
        let toggleAll = app.buttons["targets.toggleAllModelsButton"]
        if toggleAll.waitForExistence(timeout: 5) {
            toggleAll.tap()
            XCTAssertTrue(app.staticTexts["Show fewer models"].waitForExistence(timeout: 5))
            toggleAll.tap()
        }
        let firstModel = app.buttons["targets.zdrCloudRow"]
        XCTAssertTrue(firstModel.waitForExistence(timeout: 5))
        firstModel.tap()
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

        // Open composer attach menu to verify Reasoning submenu and Create image actions
        let attachMenu = app.buttons["composer.attachMenu"]
        if attachMenu.waitForExistence(timeout: 5) {
            attachMenu.tap()
            let reasoningMenu = app.buttons["Reasoning"].firstMatch
            if reasoningMenu.waitForExistence(timeout: 3) {
                reasoningMenu.tap()
                let mediumOption = app.buttons["Medium"].firstMatch
                if mediumOption.waitForExistence(timeout: 3) {
                    mediumOption.tap()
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
                center.doubleTap()
                center.doubleTap()
                if lightboxClose.waitForExistence(timeout: 3) {
                    lightboxClose.tap()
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

        let enterManual = app.buttons["pairing.enterManualButton"]
        XCTAssertTrue(enterManual.waitForExistence(timeout: 5))
        enterManual.tap()
        let manualField = app.textViews["pairing.manualTextField"].exists
            ? app.textViews["pairing.manualTextField"]
            : app.textFields["pairing.manualTextField"]
        XCTAssertTrue(manualField.waitForExistence(timeout: 5))
        manualField.tap()
        manualField.typeText("zdr://pair/v1?invalid=1")
        let continueBtn = app.buttons["Continue"].firstMatch
        if continueBtn.waitForExistence(timeout: 3) {
            continueBtn.tap()
            let tryAgainBtn = app.buttons["Try again"].firstMatch
            if tryAgainBtn.waitForExistence(timeout: 4) {
                tryAgainBtn.tap()
                XCTAssertTrue(enterManual.waitForExistence(timeout: 5))
                enterManual.tap()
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

        // Reopen sidebar via top bar button, test scrim drag close, then reopen and tap account row
        let sessionsButton = app.buttons["topBar.sessionsButton"]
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
            let accountRow = app.buttons["sessions.accountRow"]
            if accountRow.waitForExistence(timeout: 3) {
                accountRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
        }
    }

    @MainActor
    func testDeviceLoginAndManualAPIKeySheetFlow() throws {
        let app = XCUIApplication()
        app.launch()
        // Signed-out cold launch shows Sign in to ZDR.sh button on empty canvas
        let signInButton = app.buttons["canvas.signInButton"]
        if signInButton.waitForExistence(timeout: 5) {
            signInButton.tap()
            let manualKeyBtn = app.buttons["deviceLogin.manualKeyButton"]
            if manualKeyBtn.waitForExistence(timeout: 5) {
                manualKeyBtn.tap()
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
            }
            let backBtn = app.navigationBars.buttons.firstMatch
            if backBtn.waitForExistence(timeout: 3) {
                backBtn.tap()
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
        if settingsList.exists {
            settingsList.swipeUp()
        } else {
            app.swipeUp()
        }
        let burnButton = app.buttons["settings.burnAllDataButton"]
        XCTAssertTrue(burnButton.waitForExistence(timeout: 5))
        burnButton.tap()
        let cancelBtn = app.buttons["Cancel"].firstMatch
        if cancelBtn.waitForExistence(timeout: 5) {
            cancelBtn.tap()
        }
    }
}
