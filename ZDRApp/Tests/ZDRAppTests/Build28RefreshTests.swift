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
    // MARK: - Build 29 removals and web admin entry

    @Test @MainActor func hostedAgentViewsAreRemovedAndRouterStaysGeneral() throws {
        let root = try resolveRepoRoot()
        let appRoot = root.appendingPathComponent("ZDRApp/App")
        for removed in [
            "Features/HostedAgentSheetView.swift",
            "Features/HostedAgentSettingsView.swift",
            "HostedAgentNotificationRouter.swift"
        ] {
            #expect(!FileManager.default.fileExists(atPath: appRoot.appendingPathComponent(removed).path))
        }

        var violations: [String] = []
        for file in collectFiles(under: appRoot, pathExtension: "swift") {
            let source = try String(contentsOf: file, encoding: .utf8)
            for needle in [
                "HostedAgentView(", "HostedAgentSheetView(", "HostedAgentSettingsView(",
                "HostedAgentRunsView(", "HostedAgentNotificationRouter", "sessions.agentButton",
                "account.hostedAgentRow", "settings.hostedAgentRow", "Hosted agent"
            ] where source.contains(needle) {
                violations.append("\(file.lastPathComponent): \(needle)")
            }
        }
        #expect(violations.isEmpty, "Hosted Agent UI references remain:\n\(violations.joined(separator: "\n"))")

        let routerSrc = try String(
            contentsOf: appRoot.appendingPathComponent("ZDRNotificationRouter.swift"),
            encoding: .utf8
        )
        #expect(routerSrc.contains("final class ZDRNotificationRouter"))
        #expect(!routerSrc.contains("BGTaskScheduler"))
        #expect(!routerSrc.contains("adminBackgroundRefresh"))

        let categories = ZDRNotificationRouter.allNotificationCategories()
        #expect(categories.count == 5)
        #expect(categories.contains(where: { $0.identifier == ZDRNotificationCategory.admin }))
        #expect(categories.contains(where: { $0.identifier == ZDRNotificationCategory.approval }))
        #expect(!categories.contains(where: { $0.identifier == LocalHostedAgentNotifier.approvalCategory }))
        #expect(!categories.contains(where: { $0.identifier == LocalHostedAgentNotifier.runCategory }))

        let appEntry = try String(contentsOf: appRoot.appendingPathComponent("ZDRApp.swift"), encoding: .utf8)
        #expect(appEntry.contains("ZDRNotificationRouter.shared.isAppLockedProvider"))
        #expect(!appEntry.contains("adminRefreshScheduler"))
        #expect(appEntry.contains("registerForRemoteNotifications"))
        #expect(appEntry.contains("registerAccountAdminPushDevice"))
    }

    @Test @MainActor func legacyAdminConsoleRemovedAndWebAdminEntryPresent() throws {
        let root = try resolveRepoRoot()
        let appRoot = root.appendingPathComponent("ZDRApp/App")
        let sources = root.appendingPathComponent("Packages/ZDRKit/Sources")

        var violations: [String] = []
        for file in collectFiles(under: appRoot, pathExtension: "swift") {
            let source = try String(contentsOf: file, encoding: .utf8)
            for needle in [
                "AdminConsoleView", "AdminConsoleSheetView", "AdminStore(", "AdminTransport",
                "AdminHTTPTransport", "AdminSessionStore", "AdminPasskey", "AdminPulse",
                "AdminCustomer", "AdminWebhook", "adminStore()", "isAdminAuthorized",
                "adminConsoleRow", "operatorSignInButton", "adminSignIn", "/api/admin/",
                "/api/auth/login", "/api/auth/passkeys", "/api/auth/stepup"
            ] where source.contains(needle) {
                violations.append("\(file.lastPathComponent): \(needle)")
            }
        }
        for file in collectFiles(under: sources, pathExtension: "swift") {
            let source = try String(contentsOf: file, encoding: .utf8)
            for needle in [
                "AdminStore", "AdminTransport", "AdminHTTPTransport", "AdminSessionStore",
                "AdminPasskey", "AdminModels", "AdminManagementModels", "AdminWebhookModels",
                "isAdminAuthorized", "/api/admin/", "/api/auth/login", "/api/auth/stepup"
            ] where source.contains(needle) {
                violations.append("\(file.lastPathComponent): \(needle)")
            }
        }
        #expect(violations.isEmpty, "Legacy native admin references remain:\n\(violations.joined(separator: "\n"))")

        for removed in [
            "Packages/ZDRKit/Sources/ZDRProtocol/AdminTransport.swift",
            "Packages/ZDRKit/Sources/ZDRProtocol/AdminStore.swift",
            "Packages/ZDRKit/Sources/ZDRProtocol/AdminModels.swift",
            "Packages/ZDRKit/Sources/ZDRProtocol/AdminManagementModels.swift",
            "Packages/ZDRKit/Sources/ZDRProtocol/AdminWebhookModels.swift",
            "Packages/ZDRKit/Sources/ZDRProtocol/AdminPasskey.swift",
            "ZDRApp/App/Features/AdminConsoleView.swift",
            "ZDRApp/App/Features/AdminCustomerDetailView.swift",
            "ZDRApp/App/Features/AdminCustomerManagementSections.swift",
            "ZDRApp/App/Features/AdminDirectoryViews.swift",
            "ZDRApp/App/Features/AdminWebhookView.swift"
        ] {
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(removed).path))
        }

        let settings = try String(
            contentsOf: appRoot.appendingPathComponent("Features/SettingsSheetView.swift"),
            encoding: .utf8
        )
        #expect(settings.contains("Open admin console"))
        #expect(settings.contains("settings.openAdminConsoleButton"))
        #expect(settings.contains("ZDRWebAdminView()"))
        #expect(settings.contains("coordinator.isCloudAdminAccount"))
        #expect(!settings.contains("settings.adminConsoleRow"))
        #expect(!settings.contains("Operator sign-in"))
        #expect(settings.contains("settings.notifyAdminToggle"))
        #expect(settings.contains("if coordinator.isCloudSignedIn {"))

        let webAdminURL = appRoot.appendingPathComponent("Features/ZDRWebAdminView.swift")
        #expect(FileManager.default.fileExists(atPath: webAdminURL.path))
        let webAdmin = try String(contentsOf: webAdminURL, encoding: .utf8)
        #expect(webAdmin.contains("SFSafariViewController"))
        #expect(webAdmin.contains("https://zdr.sh/admin"))
        #expect(ZDRWebAdmin.consoleURL.absoluteString == "https://zdr.sh/admin")

        // Account-session push registration remains and no legacy admin transport is used.
        let coordinator = try String(
            contentsOf: sources.appendingPathComponent("ZDRProtocol/HarnessCoordinator.swift"),
            encoding: .utf8
        )
        #expect(coordinator.contains("registerAccountAdminPushDevice"))
        #expect(coordinator.contains("registerAdminPushDevice"))
        #expect(coordinator.contains("sendAccountAdminPushTest"))
        let cloud = try String(
            contentsOf: sources.appendingPathComponent("ZDRProtocol/ZDRCloudTransport.swift"),
            encoding: .utf8
        )
        #expect(cloud.contains("v1/admin/push/devices"))
        #expect(cloud.contains("v1/admin/push/test"))
        #expect(cloud.contains("v1/admin/push/devices/"))
    }

    @Test @MainActor func legacyTelemetryRemovedAndErrorReportingDefaultsOff() throws {
        let root = try resolveRepoRoot()
        let appSources = root.appendingPathComponent("ZDRApp/App")
        let packageSources = root.appendingPathComponent("Packages/ZDRKit/Sources")

        let forbidden = [
            "ZDRClientTelemetry", "ZDRTelemetryErrorEvent", "ZDRTelemetryCategory",
            "ZDRTelemetryContextValue", "ZDRHTTPTelemetryTransport", "ZDRTelemetryChannel",
            "ZDRCrashSentinel", "ZDRCrashSentinelStore", "ZDRMetricKit", "MetricKit",
            "isTelemetryRequiredByPolicy", "telemetry_required", "telemetryEnabled",
            "isRequiredByPolicy", "isUserEnabled", "/v1/telemetry/errors",
            "telemetryReporter", "crashSentinel"
        ]
        var violations: [String] = []
        for rootURL in [appSources, packageSources] {
            for file in collectFiles(under: rootURL, pathExtension: "swift") {
                let source = try String(contentsOf: file, encoding: .utf8)
                for needle in forbidden where source.contains(needle) {
                    violations.append("\(file.lastPathComponent): \(needle)")
                }
            }
        }
        #expect(violations.isEmpty, "Legacy telemetry references remain:\n\(violations.joined(separator: "\n"))")
        for removed in ["ZDRApp/App/ZDRMetricKitCrashBridge.swift", "Packages/ZDRKit/Sources/ZDRProtocol/ZDRClientTelemetry.swift"] {
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(removed).path))
        }

        let settings = try String(
            contentsOf: appSources.appendingPathComponent("Features/SettingsSheetView.swift"),
            encoding: .utf8
        )
        #expect(settings.contains("settings.errorReportingToggle"))
        #expect(settings.contains("Send error reports"))
        #expect(settings.contains("Off by default"))
        #expect(!settings.contains("settings.telemetryRequiredRow"))
        #expect(!settings.contains("Required for beta"))

        let infoData = try Data(contentsOf: root.appendingPathComponent("ZDRApp/Resources/Info.plist"))
        let infoObj = try PropertyListSerialization.propertyList(from: infoData, format: nil)
        let info = try #require(infoObj as? [String: Any])
        #expect(info["ZDROtelLogsEndpoint"] is String)
        #expect(info["BGTaskSchedulerPermittedIdentifiers"] == nil)
        #expect(info["UIBackgroundModes"] == nil)

        // Fresh installs (and upgraded installs with the retired key) default OFF.
        let suite = "zdr.test.b29.telemetry.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "sh.zdr.telemetryEnabled")
        let coordinator = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            allowLoopbackForTesting: true
        )
        #expect(coordinator.errorReportingEnabled == false)
        #expect(coordinator.errorReporter.isEnabled == false)

        // The Settings toggle is always editable and flips reporter state.
        coordinator.errorReportingEnabled = true
        #expect(coordinator.errorReporter.isEnabled == true)
        coordinator.errorReportingEnabled = false
        #expect(coordinator.errorReporter.isEnabled == false)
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

    // MARK: - Account-session admin push alerts

    @Test func adminPushRegistrationEligibility() {
        #expect(
            ZDRAppSessionController.shouldRegisterForAdminPush(
                isUnitTestingHost: false,
                isQASceneActive: false,
                wantsAccountAdminAlerts: true,
                canDeliverLocally: true
            )
        )
        #expect(
            ZDRAppSessionController.shouldRegisterForAdminPush(
                isUnitTestingHost: false,
                isQASceneActive: false,
                wantsAccountAdminAlerts: true,
                canDeliverLocally: true
            ),
            "A signed-in account with alerts and permission should register"
        )
        #expect(
            !ZDRAppSessionController.shouldRegisterForAdminPush(
                isUnitTestingHost: false,
                isQASceneActive: false,
                wantsAccountAdminAlerts: false,
                canDeliverLocally: true
            )
        )
        #expect(
            !ZDRAppSessionController.shouldRegisterForAdminPush(
                isUnitTestingHost: false,
                isQASceneActive: false,
                wantsAccountAdminAlerts: true,
                canDeliverLocally: false
            )
        )
        #expect(
            !ZDRAppSessionController.shouldRegisterForAdminPush(
                isUnitTestingHost: true,
                isQASceneActive: false,
                wantsAccountAdminAlerts: true,
                canDeliverLocally: true
            )
        )
        #expect(
            !ZDRAppSessionController.shouldRegisterForAdminPush(
                isUnitTestingHost: false,
                isQASceneActive: true,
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
