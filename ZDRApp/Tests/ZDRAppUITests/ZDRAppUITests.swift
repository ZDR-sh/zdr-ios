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
        let effortSegment = app.segmentedControls.firstMatch.buttons["High"]
        if effortSegment.waitForExistence(timeout: 2) {
            effortSegment.tap()
        }
        let secondModel = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'settings.model.'")).element(boundBy: 1)
        if secondModel.waitForExistence(timeout: 3) {
            secondModel.tap()
        } else {
            app.navigationBars.buttons.firstMatch.tap()
        }

        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))

        // Scroll to verify Lock with Face ID, Private keyboard, Haptics, Appearance, Burn, and Sign out
        let settingsList = app.collectionViews.firstMatch
        if settingsList.exists {
            settingsList.swipeUp()
        } else {
            app.swipeUp()
        }
        let faceIDToggle = app.switches["settings.lockWithFaceIDToggle"].firstMatch
        if faceIDToggle.waitForExistence(timeout: 3), (faceIDToggle.value as? String) == "0" {
            faceIDToggle.tap()
        }
        let privateKeyboardToggle = app.switches["Private keyboard"].firstMatch
        if privateKeyboardToggle.waitForExistence(timeout: 3) {
            privateKeyboardToggle.tap()
            privateKeyboardToggle.tap()
        }
        let hapticsToggle = app.switches["Haptic feedback"].firstMatch
        if hapticsToggle.waitForExistence(timeout: 3) {
            hapticsToggle.tap()
            hapticsToggle.tap()
        }
        let lightSegment = app.segmentedControls["settings.appearancePicker"].buttons["Light"]
        if lightSegment.waitForExistence(timeout: 3) {
            lightSegment.tap()
            let systemSegment = app.segmentedControls["settings.appearancePicker"].buttons["System"]
            if systemSegment.waitForExistence(timeout: 2) {
                systemSegment.tap()
            }
        }
        let burnAllBtn = app.buttons["settings.burnAllDataButton"]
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
        XCTAssertTrue(app.staticTexts["Appearance"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["About"].waitForExistence(timeout: 5))
        if settingsList.exists {
            settingsList.swipeUp()
        }
        let signOutBtn = app.buttons["settings.signOutButton"]
        if signOutBtn.waitForExistence(timeout: 3) {
            signOutBtn.tap()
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
        let toggleAll = app.buttons["targets.toggleAllModelsButton"]
        if toggleAll.waitForExistence(timeout: 5) {
            toggleAll.tap()
            XCTAssertTrue(app.staticTexts["Show fewer models"].waitForExistence(timeout: 5))
            toggleAll.tap()
        }
        // Switch to a paired computer, then reopen Targets and switch back to ZDR Cloud
        let pairedHarnessRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'targets.harness.'")).firstMatch
        if pairedHarnessRow.waitForExistence(timeout: 5) {
            pairedHarnessRow.tap()
            XCTAssertTrue(app.navigationBars["Targets"].waitForNonExistence(timeout: 5))
            let targetPill = app.buttons["topBar.targetPill"]
            XCTAssertTrue(targetPill.waitForExistence(timeout: 5))
            targetPill.tap()
            XCTAssertTrue(app.navigationBars["Targets"].waitForExistence(timeout: 5))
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

        // Delete a conversation via context menu
        let rowCountBeforeDelete = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sessions.row.'")).count
        if rowCountBeforeDelete >= 2 {
            let lastRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sessions.row.'")).element(boundBy: rowCountBeforeDelete - 1)
            if lastRow.waitForExistence(timeout: 3) {
                lastRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.0)
                let deleteAction = app.buttons["Delete"].firstMatch
                if deleteAction.waitForExistence(timeout: 3) {
                    deleteAction.tap()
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

        let modelCapsule = app.buttons["canvas.modelCapsule"]
        if modelCapsule.waitForExistence(timeout: 5) {
            modelCapsule.tap()
            XCTAssertTrue(app.navigationBars["Targets"].waitForExistence(timeout: 5))
            app.buttons["Close"].firstMatch.tap()
        }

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

        // Tap a non-image starter card to exercise send + stop generation flow
        let pictureCard = app.buttons["canvas.starter.cloud-picture"]
        if pictureCard.waitForExistence(timeout: 3), pictureCard.isHittable {
            pictureCard.swipeLeft()
        }
        let reviewStarter = app.buttons["canvas.starter.cloud-review"]
        if reviewStarter.waitForExistence(timeout: 4), reviewStarter.isHittable {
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
}
