import Foundation
import os

// MARK: - Date parsing

/// Thread-safe shared RFC3339 / ISO-8601 date parser for hosted agent timestamps.
/// Handles both fractional-second instants (such as Go's RFC3339Nano) and whole-second
/// RFC3339 strings without allocating an `ISO8601DateFormatter` per SwiftUI render.
public enum HostedAgentDateParsing: Sendable {
    private final class Formatters: @unchecked Sendable {
        let fractional: ISO8601DateFormatter
        let standard: ISO8601DateFormatter

        init() {
            let fractionalFormatter = ISO8601DateFormatter()
            fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            self.fractional = fractionalFormatter

            let standardFormatter = ISO8601DateFormatter()
            standardFormatter.formatOptions = [.withInternetDateTime]
            self.standard = standardFormatter
        }
    }

    private static let lock = OSAllocatedUnfairLock(initialState: Formatters())

    public static func parse(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "0001-01-01T00:00:00Z" else {
            return nil
        }
        return lock.withLock { formatters in
            if let date = formatters.fractional.date(from: trimmed) {
                return date
            }
            return formatters.standard.date(from: trimmed)
        }
    }
}

// MARK: - Hosted agent wire contract (the account API)
//
// Every type here is the gateway's own JSON: the agent views in
// `gateway/internal/agents` (home, agent, run, approval, lifecycle event),
// the conversation store in `gateway/internal/chat` (messages, parts) and the
// turn stream those two produce (`gateway/internal/chat/agent.go`).
//
// The client keeps no second contract. Where the account API answers one of a
// closed set of words, the words are decoded here and nowhere else, so a
// surface cannot invent a state the server never sends.

// MARK: Home

/// `GET /api/agents` and the answer `POST /api/agents` gives: the same view.
public struct HostedAgentHome: Codable, Sendable, Equatable {
    public var agent: HostedAgent?
    public var product: HostedAgentProduct
    public var kinds: [HostedAgentKind]
    public var defaultKind: String

    public init(
        agent: HostedAgent? = nil,
        product: HostedAgentProduct,
        kinds: [HostedAgentKind] = [],
        defaultKind: String = ""
    ) {
        self.agent = agent
        self.product = product
        self.kinds = kinds
        self.defaultKind = defaultKind
    }

    private enum CodingKeys: String, CodingKey {
        case agent
        case product
        case kinds
        case defaultKind = "default_kind"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agent = try container.decodeIfPresent(HostedAgent.self, forKey: .agent)
        product = try container.decodeIfPresent(HostedAgentProduct.self, forKey: .product)
            ?? HostedAgentProduct(feeEUR: "0.00", period: "", model: "")
        kinds = try container.decodeIfPresent([HostedAgentKind].self, forKey: .kinds) ?? []
        // The deployment owns the default kind. A response that omits it (or
        // sends an empty word) falls back to the first kind the deployment can
        // actually start, or the first kind it lists. The client never invents
        // a runtime the home response did not name.
        let declared = try container.decodeIfPresent(String.self, forKey: .defaultKind)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !declared.isEmpty {
            defaultKind = declared
        } else {
            defaultKind = kinds.first(where: { $0.available })?.id ?? kinds.first?.id ?? ""
        }
    }
}

public struct HostedAgentProduct: Codable, Sendable, Equatable {
    public var feeEUR: String
    public var period: String
    public var model: String

    public init(feeEUR: String, period: String, model: String) {
        self.feeEUR = feeEUR
        self.period = period
        self.model = model
    }

    private enum CodingKeys: String, CodingKey {
        case feeEUR = "fee_eur"
        case period
        case model
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        feeEUR = try container.decodeIfPresent(String.self, forKey: .feeEUR) ?? "0.00"
        period = try container.decodeIfPresent(String.self, forKey: .period) ?? ""
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
    }
}

/// One runtime the deployment can start, with whether it can be started today.
public struct HostedAgentKind: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var summary: String
    public var available: Bool
    /// What the runtime advertises, from the deployment's runtime catalogue:
    /// the tool contract and tool names (`agentkit.tools.v1`, `shell`, `file`)
    /// and, only for an image that can pause a turn, `agentkit.approvals.v1`.
    /// The handshake is the single source of truth for whether the approval
    /// UI may be offered; a runtime that omits the contract never pauses.
    public var capabilities: [String]

    /// The approval contract an image advertises when it can pause a turn
    /// before an external effect. Absence is an image that never pauses.
    public static let approvalsCapability = "agentkit.approvals.v1"

    public init(
        id: String,
        name: String,
        summary: String = "",
        available: Bool = true,
        capabilities: [String] = []
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.available = available
        self.capabilities = capabilities
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, summary, available, capabilities
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? true
        capabilities = try container.decodeIfPresent([String].self, forKey: .capabilities) ?? []
    }

    /// Whether this runtime can pause a turn for an external-effect approval.
    public var advertisesApprovals: Bool {
        capabilities.contains(Self.approvalsCapability)
    }

    /// Whether this runtime advertises the tool contract (shell/file work).
    public var advertisesTools: Bool {
        capabilities.contains("agentkit.tools.v1")
    }
}

// MARK: State

/// The agent's customer-facing state. `ready` is the platform's active machine;
/// the lifecycle words the two lifecycle routes answer with (`active`,
/// `enrolling`, ...) are accepted and folded into the same cases, because
/// `POST /pause` and `POST /resume` answer with the lifecycle's own spelling.
public enum HostedAgentState: String, Sendable, Equatable, CaseIterable {
    case starting
    case ready
    case checking
    case rebuilding
    case paused
    case ending
    case needsAttention = "needs_attention"
    case unknown

    /// The customer vocabulary the home view uses, and the lifecycle vocabulary
    /// the pause and resume routes answer with, in one table.
    public init(wire: String) {
        switch wire.lowercased() {
        case "starting", "requested", "provisioning", "enrolling":
            self = .starting
        case "ready", "active":
            self = .ready
        case "checking", "quarantined":
            self = .checking
        case "rebuilding", "recreating":
            self = .rebuilding
        case "paused", "suspended":
            self = .paused
        case "ending", "disposing":
            self = .ending
        case "needs_attention", "failed":
            self = .needsAttention
        default:
            self = .unknown
        }
    }

    /// The word the agent view serves for this state.
    public var wireValue: String {
        switch self {
        case .ready: "ready"
        case .needsAttention: "needs_attention"
        default: rawValue
        }
    }

    public var displayName: String {
        switch self {
        case .starting: "Starting"
        case .ready: "Running"
        case .checking: "Checking"
        case .rebuilding: "Rebuilding"
        case .paused: "Paused"
        case .ending: "Ending"
        case .needsAttention: "Needs attention"
        case .unknown: "Unknown"
        }
    }

    /// A state in which the machine can accept the next turn.
    public var isAcceptingTurns: Bool {
        self == .ready
    }

    /// A state the platform is still working through: the screen polls until it
    /// reaches one that is not. `paused` and `needsAttention` are settled (they
    /// wait for the person), and so are `ready` and `ending`.
    public var isProvisioning: Bool {
        switch self {
        case .starting, .checking, .rebuilding: true
        case .ready, .paused, .ending, .needsAttention, .unknown: false
        }
    }
}

extension HostedAgentState: Codable {
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = HostedAgentState(wire: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wireValue)
    }
}

public enum HostedAgentHealth: String, Codable, Sendable, Equatable {
    case healthy
    case notAnswering = "not_answering"
    case unchecked
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = HostedAgentHealth(rawValue: raw.lowercased()) ?? .unknown
    }

    public var displayName: String {
        switch self {
        case .healthy: "Healthy"
        case .notAnswering: "Not answering"
        case .unchecked: "Not checked recently"
        case .unknown: "Unknown"
        }
    }
}

public struct HostedAgentRebuild: Codable, Sendable, Equatable {
    public var reason: String
    public var at: String

    public init(reason: String, at: String) {
        self.reason = reason
        self.at = at
    }
}

// MARK: Agent

public struct HostedAgent: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var purpose: String
    public var state: HostedAgentState
    public var billingSuspended: Bool
    public var kind: String
    public var conversationID: String?
    public var createdAt: String
    public var health: HostedAgentHealth
    public var lastCheckedAt: String?
    public var lastRebuild: HostedAgentRebuild?

    public init(
        id: String,
        name: String,
        purpose: String = "",
        state: HostedAgentState,
        billingSuspended: Bool = false,
        kind: String = "",
        conversationID: String? = nil,
        createdAt: String = "",
        health: HostedAgentHealth = .unknown,
        lastCheckedAt: String? = nil,
        lastRebuild: HostedAgentRebuild? = nil
    ) {
        self.id = id
        self.name = name
        self.purpose = purpose
        self.state = state
        self.billingSuspended = billingSuspended
        self.kind = kind
        self.conversationID = conversationID
        self.createdAt = createdAt
        self.health = health
        self.lastCheckedAt = lastCheckedAt
        self.lastRebuild = lastRebuild
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, purpose, state, kind, health
        case billingSuspended = "billing_suspended"
        case conversationID = "conversation_id"
        case createdAt = "created_at"
        case lastCheckedAt = "last_checked_at"
        case lastRebuild = "last_rebuild"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Your agent"
        purpose = try container.decodeIfPresent(String.self, forKey: .purpose) ?? ""
        state = try container.decodeIfPresent(HostedAgentState.self, forKey: .state) ?? .unknown
        billingSuspended = try container.decodeIfPresent(Bool.self, forKey: .billingSuspended) ?? false
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? ""
        conversationID = try container.decodeIfPresent(String.self, forKey: .conversationID)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        health = try container.decodeIfPresent(HostedAgentHealth.self, forKey: .health) ?? .unknown
        lastCheckedAt = try container.decodeIfPresent(String.self, forKey: .lastCheckedAt)
        lastRebuild = try container.decodeIfPresent(HostedAgentRebuild.self, forKey: .lastRebuild)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(purpose, forKey: .purpose)
        try container.encode(state, forKey: .state)
        try container.encode(billingSuspended, forKey: .billingSuspended)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(conversationID, forKey: .conversationID)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(health, forKey: .health)
        try container.encodeIfPresent(lastCheckedAt, forKey: .lastCheckedAt)
        try container.encodeIfPresent(lastRebuild, forKey: .lastRebuild)
    }
}

// MARK: Conversation binding

/// `POST /api/agents/{id}/conversation` answers the conversation the agent is
/// talked to in. It is the only way to learn the id; the agent view may carry
/// one too, and both name the same conversation.
public struct HostedAgentConversation: Codable, Sendable, Equatable {
    public var conversationID: String

    public init(conversationID: String) {
        self.conversationID = conversationID
    }

    private enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
    }
}

// MARK: Runs

public enum HostedAgentRunState: String, Codable, Sendable, Equatable {
    case running
    case ok
    case failed
    case stopped
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = HostedAgentRunState(rawValue: raw.lowercased()) ?? .unknown
    }

    public var displayName: String {
        switch self {
        case .running: "Running"
        case .ok: "Finished"
        case .failed: "Failed"
        case .stopped: "Stopped"
        case .unknown: "Unknown"
        }
    }

    public var isTerminal: Bool {
        switch self {
        case .ok, .failed, .stopped: true
        case .running, .unknown: false
        }
    }
}

/// One run as `GET /api/agents/{id}/runs` serves it (the gateway's `runView`).
public struct HostedAgentRun: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var turnID: String
    public var startedAt: String
    public var finishedAt: String?
    public var state: HostedAgentRunState
    public var inputTokens: Int64
    public var outputTokens: Int64
    public var error: String?
    public var toolCalls: Int
    public var workspaceCommit: String?
    public var toolCapabilities: [String]
    public var externalEffects: String?

    public init(
        id: String,
        turnID: String = "",
        startedAt: String = "",
        finishedAt: String? = nil,
        state: HostedAgentRunState,
        inputTokens: Int64 = 0,
        outputTokens: Int64 = 0,
        error: String? = nil,
        toolCalls: Int = 0,
        workspaceCommit: String? = nil,
        toolCapabilities: [String] = [],
        externalEffects: String? = nil
    ) {
        self.id = id
        self.turnID = turnID
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.state = state
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.error = error
        self.toolCalls = toolCalls
        self.workspaceCommit = workspaceCommit
        self.toolCapabilities = toolCapabilities
        self.externalEffects = externalEffects
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case turnID = "turn_id"
        case startedAt = "started_at"
        case finishedAt = "finished_at"
        case state
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case error
        case toolCalls = "tool_calls"
        case workspaceCommit = "workspace_commit"
        case toolCapabilities = "tool_capabilities"
        case externalEffects = "external_effects"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        turnID = try container.decodeIfPresent(String.self, forKey: .turnID) ?? ""
        startedAt = try container.decodeIfPresent(String.self, forKey: .startedAt) ?? ""
        finishedAt = try container.decodeIfPresent(String.self, forKey: .finishedAt)
        state = try container.decodeIfPresent(HostedAgentRunState.self, forKey: .state) ?? .unknown
        inputTokens = try container.decodeIfPresent(Int64.self, forKey: .inputTokens) ?? 0
        outputTokens = try container.decodeIfPresent(Int64.self, forKey: .outputTokens) ?? 0
        error = try container.decodeIfPresent(String.self, forKey: .error)
        toolCalls = try container.decodeIfPresent(Int.self, forKey: .toolCalls) ?? 0
        workspaceCommit = try container.decodeIfPresent(String.self, forKey: .workspaceCommit)
        toolCapabilities = try container.decodeIfPresent([String].self, forKey: .toolCapabilities) ?? []
        externalEffects = try container.decodeIfPresent(String.self, forKey: .externalEffects)
    }
}

/// `GET /api/agents/{id}/runs`: the page, newest first, and the cursor for the
/// next one. A page without a cursor ended the history.
public struct HostedAgentRunList: Codable, Sendable, Equatable {
    public var runs: [HostedAgentRun]
    public var nextBefore: String?

    public init(runs: [HostedAgentRun], nextBefore: String? = nil) {
        self.runs = runs
        self.nextBefore = nextBefore
    }

    private enum CodingKeys: String, CodingKey {
        case runs
        case nextBefore = "next_before"
    }
}

/// One lifecycle transition as `GET /api/agents/{id}/events` serves it. The
/// route is a JSON snapshot of the newest transitions, not a stream; it is read
/// when the surface needs to say when the agent last changed state.
public struct HostedAgentTransition: Codable, Sendable, Equatable, Identifiable {
    public var at: String
    public var state: String
    public var reason: String?
    public var health: String?

    public var id: String { "\(at)-\(state)-\(reason ?? "")" }

    public init(at: String, state: String, reason: String? = nil, health: String? = nil) {
        self.at = at
        self.state = state
        self.reason = reason
        self.health = health
    }
}

public struct HostedAgentTransitionList: Codable, Sendable, Equatable {
    public var events: [HostedAgentTransition]

    public init(events: [HostedAgentTransition]) {
        self.events = events
    }
}

// MARK: Approvals

/// The platform names the tool's effect (`network`, `credentials`, ...). The
/// risk word is the client's presentation of that classification, used for the
/// row's tone and the hold before an allow.
public enum HostedAgentRisk: String, Codable, Sendable, Equatable {
    case safe, low, medium, high, critical, unknown

    public init(effect: String) {
        switch effect.lowercased() {
        case "read", "query", "list":
            self = .safe
        case "git_remote", "publish", "write":
            self = .medium
        case "network", "credentials", "execute":
            self = .high
        default:
            self = .unknown
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = HostedAgentRisk(rawValue: raw.lowercased())
            ?? HostedAgentRisk(effect: raw)
    }

    /// The server's minimum hold time, mirrored locally so the phone and the
    /// machine agree on what "hold to confirm" means.
    public var minimumHoldMilliseconds: Int {
        switch self {
        case .critical: 1400
        case .high: 900
        default: 0
        }
    }

    public var isHighRisk: Bool {
        self == .high || self == .critical
    }
}

public enum HostedAgentApprovalState: String, Codable, Sendable, Equatable {
    case pending
    case approved
    case denied
    case expired
    case failed
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = HostedAgentApprovalState(rawValue: raw.lowercased()) ?? .unknown
    }
}

/// The decision words `POST /api/agents/{id}/approvals/{approvalId}` parses.
/// Approving for a session is the same request with `scope: "session"`.
public enum HostedAgentApprovalDecision: String, Codable, Sendable, Equatable, CaseIterable {
    case allow = "approve"
    case deny = "deny"
    case allowSession = "approve_session"

    public var displayName: String {
        switch self {
        case .allow: "Allow once"
        case .deny: "Deny"
        case .allowSession: "Allow for this session"
        }
    }
}

/// One approval as the work log serves it (the gateway's `approvalView`). The
/// resume token is not here and never will be: it is the machine's to verify.
public struct HostedAgentApproval: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var runID: String
    public var callID: String
    public var tool: String
    public var effect: String
    public var summary: String
    public var command: String
    public var target: String
    public var state: HostedAgentApprovalState
    public var expiresAt: String?

    public init(
        id: String,
        runID: String = "",
        callID: String = "",
        tool: String = "",
        effect: String = "",
        summary: String = "",
        command: String = "",
        target: String = "",
        state: HostedAgentApprovalState = .pending,
        expiresAt: String? = nil
    ) {
        self.id = id
        self.runID = runID
        self.callID = callID
        self.tool = tool
        self.effect = effect
        self.summary = summary
        self.command = command
        self.target = target
        self.state = state
        self.expiresAt = expiresAt
    }

    public var risk: HostedAgentRisk { HostedAgentRisk(effect: effect) }

    public var minimumHoldMilliseconds: Int { risk.minimumHoldMilliseconds }

    private enum CodingKeys: String, CodingKey {
        case id
        case approvalID = "approval_id"
        case runID = "run_id"
        case callID = "call_id"
        case tool, effect, summary, command, target, state
        case expiresAt = "expires_at"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try container.decodeIfPresent(String.self, forKey: .id), !id.isEmpty {
            self.id = id
        } else {
            self.id = try container.decodeIfPresent(String.self, forKey: .approvalID) ?? ""
        }
        runID = try container.decodeIfPresent(String.self, forKey: .runID) ?? ""
        callID = try container.decodeIfPresent(String.self, forKey: .callID) ?? ""
        tool = try container.decodeIfPresent(String.self, forKey: .tool) ?? ""
        effect = try container.decodeIfPresent(String.self, forKey: .effect) ?? ""
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        command = try container.decodeIfPresent(String.self, forKey: .command) ?? ""
        target = try container.decodeIfPresent(String.self, forKey: .target) ?? ""
        state = try container.decodeIfPresent(HostedAgentApprovalState.self, forKey: .state) ?? .unknown
        expiresAt = Self.decodeInstant(container, forKey: .expiresAt)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(runID, forKey: .runID)
        try container.encode(callID, forKey: .callID)
        try container.encode(tool, forKey: .tool)
        try container.encode(effect, forKey: .effect)
        try container.encode(summary, forKey: .summary)
        try container.encode(command, forKey: .command)
        try container.encode(target, forKey: .target)
        try container.encode(state, forKey: .state)
        try container.encodeIfPresent(expiresAt, forKey: .expiresAt)
    }

    /// `expires_at` is an RFC3339 instant on the read routes and a Go zero time
    /// on a freshly raised frame. A value that is not a string is no instant.
    private static func decodeInstant(
        _ container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> String? {
        guard let raw = (try? container.decodeIfPresent(String.self, forKey: key)) ?? nil,
              raw != "0001-01-01T00:00:00Z" else {
            return nil
        }
        return raw
    }
}

// MARK: Conversation transcript

public enum HostedAgentMessageRole: String, Codable, Sendable, Equatable {
    case user
    case assistant
    case notice

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = HostedAgentMessageRole(rawValue: raw.lowercased()) ?? .notice
    }
}

public enum HostedAgentMessageState: String, Codable, Sendable, Equatable {
    case streaming
    case completed
    case failed
    /// The turn was cancelled, or its stream was cut before `[DONE]`. The text
    /// it produced is kept; the state is the platform's `stopped`.
    case stopped
    /// The conversation store keeps a turn an edit or a regenerate replaced.
    case superseded

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw.lowercased() {
        case "done", "completed": self = .completed
        case "streaming": self = .streaming
        case "error", "failed": self = .failed
        case "stopped", "cancelled", "canceled": self = .stopped
        case "superseded": self = .superseded
        default: self = .completed
        }
    }
}

public struct HostedAgentMessage: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var sequence: Int
    public var turnID: String?
    public var role: HostedAgentMessageRole
    public var text: String
    public var createdAt: String?
    public var state: HostedAgentMessageState

    public init(
        id: String,
        sequence: Int = 0,
        turnID: String? = nil,
        role: HostedAgentMessageRole,
        text: String,
        createdAt: String? = nil,
        state: HostedAgentMessageState = .completed
    ) {
        self.id = id
        self.sequence = sequence
        self.turnID = turnID
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.state = state
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case sequence = "seq"
        case turnID = "turn_id"
        case role, text, state, parts
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        sequence = try container.decodeIfPresent(Int.self, forKey: .sequence) ?? 0
        turnID = try container.decodeIfPresent(String.self, forKey: .turnID)
        role = try container.decodeIfPresent(HostedAgentMessageRole.self, forKey: .role) ?? .notice

        // The store's row keeps the turn's content as parts. The app reads the
        // text parts; an image part is named, never inlined. When decoding a
        // locally encoded `HostedAgentMessage` (which writes `text`), fall back
        // to `text` so `Codable` round-trips never drop content.
        let parts = try container.decodeIfPresent([Part].self, forKey: .parts) ?? []
        let partsText = parts.compactMap { part -> String? in
            guard part.type == "text" else { return nil }
            return part.text
        }.joined()
        if !partsText.isEmpty {
            self.text = partsText
        } else {
            self.text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        }

        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)

        let rawState = try container.decodeIfPresent(String.self, forKey: .state) ?? "done"
        switch rawState.lowercased() {
        case "done", "completed": state = .completed
        case "streaming": state = .streaming
        case "error", "failed": state = .failed
        case "stopped", "cancelled", "canceled": state = .stopped
        case "superseded": state = .superseded
        default: state = .completed
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(sequence, forKey: .sequence)
        try container.encodeIfPresent(turnID, forKey: .turnID)
        try container.encode(role, forKey: .role)
        try container.encode(text, forKey: .text)
        try container.encodeIfPresent(createdAt, forKey: .createdAt)
        try container.encode(state, forKey: .state)
    }

    private struct Part: Decodable, Sendable {
        var type: String
        var text: String?
    }
}

/// One page of a conversation's transcript plus the cursor the next read uses.
public struct HostedAgentMessagePage: Sendable, Equatable {
    public var messages: [HostedAgentMessage]
    public var hasMore: Bool

    public init(messages: [HostedAgentMessage], hasMore: Bool) {
        self.messages = messages
        self.hasMore = hasMore
    }

    public var lastSequence: Int? { messages.map(\.sequence).max() }
}

// MARK: Turn stream

public struct HostedAgentTokenUsage: Sendable, Equatable {
    public var promptTokens: Int
    public var completionTokens: Int
    /// Prompt tokens served from the provider's cache. zdrAgent reports the
    /// count at the top of `usage`; OpenAI-shaped relays nest it under
    /// `prompt_tokens_details.cached_tokens`. Both are read into this field.
    public var cachedTokens: Int

    public init(promptTokens: Int, completionTokens: Int, cachedTokens: Int = 0) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.cachedTokens = cachedTokens
    }
}

/// What an agent image advertises when it starts a run (the `run.started`
/// handshake). `approvals` is absent for zdrAgent: it runs tools without
/// pausing, so a surface must not promise an approval the machine cannot ask
/// for. This is the live half of the same contract the home view carries on
/// the kind (`HostedAgentKind.capabilities`).
public struct HostedAgentRunCapabilities: Sendable, Equatable {
    public var contract: String
    public var tools: [String]
    public var version: String?
    /// `agentkit.approvals.v1` when the image can pause a turn; nil otherwise.
    public var approvals: String?

    public init(
        contract: String = "",
        tools: [String] = [],
        version: String? = nil,
        approvals: String? = nil
    ) {
        self.contract = contract
        self.tools = tools
        self.version = version
        self.approvals = approvals
    }

    public var advertisesApprovals: Bool {
        approvals?.isEmpty == false
    }
}

/// The first frame of a zdrAgent run: which run, which conversation, which
/// model, and what the image can do. The gateway may relay it directly or
/// summarize it; the client reads the handshake when it arrives and ignores
/// the frame otherwise.
public struct HostedAgentRunStarted: Sendable, Equatable {
    public var runID: String
    public var conversationID: String
    public var model: String
    public var capabilities: HostedAgentRunCapabilities

    public init(
        runID: String = "",
        conversationID: String = "",
        model: String = "",
        capabilities: HostedAgentRunCapabilities = HostedAgentRunCapabilities()
    ) {
        self.runID = runID
        self.conversationID = conversationID
        self.model = model
        self.capabilities = capabilities
    }
}

public struct HostedAgentSettlement: Sendable, Equatable {
    public var requestID: String
    public var priceEUR: String
    public var model: String

    public init(requestID: String, priceEUR: String, model: String) {
        self.requestID = requestID
        self.priceEUR = priceEUR
        self.model = model
    }
}

/// A typed tool event from the agent's machine (the work log's `agent_event`).
public struct HostedAgentToolEvent: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        case toolCall = "tool_call"
        case toolOutput = "tool_output"
        case toolError = "tool_error"
        case fileChange = "file_change"
        case securityNotice = "security_notice"
        case other
    }

    public var kind: Kind
    public var rawType: String
    public var runID: String
    public var tool: String
    public var callID: String
    public var subject: String
    public var message: String

    public init(
        kind: Kind,
        rawType: String,
        runID: String = "",
        tool: String = "",
        callID: String = "",
        subject: String = "",
        message: String = ""
    ) {
        self.kind = kind
        self.rawType = rawType
        self.runID = runID
        self.tool = tool
        self.callID = callID
        self.subject = subject
        self.message = message
    }
}

/// One event of a turn. The stream is the chat turn's own SSE contract: text
/// and reasoning deltas, the machine's typed tool events, the approvals it
/// raised, the usage and settlement tail, and the terminal `[DONE]`.
public enum HostedAgentTurnEvent: Sendable, Equatable {
    /// `run.started`: the image's capability handshake.
    case started(HostedAgentRunStarted)
    case text(String)
    case reasoning(String)
    case tool(HostedAgentToolEvent)
    case approval(HostedAgentApproval)
    case approvalResolved(HostedAgentApproval)
    case usage(HostedAgentTokenUsage)
    case settlement(HostedAgentSettlement)
    case notice(code: String, message: String)
    case finished(reason: String)
    /// The turn was stopped (the customer's Stop, a `run.stopped` frame, or
    /// zdrAgent's `run.failed` with `code=stopped`). It is not a failure.
    case stopped
    case done
    case failure(code: String, message: String)
    case unsupported(type: String)
}

// MARK: Agent settings (GET/PATCH /api/agents/{id}/settings)

/// One model the deployment offers an agent. The settings answer lists the
/// catalogue rows an agent may run; the client never invents a model id.
public struct HostedAgentModelOption: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String = "") {
        self.id = id
        self.name = name
    }

    private enum CodingKeys: String, CodingKey { case id, name }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
    }
}

/// The model half of the settings answer: the value in force, the deployment
/// default, the model actually answering, the offered catalogue and when a
/// change applies (`immediate` for the model).
public struct HostedAgentSettingsModel: Codable, Sendable, Equatable {
    public var value: String
    public var defaultValue: String
    public var inEffect: String
    public var options: [HostedAgentModelOption]
    public var appliesAt: String

    public init(
        value: String = "",
        defaultValue: String = "",
        inEffect: String = "",
        options: [HostedAgentModelOption] = [],
        appliesAt: String = ""
    ) {
        self.value = value
        self.defaultValue = defaultValue
        self.inEffect = inEffect
        self.options = options
        self.appliesAt = appliesAt
    }

    private enum CodingKeys: String, CodingKey {
        case value
        case defaultValue = "default"
        case inEffect = "in_effect"
        case options
        case appliesAt = "applies_at"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = try container.decodeIfPresent(String.self, forKey: .value) ?? ""
        defaultValue = try container.decodeIfPresent(String.self, forKey: .defaultValue) ?? ""
        inEffect = try container.decodeIfPresent(String.self, forKey: .inEffect) ?? ""
        options = try container.decodeIfPresent([HostedAgentModelOption].self, forKey: .options) ?? []
        appliesAt = try container.decodeIfPresent(String.self, forKey: .appliesAt) ?? ""
    }

    /// The model the surface should show as selected. A stored empty value
    /// means the deployment default, which is the model the turn names.
    public var effectiveValue: String {
        if !value.isEmpty { return value }
        if !defaultValue.isEmpty { return defaultValue }
        return inEffect
    }
}

/// The external-effect policy as the drawer edits it: the value in force, the
/// default, the closed set in display order, and when a change applies.
public struct HostedAgentExternalEffects: Codable, Sendable, Equatable {
    public var value: String
    public var defaultValue: String
    public var options: [String]
    public var appliesAt: String

    public static let ask = "ask"
    public static let allow = "allow"
    public static let deny = "deny"

    public init(
        value: String = "",
        defaultValue: String = HostedAgentExternalEffects.allow,
        options: [String] = [ask, allow, deny],
        appliesAt: String = ""
    ) {
        self.value = value
        self.defaultValue = defaultValue
        self.options = options
        self.appliesAt = appliesAt
    }

    private enum CodingKeys: String, CodingKey {
        case value
        case defaultValue = "default"
        case options
        case appliesAt = "applies_at"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = try container.decodeIfPresent(String.self, forKey: .value) ?? ""
        defaultValue = try container.decodeIfPresent(String.self, forKey: .defaultValue)
            ?? HostedAgentExternalEffects.allow
        options = try container.decodeIfPresent([String].self, forKey: .options)
            ?? [HostedAgentExternalEffects.ask, HostedAgentExternalEffects.allow, HostedAgentExternalEffects.deny]
        appliesAt = try container.decodeIfPresent(String.self, forKey: .appliesAt) ?? ""
    }

    public var effectiveValue: String {
        value.isEmpty ? defaultValue : value
    }
}

/// The runtime the agent was created as, disclosed read-only.
public struct HostedAgentSettingsRuntime: Codable, Sendable, Equatable {
    public var kind: String
    public var name: String
    public var changeable: Bool
    public var reason: String

    public init(kind: String = "", name: String = "", changeable: Bool = false, reason: String = "") {
        self.kind = kind
        self.name = name
        self.changeable = changeable
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey { case kind, name, changeable, reason }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        changeable = try container.decodeIfPresent(Bool.self, forKey: .changeable) ?? false
        reason = try container.decodeIfPresent(String.self, forKey: .reason) ?? ""
    }
}

/// The whole settings answer, shared by GET and PATCH. Optional Hermes/zdrAgent
/// settings are included; a field the deployment omits keeps its default.
public struct HostedAgentSettings: Codable, Sendable, Equatable {
    public var model: HostedAgentSettingsModel
    public var runtime: HostedAgentSettingsRuntime
    public var externalEffects: HostedAgentExternalEffects
    public var instructions: String
    public var reasoningEffort: String
    public var boxSize: String
    public var keepAwake: Bool
    public var vaultID: String?
    public var applies: String

    /// Closed sets from the lifecycle contract (migrations 0344/0347).
    public static let reasoningEffortOptions = ["", "none", "minimal", "low", "medium", "high", "xhigh", "max", "auto"]
    public static let boxSizeOptions = ["micro", "s", "m", "l"]
    public static let defaultBoxSize = "micro"
    public static let defaultExternalEffectsPolicy = HostedAgentExternalEffects.allow

    public init(
        model: HostedAgentSettingsModel = HostedAgentSettingsModel(),
        runtime: HostedAgentSettingsRuntime = HostedAgentSettingsRuntime(),
        externalEffects: HostedAgentExternalEffects = HostedAgentExternalEffects(),
        instructions: String = "",
        reasoningEffort: String = "",
        boxSize: String = HostedAgentSettings.defaultBoxSize,
        keepAwake: Bool = true,
        vaultID: String? = nil,
        applies: String = ""
    ) {
        self.model = model
        self.runtime = runtime
        self.externalEffects = externalEffects
        self.instructions = instructions
        self.reasoningEffort = reasoningEffort
        self.boxSize = boxSize
        self.keepAwake = keepAwake
        self.vaultID = vaultID
        self.applies = applies
    }

    private enum CodingKeys: String, CodingKey {
        case model, runtime, instructions, applies
        case externalEffects = "external_effects"
        case reasoningEffort = "reasoning_effort"
        case boxSize = "box_size"
        case keepAwake = "keep_awake"
        case vaultID = "vault_id"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        model = try container.decodeIfPresent(HostedAgentSettingsModel.self, forKey: .model)
            ?? HostedAgentSettingsModel()
        runtime = try container.decodeIfPresent(HostedAgentSettingsRuntime.self, forKey: .runtime)
            ?? HostedAgentSettingsRuntime()
        externalEffects = try container.decodeIfPresent(HostedAgentExternalEffects.self, forKey: .externalEffects)
            ?? HostedAgentExternalEffects()
        instructions = try container.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        reasoningEffort = try container.decodeIfPresent(String.self, forKey: .reasoningEffort) ?? ""
        boxSize = try container.decodeIfPresent(String.self, forKey: .boxSize) ?? Self.defaultBoxSize
        keepAwake = try container.decodeIfPresent(Bool.self, forKey: .keepAwake) ?? true
        vaultID = try container.decodeIfPresent(String.self, forKey: .vaultID)
        applies = try container.decodeIfPresent(String.self, forKey: .applies) ?? ""
    }
}

/// A PATCH body for `/api/agents/{id}/settings`. Only the fields set are sent,
/// so a surface never overwrites a setting it did not edit. `vault_id` has
/// three states: omitted (nil), bound to a vault, or explicitly cleared
/// (`clearVaultID` sends `null`).
public struct HostedAgentSettingsPatch: Sendable, Equatable {
    public var model: String?
    public var externalEffects: String?
    public var instructions: String?
    public var reasoningEffort: String?
    public var boxSize: String?
    public var keepAwake: Bool?
    public var vaultID: String?
    public var clearVaultID: Bool

    public init(
        model: String? = nil,
        externalEffects: String? = nil,
        instructions: String? = nil,
        reasoningEffort: String? = nil,
        boxSize: String? = nil,
        keepAwake: Bool? = nil,
        vaultID: String? = nil,
        clearVaultID: Bool = false
    ) {
        self.model = model
        self.externalEffects = externalEffects
        self.instructions = instructions
        self.reasoningEffort = reasoningEffort
        self.boxSize = boxSize
        self.keepAwake = keepAwake
        self.vaultID = vaultID
        self.clearVaultID = clearVaultID
    }

    public var isEmpty: Bool {
        model == nil && externalEffects == nil && instructions == nil && reasoningEffort == nil
            && boxSize == nil && keepAwake == nil && vaultID == nil && !clearVaultID
    }
}

extension HostedAgentSettingsPatch: Encodable {
    private enum CodingKeys: String, CodingKey {
        case model
        case externalEffects = "external_effects"
        case instructions
        case reasoningEffort = "reasoning_effort"
        case boxSize = "box_size"
        case keepAwake = "keep_awake"
        case vaultID = "vault_id"
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let model { try container.encode(model, forKey: .model) }
        if let externalEffects { try container.encode(externalEffects, forKey: .externalEffects) }
        if let instructions { try container.encode(instructions, forKey: .instructions) }
        if let reasoningEffort { try container.encode(reasoningEffort, forKey: .reasoningEffort) }
        if let boxSize { try container.encode(boxSize, forKey: .boxSize) }
        if let keepAwake { try container.encode(keepAwake, forKey: .keepAwake) }
        if clearVaultID {
            try container.encodeNil(forKey: .vaultID)
        } else if let vaultID {
            try container.encode(vaultID, forKey: .vaultID)
        }
    }
}

// MARK: SSE

/// One server-sent event: its `event:` name (empty when absent) and its `data:`
/// lines joined with a newline, as the framing allows.
public struct HostedAgentSSEFrame: Sendable, Equatable {
    public var event: String
    public var data: String

    public init(event: String = "", data: String) {
        self.event = event
        self.data = data
    }
}

/// Server-sent event framing for the turn stream: fields up to a blank line,
/// `data:` lines joined with a newline, comments and unknown fields ignored, and
/// an oversized frame dropped rather than buffered without bound.
public struct HostedAgentSSEFrameParser: Sendable {
    public static let maxFrameBytes = 4 << 20

    private var dataLines: [String] = []
    private var eventName = ""
    private var bufferedBytes = 0

    public init() {}

    /// Feeds one line (without its terminator). Returns a frame when the line
    /// ends one.
    public mutating func ingest(line rawLine: String) -> HostedAgentSSEFrame? {
        var line = rawLine
        if line.hasSuffix("\r") { line.removeLast() }

        if line.isEmpty {
            return flush()
        }
        if line.hasPrefix(":") {
            return nil
        }
        guard let colon = line.utf8.firstIndex(of: UInt8(ascii: ":")) else {
            return nil
        }
        let field = String(line[line.startIndex..<colon])
        var valueStart = line.utf8.index(after: colon)
        if valueStart < line.utf8.endIndex, line.utf8[valueStart] == UInt8(ascii: " ") {
            valueStart = line.utf8.index(after: valueStart)
        }

        switch field {
        case "event":
            eventName = String(line[valueStart...])
        case "data":
            let valueBytes = line.utf8.distance(from: valueStart, to: line.utf8.endIndex)
            bufferedBytes += valueBytes
            guard bufferedBytes <= Self.maxFrameBytes else {
                reset()
                return nil
            }
            dataLines.append(String(line[valueStart...]))
        default:
            break
        }
        return nil
    }

    /// Returns the last frame of a stream whose body ended without a blank line.
    public mutating func finish() -> HostedAgentSSEFrame? {
        flush()
    }

    private mutating func flush() -> HostedAgentSSEFrame? {
        defer { reset() }
        guard !dataLines.isEmpty else { return nil }
        return HostedAgentSSEFrame(event: eventName, data: dataLines.joined(separator: "\n"))
    }

    private mutating func reset() {
        dataLines.removeAll(keepingCapacity: false)
        eventName = ""
        bufferedBytes = 0
    }
}

public enum HostedAgentTurnFrameDecoder {
    /// Decodes one frame of the turn stream. A frame that carries nothing the
    /// client acts on answers nil; a frame the client does not know answers
    /// `.unsupported` so the surface can ignore it without guessing.
    public static func event(for frame: HostedAgentSSEFrame) -> HostedAgentTurnEvent? {
        let data = frame.data.trimmingCharacters(in: .whitespacesAndNewlines)
        if data == "[DONE]" {
            return .done
        }
        guard !data.isEmpty, let root = try? JSONSerialization.jsonObject(with: Data(data.utf8)) else {
            return data.isEmpty ? nil : .unsupported(type: "unreadable")
        }
        guard let object = root as? [String: Any] else {
            return .unsupported(type: "unreadable")
        }

        let declaredType = object["type"] as? String
        let frameType = declaredType ?? frame.event

        if let error = object["error"] as? [String: Any] {
            let code = error["code"] as? String ?? ""
            // A stopped turn is not a failure. zdrAgent reports a caller stop
            // as `run.failed code=stopped`; the relay may keep that word or
            // normalize it to `stopped`. Either way the surface must settle
            // the row as stopped, never as a generic failure.
            if Self.isStoppedCode(code) {
                return .stopped
            }
            return .failure(
                code: code,
                message: error["message"] as? String ?? ""
            )
        }

        if frameType == "agent_event" {
            return agentEvent(frame: frame, object: object)
        }

        // zdrAgent's own run frame vocabulary. The gateway has historically
        // normalized these (deltas as chat chunks, tools as agent_event, usage
        // at the tail), but a relay may pass the run frames through verbatim;
        // the client reads both shapes.
        switch frameType {
        case "run.started":
            return .started(Self.runStarted(from: Self.payloadObject(object)))
        case "run.failed":
            let payload = Self.payloadObject(object)
            let code = payload["code"] as? String ?? ""
            let message = payload["message"] as? String ?? ""
            return Self.isStoppedCode(code) ? .stopped : .failure(code: code, message: message)
        case "run.stopped":
            return .stopped
        case "run.completed":
            let payload = Self.payloadObject(object)
            if let usagePayload = payload["usage"] as? [String: Any] {
                return .usage(Self.usage(from: usagePayload))
            }
            return .finished(reason: "completed")
        case "delta":
            let payload = Self.payloadObject(object)
            if let text = payload["text"] as? String ?? payload["content"] as? String, !text.isEmpty {
                return .text(text)
            }
            // Not a zdrAgent delta payload: fall through to the chat-chunk
            // reader below (an `event: delta` relay may still send choices).
            break
        case "reasoning":
            let payload = Self.payloadObject(object)
            if let text = payload["text"] as? String ?? payload["reasoning"] as? String, !text.isEmpty {
                return .reasoning(text)
            }
            break
        case "tool_call", "tool_output", "tool_error", "file_change", "security_notice":
            let payload = Self.payloadObject(object)
            let runID = payload["run_id"] as? String ?? object["run_id"] as? String ?? ""
            return .tool(Self.toolEvent(eventType: frameType, payload: payload, runID: runID))
        default:
            break
        }

        if let type = declaredType {
            switch type {
            case "settled":
                return .settlement(
                    HostedAgentSettlement(
                        requestID: object["request_id"] as? String ?? "",
                        priceEUR: object["price_eur"] as? String ?? "",
                        model: object["model"] as? String ?? ""
                    )
                )
            case "notice":
                return .notice(
                    code: object["code"] as? String ?? "",
                    message: object["message"] as? String ?? ""
                )
            default:
                break
            }
        }

        if let usage = object["usage"] as? [String: Any] {
            let parsed = Self.usage(from: usage)
            if (object["choices"] as? [Any])?.isEmpty ?? true {
                return .usage(parsed)
            }
        }

        guard let choices = object["choices"] as? [[String: Any]], let first = choices.first else {
            if let type = object["type"] as? String {
                return .unsupported(type: type)
            }
            return nil
        }
        if let reason = first["finish_reason"] as? String, !reason.isEmpty {
            if Self.isStoppedCode(reason) {
                return .stopped
            }
            return .finished(reason: reason)
        }
        guard let delta = first["delta"] as? [String: Any] else {
            return nil
        }
        if let content = delta["content"] as? String, !content.isEmpty {
            return .text(content)
        }
        if let reasoning = delta["reasoning_content"] as? String ?? delta["reasoning"] as? String,
           !reasoning.isEmpty {
            return .reasoning(reasoning)
        }
        return nil
    }

    private static func agentEvent(frame: HostedAgentSSEFrame, object: [String: Any]) -> HostedAgentTurnEvent? {
        let eventType = (object["event_type"] as? String) ?? frame.event
        guard let payload = object["event"] as? [String: Any] else {
            return eventType.isEmpty ? nil : .unsupported(type: eventType)
        }
        let runID = object["run_id"] as? String ?? payload["run_id"] as? String ?? ""

        switch eventType {
        case "approval_required":
            guard let approval = approval(from: payload, runID: runID) else {
                return .unsupported(type: eventType)
            }
            return .approval(approval)
        case "run.started":
            return .started(runStarted(from: payload, fallbackRunID: runID))
        case "run.failed":
            let code = payload["code"] as? String ?? ""
            let message = payload["message"] as? String ?? ""
            return isStoppedCode(code) ? .stopped : .failure(code: code, message: message)
        case "run.stopped":
            return .stopped
        case "run.completed":
            if let usagePayload = payload["usage"] as? [String: Any] {
                return .usage(usage(from: usagePayload))
            }
            return .finished(reason: "completed")
        case "delta":
            if let text = payload["text"] as? String ?? payload["content"] as? String, !text.isEmpty {
                return .text(text)
            }
            return nil
        case "reasoning":
            if let text = payload["text"] as? String ?? payload["reasoning"] as? String, !text.isEmpty {
                return .reasoning(text)
            }
            return nil
        default:
            return .tool(toolEvent(eventType: eventType, payload: payload, runID: runID))
        }
    }

    /// A run frame's payload is the object itself, or nested under `event` /
    /// `data` when a relay wraps it.
    private static func payloadObject(_ object: [String: Any]) -> [String: Any] {
        if let event = object["event"] as? [String: Any] { return event }
        if let data = object["data"] as? [String: Any] { return data }
        return object
    }

    private static func isStoppedCode(_ code: String) -> Bool {
        switch code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        // `agent_interrupted` is the gateway's normalized wording for a
        // stopped run (both run.stopped and zdrAgent's run.failed
        // code=stopped are emitted as error.code=agent_interrupted).
        case "stopped", "agent_stopped", "agent_interrupted", "cancelled", "canceled":
            return true
        default:
            return false
        }
    }

    private static func runStarted(from payload: [String: Any], fallbackRunID: String = "") -> HostedAgentRunStarted {
        let capabilities = payload["capabilities"] as? [String: Any]
        return HostedAgentRunStarted(
            runID: payload["run_id"] as? String ?? fallbackRunID,
            conversationID: payload["conversation_id"] as? String ?? "",
            model: payload["model"] as? String ?? "",
            capabilities: HostedAgentRunCapabilities(
                contract: capabilities?["contract"] as? String ?? "",
                tools: capabilities?["tools"] as? [String] ?? [],
                version: capabilities?["version"] as? String,
                approvals: capabilities?["approvals"] as? String
            )
        )
    }

    private static func toolEvent(eventType: String, payload: [String: Any], runID: String) -> HostedAgentToolEvent {
        let paths = (payload["paths"] as? [String])?.joined(separator: ", ") ?? ""
        return HostedAgentToolEvent(
            kind: HostedAgentToolEvent.Kind(rawValue: eventType) ?? .other,
            rawType: eventType,
            runID: runID,
            tool: payload["tool"] as? String ?? "",
            callID: payload["call_id"] as? String ?? "",
            subject: payload["subject"] as? String ?? paths,
            message: (payload["message"] as? String) ?? (payload["output"] as? String) ?? ""
        )
    }

    /// Reads usage from either the OpenAI-shaped tail or zdrAgent's
    /// `run.completed` payload. Cached prompt tokens are reported at the top
    /// (`cached_tokens`) or under `prompt_tokens_details.cached_tokens`.
    private static func usage(from raw: [String: Any]) -> HostedAgentTokenUsage {
        var cached = raw["cached_tokens"] as? Int ?? 0
        if let details = raw["prompt_tokens_details"] as? [String: Any],
           let nested = details["cached_tokens"] as? Int {
            cached = nested
        }
        return HostedAgentTokenUsage(
            promptTokens: raw["prompt_tokens"] as? Int ?? 0,
            completionTokens: raw["completion_tokens"] as? Int ?? 0,
            cachedTokens: cached
        )
    }

    /// The approval frame carries the safe fields only (`approvalEventFrame`):
    /// no resume token, no risk word, the effect classifier's name instead.
    static func approval(from payload: [String: Any], runID: String) -> HostedAgentApproval? {
        guard let approvalID = payload["approval_id"] as? String, !approvalID.isEmpty else {
            return nil
        }
        var expiresAt: String?
        if let raw = payload["expires_at"] as? String, raw != "0001-01-01T00:00:00Z" {
            expiresAt = raw
        }
        return HostedAgentApproval(
            id: approvalID,
            runID: runID,
            callID: payload["call_id"] as? String ?? "",
            tool: payload["tool"] as? String ?? "",
            effect: payload["effect"] as? String ?? "",
            summary: payload["summary"] as? String ?? "",
            command: payload["command"] as? String ?? "",
            target: payload["target"] as? String ?? "",
            state: HostedAgentApprovalState(rawValue: ((payload["state"] as? String) ?? "pending").lowercased()) ?? .pending,
            expiresAt: expiresAt
        )
    }
}

// MARK: - Honest connection state

/// What the phone can actually vouch for. Every screen that shows a connection
/// reads this value; nothing derives a "connected" badge from optimism.
///
/// `streaming` is a turn with an open request. There is no idle socket to keep
/// warm: the account API has no persistent stream, so "connected" is the last
/// answer that came back, and `idle` is a surface with nothing loaded yet.
public enum HostedAgentConnectionState: Sendable, Equatable {
    case signedOut
    case idle
    case connecting
    case ready
    /// A turn is in flight and its frames are arriving.
    case streaming
    case reconnecting(attempt: Int, retryInSeconds: Int)
    case offline
    case failed(String, String?)

    public var displayName: String {
        switch self {
        case .signedOut: "Signed out"
        case .idle: "Ready"
        case .connecting: "Connecting"
        case .ready: "Connected"
        case .streaming: "Streaming"
        case .reconnecting(let attempt, let retryInSeconds):
            "Reconnecting (attempt \(attempt)) · retrying in \(retryInSeconds)s"
        case .offline: "Offline"
        case .failed: "Needs attention"
        }
    }

    public var isConnected: Bool {
        switch self {
        case .ready, .streaming: true
        default: false
        }
    }

    public var symbolName: String {
        switch self {
        case .signedOut: "person.crop.circle.badge.questionmark"
        case .idle: "circle"
        case .connecting, .reconnecting: "arrow.triangle.2.circlepath"
        case .ready: "checkmark.circle"
        case .streaming: "bolt.horizontal.circle"
        case .offline: "wifi.slash"
        case .failed: "exclamationmark.triangle"
        }
    }
}


// MARK: - Errors

/// A failed call, described the way the platform describes it: the HTTP status,
/// the machine code of its error body, the request id the response carried, and
/// the sentence the gateway wrote for a person.
public struct HostedAgentError: Error, LocalizedError, Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        /// No credential, or the session cookie is gone (401).
        case notSignedIn
        /// The session exists but cannot act (403: csrf, stepup_required, beta_required, ...).
        case forbidden
        case notFound
        /// The card or the agent changed under the caller (409).
        case conflict
        /// The card is past its deadline (410).
        case gone
        case paymentRequired
        case rateLimited
        case serverUnavailable
        case offline
        case invalidResponse
        case streamClosed
        /// An error frame inside a turn stream (`agent_interrupted`, plans, ...).
        case turn
        /// The route exists but this deployment/agent does not offer it
        /// (for example settings on a transport that predates the route).
        case unsupported
    }

    public var kind: Kind
    public var status: Int?
    public var code: String?
    public var requestID: String?
    public var retryAfterSeconds: Int?
    public var detail: String?

    public init(
        kind: Kind,
        status: Int? = nil,
        code: String? = nil,
        requestID: String? = nil,
        retryAfterSeconds: Int? = nil,
        detail: String? = nil
    ) {
        self.kind = kind
        self.status = status
        self.code = code
        self.requestID = requestID
        self.retryAfterSeconds = retryAfterSeconds
        self.detail = detail
    }

    /// The failure as the surface words it. The request id is appended when the
    /// response carried one, so a person can quote it to support.
    public var errorDescription: String? {
        var sentence: String
        switch kind {
        case .notSignedIn:
            sentence = "Sign in with zdr.sh to reach your agent."
        case .forbidden:
            switch code {
            case "stepup_required":
                sentence = "Confirm it is you to continue."
            case "csrf":
                sentence = "Your session's security token expired. Try again."
            case "account_suspended":
                sentence = "This account cannot make requests right now."
            case "redirect_blocked":
                sentence = "Unexpected redirect was blocked."
            default:
                sentence = "This account may not do that right now."
            }
        case .notFound:
            sentence = "You do not have an agent yet, or it was deleted."
        case .conflict:
            sentence = detail?.isEmpty == false ? detail! : "Someone already answered this."
        case .gone:
            sentence = "This card expired before it was answered."
        case .paymentRequired:
            sentence = "No usage credit remaining on this account."
        case .rateLimited:
            sentence = "Too many requests. Try again shortly."
        case .serverUnavailable:
            sentence = "ZDR Cloud is not answering right now."
        case .offline:
            sentence = "Your agent is unreachable right now."
        case .invalidResponse:
            // The status and machine code are apposite: "unreadable" alone
            // leaves a person with nothing to quote and support with nothing
            // to look up.
            if let status {
                let code = code.map { " \($0)" } ?? ""
                sentence = "ZDR Cloud sent an unreadable answer (HTTP \(status)\(code))."
            } else {
                sentence = "ZDR Cloud sent an unreadable answer."
            }
        case .streamClosed:
            sentence = "The connection to your agent closed."
        case .turn:
            sentence = detail?.isEmpty == false ? detail! : "Your agent stopped before it finished this answer."
        case .unsupported:
            sentence = detail?.isEmpty == false ? detail! : "This agent does not support that."
        }
        if let requestID, !requestID.isEmpty {
            sentence += " (request \(requestID))"
        }
        return sentence
    }

    public var isRetryable: Bool {
        switch kind {
        case .offline, .serverUnavailable, .rateLimited, .streamClosed:
            true
        default:
            false
        }
    }
}
