import Foundation
import Testing
@testable import ZDRApp
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

/// Automated static and runtime compliance suite enforcing `docs/DESIGN.md` and
/// `docs/SECURITY.md` anti-slop, non-disclosure, and Liquid Glass layer rules.
struct UITextComplianceTests {
    private static let forbiddenTerms: [String] = [
        "X25519MLKEM768",
        "ML-DSA-65",
        "ML-DSA-87",
        "ML-KEM-768",
        "ML-KEM",
        "X25519",
        "Ed25519",
        "P-256",
        "P-384",
        "P-521",
        "FIPS 204",
        "CNSA",
        "BLAKE3",
        "ChaCha20",
        "Shirudo",
        "DSH v4",
        "DGX Spark",
        "Pico v2",
        "post-quantum"
    ]

    private static let forbiddenExactWords: [String] = [
        "PQC",
        "DSH",
        "SAS"
    ]

    private static let forbiddenGradients: [String] = [
        "LinearGradient",
        "AngularGradient",
        "MeshGradient"
    ]

    @Test func uiSourceFilesContainNoGradientsOrForbiddenCopy() throws {
        let repoRoot = try resolveRepoRoot()
        let uiRoots = [
            repoRoot.appendingPathComponent("ZDRApp/App"),
            repoRoot.appendingPathComponent("ZDRLiveActivityExtension"),
            repoRoot.appendingPathComponent("Packages/ZDRKit/Sources/ZDRDesignSystem")
        ]

        var swiftFiles: [URL] = []
        for root in uiRoots {
            swiftFiles.append(contentsOf: collectFiles(under: root, pathExtension: "swift"))
        }
        #expect(swiftFiles.count >= 10)

        var violations: [String] = []

        for file in swiftFiles {
            let source = try String(contentsOf: file, encoding: .utf8)
            let relative = file.path.replacingOccurrences(of: repoRoot.path + "/", with: "")

            for gradient in Self.forbiddenGradients where source.contains(gradient) {
                violations.append("\(relative): forbidden gradient \(gradient)")
            }

            let literals = extractStringLiterals(from: source)
            for literal in literals {
                violations.append(contentsOf: auditUserText(literal, context: relative))
            }
        }

        // Also scan Info.plist user-facing permission strings.
        let infoPlistURL = repoRoot.appendingPathComponent("ZDRApp/Resources/Info.plist")
        let plistData = try Data(contentsOf: infoPlistURL)
        let plistObj = try PropertyListSerialization.propertyList(from: plistData, format: nil)
        if let dict = plistObj as? [String: Any] {
            for (key, value) in dict where key.hasSuffix("UsageDescription") {
                if let text = value as? String {
                    violations.append(contentsOf: auditUserText(text, context: "Info.plist[\(key)]"))
                }
            }
        }

        #expect(violations.isEmpty, "UI compliance violations found:\n\(violations.joined(separator: "\n"))")
    }

    @Test func readingContentFilesNeverApplyLiquidGlass() throws {
        let repoRoot = try resolveRepoRoot()
        let markdownFile = repoRoot.appendingPathComponent(
            "Packages/ZDRKit/Sources/ZDRDesignSystem/ZDREditorialMarkdown.swift"
        )
        let markdownSrc = try String(contentsOf: markdownFile, encoding: .utf8)
        #expect(!markdownSrc.contains(".glassEffect"))
        #expect(!markdownSrc.contains(".zdrGlassChrome"))

        let componentsFile = repoRoot.appendingPathComponent(
            "Packages/ZDRKit/Sources/ZDRDesignSystem/ZDRComponents.swift"
        )
        let componentsSrc = try String(contentsOf: componentsFile, encoding: .utf8)
        #expect(!componentsSrc.contains(".glassEffect"))
        #expect(!componentsSrc.contains(".zdrGlassChrome"))

        let deviceActionCardFile = repoRoot.appendingPathComponent(
            "Packages/ZDRKit/Sources/ZDRDesignSystem/ZDRDeviceActionCard.swift"
        )
        let deviceActionCardSrc = try String(contentsOf: deviceActionCardFile, encoding: .utf8)
        #expect(!deviceActionCardSrc.contains(".glassEffect"))
        #expect(!deviceActionCardSrc.contains(".zdrGlassChrome"))
    }

    @Test func cloudBoardSurfacesAreGone() throws {
        let repoRoot = try resolveRepoRoot()
        let appRoot = repoRoot.appendingPathComponent("ZDRApp/App")
        var hits: [String] = []
        for file in collectFiles(under: appRoot, pathExtension: "swift") {
            let source = try String(contentsOf: file, encoding: .utf8)
            if source.contains("Cloud Board") {
                hits.append("\(file.lastPathComponent): Cloud Board")
            }
            if source.range(of: "\\bBoard\\b", options: .regularExpression) != nil {
                hits.append("\(file.lastPathComponent): Board")
            }
        }
        #expect(hits.isEmpty, "Cloud Board surfaces remain: \(hits.joined(separator: ", "))")
    }

    @Test func settingsSheetUsesNativeInsetGroupedListWithoutBoxyIconBadges() throws {
        let repoRoot = try resolveRepoRoot()
        let settingsFile = repoRoot.appendingPathComponent(
            "ZDRApp/App/Features/SettingsSheetView.swift"
        )
        let src = try String(contentsOf: settingsFile, encoding: .utf8)
        #expect(src.contains(".listStyle(.insetGrouped)"))
        #expect(!src.contains("ZDRSettingIcon("))
        #expect(!src.contains("ZDRGroupedCard"))
        #expect(!src.contains("ZDRGroupedSection"))
        #expect(!src.contains("StatusPillBadge"))
        #expect(!src.contains("accountAvatar("))
        #expect(!src.contains("ZDRMonogramAvatar"))
        #expect(!src.contains("person.crop.circle"))

        let targetsFile = repoRoot.appendingPathComponent(
            "ZDRApp/App/Features/TargetsSheetView.swift"
        )
        let targetsSrc = try String(contentsOf: targetsFile, encoding: .utf8)
        #expect(targetsSrc.contains(".listStyle(.insetGrouped)"))
        #expect(!targetsSrc.contains("ZDRSettingIcon("))
        #expect(!targetsSrc.contains("ZDRGroupedCard"))
        #expect(!targetsSrc.contains("ZDRGroupedSection"))
        #expect(!targetsSrc.contains("StatusPillBadge"))

        let sidebarFile = repoRoot.appendingPathComponent(
            "ZDRApp/App/Features/SessionDrawerSheetView.swift"
        )
        let sidebarSrc = try String(contentsOf: sidebarFile, encoding: .utf8)
        #expect(!sidebarSrc.contains("ZDRSettingIcon("))
        #expect(!sidebarSrc.contains("ZDRMicroBadge"))
        #expect(!sidebarSrc.contains("\"Private\""))
        #expect(!sidebarSrc.contains("ZDRMonogramAvatar"))

        // Streaming smoothness isolation guard: Top bar & Composer must never read streaming message state.
        let rootAgentFile = repoRoot.appendingPathComponent("ZDRApp/App/RootAgentView.swift")
        let rootSrc = try String(contentsOf: rootAgentFile, encoding: .utf8)
        #expect(rootSrc.contains("struct IsolatedTopBarView"))
        #expect(rootSrc.contains("struct IsolatedComposerBarView"))
        #expect(rootSrc.contains("struct IsolatedConversationStreamView"))

        let topBarSlice = extractTypeSlice(named: "struct IsolatedTopBarView", from: rootSrc)
        #expect(!topBarSlice.isEmpty)
        #expect(!topBarSlice.contains("coordinator.messages"))
        #expect(!topBarSlice.contains("coordinator.thinkingElapsedSeconds"))
        #expect(!topBarSlice.contains("coordinator.activeStatusVerb"))
        #expect(!topBarSlice.contains("coordinator.composerDraft"))

        let composerSlice = extractTypeSlice(named: "struct IsolatedComposerBarView", from: rootSrc)
        #expect(!composerSlice.isEmpty)
        #expect(!composerSlice.contains("coordinator.messages"))
        #expect(!composerSlice.contains("coordinator.thinkingElapsedSeconds"))
        #expect(!composerSlice.contains("coordinator.activeStatusVerb"))
        #expect(!composerSlice.contains("coordinator.pendingApproval"))
        #expect(!composerSlice.contains("coordinator.isApprovalMinimized"))
        #expect(!composerSlice.contains("coordinator.dictationAudioLevel"))

        // Build 13 lazy ShareLink + 120 Hz scroll/streaming isolation guards
        #expect(!rootSrc.contains("ShareLink(item: coordinator.redactedShareText"))
        #expect(!sidebarSrc.contains("ShareLink(item: coordinator.exportSessionMarkdown"))
        #expect(rootSrc.contains("final class StreamScrollTracker"))
        #expect(rootSrc.contains("struct LiveStreamingMessageRow"))

        // Build 13 Cloud Sandbox sheets: native insetGrouped, zero Layer-1 glass, zero billing/infra jargon
        let sandboxSheetFiles = [
            repoRoot.appendingPathComponent("ZDRApp/App/Features/CreateCloudSandboxSheetView.swift"),
            repoRoot.appendingPathComponent("ZDRApp/App/Features/CloudSandboxDetailSheetView.swift")
        ]
        let forbiddenInfraTerms = ["microvm", "cgroup", "rootfs", "firecracker", "cidr"]
        let forbiddenBillingTerms = ["€", "/hr", "eur", "top up", "app/billing", "purchase", "buy credit"]
        for sheetURL in sandboxSheetFiles {
            let sheetSrc = try String(contentsOf: sheetURL, encoding: .utf8)
            #expect(sheetSrc.contains(".listStyle(.insetGrouped)"), "\(sheetURL.lastPathComponent) must use .insetGrouped")
            #expect(!sheetSrc.contains(".glassEffect"), "\(sheetURL.lastPathComponent) must not apply Layer-1 glass")
            #expect(!sheetSrc.contains(".zdrGlassChrome"), "\(sheetURL.lastPathComponent) must not apply Layer-1 glass")
            for literal in extractStringLiterals(from: sheetSrc) {
                let low = literal.lowercased()
                for term in forbiddenInfraTerms {
                    #expect(!low.contains(term), "Forbidden infra term '\(term)' in \(sheetURL.lastPathComponent): \(literal)")
                }
                for term in forbiddenBillingTerms {
                    #expect(!low.contains(term), "Forbidden billing/pricing term '\(term)' in \(sheetURL.lastPathComponent): \(literal)")
                }
            }
        }

        // Build 14 Account Hub, Hosted Agent, and Notification Router compliance guards
        let accountHubURL = repoRoot.appendingPathComponent("ZDRApp/App/Features/AccountHubView.swift")
        let accountHubSrc = try String(contentsOf: accountHubURL, encoding: .utf8)
        #expect(accountHubSrc.contains(".listStyle(.insetGrouped)"))
        #expect(!accountHubSrc.contains("ZDRSettingIcon("))
        #expect(!accountHubSrc.contains(".glassEffect"))
        #expect(!accountHubSrc.contains(".zdrGlassChrome"))
        #expect(!accountHubSrc.contains(".buttonStyle(.glass"))
        #expect(!accountHubSrc.lowercased().contains("microvm"))
        #expect(!accountHubSrc.contains("\"Top up\""))
        #expect(!accountHubSrc.contains("app/billing"))
        #expect(!accountHubSrc.contains("Open the full dashboard"))
        #expect(!accountHubSrc.contains("https://zdr.sh/app"))
        #expect(!accountHubSrc.contains("This iPhone"))
        #expect(!accountHubSrc.contains("your iPhone"))
        #expect(!accountHubSrc.contains("\"Beta program\""))
        #expect(!accountHubSrc.contains("\"Beta client\""))

        // Build 21 AdminConsoleView compliance & isolation guards
        let adminViewURL = repoRoot.appendingPathComponent("ZDRApp/App/Features/AdminConsoleView.swift")
        let adminViewSrc = try String(contentsOf: adminViewURL, encoding: .utf8)
        #expect(adminViewSrc.contains(".listStyle(.insetGrouped)"))
        #expect(!adminViewSrc.contains(".glassEffect"))
        #expect(!adminViewSrc.contains(".zdrGlassChrome"))
        #expect(!adminViewSrc.contains(".buttonStyle(.glass"))
        #expect(!adminViewSrc.contains("ZDRSettingIcon("))
        #expect(!adminViewSrc.lowercased().contains("microvm"))
        #expect(!adminViewSrc.lowercased().contains("hermes"))
        #expect(!adminViewSrc.contains("\"Top up\""))
        #expect(!adminViewSrc.contains("app/billing"))
        #expect(!adminViewSrc.contains("iPhone"))
        #expect(!adminViewSrc.contains("ISO8601DateFormatter()"))
        #expect(adminViewSrc.contains("password = \"\""))
        #expect(adminViewSrc.contains("scenePhase"))
        #expect(adminViewSrc.contains("HostedAgentDateParsing.parse"))

        let adminTransportURL = repoRoot.appendingPathComponent("Packages/ZDRKit/Sources/ZDRProtocol/AdminTransport.swift")
        let adminTransportSrc = try String(contentsOf: adminTransportURL, encoding: .utf8)
        #expect(!adminTransportSrc.contains("/api/auth/session"))
        #expect(!adminTransportSrc.contains("HTTPCookieStorage.shared"))
        #expect(!adminTransportSrc.contains("Authorization"))

        let hostedAgentURL = repoRoot.appendingPathComponent("ZDRApp/App/Features/HostedAgentSheetView.swift")
        let hostedAgentSrc = try String(contentsOf: hostedAgentURL, encoding: .utf8)
        #expect(hostedAgentSrc.contains(".listStyle(.insetGrouped)"))
        #expect(!hostedAgentSrc.contains("ZDRSettingIcon("))
        #expect(!hostedAgentSrc.contains(".glassEffect"))
        #expect(!hostedAgentSrc.contains(".zdrGlassChrome"))
        #expect(!hostedAgentSrc.contains(".buttonStyle(.glass"))
        #expect(!hostedAgentSrc.lowercased().contains("microvm"))
        #expect(!hostedAgentSrc.lowercased().contains("hermes"))
        #expect(!hostedAgentSrc.contains("\"Top up\""))
        #expect(!hostedAgentSrc.contains("app/billing"))
        #expect(!hostedAgentSrc.contains("ISO8601DateFormatter()"))
        #expect(!hostedAgentSrc.contains("Alerts on this iPhone"))
        #expect(hostedAgentSrc.contains("EditorialMarkdownView("))
        #expect(hostedAgentSrc.contains("HostedAgentDateParsing.parse"))

        let notifRouterURL = repoRoot.appendingPathComponent("ZDRApp/App/HostedAgentNotificationRouter.swift")
        let notifRouterSrc = try String(contentsOf: notifRouterURL, encoding: .utf8)
        #expect(notifRouterSrc.contains("didRegisterForRemoteNotifications"))
        #expect(notifRouterSrc.contains("{ @Sendable task in"))
        #expect(notifRouterSrc.contains("nonisolated(unsafe) let bgTask = task"))
        #expect(!notifRouterSrc.contains("zdr.agent.pushToken"))
        #expect(!notifRouterSrc.contains("UserDefaults.standard.set("))
        #expect(notifRouterSrc.contains("isAppLockedProvider"))

        // Build 16 AppUpdateRequiredView compliance guards
        let updateGateURL = repoRoot.appendingPathComponent("ZDRApp/App/Features/AppUpdateRequiredView.swift")
        let updateGateSrc = try String(contentsOf: updateGateURL, encoding: .utf8)
        #expect(!updateGateSrc.contains(".glassEffect"))
        #expect(!updateGateSrc.contains(".zdrGlassChrome"))
        #expect(!updateGateSrc.contains(".buttonStyle(.glass"))
        #expect(!updateGateSrc.contains("ZDRSettingIcon("))
        #expect(!updateGateSrc.lowercased().contains("microvm"))
        #expect(!updateGateSrc.lowercased().contains("hermes"))
        #expect(!updateGateSrc.contains("iPhone"))
        #expect(!updateGateSrc.contains("Top up"))
        #expect(!updateGateSrc.contains("app/billing"))

        #expect(CloudModelPickerView.compactContextLabel(1_048_576) == "1M")
        #expect(CloudModelPickerView.compactContextLabel(262_144) == "262k")
    }

    @Test @MainActor func defaultSessionHistoryIsEncryptedOnDevice() {
        let suite = "zdr.test.defaultHistory.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { defaults.removePersistentDomain(forName: suite) }

        let coordinator = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            allowLoopbackForTesting: true
        )
        #expect(coordinator.historyPolicy == .encryptedOnDevice)
    }

    @Test @MainActor func runtimeStringsAndQAScenesObeyCopyHygiene() {
        var violations: [String] = []

        // Check all QA scenes (including Build 16 appUpdateRequired)
        #expect(ZDRQAScene.allCases.contains(.appUpdateRequired))
        for scene in ZDRQAScene.allCases {
            let coordinator = HarnessCoordinator(
                keychain: InMemoryKeychainStorage(),
                userDefaults: UserDefaults(suiteName: "zdr.test.compliance.\(scene.rawValue)") ?? .standard,
                allowLoopbackForTesting: true
            )
            coordinator.applyQAScene(scene)

            var strings: [String] = [
                coordinator.targetDisplayName,
                coordinator.targetSubtitle,
                coordinator.composerPlaceholder,
                coordinator.activeModelDisplayName,
                coordinator.historyPolicy.displayName,
                coordinator.historyPolicy.postureSummary
            ]
            strings.append(contentsOf: coordinator.starterPrompts)
            if let verb = coordinator.activeStatusVerb { strings.append(verb) }
            if let err = coordinator.bannerError?.message { strings.append(err) }
            for msg in coordinator.messages {
                strings.append(msg.text)
                if let r = msg.reasoning { strings.append(r) }
                for tool in msg.toolCalls {
                    strings.append(tool.title)
                    strings.append(tool.summary)
                }
                for image in msg.generatedImages {
                    strings.append(image.prompt)
                    if let err = image.errorMessage { strings.append(err) }
                }
            }
            for harness in coordinator.pairedHarnesses {
                strings.append(harness.displayName)
                strings.append(harness.connectionLabel)
                if let active = harness.activeStatusText { strings.append(active) }
            }
            if let approval = coordinator.pendingApproval {
                strings.append(approval.consequenceHeadline)
                strings.append(approval.riskTier.displayName)
                strings.append(approval.sandboxKind.displayName)
            }
            if scene == .hostedAgent {
                let agentStore = coordinator.hostedAgentStore()
                strings.append(agentStore.statusSummary)
                if let agent = agentStore.agent {
                    strings.append(agent.name)
                    strings.append(agent.purpose)
                    strings.append(agent.state.displayName)
                    strings.append(agent.health.displayName)
                }
                for msg in agentStore.messages {
                    strings.append(msg.text)
                }
                for approval in agentStore.approvals {
                    strings.append(approval.summary)
                }
            }
            if scene == .appUpdateRequired {
                #expect(coordinator.isAppUpdateRequired)
                if let manifest = coordinator.appUpdateStatus.manifest {
                    strings.append(manifest.latestVersion)
                    if let notes = manifest.releaseNotes {
                        strings.append(notes)
                    }
                }
                if let updateErr = coordinator.lastUpdateCheckError {
                    strings.append(updateErr)
                }
            }

            for s in strings {
                violations.append(contentsOf: auditUserText(s, context: "QAScene[\(scene.rawValue)]"))
            }
        }

        // Check policy/preference labels and errors
        for policy in SessionHistoryPolicy.allCases {
            violations.append(contentsOf: auditUserText(policy.displayName, context: "SessionHistoryPolicy"))
            violations.append(contentsOf: auditUserText(policy.postureSummary, context: "SessionHistoryPolicy"))
        }
        for appearance in AppAppearancePreference.allCases {
            violations.append(contentsOf: auditUserText(appearance.displayName, context: "AppAppearancePreference"))
        }
        for pref in RemoteConnectionPreference.allCases {
            violations.append(contentsOf: auditUserText(pref.displayName, context: "RemoteConnectionPreference"))
        }
        for style in ZDRImageStyle.allCases {
            violations.append(contentsOf: auditUserText(style.displayName, context: "ZDRImageStyle"))
        }

        let errors: [any LocalizedError] = [
            ZDRTransportError.notConnected,
            ZDRTransportError.nonLoopbackHostRejected,
            ZDRTransportError.insecureTransportBlocked,
            ZDRTransportError.zdrRetentionUnverified,
            ZDRTransportError.zdrRouteUnavailable,
            ZDRTransportError.unauthorized,
            ZDRTransportError.insufficientBalance,
            ZDRTransportError.rateLimited(retryAfterSeconds: 10),
            ZDRTransportError.deviceLoginDenied,
            ZDRTransportError.deviceLoginExpired,
            ZDRTransportError.deviceKeyLimitReached,
            ZDRTransportError.imageEndpointUnserved,
            ZDRTransportError.timeout,
            ZDRCryptoError.deviceAuthenticationUnavailable,
            ZDRCryptoError.pairingExpired,
            ZDRCryptoError.invalidPairingQR,
            ZDRCryptoError.fingerprintMismatch,
            ZDRCryptoError.deviceRevoked,
            ZDRCryptoError.rekeyRateLimited,
            ZDRImageGenerationError.emptyPrompt,
            ZDRImageGenerationError.signInRequired,
            ZDRImageGenerationError.unavailableOnDevice,
            ZDRImageGenerationError.cancelled,
            ZDRImageGenerationError.unsupportedLanguage,
            ZDRImageGenerationError.backgroundForbidden,
            ZDRImageGenerationError.unsupportedPromptContent,
            ZDRImageGenerationError.encodingFailed,
            ZDRImageGenerationError.creationFailed,
            ZDRVoiceDictationError.speechPermissionDenied,
            ZDRVoiceDictationError.microphonePermissionDenied,
            ZDRVoiceDictationError.onDeviceRecognitionUnavailable,
            ZDRVoiceDictationError.audioSessionFailed,
            ZDRVoiceDictationError.recognitionFailed("Audio interrupted."),
            ZDRVoiceDictationError.cancelled
        ]
        for err in errors {
            if let desc = err.errorDescription {
                violations.append(contentsOf: auditUserText(desc, context: "LocalizedError"))
            }
        }

        #expect(violations.isEmpty, "Runtime copy violations:\n\(violations.joined(separator: "\n"))")
    }

    @Test func editorialMarkdownURLFilterRejectsUnsafeLinks() throws {
        #expect(EditorialMarkdownView.isSafeExternalURL(try #require(URL(string: "https://zdr.sh/docs"))))
        #expect(!EditorialMarkdownView.isSafeExternalURL(try #require(URL(string: "https://user:pass@zdr.sh/docs"))))
        #expect(!EditorialMarkdownView.isSafeExternalURL(try #require(URL(string: "https://user@zdr.sh/docs"))))
        #expect(!EditorialMarkdownView.isSafeExternalURL(try #require(URL(string: "http://zdr.sh/docs"))))
        #expect(!EditorialMarkdownView.isSafeExternalURL(try #require(URL(string: "javascript:alert(1)"))))
        #expect(!EditorialMarkdownView.isSafeExternalURL(try #require(URL(string: "zdr://pair/v1?pt=abc"))))
        let oversized = "https://zdr.sh/" + String(repeating: "a", count: 2100)
        #expect(!EditorialMarkdownView.isSafeExternalURL(try #require(URL(string: oversized))))
        let bidiURL = URL(string: "https://zdr.sh/\u{202E}docs")
        if let bidiURL {
            #expect(!EditorialMarkdownView.isSafeExternalURL(bidiURL))
        }
    }

    @Test func appStorePolicyComplianceAndPrivacyManifest() throws {
        let repoRoot = try resolveRepoRoot()

        // 1. Guideline 3.1.1: Zero external billing / checkout steering links in app & protocol sources.
        let scanRoots = [
            repoRoot.appendingPathComponent("ZDRApp/App"),
            repoRoot.appendingPathComponent("Packages/ZDRKit/Sources/ZDRProtocol")
        ]
        for root in scanRoots {
            for file in collectFiles(under: root, pathExtension: "swift") {
                let source = try String(contentsOf: file, encoding: .utf8)
                #expect(!source.contains("app/billing"), "External billing URL found in \(file.lastPathComponent)")
                #expect(!source.contains("\"Top up\""), "External payment CTA found in \(file.lastPathComponent)")
            }
        }
        #expect(ZDRTransportError.insufficientBalance.errorDescription == "No usage credit remaining on this account.")

        // ATS must stay strict: no arbitrary cleartext loads; local networking only.
        let atsInfoURL = repoRoot.appendingPathComponent("ZDRApp/Resources/Info.plist")
        let atsInfoData = try Data(contentsOf: atsInfoURL)
        let atsInfo = try #require(
            try PropertyListSerialization.propertyList(from: atsInfoData, format: nil) as? [String: Any]
        )
        let ats = try #require(atsInfo["NSAppTransportSecurity"] as? [String: Any])
        #expect(ats["NSAllowsArbitraryLoads"] as? Bool == false)
        #expect(ats["NSAllowsLocalNetworking"] as? Bool == true)

        // 2. Mandatory Apple Privacy Manifest validation.
        let manifestURL = repoRoot.appendingPathComponent("ZDRApp/Resources/PrivacyInfo.xcprivacy")
        let manifestData = try Data(contentsOf: manifestURL)
        let manifestObj = try PropertyListSerialization.propertyList(from: manifestData, format: nil)
        let dict = try #require(manifestObj as? [String: Any])
        #expect(dict["NSPrivacyTracking"] as? Bool == false)
        #expect((dict["NSPrivacyTrackingDomains"] as? [Any])?.isEmpty == true)
        let collectedTypes = try #require(dict["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        #expect(collectedTypes.count == 2)
        let collectedByType = Dictionary(
            uniqueKeysWithValues: collectedTypes.compactMap { entry -> (String, [String: Any])? in
                guard let key = entry["NSPrivacyCollectedDataType"] as? String else { return nil }
                return (key, entry)
            }
        )
        for expectedType in ["NSPrivacyCollectedDataTypeCrashData", "NSPrivacyCollectedDataTypeOtherDiagnosticData"] {
            let entry = try #require(collectedByType[expectedType], "Missing \(expectedType) in PrivacyInfo.xcprivacy")
            // Diagnostics are sent with the signed-in account bearer token, so
            // they are linked to the person's account (privacy manifest must be honest).
            #expect(entry["NSPrivacyCollectedDataTypeLinked"] as? Bool == true)
            #expect(entry["NSPrivacyCollectedDataTypeTracking"] as? Bool == false)
            let purposes = try #require(entry["NSPrivacyCollectedDataTypePurposes"] as? [String])
            #expect(purposes == ["NSPrivacyCollectedDataTypePurposeAppFunctionality"])
        }

        let apiTypes = try #require(dict["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let byType = Dictionary(
            uniqueKeysWithValues: apiTypes.compactMap { entry -> (String, [String])? in
                guard let key = entry["NSPrivacyAccessedAPIType"] as? String,
                      let reasons = entry["NSPrivacyAccessedAPITypeReasons"] as? [String] else {
                    return nil
                }
                return (key, reasons)
            }
        )
        #expect(byType["NSPrivacyAccessedAPICategoryUserDefaults"]?.contains("CA92.1") == true)
        #expect(byType["NSPrivacyAccessedAPICategoryFileTimestamp"]?.contains("C617.1") == true)

        // 3. Build 20 version verification in project.pbxproj, scheme test coverage, Required Reason API ban,
        // lock-screen router guard, admin push entitlement/registration & zero token allowance references
        let pbxprojURL = repoRoot.appendingPathComponent("ZDRApp.xcodeproj/project.pbxproj")
        let pbxproj = try String(contentsOf: pbxprojURL, encoding: .utf8)
        #expect(pbxproj.contains("CURRENT_PROJECT_VERSION = 28;"))
        #expect(pbxproj.components(separatedBy: "CURRENT_PROJECT_VERSION = 28;").count - 1 == 4)
        #expect(!pbxproj.contains("CURRENT_PROJECT_VERSION = 27;"))
        #expect(!pbxproj.contains("CURRENT_PROJECT_VERSION = 26;"))
        #expect(!pbxproj.contains("CURRENT_PROJECT_VERSION = 20;"))
        #expect(!pbxproj.contains("CURRENT_PROJECT_VERSION = 19;"))
        #expect(pbxproj.contains("sh.zdr.ios.live-activity"))
        #expect(pbxproj.contains("ZDRLiveActivityExtension.appex"))
        #expect(pbxproj.contains("CODE_SIGN_ENTITLEMENTS = ZDRApp/Resources/ZDRApp.entitlements;"))
        let entitlementsURL = repoRoot.appendingPathComponent("ZDRApp/Resources/ZDRApp.entitlements")
        let entitlementsData = try Data(contentsOf: entitlementsURL)
        let entitlements = try #require(
            try PropertyListSerialization.propertyList(from: entitlementsData, format: nil) as? [String: Any]
        )
        #expect(entitlements["com.apple.developer.usernotifications.time-sensitive"] as? Bool == true)
        #expect(entitlements["aps-environment"] as? String == "production")
        let debugEntitlementsURL = repoRoot.appendingPathComponent("ZDRApp/Resources/ZDRApp.Debug.entitlements")
        let debugEntitlementsData = try Data(contentsOf: debugEntitlementsURL)
        let debugEntitlements = try #require(
            try PropertyListSerialization.propertyList(from: debugEntitlementsData, format: nil) as? [String: Any]
        )
        #expect(debugEntitlements["aps-environment"] as? String == "development")
        #expect(pbxproj.contains("CODE_SIGN_ENTITLEMENTS = ZDRApp/Resources/ZDRApp.Debug.entitlements;"))

        for root in scanRoots {
            for file in collectFiles(under: root, pathExtension: "swift") {
                let source = try String(contentsOf: file, encoding: .utf8)
                #expect(!source.localizedCaseInsensitiveContains("token allowance"), "Retired token allowance copy found in \(file.lastPathComponent)")
                #expect(!source.contains("\"Plan allowance\""), "Retired Plan allowance row found in \(file.lastPathComponent)")
                #expect(!source.contains("allowanceTokens"), "Retired allowanceTokens property found in \(file.lastPathComponent)")
                #expect(!source.contains("ZdrUsagePlanAllowance"), "Retired ZdrUsagePlanAllowance type found in \(file.lastPathComponent)")
            }
        }

        let schemeURL = repoRoot.appendingPathComponent(
            "ZDRApp.xcodeproj/xcshareddata/xcschemes/ZDRApp.xcscheme"
        )
        let schemeXML = try String(contentsOf: schemeURL, encoding: .utf8)
        #expect(schemeXML.contains("BlueprintName = \"ZDRCryptoTests\""))
        #expect(schemeXML.contains("BlueprintName = \"ZDRProtocolTests\""))
        #expect(schemeXML.contains("BlueprintName = \"ZDRDesignSystemTests\""))
        #expect(schemeXML.contains("BlueprintName = \"ZDRAppTests\""))
        #expect(schemeXML.contains("BlueprintName = \"ZDRAppUITests\""))

        let shippingSwiftRoots = [
            repoRoot.appendingPathComponent("Packages/ZDRKit/Sources"),
            repoRoot.appendingPathComponent("ZDRApp/App")
        ]
        for root in shippingSwiftRoots {
            for file in collectFiles(under: root, pathExtension: "swift") {
                let source = try String(contentsOf: file, encoding: .utf8)
                #expect(
                    !source.contains("UITextInputMode.activeInputModes"),
                    "Unnecessary Required-Reason API UITextInputMode.activeInputModes found in \(file.lastPathComponent)"
                )
                #expect(
                    !source.contains("ProcessInfo.processInfo.systemUptime"),
                    "Unnecessary Required-Reason API ProcessInfo.processInfo.systemUptime found in \(file.lastPathComponent)"
                )
            }
        }

        let appEntrySrc = try String(contentsOf: repoRoot.appendingPathComponent("ZDRApp/App/ZDRApp.swift"), encoding: .utf8)
        #expect(appEntrySrc.contains("HostedAgentNotificationRouter.shared.isAppLockedProvider"))

        #expect(appEntrySrc.contains("registerForRemoteNotifications"))

        // 4. AppIntents metadata copy hygiene + App Store ITMS-90626 Siri compliance
        let intentTexts: [String] = [
            String(localized: NewPrivateChatIntent.title),
            String(localized: AskZDRIntent.title),
            String(localized: CreateZDRPictureIntent.title),
            String(localized: BurnZDRVaultIntent.title)
        ]
        var intentViolations: [String] = []
        for text in intentTexts {
            intentViolations.append(contentsOf: auditUserText(text, context: "AppIntents"))
        }
        let intentsURL = repoRoot.appendingPathComponent("ZDRApp/App/Features/ZDRAppIntents.swift")
        let intentsSrc = try String(contentsOf: intentsURL, encoding: .utf8)
        let bannedIntentWords = ["iphone", "ipad", "ipod", "apple", "siri", "mac", "watch", "vision"]
        for literal in extractStringLiterals(from: intentsSrc) {
            let lowered = literal.lowercased()
            for banned in bannedIntentWords {
                let pattern = "\\b\(NSRegularExpression.escapedPattern(for: banned))\\b"
                if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                   regex.firstMatch(in: lowered, range: NSRange(lowered.startIndex..., in: lowered)) != nil {
                    intentViolations.append("ITMS-90626: ZDRAppIntents literal \"\(literal)\" contains forbidden word '\(banned)'")
                }
            }
        }
        let shortcutPhrases = extractAppShortcutPhrases(from: intentsSrc)
        #expect(shortcutPhrases.count >= 4)
        for phrase in shortcutPhrases {
            if !phrase.contains("applicationName") {
                intentViolations.append("ITMS-90626: AppShortcut phrase \"\(phrase)\" is missing \\(.applicationName)")
            }
        }
        #expect(intentViolations.isEmpty, "AppIntents copy violations:\n\(intentViolations.joined(separator: "\n"))")

        // 5. Info.plist required App Store & ProMotion keys + specific usage descriptions
        let infoPlistURL = repoRoot.appendingPathComponent("ZDRApp/Resources/Info.plist")
        let infoData = try Data(contentsOf: infoPlistURL)
        let infoObj = try PropertyListSerialization.propertyList(from: infoData, format: nil)
        let infoDict = try #require(infoObj as? [String: Any])
        #expect(infoDict["ITSAppUsesNonExemptEncryption"] as? Bool == false)
        #expect(infoDict["CADisableMinimumFrameDurationOnPhone"] as? Bool == true)
        #expect(infoDict["NSSupportsLiveActivities"] as? Bool == true)
        let bgModes = try #require(infoDict["UIBackgroundModes"] as? [String])
        #expect(bgModes.contains("fetch"))
        let bgIDs = try #require(infoDict["BGTaskSchedulerPermittedIdentifiers"] as? [String])
        #expect(bgIDs.contains(AdminSessionStore.backgroundRefreshTaskIdentifier))

        let requiredUsageKeys = [
            "NSCameraUsageDescription",
            "NSFaceIDUsageDescription",
            "NSLocalNetworkUsageDescription",
            "NSPhotoLibraryAddUsageDescription",
            "NSSpeechRecognitionUsageDescription",
            "NSMicrophoneUsageDescription",
            "NSRemindersFullAccessUsageDescription",
            "NSCalendarsWriteOnlyAccessUsageDescription"
        ]
        let placeholderTokens = ["todo", "tbd", "placeholder", "lorem", "insert description", "fixme"]
        for key in requiredUsageKeys {
            let value = try #require(infoDict[key] as? String, "Missing required Info.plist key \(key)")
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(trimmed.count >= 16, "Usage description for \(key) is too brief: \"\(trimmed)\"")
            let lowered = trimmed.lowercased()
            for token in placeholderTokens {
                #expect(!lowered.contains(token), "Placeholder token '\(token)' found in \(key)")
            }
        }

        // 6. Guideline 5.1.1 / 5.1.1(v): Verified legal, support, and account deletion links in Settings
        let settingsURL = repoRoot.appendingPathComponent("ZDRApp/App/Features/SettingsSheetView.swift")
        let settingsSrc = try String(contentsOf: settingsURL, encoding: .utf8)
        #expect(settingsSrc.contains("\"Privacy policy\""))
        #expect(settingsSrc.contains("https://zdr.sh/legal/privacy"))
        #expect(settingsSrc.contains("\"Terms of service\""))
        #expect(settingsSrc.contains("https://zdr.sh/legal/terms"))
        #expect(settingsSrc.contains("\"Support\""))
        #expect(settingsSrc.contains("\"https://zdr.sh/docs\""))
        #expect(settingsSrc.contains("\"Manage or delete account\""))
        #expect(settingsSrc.contains("https://zdr.sh/app/settings?tab=privacy"))

        // 7. Zero Apple ImagePlayground imports anywhere in ZDRApp or ZDRKit (ZDR.sh Cloud API image generation only)
        let imageScanRoots = [
            repoRoot.appendingPathComponent("ZDRApp/App"),
            repoRoot.appendingPathComponent("Packages/ZDRKit/Sources")
        ]
        for root in imageScanRoots {
            for file in collectFiles(under: root, pathExtension: "swift") {
                let source = try String(contentsOf: file, encoding: .utf8)
                #expect(
                    !source.contains("import ImagePlayground"),
                    "Forbidden Apple ImagePlayground import found in \(file.lastPathComponent)"
                )
            }
        }

        // 8. Zero-RAM-Residue Cache Wipe on Burn verification
        let appURL = repoRoot.appendingPathComponent("ZDRApp/App/ZDRApp.swift")
        let appBurnSrc = try String(contentsOf: appURL, encoding: .utf8)
        #expect(appBurnSrc.contains("coordinator.onVaultBurned"))
        let intentsBurnSrc = try String(contentsOf: intentsURL, encoding: .utf8)
        #expect(intentsBurnSrc.contains("ZDRMarkdownCache.shared.clearAll()"))
        #expect(settingsSrc.contains("ZDRIntentRouter.wipeVolatileCaches()"))
        let sidebarURL = repoRoot.appendingPathComponent("ZDRApp/App/Features/SessionDrawerSheetView.swift")
        let sidebarBurnSrc = try String(contentsOf: sidebarURL, encoding: .utf8)
        #expect(sidebarBurnSrc.contains("ZDRIntentRouter.wipeVolatileCaches()"))

        // 9. Build 10 Onboarding App Store 5.1.1(v) Skip + API key residue wipe + bounded file import
        let onboardingURL = repoRoot.appendingPathComponent("ZDRApp/App/Features/OnboardingSetupView.swift")
        let onboardingSrc = try String(contentsOf: onboardingURL, encoding: .utf8)
        #expect(onboardingSrc.contains("\"Skip\""))
        #expect(onboardingSrc.contains("\"Continue without signing in\""))
        #expect(onboardingSrc.contains("apiKey = \"\""))
        #expect(onboardingSrc.contains("scenePhase"))
        #expect(!onboardingSrc.contains("ZDRSettingIcon("))
        #expect(!onboardingSrc.contains("ZDRMonogramAvatar"))
        #expect(!onboardingSrc.contains("app/billing"))
        #expect(!onboardingSrc.contains("ImagePlayground"))

        let deviceLoginURL = repoRoot.appendingPathComponent("ZDRApp/App/Features/DeviceLoginSheetView.swift")
        let deviceLoginSrc = try String(contentsOf: deviceLoginURL, encoding: .utf8)
        #expect(deviceLoginSrc.contains("scenePhase"))
        #expect(deviceLoginSrc.contains("apiKey = \"\""))

        let rootAgentURL = repoRoot.appendingPathComponent("ZDRApp/App/RootAgentView.swift")
        let rootAgentSrc = try String(contentsOf: rootAgentURL, encoding: .utf8)
        #expect(rootAgentSrc.contains("startAccessingSecurityScopedResource"))
        #expect(rootAgentSrc.contains("stopAccessingSecurityScopedResource"))
        #expect(rootAgentSrc.contains("resourceValues(forKeys:"))
        #expect(rootAgentSrc.contains("FileHandle(forReadingFrom:"))
        #expect(!rootAgentSrc.contains("Data(contentsOf:"))

        // 10. Build 17 on-device attachment extractor & write-only EventKit action executor compliance
        let extractorURL = repoRoot.appendingPathComponent("ZDRApp/App/Features/ZDRDeviceAttachmentExtractor.swift")
        let extractorSrc = try String(contentsOf: extractorURL, encoding: .utf8)
        #expect(extractorSrc.contains("NSFileCoordinator"))
        #expect(extractorSrc.contains("startAccessingSecurityScopedResource"))
        #expect(extractorSrc.contains("stopAccessingSecurityScopedResource"))
        #expect(extractorSrc.contains("FileHandle(forReadingFrom:"))
        #expect(!extractorSrc.contains("Data(contentsOf:"))

        let actionExecutorURL = repoRoot.appendingPathComponent("ZDRApp/App/Features/ZDRDeviceActionExecutor.swift")
        let actionExecutorSrc = try String(contentsOf: actionExecutorURL, encoding: .utf8)
        #expect(actionExecutorSrc.contains("requestFullAccessToReminders()"))
        #expect(actionExecutorSrc.contains("requestWriteOnlyAccessToEvents()"))
        #expect(!actionExecutorSrc.contains("requestFullAccessToEvents"))

        // 11. Build 18 ZDRLiveActivityExtension plist, privacy manifest, zero-PII & copy compliance
        let extInfoURL = repoRoot.appendingPathComponent("ZDRLiveActivityExtension/Info.plist")
        let extInfoData = try Data(contentsOf: extInfoURL)
        let extInfoObj = try PropertyListSerialization.propertyList(from: extInfoData, format: nil)
        let extInfoDict = try #require(extInfoObj as? [String: Any])
        #expect(extInfoDict["CFBundlePackageType"] as? String == "XPC!")
        #expect(extInfoDict["CFBundleShortVersionString"] as? String == "$(MARKETING_VERSION)")
        #expect(extInfoDict["CFBundleVersion"] as? String == "$(CURRENT_PROJECT_VERSION)")
        let extNSExtension = try #require(extInfoDict["NSExtension"] as? [String: Any])
        #expect(extNSExtension["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension")

        let extPrivacyURL = repoRoot.appendingPathComponent("ZDRLiveActivityExtension/PrivacyInfo.xcprivacy")
        let extPrivacyData = try Data(contentsOf: extPrivacyURL)
        let extPrivacyObj = try PropertyListSerialization.propertyList(from: extPrivacyData, format: nil)
        let extPrivacyDict = try #require(extPrivacyObj as? [String: Any])
        #expect(extPrivacyDict["NSPrivacyTracking"] as? Bool == false)
        #expect((extPrivacyDict["NSPrivacyTrackingDomains"] as? [Any])?.isEmpty == true)
        #expect((extPrivacyDict["NSPrivacyCollectedDataTypes"] as? [Any])?.isEmpty == true)

        var extSwiftFiles = collectFiles(
            under: repoRoot.appendingPathComponent("ZDRLiveActivityExtension"),
            pathExtension: "swift"
        )
        let sharedLiveActivityViews = repoRoot.appendingPathComponent(
            "Packages/ZDRKit/Sources/ZDRProtocol/ZDRLiveActivityViews.swift"
        )
        extSwiftFiles.append(sharedLiveActivityViews)
        #expect(extSwiftFiles.count >= 3)
        let forbiddenPrivateAccessTokens = [
            "composerDraft",
            "commandPreview",
            "prompt",
            "reply",
            "email",
            "UserDefaults",
            "Keychain"
        ]
        for file in extSwiftFiles {
            let source = try String(contentsOf: file, encoding: .utf8)
            let codeOnly = stripLineComments(from: source)
            #expect(!codeOnly.localizedCaseInsensitiveContains("iphone"), "Forbidden 'iPhone' in \(file.lastPathComponent)")
            #expect(!source.contains("\u{2014}"), "Forbidden em dash in \(file.lastPathComponent)")
            #expect(!source.contains("\u{2192}"), "Forbidden right arrow in \(file.lastPathComponent)")
            for scalar in source.unicodeScalars {
                #expect(
                    !scalar.properties.isEmojiPresentation && !(0x1F300...0x1FAFF).contains(scalar.value),
                    "Forbidden emoji scalar in \(file.lastPathComponent)"
                )
            }
            for token in forbiddenPrivateAccessTokens {
                #expect(
                    !codeOnly.localizedCaseInsensitiveContains(token),
                    "Forbidden private user data reference '\(token)' in \(file.lastPathComponent)"
                )
            }
            for literal in extractStringLiterals(from: source) {
                #expect(!literal.localizedCaseInsensitiveContains("iphone"), "Forbidden 'iPhone' literal in \(file.lastPathComponent): \(literal)")
                let issues = auditUserText(literal, context: file.lastPathComponent)
                #expect(issues.isEmpty, "Live Activity copy violations:\n\(issues.joined(separator: "\n"))")
            }
        }

        // 12. Wave 124 catalog & Trocador KYC rating guards
        let builtinIDs = Set(ZDRModelCatalog.builtinModels.map(\.id))
        #expect(!builtinIDs.contains("deepseek-v4-flash"))
        #expect(builtinIDs.contains("kimi-k3.1-pro-abliterated"))
        #expect(builtinIDs.contains("qwen4-35b-abliterated"))
        #expect(TrocadorKYCRating.validated("A") == .a)
        #expect(TrocadorKYCRating.validated("B") == .b)
        #expect(TrocadorKYCRating.validated("C") == nil)
        #expect(TrocadorKYCRating.validated("D") == nil)
    }

    // MARK: - Helpers

    private func auditUserText(_ text: String, context: String) -> [String] {
        var issues: [String] = []
        let lowered = text.lowercased()

        for term in Self.forbiddenTerms where lowered.contains(term.lowercased()) {
            issues.append("\(context): forbidden term '\(term)' in \"\(text)\"")
        }

        for word in Self.forbiddenExactWords {
            let pattern = "\\b\(NSRegularExpression.escapedPattern(for: word))\\b"
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
                issues.append("\(context): forbidden acronym '\(word)' in \"\(text)\"")
            }
        }

        // Reject any user-facing "iPhone" copy (ITMS-90626), while allowing Apple's
        // idiom-adaptive SF Symbol name "lock.iphone" (paired with "lock.ipad").
        if lowered.contains("iphone") && lowered != "lock.iphone" {
            issues.append("\(context): forbidden hardware reference 'iPhone' in \"\(text)\"")
        }
        if text.contains("\u{2014}") {
            issues.append("\(context): forbidden em dash in \"\(text)\"")
        }
        if text.contains("\u{2192}") {
            issues.append("\(context): forbidden trailing arrow in \"\(text)\"")
        }
        for scalar in text.unicodeScalars {
            if scalar.properties.isEmojiPresentation || (0x1F300...0x1FAFF).contains(scalar.value) {
                issues.append("\(context): forbidden emoji scalar U+\(String(scalar.value, radix: 16)) in \"\(text)\"")
            }
        }

        return issues
    }

    private func extractStringLiterals(from source: String) -> [String] {
        var results: [String] = []
        var i = source.startIndex
        while i < source.endIndex {
            // Skip line comments
            if source[i] == "/", source.index(after: i) < source.endIndex, source[source.index(after: i)] == "/" {
                while i < source.endIndex && source[i] != "\n" {
                    i = source.index(after: i)
                }
                continue
            }
            if source[i] == "\"" {
                i = source.index(after: i)
                var current = ""
                while i < source.endIndex {
                    let ch = source[i]
                    if ch == "\\" {
                        let next = source.index(after: i)
                        if next < source.endIndex {
                            i = source.index(after: next)
                            continue
                        }
                    }
                    if ch == "\"" {
                        i = source.index(after: i)
                        break
                    }
                    current.append(ch)
                    i = source.index(after: i)
                }
                if !current.isEmpty {
                    results.append(current)
                }
                continue
            }
            i = source.index(after: i)
        }
        return results
    }

    private func extractTypeSlice(named declarationPrefix: String, from source: String) -> String {
        guard let startRange = source.range(of: declarationPrefix),
              let openBrace = source[startRange.upperBound...].firstIndex(of: "{") else {
            return ""
        }
        var depth = 0
        var idx = openBrace
        while idx < source.endIndex {
            let ch = source[idx]
            if ch == "{" {
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth == 0 {
                    return String(source[startRange.lowerBound...idx])
                }
            }
            idx = source.index(after: idx)
        }
        return ""
    }

    private func extractAppShortcutPhrases(from source: String) -> [String] {
        var phrases: [String] = []
        var searchStart = source.startIndex
        while let marker = source.range(of: "phrases:", range: searchStart..<source.endIndex),
              let openBracket = source[marker.upperBound...].firstIndex(of: "["),
              let closeBracket = source[openBracket...].firstIndex(of: "]") {
            let block = String(source[openBracket...closeBracket])
            phrases.append(contentsOf: extractStringLiterals(from: block))
            searchStart = source.index(after: closeBracket)
        }
        return phrases
    }

    private func stripLineComments(from source: String) -> String {
        source
            .components(separatedBy: .newlines)
            .map { line in
                if let range = line.range(of: "//") {
                    return String(line[..<range.lowerBound])
                }
                return line
            }
            .joined(separator: "\n")
    }

    private func resolveRepoRoot() throws -> URL {
        // #filePath -> <repo>/ZDRApp/Tests/ZDRAppTests/UITextComplianceTests.swift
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
