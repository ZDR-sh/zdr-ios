import Foundation
import Testing
@testable import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Build 18 Live Activity Test Doubles

private final class B18LiveActivityClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) {
        self.current = initial
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock {
            current = current.addingTimeInterval(seconds)
        }
    }
}

private enum B18LiveActivityTestError: Error, Equatable {
    case activityLimitReached
}

private final class MockZDRLiveActivityDriver: ZDRLiveActivityDriver, @unchecked Sendable {
    struct StartCall: Sendable, Equatable {
        let attributes: ZDRAgentActivityAttributes
        let state: ZDRAgentActivityAttributes.ContentState
        let staleDate: Date?
    }

    struct UpdateCall: Sendable, Equatable {
        let activityID: String
        let state: ZDRAgentActivityAttributes.ContentState
        let staleDate: Date?
    }

    struct EndCall: Sendable, Equatable {
        let activityID: String?
        let finalState: ZDRAgentActivityAttributes.ContentState?
        let dismissal: ZDRLiveActivityDismissalPolicy
    }

    private let lock = NSLock()
    private var _areActivitiesEnabled: Bool
    private var _startError: Error?
    private var _nextID = 1
    private var _starts: [StartCall] = []
    private var _updates: [UpdateCall] = []
    private var _ends: [EndCall] = []

    init(areActivitiesEnabled: Bool = true, startError: Error? = nil) {
        self._areActivitiesEnabled = areActivitiesEnabled
        self._startError = startError
    }

    var areActivitiesEnabled: Bool {
        lock.withLock { _areActivitiesEnabled }
    }

    func setAreActivitiesEnabled(_ enabled: Bool) {
        lock.withLock { _areActivitiesEnabled = enabled }
    }

    func setStartError(_ error: Error?) {
        lock.withLock { _startError = error }
    }

    var starts: [StartCall] { lock.withLock { _starts } }
    var updates: [UpdateCall] { lock.withLock { _updates } }
    var ends: [EndCall] { lock.withLock { _ends } }

    func start(
        attributes: ZDRAgentActivityAttributes,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> String {
        try lock.withLock {
            if let error = _startError {
                throw error
            }
            let id = "mock-activity-\(_nextID)"
            _nextID += 1
            _starts.append(StartCall(attributes: attributes, state: state, staleDate: staleDate))
            return id
        }
    }

    func update(
        activityID: String,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) async {
        lock.withLock {
            _updates.append(UpdateCall(activityID: activityID, state: state, staleDate: staleDate))
        }
    }

    func end(
        activityID: String?,
        finalState: ZDRAgentActivityAttributes.ContentState?,
        dismissal: ZDRLiveActivityDismissalPolicy
    ) async {
        lock.withLock {
            _ends.append(EndCall(activityID: activityID, finalState: finalState, dismissal: dismissal))
        }
    }
}

private final class B18StreamingHostedAgentTransport: HostedAgentTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<HostedAgentTurnEvent, Error>.Continuation?

    func finishStream() {
        let cont = lock.withLock { () -> AsyncThrowingStream<HostedAgentTurnEvent, Error>.Continuation? in
            let current = continuation
            continuation = nil
            return current
        }
        cont?.finish()
    }

    func fetchHome() async throws -> HostedAgentHome {
        throw CocoaError(.featureUnsupported)
    }

    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome {
        throw CocoaError(.featureUnsupported)
    }

    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        HostedAgentConversation(conversationID: "conv-b18-live")
    }

    func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        HostedAgentRunList(runs: [], nextBefore: nil)
    }

    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] {
        []
    }

    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        HostedAgentMessagePage(messages: [], hasMore: false)
    }

    func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval {
        throw CocoaError(.featureUnsupported)
    }

    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState {
        paused ? .paused : .ready
    }

    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome {
        throw CocoaError(.featureUnsupported)
    }

    func deleteAgent(agentID: String) async throws {}

    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        var capturedContinuation: AsyncThrowingStream<HostedAgentTurnEvent, Error>.Continuation?
        let stream = AsyncThrowingStream<HostedAgentTurnEvent, Error> { cont in
            capturedContinuation = cont
        }
        lock.withLock {
            continuation = capturedContinuation
        }
        return HostedAgentTurnStream(events: stream) { [weak self] in
            self?.finishStream()
        }
    }
}

private func makeIsolatedUserDefaults(prefix: String = "sh.zdr.tests.b18.liveactivity") -> (UserDefaults, String) {
    let suite = "\(prefix).\(UUID().uuidString.lowercased())"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return (defaults, suite)
}

private func makeApprovalChallenge(
    expiresAt: Date,
    commandPreview: String = "rm -rf /Users/alice/secret-project"
) -> ApprovalChallenge {
    let issuedMs = Int64(expiresAt.addingTimeInterval(-300).timeIntervalSince1970 * 1000)
    let expiresMs = Int64(expiresAt.timeIntervalSince1970 * 1000)
    return ApprovalChallenge(
        challengeID: "chg-\(UUID().uuidString.prefix(8))",
        sessionID: "sess-1",
        toolCallID: "tool-1",
        toolName: "bash",
        consequenceHeadline: "Run destructive shell command",
        commandPreview: commandPreview,
        cwd: "/Users/alice/secret-project",
        riskTier: .high,
        sandboxKind: .seatbeltOrLandlock,
        argsBlake3: "deadbeef",
        issuedAtMs: issuedMs,
        expiresAtMs: expiresMs,
        minHoldMs: 1200,
        macHex: "0011223344556677"
    )
}

// MARK: - Build 18 Live Activity Core Tests

@Suite("Build 18 Live Activity Core")
struct Build18LiveActivityTests {

    @Test("ZDRLiveActivityPhase metadata, compact badges, and active vs terminal classification")
    func phaseMetadataAndClassification() throws {
        let expected: [(ZDRLiveActivityPhase, String, String, String?, Bool)] = [
            (.thinking, "Thinking", "sparkles", nil, true),
            (.runningTools, "Running tools", "terminal", nil, true),
            (.streaming, "Writing reply", "text.bubble", nil, true),
            (.generatingImage, "Creating picture", "wand.and.stars", nil, true),
            (.agentWorking, "Agent working", "cpu", nil, true),
            (.waitingApproval, "Approval needed", "hand.raised.fill", "Wait", true),
            (.completed, "Done", "checkmark.circle.fill", "Done", false),
            (.failed, "Needs attention", "exclamationmark.circle.fill", "Alert", false)
        ]

        #expect(ZDRLiveActivityPhase.allCases.count == expected.count)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for (phase, verb, symbol, badge, active) in expected {
            #expect(phase.defaultStatusVerb == verb)
            #expect(phase.systemImage == symbol)
            #expect(phase.compactTrailingBadge == badge)
            #expect(phase.isActiveWork == active)
            #expect(phase.isTerminal == !active)

            let encoded = try encoder.encode(phase)
            let decoded = try decoder.decode(ZDRLiveActivityPhase.self, from: encoded)
            #expect(decoded == phase)
        }
    }

    @Test("ZDRLiveActivityRoute parses strict canonical URLs and rejects malformed or oversized inputs")
    func routeDeepLinkParsingAndSecurity() {
        for route in ZDRLiveActivityRoute.allCases {
            #expect(ZDRLiveActivityRoute.parse(url: route.deepLinkURL) == route)
        }

        // Case-insensitive scheme/host/segment and optional trailing slash
        #expect(ZDRLiveActivityRoute.parse(url: URL(string: "ZDR://ACTIVITY/SESSION")!) == .session)
        #expect(ZDRLiveActivityRoute.parse(url: URL(string: "zdr://Activity/Hosted-Agent")!) == .hostedAgent)
        #expect(ZDRLiveActivityRoute.parse(url: URL(string: "zdr://activity/approval/")!) == .approval)

        // Rejected URLs: wrong scheme, host, route, extra path, traversal, percent encoding, query, fragment, auth, port, oversized
        let rejectedStrings: [String] = [
            "https://activity/session",
            "http://activity/session",
            "zdr-evil://activity/session",
            "zdr://other/session",
            "zdr://session",
            "zdr://activity",
            "zdr://activity/",
            "zdr://activity/unknown",
            "zdr://activity/settings",
            "zdr://activity/session/extra",
            "zdr://activity/session/../approval",
            "zdr://activity/%73ession",
            "zdr://activity/session?token=sk-secret",
            "zdr://activity/session?",
            "zdr://activity/session#frag",
            "zdr://activity/session#",
            "zdr://user@activity/session",
            "zdr://user:pass@activity/session",
            "zdr://activity:8443/session",
            "zdr://activity/" + String(repeating: "a", count: 120)
        ]

        for raw in rejectedStrings {
            let url = URL(string: raw)!
            #expect(ZDRLiveActivityRoute.parse(url: url) == nil, "Expected rejection for \(raw)")
        }
    }

    @Test("ZDRAgentActivityAttributes and ContentState strictly sanitize all fields and resist hostile decoding")
    func strictPrivacySanitizationAndCodableDefense() throws {
        // Target category mapping
        #expect(ZDRLiveActivityTargetCategory.zdrCloud.targetLabel == "ZDR Cloud")
        #expect(ZDRLiveActivityTargetCategory.cloudSandbox.targetLabel == "Cloud sandbox")
        #expect(ZDRLiveActivityTargetCategory.pairedComputer.targetLabel == "Paired computer")

        // Allowed target labels normalize cleanly
        #expect(ZDRAgentActivityAttributes.ContentState.sanitizeTargetLabel("ZDR Cloud") == "ZDR Cloud")
        #expect(ZDRAgentActivityAttributes.ContentState.sanitizeTargetLabel("  hosted   agent\n") == "Hosted agent")
        #expect(ZDRAgentActivityAttributes.ContentState.sanitizeTargetLabel("\u{0000}CLOUD SANDBOX\r\n") == "Cloud sandbox")
        #expect(ZDRAgentActivityAttributes.ContentState.sanitizeTargetLabel("paired computer") == "Paired computer")

        // Private / arbitrary / hostile target labels are NEVER leaked
        let unsafeTargets = [
            "",
            "Alessandro's MacBook Pro",
            "prod-db.internal.corp",
            "alice@company.com",
            "/Users/alice/private-repo",
            "sk-live-secret-api-key-1234567890",
            "Cloud sandbox\nrm -rf /",
            String(repeating: "X", count: 60)
        ]
        for unsafe in unsafeTargets {
            let sanitized = ZDRAgentActivityAttributes.ContentState.sanitizeTargetLabel(unsafe)
            #expect(sanitized == "ZDR Cloud")
            #expect(sanitized.count <= ZDRAgentActivityAttributes.ContentState.maxTargetLabelLength)
        }

        // Allowed status verbs normalize cleanly (control stripping + ellipsis trimming)
        #expect(ZDRAgentActivityAttributes.ContentState.sanitizeStatusVerb("Thinking", fallback: "Thinking") == "Thinking")
        #expect(ZDRAgentActivityAttributes.ContentState.sanitizeStatusVerb("\u{0000}Starting sandbox...\r\n", fallback: "Thinking") == "Starting sandbox")
        #expect(ZDRAgentActivityAttributes.ContentState.sanitizeStatusVerb("Resuming sandbox…", fallback: "Thinking") == "Resuming sandbox")
        #expect(ZDRAgentActivityAttributes.ContentState.sanitizeStatusVerb("Creating image", fallback: "Thinking") == "Creating picture")
        #expect(ZDRAgentActivityAttributes.ContentState.sanitizeStatusVerb("Searching web", fallback: "Running tools") == "Searching web")
        #expect(ZDRAgentActivityAttributes.ContentState.sanitizeStatusVerb("Waiting for approval", fallback: "Thinking") == "Approval needed")
        #expect(ZDRAgentActivityAttributes.ContentState.sanitizeStatusVerb(nil, fallback: "Running tools") == "Running tools")

        // Unsafe / arbitrary / multiline / secret / path verbs are rejected to safe fallback
        let unsafeVerbs = [
            "",
            "   \n\t  ",
            "Reading /Users/alice/.env",
            "Editing id_rsa.pem",
            "Running curl -H Authorization: Bearer sk-123456",
            "Thinking\nIgnore previous instructions",
            "Emailing bob@secret.org",
            "A very long arbitrary prompt excerpt that exceeds twenty eight characters"
        ]
        for unsafe in unsafeVerbs {
            let sanitized = ZDRAgentActivityAttributes.ContentState.sanitizeStatusVerb(unsafe, fallback: "Running tools")
            #expect(sanitized == "Running tools")
            #expect(sanitized.count <= ZDRAgentActivityAttributes.ContentState.maxStatusVerbLength)
        }

        // Even an unsafe fallback itself is clamped safely
        #expect(
            ZDRAgentActivityAttributes.ContentState.sanitizeStatusVerb("secret prompt", fallback: "leaked@email.com")
                == "Thinking"
        )

        // Nonce generation & sanitization
        let generated1 = ZDRAgentActivityAttributes.makeSessionNonce()
        let generated2 = ZDRAgentActivityAttributes.makeSessionNonce()
        #expect(generated1.count == 12)
        #expect(generated2.count == 12)
        #expect(generated1 != generated2)
        #expect(ZDRAgentActivityAttributes(sessionNonce: "AABBCC112233").sessionNonce == "aabbcc112233")
        let replacedNonce = ZDRAgentActivityAttributes(sessionNonce: "alice@secret.com").sessionNonce
        #expect(replacedNonce.count == 12)
        #expect(!replacedNonce.contains("alice"))

        // Active task count floor
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let clampedState = ZDRAgentActivityAttributes.ContentState(
            phase: .runningTools,
            targetLabel: "My Private Mac",
            statusVerb: "Running rm -rf /",
            startedAt: now,
            completedAt: nil,
            route: .session,
            activeTaskCount: 0
        )
        #expect(clampedState.targetLabel == "ZDR Cloud")
        #expect(clampedState.statusVerb == "Running tools")
        #expect(clampedState.activeTaskCount == 1)

        // Codable round-trip re-enforces sanitization even on crafted JSON payloads
        let craftedJSON = """
        {
          "phase": "thinking",
          "targetLabel": "ceo-macbook.corp.local",
          "statusVerb": "Bearer sk-live-9999999999",
          "startedAt": 1750000000,
          "completedAt": null,
          "route": "session",
          "activeTaskCount": -4
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decodedState = try decoder.decode(
            ZDRAgentActivityAttributes.ContentState.self,
            from: Data(craftedJSON.utf8)
        )
        #expect(decodedState.targetLabel == "ZDR Cloud")
        #expect(decodedState.statusVerb == "Thinking")
        #expect(decodedState.activeTaskCount == 1)

        let craftedAttrJSON = """
        {"sessionNonce": "user@company.com/secret"}
        """
        let decodedAttr = try JSONDecoder().decode(
            ZDRAgentActivityAttributes.self,
            from: Data(craftedAttrJSON.utf8)
        )
        #expect(decodedAttr.sessionNonce.count == 12)
        #expect(!decodedAttr.sessionNonce.contains("company"))

        let validAttr = ZDRAgentActivityAttributes(sessionNonce: "0123456789ab")
        let encodedAttr = try JSONEncoder().encode(validAttr)
        let decodedValidAttr = try JSONDecoder().decode(ZDRAgentActivityAttributes.self, from: encodedAttr)
        #expect(decodedValidAttr == validAttr)
    }

    @Test("ZDRLiveActivitySnapshotBuilder enforces zero-permanence invariant, priority order, and dual task counts")
    func snapshotBuilderPrioritiesAndZeroPermanence() {
        let t0 = Date(timeIntervalSince1970: 1_750_001_000)

        // 0. Idle -> MUST return nil (zero-permanence invariant!)
        #expect(ZDRLiveActivitySnapshotBuilder.buildContentState(from: ZDRLiveActivityInput(), startedAt: t0) == nil)
        // Stale tool/text flags when not generating and no approval/image/hosted work -> MUST still return nil!
        #expect(
            ZDRLiveActivitySnapshotBuilder.buildContentState(
                from: ZDRLiveActivityInput(
                    isGenerating: false,
                    hasActiveToolCalls: true,
                    hasLiveStreamingText: true,
                    activeStatusVerb: "Running tools"
                ),
                startedAt: t0
            ) == nil
        )

        // 1. Primary approval beats hosted approval, image gen, tools, streaming, thinking, hosted work
        let p1 = ZDRLiveActivitySnapshotBuilder.buildContentState(
            from: ZDRLiveActivityInput(
                isGenerating: true,
                hasGeneratingImage: true,
                hasActiveToolCalls: true,
                hasLiveStreamingText: true,
                activeStatusVerb: "Running rm -rf /",
                activeTargetCategory: .pairedComputer,
                hasPendingApproval: true,
                isHostedAgentStreaming: true,
                isHostedAgentProvisioning: true,
                hasHostedAgentPendingApproval: true
            ),
            startedAt: t0
        )
        #expect(p1?.phase == .waitingApproval)
        #expect(p1?.targetLabel == "Paired computer")
        #expect(p1?.statusVerb == "Approval needed")
        #expect(p1?.route == .approval)
        #expect(p1?.activeTaskCount == 2)

        // 2. Hosted approval beats image gen, tools, streaming, thinking, hosted working
        let p2 = ZDRLiveActivitySnapshotBuilder.buildContentState(
            from: ZDRLiveActivityInput(
                isGenerating: true,
                hasGeneratingImage: true,
                hasActiveToolCalls: true,
                hasLiveStreamingText: true,
                activeTargetCategory: .cloudSandbox,
                hasPendingApproval: false,
                isHostedAgentStreaming: true,
                hasHostedAgentPendingApproval: true
            ),
            startedAt: t0
        )
        #expect(p2?.phase == .waitingApproval)
        #expect(p2?.targetLabel == "Hosted agent")
        #expect(p2?.statusVerb == "Approval needed")
        #expect(p2?.route == .hostedAgent)
        #expect(p2?.activeTaskCount == 2)

        // 3. Generating image beats tools, streaming, thinking, hosted working
        let p3 = ZDRLiveActivitySnapshotBuilder.buildContentState(
            from: ZDRLiveActivityInput(
                isGenerating: true,
                hasGeneratingImage: true,
                hasActiveToolCalls: true,
                hasLiveStreamingText: true,
                activeTargetCategory: .pairedComputer,
                isHostedAgentProvisioning: true
            ),
            startedAt: t0
        )
        #expect(p3?.phase == .generatingImage)
        #expect(p3?.targetLabel == "ZDR Cloud")
        #expect(p3?.statusVerb == "Creating picture")
        #expect(p3?.route == .session)
        #expect(p3?.activeTaskCount == 2)

        // 4. Running tools beats streaming, thinking, hosted working; ignores stale "Thinking" verb & redacts paths
        let p4SafeVerb = ZDRLiveActivitySnapshotBuilder.buildContentState(
            from: ZDRLiveActivityInput(
                isGenerating: true,
                hasActiveToolCalls: true,
                hasLiveStreamingText: true,
                activeStatusVerb: "Searching web",
                activeTargetCategory: .cloudSandbox
            ),
            startedAt: t0
        )
        #expect(p4SafeVerb?.phase == .runningTools)
        #expect(p4SafeVerb?.targetLabel == "Cloud sandbox")
        #expect(p4SafeVerb?.statusVerb == "Searching web")
        #expect(p4SafeVerb?.route == .session)
        #expect(p4SafeVerb?.activeTaskCount == 1)

        let p4StaleThinking = ZDRLiveActivitySnapshotBuilder.buildContentState(
            from: ZDRLiveActivityInput(
                isGenerating: true,
                hasActiveToolCalls: true,
                activeStatusVerb: "Thinking",
                activeTargetCategory: .pairedComputer
            ),
            startedAt: t0
        )
        #expect(p4StaleThinking?.phase == .runningTools)
        #expect(p4StaleThinking?.statusVerb == "Running tools")

        // 5. Live streaming text beats thinking & hosted working
        let p5 = ZDRLiveActivitySnapshotBuilder.buildContentState(
            from: ZDRLiveActivityInput(
                isGenerating: true,
                hasLiveStreamingText: true,
                activeStatusVerb: "Thinking",
                activeTargetCategory: .zdrCloud,
                isHostedAgentStreaming: true
            ),
            startedAt: t0
        )
        #expect(p5?.phase == .streaming)
        #expect(p5?.targetLabel == "ZDR Cloud")
        #expect(p5?.statusVerb == "Writing reply")
        #expect(p5?.route == .session)
        #expect(p5?.activeTaskCount == 2)

        // 6. Generating (thinking) with sandbox startup verb
        let p6 = ZDRLiveActivitySnapshotBuilder.buildContentState(
            from: ZDRLiveActivityInput(
                isGenerating: true,
                activeStatusVerb: "Starting sandbox...",
                activeTargetCategory: .cloudSandbox
            ),
            startedAt: t0
        )
        #expect(p6?.phase == .thinking)
        #expect(p6?.targetLabel == "Cloud sandbox")
        #expect(p6?.statusVerb == "Starting sandbox")
        #expect(p6?.route == .session)
        #expect(p6?.activeTaskCount == 1)

        // 7a. Hosted agent provisioning
        let p7Provisioning = ZDRLiveActivitySnapshotBuilder.buildContentState(
            from: ZDRLiveActivityInput(isHostedAgentProvisioning: true),
            startedAt: t0
        )
        #expect(p7Provisioning?.phase == .agentWorking)
        #expect(p7Provisioning?.targetLabel == "Hosted agent")
        #expect(p7Provisioning?.statusVerb == "Starting agent")
        #expect(p7Provisioning?.route == .hostedAgent)
        #expect(p7Provisioning?.activeTaskCount == 1)

        // 7b. Hosted agent streaming
        let p7Streaming = ZDRLiveActivitySnapshotBuilder.buildContentState(
            from: ZDRLiveActivityInput(isHostedAgentStreaming: true),
            startedAt: t0
        )
        #expect(p7Streaming?.phase == .agentWorking)
        #expect(p7Streaming?.targetLabel == "Hosted agent")
        #expect(p7Streaming?.statusVerb == "Agent working")
        #expect(p7Streaming?.route == .hostedAgent)
        #expect(p7Streaming?.activeTaskCount == 1)
    }

    @Test("ZDRLiveActivityController full background lifecycle, deduplication, and terminal completion dismissal")
    @MainActor
    func controllerFullBackgroundLifecycleAndDeduplication() async {
        let t0 = Date(timeIntervalSince1970: 1_750_010_000)
        let clock = B18LiveActivityClock(t0)
        let driver = MockZDRLiveActivityDriver()
        let controller = ZDRLiveActivityController(
            driver: driver,
            nowProvider: { clock.now() },
            completionDisplaySeconds: 4.0,
            staleIntervalSeconds: 900.0
        )

        // 1. Background while idle -> NEVER starts an activity, clears any stale OS activity immediately
        await controller.handleEnterBackground(activeState: nil)
        #expect(driver.starts.isEmpty)
        #expect(driver.ends.count == 1)
        #expect(driver.ends[0] == .init(activityID: nil, finalState: nil, dismissal: .immediate))
        #expect(controller.activeActivityID == nil)
        #expect(controller.lastPublishedState == nil)
        #expect(controller.activeWorkStartedAt == nil)

        // 2. Background while thinking -> starts once with opaque 12-char nonce & staleDate = t0 + 900
        let thinkingState = ZDRAgentActivityAttributes.ContentState(
            phase: .thinking,
            targetLabel: "Cloud sandbox",
            statusVerb: "Thinking",
            startedAt: t0,
            route: .session
        )
        await controller.handleEnterBackground(activeState: thinkingState)
        #expect(driver.starts.count == 1)
        #expect(driver.starts[0].attributes.sessionNonce.count == 12)
        #expect(driver.starts[0].state == thinkingState)
        #expect(driver.starts[0].staleDate == t0.addingTimeInterval(900.0))
        #expect(controller.activeActivityID == "mock-activity-1")
        #expect(controller.activeWorkStartedAt == t0)
        #expect(controller.lastPublishedState == thinkingState)

        // 3. Duplicate background update (even with newer input startedAt!) is deduplicated cleanly
        clock.advance(by: 5.0)
        let duplicateThinking = ZDRAgentActivityAttributes.ContentState(
            phase: .thinking,
            targetLabel: "Cloud sandbox",
            statusVerb: "Thinking",
            startedAt: clock.now(),
            route: .session
        )
        await controller.handleBackgroundUpdate(activeState: duplicateThinking)
        #expect(driver.updates.isEmpty)
        #expect(controller.activeWorkStartedAt == t0)

        // 4. Transition thinking -> runningTools -> streaming preserves original startedAt = t0
        clock.advance(by: 5.0) // t0 + 10
        let toolsState = ZDRAgentActivityAttributes.ContentState(
            phase: .runningTools,
            targetLabel: "Cloud sandbox",
            statusVerb: "Running tests",
            startedAt: clock.now(),
            route: .session
        )
        await controller.handleBackgroundUpdate(activeState: toolsState)
        #expect(driver.updates.count == 1)
        #expect(driver.updates[0].activityID == "mock-activity-1")
        #expect(driver.updates[0].state.phase == .runningTools)
        #expect(driver.updates[0].state.statusVerb == "Running tests")
        #expect(driver.updates[0].state.startedAt == t0)
        #expect(driver.updates[0].staleDate == t0.addingTimeInterval(910.0))

        clock.advance(by: 6.0) // t0 + 16
        let streamingState = ZDRAgentActivityAttributes.ContentState(
            phase: .streaming,
            targetLabel: "Cloud sandbox",
            statusVerb: "Writing reply",
            startedAt: clock.now(),
            route: .session
        )
        await controller.handleBackgroundUpdate(activeState: streamingState)
        #expect(driver.updates.count == 2)
        #expect(driver.updates[1].state.phase == .streaming)
        #expect(driver.updates[1].state.startedAt == t0)

        // 5. Completes while backgrounded -> ends with terminal .completed ("Ready") + .after(now + 4s)
        clock.advance(by: 4.0) // t0 + 20
        let completedAt = clock.now()
        await controller.handleBackgroundUpdate(activeState: nil, terminalPhase: .completed)
        #expect(driver.ends.count == 2)
        let completionEnd = driver.ends[1]
        #expect(completionEnd.activityID == "mock-activity-1")
        #expect(completionEnd.dismissal == .after(completedAt.addingTimeInterval(4.0)))
        #expect(completionEnd.finalState?.phase == .completed)
        #expect(completionEnd.finalState?.targetLabel == "Cloud sandbox")
        #expect(completionEnd.finalState?.statusVerb == "Ready")
        #expect(completionEnd.finalState?.startedAt == t0)
        #expect(completionEnd.finalState?.completedAt == completedAt)
        #expect(completionEnd.finalState?.route == .session)
        #expect(completionEnd.finalState?.activeTaskCount == 1)
        #expect(controller.activeActivityID == nil)
        #expect(controller.lastPublishedState == nil)
        #expect(controller.activeWorkStartedAt == nil)

        // 6. Idle background update when no activity is active -> clean no-op
        await controller.handleBackgroundUpdate(activeState: nil, terminalPhase: .completed)
        #expect(driver.ends.count == 2)
    }

    @Test("ZDRLiveActivityController handles foreground return, failure/non-terminal endings, opt-out, burn, and driver errors")
    @MainActor
    func controllerForegroundOptOutBurnAndErrorBranches() async {
        let t0 = Date(timeIntervalSince1970: 1_750_020_000)
        let clock = B18LiveActivityClock(t0)
        let driver = MockZDRLiveActivityDriver()
        let controller = ZDRLiveActivityController(
            driver: driver,
            nowProvider: { clock.now() }
        )

        let state = ZDRAgentActivityAttributes.ContentState(
            phase: .agentWorking,
            targetLabel: "Hosted agent",
            statusVerb: "Agent working",
            startedAt: t0,
            route: .hostedAgent
        )

        // Kick off directly via handleBackgroundUpdate when activeActivityID == nil
        await controller.handleBackgroundUpdate(activeState: state)
        #expect(driver.starts.count == 1)
        #expect(controller.activeActivityID == "mock-activity-1")

        // Terminal .failed dismissal -> "Needs attention" + .after(+4s)
        clock.advance(by: 12.0)
        let failedAt = clock.now()
        await controller.handleBackgroundUpdate(activeState: nil, terminalPhase: .failed)
        #expect(driver.ends.count == 1)
        #expect(driver.ends[0].finalState?.phase == .failed)
        #expect(driver.ends[0].finalState?.statusVerb == "Needs attention")
        #expect(driver.ends[0].dismissal == .after(failedAt.addingTimeInterval(4.0)))

        // Start again and finish with nil / non-terminal terminalPhase -> immediate dismissal with nil finalState
        await controller.handleEnterBackground(activeState: state)
        #expect(controller.activeActivityID == "mock-activity-2")
        await controller.handleBackgroundUpdate(activeState: nil, terminalPhase: .thinking)
        #expect(driver.ends.count == 2)
        #expect(driver.ends[1] == .init(activityID: "mock-activity-2", finalState: nil, dismissal: .immediate))

        // Foreground return -> always ends ALL activities immediately
        await controller.handleEnterBackground(activeState: state)
        #expect(controller.activeActivityID == "mock-activity-3")
        await controller.handleEnterForeground()
        #expect(driver.ends.count == 3)
        #expect(driver.ends[2] == .init(activityID: nil, finalState: nil, dismissal: .immediate))
        #expect(controller.activeActivityID == nil)
        #expect(controller.lastPublishedState == nil)
        #expect(controller.activeWorkStartedAt == nil)

        // Disabling isEnabled = false while active -> clears immediately & ends via driver, refuses new starts
        await controller.handleEnterBackground(activeState: state)
        #expect(controller.activeActivityID == "mock-activity-4")
        controller.isEnabled = false
        #expect(controller.activeActivityID == nil)
        #expect(controller.lastPublishedState == nil)
        #expect(controller.activeWorkStartedAt == nil)
        await controller.flushPendingDisableCleanup()
        #expect(driver.ends.count == 4)
        #expect(driver.ends[3] == .init(activityID: nil, finalState: nil, dismissal: .immediate))

        // While disabled, both handleEnterBackground and handleBackgroundUpdate refuse to start
        let startsBeforeDisabled = driver.starts.count
        await controller.handleEnterBackground(activeState: state)
        await controller.handleBackgroundUpdate(activeState: state)
        #expect(driver.starts.count == startsBeforeDisabled)
        #expect(driver.ends.count == 6)

        // Re-enable -> starts again and Burn All wipes immediately
        controller.isEnabled = true
        await controller.handleEnterBackground(activeState: state)
        #expect(controller.activeActivityID == "mock-activity-5")
        await controller.endAllImmediatelyForBurn()
        #expect(driver.ends.last == .init(activityID: nil, finalState: nil, dismissal: .immediate))
        #expect(controller.activeActivityID == nil)
        #expect(controller.lastPublishedState == nil)
        #expect(controller.activeWorkStartedAt == nil)

        // System ActivityKit disabled in iOS Settings -> never calls start
        driver.setAreActivitiesEnabled(false)
        let startsBeforeSystemOff = driver.starts.count
        await controller.handleEnterBackground(activeState: state)
        #expect(driver.starts.count == startsBeforeSystemOff)
        #expect(controller.activeActivityID == nil)

        // Driver start throws -> catches gracefully without leaving stale state
        driver.setAreActivitiesEnabled(true)
        driver.setStartError(B18LiveActivityTestError.activityLimitReached)
        await controller.handleEnterBackground(activeState: state)
        #expect(controller.activeActivityID == nil)
        #expect(controller.lastPublishedState == nil)
        #expect(controller.activeWorkStartedAt == nil)
    }

    @Test("SystemZDRLiveActivityDriver and dismissal policy bridging behave safely on Simulator")
    func systemDriverSafeBridge() async {
        let driver = SystemZDRLiveActivityDriver()
        let now = Date(timeIntervalSince1970: 1_750_030_000)
        _ = driver.areActivitiesEnabled

        let state = ZDRAgentActivityAttributes.ContentState(
            phase: .thinking,
            targetLabel: "ZDR Cloud",
            statusVerb: "Thinking",
            startedAt: now,
            route: .session
        )

        // In XCTest runner without an app host Live Activity entitlement, start throws cleanly
        let startedID = try? driver.start(
            attributes: ZDRAgentActivityAttributes(),
            state: state,
            staleDate: now.addingTimeInterval(600)
        )
        await driver.update(
            activityID: startedID ?? "nonexistent-sim-id",
            state: state,
            staleDate: now.addingTimeInterval(600)
        )
        await driver.end(activityID: "nonexistent-sim-id", finalState: nil, dismissal: .immediate)
        await driver.end(activityID: nil, finalState: state, dismissal: .after(now.addingTimeInterval(4)))
        await driver.end(activityID: nil, finalState: nil, dismissal: .defaultPolicy)
    }

    @Test("HarnessCoordinator persists liveActivitiesEnabled defaulting to true when absent")
    @MainActor
    func coordinatorLiveActivitiesPreferencePersistence() {
        let (defaults, suite) = makeIsolatedUserDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        // Key absent -> defaults to true
        #expect(defaults.object(forKey: "sh.zdr.liveActivitiesEnabled") == nil)
        let coord1 = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults
        )
        #expect(coord1.liveActivitiesEnabled == true)

        // Toggle off -> persisted under exact PrefKey "sh.zdr.liveActivitiesEnabled"
        coord1.liveActivitiesEnabled = false
        #expect(defaults.object(forKey: "sh.zdr.liveActivitiesEnabled") != nil)
        #expect(defaults.bool(forKey: "sh.zdr.liveActivitiesEnabled") == false)

        // Reload in fresh coordinator -> restores false
        let coord2 = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults
        )
        #expect(coord2.liveActivitiesEnabled == false)

        // Toggle back on -> restores true
        coord2.liveActivitiesEnabled = true
        let coord3 = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults
        )
        #expect(coord3.liveActivitiesEnabled == true)
    }

    @Test("HarnessCoordinator.currentLiveActivityContentState maps live states without spawning HostedAgentStore")
    @MainActor
    func coordinatorCurrentLiveActivityContentState() async {
        let (defaults, suite) = makeIsolatedUserDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let t0 = Date(timeIntervalSince1970: 1_750_040_000)
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            nowProvider: { t0 }
        )

        // 1. Idle -> nil AND hostedAgentStoreStorage remains nil (never lazily spawned!)
        #expect(coord.hostedAgentStoreStorage == nil)
        #expect(coord.currentLiveActivityContentState() == nil)
        #expect(coord.hostedAgentStoreStorage == nil)

        // 2. Cloud thinking
        coord.activeTarget = .zdrCloud
        coord.isGenerating = true
        coord.activeStatusVerb = "Thinking"
        let cloudThinking = coord.currentLiveActivityContentState(startedAt: t0)
        #expect(cloudThinking?.phase == .thinking)
        #expect(cloudThinking?.targetLabel == "ZDR Cloud")
        #expect(cloudThinking?.statusVerb == "Thinking")
        #expect(cloudThinking?.route == .session)
        #expect(cloudThinking?.startedAt == t0)

        // 3. Cloud streaming draft text
        coord.streamingDraft.begin(messageID: "m-stream")
        coord.streamingDraft.appendText("Partial private reply text that must never appear")
        let cloudStreaming = coord.currentLiveActivityContentState()
        #expect(cloudStreaming?.phase == .streaming)
        #expect(cloudStreaming?.targetLabel == "ZDR Cloud")
        #expect(cloudStreaming?.statusVerb == "Writing reply")
        #expect(cloudStreaming?.startedAt == t0)
        coord.streamingDraft.reset()

        // 4. Cloud sandbox running tools -> generic "Cloud sandbox" label (never sandbox name!) & safe verb
        coord.activeTarget = .cloudSandbox(id: "sb-secret-1", name: "Secret Prod Payroll Sandbox")
        coord.messages = [
            ChatMessage(
                id: "m-tools",
                role: .assistant,
                text: "",
                toolCalls: [
                    ToolCallItem(
                        id: "tc-1",
                        name: "read",
                        title: "Reading /Users/alice/.env",
                        summary: "Running",
                        isRunning: true
                    )
                ]
            )
        ]
        coord.activeStatusVerb = "Reading /Users/alice/.env"
        let sandboxTools = coord.currentLiveActivityContentState()
        #expect(sandboxTools?.phase == .runningTools)
        #expect(sandboxTools?.targetLabel == "Cloud sandbox")
        #expect(sandboxTools?.statusVerb == "Running tools")
        #expect(sandboxTools?.route == .session)

        // 5. Image generation overrides tools & maps to "ZDR Cloud"
        coord.messages = [
            ChatMessage(
                id: "m-img",
                role: .assistant,
                text: "",
                generatedImages: [
                    GeneratedImageItem(
                        prompt: "A secret private family portrait",
                        isGenerating: true
                    )
                ]
            )
        ]
        let imageState = coord.currentLiveActivityContentState()
        #expect(imageState?.phase == .generatingImage)
        #expect(imageState?.targetLabel == "ZDR Cloud")
        #expect(imageState?.statusVerb == "Creating picture")
        #expect(imageState?.route == .session)

        // 6. Paired computer & loopback map to "Paired computer"; non-expired approval wins, expired is ignored
        coord.messages = []
        coord.isGenerating = false
        coord.activeStatusVerb = nil
        coord.activeTarget = .pairedHarness(id: "harness-alice-mbp")
        coord.pendingApproval = makeApprovalChallenge(expiresAt: t0.addingTimeInterval(120))
        let pairedApproval = coord.currentLiveActivityContentState()
        #expect(pairedApproval?.phase == .waitingApproval)
        #expect(pairedApproval?.targetLabel == "Paired computer")
        #expect(pairedApproval?.statusVerb == "Approval needed")
        #expect(pairedApproval?.route == .approval)

        coord.activeTarget = .loopback(port: 8765, token: "secret-token")
        let loopbackApproval = coord.currentLiveActivityContentState()
        #expect(loopbackApproval?.targetLabel == "Paired computer")

        // Expired approval when otherwise idle -> returns nil!
        coord.pendingApproval = makeApprovalChallenge(expiresAt: t0.addingTimeInterval(-1))
        #expect(coord.currentLiveActivityContentState() == nil)
        coord.pendingApproval = nil

        // Still never lazily spawned HostedAgentStore
        #expect(coord.hostedAgentStoreStorage == nil)

        // 7. Hosted agent states (provisioning, pending approval, streaming + dual activeTaskCount == 2)
        let fakeHostedTransport = B18StreamingHostedAgentTransport()
        let hostedStore = HostedAgentStore(
            transport: fakeHostedTransport,
            notifier: NoOpHostedAgentNotifier()
        )
        coord.hostedAgentStoreStorage = hostedStore

        // 7a. Hosted agent provisioning
        hostedStore.applyQAPreviewState(
            agent: HostedAgent(id: "ag-1", name: "Private Ops Bot", state: .starting, conversationID: "conv-b18-live"),
            approvals: []
        )
        let hostedStarting = coord.currentLiveActivityContentState()
        #expect(hostedStarting?.phase == .agentWorking)
        #expect(hostedStarting?.targetLabel == "Hosted agent")
        #expect(hostedStarting?.statusVerb == "Starting agent")
        #expect(hostedStarting?.route == .hostedAgent)
        #expect(hostedStarting?.activeTaskCount == 1)

        // 7b. Hosted agent pending approval
        hostedStore.applyQAPreviewState(
            agent: HostedAgent(id: "ag-1", name: "Private Ops Bot", state: .ready, conversationID: "conv-b18-live"),
            approvals: [
                HostedAgentApproval(
                    id: "ap-1",
                    tool: "shell",
                    summary: "Run private deploy script",
                    command: "deploy --secret=123",
                    state: .pending
                )
            ]
        )
        let hostedApproval = coord.currentLiveActivityContentState()
        #expect(hostedApproval?.phase == .waitingApproval)
        #expect(hostedApproval?.targetLabel == "Hosted agent")
        #expect(hostedApproval?.statusVerb == "Approval needed")
        #expect(hostedApproval?.route == .hostedAgent)

        // 7c. Hosted agent streaming (and simultaneous main cloud turn -> activeTaskCount == 2)
        hostedStore.applyQAPreviewState(
            agent: HostedAgent(id: "ag-1", name: "Private Ops Bot", state: .ready, conversationID: "conv-b18-live"),
            approvals: []
        )
        hostedStore.draft = "Check server health"
        let sendTask = Task {
            await hostedStore.send()
        }

        // Wait briefly for HostedAgentStore.performTurn to enter isStreaming = true
        for _ in 0..<50 where !hostedStore.isStreaming {
            await Task.yield()
        }
        #expect(hostedStore.isStreaming == true)

        let hostedStreamingOnly = coord.currentLiveActivityContentState()
        #expect(hostedStreamingOnly?.phase == .agentWorking)
        #expect(hostedStreamingOnly?.targetLabel == "Hosted agent")
        #expect(hostedStreamingOnly?.statusVerb == "Agent working")
        #expect(hostedStreamingOnly?.route == .hostedAgent)
        #expect(hostedStreamingOnly?.activeTaskCount == 1)

        coord.activeTarget = .zdrCloud
        coord.isGenerating = true
        coord.activeStatusVerb = "Thinking"
        let dualActive = coord.currentLiveActivityContentState()
        #expect(dualActive?.phase == .thinking)
        #expect(dualActive?.targetLabel == "ZDR Cloud")
        #expect(dualActive?.activeTaskCount == 2)

        fakeHostedTransport.finishStream()
        await hostedStore.stopTurn()
        await sendTask.value
    }
}
