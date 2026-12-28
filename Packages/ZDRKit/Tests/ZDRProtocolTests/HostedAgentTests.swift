import Foundation
import os
import Testing
import UserNotifications
import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Fixtures

private let homeJSON = """
{
  "agent": {
    "id": "ag-1",
    "name": "Atlas",
    "purpose": "Keep the iOS repo green",
    "state": "ready",
    "billing_suspended": false,
    "kind": "hermes",
    "conversation_id": "conv-1",
    "created_at": "2026-12-01T09:00:00Z",
    "health": "healthy",
    "last_checked_at": "2026-12-09T09:00:00Z",
    "last_rebuild": {"reason": "image_update", "at": "2026-12-08T12:00:00Z"}
  },
  "product": {"fee_eur": "0.00", "allowance_tokens": 2000000, "period": "month", "model": "glm-5.3"},
  "kinds": [{"id": "hermes", "name": "Hosted agent", "summary": "Managed cloud agent", "available": true}],
  "default_kind": "hermes"
}
"""

private let messagesJSON = """
[
  {
    "id": "m1",
    "seq": 1,
    "turn_id": "t1",
    "branch_root": "",
    "role": "user",
    "parts": [{"type": "text", "text": "Run the tests"}],
    "model": "glm-5.3",
    "price_nano": 0,
    "state": "done",
    "created_at": "2026-12-09T09:01:00Z"
  },
  {
    "id": "m2",
    "seq": 2,
    "turn_id": "t1",
    "branch_root": "",
    "role": "assistant",
    "parts": [{"type": "text", "text": "Running them now."}, {"type": "image", "url": "https://zdr.sh/img.png"}],
    "model": "glm-5.3",
    "price_nano": 12,
    "state": "done",
    "created_at": "2026-12-09T09:01:02Z"
  }
]
"""

private let runsJSON = """
{"runs": [{"id": "run-1", "turn_id": "t1", "started_at": "2026-12-09T09:01:00Z", "finished_at": null,
  "state": "running", "input_tokens": 10, "output_tokens": 4, "tool_calls": 2,
  "tool_capabilities": ["shell"], "workspace_commit": ""}], "next_before": null}
"""

private let transitionsJSON = """
{"events": [{"at": "2026-12-09T09:00:00Z", "state": "ready", "reason": "resumed", "health": "healthy"}]}
"""

private let approvalJSON = """
{"approval": {"id": "ap-1", "run_id": "run-1", "call_id": "call-1", "tool": "shell", "effect": "network",
  "summary": "Fetch the release notes", "command": "curl https://zdr.sh", "target": "zdr.sh",
  "state": "approved", "created_at": "2026-12-09T09:02:00Z", "expires_at": "2026-12-09T09:10:00Z", "decided_at": null}}
"""

// MARK: - URLProtocol stub

final class HostedAgentStub: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status: Int
        var headers: [String: String]
        var chunks: [Data]
        var chunkDelayNanoseconds: UInt64 = 0
        var error: Error?

        init(status: Int, headers: [String: String], body: Data) {
            self.status = status
            self.headers = headers
            self.chunks = body.isEmpty ? [] : [body]
            self.chunkDelayNanoseconds = 0
            self.error = nil
        }

        init(status: Int, headers: [String: String], chunks: [Data], chunkDelayNanoseconds: UInt64 = 0) {
            self.status = status
            self.headers = headers
            self.chunks = chunks
            self.chunkDelayNanoseconds = chunkDelayNanoseconds
            self.error = nil
        }

        init(error: Error) {
            self.status = 0
            self.headers = [:]
            self.chunks = []
            self.chunkDelayNanoseconds = 0
            self.error = error
        }
    }

    nonisolated(unsafe) static var route: (@Sendable (URLRequest) -> Reply)?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    private static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request)
        let handler = Self.route
        Self.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        let reply = handler(request)
        if let error = reply.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: reply.status,
            httpVersion: "HTTP/1.1",
            headerFields: reply.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if reply.chunkDelayNanoseconds > 0 && reply.chunks.count > 1 {
            let chunks = reply.chunks
            let delay = Double(reply.chunkDelayNanoseconds) / 1_000_000_000.0
            for (index, chunk) in chunks.enumerated() {
                DispatchQueue.global().asyncAfter(deadline: .now() + delay * Double(index)) { [weak self] in
                    guard let self else { return }
                    if !chunk.isEmpty {
                        self.client?.urlProtocol(self, didLoad: chunk)
                    }
                    if index == chunks.count - 1 {
                        self.client?.urlProtocolDidFinishLoading(self)
                    }
                }
            }
        } else {
            for chunk in reply.chunks where !chunk.isEmpty {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    static func reset() {
        lock.lock()
        requests = []
        route = nil
        lock.unlock()
    }

    static func recorded() -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }
}

// MARK: - Harness helpers

private func makeStubSession(cookieStorage: HTTPCookieStorage? = nil) -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [HostedAgentStub.self]
    configuration.httpCookieStorage = cookieStorage
    configuration.httpShouldSetCookies = cookieStorage != nil
    return URLSession(
        configuration: configuration,
        delegate: ZDRRedirectBlockingDelegate(),
        delegateQueue: nil
    )
}

private func makeTransport(
    origin: String = "https://zdr.sh",
    accountID: String = "00000000-0000-0000-0000-000000000001",
    apiKey: String = "zdr_test_key",
    cookieStorage: HTTPCookieStorage? = nil,
    allowLoopbackForTesting: Bool = false
) throws -> HostedAgentHTTPTransport {
    try HostedAgentHTTPTransport(
        apiOrigin: URL(string: origin)!,
        accountID: accountID,
        apiKey: apiKey,
        session: makeStubSession(cookieStorage: cookieStorage),
        allowLoopbackForTesting: allowLoopbackForTesting
    )
}

private func home() throws -> HostedAgentHome {
    try JSONDecoder().decode(HostedAgentHome.self, from: Data(homeJSON.utf8))
}

private final class CountingKeychainStorage: KeychainStorage, @unchecked Sendable {
    private let inner = InMemoryKeychainStorage()
    private let lock = NSLock()
    private var _loadCount = 0

    var loadCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _loadCount
    }

    func resetLoadCount() {
        lock.lock()
        _loadCount = 0
        lock.unlock()
    }

    func save(_ data: Data, service: String, account: String) throws {
        try inner.save(data, service: service, account: account)
    }

    func load(service: String, account: String) throws -> Data? {
        lock.lock()
        _loadCount += 1
        lock.unlock()
        return try inner.load(service: service, account: account)
    }

    func delete(service: String, account: String) throws {
        try inner.delete(service: service, account: account)
    }

    func deleteAll(service: String) throws {
        try inner.deleteAll(service: service)
    }

    func listAccounts(service: String) throws -> [String] {
        try inner.listAccounts(service: service)
    }
}

private final class HostedAgentMockBiometricGate: BiometricAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var shouldApprove: Bool
    private var shouldThrow: Bool
    private(set) var reasons: [String] = []

    init(shouldApprove: Bool, shouldThrow: Bool = false) {
        self.shouldApprove = shouldApprove
        self.shouldThrow = shouldThrow
    }

    func confirmHighRiskApproval(reason: String) async throws -> Bool {
        let (approve, throwErr) = lock.withLock { () -> (Bool, Bool) in
            reasons.append(reason)
            return (shouldApprove, shouldThrow)
        }
        if throwErr {
            throw NSError(domain: "HostedAgentBiometricTest", code: 1)
        }
        return approve
    }

    var callCount: Int {
        lock.withLock { reasons.count }
    }
}

// MARK: - Hosted agent test suite (serialized to prevent MainActor / memory contention with parallel suites)

@Suite("Hosted agent", .serialized)
struct HostedAgentAllTests {

@Suite("Hosted agent wire contract", .serialized)
struct HostedAgentWireTests {
    @Test("The home view decodes the console's agent, rebuild, product, and defaults")
    func homeDecodesAndRoundTrips() throws {
        let decoded = try JSONDecoder().decode(HostedAgentHome.self, from: Data(homeJSON.utf8))
        #expect(decoded.agent?.id == "ag-1")
        #expect(decoded.agent?.state == .ready)
        #expect(decoded.agent?.health == .healthy)
        #expect(decoded.agent?.lastRebuild?.reason == "image_update")
        #expect(decoded.product.model == "glm-5.3")
        #expect(decoded.defaultKind == "hermes")
        #expect(decoded.kinds.first?.available == true)

        let encoded = try JSONEncoder().encode(decoded)
        let roundTripped = try JSONDecoder().decode(HostedAgentHome.self, from: encoded)
        #expect(roundTripped == decoded)

        // Minimal / empty payloads fall back to safe defaults
        let emptyHome = try JSONDecoder().decode(HostedAgentHome.self, from: Data("{}".utf8))
        #expect(emptyHome.agent == nil)
        #expect(emptyHome.product.feeEUR == "0.00")
        #expect(emptyHome.kinds.isEmpty)
        #expect(emptyHome.defaultKind == "")

        let emptyProduct = try JSONDecoder().decode(HostedAgentProduct.self, from: Data("{}".utf8))
        #expect(emptyProduct.feeEUR == "0.00")
        #expect(emptyProduct.period.isEmpty)
        #expect(emptyProduct.model.isEmpty)

        let emptyAgent = try JSONDecoder().decode(HostedAgent.self, from: Data("{}".utf8))
        #expect(emptyAgent.id.isEmpty)
        #expect(emptyAgent.name == "Your agent")
        #expect(emptyAgent.state == .unknown)
        #expect(emptyAgent.health == .unknown)
        #expect(emptyAgent.billingSuspended == false)

        let manualRebuild = HostedAgentRebuild(reason: "manual", at: "2026-12-09T09:00:00Z")
        #expect(manualRebuild.reason == "manual")
    }

    @Test("Lifecycle words, health, runs, transitions, risk, and approvals cover every case")
    func enumsAndSecondaryModels() throws {
        let wirePairs: [(String, HostedAgentState)] = [
            ("starting", .starting), ("requested", .starting), ("provisioning", .starting), ("enrolling", .starting),
            ("ready", .ready), ("active", .ready),
            ("checking", .checking), ("quarantined", .checking),
            ("rebuilding", .rebuilding), ("recreating", .rebuilding),
            ("paused", .paused), ("suspended", .paused),
            ("ending", .ending), ("disposing", .ending),
            ("needs_attention", .needsAttention), ("failed", .needsAttention),
            ("teleporting", .unknown),
        ]
        for (wire, expected) in wirePairs {
            #expect(HostedAgentState(wire: wire) == expected)
        }
        for state in HostedAgentState.allCases {
            #expect(!state.displayName.isEmpty)
            let encoded = try JSONEncoder().encode(state)
            let decoded = try JSONDecoder().decode(HostedAgentState.self, from: encoded)
            #expect(decoded == state)
            #expect(state.isAcceptingTurns == (state == .ready))
        }
        #expect(HostedAgentState.ready.wireValue == "ready")
        #expect(HostedAgentState.needsAttention.wireValue == "needs_attention")
        #expect(HostedAgentState.paused.wireValue == "paused")

        for raw in ["healthy", "not_answering", "unchecked", "bogus"] {
            let health = try JSONDecoder().decode(HostedAgentHealth.self, from: Data("\"\(raw)\"".utf8))
            #expect(!health.displayName.isEmpty)
        }
        #expect(HostedAgentHealth.healthy.displayName == "Healthy")
        #expect(HostedAgentHealth.notAnswering.displayName == "Not answering")
        #expect(HostedAgentHealth.unchecked.displayName == "Not checked recently")
        #expect(HostedAgentHealth.unknown.displayName == "Unknown")

        // Runs and run states
        for (raw, expected, terminal) in [
            ("running", HostedAgentRunState.running, false),
            ("ok", .ok, true),
            ("failed", .failed, true),
            ("stopped", .stopped, true),
            ("weird", .unknown, false),
        ] {
            let state = try JSONDecoder().decode(HostedAgentRunState.self, from: Data("\"\(raw)\"".utf8))
            #expect(state == expected)
            #expect(state.isTerminal == terminal)
            #expect(!state.displayName.isEmpty)
        }
        let emptyRun = try JSONDecoder().decode(HostedAgentRun.self, from: Data("{}".utf8))
        #expect(emptyRun.state == .unknown)
        #expect(emptyRun.toolCalls == 0)
        let explicitRun = HostedAgentRun(id: "r1", state: .ok, error: "none", workspaceCommit: "abc")
        #expect(explicitRun.id == "r1")
        let runList = HostedAgentRunList(runs: [explicitRun], nextBefore: "cursor-1")
        #expect(runList.nextBefore == "cursor-1")

        // Transitions
        let transition = HostedAgentTransition(at: "2026-12-09T09:00:00Z", state: "ready", reason: nil, health: "healthy")
        #expect(transition.id == "2026-12-09T09:00:00Z-ready-")
        let transitionList = HostedAgentTransitionList(events: [transition])
        #expect(transitionList.events.count == 1)

        // Risk & Approvals
        #expect(HostedAgentRisk(effect: "read") == .safe)
        #expect(HostedAgentRisk(effect: "write") == .medium)
        #expect(HostedAgentRisk(effect: "network") == .high)
        #expect(HostedAgentRisk(effect: "credentials") == .high)
        #expect(HostedAgentRisk(effect: "other") == .unknown)
        #expect(HostedAgentRisk.critical.minimumHoldMilliseconds == 1400)
        #expect(HostedAgentRisk.high.minimumHoldMilliseconds == 900)
        #expect(HostedAgentRisk.medium.minimumHoldMilliseconds == 0)
        #expect(HostedAgentRisk.critical.isHighRisk)
        #expect(HostedAgentRisk.high.isHighRisk)
        #expect(!HostedAgentRisk.medium.isHighRisk)

        let decodedRiskByEffect = try JSONDecoder().decode(HostedAgentRisk.self, from: Data("\"network\"".utf8))
        #expect(decodedRiskByEffect == .high)
        let decodedRiskDirect = try JSONDecoder().decode(HostedAgentRisk.self, from: Data("\"critical\"".utf8))
        #expect(decodedRiskDirect == .critical)

        for raw in ["pending", "approved", "denied", "expired", "failed", "other"] {
            _ = try JSONDecoder().decode(HostedAgentApprovalState.self, from: Data("\"\(raw)\"".utf8))
        }
        for decision in HostedAgentApprovalDecision.allCases {
            #expect(!decision.displayName.isEmpty)
        }

        // Approval decoding: approval_id fallback, zero time instant, encode round-trip
        let fallbackApprovalJSON = """
        {"approval_id":"ap-9","effect":"credentials","expires_at":"0001-01-01T00:00:00Z"}
        """
        let fallbackApproval = try JSONDecoder().decode(HostedAgentApproval.self, from: Data(fallbackApprovalJSON.utf8))
        #expect(fallbackApproval.id == "ap-9")
        #expect(fallbackApproval.risk == .high)
        #expect(fallbackApproval.minimumHoldMilliseconds == 900)
        #expect(fallbackApproval.expiresAt == nil)
        #expect(fallbackApproval.state == .unknown)

        let nonStringInstantJSON = """
        {"id":"ap-10","effect":"read","expires_at":12345,"state":"pending"}
        """
        let nonStringApproval = try JSONDecoder().decode(HostedAgentApproval.self, from: Data(nonStringInstantJSON.utf8))
        #expect(nonStringApproval.expiresAt == nil)
        let encodedApproval = try JSONEncoder().encode(nonStringApproval)
        let decodedApproval = try JSONDecoder().decode(HostedAgentApproval.self, from: encodedApproval)
        #expect(decodedApproval == nonStringApproval)
    }

    @Test("Conversation messages decode gateway parts AND round-trip Codable without dropping text")
    func historyMappingAndRoundTrip() throws {
        let messages = try JSONDecoder().decode([HostedAgentMessage].self, from: Data(messagesJSON.utf8))
        #expect(messages.count == 2)
        #expect(messages[0].role == .user)
        #expect(messages[0].text == "Run the tests")
        #expect(messages[1].role == .assistant)
        #expect(messages[1].text == "Running them now.")
        #expect(messages[1].sequence == 2)

        // Codable round-trip must preserve text (encode writes "text", init(from:) falls back to "text")
        let encoded = try JSONEncoder().encode(messages)
        let roundTripped = try JSONDecoder().decode([HostedAgentMessage].self, from: encoded)
        #expect(roundTripped == messages)
        #expect(roundTripped[0].text == "Run the tests")
        #expect(roundTripped[1].text == "Running them now.")

        // All message states and roles
        let variantsJSON = """
        [
          {"id":"m3","seq":3,"turn_id":"t1","role":"assistant","parts":[{"type":"text","text":"old"}],"state":"superseded"},
          {"id":"m4","seq":4,"role":"system_other","text":"plain fallback","state":"streaming"},
          {"id":"m5","seq":5,"role":"notice","text":"err","state":"error"},
          {"id":"m6","seq":6,"role":"user","text":"ok","state":"unknown_state"}
        ]
        """
        let variants = try JSONDecoder().decode([HostedAgentMessage].self, from: Data(variantsJSON.utf8))
        #expect(variants[0].state == .superseded)
        #expect(variants[1].role == .notice)
        #expect(variants[1].text == "plain fallback")
        #expect(variants[1].state == .streaming)
        #expect(variants[2].state == .failed)
        #expect(variants[3].state == .completed)

        for raw in ["streaming", "completed", "failed", "superseded", "weird"] {
            _ = try JSONDecoder().decode(HostedAgentMessageState.self, from: Data("\"\(raw)\"".utf8))
        }

        let page = HostedAgentMessagePage(messages: messages, hasMore: true)
        #expect(page.lastSequence == 2)
        #expect(HostedAgentMessagePage(messages: [], hasMore: false).lastSequence == nil)
    }

    @Test("SSE framing handles CRLF, comments, multi-line data, unknown fields, EOF finish, and 4 MiB ceiling")
    func sseFraming() {
        var parser = HostedAgentSSEFrameParser()
        #expect(parser.ingest(line: ": keepalive\r") == nil)
        #expect(parser.ingest(line: "no-colon-line") == nil)
        #expect(parser.ingest(line: "id: 123") == nil)
        #expect(parser.ingest(line: "event: message.delta\r") == nil)
        #expect(parser.ingest(line: #"data: {"choices":[{"index":0,"delta":{"content":"Hel"}}]}"#) == nil)
        let frame = parser.ingest(line: "")
        #expect(frame?.event == "message.delta")
        #expect(frame?.data == #"{"choices":[{"index":0,"delta":{"content":"Hel"}}]}"#)
        #expect(parser.ingest(line: "") == nil)

        // Split across two data lines and terminated by finish() (no trailing blank line)
        var split = HostedAgentSSEFrameParser()
        _ = split.ingest(line: "data:line1")
        _ = split.ingest(line: "data: line2")
        let joined = split.finish()
        #expect(joined?.data == "line1\nline2")

        // Oversized frame (> maxFrameBytes) resets safely without unbounded buffering
        var oversized = HostedAgentSSEFrameParser()
        let bigChunk = String(repeating: "a", count: HostedAgentSSEFrameParser.maxFrameBytes + 1)
        #expect(oversized.ingest(line: "data: \(bigChunk)") == nil)
        #expect(oversized.ingest(line: "") == nil)
    }

    @Test("The turn decoder reads every platform frame type and handles malformed payloads")
    func turnFrames() throws {
        #expect(HostedAgentTurnFrameDecoder.event(for: HostedAgentSSEFrame(data: "   ")) == nil)
        #expect(HostedAgentTurnFrameDecoder.event(for: HostedAgentSSEFrame(data: "not-json")) == .unsupported(type: "unreadable"))
        #expect(HostedAgentTurnFrameDecoder.event(for: HostedAgentSSEFrame(data: "[1,2,3]")) == .unsupported(type: "unreadable"))
        #expect(HostedAgentTurnFrameDecoder.event(for: HostedAgentSSEFrame(data: "[DONE]")) == .done)

        let delta = HostedAgentSSEFrame(data: #"{"choices":[{"index":0,"delta":{"content":"Hel"}}]}"#)
        #expect(HostedAgentTurnFrameDecoder.event(for: delta) == .text("Hel"))

        let reasoning = HostedAgentSSEFrame(data: #"{"choices":[{"index":0,"delta":{"reasoning_content":"think"}}]}"#)
        #expect(HostedAgentTurnFrameDecoder.event(for: reasoning) == .reasoning("think"))

        let reasoningAlt = HostedAgentSSEFrame(data: #"{"choices":[{"index":0,"delta":{"reasoning":"alt"}}]}"#)
        #expect(HostedAgentTurnFrameDecoder.event(for: reasoningAlt) == .reasoning("alt"))

        #expect(HostedAgentTurnFrameDecoder.event(for: HostedAgentSSEFrame(data: #"{"choices":[{"index":0,"delta":{}}]}"#)) == nil)
        #expect(HostedAgentTurnFrameDecoder.event(for: HostedAgentSSEFrame(data: #"{"choices":[{"index":0}]}"#)) == nil)
        #expect(HostedAgentTurnFrameDecoder.event(for: HostedAgentSSEFrame(data: #"{}"#)) == nil)

        let usageOnly = HostedAgentSSEFrame(data: #"{"choices":[],"usage":{"prompt_tokens":10,"completion_tokens":3}}"#)
        #expect(HostedAgentTurnFrameDecoder.event(for: usageOnly) == .usage(HostedAgentTokenUsage(promptTokens: 10, completionTokens: 3)))

        let notice = HostedAgentSSEFrame(data: #"{"type":"notice","code":"quota","message":"Watch out"}"#)
        #expect(HostedAgentTurnFrameDecoder.event(for: notice) == .notice(code: "quota", message: "Watch out"))

        let unknownType = HostedAgentSSEFrame(data: #"{"type":"future_frame"}"#)
        #expect(HostedAgentTurnFrameDecoder.event(for: unknownType) == .unsupported(type: "future_frame"))

        let settled = HostedAgentSSEFrame(data: #"{"type":"settled","request_id":"req-1","price_eur":"0.00","price_nano":0,"model":"glm-5.3"}"#)
        #expect(HostedAgentTurnFrameDecoder.event(for: settled) == .settlement(HostedAgentSettlement(requestID: "req-1", priceEUR: "0.00", model: "glm-5.3")))

        // Approval frame (valid + zero expires_at + missing approval_id + missing event payload)
        let approvalFrame = HostedAgentSSEFrame(
            event: "agent_event",
            data: """
            {"type":"agent_event","event_type":"approval_required","run_id":"run-1","event":{
              "approval_id":"ap-1","call_id":"call-1","tool":"shell","effect":"network",
              "summary":"Fetch the release notes","command":"curl https://zdr.sh",
              "target":"zdr.sh","expires_at":"0001-01-01T00:00:00Z","state":"pending"}}
            """
        )
        guard case .approval(let decoded)? = HostedAgentTurnFrameDecoder.event(for: approvalFrame) else {
            Issue.record("Expected an approval")
            return
        }
        #expect(decoded.id == "ap-1")
        #expect(decoded.expiresAt == nil)
        #expect(decoded.risk.isHighRisk)

        let timedApprovalFrame = HostedAgentSSEFrame(
            event: "agent_event",
            data: """
            {"type":"agent_event","event_type":"approval_required","run_id":"run-1","event":{
              "approval_id":"ap-2","tool":"shell","effect":"network",
              "summary":"Timed","expires_at":"2026-12-09T09:10:00Z","state":"pending"}}
            """
        )
        guard case .approval(let timed)? = HostedAgentTurnFrameDecoder.event(for: timedApprovalFrame) else {
            Issue.record("Expected timed approval")
            return
        }
        #expect(timed.expiresAt == "2026-12-09T09:10:00Z")

        let missingApprovalID = HostedAgentSSEFrame(
            data: #"{"type":"agent_event","event_type":"approval_required","run_id":"run-1","event":{"tool":"shell"}}"#
        )
        #expect(HostedAgentTurnFrameDecoder.event(for: missingApprovalID) == .unsupported(type: "approval_required"))

        let missingEventPayload = HostedAgentSSEFrame(
            data: #"{"type":"agent_event","event_type":"tool_call"}"#
        )
        #expect(HostedAgentTurnFrameDecoder.event(for: missingEventPayload) == .unsupported(type: "tool_call"))

        let emptyAgentEvent = HostedAgentSSEFrame(data: #"{"type":"agent_event"}"#)
        #expect(HostedAgentTurnFrameDecoder.event(for: emptyAgentEvent) == nil)

        let toolOutput = HostedAgentSSEFrame(
            event: "tool_output",
            data: #"{"type":"agent_event","run_id":"run-1","event":{"tool":"shell","call_id":"call-1","subject":"tests","output":"ok"}}"#
        )
        guard case .tool(let toolEvent)? = HostedAgentTurnFrameDecoder.event(for: toolOutput) else {
            Issue.record("Expected a tool event")
            return
        }
        #expect(toolEvent.kind == .toolOutput)
        #expect(toolEvent.message == "ok")

        let interrupted = HostedAgentSSEFrame(data: #"{"error":{"code":"agent_interrupted","message":"Your agent stopped."}}"#)
        // The gateway normalizes a stopped run (run.stopped, or zdrAgent's
        // run.failed code=stopped) to error.code=agent_interrupted. It is a
        // stopped turn, never a generic failure.
        #expect(HostedAgentTurnFrameDecoder.event(for: interrupted) == .stopped)

        let unavailable = HostedAgentSSEFrame(data: #"{"error":{"code":"agent_unavailable","message":"Your agent could not answer."}}"#)
        #expect(HostedAgentTurnFrameDecoder.event(for: unavailable) == .failure(
            code: "agent_unavailable",
            message: "Your agent could not answer."
        ))
    }

    @Test("zdrAgent run frames: tools-only run.started, deltas, reasoning, tool events, cached usage and stopped")
    func zdrAgentRunFrames() throws {
        // zdrAgent's handshake advertises the tool contract and shell/file, and
        // omits the approvals contract entirely: it never pauses a turn.
        let startedFrame = HostedAgentSSEFrame(
            event: "run.started",
            data: #"{"run_id":"run-z1","conversation_id":"conv-z1","model":"glm-5.3","started_at":"2026-12-18T01:00:00.000Z","capabilities":{"contract":"agentkit.tools.v1","tools":["shell","file"],"version":"0.1.0"}}"#
        )
        guard case .started(let started)? = HostedAgentTurnFrameDecoder.event(for: startedFrame) else {
            Issue.record("Expected run.started")
            return
        }
        #expect(started.runID == "run-z1")
        #expect(started.conversationID == "conv-z1")
        #expect(started.model == "glm-5.3")
        #expect(started.capabilities.contract == "agentkit.tools.v1")
        #expect(started.capabilities.tools == ["shell", "file"])
        #expect(started.capabilities.version == "0.1.0")
        #expect(started.capabilities.approvals == nil)
        #expect(started.capabilities.advertisesApprovals == false)

        // The same handshake wrapped as agent_event, for a relay that
        // normalizes raw run frames.
        let wrappedStart = HostedAgentSSEFrame(
            data: #"{"type":"agent_event","event_type":"run.started","run_id":"run-z2","event":{"run_id":"run-z2","conversation_id":"conv-z2","model":"glm-5.3","capabilities":{"contract":"agentkit.tools.v1","tools":["shell","file"]}}}"#
        )
        guard case .started(let wrapped)? = HostedAgentTurnFrameDecoder.event(for: wrappedStart) else {
            Issue.record("Expected wrapped run.started")
            return
        }
        #expect(wrapped.runID == "run-z2")
        #expect(wrapped.capabilities.tools == ["shell", "file"])
        #expect(wrapped.capabilities.advertisesApprovals == false)

        // Raw zdrAgent delta/reasoning frames and the existing chat-chunk shape.
        #expect(HostedAgentTurnFrameDecoder.event(
            for: HostedAgentSSEFrame(event: "delta", data: #"{"text":"Hel"}"#)
        ) == .text("Hel"))
        #expect(HostedAgentTurnFrameDecoder.event(
            for: HostedAgentSSEFrame(event: "reasoning", data: #"{"text":"think"}"#)
        ) == .reasoning("think"))
        #expect(HostedAgentTurnFrameDecoder.event(
            for: HostedAgentSSEFrame(data: #"{"type":"delta","text":"lo"}"#)
        ) == .text("lo"))
        #expect(HostedAgentTurnFrameDecoder.event(
            for: HostedAgentSSEFrame(data: #"{"choices":[{"index":0,"delta":{"reasoning_content":"plan"}}]}"#)
        ) == .reasoning("plan"))

        let toolCall = HostedAgentSSEFrame(
            event: "tool_call",
            data: #"{"run_id":"run-z1","call_id":"call-1","tool":"shell","subject":"ls -la","args":{"command":"ls -la"}}"#
        )
        guard case .tool(let call)? = HostedAgentTurnFrameDecoder.event(for: toolCall) else {
            Issue.record("Expected tool_call")
            return
        }
        #expect(call.kind == .toolCall)
        #expect(call.rawType == "tool_call")
        #expect(call.runID == "run-z1")
        #expect(call.tool == "shell")
        #expect(call.callID == "call-1")
        #expect(call.subject == "ls -la")

        let toolOutput = HostedAgentSSEFrame(
            event: "tool_output",
            data: #"{"run_id":"run-z1","call_id":"call-1","tool":"shell","subject":"ls -la","output":"README.md"}"#
        )
        guard case .tool(let output)? = HostedAgentTurnFrameDecoder.event(for: toolOutput) else {
            Issue.record("Expected tool_output")
            return
        }
        #expect(output.kind == .toolOutput)
        #expect(output.message == "README.md")

        let fileChange = HostedAgentSSEFrame(
            event: "file_change",
            data: #"{"run_id":"run-z1","call_id":"call-1","tool":"file","paths":["README.md"]}"#
        )
        guard case .tool(let changed)? = HostedAgentTurnFrameDecoder.event(for: fileChange) else {
            Issue.record("Expected file_change")
            return
        }
        #expect(changed.kind == .fileChange)
        #expect(changed.subject == "README.md")

        // zdrAgent's run.completed usage carries cached_tokens at the top.
        let completed = HostedAgentSSEFrame(
            event: "run.completed",
            data: #"{"run_id":"run-z1","conversation_id":"conv-z1","usage":{"prompt_tokens":120,"completion_tokens":30,"total_tokens":150,"cached_tokens":80},"tool_calls":2}"#
        )
        #expect(HostedAgentTurnFrameDecoder.event(for: completed) == .usage(
            HostedAgentTokenUsage(promptTokens: 120, completionTokens: 30, cachedTokens: 80)
        ))

        // The OpenAI-shaped usage tail may nest cached tokens under details.
        let cachedUsage = HostedAgentSSEFrame(
            data: #"{"choices":[],"usage":{"prompt_tokens":120,"completion_tokens":30,"prompt_tokens_details":{"cached_tokens":64}}}"#
        )
        #expect(HostedAgentTurnFrameDecoder.event(for: cachedUsage) == .usage(
            HostedAgentTokenUsage(promptTokens: 120, completionTokens: 30, cachedTokens: 64)
        ))

        // A caller stop is a stopped run, never a generic failure.
        #expect(HostedAgentTurnFrameDecoder.event(
            for: HostedAgentSSEFrame(
                event: "run.failed",
                data: #"{"run_id":"run-z1","code":"stopped","message":"the caller stopped the run"}"#
            )
        ) == .stopped)
        #expect(HostedAgentTurnFrameDecoder.event(
            for: HostedAgentSSEFrame(data: #"{"type":"run.failed","code":"stopped","message":"stopped"}"#)
        ) == .stopped)
        #expect(HostedAgentTurnFrameDecoder.event(
            for: HostedAgentSSEFrame(data: #"{"error":{"code":"stopped","message":"Your agent stopped."}}"#)
        ) == .stopped)
        #expect(HostedAgentTurnFrameDecoder.event(
            for: HostedAgentSSEFrame(event: "run.stopped", data: #"{"run_id":"run-z1"}"#)
        ) == .stopped)
        #expect(HostedAgentTurnFrameDecoder.event(
            for: HostedAgentSSEFrame(
                data: #"{"type":"agent_event","event_type":"run.failed","run_id":"run-z1","event":{"run_id":"run-z1","code":"stopped","message":"stopped"}}"#
            )
        ) == .stopped)

        // Other run.failed codes remain failures with their own code/message.
        #expect(HostedAgentTurnFrameDecoder.event(
            for: HostedAgentSSEFrame(
                event: "run.failed",
                data: #"{"run_id":"run-z1","code":"timeout","message":"the turn exceeded 5 minutes"}"#
            )
        ) == .failure(code: "timeout", message: "the turn exceeded 5 minutes"))
    }

    @Test("Home kind capabilities drive approvals; settings decode and patch round-trip")
    func homeKindsAndSettings() throws {
        let zdrHomeJSON = """
        {
          "product": {"fee_eur": "0.00", "period": "month", "model": "glm-5.3"},
          "kinds": [
            {"id": "hermes", "name": "Hermes", "summary": "Legacy", "available": true,
             "capabilities": ["agentkit.tools.v1", "agentkit.approvals.v1"]},
            {"id": "zdr-agent", "name": "zdrAgent", "summary": "Autonomous", "available": true,
             "capabilities": ["agentkit.tools.v1", "shell", "file"]}
          ],
          "default_kind": "zdr-agent"
        }
        """
        let zdrHome = try JSONDecoder().decode(HostedAgentHome.self, from: Data(zdrHomeJSON.utf8))
        #expect(zdrHome.defaultKind == "zdr-agent")
        let zdrKind = try #require(zdrHome.kinds.first(where: { $0.id == "zdr-agent" }))
        #expect(zdrKind.capabilities == ["agentkit.tools.v1", "shell", "file"])
        #expect(zdrKind.advertisesTools == true)
        #expect(zdrKind.advertisesApprovals == false)
        let hermesKind = try #require(zdrHome.kinds.first(where: { $0.id == "hermes" }))
        #expect(hermesKind.advertisesApprovals == true)

        // A missing default_kind falls back to the first startable kind, never
        // to a hard-coded runtime.
        let fallbackJSON = #"{"product":{"model":"glm-5.3"},"kinds":[{"id":"hermes","name":"Hermes","available":false},{"id":"zdr-agent","name":"zdrAgent","available":true}]}"#
        let fallback = try JSONDecoder().decode(HostedAgentHome.self, from: Data(fallbackJSON.utf8))
        #expect(fallback.defaultKind == "zdr-agent")

        // An empty payload invents neither a kind nor a default.
        let emptyHome = try JSONDecoder().decode(HostedAgentHome.self, from: Data("{}".utf8))
        #expect(emptyHome.defaultKind == "")
        let emptyAgent = try JSONDecoder().decode(HostedAgent.self, from: Data("{}".utf8))
        #expect(emptyAgent.kind == "")
        let emptyProduct = try JSONDecoder().decode(HostedAgentProduct.self, from: Data("{}".utf8))
        #expect(emptyProduct.model == "")

        let settingsJSON = """
        {
          "channels": {},
          "applies": "next_rebuild",
          "model": {
            "value": "glm-5.3", "default": "glm-5.3", "in_effect": "glm-5.3",
            "options": [{"id": "glm-5.3", "name": "GLM 5.3"}, {"id": "kimi-k2", "name": "Kimi K2"}],
            "applies_at": "immediate"
          },
          "runtime": {"kind": "zdr-agent", "name": "zdrAgent", "changeable": false,
                      "reason": "The runtime is fixed for this agent."},
          "external_effects": {"value": "allow", "default": "allow",
                               "options": ["ask", "allow", "deny"], "applies_at": "next_turn"},
          "instructions": "Be brief.",
          "reasoning_effort": "high",
          "box_size": "m",
          "keep_awake": true,
          "vault_id": "vault-1"
        }
        """
        let settings = try JSONDecoder().decode(HostedAgentSettings.self, from: Data(settingsJSON.utf8))
        #expect(settings.model.value == "glm-5.3")
        #expect(settings.model.defaultValue == "glm-5.3")
        #expect(settings.model.inEffect == "glm-5.3")
        #expect(settings.model.options.map(\.id) == ["glm-5.3", "kimi-k2"])
        #expect(settings.model.appliesAt == "immediate")
        #expect(settings.runtime.kind == "zdr-agent")
        #expect(settings.runtime.name == "zdrAgent")
        #expect(settings.runtime.changeable == false)
        #expect(settings.externalEffects.effectiveValue == "allow")
        #expect(settings.externalEffects.options == ["ask", "allow", "deny"])
        #expect(settings.externalEffects.appliesAt == "next_turn")
        #expect(settings.instructions == "Be brief.")
        #expect(settings.reasoningEffort == "high")
        #expect(settings.boxSize == "m")
        #expect(settings.keepAwake == true)
        #expect(settings.vaultID == "vault-1")
        #expect(settings.applies == "next_rebuild")

        // A deployment that omits optional fields still gets the allow default
        // and the default box, not an invented policy.
        let minimal = try JSONDecoder().decode(HostedAgentSettings.self, from: Data("{}".utf8))
        #expect(minimal.externalEffects.defaultValue == "allow")
        #expect(minimal.externalEffects.effectiveValue == "allow")
        #expect(minimal.boxSize == "micro")
        #expect(minimal.keepAwake == true)
        #expect(minimal.vaultID == nil)

        let patch = HostedAgentSettingsPatch(
            model: "kimi-k2",
            externalEffects: "allow",
            instructions: "Be brief.",
            reasoningEffort: "high",
            boxSize: "m",
            keepAwake: true,
            vaultID: "vault-1"
        )
        let patchObject = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(patch)) as? [String: Any]
        )
        #expect(patchObject["model"] as? String == "kimi-k2")
        #expect(patchObject["external_effects"] as? String == "allow")
        #expect(patchObject["instructions"] as? String == "Be brief.")
        #expect(patchObject["reasoning_effort"] as? String == "high")
        #expect(patchObject["box_size"] as? String == "m")
        #expect(patchObject["keep_awake"] as? Bool == true)
        #expect(patchObject["vault_id"] as? String == "vault-1")
        #expect(patchObject.count == 7)

        // Clearing the vault is an explicit null, distinct from omitting it.
        let clear = HostedAgentSettingsPatch(clearVaultID: true)
        let clearObject = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(clear)) as? [String: Any]
        )
        #expect(clearObject["vault_id"] is NSNull)
        #expect(clearObject.count == 1)
        #expect(HostedAgentSettingsPatch().isEmpty)
        #expect(!patch.isEmpty)
    }

    @Test("Connection state properties, error descriptions, Guideline 3.1.1 compliance, and retryability")
    func connectionStatesAndErrors() {
        let states: [HostedAgentConnectionState] = [
            .signedOut, .idle, .connecting, .ready, .streaming,
            .reconnecting(attempt: 2, retryInSeconds: 4), .offline, .failed("boom", "req-1")
        ]
        for state in states {
            #expect(!state.displayName.isEmpty)
            #expect(!state.symbolName.isEmpty)
            #expect(state.isConnected == (state == .ready || state == .streaming))
        }

        // Guideline 3.1.1: paymentRequired must never mention external top-up or billing URLs
        let paymentErr = HostedAgentError(kind: .paymentRequired, status: 402, requestID: "req-402")
        #expect(paymentErr.errorDescription == "No usage credit remaining on this account. (request req-402)")
        #expect(paymentErr.errorDescription?.lowercased().contains("top up") == false)
        #expect(paymentErr.errorDescription?.lowercased().contains("zdr.sh") == false)
        #expect(paymentErr.errorDescription?.lowercased().contains("billing") == false)
        #expect(paymentErr.isRetryable == false)

        // Fix for .notSignedIn retry hang: must NOT be retryable!
        #expect(HostedAgentError(kind: .notSignedIn).isRetryable == false)
        #expect(HostedAgentError(kind: .forbidden).isRetryable == false)
        #expect(HostedAgentError(kind: .notFound).isRetryable == false)
        #expect(HostedAgentError(kind: .conflict).isRetryable == false)
        #expect(HostedAgentError(kind: .gone).isRetryable == false)
        #expect(HostedAgentError(kind: .invalidResponse).isRetryable == false)
        #expect(HostedAgentError(kind: .turn).isRetryable == false)

        // Retryable kinds
        #expect(HostedAgentError(kind: .offline).isRetryable == true)
        #expect(HostedAgentError(kind: .serverUnavailable).isRetryable == true)
        #expect(HostedAgentError(kind: .rateLimited).isRetryable == true)
        #expect(HostedAgentError(kind: .streamClosed).isRetryable == true)

        // All error descriptions
        let errors: [HostedAgentError] = [
            .init(kind: .notSignedIn),
            .init(kind: .forbidden, code: "stepup_required"),
            .init(kind: .forbidden, code: "csrf"),
            .init(kind: .forbidden, code: "account_suspended"),
            .init(kind: .forbidden, code: "redirect_blocked"),
            .init(kind: .forbidden, code: "other"),
            .init(kind: .notFound),
            .init(kind: .conflict, detail: "Custom conflict"),
            .init(kind: .conflict),
            .init(kind: .gone),
            .init(kind: .paymentRequired),
            .init(kind: .rateLimited),
            .init(kind: .serverUnavailable),
            .init(kind: .offline),
            .init(kind: .invalidResponse),
            .init(kind: .streamClosed),
            .init(kind: .turn, detail: "Interrupted"),
            .init(kind: .turn),
            .init(kind: .unsupported, detail: "This agent does not support settings."),
        ]
        for err in errors {
            #expect(err.errorDescription?.isEmpty == false)
        }
    }

    @Test("HostedAgentDateParsing parses fractional and standard RFC3339 safely across concurrent tasks")
    func dateParsing() async {
        #expect(HostedAgentDateParsing.parse("2026-12-09T09:00:00Z") != nil)
        #expect(HostedAgentDateParsing.parse("2026-12-09T09:00:00.123456Z") != nil)
        #expect(HostedAgentDateParsing.parse(" 2026-12-09T09:00:00+02:00 ") != nil)
        #expect(HostedAgentDateParsing.parse("2026-12-09T09:00:00.500-05:00") != nil)
        #expect(HostedAgentDateParsing.parse("") == nil)
        #expect(HostedAgentDateParsing.parse("   ") == nil)
        #expect(HostedAgentDateParsing.parse("0001-01-01T00:00:00Z") == nil)
        #expect(HostedAgentDateParsing.parse("not-a-date") == nil)

        await withTaskGroup(of: Bool.self) { group in
            for i in 0..<24 {
                group.addTask {
                    let raw = (i % 2 == 0) ? "2026-12-09T09:00:00.123456Z" : "2026-12-09T09:00:00Z"
                    return HostedAgentDateParsing.parse(raw) != nil
                }
            }
            for await parsed in group {
                #expect(parsed)
            }
        }
    }
}

// MARK: - HTTP transport security & routes

@Suite("Hosted agent HTTP routes", .serialized)
struct HostedAgentHTTPTests {
    @Test("Origin validation rejects plaintext http:// in production and allows loopback only when opted in")
    func originValidationAndHardenedSession() throws {
        #expect(throws: ZDRTransportError.insecureTransportBlocked) {
            _ = try HostedAgentHTTPTransport(
                apiOrigin: URL(string: "http://zdr.sh")!,
                accountID: "",
                apiKey: ""
            )
        }
        #expect(throws: ZDRTransportError.insecureTransportBlocked) {
            _ = try HostedAgentHTTPTransport(
                apiOrigin: URL(string: "http://127.0.0.1:8080")!,
                accountID: "",
                apiKey: "",
                allowLoopbackForTesting: false
            )
        }
        let loopback = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "http://127.0.0.1:8080")!,
            accountID: "",
            apiKey: "",
            allowLoopbackForTesting: true
        )
        #expect(loopback.apiOrigin.absoluteString == "http://127.0.0.1:8080")

        // Owned hardened session checks
        let owned = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "https://zdr.sh")!,
            accountID: "",
            apiKey: ""
        )
        let config = owned.sessionConfigurationForTesting
        #expect(config.tlsMinimumSupportedProtocolVersion == .TLSv13)
        #expect(config.urlCache == nil)
        #expect(config.requestCachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
        #expect(config.httpShouldSetCookies == false)
        #expect(config.httpCookieStorage == nil)
        #expect(owned.hasRedirectBlockingDelegateForTesting == true)
    }

    @Test("Every route uses the real contract, escapes path traversal characters, and supports all lifecycle verbs")
    func contractSurfaceAndPathEscaping() async throws {
        HostedAgentStub.reset()
        HostedAgentStub.route = { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/sub/api/agents"):
                return .init(status: 200, headers: [:], body: Data(homeJSON.utf8))
            case ("POST", "/sub/api/agents"):
                return .init(status: 200, headers: [:], body: Data(homeJSON.utf8))
            case ("PATCH", "/sub/api/agents/ag-1"):
                return .init(status: 200, headers: [:], body: Data(homeJSON.utf8))
            case ("POST", "/sub/api/agents/ag-1/conversation"):
                return .init(status: 200, headers: [:], body: Data(#"{"conversation_id":"conv-1"}"#.utf8))
            case ("GET", "/sub/api/chat/conversations/conv-1/messages"):
                return .init(status: 200, headers: ["X-Has-More": "true"], body: Data(messagesJSON.utf8))
            case ("GET", "/sub/api/agents/ag-1/runs"):
                return .init(status: 200, headers: [:], body: Data(runsJSON.utf8))
            case ("GET", "/sub/api/agents/ag-1/events"):
                return .init(status: 200, headers: [:], body: Data(transitionsJSON.utf8))
            case ("POST", "/sub/api/agents/ag-1/approvals/ap-1"):
                return .init(status: 200, headers: [:], body: Data(approvalJSON.utf8))
            case ("POST", "/sub/api/agents/ag-1/pause"):
                return .init(status: 200, headers: [:], body: Data(#"{"state":"paused"}"#.utf8))
            case ("POST", "/sub/api/agents/ag-1/resume"):
                return .init(status: 200, headers: [:], body: Data(#"{"state":"active"}"#.utf8))
            case ("POST", "/sub/api/agents/ag-1/rebuild"):
                return .init(status: 200, headers: [:], body: Data(homeJSON.utf8))
            case ("DELETE", "/sub/api/agents/ag-1"):
                return .init(status: 204, headers: [:], body: Data())
            case ("GET", "/sub/api/accounts"):
                return .init(status: 200, headers: [:], body: Data(#"[{"id":"acc-1","name":"Personal"}]"#.utf8))
            case ("POST", "/sub/api/chat/turns"):
                let sse = """
                data: {"choices":[{"index":0,"delta":{"content":"Hi"}}]}

                data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

                data: {"type":"settled","request_id":"req-1","price_eur":"0.00","price_nano":0,"model":"glm-5.3"}

                data: [DONE]

                """
                return .init(
                    status: 200,
                    headers: ["Content-Type": "text/event-stream"],
                    body: Data(sse.utf8)
                )
            default:
                return .init(status: 200, headers: [:], body: Data(homeJSON.utf8))
            }
        }

        let csrfStorage = HTTPCookieStorage()
        if let csrfCookie = HTTPCookie(properties: [
            .domain: "zdr.sh",
            .path: "/",
            .name: HostedAgentHTTPTransport.csrfCookieName,
            .value: "preloaded-csrf",
            .secure: true,
        ]) {
            csrfStorage.setCookie(csrfCookie)
        }
        let transport = try makeTransport(origin: "https://zdr.sh/sub", cookieStorage: csrfStorage)
        _ = try await transport.fetchHome()
        _ = try await transport.createAgent(name: "Atlas", purpose: "Ship builds")
        _ = try await transport.updateProfile(agentID: "ag-1", name: "Atlas 2", purpose: "Updated")
        let bound = try await transport.bindConversation(agentID: "ag-1")
        #expect(bound.conversationID == "conv-1")
        let page = try await transport.fetchMessages(conversationID: "conv-1", after: 3)
        #expect(page.messages.count == 2)
        #expect(page.hasMore == true)
        _ = try await transport.fetchRuns(agentID: "ag-1")
        _ = try await transport.fetchTransitions(agentID: "ag-1")
        _ = try await transport.decideApproval(agentID: "ag-1", approvalID: "ap-1", decision: .allow)
        _ = try await transport.decideApproval(agentID: "ag-1", approvalID: "ap-1", decision: .deny)
        _ = try await transport.decideApproval(agentID: "ag-1", approvalID: "ap-1", decision: .allowSession)
        #expect(try await transport.setPaused(agentID: "ag-1", paused: true) == .paused)
        #expect(try await transport.setPaused(agentID: "ag-1", paused: false) == .ready)
        _ = try await transport.rebuild(agentID: "ag-1", note: "refresh")
        try await transport.deleteAgent(agentID: "ag-1")
        #expect(try await transport.fetchAccountIDs() == ["acc-1"])

        // Path traversal check: "/" and "?" inside IDs MUST be percent-encoded
        _ = try await transport.rebuild(agentID: "ag-1/../admin?x=1", note: "")

        let stream = await transport.turn(
            agentID: "ag-1",
            conversationID: "conv-1",
            model: "glm-5.3",
            turnID: "turn-1",
            text: "Hello"
        )
        var events: [HostedAgentTurnEvent] = []
        for try await event in stream.events {
            events.append(event)
        }
        #expect(events.contains(.text("Hi")))
        #expect(events.contains(.finished(reason: "stop")))
        #expect(events.contains(.done))

        let requests = HostedAgentStub.recorded()
        let traversalReq = try #require(requests.first(where: { $0.url?.absoluteString.contains("%2F..%2Fadmin%3Fx=1") == true }))
        #expect(traversalReq.url?.query == nil)

        let historyReq = try #require(requests.first(where: { $0.url?.path.hasSuffix("/messages") == true }))
        #expect(historyReq.value(forHTTPHeaderField: "X-Account-Id") == "00000000-0000-0000-0000-000000000001")
        #expect(historyReq.url?.query == "after=3")

        // Verify all 3 approval decision bodies
        let approvalRequests = requests.filter { $0.url?.path.hasSuffix("/approvals/ap-1") == true }
        #expect(approvalRequests.count == 3)
        let bodies = try approvalRequests.compactMap { req -> [String: String]? in
            guard let data = Self.body(of: req) else { return nil }
            return try JSONSerialization.jsonObject(with: data) as? [String: String]
        }
        #expect(bodies[0] == ["decision": "approve", "scope": "once"])
        #expect(bodies[1] == ["decision": "deny"])
        #expect(bodies[2] == ["decision": "approve", "scope": "session"])
    }

    @Test("createAgent sends kind only when named; settings GET/PATCH routes and empty model omission")
    func kindAndSettingsRoutes() async throws {
        HostedAgentStub.reset()
        let settingsJSON = """
        {"channels":{},"applies":"next_rebuild",
         "model":{"value":"glm-5.3","default":"glm-5.3","in_effect":"glm-5.3",
                  "options":[{"id":"glm-5.3","name":"GLM 5.3"},{"id":"kimi-k2","name":"Kimi K2"}],
                  "applies_at":"immediate"},
         "runtime":{"kind":"zdr-agent","name":"zdrAgent","changeable":false,"reason":"The runtime is fixed for this agent."},
         "external_effects":{"value":"allow","default":"allow","options":["ask","allow","deny"],"applies_at":"next_turn"},
         "instructions":"Be brief.","reasoning_effort":"high","box_size":"m","keep_awake":true,"vault_id":"vault-1"}
        """
        HostedAgentStub.route = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/settings") {
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(settingsJSON.utf8))
            }
            if path == "/api/agents", request.httpMethod == "POST" {
                return .init(status: 200, headers: [:], body: Data(homeJSON.utf8))
            }
            if path == "/api/chat/turns" {
                let sse = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Hi\"}}]}\n\ndata: [DONE]\n\n"
                return .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data(sse.utf8))
            }
            return .init(status: 200, headers: [:], body: Data(homeJSON.utf8))
        }

        func bodyObject(_ request: URLRequest) throws -> [String: Any] {
            guard let body = Self.body(of: request),
                  let object = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                Issue.record("Expected a JSON object body")
                return [:]
            }
            return object
        }

        let transport = try makeTransport()

        // A named kind is sent on create; an absent/blank kind is omitted so an
        // older gateway keeps its own default.
        _ = try await transport.createAgent(name: "Atlas", purpose: "CI", kind: "zdr-agent")
        let withKind = try #require(HostedAgentStub.recorded().last)
        let withKindObject = try bodyObject(withKind)
        #expect(withKindObject["kind"] as? String == "zdr-agent")
        #expect(withKindObject["name"] as? String == "Atlas")
        #expect(withKindObject["purpose"] as? String == "CI")

        _ = try await transport.createAgent(name: "Atlas", purpose: "CI", kind: nil)
        let withoutKind = try #require(HostedAgentStub.recorded().last)
        let withoutKindObject = try bodyObject(withoutKind)
        #expect(withoutKindObject["kind"] == nil)
        #expect(withoutKindObject["name"] as? String == "Atlas")

        _ = try await transport.createAgent(name: "Atlas", purpose: "CI", kind: "   ")
        let blankKind = try #require(HostedAgentStub.recorded().last)
        let blankKindObject = try bodyObject(blankKind)
        #expect(blankKindObject["kind"] == nil)

        // The pre-kind entry point still works and sends no kind.
        _ = try await transport.createAgent(name: "Atlas", purpose: "CI")
        let legacyCreate = try #require(HostedAgentStub.recorded().last)
        let legacyObject = try bodyObject(legacyCreate)
        #expect(legacyObject["kind"] == nil)

        // GET /api/agents/{id}/settings.
        let loaded = try await transport.fetchAgentSettings(agentID: "ag-1")
        #expect(loaded.model.value == "glm-5.3")
        #expect(loaded.model.options.map(\.id) == ["glm-5.3", "kimi-k2"])
        #expect(loaded.externalEffects.effectiveValue == "allow")
        #expect(loaded.reasoningEffort == "high")
        #expect(loaded.boxSize == "m")
        #expect(loaded.vaultID == "vault-1")
        let getSettings = try #require(HostedAgentStub.recorded().last)
        #expect(getSettings.httpMethod == "GET")
        #expect(getSettings.url?.path == "/api/agents/ag-1/settings")

        // PATCH sends only the edited fields and decodes the whole answer.
        let patch = HostedAgentSettingsPatch(
            model: "kimi-k2",
            externalEffects: "allow",
            instructions: "Be brief.",
            reasoningEffort: "high",
            boxSize: "m",
            keepAwake: true,
            vaultID: "vault-1"
        )
        let updated = try await transport.updateAgentSettings(agentID: "ag-1", patch: patch)
        #expect(updated.instructions == "Be brief.")
        let patchRequest = try #require(HostedAgentStub.recorded().last)
        #expect(patchRequest.httpMethod == "PATCH")
        #expect(patchRequest.url?.path == "/api/agents/ag-1/settings")
        #expect(patchRequest.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let patchObject = try bodyObject(patchRequest)
        #expect(patchObject["model"] as? String == "kimi-k2")
        #expect(patchObject["external_effects"] as? String == "allow")
        #expect(patchObject["instructions"] as? String == "Be brief.")
        #expect(patchObject["reasoning_effort"] as? String == "high")
        #expect(patchObject["box_size"] as? String == "m")
        #expect(patchObject["keep_awake"] as? Bool == true)
        #expect(patchObject["vault_id"] as? String == "vault-1")

        // Clearing the vault is an explicit null.
        _ = try await transport.updateAgentSettings(agentID: "ag-1", patch: HostedAgentSettingsPatch(clearVaultID: true))
        let clearRequest = try #require(HostedAgentStub.recorded().last)
        let clearObject = try bodyObject(clearRequest)
        #expect(clearObject["vault_id"] is NSNull)
        #expect(clearObject.count == 1)

        // Path ids stay escaped on the settings route too.
        _ = try await transport.fetchAgentSettings(agentID: "ag-1/../admin?x=1")
        let escaped = try #require(HostedAgentStub.recorded().last)
        #expect(escaped.url?.absoluteString.contains("ag-1%2F..%2Fadmin%3Fx=1/settings") == true)

        // An empty product model is omitted from POST /api/chat/turns; a named
        // model is sent as before.
        let stream = await transport.turn(
            agentID: "ag-1",
            conversationID: "conv-1",
            model: "",
            turnID: "turn-no-model",
            text: "Hello"
        )
        for try await _ in stream.events {}
        let turnWithoutModel = try #require(HostedAgentStub.recorded().last)
        let turnWithoutModelObject = try bodyObject(turnWithoutModel)
        #expect(turnWithoutModelObject["model"] == nil)
        #expect(turnWithoutModelObject["turn_id"] as? String == "turn-no-model")

        let namedStream = await transport.turn(
            agentID: "ag-1",
            conversationID: "conv-1",
            model: "glm-5.3",
            turnID: "turn-model",
            text: "Hello"
        )
        for try await _ in namedStream.events {}
        let turnWithModel = try #require(HostedAgentStub.recorded().last)
        let turnWithModelObject = try bodyObject(turnWithModel)
        #expect(turnWithModelObject["model"] as? String == "glm-5.3")
    }

    @Test("fetchMessages attaches X-Account-Id and retries once on 400 account_required")
    func fetchMessagesAccountLookupAndRetry() async throws {
        HostedAgentStub.reset()
        nonisolated(unsafe) var accountsCallCount = 0
        nonisolated(unsafe) var messagesCallCount = 0
        HostedAgentStub.route = { request in
            let path = request.url?.path ?? ""
            if path == "/api/accounts" {
                accountsCallCount += 1
                if accountsCallCount == 1 {
                    // First initial lookup fails transiently -> cachedAccountID is nil
                    return .init(status: 503, headers: [:], body: Data())
                }
                return .init(status: 200, headers: [:], body: Data(#"[{"id":"acc-recovered"}]"#.utf8))
            }
            if path == "/api/chat/conversations/conv-1/messages" {
                messagesCallCount += 1
                if request.value(forHTTPHeaderField: "X-Account-Id") == nil {
                    return .init(
                        status: 400,
                        headers: [:],
                        body: Data(#"{"error":{"code":"account_required","message":"header required"}}"#.utf8)
                    )
                }
                return .init(
                    status: 200,
                    headers: ["X-Has-More": "true"],
                    body: Data(messagesJSON.utf8)
                )
            }
            return .init(status: 404, headers: [:], body: Data())
        }

        let transport = try makeTransport(accountID: "")
        let page = try await transport.fetchMessages(conversationID: "conv-1", after: nil)
        #expect(page.messages.count == 2)
        #expect(page.hasMore == true)
        #expect(accountsCallCount == 2)
        #expect(messagesCallCount == 2)
        let lastReq = try #require(HostedAgentStub.recorded().last)
        #expect(lastReq.value(forHTTPHeaderField: "X-Account-Id") == "acc-recovered")
    }

    @Test("GET /api/accounts returning 400 account_required NEVER recurses infinitely")
    func accounts400NoInfiniteRecursion() async throws {
        HostedAgentStub.reset()
        HostedAgentStub.route = { _ in
            .init(
                status: 400,
                headers: ["X-Request-Id": "req-acc-400"],
                body: Data(#"{"error":{"code":"account_required","message":"missing account"}}"#.utf8)
            )
        }

        let transport = try makeTransport(accountID: "")
        do {
            _ = try await transport.fetchAccountIDs()
            Issue.record("Expected 400 to throw")
        } catch let err as HostedAgentError {
            #expect(err.kind == .invalidResponse)
            #expect(err.status == 400)
            #expect(err.requestID == "req-acc-400")
        }
        #expect(HostedAgentStub.recorded().count == 1)

        // Calling fetchHome() when both /api/accounts and /api/agents return 400 also terminates cleanly
        HostedAgentStub.reset()
        HostedAgentStub.route = { _ in
            .init(
                status: 400,
                headers: [:],
                body: Data(#"{"error":{"code":"account_required","message":"missing"}}"#.utf8)
            )
        }
        let transport2 = try makeTransport(accountID: "")
        do {
            _ = try await transport2.fetchHome()
            Issue.record("Expected 400 to throw")
        } catch let err as HostedAgentError {
            #expect(err.kind == .invalidResponse)
        }
        // 1 initial /api/accounts + 1 /api/agents + 1 retry /api/accounts (returns nil) = 3 bounded requests max
        #expect(HostedAgentStub.recorded().count <= 3)
    }

    @Test("403 CSRF triggers a single retry carrying the re-issued token on both perform() and turn()")
    func csrfRetryOnPerformAndTurn() async throws {
        // 1. Standard perform() write retry
        HostedAgentStub.reset()
        nonisolated(unsafe) var pauseAttempts = 0
        HostedAgentStub.route = { request in
            pauseAttempts += 1
            if pauseAttempts == 1 {
                return .init(
                    status: 403,
                    headers: ["Set-Cookie": "__Host-rd_csrf=fresh-csrf-1; Path=/; Secure"],
                    body: Data(#"{"error":{"code":"csrf","message":"stale csrf"}}"#.utf8)
                )
            }
            return .init(status: 200, headers: [:], body: Data(#"{"state":"paused"}"#.utf8))
        }

        let transport = try makeTransport()
        let state = try await transport.setPaused(agentID: "ag-1", paused: true)
        #expect(state == .paused)
        #expect(pauseAttempts == 2)
        let retryReq = try #require(HostedAgentStub.recorded().last)
        #expect(retryReq.value(forHTTPHeaderField: "X-CSRF-Token") == "fresh-csrf-1")

        // 2. Streaming POST /api/chat/turns CSRF retry
        HostedAgentStub.reset()
        nonisolated(unsafe) var turnAttempts = 0
        HostedAgentStub.route = { request in
            turnAttempts += 1
            if turnAttempts == 1 {
                return .init(
                    status: 403,
                    headers: ["Set-Cookie": "__Host-rd_csrf=fresh-turn-csrf; Path=/; Secure"],
                    body: Data(#"{"error":{"code":"csrf","message":"stale csrf"}}"#.utf8)
                )
            }
            let sse = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Recovered\"}}]}\n\ndata: [DONE]\n\n"
            return .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data(sse.utf8))
        }

        let stream = await transport.turn(
            agentID: "ag-1",
            conversationID: "conv-1",
            model: "glm-5.3",
            turnID: "turn-csrf",
            text: "Hello"
        )
        var events: [HostedAgentTurnEvent] = []
        for try await ev in stream.events {
            events.append(ev)
        }
        #expect(turnAttempts == 2)
        #expect(events == [.text("Recovered"), .done])
        let retryTurnReq = try #require(HostedAgentStub.recorded().last)
        #expect(retryTurnReq.value(forHTTPHeaderField: "X-CSRF-Token") == "fresh-turn-csrf")
    }

    @Test("Chunked SSE handles split UTF-8 lines, oversized lines, trailing EOF frame, drops without [DONE], and account retry")
    func chunkedSSEEdgeCases() async throws {
        // 1. Multi-chunk split mid-JSON and mid-UTF-8 multibyte character ("🚀") + trailing [DONE] without final \n
        HostedAgentStub.reset()
        let fullSSE = Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Hi 🚀\"}}]}\n\ndata: [DONE]".utf8)
        let splitIndex = fullSSE.count / 2
        let chunk1 = Data(fullSSE[..<splitIndex])
        let chunk2 = Data(fullSSE[splitIndex...])

        HostedAgentStub.route = { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "text/event-stream"],
                chunks: [chunk1, chunk2],
                chunkDelayNanoseconds: 10_000_000
            )
        }
        let transport = try makeTransport()
        let stream = await transport.turn(agentID: "ag-1", conversationID: "c1", model: "m", turnID: "t1", text: "hi")
        var events: [HostedAgentTurnEvent] = []
        for try await ev in stream.events { events.append(ev) }
        #expect(events == [.text("Hi 🚀"), .done])

        // 2. Oversized line (> 4 MiB) across chunks is dropped safely while following valid frame succeeds
        HostedAgentStub.reset()
        let hugeChunkA = Data(repeating: 0x61, count: (2 << 20) + 100)
        let hugeChunkB = Data(repeating: 0x62, count: (2 << 20) + 100)
        let tail = Data("\ndata: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"After\"}}]}\n\ndata: [DONE]\n\n".utf8)
        HostedAgentStub.route = { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "text/event-stream"],
                chunks: [hugeChunkA, hugeChunkB, tail],
                chunkDelayNanoseconds: 10_000_000
            )
        }
        let stream2 = await transport.turn(agentID: "ag-1", conversationID: "c1", model: "m", turnID: "t2", text: "hi")
        var events2: [HostedAgentTurnEvent] = []
        for try await ev in stream2.events { events2.append(ev) }
        #expect(events2 == [.text("After"), .done])

        // 2b. Line crossing maxLineBytes right at newline + cancellation of an active HTTP turn stream
        HostedAgentStub.reset()
        let nearMaxA = Data(repeating: 0x63, count: (3 << 20))
        let nearMaxB = Data(repeating: 0x64, count: (1 << 20) + 100) + Data("\ndata: [DONE]\n\n".utf8)
        HostedAgentStub.route = { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "text/event-stream"],
                chunks: [nearMaxA, nearMaxB],
                chunkDelayNanoseconds: 10_000_000
            )
        }
        let stream2b = await transport.turn(agentID: "ag-1", conversationID: "c1", model: "m", turnID: "t2b", text: "hi")
        var events2b: [HostedAgentTurnEvent] = []
        for try await ev in stream2b.events { events2b.append(ev) }
        #expect(events2b == [.done])

        HostedAgentStub.reset()
        HostedAgentStub.route = { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "text/event-stream"],
                chunks: [
                    Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Start\"}}]}\n\n".utf8),
                    Data("data: [DONE]\n\n".utf8),
                ],
                chunkDelayNanoseconds: 150_000_000
            )
        }
        let cancelStream = await transport.turn(agentID: "ag-1", conversationID: "c1", model: "m", turnID: "tc", text: "hi")
        var cancelledEvents: [HostedAgentTurnEvent] = []
        for try await ev in cancelStream.events {
            cancelledEvents.append(ev)
            cancelStream.cancel()
        }
        #expect(cancelledEvents == [.text("Start")])

        // 3. Stream ending without [DONE] throws .streamClosed
        HostedAgentStub.reset()
        HostedAgentStub.route = { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "text/event-stream"],
                body: Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Partial\"}}]}\n\n".utf8)
            )
        }
        let stream3 = await transport.turn(agentID: "ag-1", conversationID: "c1", model: "m", turnID: "t3", text: "hi")
        do {
            for try await _ in stream3.events {}
            Issue.record("Expected streamClosed error")
        } catch let err as HostedAgentError {
            #expect(err.kind == .streamClosed)
        }

        // 4. Turn 400 account_required recovers by looking up account id once
        HostedAgentStub.reset()
        nonisolated(unsafe) var accountsCalls = 0
        nonisolated(unsafe) var turnCalls = 0
        HostedAgentStub.route = { req in
            if req.url?.path == "/api/accounts" {
                accountsCalls += 1
                if accountsCalls == 1 { return .init(status: 503, headers: [:], body: Data()) }
                return .init(status: 200, headers: [:], body: Data(#"[{"id":"acc-turn"}]"#.utf8))
            }
            turnCalls += 1
            if req.value(forHTTPHeaderField: "X-Account-Id") == nil {
                return .init(status: 400, headers: [:], body: Data(#"{"error":{"code":"account_required","message":"missing"}}"#.utf8))
            }
            return .init(status: 200, headers: [:], body: Data("data: [DONE]\n\n".utf8))
        }
        let dynamicTransport = try makeTransport(accountID: "")
        let stream4 = await dynamicTransport.turn(agentID: "ag-1", conversationID: "c1", model: "m", turnID: "t4", text: "hi")
        var events4: [HostedAgentTurnEvent] = []
        for try await ev in stream4.events { events4.append(ev) }
        #expect(events4 == [.done])
        #expect(turnCalls == 2)

        // 5. Turn network error maps cleanly to .offline
        HostedAgentStub.reset()
        HostedAgentStub.route = { _ in .init(error: URLError(.notConnectedToInternet)) }
        let stream5 = await transport.turn(agentID: "ag-1", conversationID: "c1", model: "m", turnID: "t5", text: "hi")
        do {
            for try await _ in stream5.events {}
            Issue.record("Expected offline error")
        } catch let err as HostedAgentError {
            #expect(err.kind == .offline)
        }
    }

    @Test("HTTP status mapping blocks 3xx redirects and maps every status, decode error, and URLError")
    func errorMappingAndRedirectBlocking() async throws {
        let cases: [(Int, HostedAgentError.Kind)] = [
            (302, .forbidden),
            (400, .invalidResponse),
            (401, .notSignedIn),
            (402, .paymentRequired),
            (403, .forbidden),
            (404, .notFound),
            (409, .conflict),
            (410, .gone),
            (429, .rateLimited),
            (503, .serverUnavailable),
        ]
        for (status, expected) in cases {
            HostedAgentStub.reset()
            HostedAgentStub.route = { _ in
                var headers = ["X-Request-Id": "req-\(status)", "Retry-After": "3"]
                if status == 302 {
                    headers["Location"] = "https://evil.example/steal"
                }
                let body = (status == 302) ? Data() : Data(#"{"error":{"code":"x","message":"no"}}"#.utf8)
                return .init(status: status, headers: headers, body: body)
            }
            let transport = try makeTransport()
            do {
                _ = try await transport.fetchHome()
                Issue.record("Expected \(status) to throw")
            } catch let error as HostedAgentError {
                #expect(error.kind == expected)
                #expect(error.status == status)
                #expect(error.requestID == "req-\(status)")
                if status == 302 {
                    #expect(error.code == "redirect_blocked")
                }
                if status == 429 {
                    #expect(error.retryAfterSeconds == 3)
                }
            }
        }

        // 302 redirect on turn() is also blocked explicitly
        HostedAgentStub.reset()
        HostedAgentStub.route = { _ in
            .init(status: 302, headers: ["Location": "https://evil.example/turn"], body: Data())
        }
        let transport = try makeTransport()
        let stream = await transport.turn(agentID: "ag-1", conversationID: "c1", model: "m", turnID: "t302", text: "hi")
        do {
            for try await _ in stream.events {}
            Issue.record("Expected 302 to throw")
        } catch let err as HostedAgentError {
            #expect(err.kind == .forbidden)
            #expect(err.code == "redirect_blocked")
        }

        // Invalid JSON body throws .invalidResponse
        HostedAgentStub.reset()
        HostedAgentStub.route = { _ in .init(status: 200, headers: [:], body: Data("not-json".utf8)) }
        do {
            _ = try await transport.fetchHome()
            Issue.record("Expected invalidResponse")
        } catch let err as HostedAgentError {
            #expect(err.kind == .invalidResponse)
        }

        // URLError & ZDRTransportError mapping
        HostedAgentStub.reset()
        HostedAgentStub.route = { _ in .init(error: URLError(.timedOut)) }
        do {
            _ = try await transport.fetchHome()
            Issue.record("Expected offline")
        } catch let err as HostedAgentError {
            #expect(err.kind == .offline)
        }
        #expect(HostedAgentHTTPTransport.map(URLError(.cancelled)).kind == .streamClosed)
        #expect(HostedAgentHTTPTransport.map(URLError(.badServerResponse)).kind == .serverUnavailable)
        #expect(HostedAgentHTTPTransport.map(ZDRTransportError.networkFailure("drop")).kind == .offline)
        #expect(HostedAgentHTTPTransport.map(ZDRTransportError.protocolViolation).kind == .invalidResponse)
        #expect(HostedAgentHTTPTransport.map(ZDRTransportError.frameTooLarge).kind == .invalidResponse)
        #expect(HostedAgentHTTPTransport.map(ZDRTransportError.unauthorized).kind == .streamClosed)
    }

    private static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

// MARK: - Store

private actor FakeTurnTransport: HostedAgentTransport {
    var home: HostedAgentHome
    var conversationID = "conv-1"
    var scripted: [HostedAgentTurnEvent] = []
    var holdsOpen = false
    var cancelCount = 0
    var messagesToReturn: [HostedAgentMessage] = []
    var runsToReturn: [HostedAgentRun] = []
    var transitionsToReturn: [HostedAgentTransition] = []
    var fetchHomeError: Error?
    var fetchMessagesErrors: [Error] = []
    var createError: Error?
    var pauseError: Error?
    var rebuildError: Error?
    var deleteError: Error?
    var approvalError: Error?
    var turnError: Error?
    var runsError: Error?
    private var continuation: AsyncThrowingStream<HostedAgentTurnEvent, Error>.Continuation?
    private(set) var decisions: [(String, HostedAgentApprovalDecision)] = []
    private(set) var lastTurnID: String?
    private(set) var lastTurnModel: String?
    private(set) var createKinds: [String?] = []
    private(set) var fetchSettingsCount = 0
    private(set) var lastSettingsPatch: HostedAgentSettingsPatch?
    var settingsToReturn: HostedAgentSettings?
    var settingsError: Error?
    private(set) var afterSequences: [Int?] = []
    private(set) var fetchHomeCount = 0
    private(set) var bootstrapCalls: [Bool] = []
    private(set) var resetForBurnCount = 0
    var homeSequence: [HostedAgentHome] = []
    var fetchHomeErrors: [Error] = []

    init(home: HostedAgentHome) {
        self.home = home
    }

    func bootstrapSession(force: Bool) async throws {
        bootstrapCalls.append(force)
    }

    func resetSessionForBurn() async {
        resetForBurnCount += 1
    }

    func fetchHome() async throws -> HostedAgentHome {
        fetchHomeCount += 1
        if !fetchHomeErrors.isEmpty {
            throw fetchHomeErrors.removeFirst()
        }
        if let fetchHomeError { throw fetchHomeError }
        if !homeSequence.isEmpty {
            let next = homeSequence.removeFirst()
            home = next
            return next
        }
        return home
    }

    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome {
        if let createError { throw createError }
        return home
    }

    func createAgent(name: String, purpose: String, kind: String?) async throws -> HostedAgentHome {
        createKinds.append(kind)
        if let createError { throw createError }
        return home
    }

    func fetchAgentSettings(agentID: String) async throws -> HostedAgentSettings {
        fetchSettingsCount += 1
        if let settingsError { throw settingsError }
        return settingsToReturn ?? HostedAgentSettings()
    }

    func updateAgentSettings(agentID: String, patch: HostedAgentSettingsPatch) async throws -> HostedAgentSettings {
        lastSettingsPatch = patch
        if let settingsError { throw settingsError }
        return settingsToReturn ?? HostedAgentSettings()
    }

    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        HostedAgentConversation(conversationID: conversationID)
    }

    func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        if let runsError { throw runsError }
        return HostedAgentRunList(runs: runsToReturn, nextBefore: nil)
    }

    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { transitionsToReturn }

    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        afterSequences.append(sequence)
        if !fetchMessagesErrors.isEmpty {
            throw fetchMessagesErrors.removeFirst()
        }
        let filtered = sequence.map { seq in messagesToReturn.filter { $0.sequence > seq } } ?? messagesToReturn
        return HostedAgentMessagePage(messages: filtered, hasMore: false)
    }

    func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval {
        if let approvalError { throw approvalError }
        decisions.append((approvalID, decision))
        return HostedAgentApproval(id: approvalID, state: decision == .deny ? .denied : .approved)
    }

    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState {
        if let pauseError { throw pauseError }
        return paused ? .paused : .ready
    }

    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome {
        if let rebuildError { throw rebuildError }
        return home
    }

    func deleteAgent(agentID: String) async throws {
        if let deleteError { throw deleteError }
    }

    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        lastTurnID = turnID
        lastTurnModel = model
        let (stream, continuation) = AsyncThrowingStream<HostedAgentTurnEvent, Error>.makeStream()
        if let turnError {
            continuation.finish(throwing: turnError)
        } else if holdsOpen {
            self.continuation = continuation
        } else {
            for event in scripted {
                continuation.yield(event)
            }
            continuation.finish()
        }
        return HostedAgentTurnStream(events: stream) { [weak self] in
            continuation.finish()
            Task { await self?.recordCancel() }
        }
    }

    func push(_ event: HostedAgentTurnEvent) { continuation?.yield(event) }
    func finish() { continuation?.finish() }
    private func recordCancel() { cancelCount += 1 }
    func recordedDecisions() -> [(String, HostedAgentApprovalDecision)] { decisions }
    func recordedCancellations() -> Int { cancelCount }
    func recordedLastTurnID() -> String? { lastTurnID }
    func recordedLastTurnModel() -> String? { lastTurnModel }
    func recordedCreateKinds() -> [String?] { createKinds }
    func recordedFetchSettingsCount() -> Int { fetchSettingsCount }
    func recordedLastSettingsPatch() -> HostedAgentSettingsPatch? { lastSettingsPatch }
    func recordedAfterSequences() -> [Int?] { afterSequences }
    func recordedFetchHomeCount() -> Int { fetchHomeCount }
    func recordedBootstrapCalls() -> [Bool] { bootstrapCalls }
    func recordedResetForBurnCount() -> Int { resetForBurnCount }
    func setHomeSequence(_ homes: [HostedAgentHome]) { homeSequence = homes }
    func setFetchHomeErrors(_ errors: [Error]) { fetchHomeErrors = errors }
    func finishThrowing(_ error: Error) { continuation?.finish(throwing: error) }

    func setScripted(_ events: [HostedAgentTurnEvent]) {
        scripted = events
        holdsOpen = false
    }

    func setHoldsOpen(_ open: Bool) { holdsOpen = open }
    func setHome(_ newHome: HostedAgentHome) { home = newHome }
    func setSettings(_ settings: HostedAgentSettings?) { settingsToReturn = settings }
    func setSettingsError(_ error: Error?) { settingsError = error }
    func setMessages(_ msgs: [HostedAgentMessage]) { messagesToReturn = msgs }
    func setRuns(_ runs: [HostedAgentRun]) { runsToReturn = runs }
    func setFetchHomeError(_ error: Error?) { fetchHomeError = error }
    func setFetchMessagesErrors(_ errors: [Error]) { fetchMessagesErrors = errors }
    func setLifecycleErrors(create: Error? = nil, pause: Error? = nil, rebuild: Error? = nil, delete: Error? = nil, approval: Error? = nil, turn: Error? = nil, runs: Error? = nil) {
        createError = create
        pauseError = pause
        rebuildError = rebuild
        deleteError = delete
        approvalError = approval
        turnError = turn
        runsError = runs
    }
}

@Suite("Hosted agent store", .serialized)
struct HostedAgentStoreTests {
    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(3),
        condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @MainActor
    @Test("Streaming renders via liveDraft with NO duplicate assistant row and refresh deduplicates by turnID")
    func noDoubleStreamingRowAndDeduplication() async throws {
        let transport = FakeTurnTransport(home: try home())
        await transport.setHoldsOpen(true)
        let store = HostedAgentStore(transport: transport, notifier: RecordingHostedAgentNotifier())
        await store.start()

        store.draft = "Run the tests"
        let sendTask = Task { await store.send() }

        await waitUntil { store.isStreaming }
        await transport.push(.reasoning("checking"))
        await transport.push(.text("Running "))
        await transport.push(.text("them now."))
        await waitUntil { store.liveDraft == "Running them now." && store.liveReasoning == "checking" }

        // While streaming: ONLY the optimistic user message is in messages (no empty dummy assistant row!)
        #expect(store.messages.count == 1)
        #expect(store.messages[0].role == .user)
        #expect(store.liveDraft == "Running them now.")
        #expect(store.liveReasoning == "checking")

        await transport.push(.settlement(HostedAgentSettlement(requestID: "req-1", priceEUR: "0.00", model: "glm-5.3")))
        await transport.push(.done)
        await transport.finish()
        await sendTask.value

        #expect(store.isStreaming == false)
        #expect(store.liveDraft.isEmpty)
        #expect(store.messages.count == 2)
        #expect(store.messages[0].role == .user)
        #expect(store.messages[1].role == .assistant)
        #expect(store.messages[1].text == "Running them now.")
        #expect(store.messages[1].state == .completed)
        #expect(store.lastSettlement?.requestID == "req-1")

        // Server refresh returns canonical rows for the same turnID -> replaces local placeholders in-place!
        // Plus appends a new server-originated message and skips superseded rows.
        let sentTurnID = try #require(await transport.recordedLastTurnID())
        await transport.setMessages([
            HostedAgentMessage(id: "srv-u1", sequence: 1, turnID: sentTurnID, role: .user, text: "Run the tests"),
            HostedAgentMessage(id: "srv-a1", sequence: 2, turnID: sentTurnID, role: .assistant, text: "Running them now."),
            HostedAgentMessage(id: "srv-old", sequence: 3, turnID: sentTurnID, role: .assistant, text: "old", state: .superseded),
            HostedAgentMessage(id: "srv-n1", sequence: 4, turnID: nil, role: .notice, text: "Background check completed."),
        ])
        await store.refreshAll()
        #expect(store.messages.count == 3)
        #expect(store.messages.map(\.id) == ["srv-u1", "srv-a1", "srv-n1"])

        // Subsequent refresh uses `?after=4`
        await store.refreshAll()
        let cursors = await transport.recordedAfterSequences()
        #expect(cursors.last == 4)
    }

    @MainActor
    @Test("401 notSignedIn never hangs retrying loadHistory; transient offline backs off cleanly")
    func notSignedInNoRetryAndOfflineBackoff() async throws {
        let sleepRecorder = OSAllocatedUnfairLock(initialState: [TimeInterval]())
        let fakeSleep: @Sendable (TimeInterval) async throws -> Void = { seconds in
            sleepRecorder.withLock { $0.append(seconds) }
        }

        // 1. 401 notSignedIn from fetchMessages must NOT retry (0 sleeps!)
        let transport401 = FakeTurnTransport(home: try home())
        await transport401.setFetchMessagesErrors([HostedAgentError(kind: .notSignedIn, status: 401)])
        let store401 = HostedAgentStore(transport: transport401, sleep: fakeSleep)
        await store401.start()
        #expect(store401.connection == .signedOut)
        #expect(sleepRecorder.withLock { $0.isEmpty })

        // 2. Transient offline backs off (1s, 2s) and recovers to .ready
        let transportRetry = FakeTurnTransport(home: try home())
        await transportRetry.setFetchMessagesErrors([
            HostedAgentError(kind: .offline),
            HostedAgentError(kind: .serverUnavailable, status: 503),
        ])
        let storeRetry = HostedAgentStore(transport: transportRetry, sleep: fakeSleep)
        await storeRetry.start()
        #expect(storeRetry.connection == .ready)
        #expect(sleepRecorder.withLock { $0 } == [1.0, 2.0])

        // 3. Persistent offline exhausts 4 retries and reports .offline
        sleepRecorder.withLock { $0.removeAll() }
        let transportFail = FakeTurnTransport(home: try home())
        await transportFail.setFetchMessagesErrors(Array(repeating: HostedAgentError(kind: .offline), count: 6))
        let storeFail = HostedAgentStore(transport: transportFail, sleep: fakeSleep)
        await storeFail.start()
        #expect(storeFail.connection == .offline)
        #expect(sleepRecorder.withLock { $0 } == [1.0, 2.0, 4.0, 8.0])
    }

    @MainActor
    @Test("Approvals gate .allow and .allowSession on approvalAuthorizer while .deny bypasses biometrics")
    func approvalBiometricGateAndNotifications() async throws {
        let transport = FakeTurnTransport(home: try home())
        let notifier = RecordingHostedAgentNotifier(granted: true)
        let authState = OSAllocatedUnfairLock(initialState: (allow: false, calls: 0))

        let store = HostedAgentStore(
            transport: transport,
            notifier: notifier,
            approvalAuthorizer: { _ in
                authState.withLock { state in
                    state.calls += 1
                    return state.allow
                }
            }
        )
        store.notificationsEnabled = true
        await store.start()

        let approval = HostedAgentApproval(
            id: "ap-1",
            runID: "run-1",
            tool: "shell",
            effect: "network",
            summary: "Fetch release notes",
            state: .pending
        )
        await transport.setScripted([
            .tool(HostedAgentToolEvent(kind: .toolCall, rawType: "tool_call", tool: "shell")),
            .approval(approval),
            .notice(code: "attention", message: "Check logs"),
            .usage(HostedAgentTokenUsage(promptTokens: 5, completionTokens: 2)),
            .finished(reason: "stop"),
            .unsupported(type: "ignored"),
            .done,
        ])
        store.draft = "Fetch"
        await store.send()

        #expect(store.pendingApprovals.count == 1)
        #expect(store.needsAttention == true)
        #expect(store.lastToolEvent?.kind == .toolCall)
        let delivered = await notifier.delivered
        #expect(delivered.contains(where: { $0.kind == .approvalRequested && $0.approvalID == "ap-1" }))
        #expect(delivered.contains(where: { $0.kind == .needsAttention }))

        // 1. Declined biometric confirmation blocks .allow and .allowSession
        authState.withLock { $0.allow = false }
        await store.resolve(approval, decision: .allow)
        #expect(authState.withLock { $0.calls } == 1)
        #expect(store.lastError?.contains("not approved") == true)
        #expect((await transport.recordedDecisions()).isEmpty)

        await store.resolve(approval, decision: .allowSession)
        #expect(authState.withLock { $0.calls } == 2)
        #expect((await transport.recordedDecisions()).isEmpty)

        // 2. .deny bypasses authorizer cleanly
        await store.resolve(approval, decision: .deny)
        #expect(authState.withLock { $0.calls } == 2)
        #expect(store.approvals.first?.state == .denied)

        // 3. Approved biometric confirmation posts .allow
        authState.withLock { $0.allow = true }
        await store.resolve(approval, decision: .allow)
        #expect(authState.withLock { $0.calls } == 3)
        #expect(store.approvals.first?.state == .approved)
        #expect(store.pendingApprovals.isEmpty)

        // 4. Transport failure on resolve surfaces lastError
        await transport.setLifecycleErrors(approval: HostedAgentError(kind: .gone, status: 410))
        await store.resolve(approval, decision: .deny)
        #expect(store.lastError?.contains("expired") == true)
    }

    @MainActor
    @Test("resetForBurn wipes all state and fences mid-turn cancellation from overwriting signedOut")
    func resetForBurnMidTurn() async throws {
        let transport = FakeTurnTransport(home: try home())
        await transport.setHoldsOpen(true)
        let store = HostedAgentStore(transport: transport, notifier: RecordingHostedAgentNotifier())
        await store.start()
        store.draft = "Sensitive prompt"
        let sendTask = Task { await store.send() }

        await waitUntil { store.isStreaming }
        await transport.push(.text("secret partial"))
        await waitUntil { store.liveDraft == "secret partial" }

        store.resetForBurn()
        await sendTask.value

        #expect(store.agent == nil)
        #expect(store.product == nil)
        #expect(store.kinds.isEmpty)
        #expect(store.conversationID == nil)
        #expect(store.messages.isEmpty)
        #expect(store.runs.isEmpty)
        #expect(store.approvals.isEmpty)
        #expect(store.transitions.isEmpty)
        #expect(store.liveDraft.isEmpty)
        #expect(store.liveReasoning.isEmpty)
        #expect(store.draft.isEmpty)
        #expect(store.lastToolEvent == nil)
        #expect(store.lastSettlement == nil)
        #expect(store.lastError == nil)
        #expect(store.isStreaming == false)
        #expect(store.isSending == false)
        #expect(store.connection == .signedOut)
    }

    @MainActor
    @Test("Lifecycle mutations, error states, statusSummary, stop, remote push, and notification actions")
    func lifecycleAndRemotePush() async throws {
        let baseHome = try home()
        let transport = FakeTurnTransport(home: baseHome)
        await transport.setRuns([HostedAgentRun(id: "run-active", state: .running)])
        let store = HostedAgentStore(transport: transport, notifier: RecordingHostedAgentNotifier())

        // Pre-start status summaries
        #expect(store.statusSummary == "No agent yet")

        await store.start()
        // Duplicate start() is a no-op
        await store.start()
        #expect(await transport.recordedFetchHomeCount() == 1)
        #expect(store.activeRun?.id == "run-active")
        #expect(store.statusSummary == "Ready")

        // Paused (including billingSuspended: true -> MUST say "Paused", never "Paused by billing")
        var pausedHome = baseHome
        pausedHome.agent?.state = .paused
        pausedHome.agent?.billingSuspended = true
        await transport.setHome(pausedHome)
        await store.refreshAll()
        #expect(store.statusSummary == "Paused")
        #expect(store.statusSummary.lowercased().contains("billing") == false)

        // Sending while paused sets lastError cleanly
        store.draft = "Cannot run while paused"
        await store.send()
        #expect(store.lastError == "Your agent is paused.")

        // Other agent states for statusSummary & needsAttention
        for (state, expectedSummary) in [
            (HostedAgentState.starting, "Starting"),
            (.checking, "Checking"),
            (.rebuilding, "Rebuilding"),
            (.ending, "Ending"),
            (.needsAttention, "Needs attention"),
            (.unknown, "Connected"),
        ] {
            var h = baseHome
            h.agent?.state = state
            h.agent?.health = (state == .needsAttention) ? .notAnswering : .healthy
            await transport.setHome(h)
            await store.refreshAll()
            #expect(store.statusSummary == expectedSummary)
            if state == .needsAttention {
                #expect(store.needsAttention == true)
            }
        }

        // Empty account (agent == nil)
        var noAgentHome = baseHome
        noAgentHome.agent = nil
        await transport.setHome(noAgentHome)
        await store.refreshAll()
        #expect(store.connection == .idle)
        #expect(store.agent == nil)

        // createAgent, setPaused, rebuild, deleteAgent
        await transport.setHome(baseHome)
        await store.createAgent(name: "Atlas", purpose: "CI")
        #expect(store.agent?.name == "Atlas")
        await store.setPaused(true)
        #expect(store.agent?.state == .paused)
        await store.setPaused(false)
        #expect(store.agent?.state == .ready)
        await store.rebuild(note: "update")
        #expect(store.agent?.id == "ag-1")

        // Remote notification push decoding + NotificationCenter decision action (including malformed & unknown approval fallback)
        #expect(store.needsAttention == false)
        #expect(store.handleRemoteNotification(userInfo: ["bad": Date()]) == false)
        let pushPayload: [AnyHashable: Any] = [
            "type": "agent_event",
            "event_type": "approval_required",
            "run_id": "run-push",
            "event": [
                "approval_id": "ap-push-1",
                "tool": "shell",
                "effect": "write",
                "summary": "Write file",
                "state": "pending",
            ],
        ]
        #expect(store.handleRemoteNotification(userInfo: pushPayload) == true)
        #expect(store.handleRemoteNotification(userInfo: ["not": "decodable"]) == false)
        await waitUntil { store.approvals.contains(where: { $0.id == "ap-push-1" }) }
        #expect(store.approvals.contains(where: { $0.id == "ap-push-1" }))

        NotificationCenter.default.post(
            name: HostedAgentNotificationAction.decisionNotification,
            object: nil,
            userInfo: ["invalid": "payload"]
        )
        NotificationCenter.default.post(
            name: HostedAgentNotificationAction.decisionNotification,
            object: nil,
            userInfo: [
                HostedAgentNotificationAction.approvalIDKey: "ap-unknown",
                "decision": HostedAgentApprovalDecision.deny.rawValue,
            ]
        )
        NotificationCenter.default.post(
            name: HostedAgentNotificationAction.decisionNotification,
            object: nil,
            userInfo: [
                HostedAgentNotificationAction.approvalIDKey: "ap-push-1",
                "decision": HostedAgentApprovalDecision.allow.rawValue,
            ]
        )
        await waitUntil { store.approvals.first(where: { $0.id == "ap-push-1" })?.state == .approved }
        #expect(store.approvals.first(where: { $0.id == "ap-push-1" })?.state == .approved)

        // approvalResolved event + refreshRuns error swallowed + bindConversation filling nil agent.conversationID
        var unboundHome = baseHome
        unboundHome.agent?.conversationID = nil
        await transport.setHome(unboundHome)
        await transport.setLifecycleErrors(runs: HostedAgentError(kind: .offline))
        let resolvedAp = HostedAgentApproval(id: "ap-push-1", state: .denied)
        await transport.setScripted([.approvalResolved(resolvedAp), .text("OK"), .done])
        store.draft = "Check resolved"
        await store.send()
        #expect(store.approvals.first(where: { $0.id == "ap-push-1" })?.state == .denied)
        await transport.setLifecycleErrors()

        // Denied notification authorization resets notificationsEnabled
        let deniedNotifierStore = HostedAgentStore(
            transport: transport,
            notifier: RecordingHostedAgentNotifier(granted: false)
        )
        deniedNotifierStore.notificationsEnabled = true
        await deniedNotifierStore.requestNotificationAuthorization()
        #expect(deniedNotifierStore.notificationsEnabled == false)
        #expect(deniedNotifierStore.notificationsAuthorized == false)
        // Also cover agent-less statusSummary for every connection state
        for conn in [
            HostedAgentConnectionState.signedOut, .connecting, .ready, .streaming,
            .reconnecting(attempt: 1, retryInSeconds: 2), .offline, .failed("err", nil), .idle,
        ] {
            deniedNotifierStore.applyQAPreviewState(agent: nil, connection: conn)
            #expect(!deniedNotifierStore.statusSummary.isEmpty)
        }

        // Platform error frame and transport error during send
        await transport.setScripted([
            .text("Partial "),
            .failure(code: "agent_interrupted", message: "Your agent stopped before it finished this answer."),
        ])
        store.draft = "Go"
        await store.send()
        #expect(store.messages.last?.state == .failed)
        guard case .failed(let reason, _) = store.connection else {
            Issue.record("Expected failed connection")
            return
        }
        #expect(reason.contains("stopped before it finished"))

        await transport.setLifecycleErrors(turn: HostedAgentError(kind: .forbidden, code: "account_suspended"))
        store.draft = "Suspended"
        await store.send()
        #expect(store.connection == .signedOut)
        await transport.setLifecycleErrors()

        // Stop active run while streaming
        await transport.setHoldsOpen(true)
        store.draft = "Long task"
        let stopTask = Task { await store.send() }
        await waitUntil { store.isStreaming }
        await transport.push(.text("partial"))
        await waitUntil { store.liveDraft == "partial" }
        await store.stopActiveRun()
        await stopTask.value
        #expect(store.isStreaming == false)
        #expect(store.connection == .ready)
        #expect(await transport.recordedCancellations() == 1)

        // Lifecycle error branches
        await transport.setLifecycleErrors(
            create: HostedAgentError(kind: .forbidden, code: "beta_required", requestID: "r1"),
            pause: NSError(domain: "Test", code: 9),
            rebuild: HostedAgentError(kind: .conflict),
            delete: HostedAgentError(kind: .forbidden, code: "stepup_required")
        )
        await store.createAgent(name: "X", purpose: "Y")
        await store.setPaused(true)
        await store.rebuild()
        await store.deleteAgent()
        #expect(store.agent != nil)

        // Clean delete
        await transport.setLifecycleErrors()
        await store.deleteAgent()
        #expect(store.agent == nil)
        #expect(store.connection == .idle)

        // QA preview state marks store started so start() makes 0 network calls
        let callsBefore = await transport.recordedFetchHomeCount()
        store.applyQAPreviewState(agent: baseHome.agent, connection: .ready)
        await store.start()
        #expect(await transport.recordedFetchHomeCount() == callsBefore)
    }

    @MainActor
    @Test("Store creates with the home default kind and sends the product model or none, never hermes")
    func kindAndModelDefaults() async throws {
        var zdrHome = try home()
        zdrHome.agent = HostedAgent(id: "ag-z", name: "Zed", state: .ready, kind: "zdr-agent", health: .healthy)
        zdrHome.kinds = [
            HostedAgentKind(
                id: "zdr-agent",
                name: "zdrAgent",
                summary: "Autonomous",
                available: true,
                capabilities: ["agentkit.tools.v1", "shell", "file"]
            )
        ]
        zdrHome.defaultKind = "zdr-agent"
        zdrHome.product = HostedAgentProduct(feeEUR: "0.00", period: "month", model: "glm-5.3")

        let transport = FakeTurnTransport(home: zdrHome)
        await transport.setScripted([.text("Done"), .done])
        let store = HostedAgentStore(transport: transport)
        await store.start()

        #expect(store.defaultKind == "zdr-agent")
        #expect(store.approvalsAdvertised == false)
        #expect(store.statusSummary == "Ready")

        store.draft = "Hi"
        await store.send()
        #expect(await transport.recordedLastTurnModel() == "glm-5.3")

        // Creating sends the kind the home response named as default.
        await store.createAgent(name: "Zed", purpose: "Work")
        #expect(await transport.recordedCreateKinds() == ["zdr-agent"])

        // A home response without default_kind falls back to the first
        // startable kind from the same response, not to a client constant.
        var fallback = zdrHome
        fallback.defaultKind = ""
        await transport.setHome(fallback)
        await store.refreshAll()
        #expect(store.defaultKind == "zdr-agent")

        // Product model empty: the store passes an empty model (the transport
        // omits the field) instead of inventing "hermes".
        var noModel = zdrHome
        noModel.product = HostedAgentProduct(feeEUR: "0.00", period: "month", model: "")
        await transport.setHome(noModel)
        await store.refreshAll()
        store.draft = "Again"
        await store.send()
        #expect(await transport.recordedLastTurnModel() == "")
        #expect(await transport.recordedLastTurnModel() != "hermes")
    }

    @MainActor
    @Test("Approval copy follows the kind's advertised capability; zdrAgent stop settles as stopped")
    func approvalsCapabilityAndStopped() async throws {
        var hermesHome = try home()
        hermesHome.agent?.kind = "hermes"
        hermesHome.kinds = [
            HostedAgentKind(
                id: "hermes",
                name: "Hermes",
                available: true,
                capabilities: ["agentkit.tools.v1", "agentkit.approvals.v1"]
            )
        ]
        hermesHome.defaultKind = "hermes"
        let hermesTransport = FakeTurnTransport(home: hermesHome)
        let hermesStore = HostedAgentStore(transport: hermesTransport)
        await hermesStore.start()
        #expect(hermesStore.approvalsAdvertised == true)
        await hermesTransport.setScripted([
            .approval(HostedAgentApproval(id: "ap-cap", summary: "Run it", state: .pending)),
            .done,
        ])
        hermesStore.draft = "Ask"
        await hermesStore.send()
        #expect(hermesStore.pendingApprovals.count == 1)
        #expect(hermesStore.statusSummary == "Waiting for your approval")

        // zdrAgent: tools only, no approvals contract.
        var zdrHome = hermesHome
        zdrHome.agent?.kind = "zdr-agent"
        zdrHome.kinds = [
            HostedAgentKind(
                id: "zdr-agent",
                name: "zdrAgent",
                available: true,
                capabilities: ["agentkit.tools.v1", "shell", "file"]
            )
        ]
        zdrHome.defaultKind = "zdr-agent"
        let transport = FakeTurnTransport(home: zdrHome)
        let store = HostedAgentStore(transport: transport)
        await store.start()
        #expect(store.approvalsAdvertised == false)
        #expect(store.currentKind?.advertisesApprovals == false)

        let started = HostedAgentRunStarted(
            runID: "run-z",
            conversationID: "conv-1",
            model: "glm-5.3",
            capabilities: HostedAgentRunCapabilities(
                contract: "agentkit.tools.v1",
                tools: ["shell", "file"]
            )
        )
        await transport.setScripted([
            .started(started),
            .text("Partial "),
            .tool(HostedAgentToolEvent(kind: .toolCall, rawType: "tool_call", tool: "shell", subject: "ls")),
            .usage(HostedAgentTokenUsage(promptTokens: 10, completionTokens: 4, cachedTokens: 6)),
            .stopped,
        ])
        store.draft = "Work"
        await store.send()
        #expect(store.lastRunStarted == started)
        #expect(store.lastRunStarted?.capabilities.advertisesApprovals == false)
        #expect(store.messages.last?.role == .assistant)
        #expect(store.messages.last?.text == "Partial ")
        #expect(store.messages.last?.state == .stopped)
        #expect(store.connection == .ready)
        #expect(store.lastError == nil)
        #expect(store.lastToolEvent?.tool == "shell")
        #expect(store.isStreaming == false)
        #expect(store.needsAttention == false)

        // A pending approval on a runtime that never advertises approvals does
        // not turn the ready copy into "Waiting for your approval".
        await transport.setScripted([
            .approval(HostedAgentApproval(id: "ap-z", state: .pending)),
            .done,
        ])
        store.draft = "Unexpected"
        await store.send()
        #expect(store.pendingApprovals.count == 1)
        #expect(store.statusSummary == "Ready")
    }

    @MainActor
    @Test("Store reads and saves agent settings and keeps settings failures local")
    func settingsLoadAndSave() async throws {
        let transport = FakeTurnTransport(home: try home())
        let store = HostedAgentStore(transport: transport)
        await store.start()
        #expect(store.settings == nil)

        let initial = HostedAgentSettings(
            model: HostedAgentSettingsModel(
                value: "glm-5.3",
                defaultValue: "glm-5.3",
                inEffect: "glm-5.3",
                options: [
                    HostedAgentModelOption(id: "glm-5.3", name: "GLM 5.3"),
                    HostedAgentModelOption(id: "kimi-k2", name: "Kimi K2"),
                ],
                appliesAt: "immediate"
            ),
            runtime: HostedAgentSettingsRuntime(
                kind: "hermes",
                name: "Hermes",
                changeable: false,
                reason: "The runtime is fixed for this agent."
            ),
            externalEffects: HostedAgentExternalEffects(
                value: "ask",
                defaultValue: "ask",
                options: ["ask", "allow", "deny"],
                appliesAt: "next_turn"
            ),
            instructions: "Old",
            reasoningEffort: "medium",
            boxSize: "micro",
            keepAwake: true,
            vaultID: "vault-1",
            applies: "next_rebuild"
        )

        // A failed load surfaces a local settings error and leaves no settings.
        await transport.setSettingsError(
            HostedAgentError(kind: .unsupported, code: "settings_unavailable", detail: "This agent's settings are not available.")
        )
        await store.loadSettings()
        #expect(store.settings == nil)
        #expect(store.settingsError?.contains("settings are not available") == true)
        #expect(store.connection == .ready)
        #expect(await transport.recordedFetchSettingsCount() == 1)

        await transport.setSettingsError(nil)
        await transport.setSettings(initial)
        await store.loadSettings()
        #expect(store.settings == initial)
        #expect(store.settingsError == nil)
        #expect(await transport.recordedFetchSettingsCount() == 2)

        // A second load without force is served from the loaded answer.
        await store.loadSettings()
        #expect(await transport.recordedFetchSettingsCount() == 2)

        let updated = HostedAgentSettings(
            model: HostedAgentSettingsModel(
                value: "kimi-k2",
                defaultValue: "glm-5.3",
                inEffect: "kimi-k2",
                options: initial.model.options,
                appliesAt: "immediate"
            ),
            runtime: initial.runtime,
            externalEffects: HostedAgentExternalEffects(
                value: "allow",
                defaultValue: "allow",
                options: ["ask", "allow", "deny"],
                appliesAt: "next_turn"
            ),
            instructions: "Be brief.",
            reasoningEffort: "high",
            boxSize: "m",
            keepAwake: true,
            vaultID: nil,
            applies: "next_rebuild"
        )
        await transport.setSettings(updated)
        let patch = HostedAgentSettingsPatch(
            model: "kimi-k2",
            externalEffects: "allow",
            instructions: "Be brief.",
            reasoningEffort: "high",
            boxSize: "m",
            clearVaultID: true
        )
        #expect(await store.updateSettings(patch) == true)
        #expect(store.settings == updated)
        #expect(await transport.recordedLastSettingsPatch() == patch)
        #expect(store.isSavingSettings == false)

        // An empty patch sends nothing and reports that nothing was saved.
        #expect(await store.updateSettings(HostedAgentSettingsPatch()) == false)
        #expect(await transport.recordedLastSettingsPatch() == patch)

        // A failing save surfaces locally without failing the whole surface.
        await transport.setSettingsError(
            HostedAgentError(kind: .unsupported, code: "settings_unavailable", detail: "This agent's settings are not available.")
        )
        #expect(await store.updateSettings(HostedAgentSettingsPatch(instructions: "Nope")) == false)
        #expect(store.settingsError?.contains("settings are not available") == true)
        #expect(store.connection == .ready)
        store.clearSettingsError()
        #expect(store.settingsError == nil)

        // A 400 from the platform's validation carries the field sentence in
        // `detail`; the settings surface shows that instead of "unreadable".
        await transport.setSettingsError(
            HostedAgentError(
                kind: .invalidResponse,
                status: 400,
                code: "invalid_instructions",
                detail: "Instructions must be valid UTF-8 of at most 8000 characters without NUL bytes."
            )
        )
        #expect(await store.updateSettings(HostedAgentSettingsPatch(instructions: String(repeating: "x", count: 8001))) == false)
        #expect(store.settingsError == "Instructions must be valid UTF-8 of at most 8000 characters without NUL bytes.")
        #expect(store.settings == updated)

        // A forced reload reads again and keeps the last loaded answer on success.
        await transport.setSettingsError(nil)
        await store.loadSettings(force: true)
        #expect(await transport.recordedFetchSettingsCount() == 3)
        #expect(store.settings == updated)

        // Burn wipes the loaded settings.
        store.resetForBurn()
        #expect(store.settings == nil)
        #expect(store.settingsError == nil)
        #expect(store.lastRunStarted == nil)
    }
}

// MARK: - Notifier

private final class MockNotificationCenterClient: HostedAgentNotificationCenterClient, @unchecked Sendable {
    private let lock = NSLock()
    private let shouldGrant: Bool
    private let shouldThrow: Bool
    private var _authRequests = 0
    private var _addedRequests: [UNNotificationRequest] = []
    private var _registeredCategoryBatches: [Set<UNNotificationCategory>] = []

    init(shouldGrant: Bool = true, shouldThrow: Bool = false) {
        self.shouldGrant = shouldGrant
        self.shouldThrow = shouldThrow
    }

    var addedRequests: [UNNotificationRequest] {
        lock.withLock { _addedRequests }
    }

    var registeredCategoryBatches: [Set<UNNotificationCategory>] {
        lock.withLock { _registeredCategoryBatches }
    }

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        lock.withLock { _authRequests += 1 }
        if shouldThrow {
            throw NSError(domain: "MockUN", code: 1)
        }
        return shouldGrant
    }

    func add(_ request: UNNotificationRequest) async throws {
        lock.withLock { _addedRequests.append(request) }
    }

    func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
        lock.withLock { _registeredCategoryBatches.append(categories) }
    }
}

@Suite("Hosted agent notifier", .serialized)
struct HostedAgentNotifierTests {
    @Test("Notification kinds, actions, LocalHostedAgentNotifier, and RecordingHostedAgentNotifier")
    func notifierCoverage() async throws {
        for kind in HostedAgentNotification.Kind.allCases {
            #expect(!kind.categoryIdentifier.isEmpty)
            #expect(!kind.threadIdentifier.isEmpty)
        }
        #expect(HostedAgentNotificationAction.decision(for: HostedAgentNotificationAction.allow) == .allow)
        #expect(HostedAgentNotificationAction.decision(for: HostedAgentNotificationAction.deny) == .deny)
        #expect(HostedAgentNotificationAction.decision(for: HostedAgentNotificationAction.open) == nil)
        #expect(HostedAgentNotificationAction.approvalID(from: [HostedAgentNotificationAction.approvalIDKey: "ap-1"]) == "ap-1")
        #expect(HostedAgentNotificationAction.approvalID(from: [HostedAgentNotificationAction.approvalIDKey: ""]) == nil)
        #expect(HostedAgentNotificationAction.approvalID(from: [:]) == nil)

        let categories = LocalHostedAgentNotifier.makeCategories()
        #expect(categories.count == 5)
        #expect(categories.contains(where: { $0.identifier == ZDRNotificationCategory.admin }))
        // The hosted Agent approval and run categories were retired from the registry.
        #expect(!categories.contains(where: { $0.identifier == LocalHostedAgentNotifier.approvalCategory }))
        #expect(!categories.contains(where: { $0.identifier == LocalHostedAgentNotifier.runCategory }))
        #expect(categories.contains(where: { $0.identifier == ZDRNotificationCategory.reply }))
        #expect(categories.contains(where: { $0.identifier == ZDRNotificationCategory.image }))
        #expect(categories.contains(where: { $0.identifier == ZDRNotificationCategory.approval }))
        #expect(categories.contains(where: { $0.identifier == ZDRNotificationCategory.update }))

        // LocalHostedAgentNotifier with mock center client
        let client = MockNotificationCenterClient(shouldGrant: true)
        let local = LocalHostedAgentNotifier(client: client)
        #expect(await local.requestAuthorization() == true)
        await local.deliver(
            HostedAgentNotification(
                id: "n-1",
                kind: .approvalRequested,
                title: "Approval",
                body: "Allow shell command",
                agentID: "ag-1",
                approvalID: "ap-1"
            )
        )
        await local.deliver(
            HostedAgentNotification(
                id: "n-2",
                kind: .runCompleted,
                title: "Done",
                body: "Finished",
                agentID: "ag-1",
                approvalID: nil
            )
        )
        let added = client.addedRequests
        #expect(added.count == 2)
        #expect(added[0].content.categoryIdentifier == LocalHostedAgentNotifier.approvalCategory)
        #expect(added[0].content.userInfo[HostedAgentNotificationAction.approvalIDKey] as? String == "ap-1")
        #expect(added[1].content.categoryIdentifier == LocalHostedAgentNotifier.runCategory)
        #expect(added[1].content.userInfo[HostedAgentNotificationAction.approvalIDKey] == nil)
        #expect(client.registeredCategoryBatches.count == 1)

        let throwingClient = MockNotificationCenterClient(shouldGrant: false, shouldThrow: true)
        let failingLocal = LocalHostedAgentNotifier(client: throwingClient)
        #expect(await failingLocal.requestAuthorization() == false)

        // Default init is lazy and safe to construct in unit test runner
        let lazyNotifier = LocalHostedAgentNotifier()
        _ = lazyNotifier

        // Recording notifier
        let recorder = RecordingHostedAgentNotifier(granted: false)
        #expect(await recorder.requestAuthorization() == false)
        #expect(await recorder.authorizationRequests == 1)
    }
}

// MARK: - Coordinator & Cloud Origin Integration

@Suite("Hosted agent coordinator integration", .serialized)
struct HostedAgentCoordinatorIntegrationTests {
    @MainActor
    @Test("ZDRCloudTransport exposes webAppOrigin (https://zdr.sh) and hostedAgentStore avoids Keychain IPC")
    func webAppOriginAndZeroKeychainIPC() throws {
        let defaultCloud = try ZDRCloudTransport()
        #expect(defaultCloud.origin == URL(string: "https://api.zdr.sh")!)
        #expect(defaultCloud.webAppOrigin == URL(string: "https://zdr.sh")!)

        let suite = "sh.zdr.test.hosted.ipc.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let vaultDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-hosted-ipc-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: vaultDir) }
        let keychain = CountingKeychainStorage()
        let coordinator = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            biometricGate: HostedAgentMockBiometricGate(shouldApprove: true),
            cloudTransport: defaultCloud,
            allowLoopbackForTesting: false,
            vaultDirectoryURL: vaultDir
        )

        // First call primes the cached snapshot at most once; subsequent calls perform ZERO Keychain IPC
        let store1 = coordinator.hostedAgentStore()
        keychain.resetLoadCount()
        let store2 = coordinator.hostedAgentStore()
        let store3 = coordinator.hostedAgentStore()
        #expect(store1 === store2)
        #expect(store2 === store3)
        #expect(keychain.loadCount == 0)
    }

    @MainActor
    @Test("burnAllSessions and signOutCloud reset hostedAgentStore, account metadata, and zdr.sh cookies")
    func burnAndSignOutCleanup() async throws {
        let suite = "sh.zdr.test.hosted.burn.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let vaultDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-hosted-burn-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: vaultDir) }
        let coordinator = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            biometricGate: HostedAgentMockBiometricGate(shouldApprove: true),
            allowLoopbackForTesting: true,
            vaultDirectoryURL: vaultDir
        )

        // Cookie purging unit check (preserving non-zdr cookies)
        let zdrCookie = try #require(HTTPCookie(properties: [
            .domain: "zdr.sh",
            .path: "/",
            .name: "__Host-rd_session",
            .value: "secret-session",
            .secure: true,
        ]))
        let subCookie = try #require(HTTPCookie(properties: [
            .domain: ".api.zdr.sh",
            .path: "/",
            .name: "__Host-rd_csrf",
            .value: "secret-csrf",
            .secure: true,
        ]))
        let otherCookie = try #require(HTTPCookie(properties: [
            .domain: "example.com",
            .path: "/",
            .name: "keep",
            .value: "yes",
        ]))
        HTTPCookieStorage.shared.setCookie(zdrCookie)
        HTTPCookieStorage.shared.setCookie(subCookie)
        HTTPCookieStorage.shared.setCookie(otherCookie)
        defer { HTTPCookieStorage.shared.deleteCookie(otherCookie) }

        // Populate hosted agent & account state via QA scene, then Burn
        coordinator.applyQAScene(.accountHub)
        #expect(coordinator.accountProfile != nil)
        #expect(coordinator.usageSummary != nil)
        let storeBeforeBurn = coordinator.hostedAgentStore()
        storeBeforeBurn.applyQAPreviewState(
            agent: HostedAgent(id: "ag-burn", name: "Atlas", state: .ready),
            connection: .ready
        )
        #expect(storeBeforeBurn.agent != nil)

        await coordinator.burnAllSessions()
        #expect(storeBeforeBurn.agent == nil)
        #expect(storeBeforeBurn.connection == .signedOut)
        #expect(coordinator.accountProfile == nil)
        #expect(coordinator.usageSummary == nil)
        #expect(coordinator.hostedAgentStore() !== storeBeforeBurn)
        let remainingAfterBurn = HTTPCookieStorage.shared.cookies ?? []
        #expect(!remainingAfterBurn.contains(where: { $0.domain.contains("zdr.sh") }))
        #expect(remainingAfterBurn.contains(where: { $0.domain.contains("example.com") }))

        // Repeat for signOutCloud()
        HTTPCookieStorage.shared.setCookie(zdrCookie)
        coordinator.applyQAScene(.hostedAgent)
        let storeBeforeSignOut = coordinator.hostedAgentStore()
        #expect(storeBeforeSignOut.agent?.name == "Atlas")

        await coordinator.signOutCloud()
        #expect(storeBeforeSignOut.agent == nil)
        #expect(storeBeforeSignOut.connection == .signedOut)
        #expect(coordinator.accountProfile == nil)
        #expect(coordinator.usageSummary == nil)
        #expect(coordinator.hostedAgentStore() !== storeBeforeSignOut)
        let remainingAfterSignOut = HTTPCookieStorage.shared.cookies ?? []
        #expect(!remainingAfterSignOut.contains(where: { $0.domain.contains("zdr.sh") }))
    }

    @MainActor
    @Test("QA scenes hosted-agent and account-hub populate deterministic fixtures and wire biometric approvals")
    func qaScenesAndBiometrics() async throws {
        #expect(ZDRQAScene.fromArguments(["app", "--qa-scene", "hosted-agent"]) == .hostedAgent)
        #expect(ZDRQAScene.fromArguments(["app", "--qa-scene", "account-hub"]) == .accountHub)
        #expect(ActiveCoordinatorSheet.accountHub.id == "accountHub")
        #expect(ActiveCoordinatorSheet.hostedAgent.id == "hostedAgent")

        let suite = "sh.zdr.test.hosted.qa.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let vaultDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-hosted-qa-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: vaultDir) }
        let rejectingGate = HostedAgentMockBiometricGate(shouldApprove: false)
        let coordinator = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            biometricGate: rejectingGate,
            allowLoopbackForTesting: true,
            vaultDirectoryURL: vaultDir
        )

        // 1. hosted-agent QA scene
        coordinator.applyQAScene(.hostedAgent)
        #expect(coordinator.activeSheet == .hostedAgent)
        let store = coordinator.hostedAgentStore()
        #expect(store.agent?.name == "Atlas")
        #expect(store.agent?.state == .ready)
        #expect(store.agent?.health == .healthy)
        #expect(store.agent?.kind == "hermes")
        #expect(store.approvalsAdvertised == true)
        #expect(store.agent?.conversationID == "qa-conv-1")
        #expect(store.pendingApprovals.count == 1)
        #expect(store.pendingApprovals.first?.id == "qa-ap-1")
        #expect(store.pendingApprovals.first?.risk == .high)
        #expect(store.messages.count == 2)
        #expect(store.runs.count == 2)
        #expect(store.runs.contains(where: { $0.state == .ok }))
        #expect(store.runs.contains(where: { $0.state == .stopped }))
        #expect(store.transitions.count == 1)

        // Biometric gate denies approval when requireBiometricsForHighRisk == true
        let pending = try #require(store.pendingApprovals.first)
        coordinator.requireBiometricsForHighRisk = true
        await store.resolve(pending, decision: .allow)
        #expect(rejectingGate.callCount == 1)
        #expect(store.pendingApprovals.count == 1)
        #expect(store.lastError != nil)

        // Disabling requireBiometricsForHighRisk allows high-risk hosted approval cleanly
        coordinator.requireBiometricsForHighRisk = false
        await store.resolve(pending, decision: .allow)
        #expect(rejectingGate.callCount == 1)
        #expect(store.pendingApprovals.isEmpty)

        // Preview transport handles offline interactions cleanly
        await store.refreshAll()
        await store.setPaused(true)
        #expect(store.agent?.state == .paused)
        await store.setPaused(false)
        #expect(store.agent?.state == .ready)
        store.draft = "Status check"
        await store.send()
        #expect(store.messages.last?.text.contains("Status check") == true)
        await store.rebuild(note: "qa")
        await store.createAgent(name: "Atlas", purpose: "QA")
        await store.deleteAgent()
        #expect(store.agent == nil)

        // 2. account-hub QA scene
        coordinator.applyQAScene(.accountHub)
        #expect(coordinator.activeSheet == .accountHub)
        #expect(coordinator.accountProfile?.slug == "alessandro")
        #expect(coordinator.accountProfile?.email == "alessandro@zdr.sh")
        #expect(coordinator.accountBalanceEur == 24.50)
        #expect(coordinator.usageSummary?.today.requests == 14)
        #expect(coordinator.usageSummary?.plan != nil)
        #expect(coordinator.cloudBetaEnabled == true)
        #expect(coordinator.cloudBetaStatus?.member == true)
        #expect(coordinator.cloudBetaStatus?.product == true)
        #expect(coordinator.cloudBetaStatus?.enabled == true)
        #expect(coordinator.cloudBetaStatus?.displayFeatures == ["Cloud sandboxes", "Hosted agent"])
        #expect(CloudBetaStatus.displayFeatureName("microvm") == "Cloud sandboxes")
        #expect(CloudBetaStatus.displayFeatureName("custom_flag-alpha") == "Custom Flag Alpha")
        #expect(coordinator.cloudSandboxes.count == 2)

        // refreshAccountAndUsage in QA scene preserves deterministic fixtures (zero network calls)
        await coordinator.refreshAccountAndUsage()
        #expect(coordinator.accountProfile?.slug == "alessandro")
        #expect(coordinator.usageSummary?.today.requests == 14)

        // Throwing biometric gate returns false cleanly (fresh UserDefaults so requireBiometricsForHighRisk defaults true)
        let throwingSuite = "sh.zdr.test.hosted.throw.\(UUID().uuidString)"
        let throwingDefaults = UserDefaults(suiteName: throwingSuite)!
        defer { throwingDefaults.removePersistentDomain(forName: throwingSuite) }
        let throwingVaultDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-hosted-throw-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: throwingVaultDir) }
        let throwingCoordinator = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: throwingDefaults,
            biometricGate: HostedAgentMockBiometricGate(shouldApprove: false, shouldThrow: true),
            allowLoopbackForTesting: true,
            vaultDirectoryURL: throwingVaultDir
        )
        throwingCoordinator.applyQAScene(.hostedAgent)
        let throwingStore = throwingCoordinator.hostedAgentStore()
        let qaApproval = try #require(throwingStore.pendingApprovals.first)
        await throwingStore.resolve(qaApproval, decision: .allow)
        #expect(throwingStore.pendingApprovals.count == 1)
    }

    @Test("Build 15 models, *.localhost loopback validation, session bootstrap, single-flight account lookup, and 401 turn retry")
    func build15SessionBootstrapSingleFlightAndModels() async throws {
        // 1. Provisioning states, stopped message decoding, and invalidResponse diagnostics
        for state in HostedAgentState.allCases {
            let expected = (state == .starting || state == .checking || state == .rebuilding)
            #expect(state.isProvisioning == expected)
        }
        let stoppedState = try JSONDecoder().decode(HostedAgentMessageState.self, from: Data("\"stopped\"".utf8))
        let cancelledState = try JSONDecoder().decode(HostedAgentMessageState.self, from: Data("\"cancelled\"".utf8))
        let canceledState = try JSONDecoder().decode(HostedAgentMessageState.self, from: Data("\"canceled\"".utf8))
        let doneState = try JSONDecoder().decode(HostedAgentMessageState.self, from: Data("\"done\"".utf8))
        let failedState = try JSONDecoder().decode(HostedAgentMessageState.self, from: Data("\"error\"".utf8))
        let unknownState = try JSONDecoder().decode(HostedAgentMessageState.self, from: Data("\"future_state\"".utf8))
        #expect(stoppedState == .stopped && cancelledState == .stopped && canceledState == .stopped)
        #expect(doneState == .completed && failedState == .failed && unknownState == .completed)

        let stoppedMsgJSON = """
        {"id":"ms-1","seq":9,"role":"assistant","parts":[{"type":"text","text":"Half done"}],"state":"stopped"}
        """
        let stoppedMsg = try JSONDecoder().decode(HostedAgentMessage.self, from: Data(stoppedMsgJSON.utf8))
        #expect(stoppedMsg.state == .stopped)
        #expect(stoppedMsg.text == "Half done")

        let diagStatusCode = HostedAgentError(kind: .invalidResponse, status: 422, code: "bad_input")
        #expect(diagStatusCode.errorDescription == "ZDR Cloud sent an unreadable answer (HTTP 422 bad_input).")
        let diagStatusOnly = HostedAgentError(kind: .invalidResponse, status: 418)
        #expect(diagStatusOnly.errorDescription == "ZDR Cloud sent an unreadable answer (HTTP 418).")
        let diagPlain = HostedAgentError(kind: .invalidResponse)
        #expect(diagPlain.errorDescription == "ZDR Cloud sent an unreadable answer.")

        // 2. RFC 6761 *.localhost loopback support (allowed for testing, rejected when allowLoopback == false)
        let subLocalhost = try ZDRCloudTransport(
            appOrigin: URL(string: "http://app.localhost:5173")!,
            apiOrigin: URL(string: "http://api.localhost:8080")!,
            allowLoopbackForTesting: true
        )
        #expect(subLocalhost.accountOrigin == subLocalhost.webAppOrigin)
        #expect(subLocalhost.accountOrigin.absoluteString == "http://app.localhost:5173")
        #expect(throws: Error.self) {
            _ = try ZDRCloudTransport(
                appOrigin: URL(string: "http://api.localhost:8080")!,
                apiOrigin: URL(string: "https://api.zdr.sh")!,
                allowLoopbackForTesting: false
            )
        }

        // 3. POST /api/auth/session bootstrap: 403 CSRF retry remembers session cookie, explicit Cookie header sent on HTTP loopback, single-flight /api/accounts, 401 turn retry, 404 fallback, and resetSessionForBurn
        let cookieStorage = HTTPCookieStorage()
        let session = makeStubSession(cookieStorage: cookieStorage)
        let transport = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "http://app.localhost:5173")!,
            accountID: "",
            apiKey: "zdr_device_key_test",
            session: session,
            allowLoopbackForTesting: true
        )

        let stateLock = OSAllocatedUnfairLock(initialState: (authCalls: 0, accountsCalls: 0, turnCalls: 0, sawExplicitCookieOnAccounts: false, sawExplicitCookieOnTurn: false))
        HostedAgentStub.reset()
        HostedAgentStub.route = { req in
            let path = req.url?.path ?? ""
            if path == "/api/auth/session" {
                let n = stateLock.withLock { s -> Int in s.authCalls += 1; return s.authCalls }
                if n == 1 {
                    return .init(
                        status: 403,
                        headers: [
                            "Set-Cookie": "__Host-rd_csrf=csrf-boot-1; Path=/; Secure",
                            "Content-Type": "application/json"
                        ],
                        body: Data("{\"error\":{\"code\":\"csrf\",\"message\":\"csrf\"}}".utf8)
                    )
                }
                if n == 2 {
                    return .init(
                        status: 200,
                        headers: [
                            "Set-Cookie": "__Host-rd_session=sess-tok-1; Path=/; HttpOnly; Secure",
                            "Content-Type": "application/json"
                        ],
                        body: Data("{}".utf8)
                    )
                }
                if n == 3 {
                    return .init(
                        status: 200,
                        headers: [
                            "Set-Cookie": "__Host-rd_session=sess-tok-2; Path=/; HttpOnly; Secure",
                            "Content-Type": "application/json"
                        ],
                        body: Data("{}".utf8)
                    )
                }
                return .init(status: 404, headers: [:], body: Data())
            }
            if path == "/api/accounts" {
                let cookieHeader = req.value(forHTTPHeaderField: "Cookie") ?? ""
                stateLock.withLock {
                    $0.accountsCalls += 1
                    if cookieHeader.contains("__Host-rd_session=sess-tok-1") {
                        $0.sawExplicitCookieOnAccounts = true
                    }
                }
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data("[{\"id\":\"acc-single-1\"}]".utf8))
            }
            if path == "/api/agents/ag-1/runs" {
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(runsJSON.utf8))
            }
            if path == "/api/agents/ag-1/events" {
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(transitionsJSON.utf8))
            }
            if path == "/api/chat/conversations/conv-1/messages" {
                return .init(status: 200, headers: ["Content-Type": "application/json", "X-Has-More": "false"], body: Data(messagesJSON.utf8))
            }
            if path == "/api/chat/turns" {
                let cookieHeader = req.value(forHTTPHeaderField: "Cookie") ?? ""
                let n = stateLock.withLock { s -> Int in
                    s.turnCalls += 1
                    if cookieHeader.contains("__Host-rd_session=sess-tok-2") {
                        s.sawExplicitCookieOnTurn = true
                    }
                    return s.turnCalls
                }
                if n == 1 {
                    return .init(status: 401, headers: ["Content-Type": "application/json"], body: Data("{\"error\":{\"code\":\"unauthenticated\",\"message\":\"expired\"}}".utf8))
                }
                let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"Resumed\"}}]}\n\ndata: [DONE]\n\n"
                return .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data(sse.utf8))
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(homeJSON.utf8))
        }

        #expect(await transport.sessionEstablished() == false)
        try await transport.bootstrapSession(force: false)
        #expect(await transport.sessionEstablished() == true)
        // Idempotent second call performs zero extra requests
        try await transport.bootstrapSession(force: false)
        #expect(stateLock.withLock { $0.authCalls } == 2)

        // Concurrent reads share ONE single-flight /api/accounts lookup
        async let r1 = transport.fetchRuns(agentID: "ag-1")
        async let r2 = transport.fetchTransitions(agentID: "ag-1")
        async let r3 = transport.fetchMessages(conversationID: "conv-1", after: nil)
        _ = try await (r1, r2, r3)
        #expect(stateLock.withLock { $0.accountsCalls } == 1)
        #expect(stateLock.withLock { $0.sawExplicitCookieOnAccounts } == true)

        // Turn 401 triggers one-shot force bootstrapSession -> retries with sess-tok-2 and succeeds
        let turnStream = await transport.turn(agentID: "ag-1", conversationID: "conv-1", model: "glm-5.3", turnID: "t-401", text: "Hi")
        var chunks: [String] = []
        for try await event in turnStream.events {
            if case .text(let s) = event { chunks.append(s) }
        }
        #expect(chunks == ["Resumed"])
        #expect(stateLock.withLock { $0.sawExplicitCookieOnTurn } == true)

        // Burn wipes in-memory cookies; subsequent 404 fallback returns without throwing
        await transport.resetSessionForBurn()
        #expect(await transport.sessionEstablished() == false)
        try await transport.bootstrapSession(force: false)
        #expect(await transport.sessionEstablished() == false)
    }

    @MainActor
    @Test("Build 15 store: 401 re-bootstrap, provisioning polling + Burn cancel, stopped turn, and dropped-stream resync")
    func build15StoreBootstrapPollingAndDroppedStreamResync() async throws {
        let startingHome = HostedAgentHome(
            agent: HostedAgent(id: "ag-1", name: "Atlas", purpose: "Checks", state: .starting, conversationID: "conv-1", health: .unchecked),
            product: HostedAgentProduct(feeEUR: "0.00", period: "month", model: "glm-5.3")
        )
        let checkingHome = HostedAgentHome(
            agent: HostedAgent(id: "ag-1", name: "Atlas", purpose: "Checks", state: .checking, conversationID: "conv-1", health: .unchecked),
            product: startingHome.product
        )
        let readyHome = HostedAgentHome(
            agent: HostedAgent(id: "ag-1", name: "Atlas", purpose: "Checks", state: .ready, conversationID: "conv-1", health: .healthy),
            product: startingHome.product
        )

        let transport = FakeTurnTransport(home: readyHome)
        // First fetchHome throws 401 -> store retries with bootstrapSession(force: true), then returns starting -> checking -> ready
        await transport.setFetchHomeErrors([HostedAgentError(kind: .notSignedIn, status: 401)])
        await transport.setHomeSequence([startingHome, checkingHome, readyHome])

        let store = HostedAgentStore(
            transport: transport,
            notifier: RecordingHostedAgentNotifier(),
            sleep: { _ in await Task.yield() }
        )

        await store.start()
        #expect(await transport.recordedBootstrapCalls() == [false, true])

        // Wait for lifecycle polling to advance starting -> checking -> ready automatically
        let pollDeadline = ContinuousClock.now + .seconds(3)
        while store.agent?.state != .ready && ContinuousClock.now < pollDeadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(store.agent?.state == .ready)

        // 1. Stopped turn (CancellationError) preserves partial answer with state == .stopped
        await transport.setHoldsOpen(true)
        store.draft = "Long task"
        let stopTask = Task { await store.send() }
        let s1Deadline = ContinuousClock.now + .seconds(3)
        while !store.isStreaming && ContinuousClock.now < s1Deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        await transport.push(.text("Partial before stop"))
        let s2Deadline = ContinuousClock.now + .seconds(3)
        while store.liveDraft != "Partial before stop" && ContinuousClock.now < s2Deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        await store.stopTurn()
        await stopTask.value
        #expect(store.messages.last?.state == .stopped)
        #expect(store.messages.last?.text == "Partial before stop")

        // 2. Dropped stream (streamClosed) reconciles from server and drops local-* rows without duplicating
        await transport.setHoldsOpen(true)
        await transport.setMessages([
            HostedAgentMessage(id: "srv-u-1", sequence: 10, turnID: "t-drop", role: .user, text: "Check logs", state: .completed),
            HostedAgentMessage(id: "srv-a-1", sequence: 11, turnID: "t-drop", role: .assistant, text: "Server authoritative answer.", state: .stopped)
        ])
        store.draft = "Check logs"
        let dropTask = Task { await store.send() }
        let d1Deadline = ContinuousClock.now + .seconds(3)
        while !store.isStreaming && ContinuousClock.now < d1Deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        await transport.push(.text("Partial before drop"))
        let d2Deadline = ContinuousClock.now + .seconds(3)
        while store.liveDraft != "Partial before drop" && ContinuousClock.now < d2Deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        await transport.finishThrowing(HostedAgentError(kind: .streamClosed, detail: "eof"))
        await dropTask.value
        #expect(store.connection == .ready)
        #expect(store.messages.contains(where: { $0.id == "srv-a-1" && $0.state == .stopped }))
        #expect(store.messages.filter { $0.id.hasPrefix("local-") }.isEmpty)

        // 3. Dropped stream when reconnect fails offline MUST preserve partial stopped answer (never erase it!)
        await transport.setHoldsOpen(true)
        await transport.setFetchMessagesErrors([
            HostedAgentError(kind: .offline),
            HostedAgentError(kind: .offline),
            HostedAgentError(kind: .offline),
            HostedAgentError(kind: .offline),
            HostedAgentError(kind: .offline),
            HostedAgentError(kind: .offline),
            HostedAgentError(kind: .offline),
            HostedAgentError(kind: .offline),
            HostedAgentError(kind: .offline),
            HostedAgentError(kind: .offline),
            HostedAgentError(kind: .offline),
            HostedAgentError(kind: .offline),
            HostedAgentError(kind: .offline),
            HostedAgentError(kind: .offline),
            HostedAgentError(kind: .offline)
        ])
        store.draft = "Offline drop test"
        let offlineDropTask = Task { await store.send() }
        let o1Deadline = ContinuousClock.now + .seconds(3)
        while !store.isStreaming && ContinuousClock.now < o1Deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        await transport.push(.text("Keep me offline"))
        let o2Deadline = ContinuousClock.now + .seconds(3)
        while store.liveDraft != "Keep me offline" && ContinuousClock.now < o2Deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        await transport.finishThrowing(HostedAgentError(kind: .streamClosed, detail: "lost"))
        await offlineDropTask.value
        #expect(store.connection == .offline)
        #expect(store.messages.contains(where: { $0.text == "Keep me offline" && $0.state == .stopped }))

        // 4. resetForBurn invokes resetSessionForBurn on transport
        store.resetForBurn()
        let burnDeadline = ContinuousClock.now + .seconds(2)
        while (await transport.recordedResetForBurnCount()) == 0 && ContinuousClock.now < burnDeadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(await transport.recordedResetForBurnCount() >= 1)
    }
}

} // end HostedAgentAllTests
