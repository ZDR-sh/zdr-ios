import Foundation
import os

// MARK: - Arbitrary JSON Value

/// Sendable, Codable representation of arbitrary JSON values (e.g. tool call arguments).
public enum JSONValue: Sendable, Hashable, Codable {
    private static let prettyEncoderLock = OSAllocatedUnfairLock<JSONEncoder>(initialState: {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }())
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
        } else if let intVal = try? container.decode(Int64.self) {
            self = .int(intVal)
        } else if let doubleVal = try? container.decode(Double.self) {
            self = .double(doubleVal)
        } else if let stringVal = try? container.decode(String.self) {
            self = .string(stringVal)
        } else if let arrayVal = try? container.decode([JSONValue].self) {
            self = .array(arrayVal)
        } else if let objectVal = try? container.decode([String: JSONValue].self) {
            self = .object(objectVal)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    /// Pretty-printed JSON string for inspection in code wells.
    public var prettyPrinted: String {
        let encoded = Self.prettyEncoderLock.withLock { encoder in
            try? encoder.encode(self)
        }
        guard let data = encoded,
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    /// Extracts a string property if this value is a JSON object.
    public func stringValue(forKey key: String) -> String? {
        guard case .object(let map) = self,
              case .string(let value) = map[key] else {
            return nil
        }
        return value
    }
}

// MARK: - Branded ID Validation

public enum ZDRBrandedID: Sendable {
    /// Matches `zdr-types` `branded_id!`: 1..=128 ASCII bytes, `[A-Za-z0-9-_.:]`, no `".."`.
    public static func isValid(_ raw: String) -> Bool {
        let utf8 = raw.utf8
        guard !utf8.isEmpty, utf8.count <= 128, !raw.contains("..") else {
            return false
        }
        return utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) // 0-9
                || (byte >= 0x41 && byte <= 0x5A) // A-Z
                || (byte >= 0x61 && byte <= 0x7A) // a-z
                || byte == 0x2D // -
                || byte == 0x5F // _
                || byte == 0x2E // .
                || byte == 0x3A // :
        }
    }

    /// Matches the host's remote MicroVM box-id policy: 1..=64 ASCII bytes,
    /// `[A-Za-z0-9._-]`, no `".."`. Deliberately narrower than a path segment.
    public static func isValidMicroVmBoxID(_ raw: String) -> Bool {
        let utf8 = raw.utf8
        guard !utf8.isEmpty, utf8.count <= 64, !raw.contains("..") else { return false }
        return utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2D
                || byte == 0x5F
                || byte == 0x2E
        }
    }

    /// Matches the host's idempotency-key syntax: 1..=128 ASCII bytes,
    /// `[A-Za-z0-9._:-]`, no `".."`.
    public static func isValidMicroVmIdempotencyKey(_ raw: String) -> Bool {
        let utf8 = raw.utf8
        guard !utf8.isEmpty, utf8.count <= 128, !raw.contains("..") else { return false }
        return utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2D
                || byte == 0x5F
                || byte == 0x2E
                || byte == 0x3A
        }
    }

    public static func makeRequestID() -> String {
        "req-\(UUID().uuidString.lowercased())"
    }

    public static func makeSessionID() -> String {
        "session-\(UUID().uuidString.lowercased())"
    }
}

// MARK: - Scalar String Enums

public enum ReasoningEffort: String, Codable, Sendable, CaseIterable, Hashable {
    case off
    case low
    case medium
    case high
    case max

    public var displayName: String {
        switch self {
        case .off: "Off"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .max: "Max"
        }
    }
}

public enum ExecutionMode: String, Codable, Sendable, CaseIterable, Hashable {
    case build
    case plan

    public var displayName: String {
        switch self {
        case .build: "Build"
        case .plan: "Plan"
        }
    }
}

/// Safe permission presets exposed to iOS.
/// Unrestricted full-access mode is intentionally omitted at compile time.
public enum PermissionMode: String, Codable, Sendable, CaseIterable, Hashable {
    case readOnly = "read-only"
    case workspaceWrite = "workspace-write"
    case autoReview = "auto-review"

    public var displayName: String {
        switch self {
        case .readOnly: "Read only"
        case .workspaceWrite: "Workspace write"
        case .autoReview: "Auto review"
        }
    }
}

public enum SandboxKind: String, Codable, Sendable, Hashable {
    case seatbeltOrLandlock = "seatbelt-or-landlock"
    case firecrackerMicroVm = "firecracker-micro-vm"
    case readOnlyVfs = "read-only-vfs"
    case unsandboxedApproved = "unsandboxed-approved"

    public var displayName: String {
        switch self {
        case .seatbeltOrLandlock: "Workspace sandbox"
        case .firecrackerMicroVm: "Isolated container"
        case .readOnlyVfs: "Read-only sandbox"
        case .unsandboxedApproved: "Direct host execution"
        }
    }
}

public enum RiskTier: String, Codable, Sendable, Hashable, Comparable {
    case safe
    case low
    case medium
    case high
    case critical

    private var sortOrder: Int {
        switch self {
        case .safe: 0
        case .low: 1
        case .medium: 2
        case .high: 3
        case .critical: 4
        }
    }

    public static func < (lhs: RiskTier, rhs: RiskTier) -> Bool {
        lhs.sortOrder < rhs.sortOrder
    }

    /// Server-enforced minimum hold-to-confirm duration in milliseconds.
    public var requiredHoldMs: UInt64 {
        switch self {
        case .safe, .low, .medium: 0
        case .high: 900
        case .critical: 1400
        }
    }

    public var displayName: String {
        switch self {
        case .safe: "Safe"
        case .low: "Low risk"
        case .medium: "Medium risk"
        case .high: "High risk"
        case .critical: "Critical risk"
        }
    }
}

public enum FinishReason: String, Codable, Sendable, Hashable {
    case stop
    case toolCalls = "tool-calls"
    case maxTokens = "max-tokens"
    case aborted
    case error
}

public enum ApprovalDecisionKind: String, Codable, Sendable, Hashable {
    case allowOnce = "allow-once"
    case allowWithRule = "allow-with-rule"
    case deny
}

public enum PlanReviewDecision: String, Codable, Sendable, Hashable {
    case approveAndBuild = "approve-and-build"
    case requestChanges = "request-changes"
    case keepPlanning = "keep-planning"
}

public enum MessageRole: String, Codable, Sendable, Hashable {
    case system
    case developer
    case user
    case assistant
    case tool
}

public enum GoalStatus: String, Codable, Sendable, Hashable {
    case active
    case completed
    case paused
    case blocked
}

public enum TodoStatus: String, Codable, Sendable, Hashable {
    case pending
    case inProgress = "in-progress"
    case completed
}

public enum SwarmLaneStatus: String, Codable, Sendable, Hashable {
    case queued
    case working
    case waitingApproval = "waiting-approval"
    case completed
    case failed
}

public enum TraceSpanKind: String, Codable, Sendable, Hashable {
    case orchestrator
    case thinking
    case toolCall = "tool-call"
    case subagent
    case verification
    case compaction
}

// MARK: - Strict Client Bounds Validation

public enum WireValidationError: Error, LocalizedError, Sendable, Equatable {
    case invalidRequestID
    case invalidAuthToken
    case invalidIdentifier(String)
    case emptyPrompt
    case promptTooLarge
    case tooManyAttachments
    case invalidGoalRounds
    case invalidSwarmWorkers
    case invalidBoostCandidates
    case invalidWorktreeSlug
    case queryTooLong
    case invalidApprovalCommandPreview
    case invalidRuleGrant(String)
    case invalidMicroVmBoxID
    case invalidMicroVmCommand
    case invalidMicroVmCwd
    case invalidMicroVmTimeout
    case invalidMicroVmIdempotencyKey

    public var errorDescription: String? {
        switch self {
        case .invalidRequestID:
            return "The request could not be prepared. Please try again."
        case .invalidAuthToken:
            return "Your local connection token is invalid. Please reconnect."
        case .invalidIdentifier:
            return "A session identifier is invalid."
        case .emptyPrompt:
            return "Enter a message before sending."
        case .promptTooLarge:
            return "Your message is too long to send."
        case .tooManyAttachments:
            return "You can attach at most 32 files per message."
        case .invalidGoalRounds:
            return "Goal rounds must be between 1 and 256."
        case .invalidSwarmWorkers:
            return "Worker count must be between 1 and 16."
        case .invalidBoostCandidates:
            return "Candidate count must be between 2 and 6."
        case .invalidWorktreeSlug:
            return "Branch name may only contain letters, numbers, hyphens, and underscores."
        case .queryTooLong:
            return "Search query is too long."
        case .invalidApprovalCommandPreview:
            return "Command preview is invalid."
        case .invalidRuleGrant(let reason):
            return reason
        case .invalidMicroVmBoxID:
            return "Choose a valid MicroVM box."
        case .invalidMicroVmCommand:
            return "Enter a command, up to 8 KiB."
        case .invalidMicroVmCwd:
            return "The working directory is invalid."
        case .invalidMicroVmTimeout:
            return "Timeout must be between 1 and 600 seconds."
        case .invalidMicroVmIdempotencyKey:
            return "The request key is invalid. Try running the command again."
        }
    }
}

// MARK: - ClientEnvelope, ClientCommand, ApprovalRuleGrant, SlashInvocation (deny_unknown_fields parity)

public enum ApprovalRuleGrant: Codable, Sendable, Equatable, Hashable {
    case toolOnly(toolName: String)
    case commandPrefix(prefix: String)

    private enum CodingKeys: String, CodingKey {
        case scope
        case toolName = "tool_name"
        case prefix
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let scope = try container.decode(String.self, forKey: .scope)
        switch scope {
        case "tool-only":
            let toolName = try container.decode(String.self, forKey: .toolName)
            self = .toolOnly(toolName: toolName)
        case "command-prefix":
            let prefix = try container.decode(String.self, forKey: .prefix)
            self = .commandPrefix(prefix: prefix)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .scope,
                in: container,
                debugDescription: "Unknown ApprovalRuleGrant scope: \(scope)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .toolOnly(let toolName):
            try container.encode("tool-only", forKey: .scope)
            try container.encode(toolName, forKey: .toolName)
        case .commandPrefix(let prefix):
            try container.encode("command-prefix", forKey: .scope)
            try container.encode(prefix, forKey: .prefix)
        }
    }

    /// Shells and script interpreters forbidden as reusable command-prefix grants (v0.13.0 H10 parity).
    public static let forbiddenCommandPrefixExecutables: Set<String> = [
        "bash", "sh", "zsh", "python", "python3", "node", "ruby", "perl", "php", "swift", "osascript"
    ]

    /// True if a tool name is disallowed for `tool-only` reusable rules.
    public static func isForbiddenToolOnlyName(_ raw: String) -> Bool {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized.isEmpty
            || normalized == "bash"
            || normalized == "shell"
            || normalized == "exec"
            || normalized == "microvm_exec"
            || normalized == "mcpfs_invoke"
            || normalized.hasPrefix("mcp_")
            || normalized.hasPrefix("plugin_")
    }

    /// Extracts the effective leading executable basename from a shell command preview, skipping
    /// leading environment assignments (`FOO=bar`) and `env` wrappers.
    public static func leadingExecutableBasename(from command: String) -> String? {
        let tokens = command.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if token.contains("="), !token.hasPrefix("="), !token.hasPrefix("-") {
                index += 1
                continue
            }
            let base = (token as NSString).lastPathComponent.lowercased()
            if base == "env" {
                index += 1
                while index < tokens.count, tokens[index].hasPrefix("-") {
                    index += 1
                }
                continue
            }
            return base.isEmpty ? nil : base
        }
        return nil
    }

    /// Computes a safe 1-2 token command-prefix suggestion for low/medium-risk shell commands,
    /// returning `nil` for shells, script interpreters, or chained commands.
    public static func suggestedSafeCommandPrefix(for commandPreview: String) -> String? {
        let trimmed = commandPreview.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return nil }
        let forbiddenShellChars = CharacterSet(charactersIn: ";&|`$><\n\r")
        guard trimmed.rangeOfCharacter(from: forbiddenShellChars) == nil else { return nil }
        guard let executable = leadingExecutableBasename(from: trimmed),
              !forbiddenCommandPrefixExecutables.contains(executable) else {
            return nil
        }
        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return nil }
        let candidate: String
        if tokens.count >= 2 && !tokens[1].hasPrefix("-") {
            candidate = "\(tokens[0]) \(tokens[1])"
        } else {
            candidate = tokens[0]
        }
        guard candidate.count >= 4, candidate.count <= 80 else { return nil }
        return candidate
    }

    /// Validates client-side parity with server `ApprovalBroker` rule grant restrictions (incl. H10).
    public func validate(for challenge: ApprovalChallenge) throws {
        if challenge.riskTier >= .high {
            throw WireValidationError.invalidRuleGrant(
                "Reusable rules are not allowed for high-risk actions."
            )
        }
        let challengeTool = challenge.toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if challengeTool == "microvm_exec" {
            throw WireValidationError.invalidRuleGrant(
                "Reusable rules are not allowed for this tool."
            )
        }
        switch self {
        case .toolOnly(let toolName):
            let normalizedTool = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalizedTool == "mcpfs_invoke"
                || normalizedTool.hasPrefix("mcp_")
                || normalizedTool.hasPrefix("plugin_")
                || challengeTool == "mcpfs_invoke"
                || challengeTool.hasPrefix("mcp_")
                || challengeTool.hasPrefix("plugin_") {
                throw WireValidationError.invalidRuleGrant(
                    "Reusable rules are not allowed for plugin or external tools."
                )
            }
            if normalizedTool == "bash"
                || normalizedTool == "shell"
                || normalizedTool == "exec"
                || normalizedTool == "microvm_exec"
                || normalizedTool.isEmpty {
                throw WireValidationError.invalidRuleGrant(
                    "Shell commands require a specific command prefix rule."
                )
            }
        case .commandPrefix(let prefix):
            let trimmed = prefix.trimmingCharacters(in: .whitespaces)
            guard trimmed.count >= 4, trimmed.count <= 80 else {
                throw WireValidationError.invalidRuleGrant(
                    "Command prefix must be between 4 and 80 characters."
                )
            }
            let forbiddenShellChars = CharacterSet(charactersIn: ";&|`$><\n\r")
            guard trimmed.rangeOfCharacter(from: forbiddenShellChars) == nil else {
                throw WireValidationError.invalidRuleGrant(
                    "Command prefix cannot contain shell chaining operators."
                )
            }
            if let executable = Self.leadingExecutableBasename(from: trimmed),
               Self.forbiddenCommandPrefixExecutables.contains(executable) {
                throw WireValidationError.invalidRuleGrant(
                    "Reusable command prefix rules are not allowed for shells or script interpreters."
                )
            }
            let preview = challenge.commandPreview.trimmingCharacters(in: .whitespaces)
            let matchesBoundary = preview == trimmed
                || preview.hasPrefix(trimmed + " ")
                || preview.hasPrefix(trimmed + "\t")
            guard matchesBoundary else {
                throw WireValidationError.invalidRuleGrant(
                    "Command prefix must match the start of the approved command."
                )
            }
        }
    }
}

public enum SlashInvocation: Codable, Sendable, Equatable, Hashable {
    case plan(objective: String)
    case goal(title: String, maxRounds: UInt32)
    case swarm(objective: String, workers: Int)
    case boost(prompt: String, candidates: Int)
    case learn(skillSlug: String?)
    case compact

    private enum CodingKeys: String, CodingKey {
        case command
        case objective
        case title
        case maxRounds = "max_rounds"
        case workers
        case prompt
        case candidates
        case skillSlug = "skill_slug"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let command = try container.decode(String.self, forKey: .command)
        switch command {
        case "plan":
            self = .plan(objective: try container.decode(String.self, forKey: .objective))
        case "goal":
            self = .goal(
                title: try container.decode(String.self, forKey: .title),
                maxRounds: try container.decode(UInt32.self, forKey: .maxRounds)
            )
        case "swarm":
            self = .swarm(
                objective: try container.decode(String.self, forKey: .objective),
                workers: try container.decode(Int.self, forKey: .workers)
            )
        case "boost":
            self = .boost(
                prompt: try container.decode(String.self, forKey: .prompt),
                candidates: try container.decode(Int.self, forKey: .candidates)
            )
        case "learn":
            self = .learn(skillSlug: try container.decodeIfPresent(String.self, forKey: .skillSlug))
        case "compact":
            self = .compact
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .command,
                in: container,
                debugDescription: "Unknown SlashInvocation command: \(command)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .plan(let objective):
            try container.encode("plan", forKey: .command)
            try container.encode(objective, forKey: .objective)
        case .goal(let title, let maxRounds):
            try container.encode("goal", forKey: .command)
            try container.encode(title, forKey: .title)
            try container.encode(maxRounds, forKey: .maxRounds)
        case .swarm(let objective, let workers):
            try container.encode("swarm", forKey: .command)
            try container.encode(objective, forKey: .objective)
            try container.encode(workers, forKey: .workers)
        case .boost(let prompt, let candidates):
            try container.encode("boost", forKey: .command)
            try container.encode(prompt, forKey: .prompt)
            try container.encode(candidates, forKey: .candidates)
        case .learn(let skillSlug):
            try container.encode("learn", forKey: .command)
            try container.encode(skillSlug, forKey: .skillSlug)
        case .compact:
            try container.encode("compact", forKey: .command)
        }
    }
}

/// Inline image attachment forwarded on `ClientCommand.submitPrompt` (`zdr-harness` v0.13.0+).
public struct WireImageAttachment: Codable, Sendable, Equatable, Hashable {
    public let mediaType: String
    public let dataBase64: String
    public let filename: String?

    private enum CodingKeys: String, CodingKey {
        case mediaType = "media_type"
        case dataBase64 = "data_base64"
        case filename
    }

    public init(mediaType: String, dataBase64: String, filename: String? = nil) {
        self.mediaType = mediaType
        self.dataBase64 = dataBase64
        self.filename = filename
    }
}

/// Wire-exact `zdr-types::ClientCommand` (`#[serde(deny_unknown_fields, tag = "kind", rename_all = "kebab-case")]`).
public enum ClientCommand: Codable, Sendable, Equatable {
    case ping
    case getSnapshot
    case getState(sessionID: String?)
    case createSession(cwd: String?, model: String?, title: String?)
    case resumeSession(sessionID: String)
    case forkSession(sessionID: String, upToSeq: UInt64?)
    case submitPrompt(
        sessionID: String,
        prompt: String,
        attachments: [String],
        imageAttachments: [WireImageAttachment]? = nil
    )
    case cancelTurn(sessionID: String)
    case editMessage(sessionID: String, messageIndex: Int, newText: String)
    case regenerateTurn(sessionID: String)
    case deleteSession(sessionID: String)
    case renameSession(sessionID: String, title: String)
    case resumeFromSeq(lastSeq: UInt64)
    case getGitDiff(sessionID: String)
    case resolveApproval(
        sessionID: String,
        challengeID: String,
        macHex: String,
        decision: ApprovalDecisionKind,
        ruleGrant: ApprovalRuleGrant?
    )
    case setModel(sessionID: String, model: String, effort: ReasoningEffort)
    case setExecutionMode(sessionID: String, mode: ExecutionMode)
    case setPermissionMode(sessionID: String, mode: PermissionMode)
    case reviewPlan(sessionID: String, decision: PlanReviewDecision, feedback: String?)
    case invokeSlash(sessionID: String, slash: SlashInvocation)
    case rewindCheckpoint(sessionID: String, checkpointID: String)
    case createWorktree(sessionID: String, slug: String?)
    case listWorkspaceFiles(sessionID: String, query: String?)
    case requestToolApproval(sessionID: String, command: String?)
    case verifyAuditChain
    case listBoxes(refresh: Bool)
    case getBoxDetails(boxID: String, logsTail: UInt32?)
    case microVmExec(
        boxID: String,
        command: String,
        cwd: String?,
        timeoutSeconds: UInt64?,
        idempotencyKey: String?
    )

    private enum CodingKeys: String, CodingKey {
        case kind
        case sessionID = "session_id"
        case cwd
        case model
        case title
        case upToSeq = "up_to_seq"
        case prompt
        case attachments
        case imageAttachments = "image_attachments"
        case messageIndex = "message_index"
        case newText = "new_text"
        case lastSeq = "last_seq"
        case challengeID = "challenge_id"
        case macHex = "mac_hex"
        case decision
        case ruleGrant = "rule_grant"
        case effort
        case mode
        case feedback
        case slash
        case checkpointID = "checkpoint_id"
        case slug
        case query
        case command
        case refresh
        case boxID = "box_id"
        case logsTail = "logs_tail"
        case timeoutSeconds = "timeout_s"
        case idempotencyKey = "idempotency_key"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "ping":
            self = .ping
        case "get-snapshot":
            self = .getSnapshot
        case "get-state":
            self = .getState(sessionID: try container.decodeIfPresent(String.self, forKey: .sessionID))
        case "create-session":
            self = .createSession(
                cwd: try container.decodeIfPresent(String.self, forKey: .cwd),
                model: try container.decodeIfPresent(String.self, forKey: .model),
                title: try container.decodeIfPresent(String.self, forKey: .title)
            )
        case "resume-session":
            self = .resumeSession(sessionID: try container.decode(String.self, forKey: .sessionID))
        case "fork-session":
            self = .forkSession(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                upToSeq: try container.decodeIfPresent(UInt64.self, forKey: .upToSeq)
            )
        case "submit-prompt":
            self = .submitPrompt(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                prompt: try container.decode(String.self, forKey: .prompt),
                attachments: try container.decode([String].self, forKey: .attachments),
                imageAttachments: try container.decodeIfPresent([WireImageAttachment].self, forKey: .imageAttachments)
            )
        case "cancel-turn":
            self = .cancelTurn(sessionID: try container.decode(String.self, forKey: .sessionID))
        case "edit-message":
            self = .editMessage(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                messageIndex: try container.decode(Int.self, forKey: .messageIndex),
                newText: try container.decode(String.self, forKey: .newText)
            )
        case "regenerate-turn":
            self = .regenerateTurn(sessionID: try container.decode(String.self, forKey: .sessionID))
        case "delete-session":
            self = .deleteSession(sessionID: try container.decode(String.self, forKey: .sessionID))
        case "rename-session":
            self = .renameSession(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                title: try container.decode(String.self, forKey: .title)
            )
        case "resume-from-seq":
            self = .resumeFromSeq(lastSeq: try container.decode(UInt64.self, forKey: .lastSeq))
        case "get-git-diff":
            self = .getGitDiff(sessionID: try container.decode(String.self, forKey: .sessionID))
        case "resolve-approval":
            self = .resolveApproval(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                challengeID: try container.decode(String.self, forKey: .challengeID),
                macHex: try container.decode(String.self, forKey: .macHex),
                decision: try container.decode(ApprovalDecisionKind.self, forKey: .decision),
                ruleGrant: try container.decodeIfPresent(ApprovalRuleGrant.self, forKey: .ruleGrant)
            )
        case "set-model":
            self = .setModel(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                model: try container.decode(String.self, forKey: .model),
                effort: try container.decode(ReasoningEffort.self, forKey: .effort)
            )
        case "set-execution-mode":
            self = .setExecutionMode(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                mode: try container.decode(ExecutionMode.self, forKey: .mode)
            )
        case "set-permission-mode":
            self = .setPermissionMode(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                mode: try container.decode(PermissionMode.self, forKey: .mode)
            )
        case "review-plan":
            self = .reviewPlan(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                decision: try container.decode(PlanReviewDecision.self, forKey: .decision),
                feedback: try container.decodeIfPresent(String.self, forKey: .feedback)
            )
        case "invoke-slash":
            self = .invokeSlash(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                slash: try container.decode(SlashInvocation.self, forKey: .slash)
            )
        case "rewind-checkpoint":
            self = .rewindCheckpoint(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                checkpointID: try container.decode(String.self, forKey: .checkpointID)
            )
        case "create-worktree":
            self = .createWorktree(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                slug: try container.decodeIfPresent(String.self, forKey: .slug)
            )
        case "list-workspace-files":
            self = .listWorkspaceFiles(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                query: try container.decodeIfPresent(String.self, forKey: .query)
            )
        case "request-tool-approval":
            self = .requestToolApproval(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                command: try container.decodeIfPresent(String.self, forKey: .command)
            )
        case "verify-audit-chain":
            self = .verifyAuditChain
        case "list-boxes":
            self = .listBoxes(
                refresh: try container.decodeIfPresent(Bool.self, forKey: .refresh) ?? false
            )
        case "get-box-details":
            self = .getBoxDetails(
                boxID: try container.decode(String.self, forKey: .boxID),
                logsTail: try container.decodeIfPresent(UInt32.self, forKey: .logsTail)
            )
        case "micro-vm-exec":
            self = .microVmExec(
                boxID: try container.decode(String.self, forKey: .boxID),
                command: try container.decode(String.self, forKey: .command),
                cwd: try container.decodeIfPresent(String.self, forKey: .cwd),
                timeoutSeconds: try container.decodeIfPresent(UInt64.self, forKey: .timeoutSeconds),
                idempotencyKey: try container.decodeIfPresent(String.self, forKey: .idempotencyKey)
            )
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription: "Unknown ClientCommand kind: \(kind)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .ping:
            try container.encode("ping", forKey: .kind)
        case .getSnapshot:
            try container.encode("get-snapshot", forKey: .kind)
        case .getState(let sessionID):
            try container.encode("get-state", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
        case .createSession(let cwd, let model, let title):
            try container.encode("create-session", forKey: .kind)
            try container.encode(cwd, forKey: .cwd)
            try container.encode(model, forKey: .model)
            try container.encode(title, forKey: .title)
        case .resumeSession(let sessionID):
            try container.encode("resume-session", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
        case .forkSession(let sessionID, let upToSeq):
            try container.encode("fork-session", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(upToSeq, forKey: .upToSeq)
        case .submitPrompt(let sessionID, let prompt, let attachments, let imageAttachments):
            try container.encode("submit-prompt", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(prompt, forKey: .prompt)
            try container.encode(attachments, forKey: .attachments)
            // Omit `image_attachments` when nil or empty for strict v0.12.x `deny_unknown_fields` compatibility.
            if let imageAttachments, !imageAttachments.isEmpty {
                try container.encode(imageAttachments, forKey: .imageAttachments)
            }
        case .cancelTurn(let sessionID):
            try container.encode("cancel-turn", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
        case .editMessage(let sessionID, let messageIndex, let newText):
            try container.encode("edit-message", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(messageIndex, forKey: .messageIndex)
            try container.encode(newText, forKey: .newText)
        case .regenerateTurn(let sessionID):
            try container.encode("regenerate-turn", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
        case .deleteSession(let sessionID):
            try container.encode("delete-session", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
        case .renameSession(let sessionID, let title):
            try container.encode("rename-session", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(title, forKey: .title)
        case .resumeFromSeq(let lastSeq):
            try container.encode("resume-from-seq", forKey: .kind)
            try container.encode(lastSeq, forKey: .lastSeq)
        case .getGitDiff(let sessionID):
            try container.encode("get-git-diff", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
        case .resolveApproval(let sessionID, let challengeID, let macHex, let decision, let ruleGrant):
            try container.encode("resolve-approval", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(challengeID, forKey: .challengeID)
            try container.encode(macHex, forKey: .macHex)
            try container.encode(decision, forKey: .decision)
            try container.encode(ruleGrant, forKey: .ruleGrant)
        case .setModel(let sessionID, let model, let effort):
            try container.encode("set-model", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(model, forKey: .model)
            try container.encode(effort, forKey: .effort)
        case .setExecutionMode(let sessionID, let mode):
            try container.encode("set-execution-mode", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(mode, forKey: .mode)
        case .setPermissionMode(let sessionID, let mode):
            try container.encode("set-permission-mode", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(mode, forKey: .mode)
        case .reviewPlan(let sessionID, let decision, let feedback):
            try container.encode("review-plan", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(decision, forKey: .decision)
            try container.encode(feedback, forKey: .feedback)
        case .invokeSlash(let sessionID, let slash):
            try container.encode("invoke-slash", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(slash, forKey: .slash)
        case .rewindCheckpoint(let sessionID, let checkpointID):
            try container.encode("rewind-checkpoint", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(checkpointID, forKey: .checkpointID)
        case .createWorktree(let sessionID, let slug):
            try container.encode("create-worktree", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(slug, forKey: .slug)
        case .listWorkspaceFiles(let sessionID, let query):
            try container.encode("list-workspace-files", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(query, forKey: .query)
        case .requestToolApproval(let sessionID, let command):
            try container.encode("request-tool-approval", forKey: .kind)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(command, forKey: .command)
        case .verifyAuditChain:
            try container.encode("verify-audit-chain", forKey: .kind)
        case .listBoxes(let refresh):
            try container.encode("list-boxes", forKey: .kind)
            try container.encode(refresh, forKey: .refresh)
        case .getBoxDetails(let boxID, let logsTail):
            try container.encode("get-box-details", forKey: .kind)
            try container.encode(boxID, forKey: .boxID)
            if let logsTail {
                try container.encode(logsTail, forKey: .logsTail)
            }
        case .microVmExec(let boxID, let command, let cwd, let timeoutSeconds, let idempotencyKey):
            try container.encode("micro-vm-exec", forKey: .kind)
            try container.encode(boxID, forKey: .boxID)
            try container.encode(command, forKey: .command)
            // Omit nil optional fields so legacy `deny_unknown_fields` peers see
            // the original minimal box_id/command shape.
            if let cwd { try container.encode(cwd, forKey: .cwd) }
            if let timeoutSeconds { try container.encode(timeoutSeconds, forKey: .timeoutSeconds) }
            if let idempotencyKey { try container.encode(idempotencyKey, forKey: .idempotencyKey) }
        }
    }

    /// Validates command bounds matching `zdr-types::ClientEnvelope::validate_bounds()`.
    public func validateBounds() throws {
        switch self {
        case .ping, .getSnapshot, .verifyAuditChain, .resumeFromSeq, .listBoxes:
            break
        case .getBoxDetails(let boxID, _):
            guard ZDRBrandedID.isValidMicroVmBoxID(boxID) else {
                throw WireValidationError.invalidMicroVmBoxID
            }
        case .microVmExec(let boxID, let command, let cwd, let timeoutSeconds, let idempotencyKey):
            guard ZDRBrandedID.isValidMicroVmBoxID(boxID) else {
                throw WireValidationError.invalidMicroVmBoxID
            }
            if command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || command.utf8.count > 8192
                || command.utf8.contains(0)
            {
                throw WireValidationError.invalidMicroVmCommand
            }
            if let cwd, cwd.utf8.count > 1024 || cwd.utf8.contains(0) {
                throw WireValidationError.invalidMicroVmCwd
            }
            if let timeoutSeconds, !(1...600).contains(timeoutSeconds) {
                throw WireValidationError.invalidMicroVmTimeout
            }
            if let idempotencyKey,
               !ZDRBrandedID.isValidMicroVmIdempotencyKey(idempotencyKey)
            {
                throw WireValidationError.invalidMicroVmIdempotencyKey
            }
        case .getState(let sessionID):
            if let sid = sessionID, !ZDRBrandedID.isValid(sid) {
                throw WireValidationError.invalidIdentifier("session_id")
            }
        case .createSession:
            break
        case .resumeSession(let sessionID),
             .cancelTurn(let sessionID),
             .regenerateTurn(let sessionID),
             .deleteSession(let sessionID),
             .getGitDiff(let sessionID):
            guard ZDRBrandedID.isValid(sessionID) else {
                throw WireValidationError.invalidIdentifier("session_id")
            }
        case .editMessage(let sessionID, let messageIndex, let newText):
            guard ZDRBrandedID.isValid(sessionID) else {
                throw WireValidationError.invalidIdentifier("session_id")
            }
            guard messageIndex >= 0 else {
                throw WireValidationError.invalidIdentifier("message_index")
            }
            if newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw WireValidationError.emptyPrompt
            }
            if newText.utf8.count > 256 * 1024 {
                throw WireValidationError.promptTooLarge
            }
        case .renameSession(let sessionID, let title):
            guard ZDRBrandedID.isValid(sessionID) else {
                throw WireValidationError.invalidIdentifier("session_id")
            }
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw WireValidationError.emptyPrompt
            }
            if title.utf8.count > 256 {
                throw WireValidationError.promptTooLarge
            }
        case .forkSession(let sessionID, _):
            guard ZDRBrandedID.isValid(sessionID) else {
                throw WireValidationError.invalidIdentifier("session_id")
            }
        case .submitPrompt(let sessionID, let prompt, let attachments, let imageAttachments):
            guard ZDRBrandedID.isValid(sessionID) else {
                throw WireValidationError.invalidIdentifier("session_id")
            }
            if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw WireValidationError.emptyPrompt
            }
            if prompt.utf8.count > 256 * 1024 {
                throw WireValidationError.promptTooLarge
            }
            if attachments.count > 32 || (imageAttachments?.count ?? 0) > 32 {
                throw WireValidationError.tooManyAttachments
            }
        case .resolveApproval(let sessionID, let challengeID, _, _, _):
            guard ZDRBrandedID.isValid(sessionID) else {
                throw WireValidationError.invalidIdentifier("session_id")
            }
            guard ZDRBrandedID.isValid(challengeID) else {
                throw WireValidationError.invalidIdentifier("challenge_id")
            }
        case .setModel(let sessionID, _, _),
             .setExecutionMode(let sessionID, _),
             .setPermissionMode(let sessionID, _),
             .reviewPlan(let sessionID, _, _):
            guard ZDRBrandedID.isValid(sessionID) else {
                throw WireValidationError.invalidIdentifier("session_id")
            }
        case .invokeSlash(let sessionID, let slash):
            guard ZDRBrandedID.isValid(sessionID) else {
                throw WireValidationError.invalidIdentifier("session_id")
            }
            switch slash {
            case .goal(_, let maxRounds) where maxRounds == 0 || maxRounds > 256:
                throw WireValidationError.invalidGoalRounds
            case .swarm(_, let workers) where workers == 0 || workers > 16:
                throw WireValidationError.invalidSwarmWorkers
            case .boost(_, let candidates) where candidates < 2 || candidates > 6:
                throw WireValidationError.invalidBoostCandidates
            default:
                break
            }
        case .rewindCheckpoint(let sessionID, let checkpointID):
            guard ZDRBrandedID.isValid(sessionID) else {
                throw WireValidationError.invalidIdentifier("session_id")
            }
            guard ZDRBrandedID.isValid(checkpointID) else {
                throw WireValidationError.invalidIdentifier("checkpoint_id")
            }
        case .createWorktree(let sessionID, let slug):
            guard ZDRBrandedID.isValid(sessionID) else {
                throw WireValidationError.invalidIdentifier("session_id")
            }
            if let slug {
                let validChars = slug.utf8.allSatisfy { b in
                    (b >= 0x30 && b <= 0x39)
                        || (b >= 0x41 && b <= 0x5A)
                        || (b >= 0x61 && b <= 0x7A)
                        || b == 0x2D
                        || b == 0x5F
                }
                if slug.count > 48 || !validChars {
                    throw WireValidationError.invalidWorktreeSlug
                }
            }
        case .listWorkspaceFiles(let sessionID, let query):
            guard ZDRBrandedID.isValid(sessionID) else {
                throw WireValidationError.invalidIdentifier("session_id")
            }
            if let query, query.utf8.count > 128 {
                throw WireValidationError.queryTooLong
            }
        case .requestToolApproval(let sessionID, let command):
            guard ZDRBrandedID.isValid(sessionID) else {
                throw WireValidationError.invalidIdentifier("session_id")
            }
            if let command {
                if command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || command.utf8.count > 1024 {
                    throw WireValidationError.invalidApprovalCommandPreview
                }
            }
        }
    }
}

/// Loopback daemon HTTP command envelope (`#[serde(deny_unknown_fields)]`).
public struct ClientEnvelope: Codable, Sendable, Equatable {
    public let requestID: String
    public let authToken: String
    public let command: ClientCommand

    private enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case authToken = "auth_token"
        case command
    }

    public init(requestID: String, authToken: String, command: ClientCommand) {
        self.requestID = requestID
        self.authToken = authToken
        self.command = command
    }

    /// Exact parity with `zdr-types::ClientEnvelope::validate_bounds()`.
    public func validateBounds() throws {
        if requestID.utf8.isEmpty || requestID.utf8.count > 96 {
            throw WireValidationError.invalidRequestID
        }
        if authToken.utf8.count < 32 || authToken.utf8.count > 256 {
            throw WireValidationError.invalidAuthToken
        }
        try command.validateBounds()
    }
}

/// Mode B (`zdr-remote/v1`, frame_type `0x02`) command envelope (`#[serde(deny_unknown_fields)]`).
public struct RemoteCommandEnvelope: Codable, Sendable, Equatable {
    public let requestID: String
    public let command: ClientCommand

    private enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case command
    }

    public init(requestID: String, command: ClientCommand) {
        self.requestID = requestID
        self.command = command
    }

    public func validateBounds() throws {
        if requestID.utf8.isEmpty || requestID.utf8.count > 96 {
            throw WireValidationError.invalidRequestID
        }
        try command.validateBounds()
    }
}

/// Mode B (`zdr-remote/v1`, frame_type `0x03`) server event envelope.
public struct RemoteEventEnvelope: Codable, Sendable, Equatable {
    public let replyTo: String?
    public let seq: UInt64?
    public let event: ServerEvent

    private enum CodingKeys: String, CodingKey {
        case replyTo = "reply_to"
        case seq
        case event
    }

    public init(replyTo: String? = nil, seq: UInt64? = nil, event: ServerEvent) {
        self.replyTo = replyTo
        self.seq = seq
        self.event = event
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.replyTo = try c.decodeIfPresent(String.self, forKey: .replyTo)
        self.seq = try c.decodeIfPresent(UInt64.self, forKey: .seq)
        self.event = try c.decode(ServerEvent.self, forKey: .event)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(replyTo, forKey: .replyTo)
        try c.encodeIfPresent(seq, forKey: .seq)
        try c.encode(event, forKey: .event)
    }
}

// MARK: - Token Usage & Transparency Meta

public struct TokenUsage: Codable, Sendable, Equatable, Hashable {
    public let inputUncached: UInt64
    public let cacheRead: UInt64
    public let cacheWrite: UInt64
    public let outputTokens: UInt64
    public let reasoningTokens: UInt64

    private enum CodingKeys: String, CodingKey {
        case inputUncached = "input_uncached"
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
        case outputTokens = "output_tokens"
        case reasoningTokens = "reasoning_tokens"
    }

    public init(
        inputUncached: UInt64 = 0,
        cacheRead: UInt64 = 0,
        cacheWrite: UInt64 = 0,
        outputTokens: UInt64 = 0,
        reasoningTokens: UInt64 = 0
    ) {
        self.inputUncached = inputUncached
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.outputTokens = outputTokens
        self.reasoningTokens = reasoningTokens
    }

    public var totalInput: UInt64 {
        inputUncached &+ cacheRead &+ cacheWrite
    }

    public var totalTokens: UInt64 {
        totalInput &+ outputTokens
    }
}

public struct ZdrResponseMeta: Codable, Sendable, Equatable {
    public let costEur: Double?
    public let costEurRaw: String?
    public let savedEur: Double?
    public let savedEurRaw: String?
    public let units: UInt64?
    public let optimizers: [String]
    public let model: String?
    public let retention: String?
    public let cacheHit: Bool
    public let notice: String?
    public let planRemaining: Double?
    public let planReset: String?
    public let requestID: String?
    public let idempotencyReplayed: Bool
    /// Internal telemetry only; never displayed in user-facing UI.
    public let pqcKex: String?
    public let ttftMs: UInt64?
    public let tokensPerSec: Double?

    private enum CodingKeys: String, CodingKey {
        case costEur = "cost_eur"
        case costEurRaw = "cost_eur_raw"
        case savedEur = "saved_eur"
        case savedEurRaw = "saved_eur_raw"
        case units
        case optimizers
        case model
        case retention
        case cacheHit = "cache_hit"
        case notice
        case planRemaining = "plan_remaining"
        case planReset = "plan_reset"
        case requestID = "request_id"
        case idempotencyReplayed = "idempotency_replayed"
        case pqcKex = "pqc_kex"
        case ttftMs = "ttft_ms"
        case tokensPerSec = "tokens_per_sec"
    }

    public init(
        costEur: Double? = nil,
        costEurRaw: String? = nil,
        savedEur: Double? = nil,
        savedEurRaw: String? = nil,
        units: UInt64? = nil,
        optimizers: [String] = [],
        model: String? = nil,
        retention: String? = nil,
        cacheHit: Bool = false,
        notice: String? = nil,
        planRemaining: Double? = nil,
        planReset: String? = nil,
        requestID: String? = nil,
        idempotencyReplayed: Bool = false,
        pqcKex: String? = nil,
        ttftMs: UInt64? = nil,
        tokensPerSec: Double? = nil
    ) {
        self.costEur = costEur
        self.costEurRaw = costEurRaw
        self.savedEur = savedEur
        self.savedEurRaw = savedEurRaw
        self.units = units
        self.optimizers = optimizers
        self.model = model
        self.retention = retention
        self.cacheHit = cacheHit
        self.notice = notice
        self.planRemaining = planRemaining
        self.planReset = planReset
        self.requestID = requestID
        self.idempotencyReplayed = idempotencyReplayed
        self.pqcKex = pqcKex
        self.ttftMs = ttftMs
        self.tokensPerSec = tokensPerSec
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        costEur = try c.decodeIfPresent(Double.self, forKey: .costEur)
        costEurRaw = try c.decodeIfPresent(String.self, forKey: .costEurRaw)
        savedEur = try c.decodeIfPresent(Double.self, forKey: .savedEur)
        savedEurRaw = try c.decodeIfPresent(String.self, forKey: .savedEurRaw)
        units = try c.decodeIfPresent(UInt64.self, forKey: .units)
        optimizers = try c.decodeIfPresent([String].self, forKey: .optimizers) ?? []
        model = try c.decodeIfPresent(String.self, forKey: .model)
        retention = try c.decodeIfPresent(String.self, forKey: .retention)
        cacheHit = try c.decodeIfPresent(Bool.self, forKey: .cacheHit) ?? false
        notice = try c.decodeIfPresent(String.self, forKey: .notice)
        planRemaining = try c.decodeIfPresent(Double.self, forKey: .planRemaining)
        planReset = try c.decodeIfPresent(String.self, forKey: .planReset)
        requestID = try c.decodeIfPresent(String.self, forKey: .requestID)
        idempotencyReplayed = try c.decodeIfPresent(Bool.self, forKey: .idempotencyReplayed) ?? false
        pqcKex = try c.decodeIfPresent(String.self, forKey: .pqcKex)
        ttftMs = try c.decodeIfPresent(UInt64.self, forKey: .ttftMs)
        tokensPerSec = try c.decodeIfPresent(Double.self, forKey: .tokensPerSec)
    }

    /// Strict fail-closed ZDR check matching `zdr-types::ZdrResponseMeta::is_verified_zdr`.
    public var isVerifiedZDR: Bool {
        guard let retention else { return false }
        let normalized = retention.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "zero" || normalized == "zdr"
    }
}

// MARK: - ContentBlock, MessageSource, WireMessage

public enum ContentBlock: Codable, Sendable, Equatable {
    case text(text: String)
    case reasoning(text: String, signature: String?)
    case image(mediaType: String, attachmentHash: String, offloaded: Bool)
    case file(path: String, attachmentHash: String?)
    case toolCall(id: String, name: String, arguments: JSONValue)
    case toolAddition(toolName: String)
    case toolRemoval(toolName: String)

    private enum CodingKeys: String, CodingKey {
        case type
        case text
        case signature
        case mediaType = "media_type"
        case attachmentHash = "attachment_hash"
        case offloaded
        case path
        case id
        case name
        case arguments
        case toolName = "tool_name"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "text":
            self = .text(text: try c.decode(String.self, forKey: .text))
        case "reasoning":
            self = .reasoning(
                text: try c.decode(String.self, forKey: .text),
                signature: try c.decodeIfPresent(String.self, forKey: .signature)
            )
        case "image":
            self = .image(
                mediaType: try c.decode(String.self, forKey: .mediaType),
                attachmentHash: try c.decodeIfPresent(String.self, forKey: .attachmentHash) ?? "",
                offloaded: try c.decodeIfPresent(Bool.self, forKey: .offloaded) ?? false
            )
        case "file":
            self = .file(
                path: try c.decode(String.self, forKey: .path),
                attachmentHash: try c.decodeIfPresent(String.self, forKey: .attachmentHash)
            )
        case "tool-call":
            self = .toolCall(
                id: try c.decode(String.self, forKey: .id),
                name: try c.decode(String.self, forKey: .name),
                arguments: try c.decode(JSONValue.self, forKey: .arguments)
            )
        case "tool-addition":
            self = .toolAddition(toolName: try c.decode(String.self, forKey: .toolName))
        case "tool-removal":
            self = .toolRemoval(toolName: try c.decode(String.self, forKey: .toolName))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: c,
                debugDescription: "Unknown ContentBlock type: \(type)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let text):
            try c.encode("text", forKey: .type)
            try c.encode(text, forKey: .text)
        case .reasoning(let text, let signature):
            try c.encode("reasoning", forKey: .type)
            try c.encode(text, forKey: .text)
            if let signature { try c.encode(signature, forKey: .signature) }
        case .image(let mediaType, let attachmentHash, let offloaded):
            try c.encode("image", forKey: .type)
            try c.encode(mediaType, forKey: .mediaType)
            try c.encode(attachmentHash, forKey: .attachmentHash)
            try c.encode(offloaded, forKey: .offloaded)
        case .file(let path, let attachmentHash):
            try c.encode("file", forKey: .type)
            try c.encode(path, forKey: .path)
            if let attachmentHash { try c.encode(attachmentHash, forKey: .attachmentHash) }
        case .toolCall(let id, let name, let arguments):
            try c.encode("tool-call", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(arguments, forKey: .arguments)
        case .toolAddition(let toolName):
            try c.encode("tool-addition", forKey: .type)
            try c.encode(toolName, forKey: .toolName)
        case .toolRemoval(let toolName):
            try c.encode("tool-removal", forKey: .type)
            try c.encode(toolName, forKey: .toolName)
        }
    }
}

public enum MessageSource: Codable, Sendable, Equatable, Hashable {
    case user
    case runtimeContext
    case agentInstructions
    case skillCatalog
    case systemPrompt
    case model(provider: String, model: String)
    case tool(callID: String, toolName: String)
    case compaction

    private enum CodingKeys: String, CodingKey {
        case kind
        case provider
        case model
        case callID = "call_id"
        case toolName = "tool_name"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        switch kind {
        case "user": self = .user
        case "runtime-context": self = .runtimeContext
        case "agent-instructions": self = .agentInstructions
        case "skill-catalog": self = .skillCatalog
        case "system-prompt": self = .systemPrompt
        case "model":
            self = .model(
                provider: try c.decode(String.self, forKey: .provider),
                model: try c.decode(String.self, forKey: .model)
            )
        case "tool":
            self = .tool(
                callID: try c.decode(String.self, forKey: .callID),
                toolName: try c.decode(String.self, forKey: .toolName)
            )
        case "compaction": self = .compaction
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: c,
                debugDescription: "Unknown MessageSource kind: \(kind)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .user:
            try c.encode("user", forKey: .kind)
        case .runtimeContext:
            try c.encode("runtime-context", forKey: .kind)
        case .agentInstructions:
            try c.encode("agent-instructions", forKey: .kind)
        case .skillCatalog:
            try c.encode("skill-catalog", forKey: .kind)
        case .systemPrompt:
            try c.encode("system-prompt", forKey: .kind)
        case .model(let provider, let model):
            try c.encode("model", forKey: .kind)
            try c.encode(provider, forKey: .provider)
            try c.encode(model, forKey: .model)
        case .tool(let callID, let toolName):
            try c.encode("tool", forKey: .kind)
            try c.encode(callID, forKey: .callID)
            try c.encode(toolName, forKey: .toolName)
        case .compaction:
            try c.encode("compaction", forKey: .kind)
        }
    }
}

public struct WireMessage: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let role: MessageRole
    public let content: [ContentBlock]
    public let source: MessageSource
    public let createdAtMs: Int64
    public let interrupted: Bool

    private enum CodingKeys: String, CodingKey {
        case id
        case role
        case content
        case source
        case createdAtMs = "created_at_ms"
        case interrupted
    }

    public init(
        id: String,
        role: MessageRole,
        content: [ContentBlock],
        source: MessageSource,
        createdAtMs: Int64,
        interrupted: Bool = false
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.source = source
        self.createdAtMs = createdAtMs
        self.interrupted = interrupted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        role = try c.decode(MessageRole.self, forKey: .role)
        content = try c.decode([ContentBlock].self, forKey: .content)
        source = try c.decode(MessageSource.self, forKey: .source)
        createdAtMs = try c.decode(Int64.self, forKey: .createdAtMs)
        interrupted = try c.decodeIfPresent(Bool.self, forKey: .interrupted) ?? false
    }

    public var plainText: String {
        content.compactMap { block in
            if case .text(let text) = block { return text }
            return nil
        }.joined(separator: "\n")
    }

    public var reasoningText: String? {
        let joined = content.compactMap { block in
            if case .reasoning(let text, _) = block { return text }
            return nil
        }.joined(separator: "\n")
        return joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : joined
    }
}

// MARK: - StreamChunk & StreamRecord

public enum StreamChunk: Codable, Sendable, Equatable {
    case textDelta(index: Int, delta: String)
    case reasoningDelta(index: Int, delta: String)
    case toolCallDelta(index: Int, id: String?, name: String?, argumentsDelta: String)
    case usage(usage: TokenUsage)
    case meta(meta: ZdrResponseMeta)
    case finish(reason: FinishReason)

    private enum CodingKeys: String, CodingKey {
        case type
        case index
        case delta
        case id
        case name
        case argumentsDelta = "arguments_delta"
        case usage
        case meta
        case reason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "text-delta":
            self = .textDelta(
                index: try c.decode(Int.self, forKey: .index),
                delta: try c.decode(String.self, forKey: .delta)
            )
        case "reasoning-delta":
            self = .reasoningDelta(
                index: try c.decode(Int.self, forKey: .index),
                delta: try c.decode(String.self, forKey: .delta)
            )
        case "tool-call-delta":
            self = .toolCallDelta(
                index: try c.decode(Int.self, forKey: .index),
                id: try c.decodeIfPresent(String.self, forKey: .id),
                name: try c.decodeIfPresent(String.self, forKey: .name),
                argumentsDelta: try c.decode(String.self, forKey: .argumentsDelta)
            )
        case "usage":
            self = .usage(usage: try c.decode(TokenUsage.self, forKey: .usage))
        case "meta":
            self = .meta(meta: try c.decode(ZdrResponseMeta.self, forKey: .meta))
        case "finish":
            self = .finish(reason: try c.decode(FinishReason.self, forKey: .reason))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: c,
                debugDescription: "Unknown StreamChunk type: \(type)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .textDelta(let index, let delta):
            try c.encode("text-delta", forKey: .type)
            try c.encode(index, forKey: .index)
            try c.encode(delta, forKey: .delta)
        case .reasoningDelta(let index, let delta):
            try c.encode("reasoning-delta", forKey: .type)
            try c.encode(index, forKey: .index)
            try c.encode(delta, forKey: .delta)
        case .toolCallDelta(let index, let id, let name, let argumentsDelta):
            try c.encode("tool-call-delta", forKey: .type)
            try c.encode(index, forKey: .index)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(argumentsDelta, forKey: .argumentsDelta)
        case .usage(let usage):
            try c.encode("usage", forKey: .type)
            try c.encode(usage, forKey: .usage)
        case .meta(let meta):
            try c.encode("meta", forKey: .type)
            try c.encode(meta, forKey: .meta)
        case .finish(let reason):
            try c.encode("finish", forKey: .type)
            try c.encode(reason, forKey: .reason)
        }
    }
}

public enum StreamRecord: Codable, Sendable, Equatable {
    case textChunks(index: Int, time0: Int64, dt: [Int64], texts: [String])
    case reasoningChunks(index: Int, time0: Int64, dt: [Int64], texts: [String])
    case toolCallChunks(index: Int, id: String?, name: String?, time0: Int64, dt: [Int64], deltas: [String])
    case single(timeMs: Int64, chunk: StreamChunk)

    private enum CodingKeys: String, CodingKey {
        case kind
        case index
        case time0
        case dt
        case texts
        case id
        case name
        case deltas
        case timeMs = "time_ms"
        case chunk
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        switch kind {
        case "text-chunks":
            self = .textChunks(
                index: try c.decode(Int.self, forKey: .index),
                time0: try c.decode(Int64.self, forKey: .time0),
                dt: try c.decode([Int64].self, forKey: .dt),
                texts: try c.decode([String].self, forKey: .texts)
            )
        case "reasoning-chunks":
            self = .reasoningChunks(
                index: try c.decode(Int.self, forKey: .index),
                time0: try c.decode(Int64.self, forKey: .time0),
                dt: try c.decode([Int64].self, forKey: .dt),
                texts: try c.decode([String].self, forKey: .texts)
            )
        case "tool-call-chunks":
            self = .toolCallChunks(
                index: try c.decode(Int.self, forKey: .index),
                id: try c.decodeIfPresent(String.self, forKey: .id),
                name: try c.decodeIfPresent(String.self, forKey: .name),
                time0: try c.decode(Int64.self, forKey: .time0),
                dt: try c.decode([Int64].self, forKey: .dt),
                deltas: try c.decode([String].self, forKey: .deltas)
            )
        case "single":
            self = .single(
                timeMs: try c.decode(Int64.self, forKey: .timeMs),
                chunk: try c.decode(StreamChunk.self, forKey: .chunk)
            )
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: c,
                debugDescription: "Unknown StreamRecord kind: \(kind)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .textChunks(let index, let time0, let dt, let texts):
            try c.encode("text-chunks", forKey: .kind)
            try c.encode(index, forKey: .index)
            try c.encode(time0, forKey: .time0)
            try c.encode(dt, forKey: .dt)
            try c.encode(texts, forKey: .texts)
        case .reasoningChunks(let index, let time0, let dt, let texts):
            try c.encode("reasoning-chunks", forKey: .kind)
            try c.encode(index, forKey: .index)
            try c.encode(time0, forKey: .time0)
            try c.encode(dt, forKey: .dt)
            try c.encode(texts, forKey: .texts)
        case .toolCallChunks(let index, let id, let name, let time0, let dt, let deltas):
            try c.encode("tool-call-chunks", forKey: .kind)
            try c.encode(index, forKey: .index)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(time0, forKey: .time0)
            try c.encode(dt, forKey: .dt)
            try c.encode(deltas, forKey: .deltas)
        case .single(let timeMs, let chunk):
            try c.encode("single", forKey: .kind)
            try c.encode(timeMs, forKey: .timeMs)
            try c.encode(chunk, forKey: .chunk)
        }
    }
}

// MARK: - SessionHeader (camelCase exception!), SurfaceIntent, TurnEndReason

/// Exact parity with `zdr-types::SessionHeader` (`#[serde(rename_all = "camelCase")]`).
public struct SessionHeader: Codable, Sendable, Equatable, Identifiable {
    public let type: String
    public let version: UInt32
    public let id: String
    public let createdAt: Int64
    public let cwd: String?
    public let title: String?
    public let parentSession: String?
    public let isSeeded: Bool
    public let origin: String
    public let delegationDepth: UInt32
    public let agentPreset: String

    private enum CodingKeys: String, CodingKey {
        case type
        case version
        case id
        case createdAt
        case cwd
        case title
        case parentSession
        case isSeeded
        case origin
        case delegationDepth
        case agentPreset
    }

    public init(
        type: String = "session",
        version: UInt32 = 4,
        id: String,
        createdAt: Int64,
        cwd: String? = nil,
        title: String? = nil,
        parentSession: String? = nil,
        isSeeded: Bool = false,
        origin: String = "zdr-harness",
        delegationDepth: UInt32 = 0,
        agentPreset: String = "default"
    ) {
        self.type = type
        self.version = version
        self.id = id
        self.createdAt = createdAt
        self.cwd = cwd
        self.title = title
        self.parentSession = parentSession
        self.isSeeded = isSeeded
        self.origin = origin
        self.delegationDepth = delegationDepth
        self.agentPreset = agentPreset
    }
}

public enum SurfaceIntent: Codable, Sendable, Equatable, Hashable {
    case append
    case replace(startSeq: UInt64, endSeq: UInt64)

    private enum CodingKeys: String, CodingKey {
        case op
        case startSeq = "start_seq"
        case endSeq = "end_seq"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let op = try c.decode(String.self, forKey: .op)
        switch op {
        case "append":
            self = .append
        case "replace":
            self = .replace(
                startSeq: try c.decode(UInt64.self, forKey: .startSeq),
                endSeq: try c.decode(UInt64.self, forKey: .endSeq)
            )
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .op,
                in: c,
                debugDescription: "Unknown SurfaceIntent op: \(op)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .append:
            try c.encode("append", forKey: .op)
        case .replace(let startSeq, let endSeq):
            try c.encode("replace", forKey: .op)
            try c.encode(startSeq, forKey: .startSeq)
            try c.encode(endSeq, forKey: .endSeq)
        }
    }
}

public enum TurnEndReason: Codable, Sendable, Equatable, Hashable {
    case completed
    case aborted(reason: String)
    case blocked(reason: String)
    case error(message: String)
    case maxTokens
    case interrupted
    case forked

    private enum CodingKeys: String, CodingKey {
        case kind
        case reason
        case message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        switch kind {
        case "completed":
            self = .completed
        case "aborted":
            self = .aborted(reason: try c.decode(String.self, forKey: .reason))
        case "blocked":
            self = .blocked(reason: try c.decode(String.self, forKey: .reason))
        case "error":
            self = .error(message: try c.decode(String.self, forKey: .message))
        case "max-tokens":
            self = .maxTokens
        case "interrupted":
            self = .interrupted
        case "forked":
            self = .forked
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: c,
                debugDescription: "Unknown TurnEndReason kind: \(kind)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .completed:
            try c.encode("completed", forKey: .kind)
        case .aborted(let reason):
            try c.encode("aborted", forKey: .kind)
            try c.encode(reason, forKey: .reason)
        case .blocked(let reason):
            try c.encode("blocked", forKey: .kind)
            try c.encode(reason, forKey: .reason)
        case .error(let message):
            try c.encode("error", forKey: .kind)
            try c.encode(message, forKey: .message)
        case .maxTokens:
            try c.encode("max-tokens", forKey: .kind)
        case .interrupted:
            try c.encode("interrupted", forKey: .kind)
        case .forked:
            try c.encode("forked", forKey: .kind)
        }
    }
}

// MARK: - Domain Records (ApprovalChallenge, FileDiffRecord, Plan, Goal, Todo, Swarm, TraceSpan)

public struct FileDiffRecord: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { "\(path):\(afterBlake3)" }
    public let path: String
    public let addedLines: Int
    public let removedLines: Int
    public let unifiedDiff: String
    public let beforeBlake3: String?
    public let afterBlake3: String

    private enum CodingKeys: String, CodingKey {
        case path
        case addedLines = "added_lines"
        case removedLines = "removed_lines"
        case unifiedDiff = "unified_diff"
        case beforeBlake3 = "before_blake3"
        case afterBlake3 = "after_blake3"
    }

    public init(
        path: String,
        addedLines: Int,
        removedLines: Int,
        unifiedDiff: String,
        beforeBlake3: String? = nil,
        afterBlake3: String
    ) {
        self.path = path
        self.addedLines = addedLines
        self.removedLines = removedLines
        self.unifiedDiff = unifiedDiff
        self.beforeBlake3 = beforeBlake3
        self.afterBlake3 = afterBlake3
    }
}

public struct ApprovalChallenge: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { challengeID }
    public let challengeID: String
    public let sessionID: String
    public let toolCallID: String
    public let toolName: String
    public let consequenceHeadline: String
    public let commandPreview: String
    public let cwd: String
    public let riskTier: RiskTier
    public let sandboxKind: SandboxKind
    public let argsBlake3: String
    public let issuedAtMs: Int64
    public let expiresAtMs: Int64
    public let minHoldMs: UInt64
    public let macHex: String

    private enum CodingKeys: String, CodingKey {
        case challengeID = "challenge_id"
        case sessionID = "session_id"
        case toolCallID = "tool_call_id"
        case toolName = "tool_name"
        case consequenceHeadline = "consequence_headline"
        case commandPreview = "command_preview"
        case cwd
        case riskTier = "risk_tier"
        case sandboxKind = "sandbox_kind"
        case argsBlake3 = "args_blake3"
        case issuedAtMs = "issued_at_ms"
        case expiresAtMs = "expires_at_ms"
        case minHoldMs = "min_hold_ms"
        case macHex = "mac_hex"
    }

    public init(
        challengeID: String,
        sessionID: String,
        toolCallID: String,
        toolName: String,
        consequenceHeadline: String,
        commandPreview: String,
        cwd: String,
        riskTier: RiskTier,
        sandboxKind: SandboxKind,
        argsBlake3: String,
        issuedAtMs: Int64,
        expiresAtMs: Int64,
        minHoldMs: UInt64,
        macHex: String
    ) {
        self.challengeID = challengeID
        self.sessionID = sessionID
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.consequenceHeadline = consequenceHeadline
        self.commandPreview = commandPreview
        self.cwd = cwd
        self.riskTier = riskTier
        self.sandboxKind = sandboxKind
        self.argsBlake3 = argsBlake3
        self.issuedAtMs = issuedAtMs
        self.expiresAtMs = expiresAtMs
        self.minHoldMs = minHoldMs
        self.macHex = macHex
    }

    /// Enforces both server `min_hold_ms` and risk-tier minimum hold duration.
    public var effectiveHoldMs: UInt64 {
        max(minHoldMs, riskTier.requiredHoldMs)
    }

    /// True if high or critical risk requiring physical hold + biometric check.
    public var requiresHoldConfirmation: Bool {
        riskTier >= .high || minHoldMs > 0
    }

    /// True if server policy permits `allow-with-rule` on this challenge.
    public var allowsRuleGrant: Bool {
        let normalizedTool = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard riskTier < .high else { return false }
        if normalizedTool == "microvm_exec"
            || normalizedTool == "mcpfs_invoke"
            || normalizedTool.hasPrefix("mcp_")
            || normalizedTool.hasPrefix("plugin_") {
            return false
        }
        return true
    }

    /// True if session-scoped rule grants are honestly supported for the active target.
    /// Cloud Sandboxes do not persist session approval rules server-side yet, so this returns `false`.
    public func allowsSessionRuleGrant(isCloudSandbox: Bool) -> Bool {
        guard !isCloudSandbox else { return false }
        return allowsRuleGrant
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        Int64(now.timeIntervalSince1970 * 1000) >= expiresAtMs
    }

    /// Overflow-safe remaining seconds until expiration (guards against hostile `Int64.min`/`Int64.max` timestamps).
    public func remainingSeconds(at now: Date = Date()) -> Int {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        guard expiresAtMs > nowMs else { return 0 }
        let deltaMs: UInt64
        if expiresAtMs >= 0 && nowMs < 0 {
            deltaMs = UInt64(expiresAtMs) &+ UInt64(bitPattern: nowMs == Int64.min ? Int64.min : -nowMs)
        } else {
            deltaMs = UInt64(bitPattern: expiresAtMs &- nowMs)
        }
        let secs = deltaMs / 1000
        return secs >= UInt64(Int.max) ? Int.max : Int(secs)
    }
}

public struct PlanStep: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: Int { index }
    public let index: Int
    public let title: String
    public let files: [String]
    public let verification: String
    public let completed: Bool

    public init(index: Int, title: String, files: [String], verification: String, completed: Bool) {
        self.index = index
        self.title = title
        self.files = files
        self.verification = verification
        self.completed = completed
    }
}

public struct PlanDocument: Codable, Sendable, Equatable {
    public let title: String
    public let summary: String
    public let steps: [PlanStep]
    public let estimatedTokens: UInt64
    public let estimatedCostEur: Double
    public let approved: Bool?
    public let reviewerFeedback: String?

    private enum CodingKeys: String, CodingKey {
        case title
        case summary
        case steps
        case estimatedTokens = "estimated_tokens"
        case estimatedCostEur = "estimated_cost_eur"
        case approved
        case reviewerFeedback = "reviewer_feedback"
    }

    public init(
        title: String,
        summary: String,
        steps: [PlanStep],
        estimatedTokens: UInt64,
        estimatedCostEur: Double,
        approved: Bool? = nil,
        reviewerFeedback: String? = nil
    ) {
        self.title = title
        self.summary = summary
        self.steps = steps
        self.estimatedTokens = estimatedTokens
        self.estimatedCostEur = estimatedCostEur
        self.approved = approved
        self.reviewerFeedback = reviewerFeedback
    }
}

public struct GoalState: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let criteria: [String]
    public let currentRound: UInt32
    public let maxRounds: UInt32
    public let status: GoalStatus
    public let progressNotes: [String]

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case criteria
        case currentRound = "current_round"
        case maxRounds = "max_rounds"
        case status
        case progressNotes = "progress_notes"
    }

    public init(
        id: String,
        title: String,
        criteria: [String],
        currentRound: UInt32,
        maxRounds: UInt32,
        status: GoalStatus,
        progressNotes: [String]
    ) {
        self.id = id
        self.title = title
        self.criteria = criteria
        self.currentRound = currentRound
        self.maxRounds = maxRounds
        self.status = status
        self.progressNotes = progressNotes
    }
}

public struct TodoItem: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let content: String
    public let status: TodoStatus

    public init(id: String, content: String, status: TodoStatus) {
        self.id = id
        self.content = content
        self.status = status
    }
}

public struct SwarmLane: Codable, Sendable, Equatable, Identifiable {
    public var id: String { agentID }
    public let agentID: String
    public let name: String
    public let role: String
    public let model: String
    public let worktreeBranch: String?
    public let boardTaskID: String?
    public let status: SwarmLaneStatus
    public let summary: String?
    public let durationMs: UInt64
    public let costEur: Double
    public let tokens: UInt64
    public let toolCalls: Int

    private enum CodingKeys: String, CodingKey {
        case agentID = "agent_id"
        case name
        case role
        case model
        case worktreeBranch = "worktree_branch"
        case boardTaskID = "board_task_id"
        case status
        case summary
        case durationMs = "duration_ms"
        case costEur = "cost_eur"
        case tokens
        case toolCalls = "tool_calls"
    }
}

public struct TraceSpan: Codable, Sendable, Equatable, Identifiable {
    public var id: String { spanID }
    public let spanID: String
    public let parentSpanID: String?
    public let actor: String
    public let label: String
    public let kind: TraceSpanKind
    public let startOffsetMs: UInt64
    public let durationMs: UInt64
    public let tokens: UInt64
    public let costEur: Double
    public let status: SwarmLaneStatus

    private enum CodingKeys: String, CodingKey {
        case spanID = "span_id"
        case parentSpanID = "parent_span_id"
        case actor
        case label
        case kind
        case startOffsetMs = "start_offset_ms"
        case durationMs = "duration_ms"
        case tokens
        case costEur = "cost_eur"
        case status
    }
}

public struct SwarmView: Codable, Sendable, Equatable, Identifiable {
    public var id: String { swarmID }
    public let swarmID: String
    public let objective: String
    public let lanes: [SwarmLane]
    public let spans: [TraceSpan]

    private enum CodingKeys: String, CodingKey {
        case swarmID = "swarm_id"
        case objective
        case lanes
        case spans
    }
}

public struct SkillManifest: Codable, Sendable, Equatable, Hashable {
    public let slug: String
    public let name: String
    public let description: String
    public let path: String
    public let sourceScope: String
    public let tags: [String]
    public let blake3Digest: String

    private enum CodingKeys: String, CodingKey {
        case slug
        case name
        case description
        case path
        case sourceScope = "source_scope"
        case tags
        case blake3Digest = "blake3_digest"
    }
}

public struct SecurityAlert: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let timestampMs: Int64
    public let severity: RiskTier
    public let category: String
    public let summary: String
    public let remediation: String

    private enum CodingKeys: String, CodingKey {
        case id
        case timestampMs = "timestamp_ms"
        case severity
        case category
        case summary
        case remediation
    }
}

// MARK: - EventData (`tag = "eventType"`) & SessionEvent

public enum EventData: Codable, Sendable, Equatable {
    case turnStart(turnID: String, mode: ExecutionMode)
    case turnEnd(turnID: String, reason: TurnEndReason)
    case stepStart(stepID: String, turnID: String)
    case stepEnd(stepID: String, usage: TokenUsage, meta: ZdrResponseMeta)
    case surfaceMessage(message: WireMessage)
    case assistantStream(messageID: String, records: [StreamRecord])
    case requestHeader(reason: String, model: String, provider: String, permissionMode: String)
    case toolCallStarted(callID: String, name: String, arguments: JSONValue, sandbox: SandboxKind)
    case toolCallCompleted(
        callID: String,
        name: String,
        output: String,
        isError: Bool,
        durationMs: UInt64,
        diff: FileDiffRecord?
    )
    case approvalRequested(challenge: ApprovalChallenge)
    case approvalResolved(challengeID: String, approved: Bool, ruleSaved: String?)
    case planUpdated(plan: PlanDocument)
    case goalUpdated(goal: GoalState)
    case todoUpdated(items: [TodoItem])
    case swarmUpdated(swarmID: String, objective: String, lanes: [SwarmLane], spans: [TraceSpan])
    case compactionApplied(
        prunedToolOutputs: Int,
        replacedRange: [UInt64]?,
        tokensBefore: UInt64,
        tokensAfter: UInt64
    )
    case checkpointCreated(checkpointID: String, label: String, filesCount: Int)
    case skillLearned(skill: SkillManifest, vaultSynced: Bool)
    case securityEvent(alert: SecurityAlert)
    case sessionTitleChanged(title: String)
    case sessionEndSeed(inherited: Bool, parentSession: String)
    case pluginEvent(pluginID: String, payload: JSONValue)
    case unknown(eventType: String)

    private enum CodingKeys: String, CodingKey {
        case eventType
        case turnID = "turn_id"
        case mode
        case reason
        case stepID = "step_id"
        case usage
        case meta
        case message
        case messageID = "message_id"
        case records
        case model
        case provider
        case permissionMode = "permission_mode"
        case callID = "call_id"
        case name
        case arguments
        case sandbox
        case output
        case isError = "is_error"
        case durationMs = "duration_ms"
        case diff
        case challenge
        case challengeID = "challenge_id"
        case approved
        case ruleSaved = "rule_saved"
        case plan
        case goal
        case items
        case swarmID = "swarm_id"
        case objective
        case lanes
        case spans
        case prunedToolOutputs = "pruned_tool_outputs"
        case replacedRange = "replaced_range"
        case tokensBefore = "tokens_before"
        case tokensAfter = "tokens_after"
        case checkpointID = "checkpoint_id"
        case label
        case filesCount = "files_count"
        case skill
        case vaultSynced = "vault_synced"
        case alert
        case title
        case inherited
        case parentSession = "parent_session"
        case pluginID = "plugin_id"
        case payload
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let eventType = try c.decode(String.self, forKey: .eventType)
        switch eventType {
        case "turn-start":
            self = .turnStart(
                turnID: try c.decode(String.self, forKey: .turnID),
                mode: try c.decode(ExecutionMode.self, forKey: .mode)
            )
        case "turn-end":
            self = .turnEnd(
                turnID: try c.decode(String.self, forKey: .turnID),
                reason: try c.decode(TurnEndReason.self, forKey: .reason)
            )
        case "step-start":
            self = .stepStart(
                stepID: try c.decode(String.self, forKey: .stepID),
                turnID: try c.decode(String.self, forKey: .turnID)
            )
        case "step-end":
            self = .stepEnd(
                stepID: try c.decode(String.self, forKey: .stepID),
                usage: try c.decode(TokenUsage.self, forKey: .usage),
                meta: try c.decode(ZdrResponseMeta.self, forKey: .meta)
            )
        case "surface-message":
            self = .surfaceMessage(message: try c.decode(WireMessage.self, forKey: .message))
        case "assistant-stream":
            self = .assistantStream(
                messageID: try c.decode(String.self, forKey: .messageID),
                records: try c.decode([StreamRecord].self, forKey: .records)
            )
        case "request-header":
            self = .requestHeader(
                reason: try c.decode(String.self, forKey: .reason),
                model: try c.decode(String.self, forKey: .model),
                provider: try c.decode(String.self, forKey: .provider),
                permissionMode: try c.decode(String.self, forKey: .permissionMode)
            )
        case "tool-call-started":
            self = .toolCallStarted(
                callID: try c.decode(String.self, forKey: .callID),
                name: try c.decode(String.self, forKey: .name),
                arguments: try c.decode(JSONValue.self, forKey: .arguments),
                sandbox: try c.decode(SandboxKind.self, forKey: .sandbox)
            )
        case "tool-call-completed":
            self = .toolCallCompleted(
                callID: try c.decode(String.self, forKey: .callID),
                name: try c.decode(String.self, forKey: .name),
                output: try c.decode(String.self, forKey: .output),
                isError: try c.decode(Bool.self, forKey: .isError),
                durationMs: try c.decode(UInt64.self, forKey: .durationMs),
                diff: try c.decodeIfPresent(FileDiffRecord.self, forKey: .diff)
            )
        case "approval-requested":
            self = .approvalRequested(challenge: try c.decode(ApprovalChallenge.self, forKey: .challenge))
        case "approval-resolved":
            self = .approvalResolved(
                challengeID: try c.decode(String.self, forKey: .challengeID),
                approved: try c.decode(Bool.self, forKey: .approved),
                ruleSaved: try c.decodeIfPresent(String.self, forKey: .ruleSaved)
            )
        case "plan-updated":
            self = .planUpdated(plan: try c.decode(PlanDocument.self, forKey: .plan))
        case "goal-updated":
            self = .goalUpdated(goal: try c.decode(GoalState.self, forKey: .goal))
        case "todo-updated":
            self = .todoUpdated(items: try c.decode([TodoItem].self, forKey: .items))
        case "swarm-updated":
            self = .swarmUpdated(
                swarmID: try c.decode(String.self, forKey: .swarmID),
                objective: try c.decode(String.self, forKey: .objective),
                lanes: try c.decode([SwarmLane].self, forKey: .lanes),
                spans: try c.decode([TraceSpan].self, forKey: .spans)
            )
        case "compaction-applied":
            self = .compactionApplied(
                prunedToolOutputs: try c.decode(Int.self, forKey: .prunedToolOutputs),
                replacedRange: try c.decodeIfPresent([UInt64].self, forKey: .replacedRange),
                tokensBefore: try c.decode(UInt64.self, forKey: .tokensBefore),
                tokensAfter: try c.decode(UInt64.self, forKey: .tokensAfter)
            )
        case "checkpoint-created":
            self = .checkpointCreated(
                checkpointID: try c.decode(String.self, forKey: .checkpointID),
                label: try c.decode(String.self, forKey: .label),
                filesCount: try c.decode(Int.self, forKey: .filesCount)
            )
        case "skill-learned":
            self = .skillLearned(
                skill: try c.decode(SkillManifest.self, forKey: .skill),
                vaultSynced: try c.decode(Bool.self, forKey: .vaultSynced)
            )
        case "security-event":
            self = .securityEvent(alert: try c.decode(SecurityAlert.self, forKey: .alert))
        case "session-title-changed":
            self = .sessionTitleChanged(title: try c.decode(String.self, forKey: .title))
        case "session-end-seed":
            self = .sessionEndSeed(
                inherited: try c.decode(Bool.self, forKey: .inherited),
                parentSession: try c.decode(String.self, forKey: .parentSession)
            )
        case "plugin-event":
            self = .pluginEvent(
                pluginID: try c.decode(String.self, forKey: .pluginID),
                payload: try c.decode(JSONValue.self, forKey: .payload)
            )
        default:
            self = .unknown(eventType: eventType)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .turnStart(let turnID, let mode):
            try c.encode("turn-start", forKey: .eventType)
            try c.encode(turnID, forKey: .turnID)
            try c.encode(mode, forKey: .mode)
        case .turnEnd(let turnID, let reason):
            try c.encode("turn-end", forKey: .eventType)
            try c.encode(turnID, forKey: .turnID)
            try c.encode(reason, forKey: .reason)
        case .stepStart(let stepID, let turnID):
            try c.encode("step-start", forKey: .eventType)
            try c.encode(stepID, forKey: .stepID)
            try c.encode(turnID, forKey: .turnID)
        case .stepEnd(let stepID, let usage, let meta):
            try c.encode("step-end", forKey: .eventType)
            try c.encode(stepID, forKey: .stepID)
            try c.encode(usage, forKey: .usage)
            try c.encode(meta, forKey: .meta)
        case .surfaceMessage(let message):
            try c.encode("surface-message", forKey: .eventType)
            try c.encode(message, forKey: .message)
        case .assistantStream(let messageID, let records):
            try c.encode("assistant-stream", forKey: .eventType)
            try c.encode(messageID, forKey: .messageID)
            try c.encode(records, forKey: .records)
        case .requestHeader(let reason, let model, let provider, let permissionMode):
            try c.encode("request-header", forKey: .eventType)
            try c.encode(reason, forKey: .reason)
            try c.encode(model, forKey: .model)
            try c.encode(provider, forKey: .provider)
            try c.encode(permissionMode, forKey: .permissionMode)
        case .toolCallStarted(let callID, let name, let arguments, let sandbox):
            try c.encode("tool-call-started", forKey: .eventType)
            try c.encode(callID, forKey: .callID)
            try c.encode(name, forKey: .name)
            try c.encode(arguments, forKey: .arguments)
            try c.encode(sandbox, forKey: .sandbox)
        case .toolCallCompleted(let callID, let name, let output, let isError, let durationMs, let diff):
            try c.encode("tool-call-completed", forKey: .eventType)
            try c.encode(callID, forKey: .callID)
            try c.encode(name, forKey: .name)
            try c.encode(output, forKey: .output)
            try c.encode(isError, forKey: .isError)
            try c.encode(durationMs, forKey: .durationMs)
            try c.encode(diff, forKey: .diff)
        case .approvalRequested(let challenge):
            try c.encode("approval-requested", forKey: .eventType)
            try c.encode(challenge, forKey: .challenge)
        case .approvalResolved(let challengeID, let approved, let ruleSaved):
            try c.encode("approval-resolved", forKey: .eventType)
            try c.encode(challengeID, forKey: .challengeID)
            try c.encode(approved, forKey: .approved)
            try c.encode(ruleSaved, forKey: .ruleSaved)
        case .planUpdated(let plan):
            try c.encode("plan-updated", forKey: .eventType)
            try c.encode(plan, forKey: .plan)
        case .goalUpdated(let goal):
            try c.encode("goal-updated", forKey: .eventType)
            try c.encode(goal, forKey: .goal)
        case .todoUpdated(let items):
            try c.encode("todo-updated", forKey: .eventType)
            try c.encode(items, forKey: .items)
        case .swarmUpdated(let swarmID, let objective, let lanes, let spans):
            try c.encode("swarm-updated", forKey: .eventType)
            try c.encode(swarmID, forKey: .swarmID)
            try c.encode(objective, forKey: .objective)
            try c.encode(lanes, forKey: .lanes)
            try c.encode(spans, forKey: .spans)
        case .compactionApplied(let pruned, let replacedRange, let before, let after):
            try c.encode("compaction-applied", forKey: .eventType)
            try c.encode(pruned, forKey: .prunedToolOutputs)
            try c.encode(replacedRange, forKey: .replacedRange)
            try c.encode(before, forKey: .tokensBefore)
            try c.encode(after, forKey: .tokensAfter)
        case .checkpointCreated(let checkpointID, let label, let filesCount):
            try c.encode("checkpoint-created", forKey: .eventType)
            try c.encode(checkpointID, forKey: .checkpointID)
            try c.encode(label, forKey: .label)
            try c.encode(filesCount, forKey: .filesCount)
        case .skillLearned(let skill, let vaultSynced):
            try c.encode("skill-learned", forKey: .eventType)
            try c.encode(skill, forKey: .skill)
            try c.encode(vaultSynced, forKey: .vaultSynced)
        case .securityEvent(let alert):
            try c.encode("security-event", forKey: .eventType)
            try c.encode(alert, forKey: .alert)
        case .sessionTitleChanged(let title):
            try c.encode("session-title-changed", forKey: .eventType)
            try c.encode(title, forKey: .title)
        case .sessionEndSeed(let inherited, let parentSession):
            try c.encode("session-end-seed", forKey: .eventType)
            try c.encode(inherited, forKey: .inherited)
            try c.encode(parentSession, forKey: .parentSession)
        case .pluginEvent(let pluginID, let payload):
            try c.encode("plugin-event", forKey: .eventType)
            try c.encode(pluginID, forKey: .pluginID)
            try c.encode(payload, forKey: .payload)
        case .unknown(let eventType):
            try c.encode(eventType, forKey: .eventType)
        }
    }
}

public struct SessionEvent: Codable, Sendable, Equatable {
    public let seq: UInt64
    public let timeMs: Int64
    public let ignorable: Bool
    public let surface: SurfaceIntent?
    public let data: EventData

    private enum CodingKeys: String, CodingKey {
        case seq
        case timeMs = "time_ms"
        case ignorable
        case surface
        case data
    }

    public init(
        seq: UInt64,
        timeMs: Int64,
        ignorable: Bool = false,
        surface: SurfaceIntent? = nil,
        data: EventData
    ) {
        self.seq = seq
        self.timeMs = timeMs
        self.ignorable = ignorable
        self.surface = surface
        self.data = data
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seq = try c.decode(UInt64.self, forKey: .seq)
        timeMs = try c.decode(Int64.self, forKey: .timeMs)
        ignorable = try c.decodeIfPresent(Bool.self, forKey: .ignorable) ?? false
        surface = try c.decodeIfPresent(SurfaceIntent.self, forKey: .surface)
        data = try c.decode(EventData.self, forKey: .data)
    }
}

// MARK: - WorkbenchState & TranscriptItem

public struct SessionUsageSummary: Codable, Sendable, Equatable {
    public let inputTokens: UInt64
    public let outputTokens: UInt64
    public let reasoningTokens: UInt64
    public let totalTokens: UInt64
    public let costEur: Double
    public let savedEur: Double

    private enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case reasoningTokens = "reasoning_tokens"
        case totalTokens = "total_tokens"
        case costEur = "cost_eur"
        case savedEur = "saved_eur"
    }

    public init(
        inputTokens: UInt64 = 0,
        outputTokens: UInt64 = 0,
        reasoningTokens: UInt64 = 0,
        totalTokens: UInt64 = 0,
        costEur: Double = 0,
        savedEur: Double = 0
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.reasoningTokens = reasoningTokens
        self.totalTokens = totalTokens
        self.costEur = costEur
        self.savedEur = savedEur
    }
}

public enum TranscriptItem: Codable, Sendable, Equatable {
    case user(text: String, attachments: [String], tsMs: Int64, seq: UInt64? = nil)
    case assistant(model: String, reasoning: String?, text: String, tsMs: Int64, seq: UInt64? = nil)
    case tool(
        callID: String,
        name: String,
        arguments: JSONValue,
        sandbox: SandboxKind,
        output: String,
        isError: Bool,
        durationMs: UInt64,
        diff: FileDiffRecord?,
        tsMs: Int64,
        seq: UInt64? = nil
    )
    case notice(title: String, text: String, tsMs: Int64, severity: String? = nil, seq: UInt64? = nil)
    case unknown(kind: String, tsMs: Int64? = nil, seq: UInt64? = nil)

    public var seq: UInt64? {
        switch self {
        case .user(_, _, _, let seq): return seq
        case .assistant(_, _, _, _, let seq): return seq
        case .tool(_, _, _, _, _, _, _, _, _, let seq): return seq
        case .notice(_, _, _, _, let seq): return seq
        case .unknown(_, _, let seq): return seq
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case seq
        case text
        case attachments
        case tsMs = "ts_ms"
        case model
        case reasoning
        case callID = "call_id"
        case name
        case arguments
        case sandbox
        case output
        case isError = "is_error"
        case durationMs = "duration_ms"
        case diff
        case title
        case severity
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        let itemSeq = try c.decodeIfPresent(UInt64.self, forKey: .seq)
        switch kind {
        case "user":
            self = .user(
                text: try c.decode(String.self, forKey: .text),
                attachments: try c.decodeIfPresent([String].self, forKey: .attachments) ?? [],
                tsMs: try c.decode(Int64.self, forKey: .tsMs),
                seq: itemSeq
            )
        case "assistant":
            self = .assistant(
                model: try c.decodeIfPresent(String.self, forKey: .model) ?? "",
                reasoning: try c.decodeIfPresent(String.self, forKey: .reasoning),
                text: try c.decode(String.self, forKey: .text),
                tsMs: try c.decode(Int64.self, forKey: .tsMs),
                seq: itemSeq
            )
        case "tool":
            self = .tool(
                callID: try c.decode(String.self, forKey: .callID),
                name: try c.decode(String.self, forKey: .name),
                arguments: try c.decodeIfPresent(JSONValue.self, forKey: .arguments) ?? .object([:]),
                sandbox: try c.decodeIfPresent(SandboxKind.self, forKey: .sandbox) ?? .seatbeltOrLandlock,
                output: try c.decode(String.self, forKey: .output),
                isError: try c.decode(Bool.self, forKey: .isError),
                durationMs: try c.decode(UInt64.self, forKey: .durationMs),
                diff: try c.decodeIfPresent(FileDiffRecord.self, forKey: .diff),
                tsMs: try c.decode(Int64.self, forKey: .tsMs),
                seq: itemSeq
            )
        case "notice":
            self = .notice(
                title: try c.decodeIfPresent(String.self, forKey: .title) ?? "Notice",
                text: try c.decodeIfPresent(String.self, forKey: .text) ?? "",
                tsMs: try c.decodeIfPresent(Int64.self, forKey: .tsMs) ?? 0,
                severity: try c.decodeIfPresent(String.self, forKey: .severity),
                seq: itemSeq
            )
        case "error":
            self = .notice(
                title: try c.decodeIfPresent(String.self, forKey: .title) ?? "Error",
                text: try c.decodeIfPresent(String.self, forKey: .text) ?? "",
                tsMs: try c.decodeIfPresent(Int64.self, forKey: .tsMs) ?? 0,
                severity: try c.decodeIfPresent(String.self, forKey: .severity) ?? "error",
                seq: itemSeq
            )
        default:
            // Resilient forward-compatibility: never kill the remote session on unknown future item kinds.
            self = .unknown(
                kind: kind,
                tsMs: try c.decodeIfPresent(Int64.self, forKey: .tsMs),
                seq: itemSeq
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .user(let text, let attachments, let tsMs, let seq):
            try c.encode("user", forKey: .kind)
            try c.encode(text, forKey: .text)
            try c.encode(attachments, forKey: .attachments)
            try c.encode(tsMs, forKey: .tsMs)
            try c.encodeIfPresent(seq, forKey: .seq)
        case .assistant(let model, let reasoning, let text, let tsMs, let seq):
            try c.encode("assistant", forKey: .kind)
            try c.encode(model, forKey: .model)
            try c.encode(reasoning, forKey: .reasoning)
            try c.encode(text, forKey: .text)
            try c.encode(tsMs, forKey: .tsMs)
            try c.encodeIfPresent(seq, forKey: .seq)
        case .tool(let callID, let name, let arguments, let sandbox, let output, let isError, let durationMs, let diff, let tsMs, let seq):
            try c.encode("tool", forKey: .kind)
            try c.encode(callID, forKey: .callID)
            try c.encode(name, forKey: .name)
            try c.encode(arguments, forKey: .arguments)
            try c.encode(sandbox, forKey: .sandbox)
            try c.encode(output, forKey: .output)
            try c.encode(isError, forKey: .isError)
            try c.encode(durationMs, forKey: .durationMs)
            try c.encode(diff, forKey: .diff)
            try c.encode(tsMs, forKey: .tsMs)
            try c.encodeIfPresent(seq, forKey: .seq)
        case .notice(let title, let text, let tsMs, let severity, let seq):
            try c.encode("notice", forKey: .kind)
            try c.encode(title, forKey: .title)
            try c.encode(text, forKey: .text)
            try c.encode(tsMs, forKey: .tsMs)
            try c.encodeIfPresent(severity, forKey: .severity)
            try c.encodeIfPresent(seq, forKey: .seq)
        case .unknown(let kind, let tsMs, let seq):
            try c.encode(kind, forKey: .kind)
            try c.encodeIfPresent(tsMs, forKey: .tsMs)
            try c.encodeIfPresent(seq, forKey: .seq)
        }
    }
}

public struct SessionSummaryView: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let cwd: String
    public let model: String
    public let effort: ReasoningEffort
    public let executionMode: ExecutionMode
    public let permissionMode: PermissionMode
    public let messageCount: Int
    public let totalTokens: UInt64
    public let costEur: Double
    public let savedEur: Double
    public let hasPendingApproval: Bool
    public let activeInMemory: Bool
    public let createdAtMs: Int64
    public let isPinned: Bool

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case cwd
        case model
        case effort
        case executionMode = "execution_mode"
        case permissionMode = "permission_mode"
        case messageCount = "message_count"
        case totalTokens = "total_tokens"
        case costEur = "cost_eur"
        case savedEur = "saved_eur"
        case hasPendingApproval = "has_pending_approval"
        case activeInMemory = "active_in_memory"
        case createdAtMs = "created_at_ms"
        case isPinned = "is_pinned"
    }

    public init(
        id: String,
        title: String,
        cwd: String,
        model: String,
        effort: ReasoningEffort = .medium,
        executionMode: ExecutionMode = .build,
        permissionMode: PermissionMode = .workspaceWrite,
        messageCount: Int = 0,
        totalTokens: UInt64 = 0,
        costEur: Double = 0,
        savedEur: Double = 0,
        hasPendingApproval: Bool = false,
        activeInMemory: Bool = true,
        createdAtMs: Int64 = 0,
        isPinned: Bool = false
    ) {
        self.id = id
        self.title = title
        self.cwd = cwd
        self.model = model
        self.effort = effort
        self.executionMode = executionMode
        self.permissionMode = permissionMode
        self.messageCount = messageCount
        self.totalTokens = totalTokens
        self.costEur = costEur
        self.savedEur = savedEur
        self.hasPendingApproval = hasPendingApproval
        self.activeInMemory = activeInMemory
        self.createdAtMs = createdAtMs
        self.isPinned = isPinned
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        cwd = try c.decode(String.self, forKey: .cwd)
        model = try c.decode(String.self, forKey: .model)
        effort = try c.decodeIfPresent(ReasoningEffort.self, forKey: .effort) ?? .medium
        executionMode = try c.decodeIfPresent(ExecutionMode.self, forKey: .executionMode) ?? .build
        permissionMode = (try? c.decode(PermissionMode.self, forKey: .permissionMode)) ?? .workspaceWrite
        messageCount = try c.decodeIfPresent(Int.self, forKey: .messageCount) ?? 0
        totalTokens = try c.decodeIfPresent(UInt64.self, forKey: .totalTokens) ?? 0
        costEur = try c.decodeIfPresent(Double.self, forKey: .costEur) ?? 0
        savedEur = try c.decodeIfPresent(Double.self, forKey: .savedEur) ?? 0
        hasPendingApproval = try c.decodeIfPresent(Bool.self, forKey: .hasPendingApproval) ?? false
        activeInMemory = try c.decodeIfPresent(Bool.self, forKey: .activeInMemory) ?? false
        createdAtMs = try c.decodeIfPresent(Int64.self, forKey: .createdAtMs) ?? 0
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
    }
}

/// Tool call snapshot carried inside `ActiveTurnSnapshot` for mid-turn reconnect recovery.
public struct ActiveTurnToolCallSnapshot: Codable, Sendable, Equatable, Identifiable {
    public var id: String { callID }
    public let callID: String
    public let name: String
    public let arguments: JSONValue
    public let sandbox: SandboxKind
    public let output: String?
    public let isRunning: Bool
    public let isError: Bool
    public let durationMs: UInt64

    private enum CodingKeys: String, CodingKey {
        case callID = "call_id"
        case name
        case arguments
        case sandbox
        case output
        case isRunning = "is_running"
        case isError = "is_error"
        case durationMs = "duration_ms"
    }

    public init(
        callID: String,
        name: String,
        arguments: JSONValue = .object([:]),
        sandbox: SandboxKind = .seatbeltOrLandlock,
        output: String? = nil,
        isRunning: Bool = true,
        isError: Bool = false,
        durationMs: UInt64 = 0
    ) {
        self.callID = callID
        self.name = name
        self.arguments = arguments
        self.sandbox = sandbox
        self.output = output
        self.isRunning = isRunning
        self.isError = isError
        self.durationMs = durationMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        callID = try c.decode(String.self, forKey: .callID)
        name = try c.decode(String.self, forKey: .name)
        arguments = try c.decodeIfPresent(JSONValue.self, forKey: .arguments) ?? .object([:])
        sandbox = try c.decodeIfPresent(SandboxKind.self, forKey: .sandbox) ?? .seatbeltOrLandlock
        output = try c.decodeIfPresent(String.self, forKey: .output)
        isRunning = try c.decodeIfPresent(Bool.self, forKey: .isRunning) ?? true
        isError = try c.decodeIfPresent(Bool.self, forKey: .isError) ?? false
        durationMs = try c.decodeIfPresent(UInt64.self, forKey: .durationMs) ?? 0
    }
}

/// Live in-progress turn state emitted by `zdr-harness` v0.13.0+ for seamless mid-turn reconnect recovery.
public struct ActiveTurnSnapshot: Codable, Sendable, Equatable {
    public let turnID: String
    public let mode: ExecutionMode
    public let model: String?
    public let text: String
    public let reasoning: String?
    public let status: String?
    public let startedAtMs: Int64?
    public let toolCalls: [ActiveTurnToolCallSnapshot]

    private enum CodingKeys: String, CodingKey {
        case turnID = "turn_id"
        case mode
        case model
        case text
        case reasoning
        case status
        case startedAtMs = "started_at_ms"
        case toolCalls = "tool_calls"
    }

    public init(
        turnID: String,
        mode: ExecutionMode = .build,
        model: String? = nil,
        text: String = "",
        reasoning: String? = nil,
        status: String? = nil,
        startedAtMs: Int64? = nil,
        toolCalls: [ActiveTurnToolCallSnapshot] = []
    ) {
        self.turnID = turnID
        self.mode = mode
        self.model = model
        self.text = text
        self.reasoning = reasoning
        self.status = status
        self.startedAtMs = startedAtMs
        self.toolCalls = toolCalls
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        turnID = try c.decodeIfPresent(String.self, forKey: .turnID) ?? ""
        mode = try c.decodeIfPresent(ExecutionMode.self, forKey: .mode) ?? .build
        model = try c.decodeIfPresent(String.self, forKey: .model)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        reasoning = try c.decodeIfPresent(String.self, forKey: .reasoning)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        startedAtMs = try c.decodeIfPresent(Int64.self, forKey: .startedAtMs)
        toolCalls = try c.decodeIfPresent([ActiveTurnToolCallSnapshot].self, forKey: .toolCalls) ?? []
    }
}

public typealias ActiveSessionSnapshot = ActiveSessionView

public struct ActiveSessionView: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let cwd: String
    public let gitBranch: String?
    public let gitDirty: Bool
    public let model: String
    public let effort: ReasoningEffort
    public let executionMode: ExecutionMode
    public let permissionMode: PermissionMode
    public let usage: SessionUsageSummary
    public let transcript: [TranscriptItem]
    public let diffs: [FileDiffRecord]
    public let traceSpans: [TraceSpan]
    public let activePlan: PlanDocument?
    public let activeGoal: GoalState?
    public let todos: [TodoItem]
    public let swarm: SwarmView?
    public let pendingApproval: ApprovalChallenge?
    public let activeTurn: ActiveTurnSnapshot?
    public let lastEventSeq: UInt64?
    public let lastTurnEndReason: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case cwd
        case gitBranch = "git_branch"
        case gitDirty = "git_dirty"
        case model
        case effort
        case executionMode = "execution_mode"
        case permissionMode = "permission_mode"
        case usage
        case transcript
        case diffs
        case traceSpans = "trace_spans"
        case activePlan = "active_plan"
        case activeGoal = "active_goal"
        case todos
        case swarm
        case pendingApproval = "pending_approval"
        case activeTurn = "active_turn"
        case lastEventSeq = "last_event_seq"
        case lastTurnEndReason = "last_turn_end_reason"
    }

    public init(
        id: String,
        title: String,
        cwd: String,
        gitBranch: String? = nil,
        gitDirty: Bool = false,
        model: String,
        effort: ReasoningEffort = .medium,
        executionMode: ExecutionMode = .build,
        permissionMode: PermissionMode = .workspaceWrite,
        usage: SessionUsageSummary = SessionUsageSummary(),
        transcript: [TranscriptItem] = [],
        diffs: [FileDiffRecord] = [],
        traceSpans: [TraceSpan] = [],
        activePlan: PlanDocument? = nil,
        activeGoal: GoalState? = nil,
        todos: [TodoItem] = [],
        swarm: SwarmView? = nil,
        pendingApproval: ApprovalChallenge? = nil,
        activeTurn: ActiveTurnSnapshot? = nil,
        lastEventSeq: UInt64? = nil,
        lastTurnEndReason: String? = nil
    ) {
        self.id = id
        self.title = title
        self.cwd = cwd
        self.gitBranch = gitBranch
        self.gitDirty = gitDirty
        self.model = model
        self.effort = effort
        self.executionMode = executionMode
        self.permissionMode = permissionMode
        self.usage = usage
        self.transcript = transcript
        self.diffs = diffs
        self.traceSpans = traceSpans
        self.activePlan = activePlan
        self.activeGoal = activeGoal
        self.todos = todos
        self.swarm = swarm
        self.pendingApproval = pendingApproval
        self.activeTurn = activeTurn
        self.lastEventSeq = lastEventSeq
        self.lastTurnEndReason = lastTurnEndReason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        cwd = try c.decode(String.self, forKey: .cwd)
        gitBranch = try c.decodeIfPresent(String.self, forKey: .gitBranch)
        gitDirty = try c.decodeIfPresent(Bool.self, forKey: .gitDirty) ?? false
        model = try c.decode(String.self, forKey: .model)
        effort = try c.decodeIfPresent(ReasoningEffort.self, forKey: .effort) ?? .medium
        executionMode = try c.decodeIfPresent(ExecutionMode.self, forKey: .executionMode) ?? .build
        permissionMode = (try? c.decode(PermissionMode.self, forKey: .permissionMode)) ?? .workspaceWrite
        usage = try c.decodeIfPresent(SessionUsageSummary.self, forKey: .usage) ?? SessionUsageSummary()
        transcript = try c.decodeIfPresent([TranscriptItem].self, forKey: .transcript) ?? []
        diffs = try c.decodeIfPresent([FileDiffRecord].self, forKey: .diffs) ?? []
        traceSpans = try c.decodeIfPresent([TraceSpan].self, forKey: .traceSpans) ?? []
        activePlan = try c.decodeIfPresent(PlanDocument.self, forKey: .activePlan)
        activeGoal = try c.decodeIfPresent(GoalState.self, forKey: .activeGoal)
        todos = try c.decodeIfPresent([TodoItem].self, forKey: .todos) ?? []
        swarm = try c.decodeIfPresent(SwarmView.self, forKey: .swarm)
        pendingApproval = try c.decodeIfPresent(ApprovalChallenge.self, forKey: .pendingApproval)
        activeTurn = try c.decodeIfPresent(ActiveTurnSnapshot.self, forKey: .activeTurn)
        lastEventSeq = try c.decodeIfPresent(UInt64.self, forKey: .lastEventSeq)
        if let str = try? c.decodeIfPresent(String.self, forKey: .lastTurnEndReason) {
            lastTurnEndReason = str
        } else if let reasonObj = try? c.decodeIfPresent(TurnEndReason.self, forKey: .lastTurnEndReason) {
            switch reasonObj {
            case .completed: lastTurnEndReason = "completed"
            case .aborted(let reason): lastTurnEndReason = reason.isEmpty ? "aborted" : "aborted: \(reason)"
            case .blocked(let reason): lastTurnEndReason = reason.isEmpty ? "blocked" : "blocked: \(reason)"
            case .error(let msg): lastTurnEndReason = msg.isEmpty ? "error" : "error: \(msg)"
            case .maxTokens: lastTurnEndReason = "max-tokens"
            case .interrupted: lastTurnEndReason = "interrupted"
            case .forked: lastTurnEndReason = "forked"
            }
        } else {
            lastTurnEndReason = nil
        }
    }
}

public struct AccountView: Codable, Sendable, Equatable {
    public let authenticated: Bool
    public let mode: String
    public let email: String?
    public let tier: String
    public let balanceEur: Double?
    public let spentEur: Double?

    private enum CodingKeys: String, CodingKey {
        case authenticated
        case mode
        case email
        case tier
        case balanceEur = "balance_eur"
        case spentEur = "spent_eur"
    }

    public init(
        authenticated: Bool = false,
        mode: String = "local-guided",
        email: String? = nil,
        tier: String = "Local mode",
        balanceEur: Double? = nil,
        spentEur: Double? = nil
    ) {
        self.authenticated = authenticated
        self.mode = mode
        self.email = email
        self.tier = tier
        self.balanceEur = balanceEur
        self.spentEur = spentEur
    }
}

public struct ZdrModelInfo: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let displayName: String
    public let seriesColorHex: String
    public let contextWindow: UInt64
    public let maxOutputTokens: UInt64
    public let inputEurPer1m: Double
    public let outputEurPer1m: Double
    public let routeDescription: String
    public let isEmbedding: Bool
    public let zeroDataRetention: Bool
    public let supportedReasoningEfforts: [String]
    public let outputModalities: [String]
    public let inputModalities: [String]
    public let supportsTools: Bool
    public let reasoning: Bool

    public var supportsImageOutput: Bool {
        outputModalities.contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "image"
        }
    }

    public var supportsVisionInput: Bool {
        inputModalities.contains {
            let lower = $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return lower == "image" || lower == "vision"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
        case seriesColorHex = "series_color_hex"
        case contextWindow = "context_window"
        case maxOutputTokens = "max_output_tokens"
        case inputEurPer1m = "input_eur_per_1m"
        case outputEurPer1m = "output_eur_per_1m"
        case routeDescription = "route_description"
        case isEmbedding = "is_embedding"
        case zeroDataRetention = "zero_data_retention"
        case supportedReasoningEfforts = "supported_reasoning_efforts"
        case outputModalities = "output_modalities"
        case inputModalities = "input_modalities"
        case supportsTools = "supports_tools"
        case reasoning
    }

    public init(
        id: String,
        displayName: String,
        seriesColorHex: String,
        contextWindow: UInt64,
        maxOutputTokens: UInt64,
        inputEurPer1m: Double,
        outputEurPer1m: Double,
        routeDescription: String,
        isEmbedding: Bool = false,
        zeroDataRetention: Bool = true,
        supportedReasoningEfforts: [String] = [],
        outputModalities: [String] = ["text"],
        inputModalities: [String] = [],
        supportsTools: Bool = false,
        reasoning: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.seriesColorHex = seriesColorHex
        self.contextWindow = contextWindow
        self.maxOutputTokens = maxOutputTokens
        self.inputEurPer1m = inputEurPer1m
        self.outputEurPer1m = outputEurPer1m
        self.routeDescription = routeDescription
        self.isEmbedding = isEmbedding
        self.zeroDataRetention = zeroDataRetention
        self.supportedReasoningEfforts = supportedReasoningEfforts
        self.outputModalities = outputModalities
        self.inputModalities = inputModalities
        self.supportsTools = supportsTools
        self.reasoning = reasoning
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        displayName = try c.decode(String.self, forKey: .displayName)
        seriesColorHex = try c.decode(String.self, forKey: .seriesColorHex)
        contextWindow = try c.decode(UInt64.self, forKey: .contextWindow)
        maxOutputTokens = try c.decode(UInt64.self, forKey: .maxOutputTokens)
        inputEurPer1m = try c.decode(Double.self, forKey: .inputEurPer1m)
        outputEurPer1m = try c.decode(Double.self, forKey: .outputEurPer1m)
        routeDescription = try c.decode(String.self, forKey: .routeDescription)
        isEmbedding = try c.decodeIfPresent(Bool.self, forKey: .isEmbedding) ?? false
        zeroDataRetention = try c.decodeIfPresent(Bool.self, forKey: .zeroDataRetention) ?? true
        let efforts = try c.decodeIfPresent([String].self, forKey: .supportedReasoningEfforts) ?? []
        supportedReasoningEfforts = efforts
        outputModalities = try c.decodeIfPresent([String].self, forKey: .outputModalities) ?? ["text"]
        inputModalities = try c.decodeIfPresent([String].self, forKey: .inputModalities) ?? []
        supportsTools = try c.decodeIfPresent(Bool.self, forKey: .supportsTools) ?? false
        reasoning = try c.decodeIfPresent(Bool.self, forKey: .reasoning) ?? !efforts.isEmpty
    }
}

public enum ZDRModelCatalog: Sendable {
    public static let defaultModelID = "deepseek-v4.1-flash"

    /// Model identifiers permanently removed from ZDR.sh that must never remain selected or exposed.
    public static let retiredModelIDs: Set<String> = [
        "deepseek-v4-flash"
    ]

    /// Returns `modelID` when active, or `defaultModelID` when blank or permanently retired.
    public static func normalizedModelID(_ modelID: String) -> String {
        let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !retiredModelIDs.contains(trimmed) else {
            return defaultModelID
        }
        return trimmed
    }

    /// Canonical ZDR.sh chat model catalog (live `/v1/models` overrides these defaults on sign-in).
    public static let builtinModels: [ZdrModelInfo] = [
        ZdrModelInfo(
            id: "deepseek-v4.1-flash",
            displayName: "DeepSeek V4.1 Flash",
            seriesColorHex: "#a855f7",
            contextWindow: 1_048_576,
            maxOutputTokens: 393_216,
            inputEurPer1m: 0.18,
            outputEurPer1m: 0.52,
            routeDescription: "Fast everyday coding, reasoning, and tool use",
            supportedReasoningEfforts: ["low", "high", "max"],
            inputModalities: ["text", "image"],
            supportsTools: true,
            reasoning: true
        ),
        ZdrModelInfo(
            id: "deepseek-dgx",
            displayName: "DeepSeek DGX",
            seriesColorHex: "#4fc3b4",
            contextWindow: 1_048_576,
            maxOutputTokens: 393_216,
            inputEurPer1m: 0.06,
            outputEurPer1m: 0.24,
            routeDescription: "Dedicated self-hosted operator GPUs",
            supportedReasoningEfforts: ["low", "high", "max"],
            inputModalities: ["text", "image"],
            supportsTools: true,
            reasoning: true
        ),
        ZdrModelInfo(
            id: "glm-5.3",
            displayName: "GLM 5.3",
            seriesColorHex: "#5d8fe8",
            contextWindow: 1_048_576,
            maxOutputTokens: 131_072,
            inputEurPer1m: 0.42,
            outputEurPer1m: 1.30,
            routeDescription: "Long-horizon reasoning, architecture, and tool use",
            supportedReasoningEfforts: ["low", "high", "max"],
            inputModalities: ["text", "image"],
            supportsTools: true,
            reasoning: true
        ),
        ZdrModelInfo(
            id: "glm-5.3-flash",
            displayName: "GLM 5.3 Flash",
            seriesColorHex: "#d9a55c",
            contextWindow: 1_048_576,
            maxOutputTokens: 131_072,
            inputEurPer1m: 0.09,
            outputEurPer1m: 0.28,
            routeDescription: "Low-latency subagent and multimodal tasks",
            supportedReasoningEfforts: [],
            inputModalities: ["text", "image"],
            supportsTools: true,
            reasoning: false
        ),
        ZdrModelInfo(
            id: "deepseek-v4.1-flash-abliterated",
            displayName: "DeepSeek V4.1 Flash Abliterated",
            seriesColorHex: "#e85d9e",
            contextWindow: 1_048_576,
            maxOutputTokens: 131_072,
            inputEurPer1m: 0.12,
            outputEurPer1m: 0.48,
            routeDescription: "DeepSeek V4.1 Flash with refusals removed",
            supportedReasoningEfforts: ["low", "high", "max"],
            inputModalities: ["text", "image"],
            supportsTools: true,
            reasoning: true
        ),
        ZdrModelInfo(
            id: "glm-5.3-abliterated",
            displayName: "GLM 5.3 Abliterated",
            seriesColorHex: "#5d8fe8",
            contextWindow: 1_048_576,
            maxOutputTokens: 131_072,
            inputEurPer1m: 0.54,
            outputEurPer1m: 1.85,
            routeDescription: "GLM 5.3 with refusals removed",
            supportedReasoningEfforts: ["low", "high", "max"],
            inputModalities: ["text"],
            supportsTools: true,
            reasoning: true
        ),
        ZdrModelInfo(
            id: "glm-5.3-flash-abliterated",
            displayName: "GLM 5.3 Flash Abliterated",
            seriesColorHex: "#d9a55c",
            contextWindow: 1_048_576,
            maxOutputTokens: 131_072,
            inputEurPer1m: 0.09,
            outputEurPer1m: 0.48,
            routeDescription: "Fast GLM 5.3 Flash with refusals removed",
            supportedReasoningEfforts: [],
            inputModalities: ["text"],
            supportsTools: true,
            reasoning: false
        ),
        ZdrModelInfo(
            id: "kimi-k3.1-pro-abliterated",
            displayName: "Kimi K3.1 Pro Abliterated",
            seriesColorHex: "#a855f7",
            contextWindow: 1_000_000,
            maxOutputTokens: 128_000,
            inputEurPer1m: 3.10,
            outputEurPer1m: 6.20,
            routeDescription: "Kimi K3.1 Pro with refusals removed, reasoning, and tool use",
            supportedReasoningEfforts: ["low", "high", "max"],
            inputModalities: ["text"],
            supportsTools: true,
            reasoning: true
        ),
        ZdrModelInfo(
            id: "qwen4-35b-abliterated",
            displayName: "Qwen4 35B Abliterated",
            seriesColorHex: "#4fc3b4",
            contextWindow: 1_000_000,
            maxOutputTokens: 128_000,
            inputEurPer1m: 0.08,
            outputEurPer1m: 0.27,
            routeDescription: "Fast Qwen4 35B with refusals removed, reasoning, and tool use",
            supportedReasoningEfforts: ["low", "high", "max"],
            inputModalities: ["text"],
            supportsTools: true,
            reasoning: true
        )
    ]

    /// Precomputed O(1) lookup table for built-in ZDR Cloud models.
    public static let builtinModelsByID: [String: ZdrModelInfo] = Dictionary(
        uniqueKeysWithValues: builtinModels.map { ($0.id, $0) }
    )

    public static func builtinModel(for modelID: String) -> ZdrModelInfo? {
        builtinModelsByID[modelID]
    }

    public static func displayName(for modelID: String, catalogByID: [String: ZdrModelInfo]) -> String {
        catalogByID[modelID]?.displayName ?? builtinModelsByID[modelID]?.displayName ?? modelID
    }

    public static func displayName(for modelID: String, catalog: [ZdrModelInfo]? = nil) -> String {
        guard let catalog else {
            return builtinModelsByID[modelID]?.displayName ?? modelID
        }
        return catalog.first(where: { $0.id == modelID })?.displayName ?? modelID
    }
}

public struct CheckpointSummary: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let createdAtMs: Int64

    private enum CodingKeys: String, CodingKey {
        case id
        case label
        case createdAtMs = "created_at_ms"
    }

    public init(id: String, label: String, createdAtMs: Int64) {
        self.id = id
        self.label = label
        self.createdAtMs = createdAtMs
    }
}

public typealias CheckpointInfo = CheckpointSummary

public struct WorkspaceFileEntry: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let isDirectory: Bool

    public init(path: String, name: String? = nil, isDirectory: Bool? = nil) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        self.path = trimmed
        let computedDir = isDirectory ?? trimmed.hasSuffix("/")
        self.isDirectory = computedDir
        if let name, !name.isEmpty {
            self.name = name
        } else {
            let cleanPath = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
            let last = (cleanPath as NSString).lastPathComponent
            self.name = last.isEmpty ? trimmed : last
        }
    }
}

public struct AuditSummary: Codable, Sendable, Equatable {
    public let entriesChecked: Int
    public let headBlake3: String

    private enum CodingKeys: String, CodingKey {
        case entriesChecked = "entries_checked"
        case headBlake3 = "head_blake3"
    }
}

public struct WorkbenchState: Codable, Sendable, Equatable {
    public let sessions: [SessionSummaryView]
    public let activeSession: ActiveSessionView?
    public let account: AccountView?
    public let models: [ZdrModelInfo]
    public let workspaceFiles: [String]
    public let checkpoints: [CheckpointSummary]
    public let latestCheckpoint: String?
    public let audit: AuditSummary?

    private enum CodingKeys: String, CodingKey {
        case sessions
        case activeSession = "active_session"
        case account
        case models
        case workspaceFiles = "workspace_files"
        case checkpoints
        case latestCheckpoint = "latest_checkpoint"
        case audit
    }

    public init(
        sessions: [SessionSummaryView] = [],
        activeSession: ActiveSessionView? = nil,
        account: AccountView? = nil,
        models: [ZdrModelInfo] = ZDRModelCatalog.builtinModels,
        workspaceFiles: [String] = [],
        checkpoints: [CheckpointSummary] = [],
        latestCheckpoint: String? = nil,
        audit: AuditSummary? = nil
    ) {
        self.sessions = sessions
        self.activeSession = activeSession
        self.account = account
        self.models = models
        self.workspaceFiles = workspaceFiles
        self.checkpoints = checkpoints
        self.latestCheckpoint = latestCheckpoint
        self.audit = audit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessions = try c.decodeIfPresent([SessionSummaryView].self, forKey: .sessions) ?? []
        activeSession = try c.decodeIfPresent(ActiveSessionView.self, forKey: .activeSession)
        account = try c.decodeIfPresent(AccountView.self, forKey: .account)
        models = try c.decodeIfPresent([ZdrModelInfo].self, forKey: .models) ?? ZDRModelCatalog.builtinModels
        workspaceFiles = try c.decodeIfPresent([String].self, forKey: .workspaceFiles) ?? []
        checkpoints = try c.decodeIfPresent([CheckpointSummary].self, forKey: .checkpoints) ?? []
        latestCheckpoint = try c.decodeIfPresent(String.self, forKey: .latestCheckpoint)
        audit = try c.decodeIfPresent(AuditSummary.self, forKey: .audit)
    }
}

// MARK: - ServerEvent (`tag = "kind"`)

public struct BoostCandidateSummary: Codable, Sendable, Equatable {
    public let model: String
    public let latencyMs: UInt64
    public let costEur: Double
    public let score: UInt32
    public let preview: String

    private enum CodingKeys: String, CodingKey {
        case model
        case latencyMs = "latency_ms"
        case costEur = "cost_eur"
        case score
        case preview
    }
}

/// Lenient, bounded projection of the host's MicroVM box JSON. The host returns
/// raw `serde_json::Value` objects today; accept both `state` and `status` and
/// omit optional fields the gateway did not send. Unknown extra fields are
/// ignored so additive gateway changes do not break box listing.
public struct RemoteMicroVmBox: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let state: String
    public let size: String
    public let image: String?
    public let egressMode: String?

    public init(
        id: String,
        name: String = "",
        state: String = "unknown",
        size: String = "unknown",
        image: String? = nil,
        egressMode: String? = nil
    ) {
        self.id = id
        self.name = name
        self.state = state
        self.size = size
        self.image = image
        self.egressMode = egressMode
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case state
        case status
        case size
        case image
        case egressMode = "egress_mode"
        case networkMode = "network_mode"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        let rawState = try c.decodeIfPresent(String.self, forKey: .state)
            ?? c.decodeIfPresent(String.self, forKey: .status)
            ?? ""
        state = rawState.isEmpty ? "unknown" : rawState
        let rawSize = try c.decodeIfPresent(String.self, forKey: .size) ?? ""
        size = rawSize.isEmpty ? "unknown" : rawSize
        image = try c.decodeIfPresent(String.self, forKey: .image)
        let rawEgress = try c.decodeIfPresent(String.self, forKey: .egressMode)
            ?? c.decodeIfPresent(String.self, forKey: .networkMode)
        egressMode = (rawEgress?.isEmpty ?? true) ? nil : rawEgress
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(state, forKey: .state)
        try c.encode(size, forKey: .size)
        try c.encodeIfPresent(image, forKey: .image)
        try c.encodeIfPresent(egressMode, forKey: .egressMode)
    }

    /// Human-friendly label without ever hiding the id when a name is missing.
    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return id.isEmpty ? "MicroVM" : id
    }
}

public enum ServerEvent: Codable, Sendable, Equatable {
    case ready(serverVersion: String, pqcSuite: String, zdrEnforced: Bool)
    case sessionCreated(header: SessionHeader)
    case streamDelta(sessionID: String, chunk: StreamChunk)
    case durableEvent(sessionID: String, event: SessionEvent)
    case workbenchState(snapshot: WorkbenchState)
    case commandRejected(requestID: String, code: String, message: String)
    case workspaceFiles(files: [String])
    case boostComparison(sessionID: String, winnerModel: String, candidates: [BoostCandidateSummary])
    case auditVerified(entriesChecked: Int, headBlake3: String, intact: Bool)
    case updateStatus(currentVersion: String, latestVersion: String, signatureVerified: Bool, summary: String)
    case extraMetadata(values: [String: String])
    case mcpContent(vfsPath: String, server: String, body: String)
    case microVmOutput(boxID: String, exitCode: Int32, stdout: String, stderr: String)
    case boxesList(boxes: [RemoteMicroVmBox], betaRequired: Bool)
    case boxDetails(
        boxInfo: RemoteMicroVmBox,
        logs: String,
        stats: JSONValue?,
        security: JSONValue?,
        firewall: JSONValue?,
        shields: JSONValue?
    )
    case unknown(kind: String)

    private enum CodingKeys: String, CodingKey {
        case kind
        case serverVersion = "server_version"
        case pqcSuite = "pqc_suite"
        case zdrEnforced = "zdr_enforced"
        case header
        case sessionID = "session_id"
        case chunk
        case event
        case snapshot
        case requestID = "request_id"
        case code
        case message
        case files
        case winnerModel = "winner_model"
        case candidates
        case entriesChecked = "entries_checked"
        case headBlake3 = "head_blake3"
        case intact
        case currentVersion = "current_version"
        case latestVersion = "latest_version"
        case signatureVerified = "signature_verified"
        case summary
        case values
        case vfsPath = "vfs_path"
        case server
        case body
        case boxID = "box_id"
        case exitCode = "exit_code"
        case stdout
        case stderr
        case boxes
        case betaRequired = "beta_required"
        case boxInfo = "box_info"
        case logs
        case stats
        case security
        case firewall
        case shields
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        switch kind {
        case "ready":
            self = .ready(
                serverVersion: try c.decode(String.self, forKey: .serverVersion),
                pqcSuite: try c.decodeIfPresent(String.self, forKey: .pqcSuite) ?? "",
                zdrEnforced: try c.decode(Bool.self, forKey: .zdrEnforced)
            )
        case "session-created":
            self = .sessionCreated(header: try c.decode(SessionHeader.self, forKey: .header))
        case "stream-delta":
            self = .streamDelta(
                sessionID: try c.decode(String.self, forKey: .sessionID),
                chunk: try c.decode(StreamChunk.self, forKey: .chunk)
            )
        case "durable-event":
            self = .durableEvent(
                sessionID: try c.decode(String.self, forKey: .sessionID),
                event: try c.decode(SessionEvent.self, forKey: .event)
            )
        case "workbench-state":
            self = .workbenchState(snapshot: try c.decode(WorkbenchState.self, forKey: .snapshot))
        case "command-rejected":
            self = .commandRejected(
                requestID: try c.decode(String.self, forKey: .requestID),
                code: try c.decode(String.self, forKey: .code),
                message: try c.decode(String.self, forKey: .message)
            )
        case "workspace-files":
            self = .workspaceFiles(files: try c.decode([String].self, forKey: .files))
        case "boost-comparison":
            self = .boostComparison(
                sessionID: try c.decode(String.self, forKey: .sessionID),
                winnerModel: try c.decode(String.self, forKey: .winnerModel),
                candidates: try c.decode([BoostCandidateSummary].self, forKey: .candidates)
            )
        case "audit-verified":
            self = .auditVerified(
                entriesChecked: try c.decode(Int.self, forKey: .entriesChecked),
                headBlake3: try c.decode(String.self, forKey: .headBlake3),
                intact: try c.decode(Bool.self, forKey: .intact)
            )
        case "update-status":
            self = .updateStatus(
                currentVersion: try c.decode(String.self, forKey: .currentVersion),
                latestVersion: try c.decode(String.self, forKey: .latestVersion),
                signatureVerified: try c.decode(Bool.self, forKey: .signatureVerified),
                summary: try c.decode(String.self, forKey: .summary)
            )
        case "extra-metadata":
            self = .extraMetadata(values: try c.decode([String: String].self, forKey: .values))
        case "mcp-content":
            self = .mcpContent(
                vfsPath: try c.decode(String.self, forKey: .vfsPath),
                server: try c.decode(String.self, forKey: .server),
                body: try c.decode(String.self, forKey: .body)
            )
        case "micro-vm-output":
            self = .microVmOutput(
                boxID: try c.decode(String.self, forKey: .boxID),
                exitCode: try c.decode(Int32.self, forKey: .exitCode),
                stdout: try c.decode(String.self, forKey: .stdout),
                stderr: try c.decode(String.self, forKey: .stderr)
            )
        case "boxes-list":
            self = .boxesList(
                boxes: try c.decodeIfPresent([RemoteMicroVmBox].self, forKey: .boxes) ?? [],
                betaRequired: try c.decodeIfPresent(Bool.self, forKey: .betaRequired) ?? false
            )
        case "box-details":
            self = .boxDetails(
                boxInfo: try c.decode(RemoteMicroVmBox.self, forKey: .boxInfo),
                logs: try c.decodeIfPresent(String.self, forKey: .logs) ?? "",
                stats: try c.decodeIfPresent(JSONValue.self, forKey: .stats),
                security: try c.decodeIfPresent(JSONValue.self, forKey: .security),
                firewall: try c.decodeIfPresent(JSONValue.self, forKey: .firewall),
                shields: try c.decodeIfPresent(JSONValue.self, forKey: .shields)
            )
        default:
            self = .unknown(kind: kind)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .ready(let serverVersion, let pqcSuite, let zdrEnforced):
            try c.encode("ready", forKey: .kind)
            try c.encode(serverVersion, forKey: .serverVersion)
            try c.encode(pqcSuite, forKey: .pqcSuite)
            try c.encode(zdrEnforced, forKey: .zdrEnforced)
        case .sessionCreated(let header):
            try c.encode("session-created", forKey: .kind)
            try c.encode(header, forKey: .header)
        case .streamDelta(let sessionID, let chunk):
            try c.encode("stream-delta", forKey: .kind)
            try c.encode(sessionID, forKey: .sessionID)
            try c.encode(chunk, forKey: .chunk)
        case .durableEvent(let sessionID, let event):
            try c.encode("durable-event", forKey: .kind)
            try c.encode(sessionID, forKey: .sessionID)
            try c.encode(event, forKey: .event)
        case .workbenchState(let snapshot):
            try c.encode("workbench-state", forKey: .kind)
            try c.encode(snapshot, forKey: .snapshot)
        case .commandRejected(let requestID, let code, let message):
            try c.encode("command-rejected", forKey: .kind)
            try c.encode(requestID, forKey: .requestID)
            try c.encode(code, forKey: .code)
            try c.encode(message, forKey: .message)
        case .workspaceFiles(let files):
            try c.encode("workspace-files", forKey: .kind)
            try c.encode(files, forKey: .files)
        case .boostComparison(let sessionID, let winnerModel, let candidates):
            try c.encode("boost-comparison", forKey: .kind)
            try c.encode(sessionID, forKey: .sessionID)
            try c.encode(winnerModel, forKey: .winnerModel)
            try c.encode(candidates, forKey: .candidates)
        case .auditVerified(let entriesChecked, let headBlake3, let intact):
            try c.encode("audit-verified", forKey: .kind)
            try c.encode(entriesChecked, forKey: .entriesChecked)
            try c.encode(headBlake3, forKey: .headBlake3)
            try c.encode(intact, forKey: .intact)
        case .updateStatus(let currentVersion, let latestVersion, let signatureVerified, let summary):
            try c.encode("update-status", forKey: .kind)
            try c.encode(currentVersion, forKey: .currentVersion)
            try c.encode(latestVersion, forKey: .latestVersion)
            try c.encode(signatureVerified, forKey: .signatureVerified)
            try c.encode(summary, forKey: .summary)
        case .extraMetadata(let values):
            try c.encode("extra-metadata", forKey: .kind)
            try c.encode(values, forKey: .values)
        case .mcpContent(let vfsPath, let server, let body):
            try c.encode("mcp-content", forKey: .kind)
            try c.encode(vfsPath, forKey: .vfsPath)
            try c.encode(server, forKey: .server)
            try c.encode(body, forKey: .body)
        case .microVmOutput(let boxID, let exitCode, let stdout, let stderr):
            try c.encode("micro-vm-output", forKey: .kind)
            try c.encode(boxID, forKey: .boxID)
            try c.encode(exitCode, forKey: .exitCode)
            try c.encode(stdout, forKey: .stdout)
            try c.encode(stderr, forKey: .stderr)
        case .boxesList(let boxes, let betaRequired):
            try c.encode("boxes-list", forKey: .kind)
            try c.encode(boxes, forKey: .boxes)
            try c.encode(betaRequired, forKey: .betaRequired)
        case .boxDetails(let boxInfo, let logs, let stats, let security, let firewall, let shields):
            try c.encode("box-details", forKey: .kind)
            try c.encode(boxInfo, forKey: .boxInfo)
            try c.encode(logs, forKey: .logs)
            try c.encodeIfPresent(stats, forKey: .stats)
            try c.encodeIfPresent(security, forKey: .security)
            try c.encodeIfPresent(firewall, forKey: .firewall)
            try c.encodeIfPresent(shields, forKey: .shields)
        case .unknown(let kind):
            try c.encode(kind, forKey: .kind)
        }
    }
}

// MARK: - Daemon Health & ZDR Cloud Account / Usage Types

public struct DaemonHealthResponse: Codable, Sendable, Equatable {
    public let status: String
    public let version: String
    public let zdrEnforced: Bool
    /// Internal telemetry only; never displayed in user-facing UI.
    public let pqcKex: String?

    private enum CodingKeys: String, CodingKey {
        case status
        case version
        case zdrEnforced = "zdr_enforced"
        case pqcKex = "pqc_kex"
    }

    public init(status: String, version: String, zdrEnforced: Bool, pqcKex: String? = nil) {
        self.status = status
        self.version = version
        self.zdrEnforced = zdrEnforced
        self.pqcKex = pqcKex
    }
}

public struct ZdrAccountProfile: Codable, Sendable, Equatable {
    public let email: String
    public let slug: String
    public let name: String
    public let balanceMicros: Int64
    public let spentMicros: Int64
    public let offlineFallback: Bool
    public let isBeta: Bool
    public let role: String?

    private enum CodingKeys: String, CodingKey {
        case email
        case slug
        case name
        case balanceMicros = "balance_micros"
        case spentMicros = "spent_micros"
        case offlineFallback = "offline_fallback"
        case isBeta = "beta"
        case role
    }

    public init(
        email: String = "",
        slug: String = "",
        name: String = "",
        balanceMicros: Int64 = 0,
        spentMicros: Int64 = 0,
        offlineFallback: Bool = false,
        isBeta: Bool = false,
        role: String? = nil
    ) {
        self.email = email
        self.slug = slug
        self.name = name
        self.balanceMicros = balanceMicros
        self.spentMicros = spentMicros
        self.offlineFallback = offlineFallback
        self.isBeta = isBeta
        self.role = role
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        slug = try c.decodeIfPresent(String.self, forKey: .slug) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        balanceMicros = try c.decodeIfPresent(Int64.self, forKey: .balanceMicros) ?? 0
        spentMicros = try c.decodeIfPresent(Int64.self, forKey: .spentMicros) ?? 0
        offlineFallback = try c.decodeIfPresent(Bool.self, forKey: .offlineFallback) ?? false
        isBeta = try c.decodeIfPresent(Bool.self, forKey: .isBeta) ?? false
        role = try c.decodeIfPresent(String.self, forKey: .role)
    }

    public var balanceEur: Double {
        Double(balanceMicros) / 1_000_000.0
    }

    public var spentEur: Double {
        Double(spentMicros) / 1_000_000.0
    }
}

public struct ZdrUsagePlan: Codable, Sendable, Equatable {
    public let code: String

    public init(code: String = "") {
        self.code = code
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
    }
}

public struct ZdrUsageToday: Codable, Sendable, Equatable {
    public let spendEur: String
    public let tokens: Int64
    public let requests: Int64

    private enum CodingKeys: String, CodingKey {
        case spendEur = "spend_eur"
        case tokens
        case requests
    }

    public init(spendEur: String = "0.00", tokens: Int64 = 0, requests: Int64 = 0) {
        self.spendEur = spendEur
        self.tokens = tokens
        self.requests = requests
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        spendEur = try c.decodeIfPresent(String.self, forKey: .spendEur) ?? "0.00"
        tokens = try c.decodeIfPresent(Int64.self, forKey: .tokens) ?? 0
        requests = try c.decodeIfPresent(Int64.self, forKey: .requests) ?? 0
    }
}

public struct ZdrUsageSummary: Codable, Sendable, Equatable {
    public let balanceEur: String
    public let plan: ZdrUsagePlan?
    public let today: ZdrUsageToday
    public let offlineFallback: Bool

    private enum CodingKeys: String, CodingKey {
        case balanceEur = "balance_eur"
        case plan
        case today
        case offlineFallback = "offline_fallback"
    }

    public init(
        balanceEur: String = "0.00",
        plan: ZdrUsagePlan? = nil,
        today: ZdrUsageToday = ZdrUsageToday(),
        offlineFallback: Bool = false
    ) {
        self.balanceEur = balanceEur
        self.plan = plan
        self.today = today
        self.offlineFallback = offlineFallback
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        balanceEur = try c.decodeIfPresent(String.self, forKey: .balanceEur) ?? "0.00"
        plan = try c.decodeIfPresent(ZdrUsagePlan.self, forKey: .plan)
        today = try c.decodeIfPresent(ZdrUsageToday.self, forKey: .today) ?? ZdrUsageToday()
        offlineFallback = try c.decodeIfPresent(Bool.self, forKey: .offlineFallback) ?? false
    }
}

// MARK: - Cloud Sandboxes & Platform Tools Types (`api.zdr.sh/v1`)

public struct CloudBetaStatus: Codable, Sendable, Equatable {
    public let member: Bool
    public let product: Bool
    public let tier: String?
    public let enabled: Bool
    public let betaOnly: Bool
    public let microvm: Bool
    public let boxes: Bool
    public let features: [String]

    /// Cloud sandboxes reached general availability in Wave 124 (`beta_only: false`).
    /// Availability is governed strictly by `product && enabled` without beta-membership gating.
    public var isSandboxesAvailable: Bool {
        product && enabled
    }

    public var displayFeatures: [String] {
        features.map(Self.displayFeatureName)
    }

    public static func displayFeatureName(_ raw: String) -> String {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "sandboxes", "boxes", "microvm":
            return "Cloud sandboxes"
        default:
            return normalized
                .replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: "_", with: " ")
                .capitalized
        }
    }

    private enum CodingKeys: String, CodingKey {
        case member
        case product
        case tier
        case enabled
        case betaOnly = "beta_only"
        case beta
        case microvm
        case boxes
        case features
    }

    public init(
        enabled: Bool,
        member: Bool? = nil,
        product: Bool? = nil,
        tier: String? = nil,
        betaOnly: Bool = false,
        microvm: Bool = false,
        boxes: Bool? = nil,
        features: [String] = []
    ) {
        self.enabled = enabled
        self.member = member ?? enabled
        self.product = product ?? enabled
        self.tier = tier
        self.betaOnly = betaOnly
        self.microvm = microvm
        self.boxes = boxes ?? microvm
        self.features = features
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawEnabled = try c.decodeIfPresent(Bool.self, forKey: .enabled)
        let rawBeta = try c.decodeIfPresent(Bool.self, forKey: .beta)
        let rawMicrovm = try c.decodeIfPresent(Bool.self, forKey: .microvm)
        let rawBoxes = try c.decodeIfPresent(Bool.self, forKey: .boxes)
        let rawFeatures = try c.decodeIfPresent([String].self, forKey: .features) ?? []
        let rawMember = try c.decodeIfPresent(Bool.self, forKey: .member)
        let rawProduct = try c.decodeIfPresent(Bool.self, forKey: .product)
        let rawTier = try c.decodeIfPresent(String.self, forKey: .tier)
        let rawBetaOnly = try c.decodeIfPresent(Bool.self, forKey: .betaOnly)

        let featuresHasBox = rawFeatures.contains { f in
            let low = f.lowercased()
            return low.contains("microvm") || low.contains("box") || low.contains("sandbox")
        }
        self.features = rawFeatures
        let resolvedBoxFlag = (rawMicrovm ?? false) || (rawBoxes ?? false) || featuresHasBox
        self.microvm = resolvedBoxFlag
        self.boxes = rawBoxes ?? resolvedBoxFlag
        let resolvedEnabled = rawEnabled ?? ((rawBeta ?? false) || resolvedBoxFlag)
        self.enabled = resolvedEnabled
        self.member = rawMember ?? resolvedEnabled
        self.product = rawProduct ?? resolvedEnabled
        self.tier = rawTier
        self.betaOnly = rawBetaOnly ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(member, forKey: .member)
        try c.encode(product, forKey: .product)
        try c.encodeIfPresent(tier, forKey: .tier)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(betaOnly, forKey: .betaOnly)
        try c.encode(microvm, forKey: .microvm)
        try c.encode(boxes, forKey: .boxes)
        try c.encode(features, forKey: .features)
    }
}

public enum CloudSandboxSize: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case micro
    case s
    case m
    case l

    public static let defaultSize: CloudSandboxSize = .s

    public var id: String { rawValue }

    public var vcpus: Int {
        switch self {
        case .micro: 1
        case .s: 2
        case .m: 4
        case .l: 8
        }
    }

    public var memMiB: Int {
        switch self {
        case .micro: 2048
        case .s: 4096
        case .m: 8192
        case .l: 16384
        }
    }

    public var memGiB: Int {
        memMiB / 1024
    }

    public var diskGiB: Int {
        64
    }

    public var hourlyRateEur: Double {
        switch self {
        case .micro: 0.0075
        case .s: 0.015
        case .m: 0.03
        case .l: 0.06
        }
    }

    public var hourlyRateLabel: String {
        switch self {
        case .micro: "€0.0075/hr"
        case .s: "€0.015/hr"
        case .m: "€0.03/hr"
        case .l: "€0.06/hr"
        }
    }

    public var displayName: String {
        switch self {
        case .micro: "Micro"
        case .s: "Small"
        case .m: "Medium"
        case .l: "Large"
        }
    }

    public var specLabel: String {
        "\(vcpus) vCPU · \(memGiB) GB"
    }

    public var supportsDesktop: Bool {
        self != .micro
    }

    /// Grow-only upgrade targets strictly larger than this size.
    public var largerSizes: [CloudSandboxSize] {
        switch self {
        case .micro: [.s, .m, .l]
        case .s: [.m, .l]
        case .m: [.l]
        case .l: []
        }
    }
}

public struct CloudSandboxPort: Codable, Sendable, Equatable, Hashable, Identifiable {
    public enum Access: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
        case `private` = "private"
        case `public` = "public"

        public var displayName: String {
            switch self {
            case .private: "Private"
            case .public: "Public"
            }
        }
    }

    public let port: Int
    public let url: String
    public let access: Access

    public var id: Int { port }

    private enum CodingKeys: String, CodingKey {
        case port
        case url
        case access
    }

    public init(port: Int, url: String, access: Access = .private) {
        self.port = port
        self.url = url
        self.access = access
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.port = try c.decode(Int.self, forKey: .port)
        self.url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        let rawAccess = try c.decodeIfPresent(String.self, forKey: .access)?.lowercased() ?? "private"
        self.access = Access(rawValue: rawAccess) ?? .private
    }
}

public struct CloudSandboxUsage: Codable, Sendable, Equatable, Hashable {
    public let computeSeconds: Int64?
    public let storageGiB: Double?
    public let costEur: Double?

    private enum CodingKeys: String, CodingKey {
        case computeSeconds = "compute_seconds"
        case storageGiB = "storage_gib"
        case costEur = "cost_eur"
    }

    public init(computeSeconds: Int64? = nil, storageGiB: Double? = nil, costEur: Double? = nil) {
        self.computeSeconds = computeSeconds
        self.storageGiB = storageGiB
        self.costEur = costEur
    }
}

public struct CloudSandboxZDRMeta: Codable, Sendable, Equatable, Hashable {
    public let dataResidency: String?
    public let retentionDays: Int?

    private enum CodingKeys: String, CodingKey {
        case dataResidency = "data_residency"
        case retentionDays = "retention_days"
    }

    public init(dataResidency: String? = nil, retentionDays: Int? = nil) {
        self.dataResidency = dataResidency
        self.retentionDays = retentionDays
    }
}

public struct CloudSandboxSummary: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let hostname: String?
    public let state: String
    public let size: String?
    public let vcpus: Int?
    public let memMiB: Int?
    public let diskGiB: Int?
    public let diskBytes: Int64?
    public let ip: String?
    public let ipv6: String?
    public let image: String?
    public let forkedFrom: String?
    public let createdAt: String?
    public let updatedAt: String?
    public let lastActiveAt: String?
    public let keepAwake: Bool
    public let idleTimeoutSeconds: Int?
    public let wakeOnStopped: Bool
    public let bootedFromDisk: Bool
    public let connected: Bool
    public let desktop: Bool
    public let ports: [CloudSandboxPort]
    public let sshKeys: [String]
    public let project: String?
    public let exitNode: String?
    public let stopReason: String?
    public let hostStatus: String?
    public let usage: CloudSandboxUsage?
    public let zdr: CloudSandboxZDRMeta?
    public let region: String?

    /// Backwards-compatible alias for `state`.
    public var status: String { state }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case hostname
        case state
        case status
        case size
        case vcpus
        case memMiB = "mem_mib"
        case diskGiB = "disk_gib"
        case diskBytes = "disk_bytes"
        case ip
        case ipv6
        case image
        case forkedFrom = "forked_from"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case lastActiveAt = "last_active_at"
        case keepAwake = "keep_awake"
        case idleTimeoutSeconds = "idle_timeout_s"
        case wakeOnStopped = "wake_on_stopped"
        case bootedFromDisk = "booted_from_disk"
        case connected
        case desktop
        case ports
        case sshKeys = "ssh_keys"
        case project
        case exitNode = "exit_node"
        case stopReason = "stop_reason"
        case hostStatus = "host_status"
        case usage
        case zdr
        case region
    }

    public init(
        id: String,
        name: String,
        state: String,
        hostname: String? = nil,
        size: String? = nil,
        vcpus: Int? = nil,
        memMiB: Int? = nil,
        diskGiB: Int? = nil,
        diskBytes: Int64? = nil,
        ip: String? = nil,
        ipv6: String? = nil,
        image: String? = nil,
        forkedFrom: String? = nil,
        createdAt: String? = nil,
        updatedAt: String? = nil,
        lastActiveAt: String? = nil,
        keepAwake: Bool = false,
        idleTimeoutSeconds: Int? = nil,
        wakeOnStopped: Bool = false,
        bootedFromDisk: Bool = false,
        connected: Bool = false,
        desktop: Bool = false,
        ports: [CloudSandboxPort] = [],
        sshKeys: [String] = [],
        project: String? = nil,
        exitNode: String? = nil,
        stopReason: String? = nil,
        hostStatus: String? = nil,
        usage: CloudSandboxUsage? = nil,
        zdr: CloudSandboxZDRMeta? = nil,
        region: String? = nil
    ) {
        self.id = id
        self.name = name
        self.hostname = hostname
        self.state = state
        self.size = size
        self.vcpus = vcpus
        self.memMiB = memMiB
        self.diskGiB = diskGiB
        self.diskBytes = diskBytes
        self.ip = ip
        self.ipv6 = ipv6
        self.image = image
        self.forkedFrom = forkedFrom
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastActiveAt = lastActiveAt
        self.keepAwake = keepAwake
        self.idleTimeoutSeconds = idleTimeoutSeconds
        self.wakeOnStopped = wakeOnStopped
        self.bootedFromDisk = bootedFromDisk
        self.connected = connected
        self.desktop = desktop
        self.ports = ports
        self.sshKeys = sshKeys
        self.project = project
        self.exitNode = exitNode
        self.stopReason = stopReason
        self.hostStatus = hostStatus
        self.usage = usage
        self.zdr = zdr
        self.region = region
    }

    /// Backwards-compatible initializer accepting `status:`.
    public init(
        id: String,
        name: String,
        status: String,
        image: String? = nil,
        region: String? = nil,
        updatedAt: String? = nil
    ) {
        self.init(
            id: id,
            name: name,
            state: status,
            image: image,
            updatedAt: updatedAt,
            region: region
        )
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try c.decodeIfPresent(String.self, forKey: .id)
        let decodedName = try c.decodeIfPresent(String.self, forKey: .name)
        let resolvedName = decodedName ?? decodedID ?? ""
        let resolvedID = decodedID ?? resolvedName
        self.id = resolvedID
        self.name = resolvedName
        self.hostname = try c.decodeIfPresent(String.self, forKey: .hostname)
        let rawState = try c.decodeIfPresent(String.self, forKey: .state)
            ?? c.decodeIfPresent(String.self, forKey: .status)
            ?? "unknown"
        self.state = rawState
        self.size = try c.decodeIfPresent(String.self, forKey: .size)
        self.vcpus = try c.decodeIfPresent(Int.self, forKey: .vcpus)
        self.memMiB = try c.decodeIfPresent(Int.self, forKey: .memMiB)
        self.diskGiB = try c.decodeIfPresent(Int.self, forKey: .diskGiB)
        self.diskBytes = try c.decodeIfPresent(Int64.self, forKey: .diskBytes)
        self.ip = try c.decodeIfPresent(String.self, forKey: .ip)
        self.ipv6 = try c.decodeIfPresent(String.self, forKey: .ipv6)
        self.image = try c.decodeIfPresent(String.self, forKey: .image)
        self.forkedFrom = try c.decodeIfPresent(String.self, forKey: .forkedFrom)
        let decodedCreatedAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
        self.createdAt = decodedCreatedAt
        self.updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? decodedCreatedAt
        self.lastActiveAt = try c.decodeIfPresent(String.self, forKey: .lastActiveAt)
        self.keepAwake = try c.decodeIfPresent(Bool.self, forKey: .keepAwake) ?? false
        self.idleTimeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .idleTimeoutSeconds)
        self.wakeOnStopped = try c.decodeIfPresent(Bool.self, forKey: .wakeOnStopped) ?? false
        self.bootedFromDisk = try c.decodeIfPresent(Bool.self, forKey: .bootedFromDisk) ?? false
        self.connected = try c.decodeIfPresent(Bool.self, forKey: .connected) ?? false
        self.desktop = try c.decodeIfPresent(Bool.self, forKey: .desktop) ?? false
        self.ports = try c.decodeIfPresent([CloudSandboxPort].self, forKey: .ports) ?? []
        self.sshKeys = try c.decodeIfPresent([String].self, forKey: .sshKeys) ?? []
        self.project = try c.decodeIfPresent(String.self, forKey: .project)
        self.exitNode = try c.decodeIfPresent(String.self, forKey: .exitNode)
        self.stopReason = try c.decodeIfPresent(String.self, forKey: .stopReason)
        self.hostStatus = try c.decodeIfPresent(String.self, forKey: .hostStatus)
        self.usage = try c.decodeIfPresent(CloudSandboxUsage.self, forKey: .usage)
        self.zdr = try c.decodeIfPresent(CloudSandboxZDRMeta.self, forKey: .zdr)
        self.region = try c.decodeIfPresent(String.self, forKey: .region)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(hostname, forKey: .hostname)
        try c.encode(state, forKey: .state)
        try c.encodeIfPresent(size, forKey: .size)
        try c.encodeIfPresent(vcpus, forKey: .vcpus)
        try c.encodeIfPresent(memMiB, forKey: .memMiB)
        try c.encodeIfPresent(diskGiB, forKey: .diskGiB)
        try c.encodeIfPresent(diskBytes, forKey: .diskBytes)
        try c.encodeIfPresent(ip, forKey: .ip)
        try c.encodeIfPresent(ipv6, forKey: .ipv6)
        try c.encodeIfPresent(image, forKey: .image)
        try c.encodeIfPresent(forkedFrom, forKey: .forkedFrom)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(lastActiveAt, forKey: .lastActiveAt)
        try c.encode(keepAwake, forKey: .keepAwake)
        try c.encodeIfPresent(idleTimeoutSeconds, forKey: .idleTimeoutSeconds)
        try c.encode(wakeOnStopped, forKey: .wakeOnStopped)
        try c.encode(bootedFromDisk, forKey: .bootedFromDisk)
        try c.encode(connected, forKey: .connected)
        try c.encode(desktop, forKey: .desktop)
        try c.encode(ports, forKey: .ports)
        try c.encode(sshKeys, forKey: .sshKeys)
        try c.encodeIfPresent(project, forKey: .project)
        try c.encodeIfPresent(exitNode, forKey: .exitNode)
        try c.encodeIfPresent(stopReason, forKey: .stopReason)
        try c.encodeIfPresent(hostStatus, forKey: .hostStatus)
        try c.encodeIfPresent(usage, forKey: .usage)
        try c.encodeIfPresent(zdr, forKey: .zdr)
        try c.encodeIfPresent(region, forKey: .region)
    }

    private var normalizedState: String {
        state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public var isRunning: Bool {
        normalizedState == "running"
    }

    public var isSuspended: Bool {
        normalizedState == "suspended"
    }

    public var isStopped: Bool {
        normalizedState == "stopped"
    }

    public var isFailed: Bool {
        normalizedState == "failed"
    }

    public var isTransitioning: Bool {
        switch normalizedState {
        case "creating", "starting", "suspending", "resuming",
             "stopping", "snapshotting", "forking", "resizing", "deleting":
            return true
        default:
            return false
        }
    }

    public var parsedSize: CloudSandboxSize? {
        guard let raw = size?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return nil
        }
        return CloudSandboxSize(rawValue: raw)
    }

    public var displayStatus: String {
        let cleaned = normalizedState
        switch cleaned {
        case "creating": return "Creating"
        case "starting": return "Starting"
        case "running": return "Running"
        case "suspending": return "Suspending"
        case "suspended": return "Suspended"
        case "resuming": return "Resuming"
        case "stopping": return "Stopping"
        case "stopped": return "Stopped"
        case "snapshotting": return "Snapshotting"
        case "forking": return "Forking"
        case "resizing": return "Resizing"
        case "deleting": return "Deleting"
        case "deleted": return "Deleted"
        case "failed": return "Failed"
        default:
            return cleaned.isEmpty ? "Unknown" : cleaned.prefix(1).uppercased() + cleaned.dropFirst()
        }
    }

    public var imageDisplayName: String {
        guard let raw = image?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "Agent"
        }
        switch raw.lowercased() {
        case "agent": return "Agent"
        case "base": return "Base"
        case "python": return "Python"
        case "node": return "Node.js"
        case "browser": return "Browser"
        case "dev": return "Developer"
        case "desktop": return "Desktop"
        default: return raw
        }
    }

    public var sizeSpecLabel: String {
        let resolvedVCPUs = vcpus ?? parsedSize?.vcpus
        let resolvedMemMiB = memMiB ?? parsedSize?.memMiB
        if let v = resolvedVCPUs, let m = resolvedMemMiB, v > 0, m > 0 {
            if m % 1024 == 0 {
                return "\(v) vCPU · \(m / 1024) GB"
            }
            let gb = Double(m) / 1024.0
            return String(format: "%d vCPU · %.1f GB", v, gb)
        }
        if let parsedSize {
            return parsedSize.specLabel
        }
        if let rawSize = size?.trimmingCharacters(in: .whitespacesAndNewlines), !rawSize.isEmpty {
            return rawSize.uppercased()
        }
        return ""
    }

    public var detailSpecLine: String {
        var parts: [String] = [imageDisplayName]
        let spec = sizeSpecLabel
        if !spec.isEmpty {
            parts.append(spec)
        }
        if let disk = diskGiB ?? parsedSize?.diskGiB, disk > 0 {
            parts.append("\(disk) GB")
        }
        return parts.joined(separator: " · ")
    }

    public var preferredLifecycleAction: CloudSandboxLifecycleAction? {
        if isRunning { return .suspend }
        if isSuspended { return .resume }
        if isStopped { return .start }
        return nil
    }

    public func withOptimisticState(_ newState: String) -> CloudSandboxSummary {
        CloudSandboxSummary(
            id: id,
            name: name,
            state: newState,
            hostname: hostname,
            size: size,
            vcpus: vcpus,
            memMiB: memMiB,
            diskGiB: diskGiB,
            diskBytes: diskBytes,
            ip: ip,
            ipv6: ipv6,
            image: image,
            forkedFrom: forkedFrom,
            createdAt: createdAt,
            updatedAt: updatedAt,
            lastActiveAt: lastActiveAt,
            keepAwake: keepAwake,
            idleTimeoutSeconds: idleTimeoutSeconds,
            wakeOnStopped: wakeOnStopped,
            bootedFromDisk: bootedFromDisk,
            connected: connected,
            desktop: desktop,
            ports: ports,
            sshKeys: sshKeys,
            project: project,
            exitNode: exitNode,
            stopReason: stopReason,
            hostStatus: hostStatus,
            usage: usage,
            zdr: zdr,
            region: region
        )
    }
}

public enum CloudSandboxLifecycleAction: String, Codable, Sendable, Equatable, CaseIterable, Hashable {
    case start
    case stop
    case suspend
    case resume

    public var displayName: String {
        switch self {
        case .start: "Start"
        case .stop: "Stop"
        case .suspend: "Suspend"
        case .resume: "Resume"
        }
    }

    public var optimisticState: String {
        switch self {
        case .start: "starting"
        case .stop: "stopping"
        case .suspend: "suspending"
        case .resume: "resuming"
        }
    }
}

public struct CloudSandboxImage: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let name: String
    public let displayName: String
    public let description: String?
    public let desktop: Bool
    public let isDefault: Bool
    public let sizes: [String]
    public let tags: [String]
    public let warmSizes: [String]
    public let readyHosts: Int
    public let kernelVersion: String?
    public let rootfsBytes: Int64?
    public let builtAt: String?

    public var id: String { name }

    private enum CodingKeys: String, CodingKey {
        case name
        case displayName = "display_name"
        case description
        case desktop
        case isDefault = "is_default"
        case sizes
        case tags
        case warmSizes = "warm_sizes"
        case readyHosts = "ready_hosts"
        case kernelVersion = "kernel_version"
        case rootfsBytes = "rootfs_bytes"
        case builtAt = "built_at"
    }

    public init(
        name: String,
        displayName: String,
        description: String? = nil,
        desktop: Bool = false,
        isDefault: Bool = false,
        sizes: [String] = ["micro", "s", "m", "l"],
        tags: [String] = [],
        warmSizes: [String] = [],
        readyHosts: Int = 0,
        kernelVersion: String? = nil,
        rootfsBytes: Int64? = nil,
        builtAt: String? = nil
    ) {
        self.name = name
        self.displayName = displayName
        self.description = description
        self.desktop = desktop
        self.isDefault = isDefault
        self.sizes = sizes
        self.tags = tags
        self.warmSizes = warmSizes
        self.readyHosts = readyHosts
        self.kernelVersion = kernelVersion
        self.rootfsBytes = rootfsBytes
        self.builtAt = builtAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawName = try c.decode(String.self, forKey: .name)
        self.name = rawName
        let rawDisplay = try c.decodeIfPresent(String.self, forKey: .displayName)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.displayName = (rawDisplay?.isEmpty == false) ? rawDisplay! : rawName.capitalized
        self.description = try c.decodeIfPresent(String.self, forKey: .description)
        self.desktop = try c.decodeIfPresent(Bool.self, forKey: .desktop) ?? false
        self.isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
        self.sizes = try c.decodeIfPresent([String].self, forKey: .sizes) ?? []
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.warmSizes = try c.decodeIfPresent([String].self, forKey: .warmSizes) ?? []
        self.readyHosts = try c.decodeIfPresent(Int.self, forKey: .readyHosts) ?? 0
        self.kernelVersion = try c.decodeIfPresent(String.self, forKey: .kernelVersion)
        self.rootfsBytes = try c.decodeIfPresent(Int64.self, forKey: .rootfsBytes)
        self.builtAt = try c.decodeIfPresent(String.self, forKey: .builtAt)
    }

    public var supportedSizes: [CloudSandboxSize] {
        let mapped = sizes.compactMap { CloudSandboxSize(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
        if !mapped.isEmpty {
            return CloudSandboxSize.allCases.filter { mapped.contains($0) }
        }
        return desktop ? [.s, .m, .l] : CloudSandboxSize.allCases
    }

    public func isWarm(for size: CloudSandboxSize) -> Bool {
        warmSizes.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == size.rawValue }
    }
}

public struct CloudSandboxSnapshot: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let alias: String?
    public let gallery: Bool
    public let createdAt: String
    public let size: String?
    public let project: String?
    public let sourceBox: String?
    public let diskBytes: Int64?
    public let memoryBytes: Int64?

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case alias
        case gallery
        case createdAt = "created_at"
        case size
        case project
        case sourceBox = "source_box"
        case diskBytes = "disk_bytes"
        case memoryBytes = "memory_bytes"
    }

    public init(
        id: String,
        name: String,
        alias: String? = nil,
        gallery: Bool = false,
        createdAt: String = "",
        size: String? = nil,
        project: String? = nil,
        sourceBox: String? = nil,
        diskBytes: Int64? = nil,
        memoryBytes: Int64? = nil
    ) {
        self.id = id
        self.name = name
        self.alias = alias
        self.gallery = gallery
        self.createdAt = createdAt
        self.size = size
        self.project = project
        self.sourceBox = sourceBox
        self.diskBytes = diskBytes
        self.memoryBytes = memoryBytes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawName = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? rawName
        self.name = rawName.isEmpty ? self.id : rawName
        self.alias = try c.decodeIfPresent(String.self, forKey: .alias)
        self.gallery = try c.decodeIfPresent(Bool.self, forKey: .gallery) ?? false
        self.createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        self.size = try c.decodeIfPresent(String.self, forKey: .size)
        self.project = try c.decodeIfPresent(String.self, forKey: .project)
        self.sourceBox = try c.decodeIfPresent(String.self, forKey: .sourceBox)
        self.diskBytes = try c.decodeIfPresent(Int64.self, forKey: .diskBytes)
        self.memoryBytes = try c.decodeIfPresent(Int64.self, forKey: .memoryBytes)
    }

    public var parsedSize: CloudSandboxSize? {
        size.flatMap { CloudSandboxSize(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
    }

    public var displayName: String {
        if let alias = alias?.trimmingCharacters(in: .whitespacesAndNewlines), !alias.isEmpty {
            return alias
        }
        return name
    }
}

public struct CloudSandboxSnapshotList: Codable, Sendable, Equatable {
    public let snapshots: [CloudSandboxSnapshot]
    public let gallery: [CloudSandboxSnapshot]

    public init(snapshots: [CloudSandboxSnapshot] = [], gallery: [CloudSandboxSnapshot] = []) {
        self.snapshots = snapshots
        self.gallery = gallery
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.snapshots = try c.decodeIfPresent([CloudSandboxSnapshot].self, forKey: .snapshots) ?? []
        self.gallery = try c.decodeIfPresent([CloudSandboxSnapshot].self, forKey: .gallery) ?? []
    }
}

public struct CloudSandboxCreateRequest: Codable, Sendable, Equatable {
    public let name: String?
    public let size: CloudSandboxSize?
    public let fromSnapshot: String?
    public let image: String?
    public let project: String?
    public let keepAwake: Bool?
    public let idleTimeoutSeconds: Int?
    public let wakeOnStopped: Bool?

    private enum CodingKeys: String, CodingKey {
        case name
        case size
        case fromSnapshot = "from"
        case image
        case project
        case keepAwake = "keep_awake"
        case idleTimeoutSeconds = "idle_timeout_s"
        case wakeOnStopped = "wake_on_stopped"
    }

    public init(
        name: String? = nil,
        size: CloudSandboxSize? = nil,
        fromSnapshot: String? = nil,
        image: String? = nil,
        project: String? = nil,
        keepAwake: Bool? = nil,
        idleTimeoutSeconds: Int? = nil,
        wakeOnStopped: Bool? = nil
    ) {
        self.name = name
        self.size = size
        self.fromSnapshot = fromSnapshot
        self.image = image
        self.project = project
        self.keepAwake = keepAwake
        self.idleTimeoutSeconds = idleTimeoutSeconds
        self.wakeOnStopped = wakeOnStopped
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedName.isEmpty {
            try c.encode(trimmedName, forKey: .name)
        }
        if let from = fromSnapshot?.trimmingCharacters(in: .whitespacesAndNewlines), !from.isEmpty {
            // Gateway rule: `from` and `image` are mutually exclusive; snapshot pins `size`.
            try c.encode(from, forKey: .fromSnapshot)
        } else {
            if let size {
                try c.encode(size.rawValue, forKey: .size)
            }
            if let img = image?.trimmingCharacters(in: .whitespacesAndNewlines), !img.isEmpty {
                try c.encode(img, forKey: .image)
            }
        }
        if let project = project?.trimmingCharacters(in: .whitespacesAndNewlines), !project.isEmpty {
            try c.encode(project, forKey: .project)
        }
        try c.encodeIfPresent(keepAwake, forKey: .keepAwake)
        try c.encodeIfPresent(idleTimeoutSeconds, forKey: .idleTimeoutSeconds)
        try c.encodeIfPresent(wakeOnStopped, forKey: .wakeOnStopped)
    }
}

public struct CloudSandboxPatchRequest: Codable, Sendable, Equatable {
    public enum IdleTimeoutPatch: Sendable, Equatable, Hashable {
        case unchanged
        case clear
        case seconds(Int)
    }

    public let keepAwake: Bool?
    public let idleTimeout: IdleTimeoutPatch
    public let wakeOnStopped: Bool?

    private enum CodingKeys: String, CodingKey {
        case keepAwake = "keep_awake"
        case idleTimeoutSeconds = "idle_timeout_s"
        case wakeOnStopped = "wake_on_stopped"
    }

    public init(
        keepAwake: Bool? = nil,
        idleTimeout: IdleTimeoutPatch = .unchanged,
        wakeOnStopped: Bool? = nil
    ) {
        self.keepAwake = keepAwake
        self.idleTimeout = idleTimeout
        self.wakeOnStopped = wakeOnStopped
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.keepAwake = try c.decodeIfPresent(Bool.self, forKey: .keepAwake)
        self.wakeOnStopped = try c.decodeIfPresent(Bool.self, forKey: .wakeOnStopped)
        if c.contains(.idleTimeoutSeconds) {
            if try c.decodeNil(forKey: .idleTimeoutSeconds) {
                self.idleTimeout = .clear
            } else {
                self.idleTimeout = .seconds(try c.decode(Int.self, forKey: .idleTimeoutSeconds))
            }
        } else {
            self.idleTimeout = .unchanged
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(keepAwake, forKey: .keepAwake)
        switch idleTimeout {
        case .unchanged:
            break
        case .clear:
            try c.encodeNil(forKey: .idleTimeoutSeconds)
        case .seconds(let value):
            try c.encode(value, forKey: .idleTimeoutSeconds)
        }
        try c.encodeIfPresent(wakeOnStopped, forKey: .wakeOnStopped)
    }
}

public struct CloudSandboxStats: Codable, Sendable, Equatable {
    public struct ProcessStats: Codable, Sendable, Equatable {
        public let cpuNs: UInt64?
        public let memoryRssBytes: UInt64?
        public let diskUsedBytes: UInt64?
        public let netRxBytes: UInt64?
        public let netTxBytes: UInt64?
        public let execCount: UInt64?
        public let uptimeSeconds: UInt64?

        private enum CodingKeys: String, CodingKey {
            case cpuNs = "cpu_ns"
            case memoryRssBytes = "memory_rss_bytes"
            case diskUsedBytes = "disk_used_bytes"
            case netRxBytes = "net_rx_bytes"
            case netTxBytes = "net_tx_bytes"
            case execCount = "exec_count"
            case uptimeSeconds = "uptime_s"
        }

        public init(
            cpuNs: UInt64? = nil,
            memoryRssBytes: UInt64? = nil,
            diskUsedBytes: UInt64? = nil,
            netRxBytes: UInt64? = nil,
            netTxBytes: UInt64? = nil,
            execCount: UInt64? = nil,
            uptimeSeconds: UInt64? = nil
        ) {
            self.cpuNs = cpuNs
            self.memoryRssBytes = memoryRssBytes
            self.diskUsedBytes = diskUsedBytes
            self.netRxBytes = netRxBytes
            self.netTxBytes = netTxBytes
            self.execCount = execCount
            self.uptimeSeconds = uptimeSeconds
        }
    }

    public struct CgroupStats: Codable, Sendable, Equatable {
        public let cpuUsec: UInt64?
        public let memoryCurrentBytes: UInt64?
        public let memoryPeakBytes: UInt64?
        public let pidsCurrent: UInt64?
        public let oomKills: UInt64?

        private enum CodingKeys: String, CodingKey {
            case cpuUsec = "cpu_usec"
            case memoryCurrentBytes = "memory_current_bytes"
            case memoryPeakBytes = "memory_peak_bytes"
            case pidsCurrent = "pids_current"
            case oomKills = "oom_kills"
        }

        public init(
            cpuUsec: UInt64? = nil,
            memoryCurrentBytes: UInt64? = nil,
            memoryPeakBytes: UInt64? = nil,
            pidsCurrent: UInt64? = nil,
            oomKills: UInt64? = nil
        ) {
            self.cpuUsec = cpuUsec
            self.memoryCurrentBytes = memoryCurrentBytes
            self.memoryPeakBytes = memoryPeakBytes
            self.pidsCurrent = pidsCurrent
            self.oomKills = oomKills
        }
    }

    public struct GuestStats: Codable, Sendable, Equatable {
        public let cpuNs: UInt64?
        public let memoryUsedBytes: UInt64?
        public let memoryTotalBytes: UInt64?
        public let diskUsedBytes: UInt64?
        public let netRxBytes: UInt64?
        public let netTxBytes: UInt64?
        public let processes: UInt32?
        public let loadAvg1m: Double?
        public let bootID: String?
        public let uptimeSeconds: UInt64?

        private enum CodingKeys: String, CodingKey {
            case cpuNs = "cpu_ns"
            case memoryUsedBytes = "memory_used_bytes"
            case memoryTotalBytes = "memory_total_bytes"
            case diskUsedBytes = "disk_used_bytes"
            case netRxBytes = "net_rx_bytes"
            case netTxBytes = "net_tx_bytes"
            case processes
            case loadAvg1m = "load_avg_1m"
            case bootID = "boot_id"
            case uptimeSeconds = "uptime_s"
        }

        public init(
            cpuNs: UInt64? = nil,
            memoryUsedBytes: UInt64? = nil,
            memoryTotalBytes: UInt64? = nil,
            diskUsedBytes: UInt64? = nil,
            netRxBytes: UInt64? = nil,
            netTxBytes: UInt64? = nil,
            processes: UInt32? = nil,
            loadAvg1m: Double? = nil,
            bootID: String? = nil,
            uptimeSeconds: UInt64? = nil
        ) {
            self.cpuNs = cpuNs
            self.memoryUsedBytes = memoryUsedBytes
            self.memoryTotalBytes = memoryTotalBytes
            self.diskUsedBytes = diskUsedBytes
            self.netRxBytes = netRxBytes
            self.netTxBytes = netTxBytes
            self.processes = processes
            self.loadAvg1m = loadAvg1m
            self.bootID = bootID
            self.uptimeSeconds = uptimeSeconds
        }
    }

    public let boxID: String
    public let state: String?
    public let stats: ProcessStats?
    public let cgroup: CgroupStats?
    public let guest: GuestStats?
    public let firecrackerVersion: String?

    private enum CodingKeys: String, CodingKey {
        case boxID = "box_id"
        case state
        case stats
        case cgroup
        case guest
        case firecrackerVersion = "firecracker_version"
    }

    public init(
        boxID: String,
        state: String? = nil,
        stats: ProcessStats? = nil,
        cgroup: CgroupStats? = nil,
        guest: GuestStats? = nil,
        firecrackerVersion: String? = nil
    ) {
        self.boxID = boxID
        self.state = state
        self.stats = stats
        self.cgroup = cgroup
        self.guest = guest
        self.firecrackerVersion = firecrackerVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.boxID = try c.decodeIfPresent(String.self, forKey: .boxID) ?? ""
        self.state = try c.decodeIfPresent(String.self, forKey: .state)
        self.stats = try c.decodeIfPresent(ProcessStats.self, forKey: .stats)
        self.cgroup = try c.decodeIfPresent(CgroupStats.self, forKey: .cgroup)
        self.guest = try c.decodeIfPresent(GuestStats.self, forKey: .guest)
        self.firecrackerVersion = try c.decodeIfPresent(String.self, forKey: .firecrackerVersion)
    }

    public var effectiveUptimeSeconds: UInt64? {
        guest?.uptimeSeconds ?? stats?.uptimeSeconds
    }

    public var effectiveMemoryUsedBytes: UInt64? {
        guest?.memoryUsedBytes ?? cgroup?.memoryCurrentBytes ?? stats?.memoryRssBytes
    }

    public var effectiveMemoryTotalBytes: UInt64? {
        guest?.memoryTotalBytes
    }

    public var effectiveDiskUsedBytes: UInt64? {
        guest?.diskUsedBytes ?? stats?.diskUsedBytes
    }

    public var effectiveProcessCount: UInt64? {
        if let procs = guest?.processes { return UInt64(procs) }
        return cgroup?.pidsCurrent
    }

    public var effectiveLoadAvg1m: Double? {
        guest?.loadAvg1m
    }
}

public struct CloudSandboxLogs: Codable, Sendable, Equatable {
    public let lines: [String]

    public init(lines: [String] = []) {
        self.lines = lines
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.lines = try c.decodeIfPresent([String].self, forKey: .lines) ?? []
    }
}

public struct CloudSandboxEgressPolicy: Codable, Sendable, Equatable {
    public enum Mode: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
        case allowAll = "allow_all"
        case blockAll = "block_all"

        public var displayName: String {
            switch self {
            case .allowAll: "Allow all outbound"
            case .blockAll: "Allow-list only"
            }
        }
    }

    public let mode: Mode
    public let allow: [String]
    public let deny: [String]

    public init(mode: Mode = .allowAll, allow: [String] = [], deny: [String] = []) {
        self.mode = mode
        self.allow = allow
        self.deny = deny
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawMode = try c.decodeIfPresent(String.self, forKey: .mode)?.lowercased() ?? "allow_all"
        self.mode = Mode(rawValue: rawMode) ?? .allowAll
        self.allow = try c.decodeIfPresent([String].self, forKey: .allow) ?? []
        self.deny = try c.decodeIfPresent([String].self, forKey: .deny) ?? []
    }
}

public struct CloudSandboxLifecycleEvent: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let at: String
    public let type: String
    public let action: String?
    public let eventID: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case at
        case type
        case action
        case eventID = "event_id"
    }

    public init(
        id: String,
        at: String,
        type: String,
        action: String? = nil,
        eventID: String? = nil
    ) {
        self.id = id
        self.at = at
        self.type = type
        self.action = action
        self.eventID = eventID
    }

    public var inferredBoxState: String? {
        switch type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "created": "creating"
        case "starting": "starting"
        case "started", "resumed", "resized", "running": "running"
        case "suspending": "suspending"
        case "suspended": "suspended"
        case "resuming": "resuming"
        case "stopping": "stopping"
        case "stopped": "stopped"
        case "snapshotting": "snapshotting"
        case "forking": "forking"
        case "resizing": "resizing"
        case "deleting": "deleting"
        case "deleted": "deleted"
        case "failed": "failed"
        default: nil
        }
    }
}

public enum CloudSandboxExecStreamEvent: Sendable, Equatable {
    case stdout(String)
    case stderr(String)
    case exit(
        exitCode: Int,
        timedOut: Bool,
        durationMs: Int64?,
        stdoutTruncated: Bool,
        stderrTruncated: Bool
    )
    case error(String)
}

public struct CloudSandboxFileEntry: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let name: String
    public let path: String
    public let isDirectory: Bool

    public var id: String { path }

    public init(name: String, path: String, isDirectory: Bool) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
    }

    /// Parses `ls -1Ap` output for a directory into sorted entries (directories first).
    public static func parseLsOutput(_ stdout: String, directory: String) -> [CloudSandboxFileEntry] {
        var cleanDir = directory.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanDir.isEmpty { cleanDir = "/workspace" }
        while cleanDir.count > 1 && cleanDir.hasSuffix("/") {
            cleanDir.removeLast()
        }

        var entries: [CloudSandboxFileEntry] = []
        for rawLine in stdout.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard !line.isEmpty, line != "./", line != "../" else { continue }
            let isDir = line.hasSuffix("/")
            let cleanName = isDir ? String(line.dropLast()) : line
            guard !cleanName.isEmpty, cleanName != ".", cleanName != ".." else { continue }
            let fullPath = cleanDir == "/" ? "/\(cleanName)" : "\(cleanDir)/\(cleanName)"
            entries.append(CloudSandboxFileEntry(name: cleanName, path: fullPath, isDirectory: isDir))
        }
        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}

public struct CloudSandboxFileReadResult: Sendable, Equatable {
    public let content: String
    public let totalBytes: Int64
    public let isTruncated: Bool
    public let isBinary: Bool

    public init(content: String, totalBytes: Int64, isTruncated: Bool = false, isBinary: Bool = false) {
        self.content = content
        self.totalBytes = totalBytes
        self.isTruncated = isTruncated
        self.isBinary = isBinary
    }
}

public enum CloudSandboxValidator: Sendable {
    /// Strict create/rename name rule: `^[a-z0-9][a-z0-9-]{0,23}$` (1..24 chars).
    public static func isValidCreateOrRenameName(_ raw: String) -> Bool {
        let bytes = Array(raw.utf8)
        guard !bytes.isEmpty, bytes.count <= 24 else { return false }
        let first = bytes[0]
        let firstValid = (first >= 0x30 && first <= 0x39) || (first >= 0x61 && first <= 0x7A)
        guard firstValid else { return false }
        return bytes.dropFirst().allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x7A) || b == 0x2D
        }
    }

    /// Strict snapshot name rule: `^[A-Za-z0-9._-]{1,48}$` (and never `.` or containing `..`).
    public static func isValidSnapshotName(_ raw: String) -> Bool {
        let bytes = Array(raw.utf8)
        guard !bytes.isEmpty, bytes.count <= 48, raw != ".", !raw.contains("..") else {
            return false
        }
        return bytes.allSatisfy { b in
            (b >= 0x30 && b <= 0x39)
                || (b >= 0x41 && b <= 0x5A)
                || (b >= 0x61 && b <= 0x7A)
                || b == 0x2E || b == 0x5F || b == 0x2D
        }
    }

    /// Exposable port rule: `80` or `1024...65535`, excluding internal guest agent port `49983`.
    public static func isValidExposePort(_ port: Int) -> Bool {
        guard port != 49983 else { return false }
        return port == 80 || (1024...65535).contains(port)
    }

    /// Desktop streaming ports (`5900`, `6080`) are enforced private-only by the gateway.
    public static func isPrivateOnlyPort(_ port: Int) -> Bool {
        port == 5900 || port == 6080
    }

    /// Resolves a relative sandbox path under `baseDirectory` (default `/workspace`) and
    /// rejects empty paths, `..`, NUL, `\r`, `\n`, and paths exceeding 4096 UTF-8 bytes.
    public static func resolveSandboxPath(
        _ rawPath: String,
        baseDirectory: String = "/workspace"
    ) -> String? {
        guard !rawPath.isEmpty,
              !rawPath.contains("\0"),
              !rawPath.contains("\r"),
              !rawPath.contains("\n"),
              !rawPath.contains("..") else {
            return nil
        }
        let trimmed = rawPath.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4096 else {
            return nil
        }

        let combined: String
        if trimmed.hasPrefix("/") {
            combined = trimmed
        } else {
            var base = baseDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            if base.isEmpty || !base.hasPrefix("/") {
                base = "/workspace"
            }
            while base.count > 1 && base.hasSuffix("/") {
                base.removeLast()
            }
            var relative = trimmed
            while relative.hasPrefix("./") {
                relative = String(relative.dropFirst(2))
            }
            if relative == "." || relative.isEmpty {
                combined = base
            } else {
                combined = base == "/" ? "/\(relative)" : "\(base)/\(relative)"
            }
        }

        // Collapse duplicate slashes while preserving a leading slash.
        var collapsed = ""
        collapsed.reserveCapacity(combined.count)
        var prevWasSlash = false
        for ch in combined {
            if ch == "/" {
                if !prevWasSlash {
                    collapsed.append(ch)
                    prevWasSlash = true
                }
            } else {
                collapsed.append(ch)
                prevWasSlash = false
            }
        }
        if collapsed.count > 1 && collapsed.hasSuffix("/") {
            collapsed.removeLast()
        }
        guard !collapsed.isEmpty,
              collapsed.utf8.count <= 4096,
              !collapsed.contains("..") else {
            return nil
        }
        return collapsed
    }

    /// Safely wraps a value in POSIX single quotes for shell arguments.
    public static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

public struct CloudSandboxExecResult: Codable, Sendable, Equatable {
    public let stdout: String
    public let stderr: String
    public let exitCode: Int32
    public let running: Bool
    public let jobID: String?
    public let timedOut: Bool
    public let durationMs: Int64?
    public let stdoutTruncated: Bool
    public let stderrTruncated: Bool

    private enum CodingKeys: String, CodingKey {
        case stdout
        case stderr
        case exitCode = "exit_code"
        case running
        case job
        case jobID = "job_id"
        case timedOut = "timed_out"
        case durationMs = "duration_ms"
        case stdoutTruncated = "stdout_truncated"
        case stderrTruncated = "stderr_truncated"
    }

    public init(
        stdout: String = "",
        stderr: String = "",
        exitCode: Int32 = 0,
        running: Bool = false,
        jobID: String? = nil,
        timedOut: Bool = false,
        durationMs: Int64? = nil,
        stdoutTruncated: Bool = false,
        stderrTruncated: Bool = false
    ) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
        self.running = running
        self.jobID = jobID
        self.timedOut = timedOut
        self.durationMs = durationMs
        self.stdoutTruncated = stdoutTruncated
        self.stderrTruncated = stderrTruncated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.stdout = try c.decodeIfPresent(String.self, forKey: .stdout) ?? ""
        self.stderr = try c.decodeIfPresent(String.self, forKey: .stderr) ?? ""
        self.exitCode = try c.decodeIfPresent(Int32.self, forKey: .exitCode) ?? 0
        self.running = try c.decodeIfPresent(Bool.self, forKey: .running) ?? false
        self.jobID = try c.decodeIfPresent(String.self, forKey: .job)
            ?? c.decodeIfPresent(String.self, forKey: .jobID)
        self.timedOut = try c.decodeIfPresent(Bool.self, forKey: .timedOut) ?? false
        self.durationMs = try c.decodeIfPresent(Int64.self, forKey: .durationMs)
        self.stdoutTruncated = try c.decodeIfPresent(Bool.self, forKey: .stdoutTruncated) ?? false
        self.stderrTruncated = try c.decodeIfPresent(Bool.self, forKey: .stderrTruncated) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(stdout, forKey: .stdout)
        try c.encode(stderr, forKey: .stderr)
        try c.encode(exitCode, forKey: .exitCode)
        try c.encode(running, forKey: .running)
        try c.encodeIfPresent(jobID, forKey: .jobID)
        try c.encode(timedOut, forKey: .timedOut)
        try c.encodeIfPresent(durationMs, forKey: .durationMs)
        try c.encode(stdoutTruncated, forKey: .stdoutTruncated)
        try c.encode(stderrTruncated, forKey: .stderrTruncated)
    }
}

public typealias CloudBoxExecResult = CloudSandboxExecResult

public struct CloudWebSearchResult: Codable, Sendable, Equatable, Hashable {
    public let title: String
    public let url: String
    public let snippet: String

    public init(title: String, url: String, snippet: String) {
        self.title = title
        self.url = url
        self.snippet = snippet
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        self.snippet = try c.decodeIfPresent(String.self, forKey: .snippet) ?? ""
    }
}

public struct CloudWebBrowseResult: Codable, Sendable, Equatable {
    public let url: String
    public let title: String
    public let content: String
    public let truncated: Bool

    public init(url: String, title: String, content: String, truncated: Bool = false) {
        self.url = url
        self.title = title
        self.content = content
        self.truncated = truncated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        self.truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
    }
}

public struct CloudToolCall: Codable, Sendable, Equatable, Hashable, Identifiable {
    private static let argumentsDecoderLock = OSAllocatedUnfairLock<JSONDecoder>(initialState: JSONDecoder())

    public let id: String
    public let name: String
    public let argumentsJSON: String

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case argumentsJSON = "arguments"
    }

    public init(id: String, name: String, argumentsJSON: String) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
    }

    public var parsedArguments: JSONValue {
        guard let data = argumentsJSON.data(using: .utf8),
              let decoded = Self.argumentsDecoderLock.withLock({ try? $0.decode(JSONValue.self, from: data) }) else {
            return .object([:])
        }
        return decoded
    }
}
