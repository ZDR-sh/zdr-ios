import Foundation
import LocalAuthentication
#if canImport(MetricKit)
import MetricKit
#endif
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol
@testable import ZDRApp

private final class TelemetryTestSpyTransport: ZDRTelemetryTransporting, @unchecked Sendable {
    struct RecordedRequest: Sendable {
        let payload: Data
        let bearerToken: String?
    }

    private let lock = NSLock()
    private var _requests: [RecordedRequest] = []

    var requests: [RecordedRequest] {
        lock.withLock { _requests }
    }

    func decodedPayloads() -> [[String: Any]] {
        requests.compactMap { req in
            try? JSONSerialization.jsonObject(with: req.payload) as? [String: Any]
        }
    }

    func send(payload: Data, bearerToken: String?) async -> Int? {
        lock.withLock {
            _requests.append(RecordedRequest(payload: payload, bearerToken: bearerToken))
        }
        return 202
    }
}

private struct TelemetryFailingBiometricGate: BiometricAuthenticating {
    let error: Error

    func confirmHighRiskApproval(reason: String) async throws -> Bool {
        throw error
    }
}

private final class TelemetryThrowingLiveActivityDriver: ZDRLiveActivityDriver, @unchecked Sendable {
    struct StartFailure: LocalizedError {
        var errorDescription: String? { "ActivityAuthorizationError.visibility" }
    }

    var areActivitiesEnabled: Bool { true }
    var hasAnyActiveActivities: Bool { false }
    func isActivityActive(id: String) -> Bool { false }

    func start(
        attributes: ZDRAgentActivityAttributes,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> String {
        throw StartFailure()
    }

    func update(
        activityID: String,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) async {}

    func end(
        activityID: String?,
        finalState: ZDRAgentActivityAttributes.ContentState?,
        dismissal: ZDRLiveActivityDismissalPolicy
    ) async {}
}

private final class TelemetryBetaProfileURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path ?? ""
        let bodyString: String
        switch path {
        case "/v1/me":
            bodyString = #"{"email":"beta@zdr.sh","slug":"beta","name":"BetaUser","balance_micros":2000000,"beta":true,"telemetry_required":true}"#
        case "/v1/models":
            bodyString = #"{"data":[]}"#
        case "/v1/usage":
            bodyString = #"{"balance_eur":"2.00"}"#
        default:
            bodyString = "{}"
        }
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://api.zdr.sh")!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(bodyString.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private struct TelemetryMockDeviceActionExecutor: ZDRDeviceActionPerforming {
    let result: ZDRDeviceActionCardState

    func execute(_ proposal: ZDRDeviceActionProposal) async -> ZDRDeviceActionCardState {
        result
    }
}

@Suite("Build 19 App Telemetry, MetricKit & Diagnostics UI")
@MainActor
struct Build19TelemetryAppTests {

    private func waitForRequests(
        in spy: TelemetryTestSpyTransport,
        atLeast expectedCount: Int
    ) async {
        for _ in 0..<80 {
            if spy.requests.count >= expectedCount {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    private func makeCoordinator(
        spy: TelemetryTestSpyTransport,
        suiteName: String
    ) -> (HarnessCoordinator, UserDefaults) {
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        let reporter = ZDRClientTelemetryReporter(
            transport: spy,
            versionProvider: { "0.1.0 (19)" },
            channelProvider: { .beta },
            dedupWindowSeconds: 0,
            maxEventsPerMinute: 100
        )
        let coordinator = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            allowLoopbackForTesting: true,
            telemetryReporter: reporter
        )
        return (coordinator, defaults)
    }

    @Test func metricKitCrashBridgeLifecycleAndSnapshotProcessing() async throws {
        let spy = TelemetryTestSpyTransport()
        let reporter = ZDRClientTelemetryReporter(
            transport: spy,
            versionProvider: { "0.1.0 (19)" },
            channelProvider: { .beta },
            dedupWindowSeconds: 0,
            maxEventsPerMinute: 100
        )

        var startCount = 0
        var stopCount = 0
        let customBridge = ZDRMetricKitCrashBridge(
            reporter: reporter,
            onStart: { _ in startCount += 1 },
            onStop: { _ in stopCount += 1 }
        )
        customBridge.start()
        customBridge.start() // idempotent
        #expect(startCount == 1)
        customBridge.stop()
        customBridge.stop() // idempotent
        #expect(stopCount == 1)

        // Default system MetricKit manager registration / unregistration via immortal router
        let systemBridge = ZDRMetricKitCrashBridge(reporter: reporter)
        systemBridge.start()
        #if canImport(MetricKit)
        ZDRSystemMetricKitRouter.shared.didReceive([MXDiagnosticPayload()])
        #endif
        systemBridge.stop()

        // Process crash (with PII/secret scrubbing), fallback crash, hang, and disk write snapshots
        customBridge.processSnapshots([
            ZDRMetricKitDiagnosticSnapshot(
                kind: .crash,
                applicationVersion: "0.1.0 (19)",
                signal: 11,
                exceptionType: 1,
                exceptionCode: 1,
                exceptionReason: "Fatal error: unexpected nil at /Users/alice/secret.swift user@example.com",
                terminationReason: "EXC_BAD_ACCESS at /Users/alice/secret.txt user@example.com",
                crashStack: "ZDRApp+0x1234 <- ZDRProtocol+0x5678"
            ),
            ZDRMetricKitDiagnosticSnapshot(
                kind: .crash,
                applicationVersion: "0.1.0 (19)",
                terminationReason: "   "
            ),
            ZDRMetricKitDiagnosticSnapshot(
                kind: .hang,
                applicationVersion: "0.1.0 (19)",
                hangDurationMS: 1850
            ),
            ZDRMetricKitDiagnosticSnapshot(
                kind: .hang,
                applicationVersion: "0.1.0 (19)",
                hangDurationMS: -10
            ),
            ZDRMetricKitDiagnosticSnapshot(
                kind: .diskWrite,
                applicationVersion: "0.1.0 (19)",
                writesCausedMB: 128.456
            ),
            ZDRMetricKitDiagnosticSnapshot(
                kind: .diskWrite,
                applicationVersion: "0.1.0 (19)",
                writesCausedMB: .nan
            )
        ])

        await waitForRequests(in: spy, atLeast: 6)
        let payloads = spy.decodedPayloads()
        #expect(payloads.count == 6)

        let crashWithReason = try #require(payloads.first {
            ($0["error_code"] as? String) == "crash.metrickit_crash"
                && ($0["error_summary"] as? String)?.contains("EXC_BAD_ACCESS") == true
        })
        let summary = try #require(crashWithReason["error_summary"] as? String)
        #expect(!summary.contains("/Users/alice"))
        #expect(!summary.contains("user@example.com"))
        let crashCtx = try #require(crashWithReason["context"] as? [String: Any])
        #expect((crashCtx["signal"] as? NSNumber)?.intValue == 11)
        #expect((crashCtx["exception_type"] as? NSNumber)?.intValue == 1)
        #expect((crashCtx["exception_code"] as? NSNumber)?.intValue == 1)
        let exceptionReason = try #require(crashCtx["exception_reason"] as? String)
        #expect(exceptionReason.contains("unexpected nil"))
        #expect(!exceptionReason.contains("/Users/alice"))
        #expect(!exceptionReason.contains("user@example.com"))
        let crashStack = try #require(crashCtx["crash_stack"] as? String)
        #expect(crashStack == "ZDRApp+0x1234 <- ZDRProtocol+0x5678")

        #expect(payloads.contains { ($0["error_summary"] as? String) == "MetricKit crash diagnostic" })
        #expect(payloads.contains {
            ($0["error_code"] as? String) == "crash.metrickit_hang"
                && (($0["context"] as? [String: Any])?["hang_ms"] as? NSNumber)?.int64Value == 1850
        })
        #expect(payloads.contains {
            ($0["error_code"] as? String) == "crash.metrickit_disk_write"
                && (($0["context"] as? [String: Any])?["writes_mb"] as? NSNumber)?.doubleValue == 128.46
        })
    }

    @Test func metricKitCrashStackSummaryPrefersAttributedThreadAndBoundsFrames() throws {
        let json = #"""
        {
          "callStackTreeVersion": 1,
          "callStacks": [
            {
              "threadAttributed": false,
              "callStackRootFrames": [
                {"binaryName": "OtherThread", "offsetIntoBinaryTextSegment": 1}
              ]
            },
            {
              "threadAttributed": true,
              "callStackRootFrames": [
                {
                  "binaryName": "ZDRApp",
                  "offsetIntoBinaryTextSegment": 4096,
                  "subFrames": [
                    {
                      "binaryName": "ZDRProtocol",
                      "offsetIntoBinaryTextSegment": 16,
                      "subFrames": [
                        {"binaryName": "UIKitCore", "offsetIntoBinaryTextSegment": 255}
                      ]
                    }
                  ]
                }
              ]
            }
          ]
        }
        """#
        let summary = try #require(
            ZDRMetricKitCrashBridge.crashStackSummary(from: Data(json.utf8), maxFrames: 2)
        )
        #expect(summary == "ZDRApp+0x1000 <- ZDRProtocol+0x10")
        #expect(!summary.contains("OtherThread"))
        #expect(!summary.contains("UIKitCore"))
        #expect(ZDRMetricKitCrashBridge.crashStackSummary(from: Data("not json".utf8)) == nil)
    }

    @Test func sessionControllerCrashSentinelBiometricAndLiveActivityTelemetry() async throws {
        let suite = "zdr.b19.telemetry.session.\(UUID().uuidString)"
        let spy = TelemetryTestSpyTransport()
        let (coordinator, defaults) = makeCoordinator(spy: spy, suiteName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b19-sentinel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Seed an unclean previous session marker
        let sentinel = ZDRCrashSentinelStore(directoryURL: tempDir)
        sentinel.markActive(version: "0.1.0 (18)", channel: "beta", phase: "active", nowMS: 1_700_000_000_000)

        var bridgeStarts = 0
        var bridgeStops = 0
        let bridge = ZDRMetricKitCrashBridge(
            reporter: coordinator.telemetryReporter,
            onStart: { _ in bridgeStarts += 1 },
            onStop: { _ in bridgeStops += 1 }
        )

        let throwingLiveActivity = ZDRLiveActivityController(
            driver: TelemetryThrowingLiveActivityDriver(),
            isEnabled: true
        )

        let sessionController = ZDRAppSessionController(
            coordinator: coordinator,
            appLockGate: TelemetryFailingBiometricGate(error: LAError(.biometryLockout)),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { [] },
            liveActivityController: throwingLiveActivity,
            crashSentinel: sentinel,
            metricKitBridge: bridge
        )

        // Initial launch consumes unclean marker, emits crash.unclean_termination, and marks active
        await sessionController.performInitialTask(scenePhase: .active)
        #expect(bridgeStarts == 1)
        await waitForRequests(in: spy, atLeast: 1)
        #expect(spy.decodedPayloads().contains { ($0["error_code"] as? String) == "crash.unclean_termination" })

        // Calling performInitialTask again does not double-emit
        let countAfterLaunch = spy.requests.count
        await sessionController.performInitialTask(scenePhase: .active)
        #expect(spy.requests.count == countAfterLaunch)

        // Live Activity start failure reports runtime.live_activity_start_failed
        let sampleState = ZDRAgentActivityAttributes.ContentState(
            phase: .thinking,
            targetLabel: "ZDR Cloud",
            statusVerb: "Thinking",
            startedAt: Date(),
            completedAt: nil,
            route: .session,
            activeTaskCount: 1
        )
        await throwingLiveActivity.handleForegroundSync(activeState: sampleState)
        await waitForRequests(in: spy, atLeast: countAfterLaunch + 1)
        #expect(spy.decodedPayloads().contains { ($0["error_code"] as? String) == "runtime.live_activity_start_failed" })

        // Scene lifecycle updates & clean background/terminate markers
        sessionController.handleScenePhaseChange(.inactive)
        #expect(FileManager.default.fileExists(atPath: sentinel.markerFileURL.path))
        sessionController.handleScenePhaseChange(.background)
        #expect(!FileManager.default.fileExists(atPath: sentinel.markerFileURL.path))
        sessionController.handleScenePhaseChange(.active)
        #expect(FileManager.default.fileExists(atPath: sentinel.markerFileURL.path))
        sessionController.handleApplicationWillTerminate()
        #expect(!FileManager.default.fileExists(atPath: sentinel.markerFileURL.path))

        // Burn wipes active crash sentinel
        sessionController.handleScenePhaseChange(.active)
        #expect(FileManager.default.fileExists(atPath: sentinel.markerFileURL.path))
        await coordinator.burnAllSessions()
        #expect(!FileManager.default.fileExists(atPath: sentinel.markerFileURL.path))

        // Biometric error filtering (userCancel skipped; biometryLockout recorded)
        #expect(ZDRAppSessionController.isUserCancelledBiometricError(LAError(.userCancel)))
        #expect(ZDRAppSessionController.isUserCancelledBiometricError(LAError(.appCancel)))
        #expect(ZDRAppSessionController.isUserCancelledBiometricError(LAError(.systemCancel)))
        #expect(!ZDRAppSessionController.isUserCancelledBiometricError(LAError(.biometryLockout)))
        #expect(ZDRAppSessionController.isUserCancelledBiometricError(
            NSError(domain: LAError.errorDomain, code: LAError.userCancel.rawValue)
        ))
        #expect(!ZDRAppSessionController.isUserCancelledBiometricError(
            NSError(domain: "CustomDomain", code: 42)
        ))

        let countBeforeUnlock = spy.requests.count
        sessionController.isAppLocked = true
        await sessionController.unlockApp(scenePhase: .active, userInitiated: true)
        await waitForRequests(in: spy, atLeast: countBeforeUnlock + 1)
        #expect(spy.decodedPayloads().contains { ($0["error_code"] as? String) == "runtime.biometric_unlock_failed" })

        // Verify cancel biometric error emits ZERO telemetry
        let cancelController = ZDRAppSessionController(
            coordinator: coordinator,
            appLockGate: TelemetryFailingBiometricGate(error: LAError(.userCancel)),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { [] },
            crashSentinel: sentinel,
            metricKitBridge: bridge
        )
        let countBeforeCancel = spy.requests.count
        cancelController.isAppLocked = true
        await cancelController.unlockApp(scenePhase: .active, userInitiated: true)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(spy.requests.count == countBeforeCancel)

        // Exercise willTerminateNotification receiver on ZDRRootWindowContent hosted in a live UIWindow
        #if canImport(UIKit)
        sessionController.handleScenePhaseChange(.active)
        #expect(FileManager.default.fileExists(atPath: sentinel.markerFileURL.path))
        let windowScene = try #require(
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first
        )
        let hostWindow = UIWindow(windowScene: windowScene)
        let host = UIHostingController(rootView: ZDRRootWindowContent(sessionController: sessionController))
        hostWindow.rootViewController = host
        hostWindow.isHidden = false
        host.view.frame = hostWindow.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        defer {
            hostWindow.isHidden = true
            hostWindow.rootViewController = nil
        }
        try? await Task.sleep(for: .milliseconds(60))
        NotificationCenter.default.post(name: UIApplication.willTerminateNotification, object: nil)
        for _ in 0..<80 {
            if !FileManager.default.fileExists(atPath: sentinel.markerFileURL.path) { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(!FileManager.default.fileExists(atPath: sentinel.markerFileURL.path))
        #endif

        bridge.stop()
        #expect(bridgeStops == 1)
    }

    @Test func rootAgentAttachmentAndDeviceActionFailureTelemetry() async throws {
        let suite = "zdr.b19.telemetry.root.\(UUID().uuidString)"
        let spy = TelemetryTestSpyTransport()
        let (coordinator, defaults) = makeCoordinator(spy: spy, suiteName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        // Exercise all attachment extraction failure telemetry branches (and no-op text/image)
        let cases: [ZDRDeviceAttachmentExtractionResult] = [
            .notRegularFile,
            .emptyFile,
            .fileTooLarge(maxBytes: 1024),
            .emptyOrUnreadableDocument,
            .unsupportedBinary,
            .text(content: "ok", wasTruncated: false, originalByteCount: 2, ocrPageCount: 0),
            .image(data: Data([0xFF]), suggestedFilename: "photo.jpg")
        ]
        for outcome in cases {
            RootAgentView.recordAttachmentExtractionFailureTelemetry(
                outcome,
                message: ZDRDeviceAttachmentExtractor.failureMessage(for: outcome),
                into: coordinator
            )
        }
        await waitForRequests(in: spy, atLeast: 5)
        let attachmentEvents = spy.decodedPayloads().filter {
            ($0["error_code"] as? String) == "tool.attachment_extract_failed"
        }
        #expect(attachmentEvents.count == 5)
        let reasons = Set(attachmentEvents.compactMap {
            ($0["context"] as? [String: Any])?["reason"] as? String
        })
        #expect(reasons == ["not_regular_file", "empty_file", "file_too_large", "unreadable_document", "unsupported_binary"])

        // Device action failure (non-permission) records ui.device_action_failed
        let proposal = ZDRDeviceActionProposal(
            id: "act-1",
            kind: .reminder,
            title: "Ship Build 19"
        )
        let failingState = RootCanvasUIState(
            deviceActionExecutor: TelemetryMockDeviceActionExecutor(
                result: .failed("Could not save reminder.", canOpenSettings: false)
            ),
            onDeviceActionFailed: RootAgentView.makeDeviceActionFailureHandler(coordinator: coordinator)
        )
        let countBeforeAction = spy.requests.count
        await failingState.executeDeviceAction(proposal, messageID: "msg-1")
        await waitForRequests(in: spy, atLeast: countBeforeAction + 1)
        #expect(spy.decodedPayloads().contains {
            ($0["error_code"] as? String) == "ui.device_action_failed"
                && (($0["context"] as? [String: Any])?["action_kind"] as? String) == "reminder"
        })

        // Permission-denied device action does NOT emit telemetry
        let permDeniedState = RootCanvasUIState(
            deviceActionExecutor: TelemetryMockDeviceActionExecutor(
                result: .failed("Allow Reminders access in Settings.", canOpenSettings: true)
            ),
            onDeviceActionFailed: RootAgentView.makeDeviceActionFailureHandler(coordinator: coordinator)
        )
        let countBeforePermDenied = spy.requests.count
        await permDeniedState.executeDeviceAction(proposal, messageID: "msg-2")
        try? await Task.sleep(for: .milliseconds(30))
        #expect(spy.requests.count == countBeforePermDenied)
    }

    @Test func settingsSheetErrorDiagnosticsRowAndBetaPolicyVariants() async throws {
        let suite = "zdr.b19.telemetry.settings.\(UUID().uuidString)"
        let spy = TelemetryTestSpyTransport()
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { defaults.removePersistentDomain(forName: suite) }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [TelemetryBetaProfileURLProtocol.self]
        let cloud = try ZDRCloudTransport(session: URLSession(configuration: cfg))
        let reporter = ZDRClientTelemetryReporter(
            transport: spy,
            versionProvider: { "0.1.0 (19)" },
            channelProvider: { .beta },
            dedupWindowSeconds: 0,
            maxEventsPerMinute: 100
        )
        let coordinator = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: cloud,
            allowLoopbackForTesting: true,
            telemetryReporter: reporter
        )

        #if canImport(UIKit)
        let windowScene = try #require(
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first
        )
        func renderSettings(dynamicType: DynamicTypeSize) async {
            let window = UIWindow(windowScene: windowScene)
            let view = SettingsSheetView(coordinator: coordinator)
                .environment(\.dynamicTypeSize, dynamicType)
            let host = UIHostingController(rootView: view)
            window.rootViewController = host
            window.isHidden = false
            host.view.frame = window.bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(45))
            window.isHidden = true
            window.rootViewController = nil
        }

        // 1. User toggle ON (default)
        coordinator.telemetryEnabled = true
        await renderSettings(dynamicType: .large)
        await renderSettings(dynamicType: .accessibility3)

        // 2. User toggle OFF
        coordinator.telemetryEnabled = false
        await renderSettings(dynamicType: .large)

        // 3. Beta policy locked ON ("Required for beta") in both standard and AX3 sizes
        try await coordinator.signInWithAPIKey("zdr_live_beta_test_key_1234567890")
        #expect(coordinator.isTelemetryRequiredByPolicy)
        #expect(coordinator.isTelemetryEffectivelyEnabled)
        await renderSettings(dynamicType: .large)
        await renderSettings(dynamicType: .accessibility3)
        #endif
    }
}
