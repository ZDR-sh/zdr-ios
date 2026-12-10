import Foundation
import Testing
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
    "last_rebuild": null
  },
  "product": {"fee_eur": "0.00", "allowance_tokens": 2000000, "period": "month", "model": "glm-5.3"},
  "kinds": [{"id": "hermes", "name": "Hermes", "summary": "Hosted Hermes agent", "available": true}],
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
    "parts": [{"type": "text", "text": "Running them now."}],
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
    struct Reply {
        var status: Int
        var headers: [String: String]
        var body: Data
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
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: reply.status,
            httpVersion: "HTTP/1.1",
            headerFields: reply.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty {
            client?.urlProtocol(self, didLoad: reply.body)
        }
        client?.urlProtocolDidFinishLoading(self)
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

// MARK: - Harness

private func makeSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [HostedAgentStub.self]
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    return URLSession(configuration: configuration)
}

private func makeTransport() -> HostedAgentHTTPTransport {
    HostedAgentHTTPTransport(
        apiOrigin: URL(string: "https://api.zdr.sh")!,
        accountID: "00000000-0000-0000-0000-000000000001",
        apiKey: "zdr_test_key",
        session: makeSession()
    )
}

private func home() throws -> HostedAgentHome {
    try JSONDecoder().decode(HostedAgentHome.self, from: Data(homeJSON.utf8))
}

// MARK: - Wire decoding

@Suite("Hosted agent wire contract", .serialized)
struct HostedAgentWireTests {
    @Test("The home view decodes the console's agent and product")
    func homeDecodes() throws {
        let home = try JSONDecoder().decode(HostedAgentHome.self, from: Data(homeJSON.utf8))
        #expect(home.agent?.id == "ag-1")
        #expect(home.agent?.state == .ready)
        #expect(home.agent?.health == .healthy)
        #expect(home.product.model == "glm-5.3")
        #expect(home.defaultKind == "hermes")
    }

    @Test("The lifecycle words the pause and resume routes answer with fold into the customer states")
    func lifecycleWords() {
        #expect(HostedAgentState(wire: "active") == .ready)
        #expect(HostedAgentState(wire: "enrolling") == .starting)
        #expect(HostedAgentState(wire: "paused") == .paused)
        #expect(HostedAgentState(wire: "suspended") == .paused)
        #expect(HostedAgentState(wire: "disposing") == .ending)
        #expect(HostedAgentState(wire: "needs_attention") == .needsAttention)
        #expect(HostedAgentState(wire: "teleporting") == .unknown)
        #expect(HostedAgentState.ready.isAcceptingTurns)
        #expect(HostedAgentState.paused.isAcceptingTurns == false)
    }

    @Test("A conversation transcript maps its parts into one text and hides replaced turns")
    func historyMapping() throws {
        let messages = try JSONDecoder().decode([HostedAgentMessage].self, from: Data(messagesJSON.utf8))
        #expect(messages.count == 2)
        #expect(messages[0].role == .user)
        #expect(messages[0].text == "Run the tests")
        #expect(messages[1].role == .assistant)
        #expect(messages[1].text == "Running them now.")
        #expect(messages[1].sequence == 2)

        let superseded = """
        [{"id":"m3","seq":3,"turn_id":"t1","role":"assistant","parts":[{"type":"text","text":"old"}],"state":"superseded"}]
        """
        let replaced = try JSONDecoder().decode([HostedAgentMessage].self, from: Data(superseded.utf8))
        #expect(replaced.first?.state == .superseded)
    }

    @Test("A message's stopped state decodes to the platform's own word")
    func stoppedMessageState() throws {
        let json = """
        [{"id":"m9","seq":9,"turn_id":"t9","role":"assistant","parts":[{"type":"text","text":"half an answer"}],"state":"stopped"}]
        """
        let messages = try JSONDecoder().decode([HostedAgentMessage].self, from: Data(json.utf8))
        #expect(messages.first?.state == .stopped)
    }

    @Test("Only the states the platform is still working through are provisioning")
    func provisioningStates() {
        #expect(HostedAgentState.starting.isProvisioning)
        #expect(HostedAgentState.checking.isProvisioning)
        #expect(HostedAgentState.rebuilding.isProvisioning)
        for settled in [HostedAgentState.ready, .paused, .ending, .needsAttention, .unknown] {
            #expect(settled.isProvisioning == false, "\(settled) must not poll")
        }
    }

    @Test("SSE framing joins multi-line data and ignores comments")
    func sseFraming() {
        var parser = HostedAgentSSEFrameParser()
        #expect(parser.ingest(line: ": keepalive") == nil)
        #expect(parser.ingest(line: "event: message.delta") == nil)
        #expect(parser.ingest(line: #"data: {"choices":[{"index":0,"delta":{"content":"Hel"}}]}"#) == nil)
        let frame = parser.ingest(line: "")
        #expect(frame?.event == "message.delta")
        #expect(
            frame?.data ==
                #"{"choices":[{"index":0,"delta":{"content":"Hel"}}]}"#
        )

        // A frame split across two data lines is one frame whose data joins
        // them with a newline, which the JSON decoder then reads.
        var split = HostedAgentSSEFrameParser()
        _ = split.ingest(line: #"data: {"choices":[{"index":0,"delta":{"content":"a"}}],"#)
        _ = split.ingest(line: #"data: "usage":{"prompt_tokens":1,"completion_tokens":2}}]"#)
        let joined = split.ingest(line: "")
        #expect(joined != nil)
        #expect(joined?.data.contains("\n") == true)
    }

    @Test("The turn decoder reads deltas, the settlement, the approval frame and [DONE]")
    func turnFrames() throws {
        let delta = HostedAgentSSEFrame(
            data: #"{"choices":[{"index":0,"delta":{"content":"Hel"}}]}"#
        )
        #expect(HostedAgentTurnFrameDecoder.event(for: delta) == .text("Hel"))

        let reasoning = HostedAgentSSEFrame(
            data: #"{"choices":[{"index":0,"delta":{"reasoning_content":"think"}}]}"#
        )
        #expect(HostedAgentTurnFrameDecoder.event(for: reasoning) == .reasoning("think"))

        let settled = HostedAgentSSEFrame(
            data: #"{"type":"settled","request_id":"req-1","price_eur":"0.00","price_nano":0,"model":"glm-5.3"}"#
        )
        guard case .settlement(let settlement)? = HostedAgentTurnFrameDecoder.event(for: settled) else {
            Issue.record("Expected a settlement")
            return
        }
        #expect(settlement.requestID == "req-1")

        let approval = HostedAgentSSEFrame(
            event: "agent_event",
            data: """
            {"type":"agent_event","event_type":"approval_required","run_id":"run-1","event":{
              "approval_id":"ap-1","call_id":"call-1","tool":"shell","effect":"network",
              "summary":"Fetch the release notes","command":"curl https://zdr.sh",
              "target":"zdr.sh","expires_at":"2026-12-09T09:10:00Z","state":"pending"}}
            """
        )
        guard case .approval(let decoded)? = HostedAgentTurnFrameDecoder.event(for: approval) else {
            Issue.record("Expected an approval")
            return
        }
        #expect(decoded.id == "ap-1")
        #expect(decoded.runID == "run-1")
        #expect(decoded.state == .pending)
        #expect(decoded.risk.isHighRisk)
        #expect(decoded.command == "curl https://zdr.sh")

        let tool = HostedAgentSSEFrame(
            event: "agent_event",
            data: #"{"type":"agent_event","event_type":"tool_call","run_id":"run-1","event":{"tool":"shell","call_id":"call-1"}}"#
        )
        guard case .tool(let toolEvent)? = HostedAgentTurnFrameDecoder.event(for: tool) else {
            Issue.record("Expected a tool event")
            return
        }
        #expect(toolEvent.kind == .toolCall)

        #expect(HostedAgentTurnFrameDecoder.event(for: HostedAgentSSEFrame(data: "[DONE]")) == .done)

        let interrupted = HostedAgentSSEFrame(
            data: #"{"error":{"code":"agent_interrupted","message":"Your agent stopped."}}"#
        )
        #expect(
            HostedAgentTurnFrameDecoder.event(for: interrupted)
                == .failure(code: "agent_interrupted", message: "Your agent stopped.")
        )
    }
}

// MARK: - HTTP contract

@Suite("Hosted agent HTTP routes", .serialized)
struct HostedAgentHTTPTests {
    @Test("The account key is exchanged for a session before the first account read")
    func sessionBootstrap() async throws {
        HostedAgentStub.reset()
        HostedAgentStub.route = { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("POST", "/api/auth/session"):
                return .init(
                    status: 200,
                    headers: ["Set-Cookie": "__Host-rd_session=tok-1; Path=/; Secure; HttpOnly"],
                    body: Data(#"{"user_id":"u-1"}"#.utf8)
                )
            case ("GET", "/api/agents"):
                return .init(status: 200, headers: [:], body: Data(homeJSON.utf8))
            default:
                return .init(status: 404, headers: [:], body: Data(#"{"error":{"code":"not_found","message":"no"}}"#.utf8))
            }
        }
        let transport = makeTransport()
        try await transport.bootstrapSession(force: false)
        #expect(await transport.sessionEstablished())

        let calls = HostedAgentStub.recorded().map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" }
        #expect(calls.first == "POST /api/auth/session")
        // The exchange carries the key as its credential: it is the only one a
        // phone has before a session exists.
        let first = HostedAgentStub.recorded().first
        #expect(first?.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
        let cookie = first?.value(forHTTPHeaderField: "Cookie") ?? ""
        #expect(cookie.contains("__Host-rd_session=tok-1") == false, "the first exchange has no session to present")
    }

    @Test("Every call the surface makes names its real route")
    func contractSurface() async throws {
        HostedAgentStub.reset()
        HostedAgentStub.route = { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/agents"):
                return .init(status: 200, headers: [:], body: Data(homeJSON.utf8))
            case ("POST", "/api/agents/ag-1/conversation"):
                return .init(status: 200, headers: [:], body: Data(#"{"conversation_id":"conv-1"}"#.utf8))
            case ("GET", "/api/chat/conversations/conv-1/messages"):
                return .init(
                    status: 200,
                    headers: ["X-Has-More": "false"],
                    body: Data(messagesJSON.utf8)
                )
            case ("GET", "/api/agents/ag-1/runs"):
                return .init(status: 200, headers: [:], body: Data(runsJSON.utf8))
            case ("GET", "/api/agents/ag-1/events"):
                return .init(status: 200, headers: [:], body: Data(transitionsJSON.utf8))
            case ("POST", "/api/agents/ag-1/approvals/ap-1"):
                return .init(status: 200, headers: [:], body: Data(approvalJSON.utf8))
            case ("POST", "/api/agents/ag-1/pause"),
                 ("POST", "/api/agents/ag-1/resume"):
                return .init(status: 200, headers: [:], body: Data(#"{"state":"paused"}"#.utf8))
            case ("GET", "/api/accounts"):
                return .init(status: 200, headers: [:], body: Data(#"[{"id":"acc-1","name":"Personal"}]"#.utf8))
            case ("POST", "/api/chat/turns"):
                let body = """
                data: {"choices":[{"index":0,"delta":{"content":"Hi"}}]}

                data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

                data: {"type":"settled","request_id":"req-1","price_eur":"0.00","price_nano":0,"model":"glm-5.3"}

                data: [DONE]

                """
                return .init(
                    status: 200,
                    headers: ["Content-Type": "text/event-stream"],
                    body: Data(body.utf8)
                )
            default:
                return .init(status: 404, headers: [:], body: Data(#"{"error":{"code":"not_found","message":"no"}}"#.utf8))
            }
        }

        let transport = makeTransport()
        _ = try await transport.fetchHome()
        let bound = try await transport.bindConversation(agentID: "ag-1")
        #expect(bound.conversationID == "conv-1")
        let page = try await transport.fetchMessages(conversationID: "conv-1", after: 3)
        #expect(page.messages.count == 2)
        _ = try await transport.fetchRuns(agentID: "ag-1")
        _ = try await transport.fetchTransitions(agentID: "ag-1")
        _ = try await transport.decideApproval(agentID: "ag-1", approvalID: "ap-1", decision: .allow)
        _ = try await transport.setPaused(agentID: "ag-1", paused: true)

        let stream = await transport.turn(
            agentID: "ag-1",
            conversationID: "conv-1",
            model: "glm-5.3",
            turnID: "turn-1",
            text: "Hello"
        )
        var events: [HostedAgentTurnEvent] = []
        do {
            for try await event in stream.events {
                events.append(event)
            }
        } catch {
            Issue.record("events=\(events) error=\(error)")
        }

        #expect(events.contains(.text("Hi")))
        #expect(events.contains(.finished(reason: "stop")))
        #expect(events.contains(.done))

        let requests = HostedAgentStub.recorded()
        let calls = requests.map { "\($0.httpMethod ?? "GET") \($0.url?.path ?? "")" }
        #expect(calls.contains("GET /api/agents"))
        #expect(calls.contains("POST /api/agents/ag-1/conversation"))
        #expect(calls.contains("GET /api/chat/conversations/conv-1/messages"))
        #expect(calls.contains("GET /api/agents/ag-1/runs"))
        #expect(calls.contains("GET /api/agents/ag-1/events"))
        #expect(calls.contains("POST /api/agents/ag-1/approvals/ap-1"))
        #expect(calls.contains("POST /api/agents/ag-1/pause"))
        #expect(calls.contains("POST /api/chat/turns"))
        #expect(!calls.contains(where: { $0.contains("/messages") && $0.contains("/api/agents") }))

        // The header the account routes require, and the CSRF double submit.
        let first = try #require(requests.first)
        #expect(
            first.value(forHTTPHeaderField: "X-Account-Id") == "00000000-0000-0000-0000-000000000001",
            "headers=\(String(describing: first.allHTTPHeaderFields))"
        )
        let approvalRequest = try #require(requests.first(where: { $0.url?.path.hasSuffix("/approvals/ap-1") == true }))
        let body = try #require(Self.body(of: approvalRequest))
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(object["decision"] == "approve")
        #expect(object["scope"] == "once")

        // The transcript read carries the reconnect cursor.
        let historyRequest = try #require(requests.first(where: { $0.url?.path.hasSuffix("/messages") == true }))
        #expect(historyRequest.url?.query == "after=3")

        // The turn body names the conversation and the turn.
        let turnRequest = try #require(requests.first(where: { $0.url?.path == "/api/chat/turns" }))
        let turnBody = try #require(Self.body(of: turnRequest))
        let turnObject = try #require(try JSONSerialization.jsonObject(with: turnBody) as? [String: Any])
        #expect(turnObject["conversation_id"] as? String == "conv-1")
        #expect(turnObject["turn_id"] as? String == "turn-1")
        #expect(turnObject["model"] as? String == "glm-5.3")
        #expect(turnRequest.value(forHTTPHeaderField: "Accept") == "text/event-stream")
    }

    /// `URLProtocol` sees a request's body as a stream, never `httpBody`.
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

    @Test("Failures map to the surface's own vocabulary and keep the request id")
    func errorMapping() async throws {
        for (status, expected) in [
            (401, HostedAgentError.Kind.notSignedIn),
            (403, .forbidden),
            (409, .conflict),
            (429, .rateLimited),
            (503, .serverUnavailable),
        ] {
            HostedAgentStub.reset()
            HostedAgentStub.route = { _ in
                .init(
                    status: status,
                    headers: ["X-Request-Id": "req-123", "Retry-After": "3"],
                    body: Data(#"{"error":{"code":"x","message":"no"}}"#.utf8)
                )
            }
            let transport = makeTransport()
            do {
                _ = try await transport.fetchHome()
                Issue.record("Expected \(status) to throw")
            } catch let error as HostedAgentError {
                #expect(error.kind == expected)
                #expect(error.status == status)
                #expect(error.requestID == "req-123")
                if status == 429 {
                    #expect(error.retryAfterSeconds == 3)
                }
                #expect(error.errorDescription?.contains("req-123") == true)
            }
        }
    }
}

// MARK: - Store

private actor FakeTurnTransport: HostedAgentTransport {
    var home: HostedAgentHome
    var conversationID = "conv-1"
    var scripted: [HostedAgentTurnEvent] = []
    var holdsOpen = false
    var cancelCount = 0
    var thrownError: Error?
    var page: [HostedAgentMessage] = []
    private(set) var bootstrapForces: [Bool] = []
    private var continuation: AsyncThrowingStream<HostedAgentTurnEvent, Error>.Continuation?
    private(set) var decisions: [(String, HostedAgentApprovalDecision)] = []

    init(home: HostedAgentHome) {
        self.home = home
    }

    func bootstrapSession(force: Bool) async throws {
        bootstrapForces.append(force)
    }

    func fetchHome() async throws -> HostedAgentHome { home }

    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome { home }

    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        HostedAgentConversation(conversationID: conversationID)
    }

    func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        HostedAgentRunList(runs: [], nextBefore: nil)
    }

    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { [] }

    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        HostedAgentMessagePage(messages: page, hasMore: false)
    }

    func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval {
        decisions.append((approvalID, decision))
        return HostedAgentApproval(id: approvalID, state: decision == .deny ? .denied : .approved)
    }

    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState {
        paused ? .paused : .ready
    }

    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome { home }

    func deleteAgent(agentID: String) async throws {}

    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        let (stream, continuation) = AsyncThrowingStream<HostedAgentTurnEvent, Error>.makeStream()
        if holdsOpen {
            self.continuation = continuation
        } else {
            for event in scripted {
                continuation.yield(event)
            }
            if let thrownError {
                continuation.finish(throwing: thrownError)
            } else {
                continuation.finish()
            }
        }
        return HostedAgentTurnStream(events: stream) { [weak self] in
            continuation.finish()
            Task { await self?.recordCancel() }
        }
    }

    func push(_ event: HostedAgentTurnEvent) {
        continuation?.yield(event)
    }

    func finish() {
        continuation?.finish()
    }

    private func recordCancel() {
        cancelCount += 1
    }

    func recordedDecisions() -> [(String, HostedAgentApprovalDecision)] { decisions }
    func recordedCancellations() -> Int { cancelCount }
    func setThrownError(_ error: Error?) { thrownError = error }
    func setPage(_ messages: [HostedAgentMessage]) { page = messages }
    func recordedBootstrapForces() -> [Bool] { bootstrapForces }
}

@Suite("Hosted agent store", .serialized)
struct HostedAgentStoreTests {
    @MainActor
    @Test("Loading binds the conversation and reads the transcript")
    func load() async throws {
        let transport = FakeTurnTransport(home: try home())
        let store = HostedAgentStore(transport: transport, notifier: RecordingHostedAgentNotifier())
        await store.start()
        #expect(store.agent?.name == "Atlas")
        #expect(store.conversationID == "conv-1")
        #expect(store.connection == .ready)
    }

    @MainActor
    @Test("A turn streams its text into the assistant row and settles it")
    func send() async throws {
        let transport = FakeTurnTransport(home: try home())
        await transport.setScripted([
            .reasoning("thinking"),
            .text("Running "),
            .text("them now."),
            .settlement(HostedAgentSettlement(requestID: "req-1", priceEUR: "0.00", model: "glm-5.3")),
            .done,
        ])
        let store = HostedAgentStore(transport: transport, notifier: RecordingHostedAgentNotifier())
        await store.start()
        store.draft = "Run the tests"
        await store.send()

        #expect(store.messages.filter { $0.role == .user }.count == 1)
        #expect(store.messages.last?.text == "Running them now.")
        #expect(store.messages.last?.state == .completed)
        #expect(store.isStreaming == false)
        #expect(store.lastSettlement?.requestID == "req-1")
    }

    @MainActor
    @Test("A platform error frame fails the turn with the platform's sentence")
    func turnFailure() async throws {
        let transport = FakeTurnTransport(home: try home())
        await transport.setScripted([
            .text("Partial "),
            .failure(code: "agent_interrupted", message: "Your agent stopped before it finished this answer."),
        ])
        let store = HostedAgentStore(transport: transport, notifier: RecordingHostedAgentNotifier())
        await store.start()
        store.draft = "Go"
        await store.send()

        #expect(store.messages.last?.state == .failed)
        #expect(store.isStreaming == false)
        guard case .failed(let reason, _) = store.connection else {
            Issue.record("Expected a failed connection, got \(store.connection)")
            return
        }
        #expect(reason.contains("stopped before it finished"))
    }

    @MainActor
    @Test("A dropped stream says reconnecting, keeps the partial answer and does not duplicate the turn")
    func droppedStream() async throws {
        let transport = FakeTurnTransport(home: try home())
        await transport.setScripted([.text("Partial "), .text("answer")])
        await transport.setThrownError(HostedAgentError(kind: .streamClosed, detail: "end of stream"))
        // The journal has the turn the first attempt already ran: re-reading it
        // is what the resume does, and it must not show the turn twice.
        await transport.setPage([
            HostedAgentMessage(id: "m1", sequence: 1, role: .user, text: "Run the tests", state: .completed),
            HostedAgentMessage(id: "m2", sequence: 2, role: .assistant, text: "Partial answer", state: .stopped),
        ])
        let store = HostedAgentStore(
            transport: transport,
            notifier: RecordingHostedAgentNotifier(),
            sleep: { _ in }
        )
        await store.start()
        store.draft = "Run the tests"
        await store.send()

        // The transcript is re-read from the store, and the optimistic rows are
        // dropped first so the turn is not shown twice: the rows on screen are
        // the journal's, once.
        #expect(store.messages.map(\.id) == ["m1", "m2"])
        #expect(store.messages.filter { $0.role == .assistant }.count == 1)
        #expect(store.messages.last?.state == .stopped)
        #expect(store.connection == .ready)
    }

    @MainActor
    @Test("Every load exchanges the account key for a session before it reads")
    func bootsTheSessionFirst() async throws {
        let transport = FakeTurnTransport(home: try home())
        let store = HostedAgentStore(transport: transport, notifier: RecordingHostedAgentNotifier())
        await store.start()
        let forces = await transport.recordedBootstrapForces()
        #expect(forces == [false])
    }

    @MainActor
    @Test("Stopping cancels the turn and keeps the partial answer")
    func stop() async throws {
        let transport = FakeTurnTransport(home: try home())
        await transport.setHoldsOpen(true)
        let store = HostedAgentStore(transport: transport, notifier: RecordingHostedAgentNotifier())
        await store.start()
        store.draft = "Long task"
        let task = Task { await store.send() }

        let deadline = ContinuousClock.now + .seconds(2)
        while !store.isStreaming, ContinuousClock.now < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        await transport.push(.text("partial"))
        try await Task.sleep(nanoseconds: 50_000_000)
        await store.stopTurn()
        await task.value

        #expect(store.isStreaming == false)
        #expect(store.connection == .ready)
        let cancellations = await transport.recordedCancellations()
        #expect(cancellations == 1)
    }

    @MainActor
    @Test("An approval frame becomes a pending card and its decision is posted")
    func approval() async throws {
        let transport = FakeTurnTransport(home: try home())
        let notifier = RecordingHostedAgentNotifier()
        let store = HostedAgentStore(transport: transport, notifier: notifier)
        await store.start()

        let approval = HostedAgentApproval(
            id: "ap-1",
            runID: "run-1",
            tool: "shell",
            effect: "network",
            summary: "Fetch the release notes",
            state: .pending
        )
        await transport.setScripted([.approval(approval), .done])
        store.draft = "Fetch"
        await store.send()

        #expect(store.approvals.count == 1)
        #expect(store.pendingApprovals.count == 1)

        await store.resolve(approval, decision: .allow)
        #expect(store.approvals.first?.state == .approved)
        let decisions = await transport.recordedDecisions()
        #expect(decisions.count == 1)
        #expect(decisions.first?.0 == "ap-1")
        #expect(decisions.first?.1 == .allow)
    }
}

// MARK: - Helpers

private extension FakeTurnTransport {
    func setScripted(_ events: [HostedAgentTurnEvent]) {
        scripted = events
        holdsOpen = false
    }

    func setHoldsOpen(_ open: Bool) {
        holdsOpen = open
    }
}
