import Foundation
import Observation

// MARK: - Hosted agent store

/// Owns everything the hosted-agent surface shows: the account's one agent, its
/// conversation, the turn in flight, pending approvals, runs and the honest
/// connection state.
///
/// The store is the only writer of `connection`; every screen reads it. A
/// request that fails, a stream that drops and a machine that stops answering
/// all move it, so no badge is ever greener than the last fact. Nothing here
/// guesses a route: each call names the gateway's own.
@MainActor
@Observable
public final class HostedAgentStore {
    // MARK: Public state

    public private(set) var agent: HostedAgent?
    public private(set) var product: HostedAgentProduct?
    public private(set) var kinds: [HostedAgentKind] = []
    public private(set) var defaultKind = "hermes"
    public private(set) var conversationID: String?
    public private(set) var messages: [HostedAgentMessage] = []
    public private(set) var runs: [HostedAgentRun] = []
    public private(set) var approvals: [HostedAgentApproval] = []
    public private(set) var transitions: [HostedAgentTransition] = []
    public private(set) var connection: HostedAgentConnectionState = .idle
    public private(set) var isLoading = false
    public private(set) var isSending = false
    public private(set) var isStreaming = false
    public private(set) var isStopping = false
    public private(set) var isWorkingOnAgent = false
    public private(set) var lastError: String?
    public private(set) var notificationsAuthorized = false
    public private(set) var resolvingApprovalIDs: Set<String> = []

    /// Live assistant text for the active turn. Deltas land here, never in
    /// `messages`, so a 60 Hz stream does not invalidate settled rows.
    public private(set) var liveDraft = ""
    public private(set) var liveReasoning = ""
    /// The newest typed tool event of the active turn (a tool call, a file
    /// change, a security notice).
    public private(set) var lastToolEvent: HostedAgentToolEvent?
    /// The settlement frame of the last finished turn (price and usage the
    /// platform reported), when it sent one.
    public private(set) var lastSettlement: HostedAgentSettlement?

    public var draft = ""
    public var notificationsEnabled = false {
        didSet {
            guard notificationsEnabled, !oldValue else { return }
            Task { await requestNotificationAuthorization() }
        }
    }

    // MARK: Dependencies

    private let transport: any HostedAgentTransport
    private let notifier: any HostedAgentNotifying
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    // MARK: Private state

    private var turnTask: Task<Void, Never>?
    private var turnStream: HostedAgentTurnStream?
    private var notificationActionTask: Task<Void, Never>?
    private var isStarted = false
    private var lastMessageSequence: Int?
    private var notifiedApprovalIDs: Set<String> = []
    private var notifiedRunIDs: Set<String> = []
    /// Set when the turn ended on the platform's own error frame; the row is
    /// settled as failed and the surface says why.
    private var turnFailure: String?

    public init(
        transport: any HostedAgentTransport,
        notifier: any HostedAgentNotifying = RecordingHostedAgentNotifier(),
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) {
        self.transport = transport
        self.notifier = notifier
        self.sleep = sleep
    }

    // MARK: Derived state

    public var pendingApprovals: [HostedAgentApproval] {
        approvals.filter { $0.state == .pending }
    }

    public var activeRun: HostedAgentRun? {
        runs.first(where: { $0.state == .running })
    }

    public var needsAttention: Bool {
        if !pendingApprovals.isEmpty { return true }
        if let agent, agent.health == .notAnswering { return true }
        return false
    }

    public var statusSummary: String {
        if let agent {
            switch agent.state {
            case .ready:
                return pendingApprovals.isEmpty ? "Ready" : "Waiting for your approval"
            case .starting: return "Starting"
            case .checking: return "Checking"
            case .rebuilding: return "Rebuilding"
            case .paused: return agent.billingSuspended ? "Paused by billing" : "Paused"
            case .ending: return "Ending"
            case .needsAttention: return "Needs attention"
            case .unknown: return connection.displayName
            }
        }
        switch connection {
        case .signedOut: return "Sign in to connect"
        case .connecting: return "Connecting"
        case .ready: return "Connected"
        case .streaming: return "Your agent is answering"
        case .reconnecting: return "Reconnecting"
        case .offline: return "Offline"
        case .failed(let reason, _): return reason
        case .idle: return "No agent yet"
        }
    }

    // MARK: Lifecycle

    /// Loads the agent once, binds its conversation and reads the transcript.
    /// Safe to call on every appearance: only the first call performs work.
    public func start() async {
        guard !isStarted else { return }
        isStarted = true
        if notificationsEnabled {
            await requestNotificationAuthorization()
        }
        observeNotificationActions()
        await refreshAll()
    }

    /// Cancels the turn in flight and waits for it to settle.
    ///
    /// There is no stop route: the gateway ends the run when the request it is
    /// streaming to goes away (`internal/chat/agent.go`, the reader-cancelled
    /// branch), so closing the connection is the stop the platform documents.
    public func stopTurn() async {
        guard isStreaming else { return }
        isStopping = true
        defer { isStopping = false }
        turnStream?.cancel()
        await turnTask?.value
    }

    public func refreshAll() async {
        isLoading = true
        lastError = nil
        connection = .connecting
        defer { isLoading = false }

        do {
            let home = try await transport.fetchHome()
            product = home.product
            kinds = home.kinds
            defaultKind = home.defaultKind
            agent = home.agent

            guard let agent = home.agent else {
                messages = []
                runs = []
                approvals = []
                conversationID = nil
                lastMessageSequence = nil
                connection = .idle
                return
            }

            let conversation = try await bindConversation(agent: agent)

            async let loadedRuns = transport.fetchRuns(agentID: agent.id)
            async let loadedTransitions = transport.fetchTransitions(agentID: agent.id)

            try await loadHistory(conversationID: conversation)
            runs = (try await loadedRuns).runs
            transitions = try await loadedTransitions
            connection = .ready
        } catch {
            applyConnectionError(error)
        }
    }

    // MARK: Conversation

    public func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending, let agent else { return }
        guard agent.state.isAcceptingTurns else {
            lastError = "Your agent is \(agent.state.displayName.lowercased())."
            return
        }
        draft = ""
        lastError = nil

        let task = Task { [weak self] in
            guard let self else { return }
            await self.performTurn(text: text, agentID: agent.id, agent: agent)
        }
        turnTask = task
        await task.value
        if turnTask == task {
            turnTask = nil
        }
    }

    /// "Stop" in the surface. Kept for the views that phrase it as a run.
    public func stopActiveRun() async {
        await stopTurn()
    }

    private func performTurn(text: String, agentID: String, agent: HostedAgent) async {
        isSending = true
        let assistantID = "local-assistant-\(UUID().uuidString)"
        let userID = "local-user-\(UUID().uuidString)"
        messages.append(HostedAgentMessage(id: userID, role: .user, text: text, state: .completed))
        messages.append(HostedAgentMessage(id: assistantID, role: .assistant, text: "", state: .streaming))
        liveDraft = ""
        liveReasoning = ""
        lastToolEvent = nil
        turnFailure = nil
        isStreaming = true
        connection = .streaming
        defer {
            isSending = false
            isStreaming = false
            turnStream = nil
        }

        do {
            let conversation = try await bindConversation(agent: agent)
            let turnID = UUID().uuidString
            let model = product?.model ?? "hermes"
            let stream = await transport.turn(
                agentID: agentID,
                conversationID: conversation,
                model: model,
                turnID: turnID,
                text: text
            )
            turnStream = stream

            for try await event in stream.events {
                try Task.checkCancellation()
                await apply(event, agentID: agentID)
            }

            if let turnFailure {
                finishAssistantTurn(id: assistantID, state: .failed)
                connection = .failed(turnFailure, nil)
            } else {
                finishAssistantTurn(id: assistantID, state: .completed)
                connection = .ready
            }
            await refreshRuns(agentID: agentID)
        } catch is CancellationError {
            // The customer's Stop: the partial answer stays, and the platform
            // has already been told by the closed connection.
            finishAssistantTurn(id: assistantID, state: .completed)
            connection = .ready
        } catch {
            finishAssistantTurn(id: assistantID, state: .failed)
            applyConnectionError(error)
        }
    }

    private func finishAssistantTurn(id: String, state: HostedAgentMessageState) {
        if let index = messages.firstIndex(where: { $0.id == id }) {
            if messages[index].text.isEmpty {
                messages[index].text = liveDraft
            }
            messages[index].state = state
        }
        liveDraft = ""
        liveReasoning = ""
    }

    // MARK: Create and lifecycle

    public func createAgent(name: String, purpose: String) async {
        isWorkingOnAgent = true
        lastError = nil
        defer { isWorkingOnAgent = false }
        do {
            let home = try await transport.createAgent(name: name, purpose: purpose)
            product = home.product
            kinds = home.kinds
            defaultKind = home.defaultKind
            agent = home.agent
            connection = .ready
            await reloadConversationIfNeeded()
        } catch {
            applyConnectionError(error)
        }
    }

    public func setPaused(_ paused: Bool) async {
        guard let agent else { return }
        isWorkingOnAgent = true
        defer { isWorkingOnAgent = false }
        do {
            let state = try await transport.setPaused(agentID: agent.id, paused: paused)
            self.agent?.state = state
        } catch {
            applyConnectionError(error)
        }
    }

    public func rebuild(note: String = "") async {
        guard let agent else { return }
        isWorkingOnAgent = true
        defer { isWorkingOnAgent = false }
        do {
            let home = try await transport.rebuild(agentID: agent.id, note: note)
            product = home.product
            kinds = home.kinds
            defaultKind = home.defaultKind
            self.agent = home.agent
            await reloadConversationIfNeeded()
        } catch {
            applyConnectionError(error)
        }
    }

    public func deleteAgent() async {
        guard let agent else { return }
        isWorkingOnAgent = true
        defer { isWorkingOnAgent = false }
        do {
            try await transport.deleteAgent(agentID: agent.id)
            self.agent = nil
            messages = []
            runs = []
            approvals = []
            conversationID = nil
            lastMessageSequence = nil
            connection = .idle
        } catch {
            applyConnectionError(error)
        }
    }

    public func resolve(_ approval: HostedAgentApproval, decision: HostedAgentApprovalDecision) async {
        guard let agent else { return }
        guard !resolvingApprovalIDs.contains(approval.id) else { return }
        resolvingApprovalIDs.insert(approval.id)
        defer { resolvingApprovalIDs.remove(approval.id) }
        do {
            let resolved = try await transport.decideApproval(
                agentID: agent.id,
                approvalID: approval.id,
                decision: decision
            )
            applyApproval(resolved)
            notifiedApprovalIDs.insert(resolved.id)
        } catch {
            lastError = (error as? HostedAgentError)?.errorDescription ?? error.localizedDescription
        }
    }

    public func requestNotificationAuthorization() async {
        let granted = await notifier.requestAuthorization()
        notificationsAuthorized = granted
        if notificationsEnabled != granted {
            notificationsEnabled = granted
        }
    }

    // MARK: Conversation binding

    /// Binds the conversation the agent is talked to in. The route is
    /// idempotent: the same agent gets the same conversation back.
    @discardableResult
    private func bindConversation(agent: HostedAgent) async throws -> String {
        if let conversationID, !conversationID.isEmpty {
            return conversationID
        }
        let bound = try await transport.bindConversation(agentID: agent.id)
        conversationID = bound.conversationID
        if self.agent?.conversationID == nil {
            self.agent?.conversationID = bound.conversationID
        }
        return bound.conversationID
    }

    private func reloadConversationIfNeeded() async {
        guard let agent else { return }
        do {
            let conversation = try await bindConversation(agent: agent)
            try await loadHistory(conversationID: conversation)
            runs = try await transport.fetchRuns(agentID: agent.id).runs
            connection = .ready
        } catch {
            applyConnectionError(error)
        }
    }

    /// Reads the transcript from the conversation store, from the last message
    /// the surface holds. The cursor is the same `?after=` the console uses, so
    /// a reconnect costs one page and never re-renders what is on screen.
    private func loadHistory(conversationID: String) async throws {
        var attempt = 0
        while true {
            do {
                let page = try await transport.fetchMessages(
                    conversationID: conversationID,
                    after: lastMessageSequence
                )
                merge(messages: page.messages)
                connection = .ready
                return
            } catch let error as HostedAgentError where error.isRetryable {
                attempt += 1
                guard attempt <= 4, !Task.isCancelled else { throw error }
                let seconds = min(15.0, pow(2.0, Double(attempt - 1)))
                connection = .reconnecting(
                    attempt: attempt,
                    retryInSeconds: Int(seconds.rounded())
                )
                try await sleep(seconds)
            }
        }
    }

    private func merge(messages page: [HostedAgentMessage]) {
        var known = Set(messages.map(\.id))
        for message in page {
            guard message.state != .superseded else { continue }
            if message.sequence > 0 {
                lastMessageSequence = max(lastMessageSequence ?? 0, message.sequence)
            }
            guard !known.contains(message.id) else { continue }
            known.insert(message.id)
            messages.append(message)
        }
    }

    private func refreshRuns(agentID: String) async {
        do {
            runs = try await transport.fetchRuns(agentID: agentID).runs
            transitions = try await transport.fetchTransitions(agentID: agentID)
        } catch {
            // A run list that cannot be read is not a reason to fail the turn;
            // the next refresh reads it again.
        }
    }

    // MARK: Event handling

    private func apply(_ event: HostedAgentTurnEvent, agentID: String) async {
        switch event {
        case .text(let text):
            liveDraft.append(text)
            if connection != .streaming { connection = .streaming }

        case .reasoning(let text):
            liveReasoning.append(text)

        case .tool(let toolEvent):
            lastToolEvent = toolEvent

        case .approval(let approval):
            applyApproval(approval)
            await postApprovalNotificationIfNeeded(approval)

        case .approvalResolved(let approval):
            applyApproval(approval)

        case .usage, .settlement, .finished, .done:
            if case .settlement(let settled) = event {
                lastSettlement = settled
            }

        case .notice(_, let message):
            await notify(
                kind: .needsAttention,
                title: "Your agent needs attention",
                body: message
            )

        case .failure(let code, let message):
            // The platform's own error frame ends the turn: the row fails with
            // the sentence it sent, and the surface is not told the network
            // dropped when the platform answered.
            turnFailure = message.isEmpty ? code : message
            lastError = turnFailure

        case .unsupported:
            break
        }
    }

    private func applyApproval(_ approval: HostedAgentApproval) {
        if let index = approvals.firstIndex(where: { $0.id == approval.id }) {
            approvals[index] = approval
        } else {
            approvals.append(approval)
        }
    }

    private func applyConnectionError(_ error: Error) {
        guard let agentError = error as? HostedAgentError else {
            lastError = error.localizedDescription
            connection = .failed(error.localizedDescription, nil)
            return
        }
        lastError = agentError.errorDescription
        switch agentError.kind {
        case .notSignedIn:
            connection = .signedOut
        case .forbidden:
            if agentError.code == "account_suspended" {
                connection = .signedOut
            } else {
                connection = .failed(
                    agentError.errorDescription ?? "This account may not do that right now.",
                    agentError.requestID
                )
            }
        case .offline, .serverUnavailable, .rateLimited, .streamClosed:
            connection = .offline
        case .paymentRequired, .notFound, .conflict, .gone, .invalidResponse, .turn:
            connection = .failed(agentError.errorDescription ?? "Something went wrong.", agentError.requestID)
        }
    }

    // MARK: Notifications

    private func observeNotificationActions() {
        guard notificationActionTask == nil else { return }
        notificationActionTask = Task { [weak self] in
            let notifications = NotificationCenter.default.notifications(
                named: HostedAgentNotificationAction.decisionNotification
            )
            for await note in notifications {
                guard let self else { return }
                guard let userInfo = note.userInfo,
                      let approvalID = HostedAgentNotificationAction.approvalID(from: userInfo),
                      let raw = userInfo["decision"] as? String,
                      let decision = HostedAgentApprovalDecision(rawValue: raw) else {
                    continue
                }
                if let approval = approvals.first(where: { $0.id == approvalID }) {
                    await resolve(approval, decision: decision)
                } else {
                    await refreshAll()
                    if let approval = approvals.first(where: { $0.id == approvalID }) {
                        await resolve(approval, decision: decision)
                    }
                }
            }
        }
    }

    private func postApprovalNotificationIfNeeded(_ approval: HostedAgentApproval) async {
        guard notificationsEnabled, !notifiedApprovalIDs.contains(approval.id) else { return }
        notifiedApprovalIDs.insert(approval.id)
        let body = approval.summary.isEmpty ? "Open ZDR.sh to review it." : approval.summary
        await notifier.deliver(
            HostedAgentNotification(
                id: "approval-\(approval.id)",
                kind: .approvalRequested,
                title: "Your agent needs approval",
                body: body,
                agentID: agent?.id ?? "",
                approvalID: approval.id
            )
        )
    }

    private func notify(kind: HostedAgentNotification.Kind, title: String, body: String, approvalID: String? = nil) async {
        guard notificationsEnabled else { return }
        let identifier = approvalID ?? UUID().uuidString
        let key = "\(kind.rawValue)-\(identifier)"
        if kind == .approvalRequested || kind == .needsAttention {
            guard notifiedApprovalIDs.insert(key).inserted else { return }
        }
        await notifier.deliver(
            HostedAgentNotification(
                id: key,
                kind: kind,
                title: title,
                body: body,
                agentID: agent?.id ?? "",
                approvalID: approvalID
            )
        )
    }

    /// Applies a push payload. The platform's agent events use the same frame
    /// shapes the stream carries, so a push is not a second contract.
    @discardableResult
    public func handleRemoteNotification(userInfo: [AnyHashable: Any]) -> Bool {
        guard JSONSerialization.isValidJSONObject(userInfo),
              let data = try? JSONSerialization.data(withJSONObject: userInfo),
              let text = String(data: data, encoding: .utf8) else {
            return false
        }
        let frame = HostedAgentSSEFrame(
            event: userInfo["type"] as? String ?? "",
            data: text
        )
        guard let event = HostedAgentTurnFrameDecoder.event(for: frame) else {
            return false
        }
        Task { await apply(event, agentID: agent?.id ?? "") }
        return true
    }
}
