import AppIntents
import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRApp
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

private struct MockBiometricGate: BiometricAuthenticating {
    let result: Result<Bool, Error>

    func confirmHighRiskApproval(reason: String) async throws -> Bool {
        try result.get()
    }
}

private enum MockIntentTestError: LocalizedError {
    case authFailed
    case confirmationDeclined

    var errorDescription: String? {
        switch self {
        case .authFailed: return "Face ID verification failed."
        case .confirmationDeclined: return "Burn cancelled."
        }
    }
}

@Suite(.serialized)
struct ZDRAppIntentsTests {
    @MainActor
    private func makeCoordinator() -> HarnessCoordinator {
        let suite = "zdr.test.intents.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        return HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            allowLoopbackForTesting: true
        )
    }

    @Test @MainActor func appIntentsMetadataAndShortcutsAreValid() {
        #expect(NewPrivateChatIntent.openAppWhenRun == true)
        #expect(AskZDRIntent.openAppWhenRun == true)
        #expect(CreateZDRPictureIntent.openAppWhenRun == true)
        #expect(BurnZDRVaultIntent.openAppWhenRun == false)
        #expect(ZDRAppShortcuts.shortcutTileColor == .navy)
        #expect(ZDRAppShortcuts.appShortcuts.count == 3)
        _ = NewPrivateChatIntent.title
        _ = NewPrivateChatIntent.description
        _ = AskZDRIntent.title
        _ = AskZDRIntent.description
        _ = CreateZDRPictureIntent.title
        _ = CreateZDRPictureIntent.description
        _ = BurnZDRVaultIntent.title
        _ = BurnZDRVaultIntent.description
    }

    @Test @MainActor func newPrivateChatAskAndPictureIntentsEnqueueAndRoute() async throws {
        let router = ZDRIntentRouter.shared
        router.clearPendingAction()
        defer {
            router.clearPendingAction()
            router.attachedCoordinator = nil
            router.burnConfirmationOverride = nil
            router.customBurnHandler = nil
        }

        @MainActor
        final class ActionCollector {
            var actions: [ZDRAppIntentAction] = []
        }
        let collector = ActionCollector()
        let observer = NotificationCenter.default.addObserver(
            forName: .zdrAppIntentAction,
            object: router,
            queue: .main
        ) { note in
            let action = note.userInfo?["action"] as? ZDRAppIntentAction
            MainActor.assumeIsolated {
                if let action {
                    collector.actions.append(action)
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let coord = makeCoordinator()
        coord.completeOnboarding()
        coord.activeSheet = .settings
        coord.isImageCreationMode = true
        let initialSessionID = coord.activeSessionID

        // 1. NewPrivateChatIntent
        _ = try await NewPrivateChatIntent().perform()
        #expect(router.pendingAction == .newPrivateChat)
        await router.consumePendingAction(with: coord)
        #expect(router.pendingAction == nil)
        #expect(coord.activeSheet == nil)
        #expect(coord.isImageCreationMode == false)
        #expect(coord.activeSessionID != initialSessionID)

        // Calling consume when nothing pending is a no-op
        await router.consumePendingAction(with: coord)

        // 2. AskZDRIntent with empty prompt falls back to new private chat
        _ = try await AskZDRIntent(prompt: "   \n ").perform()
        #expect(router.pendingAction == .newPrivateChat)
        await router.consumePendingAction(with: coord)

        // 3. AskZDRIntent with real prompt (signed in so user message is appended cleanly)
        coord.cloudAuthState = .signedIn(email: "test@zdr.sh", accountName: "Test", balanceEur: 10.0)
        let askDefault = AskZDRIntent()
        askDefault.prompt = "Summarize Swift concurrency"
        _ = try await askDefault.perform()
        #expect(router.pendingAction == .ask(prompt: "Summarize Swift concurrency"))
        await router.consumePendingAction(with: coord)
        #expect(coord.messages.contains(where: { $0.role == .user && $0.text == "Summarize Swift concurrency" }))
        coord.cancelActiveGeneration()

        // Also exercise execute(.ask) with empty prompt directly
        await router.execute(.ask(prompt: "   "), with: coord)

        // 4. CreateZDRPictureIntent without prompt
        _ = try await CreateZDRPictureIntent().perform()
        #expect(router.pendingAction == .createPicture(prompt: nil))
        await router.consumePendingAction(with: coord)
        #expect(coord.isImageCreationMode == true)

        // 5. CreateZDRPictureIntent with whitespace-only prompt
        _ = try await CreateZDRPictureIntent(prompt: "  ").perform()
        #expect(router.pendingAction == .createPicture(prompt: nil))
        router.clearPendingAction()

        // 6. CreateZDRPictureIntent with real prompt
        _ = try await CreateZDRPictureIntent(prompt: "Minimalist obsidian pebble").perform()
        #expect(router.pendingAction == .createPicture(prompt: "Minimalist obsidian pebble"))
        await router.consumePendingAction(with: coord)
        #expect(coord.isImageCreationMode == true)

        // 7. Direct execute(.burnVault) wipes ZDRMarkdownCache with zero RAM residue
        let secretMarkdown = "# Secret Note\n\n```swift\nlet token = \"burn-me\"\n```"
        _ = ZDRMarkdownCache.shared.blocks(for: secretMarkdown)
        _ = ZDRMarkdownCache.shared.inlineAttributed("Sensitive **inline** text", baseFontKey: "prose")
        _ = ZDRMarkdownCache.shared.highlightedLines("let token = \"burn-me\"", language: "swift")
        #expect(ZDRMarkdownCache.shared.cachedBlocks(for: secretMarkdown) != nil)
        #expect(ZDRMarkdownCache.shared.cachedInlineAttributed("Sensitive **inline** text", baseFontKey: "prose") != nil)
        #expect(ZDRMarkdownCache.shared.cachedHighlightedCode("let token = \"burn-me\"", language: "swift") != nil)
        #expect(ZDRMarkdownCache.shared.cachedHighlightedLines("let token = \"burn-me\"", language: "swift") != nil)

        coord.activeSheet = .sessionDrawer
        await router.execute(.burnVault, with: coord)
        #expect(coord.activeSheet == nil)
        #expect(coord.sessions.isEmpty)
        #expect(ZDRMarkdownCache.shared.cachedBlocks(for: secretMarkdown) == nil)
        #expect(ZDRMarkdownCache.shared.cachedInlineAttributed("Sensitive **inline** text", baseFontKey: "prose") == nil)
        #expect(ZDRMarkdownCache.shared.cachedHighlightedCode("let token = \"burn-me\"", language: "swift") == nil)
        #expect(ZDRMarkdownCache.shared.cachedHighlightedLines("let token = \"burn-me\"", language: "swift") == nil)

        #expect(collector.actions.count >= 5)
    }

    @Test @MainActor func build17IntentsPreservePromptDuringOnboardingSignedOutAndColdLaunchGate() async {
        let router = ZDRIntentRouter()

        // 1. Fresh coordinator with onboarding pending preserves prompt in composerDraft instead of sending
        let onboardingCoord = makeCoordinator()
        #expect(onboardingCoord.shouldPresentOnboarding == true)
        onboardingCoord.cloudAuthState = .signedIn(email: "test@zdr.sh", accountName: "Test", balanceEur: 10.0)
        await router.execute(.ask(prompt: "  Draft during onboarding  "), with: onboardingCoord)
        #expect(onboardingCoord.composerDraft == "Draft during onboarding")
        #expect(onboardingCoord.messages.isEmpty)

        await router.execute(.createPicture(prompt: "  Paper crane at dawn  "), with: onboardingCoord)
        #expect(onboardingCoord.isImageCreationMode == true)
        #expect(onboardingCoord.composerDraft == "Paper crane at dawn")
        #expect(onboardingCoord.messages.isEmpty)

        // 2. Onboarding complete but signed out on ZDR Cloud preserves prompt in composerDraft without erroring
        let signedOutCoord = makeCoordinator()
        signedOutCoord.completeOnboarding()
        signedOutCoord.cloudAuthState = .signedOut
        signedOutCoord.activeTarget = .zdrCloud
        await router.execute(.ask(prompt: "Summarize this PDF"), with: signedOutCoord)
        #expect(signedOutCoord.composerDraft == "Summarize this PDF")
        #expect(signedOutCoord.messages.isEmpty)

        // 3. Cold-launch bootstrap gating: unlocked controller with hasBootstrapped == false defers intent until bootstrap completes
        let coldCoord = makeCoordinator()
        coldCoord.completeOnboarding()
        coldCoord.lockWithFaceID = false
        let coldRouter = ZDRIntentRouter()
        let coldController = ZDRAppSessionController(
            coordinator: coldCoord,
            intentRouter: coldRouter,
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp"] }
        )
        #expect(coldController.isAppLocked == false)
        #expect(coldController.hasBootstrapped == false)

        coldRouter.enqueue(.createPicture(prompt: nil))
        await coldController.drainPendingIntentIfUnlocked()
        #expect(coldRouter.pendingAction == .createPicture(prompt: nil))
        #expect(coldCoord.isImageCreationMode == false)

        await coldController.bootstrapIfUnlocked()
        #expect(coldController.hasBootstrapped == true)
        await coldController.drainPendingIntentIfUnlocked()
        #expect(coldRouter.pendingAction == nil)
        #expect(coldCoord.isImageCreationMode == true)
    }

    @Test @MainActor func burnZDRVaultIntentConfirmationAndExecutionPaths() async throws {
        let router = ZDRIntentRouter.shared
        defer {
            router.clearPendingAction()
            router.attachedCoordinator = nil
            router.burnConfirmationOverride = nil
            router.customBurnHandler = nil
        }

        // Path A: Unmocked requestConfirmation in unit-test context throws cleanly (exercises confirmation branch)
        router.burnConfirmationOverride = nil
        var threwOutsideSiri = false
        do {
            _ = try await BurnZDRVaultIntent().perform()
        } catch {
            threwOutsideSiri = true
        }
        #expect(threwOutsideSiri)

        // Path B: Confirmation declined throws and does not burn
        var burned = false
        router.burnConfirmationOverride = { throw MockIntentTestError.confirmationDeclined }
        router.customBurnHandler = { burned = true }
        do {
            _ = try await BurnZDRVaultIntent().perform()
            Issue.record("Expected declined confirmation to throw")
        } catch {
            #expect(!burned)
        }

        // Path C: Confirmation accepted runs customBurnHandler and wipes markdown cache
        let pathCMarkdown = "Custom burn path **residue** test"
        _ = ZDRMarkdownCache.shared.blocks(for: pathCMarkdown)
        _ = ZDRMarkdownCache.shared.inlineAttributed(pathCMarkdown, baseFontKey: "prose")
        router.burnConfirmationOverride = {}
        _ = try await BurnZDRVaultIntent().perform()
        #expect(burned)
        #expect(ZDRMarkdownCache.shared.cachedBlocks(for: pathCMarkdown) == nil)
        #expect(ZDRMarkdownCache.shared.cachedInlineAttributed(pathCMarkdown, baseFontKey: "prose") == nil)

        // Path D: Attached coordinator burn path wipes sessions & markdown cache
        router.customBurnHandler = nil
        let coord = makeCoordinator()
        coord.applyQAScene(.sessionDrawer)
        #expect(!coord.sessions.isEmpty)
        let pathDMarkdown = "Attached coordinator burn **residue** test"
        _ = ZDRMarkdownCache.shared.blocks(for: pathDMarkdown)
        _ = ZDRMarkdownCache.shared.highlightedCode("let key = 42", language: "swift")
        router.attachedCoordinator = coord
        _ = try await BurnZDRVaultIntent().perform()
        #expect(coord.sessions.isEmpty)
        #expect(coord.activeSheet == nil)
        #expect(ZDRMarkdownCache.shared.cachedBlocks(for: pathDMarkdown) == nil)
        #expect(ZDRMarkdownCache.shared.cachedHighlightedCode("let key = 42", language: "swift") == nil)

        // Path E: Standalone VaultBurnService path (cold background Siri burn) wipes vault & markdown cache
        router.attachedCoordinator = nil
        let pathEMarkdown = "Standalone cold Siri burn **residue** test"
        _ = ZDRMarkdownCache.shared.blocks(for: pathEMarkdown)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-intent-burn-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try await router.performVaultBurn(
            keychain: InMemoryKeychainStorage(),
            vaultDirectoryURL: tempDir
        )
        #expect(ZDRMarkdownCache.shared.cachedBlocks(for: pathEMarkdown) == nil)
    }

    @Test @MainActor func appSessionControllerLifecycleLockingURLsAndIntents() async {
        let coord = makeCoordinator()
        coord.lockWithFaceID = true

        let localRouter = ZDRIntentRouter()
        var recordedModes: [PrivacyOverlayMode] = []
        var capturedUnlockCallback: (@MainActor () -> Void)?

        let controller = ZDRAppSessionController(
            coordinator: coord,
            intentRouter: localRouter,
            appLockGate: MockBiometricGate(result: .failure(MockIntentTestError.authFailed)),
            overlayPresenter: { mode, onUnlock in
                recordedModes.append(mode)
                capturedUnlockCallback = onUnlock
            },
            processArgumentsProvider: { ["ZDRApp"] }
        )

        #expect(controller.isAppLocked == true)
        #expect(controller.overlayMode(for: .background) == .privacyVeil)
        #expect(controller.overlayMode(for: .inactive) == .privacyVeil)
        #expect(controller.overlayMode(for: .active) == .locked(errorMessage: nil))

        // Defer pairing URL and AppIntent while locked; reject oversized DoS deep links (> 512 bytes)
        let pairURL = URL(string: "zdr://pair/v1?pt=testtoken")!
        let oversizedPairURL = URL(string: "zdr://pair/v1?pt=" + String(repeating: "a", count: 520))!
        let ignoredURL = URL(string: "https://zdr.sh/privacy")!
        controller.handleIncomingURL(ignoredURL)
        controller.handleIncomingURL(oversizedPairURL)
        #expect(controller.pendingIncomingURL == nil)

        controller.handleIncomingURL(pairURL)
        #expect(controller.pendingIncomingURL == pairURL)

        localRouter.enqueue(.newPrivateChat)
        await controller.drainPendingIntentIfUnlocked()
        #expect(localRouter.pendingAction == .newPrivateChat)

        // Failed Face ID unlock stores error message and MUST NOT decrypt vault / bootstrap while locked
        await controller.performInitialTask(scenePhase: .active)
        #expect(controller.isAppLocked == true)
        #expect(controller.lockErrorMessage == "Face ID verification failed.")
        #expect(controller.hasBootstrapped == false)

        // Repeated performInitialTask while still locked keeps vault sealed
        await controller.performInitialTask(scenePhase: .active)
        #expect(controller.hasBootstrapped == false)

        // Trigger overlay unlock closure
        capturedUnlockCallback?()

        // Declined biometric result (false without throwing) clears prior error and stays locked
        let coordDeclined = makeCoordinator()
        coordDeclined.lockWithFaceID = true
        var declinedModes: [PrivacyOverlayMode] = []
        let declinedController = ZDRAppSessionController(
            coordinator: coordDeclined,
            intentRouter: ZDRIntentRouter(),
            appLockGate: MockBiometricGate(result: .success(false)),
            overlayPresenter: { mode, _ in declinedModes.append(mode) },
            processArgumentsProvider: { ["ZDRApp"] }
        )
        declinedController.lockErrorMessage = "Stale error"
        await declinedController.unlockApp(scenePhase: .active)
        #expect(declinedController.isAppLocked == true)
        #expect(declinedController.lockErrorMessage == nil)
        #expect(declinedModes.last == .locked(errorMessage: nil))

        // Now test successful unlock draining deferred URL and deferred intent
        let successRouter = ZDRIntentRouter()
        let coord2 = makeCoordinator()
        coord2.lockWithFaceID = true
        let controller2 = ZDRAppSessionController(
            coordinator: coord2,
            intentRouter: successRouter,
            appLockGate: MockBiometricGate(result: .success(true)),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp"] }
        )
        controller2.handleIncomingURL(pairURL)
        successRouter.enqueue(.createPicture(prompt: nil))
        await controller2.unlockApp(scenePhase: .active)
        #expect(controller2.isAppLocked == false)
        #expect(controller2.hasBootstrapped == true)
        #expect(controller2.pendingIncomingURL == nil)
        #expect(successRouter.pendingAction == nil)
        #expect(coord2.isImageCreationMode == true)
        #expect(controller2.overlayMode(for: .active) == .hidden)

        // Calling performInitialTask / unlockApp when already unlocked skips duplicate bootstrap
        await controller2.performInitialTask(scenePhase: .active)
        await controller2.unlockApp(scenePhase: .active)

        // Scene phase transitions
        controller2.handleScenePhaseChange(.inactive)
        controller2.handleScenePhaseChange(.background)
        #expect(controller2.isAppLocked == true)
        controller2.handleScenePhaseChange(.active)
        for _ in 0..<100 where controller2.isAppLocked {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(controller2.isAppLocked == false)

        // Active when unlocked drains pending intent
        successRouter.enqueue(.newPrivateChat)
        controller2.handleScenePhaseChange(.active)
        for _ in 0..<100 where successRouter.pendingAction != nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(successRouter.pendingAction == nil)

        // ZDRAppSessionController wires coordinator.onVaultBurned -> wipes ZDRMarkdownCache with zero RAM residue
        let hookMarkdown = "## Burn Hook Verification\n\n```swift\nlet secret = \"wipe-ram\"\n```"
        _ = ZDRMarkdownCache.shared.blocks(for: hookMarkdown)
        _ = ZDRMarkdownCache.shared.inlineAttributed("Burn hook **inline** verification", baseFontKey: "prose")
        _ = ZDRMarkdownCache.shared.highlightedLines("let secret = \"wipe-ram\"", language: "swift")
        #expect(ZDRMarkdownCache.shared.cachedBlocks(for: hookMarkdown) != nil)
        #expect(ZDRMarkdownCache.shared.cachedInlineAttributed("Burn hook **inline** verification", baseFontKey: "prose") != nil)
        #expect(ZDRMarkdownCache.shared.cachedHighlightedCode("let secret = \"wipe-ram\"", language: "swift") != nil)
        #expect(ZDRMarkdownCache.shared.cachedHighlightedLines("let secret = \"wipe-ram\"", language: "swift") != nil)

        await coord2.burnAllSessions()
        #expect(ZDRMarkdownCache.shared.cachedBlocks(for: hookMarkdown) == nil)
        #expect(ZDRMarkdownCache.shared.cachedInlineAttributed("Burn hook **inline** verification", baseFontKey: "prose") == nil)
        #expect(ZDRMarkdownCache.shared.cachedHighlightedCode("let secret = \"wipe-ram\"", language: "swift") == nil)
        #expect(ZDRMarkdownCache.shared.cachedHighlightedLines("let secret = \"wipe-ram\"", language: "swift") == nil)

        // Single-session burn also invokes onVaultBurned and wipes ZDRMarkdownCache completely
        let singleBurnMarkdown = "Single session burn **secret**"
        _ = ZDRMarkdownCache.shared.blocks(for: singleBurnMarkdown)
        _ = ZDRMarkdownCache.shared.inlineAttributed(singleBurnMarkdown, baseFontKey: "prose")
        #expect(ZDRMarkdownCache.shared.cachedBlocks(for: singleBurnMarkdown) != nil)
        let sessionToBurn = ConversationSession(
            id: "s-burn-single",
            title: "Sensitive",
            targetName: "ZDR Cloud",
            messages: [ChatMessage(role: .assistant, text: singleBurnMarkdown)]
        )
        coord2.sessions = [sessionToBurn]
        await coord2.burnSession(id: sessionToBurn.id)
        #expect(ZDRMarkdownCache.shared.cachedBlocks(for: singleBurnMarkdown) == nil)
        #expect(ZDRMarkdownCache.shared.cachedInlineAttributed(singleBurnMarkdown, baseFontKey: "prose") == nil)

        // Color scheme resolution across arguments & appearances
        let lightArgController = ZDRAppSessionController(
            coordinator: coord2,
            intentRouter: ZDRIntentRouter(),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp", "--appearance", "light"] }
        )
        #expect(lightArgController.resolvedColorScheme == .light)

        let darkArgController = ZDRAppSessionController(
            coordinator: coord2,
            intentRouter: ZDRIntentRouter(),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp", "--appearance", "dark"] }
        )
        #expect(darkArgController.resolvedColorScheme == .dark)

        let defaultArgController = ZDRAppSessionController(
            coordinator: coord2,
            intentRouter: ZDRIntentRouter(),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp", "--appearance", "auto"] }
        )
        #expect(defaultArgController.resolvedColorScheme == nil)

        let qaController = ZDRAppSessionController(
            coordinator: coord2,
            intentRouter: ZDRIntentRouter(),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp", "--qa-scene", "canvas-empty"] }
        )
        #expect(qaController.isAppLocked == false)
        #expect(qaController.resolvedColorScheme == nil)

        coord2.appearance = .system
        #expect(controller2.resolvedColorScheme == nil)
        coord2.appearance = .light
        #expect(controller2.resolvedColorScheme == .light)
        coord2.appearance = .dark
        #expect(controller2.resolvedColorScheme == .dark)
        #expect(!recordedModes.isEmpty)
    }

    @Test @MainActor func privacyOverlayWindowControllerTransitionsAndIdempotency() {
        #if canImport(UIKit)
        let controller = PrivacyOverlayWindowController()
        var unlockTapped = false

        // Idempotent hide when not shown
        controller.update(mode: .hidden) { unlockTapped = true }
        #expect(!controller.isOverlayPresented)

        // Show privacy veil (non-interactive, alert + 1 window level)
        controller.update(mode: .privacyVeil) { unlockTapped = true }
        #expect(controller.isOverlayPresented)
        #expect(controller.overlayWindowLevel == UIWindow.Level.alert + 1)
        #expect(!controller.isOverlayInteractive)

        // Transition in-place to locked without error (interactive, reuses window)
        controller.update(mode: .locked(errorMessage: nil)) { unlockTapped = true }
        #expect(controller.isOverlayPresented)
        #expect(controller.isOverlayInteractive)

        // Transition in-place to locked with error message
        controller.update(mode: .locked(errorMessage: "Face ID cancelled.")) { unlockTapped = true }
        #expect(controller.isOverlayPresented)
        #expect(controller.isOverlayInteractive)

        // Hide and restore key window
        controller.update(mode: .hidden) { unlockTapped = true }
        #expect(!controller.isOverlayPresented)

        // Also render PrivacyOverlayContainerView in all 3 modes directly
        let modes: [PrivacyOverlayMode] = [
            .hidden,
            .privacyVeil,
            .locked(errorMessage: nil),
            .locked(errorMessage: "Biometric check failed.")
        ]
        for mode in modes {
            let host = UIHostingController(
                rootView: PrivacyOverlayContainerView(mode: mode) { unlockTapped = true }
            )
            host.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
        }
        #expect(!unlockTapped)
        #endif
    }

    @Test @MainActor func settingsBiometricDisableGuardAllResults() async {
        let okTrue = await SettingsSheetView.authenticateBiometricDisable(
            using: MockBiometricGate(result: .success(true)),
            reason: "Disable Face ID"
        )
        if case .success(let allowed) = okTrue {
            #expect(allowed == true)
        } else {
            Issue.record("Expected success(true)")
        }

        let okFalse = await SettingsSheetView.authenticateBiometricDisable(
            using: MockBiometricGate(result: .success(false)),
            reason: "Disable Face ID"
        )
        if case .success(let allowed) = okFalse {
            #expect(allowed == false)
        } else {
            Issue.record("Expected success(false)")
        }

        let failed = await SettingsSheetView.authenticateBiometricDisable(
            using: MockBiometricGate(result: .failure(MockIntentTestError.authFailed)),
            reason: "Disable Face ID"
        )
        if case .failure = failed {
            // expected
        } else {
            Issue.record("Expected failure")
        }
    }
}
