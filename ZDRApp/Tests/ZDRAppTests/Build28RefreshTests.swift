import Foundation
import Testing
import os
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRApp
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

/// Build 28 (2026-12-28) Harness Refresh guards: emerald brand, retired hosted
/// Agent entry points, passkey-first sign-in copy, and named pairing states.
struct Build28RefreshTests {
    // MARK: - Retired hosted Agent surface

    @Test @MainActor func noHostedAgentEntryPointsInAppSources() throws {
        let root = try resolveRepoRoot()
        let appRoot = root.appendingPathComponent("ZDRApp/App")
        let deadViews = ["HostedAgentSheetView.swift", "HostedAgentSettingsView.swift"]
        let ownedUI = [
            "Features/SettingsSheetView.swift",
            "Features/AccountHubView.swift",
            "Features/SessionDrawerSheetView.swift",
            "Features/OnboardingSetupView.swift",
            "Features/TargetsSheetView.swift",
            "RootAgentView.swift",
            "ZDRApp.swift"
        ]

        var violations: [String] = []

        for file in collectFiles(under: appRoot, pathExtension: "swift") where !deadViews.contains(file.lastPathComponent) {
            let source = try String(contentsOf: file, encoding: .utf8)
            for needle in ["HostedAgentView(", "HostedAgentSheetView(", "HostedAgentSettingsView(", "HostedAgentRunsView("] where source.contains(needle) {
                violations.append("\(file.lastPathComponent): references \(needle)")
            }
        }

        for relative in ownedUI {
            let file = appRoot.appendingPathComponent(relative)
            let source = try String(contentsOf: file, encoding: .utf8)
            for needle in ["Hosted agent", "Hosted Agent", "hostedAgentRow", "hostedAgentButton", "sessions.agentButton", "activeSheet = .hostedAgent", "handleNotificationRoute(.hostedAgent)", "replayPendingApprovalDecisions()"] where source.contains(needle) {
                violations.append("\(relative): contains \(needle)")
            }
        }

        let settingsSrc = try String(contentsOf: appRoot.appendingPathComponent("Features/SettingsSheetView.swift"), encoding: .utf8)
        #expect(!settingsSrc.contains("hostedAgentStore()"))
        #expect(settingsSrc.contains("settings.accountHubRow"))
        #expect(settingsSrc.contains("settings.signInButton"))

        let accountSrc = try String(contentsOf: appRoot.appendingPathComponent("Features/AccountHubView.swift"), encoding: .utf8)
        #expect(!accountSrc.contains("hostedAgentStore()"))
        #expect(!accountSrc.contains("Your agent"))
        #expect(accountSrc.contains("account.signInButton"))
        #expect(accountSrc.contains("account.cloudSandboxesRow"))

        let sidebarSrc = try String(contentsOf: appRoot.appendingPathComponent("Features/SessionDrawerSheetView.swift"), encoding: .utf8)
        #expect(!sidebarSrc.contains("onOpenAgent"))
        #expect(!sidebarSrc.contains("Your agent"))
        #expect(sidebarSrc.contains("sessions.accountRow"))

        let rootSrc = try String(contentsOf: appRoot.appendingPathComponent("RootAgentView.swift"), encoding: .utf8)
        #expect(!rootSrc.contains("HostedAgentSheetView"))
        #expect(!rootSrc.contains("handleSidebarOpenAgent"))
        #expect(RootCanvasUIState.modalSheet(from: .hostedAgent) == nil)
        #expect(RootCanvasUIState.modalSheet(from: .accountHub) == .accountHub)
        #expect(RootCanvasUIState.modalSheet(from: .settings) == .settings)

        let appEntrySrc = try String(contentsOf: appRoot.appendingPathComponent("ZDRApp.swift"), encoding: .utf8)
        #expect(!appEntrySrc.contains("hostedAgentStore()"))
        #expect(!appEntrySrc.contains("openAgentNotification"))

        #expect(violations.isEmpty, "Hosted Agent entry points remain:\n\(violations.joined(separator: "\n"))")
    }

    @Test func notificationRouterIgnoresRetiredHostedActions() throws {
        #expect(HostedAgentNotificationRouter.isRetiredHostedAction(HostedAgentNotificationAction.allow))
        #expect(HostedAgentNotificationRouter.isRetiredHostedAction(HostedAgentNotificationAction.deny))
        #expect(HostedAgentNotificationRouter.isRetiredHostedAction(HostedAgentNotificationAction.open))
        #expect(!HostedAgentNotificationRouter.isRetiredHostedAction(UNNotificationDefaultActionIdentifier))

        let categories = HostedAgentNotificationRouter.allNotificationCategories()
        #expect(categories.count == 5)
        #expect(!categories.contains(where: { $0.identifier == LocalHostedAgentNotifier.approvalCategory }))
        #expect(!categories.contains(where: { $0.identifier == LocalHostedAgentNotifier.runCategory }))

        let root = try resolveRepoRoot()
        let routerSrc = try String(
            contentsOf: root.appendingPathComponent("ZDRApp/App/HostedAgentNotificationRouter.swift"),
            encoding: .utf8
        )
        #expect(!routerSrc.contains("decisionInbox.enqueue"))
        #expect(!routerSrc.contains("openAgentNotification"))
        #expect(routerSrc.contains("route != .hostedAgent"))
        #expect(routerSrc.contains("isRetiredHostedAction"))
    }

    // MARK: - Emerald brand

    @Test func brandTokensUseCanonicalEmerald() throws {
        let root = try resolveRepoRoot()
        let tokens = try String(
            contentsOf: root.appendingPathComponent("Packages/ZDRKit/Sources/ZDRDesignSystem/ZDRTokens.swift"),
            encoding: .utf8
        )
        #expect(tokens.contains("light: 0x059669"))
        #expect(tokens.contains("dark: 0x10B981"))
        for retired in ["0x7C3AED", "0xA855F7", "0xC9A0FF", "0x6D28D9", "0x5B21B6", "0xDCBFFF"] {
            #expect(!tokens.contains(retired), "Retired purple token \(retired) remains in ZDRTokens.swift")
        }
        #expect(tokens.contains("zdrBrandAccent"))
        #expect(tokens.contains("zdrBrandAccentText"))

        for asset in ["zdrBrandAccent", "zdrBrandAccentText"] {
            let contents = try String(
                contentsOf: root.appendingPathComponent("ZDRApp/Resources/Assets.xcassets/Colors/\(asset).colorset/Contents.json"),
                encoding: .utf8
            )
            // Light: #059669 = 0.020, 0.588, 0.412. Dark: #10B981 = 0.063, 0.725, 0.506.
            #expect(contents.contains("\"red\": \"0.020\""))
            #expect(contents.contains("\"green\": \"0.588\""))
            #expect(contents.contains("\"blue\": \"0.412\""))
            #expect(contents.contains("\"red\": \"0.063\""))
            #expect(contents.contains("\"green\": \"0.725\""))
            #expect(contents.contains("\"blue\": \"0.506\""))
            for retired in ["0.486", "0.929", "0.333", "0.969"] {
                #expect(!contents.contains("\"red\": \"\(retired)\"") && !contents.contains("\"blue\": \"\(retired)\""))
            }
        }

        let glassSrc = try String(
            contentsOf: root.appendingPathComponent("Packages/ZDRKit/Sources/ZDRDesignSystem/ZDRGlassChrome.swift"),
            encoding: .utf8
        )
        #expect(glassSrc.contains("Text(\"ZDR\")"))
        #expect(glassSrc.contains("Text(\".sh\")"))
        #expect(!glassSrc.contains("violet"))
        #expect(!glassSrc.contains("Text(\".\")"))

        let liveActivitySrc = try String(
            contentsOf: root.appendingPathComponent("Packages/ZDRKit/Sources/ZDRProtocol/ZDRLiveActivityViews.swift"),
            encoding: .utf8
        )
        #expect(!liveActivitySrc.contains("violet"))
        #expect(liveActivitySrc.contains("Text(\".sh\").foregroundStyle(ZDRLiveActivityPalette.emeraldAccent)"))

        let liveActivitySpec = try String(
            contentsOf: root.appendingPathComponent("Packages/ZDRKit/Sources/ZDRProtocol/ZDRLiveActivity.swift"),
            encoding: .utf8
        )
        #expect(!liveActivitySpec.contains("case violet"))
        #expect(ZDRLiveActivityPresentationSpec.accentTone(for: .thinking) == .emerald)
        #expect(ZDRLiveActivityPresentationSpec.accentTone(for: .waitingApproval) == .amber)
        #expect(ZDRLiveActivityPresentationSpec.accentTone(for: .completed) == .emerald)
    }

    @Test func appIconsAreFullSizeCanonicalAssets() throws {
        let root = try resolveRepoRoot()
        let iconDirectory = root.appendingPathComponent("ZDRApp/Resources/Assets.xcassets/AppIcon.appiconset")
        for name in ["AppIcon-Default.png", "AppIcon-Dark.png", "AppIcon-Tinted.png"] {
            let url = iconDirectory.appendingPathComponent(name)
            #expect(FileManager.default.fileExists(atPath: url.path))
            #if canImport(UIKit)
            let image = try #require(UIImage(contentsOfFile: url.path))
            #expect(image.size.width == 1024 && image.size.height == 1024)
            #endif
        }

        // Sample the generated icons: obsidian background, emerald `.sh`, white `ZDR`.
        #if canImport(UIKit)
        let defaultImage = try #require(UIImage(contentsOfFile: iconDirectory.appendingPathComponent("AppIcon-Default.png").path))
        let cgImage = try #require(defaultImage.cgImage)
        let dimension = 1024
        var pixels = [UInt8](repeating: 0, count: dimension * dimension * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: dimension,
                height: dimension,
                bitsPerComponent: 8,
                bytesPerRow: dimension * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: dimension, height: dimension))
            return true
        }
        #expect(rendered)
        func rgb(x: Int, y: Int) -> (Int, Int, Int) {
            let offset = (y * dimension + x) * 4
            return (Int(pixels[offset]), Int(pixels[offset + 1]), Int(pixels[offset + 2]))
        }
        let background = rgb(x: 8, y: 8)
        #expect(background.0 == 10 && background.1 == 10 && background.2 == 11)
        // `.sh` glyph region sits to the right of the white `ZDR` wordmark.
        var foundEmerald = false
        for x in stride(from: 560, to: 720, by: 2) {
            for y in stride(from: 430, to: 600, by: 2) {
                let pixel = rgb(x: x, y: y)
                if pixel.0 < 60 && pixel.1 > 150 && pixel.2 > 90 && pixel.2 < 170 {
                    foundEmerald = true
                    break
                }
            }
            if foundEmerald { break }
        }
        var foundWhite = false
        for x in stride(from: 180, to: 560, by: 2) {
            for y in stride(from: 430, to: 600, by: 2) {
                let pixel = rgb(x: x, y: y)
                if pixel.0 > 220 && pixel.1 > 220 && pixel.2 > 220 {
                    foundWhite = true
                    break
                }
            }
            if foundWhite { break }
        }
        #expect(foundWhite, "The ZDR wordmark should be near-white")
        #expect(foundEmerald, "The .sh suffix should use the canonical emerald")
        #endif
    }

    // MARK: - Admin operator surface preserved

    @Test func adminOperatorSurfaceIsPreserved() throws {
        let root = try resolveRepoRoot()
        let transport = try String(
            contentsOf: root.appendingPathComponent("Packages/ZDRKit/Sources/ZDRProtocol/AdminTransport.swift"),
            encoding: .utf8
        )
        for endpoint in [
            "/api/auth/login",
            "/api/auth/login/mfa",
            "/api/auth/stepup",
            "/api/auth/me",
            "/api/auth/logout",
            "/api/auth/passkeys/login/begin",
            "/api/auth/passkeys/login/finish",
            "/api/auth/stepup/passkey/begin",
            "/api/auth/stepup/passkey/finish",
            "/api/admin/pulse",
            "/api/admin/events",
            "/api/admin/overview",
            "/api/admin/economics",
            "/api/admin/customers",
            "/api/admin/pricing/policy",
            "/api/admin/pricing/apply",
            "/api/admin/webhook",
            "/api/admin/invitations",
            "/api/admin/push/devices"
        ] {
            #expect(transport.contains(endpoint), "Admin endpoint was removed: \(endpoint)")
        }
        #expect(transport.contains("admin/push/devices") && transport.contains("registerPushDevice"))
        #expect(transport.contains("unregisterPushDevice"))
        #expect(transport.contains("/api/ws"))

        let console = try String(
            contentsOf: root.appendingPathComponent("ZDRApp/App/Features/AdminConsoleView.swift"),
            encoding: .utf8
        )
        #expect(console.contains("admin.passkeySignInButton"))
        #expect(console.contains("admin.mfaPasskeyButton"))
        #expect(console.contains("Use a passkey instead"))
        #expect(console.contains("Sign in with a passkey"))
        #expect(!console.lowercased().contains("purple"))
        #expect(!console.contains("LinearGradient"))
        #expect(!console.contains("HostedAgentView"))
        #expect(!console.contains("Hosted agent"))

        let store = try String(
            contentsOf: root.appendingPathComponent("ZDRApp/Tests/ZDRAppTests/Wave125AdminManagementAppTests.swift"),
            encoding: .utf8
        )
        #expect(store.contains("passkey") || store.contains("Passkey"))

        let appEntry = try String(
            contentsOf: root.appendingPathComponent("ZDRApp/App/ZDRApp.swift"),
            encoding: .utf8
        )
        #expect(appEntry.contains("registerForRemoteNotifications"))
        #expect(appEntry.contains("registerAdminPushDevice"))
        #expect(appEntry.contains("adminBackgroundRefreshHandler"))
        #expect(appEntry.contains("adminPushTokenHandler"))

        let categories = HostedAgentNotificationRouter.allNotificationCategories()
        #expect(categories.contains(where: { $0.identifier == ZDRNotificationCategory.admin }))
        #expect(categories.contains(where: { $0.identifier == ZDRNotificationCategory.approval }))
        #expect(ZDRNotificationCategory.admin == "sh.zdr.notify.admin")
        #expect(ZDRNotificationCategoryRegistry.allCategories().count == 5)
    }

    // MARK: - Account-session admin push alerts

    @Test func adminPushRegistrationEligibility() {
        #expect(
            ZDRAppSessionController.shouldRegisterForAdminPush(
                isUnitTestingHost: false,
                isQASceneActive: false,
                isAdminAuthorized: true,
                wantsAccountAdminAlerts: false,
                canDeliverLocally: true
            )
        )
        #expect(
            ZDRAppSessionController.shouldRegisterForAdminPush(
                isUnitTestingHost: false,
                isQASceneActive: false,
                isAdminAuthorized: false,
                wantsAccountAdminAlerts: true,
                canDeliverLocally: true
            ),
            "A signed-in owner/admin account should register even without the legacy admin console"
        )
        #expect(
            !ZDRAppSessionController.shouldRegisterForAdminPush(
                isUnitTestingHost: false,
                isQASceneActive: false,
                isAdminAuthorized: false,
                wantsAccountAdminAlerts: false,
                canDeliverLocally: true
            )
        )
        #expect(
            !ZDRAppSessionController.shouldRegisterForAdminPush(
                isUnitTestingHost: false,
                isQASceneActive: false,
                isAdminAuthorized: true,
                wantsAccountAdminAlerts: true,
                canDeliverLocally: false
            )
        )
        #expect(
            !ZDRAppSessionController.shouldRegisterForAdminPush(
                isUnitTestingHost: true,
                isQASceneActive: false,
                isAdminAuthorized: true,
                wantsAccountAdminAlerts: true,
                canDeliverLocally: true
            )
        )
        #expect(
            !ZDRAppSessionController.shouldRegisterForAdminPush(
                isUnitTestingHost: false,
                isQASceneActive: true,
                isAdminAuthorized: true,
                wantsAccountAdminAlerts: true,
                canDeliverLocally: true
            )
        )
    }

    @Test @MainActor func accountSessionAdminPushRegistrationAndRouting() async throws {
        let suite = "zdr.test.b28.adminpush.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let protoID = "b28-admin-push-\(UUID().uuidString)"
        struct CapturedPushRequest: Sendable {
            let method: String
            let path: String
            let authorization: String?
            let body: [String: String]
        }
        let captured = OSAllocatedUnfairLock<[CapturedPushRequest]>(initialState: [])
        let mode = OSAllocatedUnfairLock<String>(initialState: "ok")
        Build28MockURLProtocol.register(id: protoID) { request in
            let path = request.url?.path ?? ""
            let bodyData = request.httpBody ?? Data()
            let json = (try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]) ?? [:]
            let stringBody = json.reduce(into: [String: String]()) { result, pair in
                if let value = pair.value as? String { result[pair.key] = value }
            }
            captured.withLock {
                $0.append(
                    CapturedPushRequest(
                        method: request.httpMethod ?? "",
                        path: path,
                        authorization: request.value(forHTTPHeaderField: "Authorization"),
                        body: stringBody
                    )
                )
            }
            let status: Int
            let responseBody: String
            switch (request.httpMethod ?? "", path) {
            case ("POST", "/v1/admin/push/devices"):
                if mode.withLock({ $0 }) == "forbidden" {
                    status = 403
                    responseBody = #"{"error":"admin_required"}"#
                } else {
                    status = 200
                    responseBody = #"{"device":{"token":"abc123","environment":"production","device_name":"Test iPhone"}}"#
                }
            case ("DELETE", "/v1/admin/push/devices/abc123"):
                status = 204
                responseBody = ""
            case ("POST", "/v1/cli/logout"):
                status = 200
                responseBody = "{}"
            default:
                status = 404
                responseBody = #"{"error":"not_found"}"#
            }
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "https://zdr.sh")!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(responseBody.utf8))
        }
        defer { Build28MockURLProtocol.unregister(id: protoID) }

        let cloud = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:9")!,
            apiOrigin: URL(string: "http://127.0.0.1:9")!,
            apiKey: "zdr_test_b28_account_key",
            session: Build28MockURLProtocol.makeSession(handlerID: protoID),
            allowLoopbackForTesting: true
        )
        let coordinator = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: cloud,
            allowLoopbackForTesting: true
        )

        // Signed out: no account alerts and no network attempt.
        #expect(!coordinator.wantsAccountAdminPushAlerts)
        #expect(await coordinator.registerAccountAdminPushDevice(token: "abc123", environment: "production", deviceName: "Test iPhone") == false)
        #expect(captured.withLock { $0 }.isEmpty)

        // Signed in with notifications + admin alerts preference on.
        coordinator.cloudAuthState = .signedIn(email: "owner@zdr.sh", accountName: "Owner", balanceEur: 10)
        coordinator.notificationPreferences = ZDRNotificationPreferences(isEnabled: true, notifyOnAdminEvents: true)
        #expect(coordinator.wantsAccountAdminPushAlerts)

        let registered = await coordinator.registerAccountAdminPushDevice(
            token: "abc123",
            environment: "production",
            deviceName: "Test iPhone"
        )
        #expect(registered)
        let registerRequest = try #require(captured.withLock { $0 }.first(where: { $0.path == "/v1/admin/push/devices" }))
        #expect(registerRequest.method == "POST")
        #expect(registerRequest.authorization == "Bearer zdr_test_b28_account_key")
        #expect(registerRequest.body["token"] == "abc123")
        #expect(registerRequest.body["environment"] == "production")
        #expect(registerRequest.body["device_name"] == "Test iPhone")

        // A non-admin owner/admin account gets 403: ignored, no error thrown.
        mode.withLock { $0 = "forbidden" }
        let forbidden = await coordinator.registerAccountAdminPushDevice(
            token: "abc123",
            environment: "production",
            deviceName: "Test iPhone"
        )
        #expect(forbidden == false)

        // Sign-out removes the registered token through the account path.
        mode.withLock { $0 = "ok" }
        await coordinator.signOutCloud()
        let deleteRequest = captured.withLock { $0 }.first(where: { $0.method == "DELETE" && $0.path == "/v1/admin/push/devices/abc123" })
        #expect(deleteRequest != nil, "Sign-out should unregister the account-session APNs token")
        #expect(deleteRequest?.authorization == "Bearer zdr_test_b28_account_key")

        // Admin notification tap: the legacy admin console opens when active;
        // otherwise a signed-in account lands on Account instead of doing nothing.
        let controller = ZDRAppSessionController(
            coordinator: coordinator,
            intentRouter: ZDRIntentRouter(),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp"] }
        )
        await controller.bootstrapIfUnlocked()
        coordinator.cloudAuthState = .signedOut
        coordinator.activeSheet = nil
        controller.handleNotificationRoute(.admin)
        #expect(coordinator.activeSheet == nil)

        coordinator.cloudAuthState = .signedIn(email: "owner@zdr.sh", accountName: "Owner", balanceEur: 10)
        controller.handleNotificationRoute(.admin)
        #expect(coordinator.activeSheet == .accountHub)
        coordinator.activeSheet = nil

        coordinator.applyQAScene(.admin)
        coordinator.activeSheet = nil
        controller.handleNotificationRoute(.admin)
        #expect(coordinator.activeSheet == .admin)
    }

    // MARK: - Pairing confirmation and success

    @Test func pairingCopyNamesTheComputer() throws {
        #expect(PairingSheetView.confirmationTitle(for: "macbook-pro") == "Pair macbook-pro")
        #expect(PairingSheetView.confirmationButtonTitle(for: "macbook-pro") == "Pair macbook-pro")
        #expect(PairingSheetView.successTitle(for: "macbook-pro") == "Paired with macbook-pro")
        #expect(PairingSheetView.successDetail(for: "macbook-pro") == "macbook-pro is ready for private remote sessions.")

        let root = try resolveRepoRoot()
        let src = try String(
            contentsOf: root.appendingPathComponent("ZDRApp/App/Features/PairingSheetView.swift"),
            encoding: .utf8
        )
        #expect(src.contains("pairing.confirmationTitle"))
        #expect(src.contains("pairing.successTitle"))
        #expect(src.contains("pairing.verificationCode"))
        #expect(src.contains("pairing.confirmButton"))
        #expect(src.contains("pairing.mismatchButton"))
        #expect(src.contains("Enter pairing link"))
        #expect(src.contains("Paste"))
        #expect(!src.contains("Confirm and pair"))
        #expect(!src.contains("Confirm on both devices"))
        #expect(!src.contains("Device paired"))
        #expect(!src.contains("X25519MLKEM768"))
        #expect(!src.contains("ML-DSA"))
        #expect(!src.contains("post-quantum"))
        #expect(!src.contains("\u{2014}"))

        // Revoke/unpair remains present in Settings and persists through the coordinator.
        let settingsSrc = try String(
            contentsOf: root.appendingPathComponent("ZDRApp/App/Features/SettingsSheetView.swift"),
            encoding: .utf8
        )
        #expect(settingsSrc.contains("Revoke device"))
        #expect(settingsSrc.contains("revokePairedHarness"))
        #expect(settingsSrc.contains("pairedDeviceRowLabel"))
    }

    // MARK: - Passkey-first sign-in

    @Test func signInLeadsWithPasskeyAndDemotesAPIKeys() throws {
        #expect(DeviceLoginSheetView.signInHeadline == "Sign in with ZDR.sh")
        #expect(DeviceLoginSheetView.signInMethodsSummary.hasPrefix("Passkey first."))
        #expect(DeviceLoginSheetView.signInMethodsSummary.contains("passkey"))
        #expect(DeviceLoginSheetView.signInMethodsSummary.contains("password"))
        #expect(DeviceLoginSheetView.signInMethodsSummary.contains("Google"))
        #expect(DeviceLoginSheetView.signInMethodsSummary.contains("GitHub"))
        #expect(!DeviceLoginSheetView.signInMethodsSummary.contains("API key"))
        #expect(DeviceLoginSheetView.apiKeySecondaryTitle.contains("Advanced"))
        #expect(DeviceLoginSheetView.apiKeySecondaryTitle.contains("API key"))

        #expect(OnboardingSetupView.connectSubtitle.hasPrefix("Passkey first."))
        #expect(OnboardingSetupView.connectSubtitle.contains("password"))
        #expect(OnboardingSetupView.connectSubtitle.contains("Google"))
        #expect(OnboardingSetupView.connectSubtitle.contains("GitHub"))
        #expect(OnboardingSetupView.apiKeySecondaryTitle.contains("Advanced"))
        #expect(OnboardingSetupView.welcomeHeadline == "Private AI inference. Zero data retention.")
        #expect(!OnboardingSetupView.connectSubtitle.contains("paste an API key"))

        let root = try resolveRepoRoot()
        let loginSrc = try String(
            contentsOf: root.appendingPathComponent("ZDRApp/App/Features/DeviceLoginSheetView.swift"),
            encoding: .utf8
        )
        #expect(loginSrc.contains("deviceLogin.manualKeyButton"))
        #expect(loginSrc.contains("signInMethodsSummary"))
        #expect(loginSrc.contains("Continue to ZDR.sh"))
        #expect(loginSrc.contains("Get a new code"))
        #expect(loginSrc.contains("Waiting for approval in browser"))
        #expect(!loginSrc.contains("Text(\"Enter API key\")"))
        #expect(!loginSrc.contains("Sign in with your ZDR.sh account"))

        let onboardingSrc = try String(
            contentsOf: root.appendingPathComponent("ZDRApp/App/Features/OnboardingSetupView.swift"),
            encoding: .utf8
        )
        #expect(onboardingSrc.contains("onboarding.apiKeyExpandButton"))
        #expect(onboardingSrc.contains("apiKeySecondaryTitle"))
        #expect(onboardingSrc.contains("connectSubtitle"))
        #expect(!onboardingSrc.contains("Sign in with your account or paste an API key"))

        let rootSrc = try String(
            contentsOf: root.appendingPathComponent("ZDRApp/App/RootAgentView.swift"),
            encoding: .utf8
        )
        #expect(rootSrc.contains("canvas.signInHint"))
        #expect(rootSrc.contains("Passkey first. Password, Google or GitHub also work."))
        #expect(rootSrc.contains("Sign in with ZDR.sh"))

        let accountSrc = try String(
            contentsOf: root.appendingPathComponent("ZDRApp/App/Features/AccountHubView.swift"),
            encoding: .utf8
        )
        #expect(accountSrc.contains("Advanced: use an API key"))
        #expect(accountSrc.contains("account.signInButton"))
    }

    // MARK: - Helpers

    private func resolveRepoRoot() throws -> URL {
        // #filePath -> <repo>/ZDRApp/Tests/ZDRAppTests/Build28RefreshTests.swift
        let fileURL = URL(fileURLWithPath: #filePath)
        return fileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func collectFiles(under root: URL, pathExtension: String) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil
        ) else {
            return []
        }
        var urls: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == pathExtension {
            urls.append(url)
        }
        return urls.sorted { $0.path < $1.path }
    }
}


// MARK: - Mock URL protocol for account-session admin push tests

private final class Build28MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]

    static func register(id: String, handler: @escaping Handler) {
        lock.withLock { handlers[id] = handler }
    }

    static func unregister(id: String) {
        lock.withLock { handlers[id] = nil }
    }

    static func makeSession(handlerID: String) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Build28MockURLProtocol.self]
        config.httpAdditionalHeaders = ["X-ZDR-Mock-Handler": handlerID]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let id = request.value(forHTTPHeaderField: "X-ZDR-Mock-Handler"),
              let handler = Self.lock.withLock({ Self.handlers[id] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        var req = request
        if req.httpBody == nil, let stream = req.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                data.append(buf, count: n)
            }
            req.httpBody = data
        }
        do {
            let (response, data) = try handler(req)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
