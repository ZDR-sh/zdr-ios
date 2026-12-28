import CryptoKit
import Foundation
import os
import Testing
@testable import ZDRProtocol
import ZDRCrypto

// MARK: - Build 22: hosted approval decision replay, PQC rekey crossing & wall-clock thinking

private actor B22InMemorySocketEndpoint: RemoteWebSocketLink {
    private var incoming: [RemoteSocketMessage] = []
    private var waiters: [CheckedContinuation<RemoteSocketMessage, Error>] = []
    private var isClosed = false
    private weak var peer: B22InMemorySocketEndpoint?

    func linkPeer(_ other: B22InMemorySocketEndpoint) {
        self.peer = other
    }

    func enqueue(_ message: RemoteSocketMessage) {
        guard !isClosed else { return }
        if !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            waiter.resume(returning: message)
        } else {
            incoming.append(message)
        }
    }

    func send(_ message: RemoteSocketMessage) async throws {
        guard !isClosed, let peer else {
            throw ZDRTransportError.notConnected
        }
        await peer.enqueue(message)
    }

    func receive() async throws -> RemoteSocketMessage {
        if !incoming.isEmpty {
            return incoming.removeFirst()
        }
        if isClosed {
            throw ZDRTransportError.notConnected
        }
        return try await withCheckedThrowingContinuation { cont in
            waiters.append(cont)
        }
    }

    func close() async {
        guard !isClosed else { return }
        isClosed = true
        let pending = waiters
        waiters.removeAll()
        for w in pending {
            w.resume(throwing: ZDRTransportError.notConnected)
        }
        if let p = peer {
            peer = nil
            await p.closeFromPeer()
        }
    }

    private func closeFromPeer() {
        guard !isClosed else { return }
        isClosed = true
        let pending = waiters
        waiters.removeAll()
        for w in pending {
            w.resume(throwing: ZDRTransportError.notConnected)
        }
    }

    static func makePair() async -> (client: B22InMemorySocketEndpoint, server: B22InMemorySocketEndpoint) {
        let a = B22InMemorySocketEndpoint()
        let b = B22InMemorySocketEndpoint()
        await a.linkPeer(b)
        await b.linkPeer(a)
        return (a, b)
    }
}

private struct B22ClosureConnector: RemoteWebSocketConnector, Sendable {
    let handler: @Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink

    func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink {
        try await handler(candidate)
    }
}

private actor B22HostedTransport: HostedAgentTransport {
    struct DecisionCall: Sendable, Equatable {
        let approvalID: String
        let decision: HostedAgentApprovalDecision
    }

    private let agent = HostedAgent(
        id: "ag-b22",
        name: "Atlas",
        purpose: "Build 22",
        state: .ready,
        kind: "agent",
        conversationID: "conv-b22",
        health: .healthy
    )
    private let product = HostedAgentProduct(feeEUR: "0.00", period: "monthly", model: "deepseek-v4")
    private(set) var decisionCalls: [DecisionCall] = []
    private(set) var fetchRunsCalls = 0
    private(set) var fetchHomeCalls = 0
    private var decideError: Error?

    func decisionCallIDs() -> [String] { decisionCalls.map(\.approvalID) }

    func setDecideError(_ error: Error?) {
        decideError = error
    }

    func bootstrapSession(force: Bool) async throws {}
    func resetSessionForBurn() async {}

    func fetchHome() async throws -> HostedAgentHome {
        fetchHomeCalls += 1
        return HostedAgentHome(agent: agent, product: product, kinds: [], defaultKind: "hermes")
    }

    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome {
        HostedAgentHome(agent: agent, product: product, kinds: [], defaultKind: "hermes")
    }

    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        HostedAgentConversation(conversationID: "conv-b22")
    }

    func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        fetchRunsCalls += 1
        return HostedAgentRunList(runs: [])
    }

    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { [] }

    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        HostedAgentMessagePage(messages: [], hasMore: false)
    }

    func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval {
        decisionCalls.append(DecisionCall(approvalID: approvalID, decision: decision))
        if let decideError { throw decideError }
        return HostedAgentApproval(
            id: approvalID,
            state: decision == .deny ? .denied : .approved
        )
    }

    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState {
        paused ? .paused : .ready
    }

    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome {
        HostedAgentHome(agent: agent, product: product, kinds: [], defaultKind: "hermes")
    }

    func deleteAgent(agentID: String) async throws {}

    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        let (stream, continuation) = AsyncThrowingStream<HostedAgentTurnEvent, Error>.makeStream()
        continuation.finish()
        return HostedAgentTurnStream(events: stream) {}
    }
}

private enum B22PushPayload {
    static func approvalRequired(id: String) -> [AnyHashable: Any] {
        [
            "type": "agent_event",
            "event_type": "approval_required",
            "run_id": "run-b22",
            "event": [
                "approval_id": id,
                "tool": "shell",
                "effect": "write",
                "summary": "Deploy build",
                "command": "deploy",
                "state": "pending",
            ],
        ]
    }
}

private func b22WaitUntil(
    timeout: TimeInterval = 2.0,
    _ condition: @MainActor () async -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}

private func b22Approval(id: String, state: HostedAgentApprovalState = .pending) -> HostedAgentApproval {
    HostedAgentApproval(
        id: id,
        runID: "run-b22",
        callID: "call-b22",
        tool: "shell",
        effect: "write",
        summary: "Deploy build",
        command: "deploy",
        target: "staging",
        state: state
    )
}

@Suite("Build 22 hosted replay, rekey crossing & thinking clock", .serialized)
struct Build22HostedReplayRekeyClockTests {
    // MARK: Pending approval decision replay

    @Test("Locked notification tap is retained, replayed only after unlock, retries after refresh and resolves exactly once")
    @MainActor
    func lockedApprovalDecisionReplaysAfterUnlockAndRefresh() async throws {
        let suite = "zdr.b22.inbox.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let inbox = HostedAgentApprovalDecisionInbox(defaults: defaults)
        let gate = B22Gate()
        inbox.isDeliveryAllowedProvider = { gate.isOpen }
        let transport = B22HostedTransport()
        let store = HostedAgentStore(transport: transport, approvalDecisionInbox: inbox)
        await store.start()

        // A notification Allow action maps to .allow with the same approval id.
        let allow = try #require(HostedAgentNotificationAction.decision(for: HostedAgentNotificationAction.allow))
        #expect(allow == .allow)
        inbox.enqueue(approvalID: "ap-locked-1", decision: allow)
        #expect(inbox.pendingApprovalIDs == ["ap-locked-1"])

        // Locked: the decision is visible as pending but never sent.
        await store.replayPendingApprovalDecisions()
        #expect(await transport.decisionCalls.isEmpty)
        #expect(store.pendingApprovalDecisionIDs == ["ap-locked-1"])

        // Unlocked, but the approval has not loaded yet: retry refreshes and
        // retains the decision instead of dropping it.
        gate.isOpen = true
        let homeCallsBefore = await transport.fetchHomeCalls
        await store.replayPendingApprovalDecisions()
        #expect(await transport.fetchHomeCalls > homeCallsBefore)
        #expect(await transport.decisionCalls.isEmpty)
        #expect(store.pendingApprovalDecisionIDs == ["ap-locked-1"])

        // The approval arrives (push frame): the retained decision resolves it.
        #expect(store.handleRemoteNotification(userInfo: B22PushPayload.approvalRequired(id: "ap-locked-1")))
        await b22WaitUntil { store.approvals.first(where: { $0.id == "ap-locked-1" })?.state == .approved }
        #expect(await transport.decisionCalls == [.init(approvalID: "ap-locked-1", decision: .allow)])
        #expect(store.approvals.first(where: { $0.id == "ap-locked-1" })?.state == .approved)
        #expect(store.pendingApprovalDecisionIDs.isEmpty)

        // A second replay must not send the decision again.
        await store.replayPendingApprovalDecisions()
        #expect(await transport.decisionCalls.count == 1)

        store.resetForBurn()
        #expect(inbox.pendingDecisions.isEmpty)
    }

    @Test("Queued decision resolves an already-loaded approval once and newest tap wins")
    @MainActor
    func queuedDecisionResolvesLoadedApprovalExactlyOnce() async throws {
        let suite = "zdr.b22.loaded.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let inbox = HostedAgentApprovalDecisionInbox(defaults: defaults)
        let gate = B22Gate()
        inbox.isDeliveryAllowedProvider = { gate.isOpen }
        let transport = B22HostedTransport()
        let store = HostedAgentStore(transport: transport, approvalDecisionInbox: inbox)
        store.applyQAPreviewState(
            agent: HostedAgent(id: "ag-b22", name: "Atlas", state: .ready, kind: "agent", health: .healthy),
            approvals: [b22Approval(id: "ap-loaded-1")],
            connection: .ready
        )

        // Allow then Deny before the app unlocks: the newest tap wins.
        let allow = try #require(HostedAgentNotificationAction.decision(for: HostedAgentNotificationAction.allow))
        let deny = try #require(HostedAgentNotificationAction.decision(for: HostedAgentNotificationAction.deny))
        #expect(allow == .allow && deny == .deny)
        inbox.enqueue(approvalID: "ap-loaded-1", decision: allow)
        inbox.enqueue(approvalID: "ap-loaded-1", decision: deny)

        await store.replayPendingApprovalDecisions()
        #expect(await transport.decisionCalls.isEmpty)
        #expect(store.pendingApprovalDecisionIDs == ["ap-loaded-1"])

        gate.isOpen = true
        await store.replayPendingApprovalDecisions()
        #expect(await transport.decisionCalls == [.init(approvalID: "ap-loaded-1", decision: .deny)])
        #expect(store.approvals.first(where: { $0.id == "ap-loaded-1" })?.state == .denied)
        #expect(store.pendingApprovalDecisionIDs.isEmpty)

        await store.replayPendingApprovalDecisions()
        #expect(await transport.decisionCalls.count == 1)

        // Sign-out/burn clears anything still waiting.
        inbox.enqueue(approvalID: "ap-stale", decision: allow)
        store.resetForBurn()
        #expect(inbox.pendingDecisions.isEmpty)
        let freshStore = HostedAgentStore(transport: transport, approvalDecisionInbox: inbox)
        #expect(freshStore.pendingApprovalDecisionIDs.isEmpty)
    }

    @Test("Pending approval inbox persists across store instances and survives a cold launch")
    @MainActor
    func pendingDecisionInboxPersistsAcrossInstances() async throws {
        let suite = "zdr.b22.persist.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = HostedAgentApprovalDecisionInbox(defaults: defaults)
        first.enqueue(approvalID: "ap-cold-1", decision: .allow)
        #expect(first.pendingDecisions.count == 1)

        // Simulates a new process reading the same defaults after a cold launch.
        let reopened = HostedAgentApprovalDecisionInbox(defaults: defaults)
        #expect(reopened.pendingDecisions.map(\.approvalID) == ["ap-cold-1"])
        #expect(reopened.pendingDecisions.first?.decision == .allow)

        let transport = B22HostedTransport()
        let store = HostedAgentStore(transport: transport, approvalDecisionInbox: reopened)
        await store.start()
        #expect(await transport.decisionCalls.isEmpty)
        // Other suites post decisionNotification on NotificationCenter.default in
        // parallel, so this store's observer may enqueue their unrelated IDs too.
        // The cold-launch decision must still be present.
        #expect(store.pendingApprovalDecisionIDs.contains("ap-cold-1"))

        // Unknown approval remains retained for a later refresh.
        await store.replayPendingApprovalDecisions()
        #expect(store.pendingApprovalDecisionIDs.contains("ap-cold-1"))

        reopened.remove(approvalID: "ap-cold-1")
        let persisted = HostedAgentApprovalDecisionInbox(defaults: defaults).pendingDecisions.map(\.approvalID)
        #expect(!persisted.contains("ap-cold-1"))
    }

    @Test("A failed replay keeps the decision persisted so a fresh store instance retries it")
    @MainActor
    func failedClaimRemainsPersistedAndRetriesInFreshStore() async throws {
        let suite = "zdr.b22.retry.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let inbox = HostedAgentApprovalDecisionInbox(defaults: defaults)
        let gate = B22Gate()
        gate.isOpen = true
        inbox.isDeliveryAllowedProvider = { gate.isOpen }
        let failingTransport = B22HostedTransport()
        await failingTransport.setDecideError(HostedAgentError(kind: .offline, detail: "down"))
        let firstStore = HostedAgentStore(transport: failingTransport, approvalDecisionInbox: inbox)
        firstStore.applyQAPreviewState(
            agent: HostedAgent(id: "ag-b22", name: "Atlas", state: .ready, kind: "agent", health: .healthy),
            approvals: [b22Approval(id: "ap-retry-1")],
            connection: .ready
        )
        inbox.enqueue(approvalID: "ap-retry-1", decision: .allow)

        await firstStore.replayPendingApprovalDecisions()
        #expect(await failingTransport.decisionCalls.count == 1)
        #expect(firstStore.lastError != nil)
        // Not resolved: the inbox entry is still persisted, not consumed by the claim.
        #expect(inbox.pendingDecisions.map(\.approvalID) == ["ap-retry-1"])
        #expect(firstStore.pendingApprovalDecisionIDs == ["ap-retry-1"])

        // Process restart: a fresh inbox read and a fresh store retry the same
        // approval id/decision and remove it only after the platform confirms.
        let reopenedInbox = HostedAgentApprovalDecisionInbox(defaults: defaults)
        #expect(reopenedInbox.pendingApprovalIDs == ["ap-retry-1"])
        let healthyTransport = B22HostedTransport()
        let secondStore = HostedAgentStore(transport: healthyTransport, approvalDecisionInbox: reopenedInbox)
        secondStore.applyQAPreviewState(
            agent: HostedAgent(id: "ag-b22", name: "Atlas", state: .ready, kind: "agent", health: .healthy),
            approvals: [b22Approval(id: "ap-retry-1")],
            connection: .ready
        )
        await secondStore.replayPendingApprovalDecisions()
        #expect(await healthyTransport.decisionCalls == [.init(approvalID: "ap-retry-1", decision: .allow)])
        #expect(secondStore.approvals.first(where: { $0.id == "ap-retry-1" })?.state == .approved)
        #expect(reopenedInbox.pendingDecisions.isEmpty)
        #expect(secondStore.pendingApprovalDecisionIDs.isEmpty)

        // A third replay from any instance does not repeat the resolved decision.
        await secondStore.replayPendingApprovalDecisions()
        #expect(await healthyTransport.decisionCalls.count == 1)
    }

    // MARK: PQC rekey crossing / late frames

    private struct PQCFixture {
        let transport: RemotePQCHarnessTransport
        let clientLink: B22InMemorySocketEndpoint
        let serverLink: B22InMemorySocketEndpoint
        let identityStore: DeviceIdentityStore
        let record: PairedHarnessRecord
        let harnessSigKey: MLDSA65.PrivateKey
        let harnessStaticKem: XWingKeypair
        let pairPSK: Data
    }

    private func makePQCConnection() async throws -> PQCChannel {
        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let clientIdentity = try await identityStore.loadOrCreateIdentity()
        let harnessSigKey = try MLDSA65.PrivateKey()
        let harnessStaticKem = try XWingKeypair()
        let pairPSK = try zdrRandomBytes(count: 32)
        let record = PairedHarnessRecord(
            harnessIDRaw: try zdrRandomBytes(count: 16),
            displayName: "B22 Mac",
            harnessSigPK: harnessSigKey.publicKey.rawRepresentation,
            harnessStaticKemPK: harnessStaticKem.publicKeyRaw,
            pairPSK: pairPSK,
            lanHint: nil,
            relayAccountBound: true,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        let (clientLink, serverLink) = await B22InMemorySocketEndpoint.makePair()
        let transport = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: identityStore,
            cloudAPIKey: "zdr_b22_key",
            connectionPreference: .privateRelayOnly,
            connector: B22ClosureConnector { _ in clientLink },
            autoReconnectEnabled: false
        )
        // Run the server handshake concurrently: connect() blocks until the
        // server Hello/Finished/Ready exchange completes.
        let handshakeTask = Task { () throws -> XWingSession in
            let decoder = JSONDecoder()
            let encoder = JSONEncoder()
            guard case .text(let helloText) = try await serverLink.receive() else {
                throw ZDRTransportError.protocolViolation
            }
            let hello = try decoder.decode(ClientHelloMessage.self, from: Data(helloText.utf8))
            var (serverHello, pending) = try XWingServerHandshake.accept(
                clientHello: hello,
                harnessIDRaw: record.harnessIDRaw,
                harnessSigKey: harnessSigKey,
                harnessStaticKemKey: harnessStaticKem,
                pairedDeviceSigPK: clientIdentity.publicKey,
                pairPSK: pairPSK
            )
            let helloJSON = String(data: try encoder.encode(serverHello), encoding: .utf8)!
            try await serverLink.send(.text(helloJSON))
            guard case .binary(let finished) = try await serverLink.receive() else {
                throw ZDRTransportError.protocolViolation
            }
            var session = try pending.verifyClientFinished(finished)
            let ready = RemoteEventEnvelope(
                replyTo: nil,
                event: .ready(serverVersion: "0.1.0", pqcSuite: "X25519MLKEM768", zdrEnforced: true)
            )
            let readyFrame = try session.seal(frameType: .serverEvent, plaintext: try encoder.encode(ready))
            try await serverLink.send(.binary(readyFrame))
            return session
        }
        try await transport.connect()
        let serverSession = try await handshakeTask.value
        return PQCChannel(
            transport: transport,
            clientLink: clientLink,
            serverLink: serverLink,
            serverSession: serverSession,
            record: record
        )
    }

    private struct PQCChannel {
        let transport: RemotePQCHarnessTransport
        let clientLink: B22InMemorySocketEndpoint
        let serverLink: B22InMemorySocketEndpoint
        let serverSession: XWingSession
        let record: PairedHarnessRecord
    }

    private func receiveDecrypted(
        _ link: B22InMemorySocketEndpoint,
        _ session: inout XWingSession
    ) async throws -> (ZDRFrameHeader, Data) {
        guard case .binary(let frame) = try await link.receive() else {
            throw ZDRTransportError.protocolViolation
        }
        return try session.open(frame)
    }

    @Test("Crossing PQC rekeys converge deterministically and late/duplicate frames keep the link alive")
    func crossingRekeyConvergesAndToleratesLateFrames() async throws {
        let channel = try await makePQCConnection()
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        let serverTask = Task { () throws -> String in
            var serverSession = channel.serverSession
            let serverLink = channel.serverLink
            guard case .binary(let reqFrame) = try await serverLink.receive() else {
                throw ZDRTransportError.protocolViolation
            }
            let (reqHeader, reqPlaintext) = try serverSession.open(reqFrame)
            #expect(reqHeader.frameType == .rekeyRequest)

            // Crossing: both peers initiate. The harness sends its own request,
            // then handles the client's request (client-initiated wins), then
            // also emits a late response + duplicate request encrypted under
            // the pre-promotion epoch that arrive after the winning response.
            let harnessReq = try serverSession.initiateRekey()
            let staleResponsePayload = Data([0, 0, 0, 1])
                + Data(repeating: 0xAB, count: ZDRRemoteConstants.xwingCiphertextLength)
            let staleResponse = try serverSession.seal(
                frameType: .rekeyResponse,
                plaintext: staleResponsePayload
            )
            let duplicateRequest = try serverSession.seal(
                frameType: .rekeyRequest,
                plaintext: reqPlaintext
            )
            let response = try serverSession.handleRekeyRequest(reqPlaintext)
            try await serverLink.send(.binary(harnessReq))
            try await serverLink.send(.binary(response))
            try await serverLink.send(.binary(staleResponse))
            try await serverLink.send(.binary(duplicateRequest))

            // The connection must still be alive and on epoch 1: answer one
            // encrypted command so the transport's send() returns.
            guard case .binary(let commandFrame) = try await serverLink.receive() else {
                throw ZDRTransportError.protocolViolation
            }
            let (cmdHeader, cmdPlaintext) = try serverSession.open(commandFrame)
            #expect(cmdHeader.frameType == .commandEnvelope)
            #expect(cmdHeader.epoch == 1)
            let envelope = try decoder.decode(RemoteCommandEnvelope.self, from: cmdPlaintext)
            let reply = RemoteEventEnvelope(
                replyTo: envelope.requestID,
                event: .workbenchState(snapshot: WorkbenchState())
            )
            let replyFrame = try serverSession.seal(
                frameType: .serverEvent,
                plaintext: try encoder.encode(reply)
            )
            try await serverLink.send(.binary(replyFrame))
            #expect(serverSession.currentEpoch == 1)
            return "ok"
        }

        try await channel.transport.triggerRekey()
        await b22WaitUntil { await channel.transport.currentEpoch() == 1 }
        #expect(await channel.transport.currentEpoch() == 1)

        let reply = try await channel.transport.send(.getState(sessionID: nil), requestID: "req-b22-1")
        if case .workbenchState = reply {} else {
            Issue.record("Expected encrypted epoch-1 workbench reply after crossing rekey")
        }
        #expect(await channel.transport.currentEpoch() == 1)
        try await serverTask.value
        await channel.transport.disconnect()
    }

    @Test("Late peer-initiated rekey response after promotion is ignored instead of dropping the connection")
    func lateRekeyResponseAfterPeerInitiatedPromotionIsTolerated() async throws {
        let channel = try await makePQCConnection()
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        let serverTask = Task { () throws -> String in
            var serverSession = channel.serverSession
            let serverLink = channel.serverLink
            // Peer-initiated rekey: send the request plus a stale response that
            // was sealed under epoch 0 and arrives after the client promoted.
            let request = try serverSession.initiateRekey()
            let staleResponse = try serverSession.seal(
                frameType: .rekeyResponse,
                plaintext: Data([0, 0, 0, 1]) + Data(repeating: 0xCD, count: ZDRRemoteConstants.xwingCiphertextLength)
            )
            try await serverLink.send(.binary(request))
            try await serverLink.send(.binary(staleResponse))

            guard case .binary(let clientResponseFrame) = try await serverLink.receive() else {
                throw ZDRTransportError.protocolViolation
            }
            let (responseHeader, responsePlaintext) = try serverSession.open(clientResponseFrame)
            #expect(responseHeader.frameType == .rekeyResponse)
            try serverSession.handleRekeyResponse(responsePlaintext)

            // Duplicate request after promotion, sealed under the old epoch.
            let duplicateRequest = try serverSession.seal(
                frameType: .rekeyRequest,
                plaintext: serverSession.currentEpoch == 1
                    ? Data([0, 0, 0, 1]) + Data(count: ZDRRemoteConstants.xwingPublicKeyLength)
                    : Data()
            )
            try await serverLink.send(.binary(duplicateRequest))

            guard case .binary(let commandFrame) = try await serverLink.receive() else {
                throw ZDRTransportError.protocolViolation
            }
            let (cmdHeader, cmdPlaintext) = try serverSession.open(commandFrame)
            #expect(cmdHeader.epoch == 1)
            let envelope = try decoder.decode(RemoteCommandEnvelope.self, from: cmdPlaintext)
            let reply = RemoteEventEnvelope(
                replyTo: envelope.requestID,
                event: .workbenchState(snapshot: WorkbenchState())
            )
            let replyFrame = try serverSession.seal(
                frameType: .serverEvent,
                plaintext: try encoder.encode(reply)
            )
            try await serverLink.send(.binary(replyFrame))
            #expect(serverSession.currentEpoch == 1)
            return "ok"
        }

        await b22WaitUntil { await channel.transport.currentEpoch() == 1 }
        #expect(await channel.transport.currentEpoch() == 1)
        let reply = try await channel.transport.send(.getState(sessionID: nil), requestID: "req-b22-2")
        if case .workbenchState = reply {} else {
            Issue.record("Expected encrypted epoch-1 workbench reply after late rekey response")
        }
        try await serverTask.value
        await channel.transport.disconnect()
    }

    // MARK: Hosted alerts toggle & wall-clock thinking

    @Test("Hosted alerts toggle writes coordinator notification preferences through production-like NoOp wiring")
    @MainActor
    func hostedAlertsToggleUsesCoordinatorPreferences() async throws {
        let suite = "zdr.b22.alerts.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let deliverer = RecordingZDRNotificationDeliverer(initialStatus: .notDetermined, grantOnRequest: true)
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            notificationDeliverer: deliverer
        )
        let store = coord.hostedAgentStore()
        #expect(store.notificationsEnabled == false)
        #expect(coord.notificationPreferences.isEnabled == false)

        store.notificationsEnabled = true
        await b22WaitUntil {
            coord.notificationPreferences.isEnabled
                && coord.notificationPreferences.notifyOnApprovals
                && store.notificationsEnabled
        }
        #expect(coord.notificationPreferences.isEnabled == true)
        #expect(coord.notificationPreferences.notifyOnApprovals == true)
        #expect(store.notificationsEnabled == true)
        #expect(await deliverer.authorizationRequestCount == 1)

        // The hosted toggle is not the global master: switching approvals off
        // leaves replies, updates and admin sale/deposit alerts enabled.
        store.notificationsEnabled = false
        await b22WaitUntil { !coord.notificationPreferences.notifyOnApprovals && !store.notificationsEnabled }
        #expect(coord.notificationPreferences.isEnabled == true)
        #expect(coord.notificationPreferences.notifyOnApprovals == false)
        #expect(store.notificationsEnabled == false)

        // Turning the global master on alone does not silently re-enable the
        // approvals choice the operator switched off.
        await coord.setNotificationsEnabled(true)
        #expect(coord.notificationPreferences.notifyOnApprovals == false)
        #expect(store.notificationsEnabled == false)

        await coord.setHostedAgentAlertsEnabled(true)
        #expect(coord.notificationPreferences.notifyOnApprovals == true)
        #expect(store.notificationsEnabled == true)
    }

    @Test("Thinking duration is derived from wall-clock elapsed time across background suspension")
    @MainActor
    func thinkingDurationUsesWallClock() async throws {
        let suite = "zdr.b22.thinking.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let clock = B22Clock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            allowLoopbackForTesting: true,
            nowProvider: { clock.now() }
        )
        coord.applyQAScene(.canvasEmpty)
        let sessionID = coord.activeSessionID

        coord.handleServerEvent(.durableEvent(
            sessionID: sessionID,
            event: SessionEvent(seq: 1, timeMs: 1_000, data: .turnStart(turnID: "turn-b22", mode: .build))
        ))
        #expect(coord.isGenerating)
        #expect(coord.thinkingElapsedSeconds == 0)

        // 95 seconds pass while the process is suspended: no timer ticks run.
        clock.advance(by: 95)
        coord.handleServerEvent(.streamDelta(
            sessionID: sessionID,
            chunk: .reasoningDelta(index: 0, delta: "Thinking through the plan")
        ))
        coord.flushStreamingBuffersNow()
        #expect(coord.thinkingElapsedSeconds == 95)
        #expect(coord.streamingDraft.thinkingElapsedSeconds == 95)

        coord.handleServerEvent(.durableEvent(
            sessionID: sessionID,
            event: SessionEvent(seq: 2, timeMs: 96_000, data: .turnEnd(turnID: "turn-b22", reason: .completed))
        ))
        await b22WaitUntil { !coord.isGenerating }
        let message = try #require(coord.messages.last(where: { $0.reasoning != nil }))
        let duration = try #require(message.reasoningDurationSeconds)
        #expect(duration >= 95)
    }
}

@MainActor
private final class B22Gate {
    var isOpen = false
}

private final class B22Clock: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 0))
    init(now: Date) { lock.withLock { $0 = now } }
    func now() -> Date { lock.withLock { $0 } }
    func advance(by seconds: TimeInterval) { lock.withLock { $0 = $0.addingTimeInterval(seconds) } }
}
