import Foundation
import LocalAuthentication
import SwiftUI
import Testing
import ZDRCrypto
import ZDRProtocol
@testable import ZDRApp

private final class TriageSpyTelemetryTransport: ZDRTelemetryTransporting, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Data] = []

    var payloads: [Data] { lock.withLock { storage } }

    func send(payload: Data, bearerToken: String?) async -> Int? {
        lock.withLock { storage.append(payload) }
        return 202
    }

    func decodedEvents() -> [[String: Any]] {
        payloads.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}

private final class TriageCountingBiometricGate: BiometricAuthenticating, @unchecked Sendable {
    enum Outcome {
        case success(Bool)
        case failure(Error)
    }

    private let lock = NSLock()
    private var storage: Outcome
    private var calls = 0

    init(outcome: Outcome) {
        storage = outcome
    }

    var callCount: Int { lock.withLock { calls } }

    func setOutcome(_ outcome: Outcome) {
        lock.withLock { storage = outcome }
    }

    func confirmHighRiskApproval(reason: String) async throws -> Bool {
        let outcome = lock.withLock { () -> Outcome in
            calls += 1
            return storage
        }
        switch outcome {
        case .success(let value):
            return value
        case .failure(let error):
            throw error
        }
    }
}

@Suite("Build 27 app telemetry triage fixes")
@MainActor
struct Build27TelemetryAppTests {
    private func makeCoordinator(
        spy: TriageSpyTelemetryTransport,
        suiteName: String
    ) -> (HarnessCoordinator, UserDefaults) {
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        let reporter = ZDRClientTelemetryReporter(
            transport: spy,
            versionProvider: { "0.1.0 (26)" },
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

    private func waitUntil(timeoutSeconds: Double = 30, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return condition()
    }

    @Test func deferredBiometricErrorClassification() {
        #expect(ZDRAppSessionController.isDeferredBiometricInteractionError(LAError(.notInteractive)))
        #expect(ZDRAppSessionController.isDeferredBiometricInteractionError(
            NSError(domain: LAError.errorDomain, code: LAError.notInteractive.rawValue)
        ))
        #expect(!ZDRAppSessionController.isDeferredBiometricInteractionError(LAError(.userCancel)))
        #expect(!ZDRAppSessionController.isDeferredBiometricInteractionError(LAError(.biometryLockout)))
        #expect(!ZDRAppSessionController.isDeferredBiometricInteractionError(
            NSError(domain: "CustomDomain", code: -1004)
        ))
    }

    @Test func nonActiveLaunchDefersBiometricPromptWithoutFailure() async throws {
        let spy = TriageSpyTelemetryTransport()
        let suite = "sh.zdr.tests.b27.biometric.bg.\(UUID().uuidString)"
        let (coord, defaults) = makeCoordinator(spy: spy, suiteName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        coord.lockWithFaceID = true

        let gate = TriageCountingBiometricGate(outcome: .success(true))
        var overlayModes: [PrivacyOverlayMode] = []
        let controller = ZDRAppSessionController(
            coordinator: coord,
            intentRouter: ZDRIntentRouter(),
            appLockGate: gate,
            overlayPresenter: { mode, _ in overlayModes.append(mode) },
            processArgumentsProvider: { ["ZDRApp"] }
        )

        // A background launch must not ask LocalAuthentication to present UI.
        await controller.performInitialTask(scenePhase: .background)
        #expect(gate.callCount == 0)
        #expect(controller.isAppLocked)
        #expect(!controller.requiresManualUnlockRetry)
        #expect(controller.lockErrorMessage == nil)
        #expect(overlayModes.last == .privacyVeil)

        // Becoming active presents the prompt once and unlocks normally.
        controller.handleScenePhaseChange(.active)
        let unlocked = await waitUntil { !controller.isAppLocked && gate.callCount == 1 }
        #expect(unlocked)
        #expect(controller.requiresManualUnlockRetry == false)
        #expect(controller.lockErrorMessage == nil)
        let biometricFailures = spy.decodedEvents().filter {
            ($0["error_code"] as? String) == "runtime.biometric_unlock_failed"
        }
        #expect(biometricFailures.isEmpty)
    }

    @Test func notInteractiveKeepsLockQuietAndRetriesAutomatically() async throws {
        let spy = TriageSpyTelemetryTransport()
        let suite = "sh.zdr.tests.b27.biometric.notInteractive.\(UUID().uuidString)"
        let (coord, defaults) = makeCoordinator(spy: spy, suiteName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        coord.lockWithFaceID = true

        let gate = TriageCountingBiometricGate(outcome: .failure(LAError(.notInteractive)))
        let controller = ZDRAppSessionController(
            coordinator: coord,
            intentRouter: ZDRIntentRouter(),
            appLockGate: gate,
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp"] }
        )

        await controller.performInitialTask(scenePhase: .active)
        #expect(gate.callCount == 1)
        #expect(controller.isAppLocked)
        // Deferred, not a failure: no manual-retry latch, no error message, no telemetry.
        #expect(!controller.requiresManualUnlockRetry)
        #expect(controller.lockErrorMessage == nil)
        try? await Task.sleep(for: .milliseconds(30))
        let firstFailures = spy.decodedEvents().filter {
            ($0["error_code"] as? String) == "runtime.biometric_unlock_failed"
        }
        #expect(firstFailures.isEmpty)

        // The next foreground can present the prompt and succeeds without a manual tap.
        gate.setOutcome(.success(true))
        controller.handleScenePhaseChange(.background)
        #expect(controller.isAppLocked)
        controller.handleScenePhaseChange(.active)
        let unlocked = await waitUntil { !controller.isAppLocked && gate.callCount == 2 }
        #expect(unlocked)
        let allFailures = spy.decodedEvents().filter {
            ($0["error_code"] as? String) == "runtime.biometric_unlock_failed"
        }
        #expect(allFailures.isEmpty)
    }
}
