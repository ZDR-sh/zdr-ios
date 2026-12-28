import Foundation
import Testing
@testable import ZDRApp
import ZDRProtocol

@Suite("Connection status and recovery affordances")
struct IOSUXRound2Tests {
    @Test("Connection status appears only for in-progress harness states")
    func connectionStatusPresentation() throws {
        let cloud = RootAgentView.connectionStatusNotice(
            target: .zdrCloud,
            targetName: "ZDR Cloud",
            connectionState: .reconnecting(attempt: 2)
        )
        #expect(cloud == nil)

        let sandbox = RootAgentView.connectionStatusNotice(
            target: .cloudSandbox(id: "box-1", name: "Dev box"),
            targetName: "Dev box",
            connectionState: .connecting
        )
        #expect(sandbox == nil)

        let connecting = try #require(RootAgentView.connectionStatusNotice(
            target: .pairedHarness(id: "hns-1"),
            targetName: "Studio Mac",
            connectionState: .connecting
        ))
        #expect(connecting.message.contains("Studio Mac"))
        #expect(connecting.message.contains("Connecting"))
        #expect(connecting.actionTitle == nil)
        #expect(connecting.showsSwitch)

        let handshaking = try #require(RootAgentView.connectionStatusNotice(
            target: .pairedHarness(id: "hns-1"),
            targetName: "Studio Mac",
            connectionState: .handshaking
        ))
        #expect(handshaking.message.contains("Securing the connection"))
        #expect(handshaking.systemImage == "lock.shield")

        let firstAttempt = try #require(RootAgentView.connectionStatusNotice(
            target: .loopback(port: 4195, token: "token"),
            targetName: "Local simulator",
            connectionState: .reconnecting(attempt: 1)
        ))
        #expect(firstAttempt.message.contains("Reconnecting to Local simulator"))
        #expect(!firstAttempt.message.contains("Attempt 1"))
        #expect(firstAttempt.actionTitle == "Retry now")
        #expect(firstAttempt.message.contains("draft is saved"))

        let laterAttempt = try #require(RootAgentView.connectionStatusNotice(
            target: .pairedHarness(id: "hns-1"),
            targetName: "Studio Mac",
            connectionState: .reconnecting(attempt: 4)
        ))
        #expect(laterAttempt.message.contains("Attempt 4"))
        #expect(laterAttempt.actionTitle == "Retry now")
        #expect(laterAttempt.showsSwitch)

        let unnamed = try #require(RootAgentView.connectionStatusNotice(
            target: .pairedHarness(id: "hns-1"),
            targetName: "   ",
            connectionState: .connecting
        ))
        #expect(unnamed.message.contains("your computer"))

        for settled: TransportConnectionState in [
            .connected(serverVersion: "0.13.0", zdrEnforced: true),
            .disconnected,
            .failed(.notConnected)
        ] {
            #expect(RootAgentView.connectionStatusNotice(
                target: .pairedHarness(id: "hns-1"),
                targetName: "Studio Mac",
                connectionState: settled
            ) == nil)
        }
    }

    @Test("Failure banners keep the retryable flag aligned with their recovery action")
    func bannerRecoveryDefaults() {
        let informational = CanvasBannerError(kind: .general, message: "Something to review.")
        #expect(informational.recovery == .none)
        #expect(informational.retryable)

        let turnRetry = CanvasBannerError(
            kind: .general,
            message: "ZDR.sh is temporarily unavailable.",
            retryable: true,
            recovery: .retryLastTurn
        )
        #expect(turnRetry.recovery == .retryLastTurn)

        let reconnect = CanvasBannerError(
            kind: .offline,
            message: "Studio Mac is offline",
            retryable: true,
            recovery: .reconnectAndRetryLastTurn
        )
        #expect(reconnect.kind == .offline)
        #expect(reconnect.recovery == .reconnectAndRetryLastTurn)
    }
}
