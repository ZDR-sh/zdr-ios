import Foundation
import Observation
import os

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
    /// The deployment's default kind, as the home response named it. Empty
    /// until a home response has answered; never a client-side guess.
    public private(set) var defaultKind = ""
    /// The agent's settings, read on demand from GET /api/agents/{id}/settings.
    public private(set) var settings: HostedAgentSettings?
    public private(set) var isLoadingSettings = false
    public private(set) var isSavingSettings = false
    public private(set) var settingsError: String?
    /// The newest `run.started` handshake, when the stream relayed it.
    public private(set) var lastRunStarted: HostedAgentRunStarted?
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
    public private(set) var isAuthorizingApprovalIDs: Set<String> = []
    public private(set) var resolvingApprovalIDs: Set<String> = []
    /// Approval identifiers carrying a notification Allow/Deny action that has
    /// not reached the platform yet. Observable so the approval row can show
    /// the pending decision instead of dropping it silently.
    public private(set) var pendingApprovalDecisionIDs: Set<String> = []

    @ObservationIgnored public var onTurnCompleted: (@MainActor @Sendable (_ agentName: String, _ turnID: String) -> Void)?
    @ObservationIgnored public var onApprovalRequested: (@MainActor @Sendable (_ agentName: String, _ approval: HostedAgentApproval) -> Void)?
    @ObservationIgnored public var onTelemetryError: (@MainActor (_ category: ZDRTelemetryCategory, _ errorCode: String, _ summary: String, _ context: [String: ZDRTelemetryContextValue]) -> Void)?
    /// Whether the app is signed in with a ZDR.sh account session. The hosted
    /// agent routes authenticate with that session; when this is false a 401
    /// is the expected signed-out state and must not be reported as an auth
    /// failure.
    @ObservationIgnored public var isSignedInWithAccountKey = true
    /// Wired by the coordinator so the "Alerts on this device" toggle writes
    /// the coordinator's notification preferences (the real delivery gate)
    /// instead of asking this store's notifier for authorization. `nil` keeps
    /// the store self-contained for package tests and previews.
    @ObservationIgnored public var onNotificationsEnabledChanged: (@MainActor @Sendable (Bool) async -> Void)?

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
            guard !suppressNotificationAuthorizationRequest else { return }
            guard notificationsEnabled != oldValue else { return }
            if let onNotificationsEnabledChanged {
                let enabled = notificationsEnabled
                Task { await onNotificationsEnabledChanged(enabled) }
            } else if notificationsEnabled {
                Task { await requestNotificationAuthorization() }
            }
        }
    }

    internal func syncNotificationsEnabled(_ enabled: Bool, authorized: Bool) {
        suppressNotificationAuthorizationRequest = true
        defer { suppressNotificationAuthorizationRequest = false }
        notificationsAuthorized = authorized
        notificationsEnabled = enabled
    }

    // MARK: Dependencies

    private let transport: any HostedAgentTransport
    private let notifier: any HostedAgentNotifying
    private let approvalAuthorizer: (@MainActor @Sendable (HostedAgentApproval) async -> Bool)?
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let approvalDecisionInbox: HostedAgentApprovalDecisionInbox

    // MARK: Private state

    private struct ActiveTasks: Sendable {
        var turnTask: Task<Void, Never>?
        var turnStream: HostedAgentTurnStream?
        var notificationActionTask: Task<Void, Never>?
        var lifecycleTask: Task<Void, Never>?
        var streamFlushTask: Task<Void, Never>?

        mutating func cancelAll() {
            turnStream?.cancel()
            turnStream = nil
            turnTask?.cancel()
            turnTask = nil
            notificationActionTask?.cancel()
            notificationActionTask = nil
            lifecycleTask?.cancel()
            lifecycleTask = nil
            streamFlushTask?.cancel()
            streamFlushTask = nil
        }
    }

    @ObservationIgnored private let activeTasks = OSAllocatedUnfairLock(initialState: ActiveTasks())
    @ObservationIgnored private let streamCoalesceNanoseconds: UInt64
    @ObservationIgnored private var pendingLiveDraftBuffer = ""
    @ObservationIgnored private var pendingLiveReasoningBuffer = ""
    @ObservationIgnored private var streamFlushTaskID: UInt64 = 0
    @ObservationIgnored private var burnGeneration: UInt64 = 0
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var lastMessageSequence: Int?
    @ObservationIgnored private var notifiedApprovalIDs: Set<String> = []
    @ObservationIgnored private var notifiedRunIDs: Set<String> = []
    @ObservationIgnored private var pendingApprovalDecisions: [HostedAgentPendingApprovalDecision] = []
    @ObservationIgnored private var isDrainingApprovalDecisions = false
    @ObservationIgnored private var suppressNotificationAuthorizationRequest = false
    /// Set when the turn ended on the platform's own error frame; the row is
    /// settled as failed and the surface says why.
    @ObservationIgnored private var turnFailure: String?

    public init(
        transport: any HostedAgentTransport,
        notifier: any HostedAgentNotifying = RecordingHostedAgentNotifier(),
        approvalAuthorizer: (@MainActor @Sendable (HostedAgentApproval) async -> Bool)? = nil,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        },
        streamCoalesceNanoseconds: UInt64 = 16_000_000,
        approvalDecisionInbox: HostedAgentApprovalDecisionInbox = .shared
    ) {
        self.transport = transport
        self.notifier = notifier
        self.approvalAuthorizer = approvalAuthorizer
        self.sleep = sleep
        self.streamCoalesceNanoseconds = max(1_000_000, streamCoalesceNanoseconds)
        self.approvalDecisionInbox = approvalDecisionInbox
    }

    deinit {
        activeTasks.withLock { $0.cancelAll() }
    }

    // MARK: Derived state

    public var pendingApprovals: [HostedAgentApproval] {
        approvals.filter { $0.state == .pending }
    }

    /// The kind row the home response carries for the agent's runtime.
    public var currentKind: HostedAgentKind? {
        guard let agent else { return nil }
        return kinds.first(where: { $0.id == agent.kind })
    }

    /// Whether the runtime advertises the approval contract. zdrAgent never
    /// pauses for approvals (it omits `agentkit.approvals.v1`), so its surface
    /// must not offer an approval the machine cannot ask for. Only the kind's
    /// advertised capabilities count; a missing acknowledgement is "no".
    public var approvalsAdvertised: Bool {
        currentKind?.advertisesApprovals == true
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
        switch connection {
        case .signedOut:
            return "Sign in to connect"
        case .offline:
            return "Offline"
        case .reconnecting:
            return "Reconnecting"
        case .failed(let reason, _):
            return reason
        case .streaming:
            return "Your agent is answering"
        case .connecting, .ready, .idle:
            break
        }
        if let agent {
            if agent.health == .notAnswering {
                return "Needs attention"
            }
            switch agent.state {
            case .ready:
                return approvalsAdvertised && !pendingApprovals.isEmpty
                    ? "Waiting for your approval"
                    : "Ready"
            case .starting: return "Starting"
            case .checking: return "Checking"
            case .rebuilding: return "Rebuilding"
            case .paused: return "Paused"
            case .ending: return "Ending"
            case .needsAttention: return "Needs attention"
            case .unknown: return connection.displayName
            }
        }
        switch connection {
        case .connecting: return "Connecting"
        case .ready: return "Connected"
        case .idle: return "No agent yet"
        default: return connection.displayName
        }
    }

    // MARK: Lifecycle

    /// The kind a create should ask for: the deployment's declared default,
    /// or the first startable kind the same home response listed. Never a
    /// client-side constant.
    private func resolvedDefaultKind(from home: HostedAgentHome) -> String {
        let declared = home.defaultKind.trimmingCharacters(in: .whitespacesAndNewlines)
        if !declared.isEmpty { return declared }
        return home.kinds.first(where: { $0.available })?.id ?? home.kinds.first?.id ?? ""
    }

    /// Loads the agent once, binds its conversation and reads the transcript.
    /// Safe to call on every appearance: only the first call performs work.
    public func start() async {
        guard !isStarted else { return }
        isStarted = true
        if notificationsEnabled, onNotificationsEnabledChanged == nil {
            await requestNotificationAuthorization()
        }
        observeNotificationActions()
        claimPendingApprovalDecisionsFromInbox()
        await refreshAll()
        await drainPendingApprovalDecisions(refreshUnknown: false)
    }

    /// Refreshes the hosted agent surface on reopen when idle so stale data and
    /// prior transient errors recover automatically without canceling active streams.
    public func refreshIfIdle() async {
        guard !isLoading, !isSending, !isStreaming, !isStopping, !isWorkingOnAgent else {
            return
        }
        if !isStarted {
            await start()
        } else {
            await refreshAll()
        }
    }

    /// Cancels all active tasks and wipes all hosted agent state for Burn / sign-out.
    public func resetForBurn() {
        burnGeneration &+= 1
        activeTasks.withLock { $0.cancelAll() }
        resetPendingStreamBuffers()
        isStarted = false
        agent = nil
        product = nil
        kinds = []
        defaultKind = ""
        settings = nil
        settingsError = nil
        lastRunStarted = nil
        conversationID = nil
        messages = []
        runs = []
        approvals = []
        transitions = []
        resetPendingStreamBuffers()
        liveDraft = ""
        liveReasoning = ""
        draft = ""
        lastToolEvent = nil
        lastSettlement = nil
        lastError = nil
        turnFailure = nil
        lastMessageSequence = nil
        notifiedApprovalIDs.removeAll()
        notifiedRunIDs.removeAll()
        isAuthorizingApprovalIDs.removeAll()
        resolvingApprovalIDs.removeAll()
        pendingApprovalDecisions.removeAll()
        pendingApprovalDecisionIDs.removeAll()
        approvalDecisionInbox.removeAll()
        isLoading = false
        isSending = false
        isStreaming = false
        isStopping = false
        isWorkingOnAgent = false
        connection = .signedOut
        let transport = self.transport
        Task {
            await transport.resetSessionForBurn()
        }
    }

    /// Populates deterministic preview state for QA scenes with zero network calls.
    public func applyQAPreviewState(
        agent: HostedAgent?,
        product: HostedAgentProduct? = nil,
        kinds: [HostedAgentKind] = [],
        defaultKind: String = "",
        settings: HostedAgentSettings? = nil,
        conversationID: String? = nil,
        messages: [HostedAgentMessage] = [],
        runs: [HostedAgentRun] = [],
        approvals: [HostedAgentApproval] = [],
        transitions: [HostedAgentTransition] = [],
        connection: HostedAgentConnectionState = .ready
    ) {
        self.isStarted = true
        self.agent = agent
        self.product = product
        self.kinds = kinds
        self.defaultKind = defaultKind.isEmpty
            ? (kinds.first(where: { $0.available })?.id ?? kinds.first?.id ?? "")
            : defaultKind
        self.settings = settings
        self.settingsError = nil
        self.lastRunStarted = nil
        self.conversationID = conversationID ?? agent?.conversationID
        self.messages = messages
        self.runs = runs
        self.approvals = approvals
        self.transitions = transitions
        self.connection = connection
        self.lastMessageSequence = messages.map(\.sequence).max()
        self.lastError = nil
        self.isLoading = false
        self.isSending = false
        self.isStreaming = false
        self.isStopping = false
        self.isWorkingOnAgent = false
        resetPendingStreamBuffers()
        self.liveDraft = ""
        self.liveReasoning = ""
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
        let (stream, task) = activeTasks.withLock { ($0.turnStream, $0.turnTask) }
        if let stream {
            stream.cancel()
        } else {
            task?.cancel()
        }
        await task?.value
    }

    public func refreshAll() async {
        let generation = burnGeneration
        isLoading = true
        lastError = nil
        connection = .connecting
        defer {
            if burnGeneration == generation {
                isLoading = false
            }
        }

        do {
            try await transport.bootstrapSession(force: false)
            guard burnGeneration == generation else { return }
            let home: HostedAgentHome
            do {
                home = try await transport.fetchHome()
            } catch let error as HostedAgentError where error.kind == .notSignedIn {
                guard burnGeneration == generation else { return }
                try await transport.bootstrapSession(force: true)
                guard burnGeneration == generation else { return }
                home = try await transport.fetchHome()
            }
            guard burnGeneration == generation else { return }
            let previousAgentID = self.agent?.id
            product = home.product
            kinds = home.kinds
            defaultKind = resolvedDefaultKind(from: home)
            agent = home.agent
            if let newAgent = home.agent,
               let previousAgentID,
               previousAgentID != newAgent.id {
                conversationID = nil
                messages = []
                lastMessageSequence = nil
                approvals = []
                notifiedApprovalIDs.removeAll()
                settings = nil
                settingsError = nil
                lastRunStarted = nil
            }

            guard let agent = home.agent else {
                stopLifecyclePolling()
                messages = []
                runs = []
                approvals = []
                transitions = []
                conversationID = nil
                lastMessageSequence = nil
                connection = .idle
                claimPendingApprovalDecisionsFromInbox()
                return
            }

            let conversation = try await bindConversation(agent: agent)
            guard burnGeneration == generation else { return }

            async let loadedRuns = transport.fetchRuns(agentID: agent.id)
            async let loadedTransitions = transport.fetchTransitions(agentID: agent.id)

            try await loadHistory(conversationID: conversation)
            let fetchedRuns = (try await loadedRuns).runs
            let fetchedTransitions = try await loadedTransitions
            guard burnGeneration == generation else { return }
            runs = fetchedRuns
            transitions = fetchedTransitions
            connection = .ready
            startLifecyclePollingIfNeeded()
            claimPendingApprovalDecisionsFromInbox()
            await drainPendingApprovalDecisions(refreshUnknown: false)
        } catch {
            guard burnGeneration == generation else { return }
            applyConnectionError(error)
        }
    }

    private func stopLifecyclePolling() {
        activeTasks.withLock {
            $0.lifecycleTask?.cancel()
            $0.lifecycleTask = nil
        }
    }

    /// Polls `GET /api/agents` while the platform is still provisioning the
    /// machine (`.starting`, `.checking`, `.rebuilding`) until it reaches a
    /// settled state or the store is torn down / burned.
    private func startLifecyclePollingIfNeeded() {
        guard agent?.state.isProvisioning == true else {
            stopLifecyclePolling()
            return
        }
        let alreadyPolling = activeTasks.withLock { $0.lifecycleTask != nil }
        guard !alreadyPolling else { return }
        let generation = burnGeneration
        let task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    try await self.sleep(3.0)
                } catch {
                    break
                }
                guard !Task.isCancelled, self.burnGeneration == generation else { break }
                await self.pollLifecycleOnce(generation: generation)
                if self.burnGeneration != generation
                    || self.connection == .signedOut
                    || self.agent?.state.isProvisioning != true {
                    break
                }
            }
            if let self {
                self.activeTasks.withLock { $0.lifecycleTask = nil }
            }
        }
        activeTasks.withLock { $0.lifecycleTask = task }
    }

    private func pollLifecycleOnce(generation: UInt64) async {
        let previousState = agent?.state
        do {
            let home = try await transport.fetchHome()
            guard burnGeneration == generation else { return }
            let previousAgentID = self.agent?.id
            product = home.product
            kinds = home.kinds
            defaultKind = resolvedDefaultKind(from: home)
            agent = home.agent
            if let newAgent = home.agent,
               let previousAgentID,
               previousAgentID != newAgent.id {
                conversationID = nil
                messages = []
                lastMessageSequence = nil
                approvals = []
                notifiedApprovalIDs.removeAll()
                settings = nil
                settingsError = nil
                lastRunStarted = nil
            }
            if home.agent == nil {
                transitions = []
                connection = .idle
                stopLifecyclePolling()
            } else if previousState != .ready, home.agent?.state == .ready {
                stopLifecyclePolling()
                await refreshAll()
            }
        } catch let error as HostedAgentError where error.kind == .notSignedIn
            || (error.kind == .forbidden && error.code == "account_suspended") {
            guard burnGeneration == generation else { return }
            stopLifecyclePolling()
            applyConnectionError(error)
        } catch {
            // Transient poll failure leaves the last confirmed state visible.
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
        activeTasks.withLock { $0.turnTask = task }
        await task.value
        activeTasks.withLock {
            if $0.turnTask == task {
                $0.turnTask = nil
            }
        }
    }

    /// "Stop" in the surface. Kept for the views that phrase it as a run.
    public func stopActiveRun() async {
        await stopTurn()
    }

    private func performTurn(text: String, agentID: String, agent: HostedAgent) async {
        let generation = burnGeneration
        isSending = true
        let turnID = UUID().uuidString
        let assistantID = "local-assistant-\(turnID)"
        let userID = "local-user-\(turnID)"
        messages.append(
            HostedAgentMessage(
                id: userID,
                turnID: turnID,
                role: .user,
                text: text,
                state: .completed
            )
        )
        resetPendingStreamBuffers()
        liveDraft = ""
        liveReasoning = ""
        lastToolEvent = nil
        turnFailure = nil
        isStreaming = true
        connection = .streaming
        defer {
            if burnGeneration == generation {
                isSending = false
                isStreaming = false
                activeTasks.withLock { $0.turnStream = nil }
            }
        }

        do {
            try Task.checkCancellation()
            let conversation = try await bindConversation(agent: agent)
            try Task.checkCancellation()
            guard burnGeneration == generation else { return }
            // The product's model is the deployment default the platform
            // named. When it named none, send no model at all; the transport
            // omits the field so the platform chooses, never "hermes".
            let model = product?.model.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let stream = await transport.turn(
                agentID: agentID,
                conversationID: conversation,
                model: model,
                turnID: turnID,
                text: text
            )
            if Task.isCancelled {
                stream.cancel()
                throw CancellationError()
            }
            guard burnGeneration == generation else {
                stream.cancel()
                return
            }
            activeTasks.withLock { $0.turnStream = stream }

            var sawDoneEvent = false
            var sawStoppedEvent = false
            for try await event in stream.events {
                try Task.checkCancellation()
                guard burnGeneration == generation else {
                    stream.cancel()
                    return
                }
                if case .done = event {
                    sawDoneEvent = true
                }
                if case .stopped = event {
                    sawStoppedEvent = true
                }
                await apply(event, agentID: agentID)
            }

            guard burnGeneration == generation else { return }
            if let turnFailure {
                finishAssistantTurn(id: assistantID, turnID: turnID, state: .failed)
                connection = .failed(turnFailure, nil)
            } else if sawStoppedEvent || (isStopping && !sawDoneEvent) {
                // A stopped run is not a failure. zdrAgent reports a caller
                // stop as `run.failed code=stopped`; the row keeps any partial
                // answer and settles as stopped, with the surface still Ready.
                finishAssistantTurn(id: assistantID, turnID: turnID, state: .stopped)
                connection = .ready
            } else {
                finishAssistantTurn(id: assistantID, turnID: turnID, state: .completed)
                connection = .ready
            }
            await refreshRuns(agentID: agentID, generation: generation)
        } catch is CancellationError {
            guard burnGeneration == generation else { return }
            // The customer's Stop: the partial answer stays marked stopped,
            // matching the gateway's reader-cancelled run state.
            finishAssistantTurn(id: assistantID, turnID: turnID, state: .stopped)
            connection = .ready
        } catch let error as HostedAgentError where error.kind == .streamClosed {
            guard burnGeneration == generation else { return }
            await resyncAfterDroppedStream(assistantID: assistantID, turnID: turnID, generation: generation)
        } catch {
            guard burnGeneration == generation else { return }
            finishAssistantTurn(id: assistantID, turnID: turnID, state: .failed)
            applyConnectionError(error)
        }
    }

    /// Reconciles the transcript with the server after a dropped SSE stream:
    /// keeps the partial answer marked stopped, shows reconnecting while
    /// re-reading authoritative rows, and drops optimistic local rows only
    /// after the server page succeeds so an offline retry never erases text.
    private func resyncAfterDroppedStream(
        assistantID: String,
        turnID: String,
        generation: UInt64
    ) async {
        finishAssistantTurn(id: assistantID, turnID: turnID, state: .stopped)
        guard let agent else {
            connection = .offline
            return
        }
        for attempt in 1...3 {
            guard burnGeneration == generation, !Task.isCancelled else { return }
            connection = .reconnecting(attempt: attempt, retryInSeconds: Int(pow(2.0, Double(attempt - 1))))
            do {
                let conversation = try await bindConversation(agent: agent)
                guard burnGeneration == generation else { return }
                try await loadHistory(
                    conversationID: conversation,
                    dropLocalRowsOnSuccess: true,
                    maxAttempts: 1
                )
                guard burnGeneration == generation else { return }
                connection = .ready
                return
            } catch let error as HostedAgentError where error.isRetryable && attempt < 3 {
                try? await sleep(Double(attempt))
            } catch {
                guard burnGeneration == generation else { return }
                applyConnectionError(error)
                return
            }
        }
    }

    private func finishAssistantTurn(id: String, turnID: String, state: HostedAgentMessageState) {
        flushPendingStreamDeltas()
        let settledText = liveDraft
        if !settledText.isEmpty || state == .failed || state == .stopped {
            messages.append(
                HostedAgentMessage(
                    id: id,
                    turnID: turnID,
                    role: .assistant,
                    text: settledText,
                    state: state
                )
            )
        }
        resetPendingStreamBuffers()
        liveDraft = ""
        liveReasoning = ""
        if state == .completed && !settledText.isEmpty {
            onTurnCompleted?(agent?.name ?? "Hosted agent", turnID)
        }
    }

    // MARK: Create and lifecycle

    public func createAgent(name: String, purpose: String) async {
        let generation = burnGeneration
        isWorkingOnAgent = true
        lastError = nil
        defer {
            if burnGeneration == generation {
                isWorkingOnAgent = false
            }
        }
        do {
            // Create with the kind the deployment's home response named as its
            // default. The gateway accepts `kind` as optional; an empty value
            // is omitted by the transport so an older gateway keeps its own
            // default.
            let kind = defaultKind.trimmingCharacters(in: .whitespacesAndNewlines)
            let home = try await transport.createAgent(
                name: name,
                purpose: purpose,
                kind: kind.isEmpty ? nil : kind
            )
            guard burnGeneration == generation else { return }
            let previousAgentID = self.agent?.id
            product = home.product
            kinds = home.kinds
            defaultKind = resolvedDefaultKind(from: home)
            agent = home.agent
            if let newAgent = home.agent,
               let previousAgentID,
               previousAgentID != newAgent.id {
                conversationID = nil
                messages = []
                lastMessageSequence = nil
                approvals = []
                notifiedApprovalIDs.removeAll()
                settings = nil
                settingsError = nil
                lastRunStarted = nil
            }
            connection = .ready
            await reloadConversationIfNeeded()
            guard burnGeneration == generation else { return }
            startLifecyclePollingIfNeeded()
        } catch {
            guard burnGeneration == generation else { return }
            applyConnectionError(error)
        }
    }

    public func setPaused(_ paused: Bool) async {
        guard let agent else { return }
        let generation = burnGeneration
        isWorkingOnAgent = true
        defer {
            if burnGeneration == generation {
                isWorkingOnAgent = false
            }
        }
        do {
            let state = try await transport.setPaused(agentID: agent.id, paused: paused)
            guard burnGeneration == generation else { return }
            self.agent?.state = state
        } catch {
            guard burnGeneration == generation else { return }
            applyConnectionError(error)
        }
    }

    public func rebuild(note: String = "") async {
        guard let agent else { return }
        let generation = burnGeneration
        isWorkingOnAgent = true
        defer {
            if burnGeneration == generation {
                isWorkingOnAgent = false
            }
        }
        do {
            let home = try await transport.rebuild(agentID: agent.id, note: note)
            guard burnGeneration == generation else { return }
            product = home.product
            kinds = home.kinds
            defaultKind = resolvedDefaultKind(from: home)
            self.agent = home.agent
            conversationID = nil
            messages = []
            lastMessageSequence = nil
            approvals = []
            notifiedApprovalIDs.removeAll()
            settings = nil
            settingsError = nil
            lastRunStarted = nil
            await reloadConversationIfNeeded()
            guard burnGeneration == generation else { return }
            startLifecyclePollingIfNeeded()
        } catch {
            guard burnGeneration == generation else { return }
            applyConnectionError(error)
        }
    }

    public func deleteAgent() async {
        guard let agent else { return }
        let generation = burnGeneration
        isWorkingOnAgent = true
        defer {
            if burnGeneration == generation {
                isWorkingOnAgent = false
            }
        }
        do {
            try await transport.deleteAgent(agentID: agent.id)
            guard burnGeneration == generation else { return }
            stopLifecyclePolling()
            self.agent = nil
            messages = []
            runs = []
            approvals = []
            transitions = []
            conversationID = nil
            lastMessageSequence = nil
            notifiedApprovalIDs.removeAll()
            settings = nil
            settingsError = nil
            lastRunStarted = nil
            connection = .idle
        } catch {
            guard burnGeneration == generation else { return }
            applyConnectionError(error)
        }
    }

    // MARK: Agent settings

    /// Reads GET /api/agents/{id}/settings on demand (the settings screen's
    /// appearance or a pull to refresh). The whole answer is kept, so a save
    /// can render exactly what the platform stored.
    public func loadSettings(force: Bool = false) async {
        guard let agent else { return }
        if settings != nil, !force { return }
        let generation = burnGeneration
        let agentID = agent.id
        isLoadingSettings = true
        settingsError = nil
        defer {
            if burnGeneration == generation {
                isLoadingSettings = false
            }
        }
        do {
            let loaded = try await transport.fetchAgentSettings(agentID: agentID)
            guard burnGeneration == generation, self.agent?.id == agentID else { return }
            settings = loaded
        } catch {
            guard burnGeneration == generation else { return }
            settingsError = settingsErrorMessage(error)
        }
    }

    /// Sends PATCH /api/agents/{id}/settings with only the edited fields and
    /// applies the platform's whole answer. Returns whether the change landed.
    @discardableResult
    public func updateSettings(_ patch: HostedAgentSettingsPatch) async -> Bool {
        guard let agent, !patch.isEmpty else { return false }
        let generation = burnGeneration
        let agentID = agent.id
        isSavingSettings = true
        settingsError = nil
        defer {
            if burnGeneration == generation {
                isSavingSettings = false
            }
        }
        do {
            let updated = try await transport.updateAgentSettings(agentID: agentID, patch: patch)
            guard burnGeneration == generation, self.agent?.id == agentID else { return false }
            settings = updated
            return true
        } catch {
            guard burnGeneration == generation else { return false }
            settingsError = settingsErrorMessage(error)
            return false
        }
    }

    /// A rejected setting (400) carries the platform's own sentence about the
    /// field; the generic "unreadable answer" wording would hide it.
    private func settingsErrorMessage(_ error: Error) -> String {
        guard let agentError = error as? HostedAgentError else {
            return error.localizedDescription
        }
        if agentError.status == 400, let detail = agentError.detail, !detail.isEmpty {
            return detail
        }
        return agentError.errorDescription ?? error.localizedDescription
    }

    public func clearSettingsError() {
        settingsError = nil
    }

    private enum ApprovalResolutionOutcome: Sendable {
        case resolved
        case cancelled
        case failed
        case skipped
    }

    @discardableResult
    public func resolve(_ approval: HostedAgentApproval, decision: HostedAgentApprovalDecision) async -> Bool {
        await resolveApproval(approval, decision: decision) == .resolved
    }

    private func resolveApproval(
        _ approval: HostedAgentApproval,
        decision: HostedAgentApprovalDecision
    ) async -> ApprovalResolutionOutcome {
        guard let agent else { return .skipped }
        guard !resolvingApprovalIDs.contains(approval.id),
              !isAuthorizingApprovalIDs.contains(approval.id) else { return .skipped }
        let generation = burnGeneration

        if decision != .deny, let approvalAuthorizer {
            isAuthorizingApprovalIDs.insert(approval.id)
            let authorized = await approvalAuthorizer(approval)
            guard burnGeneration == generation else { return .skipped }
            isAuthorizingApprovalIDs.remove(approval.id)
            guard authorized else {
                lastError = "Confirmation was cancelled. The action was not approved."
                return .cancelled
            }
        }

        guard burnGeneration == generation, !resolvingApprovalIDs.contains(approval.id) else { return .skipped }
        resolvingApprovalIDs.insert(approval.id)
        defer {
            if burnGeneration == generation {
                resolvingApprovalIDs.remove(approval.id)
            }
        }

        lastError = nil
        do {
            let resolved = try await transport.decideApproval(
                agentID: agent.id,
                approvalID: approval.id,
                decision: decision
            )
            guard burnGeneration == generation else { return .skipped }
            applyApproval(resolved)
            notifiedApprovalIDs.insert(resolved.id)
            return .resolved
        } catch {
            guard burnGeneration == generation else { return .skipped }
            lastError = (error as? HostedAgentError)?.errorDescription ?? error.localizedDescription
            emitTelemetryError(error, operation: "decide_approval")
            return .failed
        }
    }

    public func requestNotificationAuthorization() async {
        if let onNotificationsEnabledChanged {
            await onNotificationsEnabledChanged(notificationsEnabled)
            return
        }
        let granted = await notifier.requestAuthorization()
        suppressNotificationAuthorizationRequest = true
        defer { suppressNotificationAuthorizationRequest = false }
        notificationsAuthorized = granted
        if notificationsEnabled != granted {
            notificationsEnabled = granted
        }
    }

    // MARK: Pending approval decision replay

    /// Replays Allow/Deny actions retained by the notification router. Called
    /// after Face ID unlock/bootstrap and on foreground; a decision is only
    /// delivered while the app is unlocked. When the approval is not loaded
    /// yet, one approvals refresh is attempted and the decision stays retained
    /// for the next refresh or approval event.
    public func replayPendingApprovalDecisions() async {
        claimPendingApprovalDecisionsFromInbox()
        guard !pendingApprovalDecisions.isEmpty else { return }
        guard approvalDecisionInbox.isDeliveryAllowed else { return }
        if !isStarted {
            await start()
            return
        }
        await drainPendingApprovalDecisions(refreshUnknown: true)
    }

    /// Drops retained notification decisions without touching loaded state.
    /// Used by Burn/sign-out in addition to `resetForBurn`.
    public func clearPendingApprovalDecisions() {
        pendingApprovalDecisions.removeAll()
        pendingApprovalDecisionIDs.removeAll()
        approvalDecisionInbox.removeAll()
    }

    private func claimPendingApprovalDecisionsFromInbox() {
        for entry in approvalDecisionInbox.pendingDecisions {
            if let index = pendingApprovalDecisions.firstIndex(where: { $0.approvalID == entry.approvalID }) {
                // The inbox is authoritative: a newer enqueue (for example a
                // second tap) wins over the decision this store last saw.
                if entry.queuedAt >= pendingApprovalDecisions[index].queuedAt {
                    pendingApprovalDecisions[index] = entry
                }
            } else {
                pendingApprovalDecisions.append(entry)
            }
        }
        pendingApprovalDecisionIDs = Set(pendingApprovalDecisions.map(\.approvalID))
    }

    /// Removes a settled decision from the durable inbox and the local mirror.
    private func settlePendingApprovalDecision(approvalID: String) {
        pendingApprovalDecisions.removeAll { $0.approvalID == approvalID }
        pendingApprovalDecisionIDs = Set(pendingApprovalDecisions.map(\.approvalID))
        approvalDecisionInbox.remove(approvalID: approvalID)
    }

    private func pruneSettledPendingApprovalDecisions() {
        let settledIDs = pendingApprovalDecisions.compactMap { entry -> String? in
            guard let approval = approvals.first(where: { $0.id == entry.approvalID }) else { return nil }
            return approval.state != .pending ? entry.approvalID : nil
        }
        for approvalID in settledIDs {
            settlePendingApprovalDecision(approvalID: approvalID)
        }
    }

    private func drainPendingApprovalDecisions(refreshUnknown: Bool) async {
        claimPendingApprovalDecisionsFromInbox()
        guard !pendingApprovalDecisions.isEmpty else { return }
        guard approvalDecisionInbox.isDeliveryAllowed else { return }
        guard !isDrainingApprovalDecisions else { return }
        isDrainingApprovalDecisions = true
        defer { isDrainingApprovalDecisions = false }

        var didRefreshUnknown = false
        var index = 0
        while index < pendingApprovalDecisions.count {
            guard approvalDecisionInbox.isDeliveryAllowed else { return }
            let generation = burnGeneration
            let entry = pendingApprovalDecisions[index]
            guard let approval = approvals.first(where: { $0.id == entry.approvalID }) else {
                if refreshUnknown, !didRefreshUnknown, !isLoading {
                    didRefreshUnknown = true
                    await refreshAll()
                    guard burnGeneration == generation else { return }
                    continue
                }
                index += 1
                continue
            }
            if approval.state != .pending {
                settlePendingApprovalDecision(approvalID: entry.approvalID)
                continue
            }
            let outcome = await resolveApproval(approval, decision: entry.decision)
            guard burnGeneration == generation else { return }
            switch outcome {
            case .resolved, .cancelled:
                settlePendingApprovalDecision(approvalID: entry.approvalID)
            case .failed, .skipped:
                if approvals.first(where: { $0.id == entry.approvalID })?.state != .pending {
                    settlePendingApprovalDecision(approvalID: entry.approvalID)
                }
            }
            if pendingApprovalDecisions.contains(where: { $0.approvalID == entry.approvalID }) {
                index += 1
            }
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
        let generation = burnGeneration
        let bound = try await transport.bindConversation(agentID: agent.id)
        if burnGeneration == generation {
            conversationID = bound.conversationID
            if self.agent?.conversationID == nil {
                self.agent?.conversationID = bound.conversationID
            }
        }
        return bound.conversationID
    }

    private func reloadConversationIfNeeded() async {
        guard let agent else { return }
        let generation = burnGeneration
        do {
            let conversation = try await bindConversation(agent: agent)
            guard burnGeneration == generation else { return }
            try await loadHistory(conversationID: conversation)
            guard burnGeneration == generation else { return }
            let fetchedRuns = try await transport.fetchRuns(agentID: agent.id).runs
            guard burnGeneration == generation else { return }
            runs = fetchedRuns
            connection = .ready
        } catch {
            guard burnGeneration == generation else { return }
            applyConnectionError(error)
        }
    }

    /// Reads the transcript from the conversation store, from the last message
    /// the surface holds. The cursor is the same `?after=` the console uses, so
    /// a reconnect costs one page and never re-renders what is on screen.
    private func loadHistory(
        conversationID: String,
        dropLocalRowsOnSuccess: Bool = false,
        maxAttempts: Int = 5
    ) async throws {
        let generation = burnGeneration
        let allowedAttempts = max(1, maxAttempts)
        var fetchCursor: Int? = dropLocalRowsOnSuccess
            ? messages.filter { !$0.id.hasPrefix("local-") }.map(\.sequence).filter { $0 > 0 }.max()
            : lastMessageSequence
        var didDropLocalRows = false
        let maxPages = 5

        for _ in 0..<maxPages {
            guard burnGeneration == generation else { return }
            var attempt = 0
            let page: HostedAgentMessagePage
            while true {
                do {
                    page = try await transport.fetchMessages(
                        conversationID: conversationID,
                        after: fetchCursor
                    )
                    break
                } catch let error as HostedAgentError where error.isRetryable {
                    attempt += 1
                    guard attempt < allowedAttempts, !Task.isCancelled, burnGeneration == generation else {
                        throw error
                    }
                    let seconds = min(15.0, pow(2.0, Double(attempt - 1)))
                    connection = .reconnecting(
                        attempt: attempt,
                        retryInSeconds: Int(seconds.rounded())
                    )
                    try await sleep(seconds)
                }
            }
            guard burnGeneration == generation else { return }
            if dropLocalRowsOnSuccess && !didDropLocalRows {
                didDropLocalRows = true
                messages.removeAll { $0.id.hasPrefix("local-") }
                lastMessageSequence = messages.map(\.sequence).filter { $0 > 0 }.max()
            }
            let previousCursor = fetchCursor
            merge(messages: page.messages)
            let nextCursor = page.messages.map(\.sequence).filter { $0 > 0 }.max() ?? lastMessageSequence
            if !page.hasMore || page.messages.isEmpty || nextCursor == previousCursor {
                break
            }
            fetchCursor = nextCursor
        }
        if burnGeneration == generation {
            connection = .ready
        }
    }

    private func merge(messages page: [HostedAgentMessage]) {
        var known = Set<String>(minimumCapacity: messages.count + page.count)
        var localRowByKey: [String: Int] = [:]
        for (idx, existing) in messages.enumerated() {
            known.insert(existing.id)
            if let turnID = existing.turnID, !turnID.isEmpty,
               existing.id.hasPrefix("local-user-") || existing.id.hasPrefix("local-assistant-") {
                let key = "\(existing.role.rawValue)|\(turnID)"
                if localRowByKey[key] == nil {
                    localRowByKey[key] = idx
                }
            }
        }
        for message in page {
            guard message.state != .superseded else { continue }
            if message.sequence > 0 {
                lastMessageSequence = max(lastMessageSequence ?? 0, message.sequence)
            }
            guard !known.contains(message.id) else { continue }
            if let turnID = message.turnID, !turnID.isEmpty {
                let key = "\(message.role.rawValue)|\(turnID)"
                if let localIndex = localRowByKey.removeValue(forKey: key) {
                    known.remove(messages[localIndex].id)
                    messages[localIndex] = message
                    known.insert(message.id)
                    continue
                }
            }
            known.insert(message.id)
            messages.append(message)
        }
    }

    private func refreshRuns(agentID: String, generation: UInt64) async {
        do {
            let fetchedRuns = try await transport.fetchRuns(agentID: agentID).runs
            let fetchedTransitions = try await transport.fetchTransitions(agentID: agentID)
            guard burnGeneration == generation else { return }
            runs = fetchedRuns
            transitions = fetchedTransitions
        } catch {
            // A run list that cannot be read is not a reason to fail the turn;
            // the next refresh reads it again.
        }
    }

    // MARK: Event handling (60 Hz coalesced stream deltas)

    private func scheduleStreamFlush() {
        let alreadyScheduled = activeTasks.withLock { $0.streamFlushTask != nil }
        guard !alreadyScheduled else { return }
        streamFlushTaskID &+= 1
        let taskID = streamFlushTaskID
        let generation = burnGeneration
        let delayNs = streamCoalesceNanoseconds
        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard let self else { return }
            if self.streamFlushTaskID == taskID {
                self.activeTasks.withLock { $0.streamFlushTask = nil }
            }
            guard !Task.isCancelled, self.burnGeneration == generation else { return }
            self.flushPendingStreamDeltas()
        }
        activeTasks.withLock { $0.streamFlushTask = task }
    }

    private func flushPendingStreamDeltas() {
        streamFlushTaskID &+= 1
        activeTasks.withLock {
            $0.streamFlushTask?.cancel()
            $0.streamFlushTask = nil
        }
        if !pendingLiveDraftBuffer.isEmpty {
            liveDraft.append(pendingLiveDraftBuffer)
            pendingLiveDraftBuffer.removeAll(keepingCapacity: true)
        }
        if !pendingLiveReasoningBuffer.isEmpty {
            liveReasoning.append(pendingLiveReasoningBuffer)
            pendingLiveReasoningBuffer.removeAll(keepingCapacity: true)
        }
    }

    private func resetPendingStreamBuffers() {
        streamFlushTaskID &+= 1
        activeTasks.withLock {
            $0.streamFlushTask?.cancel()
            $0.streamFlushTask = nil
        }
        pendingLiveDraftBuffer.removeAll(keepingCapacity: false)
        pendingLiveReasoningBuffer.removeAll(keepingCapacity: false)
    }

    private func apply(_ event: HostedAgentTurnEvent, agentID: String) async {
        switch event {
        case .started(let started):
            // The image's capability handshake. The approval gate reads the
            // kind's advertised capabilities from home; the handshake is kept
            // for diagnostics and for a relay that only reports it here.
            lastRunStarted = started

        case .text(let text):
            pendingLiveDraftBuffer.append(text)
            if connection != .streaming { connection = .streaming }
            scheduleStreamFlush()

        case .reasoning(let text):
            pendingLiveReasoningBuffer.append(text)
            scheduleStreamFlush()

        case .tool(let toolEvent):
            flushPendingStreamDeltas()
            lastToolEvent = toolEvent

        case .approval(let approval):
            flushPendingStreamDeltas()
            applyApproval(approval)
            onApprovalRequested?(agent?.name ?? "Hosted agent", approval)
            await postApprovalNotificationIfNeeded(approval)
            await drainPendingApprovalDecisions(refreshUnknown: false)

        case .approvalResolved(let approval):
            flushPendingStreamDeltas()
            applyApproval(approval)
            pruneSettledPendingApprovalDecisions()

        case .usage, .settlement, .finished, .done:
            flushPendingStreamDeltas()
            if case .settlement(let settled) = event {
                lastSettlement = settled
            }

        case .stopped:
            // run.failed code=stopped (zdrAgent's caller stop), run.stopped, or
            // a stopped finish_reason. The turn's caller settles the row as
            // stopped; this is never a failure and never sets turnFailure.
            flushPendingStreamDeltas()

        case .notice(_, let message):
            flushPendingStreamDeltas()
            await notify(
                kind: .needsAttention,
                title: "Your agent needs attention",
                body: message
            )

        case .failure(let code, let message):
            flushPendingStreamDeltas()
            // The platform's own error frame ends the turn: the row fails with
            // the sentence it sent, and the surface is not told the network
            // dropped when the platform answered.
            turnFailure = message.isEmpty ? code : message
            lastError = turnFailure
            onTelemetryError?(
                .network,
                "network.hosted_agent_error",
                "Hosted agent turn failed",
                ["operation": .string("turn_stream"), "code": .string(code)]
            )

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

    private func applyConnectionError(_ error: Error, operation: String = "request") {
        emitTelemetryError(error, operation: operation)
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
        case .paymentRequired, .notFound, .conflict, .gone, .invalidResponse, .turn, .unsupported:
            connection = .failed(agentError.errorDescription ?? "Something went wrong.", agentError.requestID)
        }
    }

    private func emitTelemetryError(_ error: Error, operation: String) {
        guard let onTelemetryError else { return }
        if let agentError = error as? HostedAgentError {
            var context: [String: ZDRTelemetryContextValue] = [
                "operation": .string(operation),
                "kind": .string(agentError.kind.rawValue)
            ]
            if let status = agentError.status {
                context["status"] = .int(Int64(status))
            }
            if let code = agentError.code, !code.isEmpty {
                context["code"] = .string(code)
            }
            if agentError.kind == .notSignedIn {
                guard isSignedInWithAccountKey else { return }
                onTelemetryError(
                    .auth,
                    "auth.hosted_agent_unauthorized",
                    "Hosted agent unauthorized",
                    context
                )
            } else {
                onTelemetryError(
                    .network,
                    "network.hosted_agent_error",
                    "Hosted agent request failed",
                    context
                )
            }
        } else {
            onTelemetryError(
                .network,
                "network.hosted_agent_error",
                "Hosted agent operation failed",
                ["operation": .string(operation)]
            )
        }
    }

    // MARK: Notifications

    private func observeNotificationActions() {
        let alreadyObserving = activeTasks.withLock { $0.notificationActionTask != nil }
        guard !alreadyObserving else { return }
        let task = Task { [weak self] in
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
                approvalDecisionInbox.enqueue(approvalID: approvalID, decision: decision)
                await drainPendingApprovalDecisions(refreshUnknown: true)
            }
        }
        activeTasks.withLock { $0.notificationActionTask = task }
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
