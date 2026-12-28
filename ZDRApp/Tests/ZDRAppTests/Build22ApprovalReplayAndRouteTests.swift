import Foundation
import Testing
@testable import ZDRApp
import ZDRCrypto
import ZDRProtocol

// MARK: - Build 22: cold-launch route queueing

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
    }

}
