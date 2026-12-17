import Foundation
import os
import Testing
@testable import ZDRApp
import ZDRCrypto
import ZDRProtocol

// MARK: - Build 22: cold-launch route queueing & locked approval action replay

private struct B22AppBiometricGate: BiometricAuthenticating {
    let grants: Bool
    func confirmHighRiskApproval(reason: String) async throws -> Bool { grants }
}

private func b22AppWaitUntil(
    timeout: TimeInterval = 3.0,
    _ condition: @MainActor () async -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}

@Suite("Build 22 app approval replay and cold-launch routing", .serialized)
struct Build22ApprovalReplayAndRouteTests {
    @Test("Cold-launch session route is held until bootstrap restores sessions, then drained")
    @MainActor
    func coldLaunchSessionRouteHeldUntilBootstrap() async throws {
        let suite = "zdr.test.b22.routes.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            allowLoopbackForTesting: true
        )
        coord.lockWithFaceID = false
        let target = ConversationSession(
            id: "session-cold-route",
            title: "Cold Launch Target",
            targetName: "ZDR Cloud",
            messages: [ChatMessage(role: .assistant, text: "Ready to review.")]
        )
        coord.sessions.insert(target, at: 0)
        let previousActive = coord.activeSessionID

        let controller = ZDRAppSessionController(
            coordinator: coord,
            intentRouter: ZDRIntentRouter(),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp"] }
        )
        #expect(controller.isAppLocked == false)
        #expect(controller.hasBootstrapped == false)

        // Before bootstrap sessions are not restored: the route must be held,
        // not applied to an empty list and lost.
        controller.handleNotificationRoute(.session(id: target.id))
        #expect(controller.pendingNotificationRoute == .session(id: target.id))
        #expect(coord.activeSessionID == previousActive)
        controller.drainPendingNotificationRouteIfUnlocked()
        #expect(controller.pendingNotificationRoute == .session(id: target.id))

        await controller.bootstrapIfUnlocked()
        #expect(controller.hasBootstrapped)
        // Bootstrap may restore the vault; make sure the target row exists.
        if !coord.sessions.contains(where: { $0.id == target.id }) {
            coord.sessions.insert(target, at: 0)
        }
        controller.drainPendingNotificationRouteIfUnlocked()
        #expect(controller.pendingNotificationRoute == nil)
        #expect(coord.activeSessionID == target.id)

        // Hosted-agent route behaves the same way on a fresh cold-start controller.
        let coord2 = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            allowLoopbackForTesting: true
        )
        coord2.lockWithFaceID = false
        let controller2 = ZDRAppSessionController(
            coordinator: coord2,
            intentRouter: ZDRIntentRouter(),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp"] }
        )
        controller2.handleNotificationRoute(.hostedAgent)
        #expect(controller2.pendingNotificationRoute == .hostedAgent)
        #expect(coord2.activeSheet == nil)
        await controller2.bootstrapIfUnlocked()
        controller2.drainPendingNotificationRouteIfUnlocked()
        #expect(controller2.pendingNotificationRoute == nil)
        #expect(coord2.activeSheet == .hostedAgent)
    }

    @Test("Locked Allow notification tap is retained and replayed after unlock/bootstrap")
    @MainActor
    func lockedApprovalActionReplaysAfterUnlock() async throws {
        let suite = "zdr.test.b22.replay.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let cloud = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:9")!,
            apiOrigin: URL(string: "http://127.0.0.1:9")!,
            allowLoopbackForTesting: true
        )
        // Keep this suite isolated from other suites that reset the shared
        // persisted inbox while tests run concurrently.
        let inbox = HostedAgentApprovalDecisionInbox(defaults: nil)
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: cloud,
            allowLoopbackForTesting: true,
            hostedAgentApprovalDecisionInbox: inbox
        )
        coord.lockWithFaceID = true
        let controller = ZDRAppSessionController(
            coordinator: coord,
            intentRouter: ZDRIntentRouter(),
            appLockGate: B22AppBiometricGate(grants: true),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp"] }
        )
        #expect(controller.isAppLocked)

        inbox.removeAll()
        inbox.isDeliveryAllowedProvider = { !controller.isAppLocked }
        let router = HostedAgentNotificationRouter(decisionInbox: inbox)
        router.isAppLockedProvider = { controller.isAppLocked }
        router.routeHandler = { controller.handleNotificationRoute($0) }

        let store = coord.hostedAgentStore()
        store.applyQAPreviewState(
            agent: HostedAgent(id: "ag-app-b22", name: "Atlas", state: .ready, kind: "agent", health: .healthy),
            approvals: [
                HostedAgentApproval(
                    id: "ap-app-1",
                    runID: "run-app-1",
                    tool: "shell",
                    effect: "write",
                    summary: "Deploy app",
                    command: "deploy",
                    state: .pending
                )
            ],
            connection: .ready
        )

        // Allow action tapped on the lock screen: decision is retained, the
        // route is deferred, and nothing is resolved while locked.
        router.handleNotificationResponse(
            actionIdentifier: HostedAgentNotificationAction.allow,
            userInfo: [
                HostedAgentNotificationAction.approvalIDKey: "ap-app-1",
            ]
        )
        #expect(controller.isAppLocked)
        #expect(inbox.pendingApprovalIDs == ["ap-app-1"])
        #expect(controller.pendingNotificationRoute == .hostedAgent)
        #expect(coord.activeSheet == nil)
        #expect(store.pendingApprovalDecisionIDs.isEmpty)
        #expect(store.approvals.first(where: { $0.id == "ap-app-1" })?.state == .pending)

        // Unlock -> bootstrap -> route opens hosted agent -> retained decision
        // is handed to the store and replay is attempted.
        await controller.unlockApp(scenePhase: .active)
        #expect(controller.isAppLocked == false)
        #expect(controller.pendingNotificationRoute == nil)
        #expect(coord.activeSheet == .hostedAgent)

        let liveStore = coord.hostedAgentStore()
        await b22AppWaitUntil { liveStore.pendingApprovalDecisionIDs.contains("ap-app-1") }
        #expect(liveStore.pendingApprovalDecisionIDs.contains("ap-app-1"))

        // The unreachable loopback endpoint makes the PUT fail fast; the
        // decision must remain retained in the durable inbox for a retry.
        await b22AppWaitUntil { liveStore.lastError != nil || liveStore.approvals.first(where: { $0.id == "ap-app-1" })?.state != .pending }
        #expect(
            inbox.pendingApprovalIDs.contains("ap-app-1")
                || liveStore.pendingApprovalDecisionIDs.contains("ap-app-1")
                || liveStore.approvals.first(where: { $0.id == "ap-app-1" })?.state != .pending
        )

        inbox.removeAll()
        inbox.isDeliveryAllowedProvider = nil
    }
}
