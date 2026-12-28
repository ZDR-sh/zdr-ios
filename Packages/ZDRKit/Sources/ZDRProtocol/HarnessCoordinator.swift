import Foundation
import Observation
import os
#if canImport(UIKit)
import UIKit
#endif
import ZDRCrypto

// MARK: - App Coordination Models

public enum TargetSelection: Hashable, Sendable, Codable {
    case zdrCloud
    case cloudSandbox(id: String, name: String)
    case pairedHarness(id: String)
    case loopback(port: UInt16, token: String)

    public var isHarness: Bool {
        switch self {
        case .zdrCloud, .cloudSandbox: return false
        case .pairedHarness, .loopback: return true
        }
    }

    public var isCloudSandbox: Bool {
        if case .cloudSandbox = self { return true }
        return false
    }

    public var isAgentTarget: Bool {
        isHarness || isCloudSandbox
    }
}

public enum ActiveCoordinatorSheet: Identifiable, Sendable, Equatable, Hashable {
    case harnessSwitcher
    case pairing
    case sessionDrawer
    case settings
    case approval
    case cloudSandboxDetail(boxID: String)
    case createCloudSandbox
    case hostedAgent
    case accountHub
    case admin

    public var id: String {
        switch self {
        case .harnessSwitcher: "harnessSwitcher"
        case .pairing: "pairing"
        case .sessionDrawer: "sessionDrawer"
        case .settings: "settings"
        case .approval: "approval"
        case .cloudSandboxDetail(let boxID): "cloudSandboxDetail:\(boxID)"
        case .createCloudSandbox: "createCloudSandbox"
        case .hostedAgent: "hostedAgent"
        case .accountHub: "accountHub"
        case .admin: "admin"
        }
    }
}

public enum CloudAuthState: Sendable, Equatable {
    case signedOut
    case authorizing(userCode: String, verificationURL: URL, expiresAt: Date)
    case signedIn(email: String, accountName: String, balanceEur: Double?)

    public var isSignedIn: Bool {
        if case .signedIn = self { return true }
        return false
    }
}

public enum SessionHistoryPolicy: String, Codable, Sendable, CaseIterable, Hashable {
    case encryptedOnDevice = "encrypted-on-device"
    case autoBurn24Hours = "auto-burn-24h"
    case ephemeralRAMOnly = "ephemeral-ram-only"

    public var displayName: String {
        switch self {
        case .encryptedOnDevice: "On-device encrypted"
        case .autoBurn24Hours: "Auto-burn after 24 hours"
        case .ephemeralRAMOnly: "Temporary (RAM only)"
        }
    }

    public var postureSummary: String {
        switch self {
        case .encryptedOnDevice: "Encrypted on this device"
        case .autoBurn24Hours: "Auto-burns after 24 hours"
        case .ephemeralRAMOnly: "Temporary · Cleared on quit"
        }
    }

    var vaultMode: ZDRStorageMode {
        switch self {
        case .ephemeralRAMOnly: .ephemeralInMemory
        case .autoBurn24Hours, .encryptedOnDevice: .encryptedOnDevice
        }
    }
}

public enum AppAppearancePreference: String, Codable, Sendable, CaseIterable, Hashable {
    case system
    case light
    case dark

    public var displayName: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

public struct PairedHarnessStatus: Sendable, Equatable, Identifiable {
    public let id: String
    public var displayName: String
    public var kind: DiscoveredHarnessKind
    public var isOnline: Bool
    public var connectionLabel: String
    public var cwd: String?
    public var gitBranch: String?
    public var activeStatusText: String?
    public var hasPendingApproval: Bool
    public var connectionPreference: RemoteConnectionPreference
    public var lastSeenAt: Date?
    public var pairedAt: Date

    public init(
        id: String,
        displayName: String,
        kind: DiscoveredHarnessKind = .cli,
        isOnline: Bool = false,
        connectionLabel: String = "Offline",
        cwd: String? = nil,
        gitBranch: String? = nil,
        activeStatusText: String? = nil,
        hasPendingApproval: Bool = false,
        connectionPreference: RemoteConnectionPreference = .automatic,
        lastSeenAt: Date? = nil,
        pairedAt: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.kind = kind
        self.isOnline = isOnline
        self.connectionLabel = connectionLabel
        self.cwd = cwd
        self.gitBranch = gitBranch
        self.activeStatusText = activeStatusText
        self.hasPendingApproval = hasPendingApproval
        self.connectionPreference = connectionPreference
        self.lastSeenAt = lastSeenAt
        self.pairedAt = pairedAt
    }

    public var locationLine: String? {
        switch (cwd, gitBranch) {
        case (let dir?, let branch?) where !dir.isEmpty && !branch.isEmpty:
            return "\(dir) · \(branch)"
        case (let dir?, _) where !dir.isEmpty:
            return dir
        case (_, let branch?) where !branch.isEmpty:
            return branch
        default:
            return nil
        }
    }
}

public struct ToolCallItem: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let name: String
    public var title: String
    public var summary: String
    public var argumentsPretty: String {
        didSet {
            commandPreview = Self.extractCommandPreview(from: argumentsPretty)
        }
    }
    /// Precomputed command/path/url preview derived once at init/mutation (zero `JSONSerialization` in SwiftUI `body`).
    public private(set) var commandPreview: String?
    public var output: String
    public var isRunning: Bool
    public var isError: Bool
    public var durationMs: UInt64
    public var diff: FileDiffRecord?
    public var sandbox: SandboxKind
    public var isExpanded: Bool

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case title
        case summary
        case argumentsPretty
        case output
        case isRunning
        case isError
        case durationMs
        case diff
        case sandbox
        case isExpanded
    }

    public init(
        id: String,
        name: String,
        title: String,
        summary: String,
        argumentsPretty: String = "{}",
        output: String = "",
        isRunning: Bool = false,
        isError: Bool = false,
        durationMs: UInt64 = 0,
        diff: FileDiffRecord? = nil,
        sandbox: SandboxKind = .seatbeltOrLandlock,
        isExpanded: Bool = false
    ) {
        self.id = id
        self.name = name
        self.title = title
        self.summary = summary
        self.argumentsPretty = argumentsPretty
        self.commandPreview = Self.extractCommandPreview(from: argumentsPretty)
        self.output = output
        self.isRunning = isRunning
        self.isError = isError
        self.durationMs = durationMs
        self.diff = diff
        self.sandbox = sandbox
        self.isExpanded = isExpanded
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.title = try c.decode(String.self, forKey: .title)
        self.summary = try c.decode(String.self, forKey: .summary)
        let args = try c.decodeIfPresent(String.self, forKey: .argumentsPretty) ?? "{}"
        self.argumentsPretty = args
        self.commandPreview = Self.extractCommandPreview(from: args)
        self.output = try c.decodeIfPresent(String.self, forKey: .output) ?? ""
        self.isRunning = try c.decodeIfPresent(Bool.self, forKey: .isRunning) ?? false
        self.isError = try c.decodeIfPresent(Bool.self, forKey: .isError) ?? false
        self.durationMs = try c.decodeIfPresent(UInt64.self, forKey: .durationMs) ?? 0
        self.diff = try c.decodeIfPresent(FileDiffRecord.self, forKey: .diff)
        self.sandbox = try c.decodeIfPresent(SandboxKind.self, forKey: .sandbox) ?? .seatbeltOrLandlock
        self.isExpanded = try c.decodeIfPresent(Bool.self, forKey: .isExpanded) ?? false
    }

    public static func extractCommandPreview(from argumentsPretty: String) -> String? {
        let trimmedArgs = argumentsPretty.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedArgs.isEmpty,
              trimmedArgs != "{}",
              let data = trimmedArgs.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let priorityKeys = ["command", "cmd", "path", "file_path", "filePath", "url", "pattern", "query"]
        for key in priorityKeys {
            if let value = object[key] as? String {
                let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    return cleaned
                }
            }
        }
        if let queries = object["queries"] as? [String] {
            let cleaned = queries
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !cleaned.isEmpty {
                return cleaned.joined(separator: ", ")
            }
        }
        return nil
    }

    public var sfSymbolName: String {
        switch name.lowercased() {
        case "bash", "shell", "exec", "run_command", "microvm_exec": return "terminal"
        case "read", "read_file", "cat": return "doc.text"
        case "edit", "write", "write_file", "patch": return "pencil"
        case "glob", "grep", "search", "find", "web_search": return "magnifyingglass"
        case "web_browse": return "globe"
        default: return "wrench"
        }
    }
}

public enum ChatMessageRole: String, Codable, Sendable, Equatable {
    case user
    case assistant
    case notice
}

public struct ChatMessage: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let role: ChatMessageRole
    public var text: String
    public var reasoning: String? {
        didSet {
            reasoningWordCount = Self.computeWordCount(reasoning)
        }
    }
    /// Precomputed word count of `reasoning` updated on mutation (zero `.split` per SwiftUI frame).
    public private(set) var reasoningWordCount: Int
    public var reasoningDurationSeconds: Int?
    public var attachments: [String]
    public var attachmentTexts: [String: String]
    public var toolCalls: [ToolCallItem]
    public var generatedImages: [GeneratedImageItem]
    public var attachedPhotos: [AttachedPhotoItem]
    public var modelID: String?
    public var isStreaming: Bool
    public var zdrVerified: Bool
    public var timestamp: Date
    public var noticeTitle: String?
    public var responseDurationSeconds: Double?
    public var approximateOutputTokens: Int?

    private enum CodingKeys: String, CodingKey {
        case id
        case role
        case text
        case reasoning
        case reasoningDurationSeconds
        case attachments
        case attachmentTexts
        case toolCalls
        case generatedImages
        case attachedPhotos
        case modelID
        case isStreaming
        case zdrVerified
        case timestamp
        case noticeTitle
        case responseDurationSeconds
        case approximateOutputTokens
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        role: ChatMessageRole,
        text: String,
        reasoning: String? = nil,
        reasoningDurationSeconds: Int? = nil,
        attachments: [String] = [],
        attachmentTexts: [String: String] = [:],
        toolCalls: [ToolCallItem] = [],
        generatedImages: [GeneratedImageItem] = [],
        attachedPhotos: [AttachedPhotoItem] = [],
        modelID: String? = nil,
        isStreaming: Bool = false,
        zdrVerified: Bool = true,
        timestamp: Date = Date(),
        noticeTitle: String? = nil,
        responseDurationSeconds: Double? = nil,
        approximateOutputTokens: Int? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.reasoning = reasoning
        self.reasoningWordCount = Self.computeWordCount(reasoning)
        self.reasoningDurationSeconds = reasoningDurationSeconds
        self.attachments = attachments
        self.attachmentTexts = attachmentTexts
        self.toolCalls = toolCalls
        self.generatedImages = generatedImages
        self.attachedPhotos = attachedPhotos
        self.modelID = modelID
        self.isStreaming = isStreaming
        self.zdrVerified = zdrVerified
        self.timestamp = timestamp
        self.noticeTitle = noticeTitle
        self.responseDurationSeconds = responseDurationSeconds
        self.approximateOutputTokens = approximateOutputTokens
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.role = try container.decode(ChatMessageRole.self, forKey: .role)
        self.text = try container.decode(String.self, forKey: .text)
        let decodedReasoning = try container.decodeIfPresent(String.self, forKey: .reasoning)
        self.reasoning = decodedReasoning
        self.reasoningWordCount = Self.computeWordCount(decodedReasoning)
        self.reasoningDurationSeconds = try container.decodeIfPresent(Int.self, forKey: .reasoningDurationSeconds)
        self.attachments = try container.decodeIfPresent([String].self, forKey: .attachments) ?? []
        self.attachmentTexts = try container.decodeIfPresent([String: String].self, forKey: .attachmentTexts) ?? [:]
        self.toolCalls = try container.decodeIfPresent([ToolCallItem].self, forKey: .toolCalls) ?? []
        self.generatedImages = try container.decodeIfPresent([GeneratedImageItem].self, forKey: .generatedImages) ?? []
        self.attachedPhotos = try container.decodeIfPresent([AttachedPhotoItem].self, forKey: .attachedPhotos) ?? []
        self.modelID = try container.decodeIfPresent(String.self, forKey: .modelID)
        self.isStreaming = try container.decodeIfPresent(Bool.self, forKey: .isStreaming) ?? false
        self.zdrVerified = try container.decodeIfPresent(Bool.self, forKey: .zdrVerified) ?? true
        self.timestamp = try container.decodeIfPresent(Date.self, forKey: .timestamp) ?? Date()
        self.noticeTitle = try container.decodeIfPresent(String.self, forKey: .noticeTitle)
        self.responseDurationSeconds = try container.decodeIfPresent(Double.self, forKey: .responseDurationSeconds)
        self.approximateOutputTokens = try container.decodeIfPresent(Int.self, forKey: .approximateOutputTokens)
    }

    /// Subtle response duration caption (for example `"1.8s"` or `"1m 4s"`).
    public var formattedResponseDuration: String? {
        guard let seconds = responseDurationSeconds, seconds > 0 else { return nil }
        if seconds < 60 {
            let clamped = max(0.1, (seconds * 10).rounded() / 10.0)
            return String(format: "%.1fs", clamped)
        }
        let wholeSeconds = Int(seconds.rounded())
        let mins = wholeSeconds / 60
        let rem = wholeSeconds % 60
        return rem == 0 ? "\(mins)m" : "\(mins)m \(rem)s"
    }

    /// Zero-allocation O(N) word counter for reasoning text.
    public static func computeWordCount(_ text: String?) -> Int {
        guard let text, !text.isEmpty else { return 0 }
        var count = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            let isSpace = scalar.properties.isWhitespace
            if isSpace {
                inWord = false
            } else if !inWord {
                inWord = true
                count += 1
            }
        }
        return count
    }

    /// Quiet local character/word estimate for approximate output token count.
    public static func estimateApproximateTokens(text: String, reasoning: String? = nil) -> Int {
        let combined = [text, reasoning ?? ""]
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !combined.isEmpty else { return 0 }
        let charEstimate = Int((Double(combined.count) / 4.0).rounded(.up))
        let wordCount = combined.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        let wordEstimate = Int((Double(wordCount) * 1.3).rounded(.up))
        return max(1, max(charEstimate, wordEstimate))
    }
}

public struct ConversationSession: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public var title: String
    public var targetName: String
    public var targetIsHarness: Bool
    public var harnessID: String?
    public var modelID: String
    public var createdAt: Date
    public var updatedAt: Date
    public var messages: [ChatMessage] {
        didSet {
            previewSnippet = Self.computePreviewSnippet(from: messages)
        }
    }
    public var isPinned: Bool
    /// Precomputed single-line preview snippet updated on `messages` mutation (zero per-frame regex/replace work).
    public private(set) var previewSnippet: String

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case targetName
        case targetIsHarness
        case harnessID
        case modelID
        case createdAt
        case updatedAt
        case messages
        case isPinned
    }

    public init(
        id: String = ZDRBrandedID.makeSessionID(),
        title: String = "New conversation",
        targetName: String = "ZDR Cloud",
        targetIsHarness: Bool = false,
        harnessID: String? = nil,
        modelID: String = ZDRModelCatalog.defaultModelID,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        messages: [ChatMessage] = [],
        isPinned: Bool = false
    ) {
        self.id = id
        self.title = title
        self.targetName = targetName
        self.targetIsHarness = targetIsHarness
        self.harnessID = harnessID
        self.modelID = modelID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
        self.isPinned = isPinned
        self.previewSnippet = Self.computePreviewSnippet(from: messages)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.targetName = try container.decode(String.self, forKey: .targetName)
        self.targetIsHarness = try container.decode(Bool.self, forKey: .targetIsHarness)
        self.harnessID = try container.decodeIfPresent(String.self, forKey: .harnessID)
        self.modelID = try container.decode(String.self, forKey: .modelID)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        let decodedMessages = try container.decodeIfPresent([ChatMessage].self, forKey: .messages) ?? []
        self.messages = decodedMessages
        self.isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.previewSnippet = Self.computePreviewSnippet(from: decodedMessages)
    }

    /// Clean single-line preview snippet of the latest conversation message (bounded single-pass).
    public static func computePreviewSnippet(from messages: [ChatMessage]) -> String {
        if let latest = messages.last(where: {
            $0.role != .notice && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            let prefixWindow = String(latest.text.prefix(400))
            var out = ""
            out.reserveCapacity(128)
            var lastWasSpace = true
            let chars = Array(prefixWindow)
            var i = 0
            while i < chars.count && out.count < 120 {
                let ch = chars[i]
                // Skip markdown fences ``` and inline backticks `
                if ch == "`" {
                    if i + 2 < chars.count && chars[i + 1] == "`" && chars[i + 2] == "`" {
                        if !lastWasSpace {
                            out.append(" ")
                            lastWasSpace = true
                        }
                        i += 3
                        continue
                    }
                    i += 1
                    continue
                }
                // Skip bold ** markers
                if ch == "*" && i + 1 < chars.count && chars[i + 1] == "*" {
                    i += 2
                    continue
                }
                // Skip leading markdown heading hashes (`# `, `## `, `### `)
                if ch == "#" {
                    var j = i
                    while j < chars.count && chars[j] == "#" && (j - i) < 3 {
                        j += 1
                    }
                    if j < chars.count && chars[j] == " " {
                        i = j + 1
                        continue
                    }
                }
                if ch.isNewline || ch.isWhitespace {
                    if !lastWasSpace {
                        out.append(" ")
                        lastWasSpace = true
                    }
                    i += 1
                    continue
                }
                out.append(ch)
                lastWasSpace = false
                i += 1
            }
            return out.trimmingCharacters(in: .whitespaces)
        }
        if let latestImage = messages.last(where: { !$0.generatedImages.isEmpty })?.generatedImages.last {
            let prompt = latestImage.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            return prompt.isEmpty ? "Generated picture" : String(prompt.prefix(120))
        }
        if messages.contains(where: { !$0.attachedPhotos.isEmpty }) {
            return "Photo message"
        }
        return ""
    }
}

public enum ApprovalResolutionState: Sendable, Equatable {
    case pending
    case authenticating
    case submitting
    case approved(label: String)
    case denied
    case expired
}

public enum PairingFlowState: Sendable, Equatable {
    case scanning
    case manualEntry
    case connecting
    case verifying(PendingPairingVerification)
    case confirming
    case paired(deviceName: String)
    case failed(message: String)
}

public struct CanvasBannerError: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case unauthorized
        case offline
        case zdrBlocked
        case insufficientBalance
        case rateLimited
        case general
    }

    public let id: UUID
    public let kind: Kind
    public let message: String
    public let retryable: Bool
    public let actionURL: URL?

    public init(
        id: UUID = UUID(),
        kind: Kind,
        message: String,
        retryable: Bool = true,
        actionURL: URL? = nil
    ) {
        self.id = id
        self.kind = kind
        self.message = message
        self.retryable = retryable
        self.actionURL = actionURL
    }
}

// MARK: - Deterministic Visual QA Launch Scenes (`--qa-scene <name>`)

public enum ZDRQAScene: String, Sendable, CaseIterable {
    case onboarding = "onboarding"
    case canvasEmpty = "canvas-empty"
    case canvasEmptyHarness = "canvas-empty-harness"
    case canvasStreamingTools = "canvas-streaming-tools"
    case canvasAgentPlan = "canvas-agent-plan"
    case cloudSandbox = "cloud-sandbox"
    case cloudSandboxDetail = "cloud-sandbox-detail"
    case createCloudSandbox = "create-cloud-sandbox"
    case harnessSwitcher = "harness-switcher"
    case approvalStandard = "approval-standard"
    case approvalDestructive = "approval-destructive"
    case pairingVerify = "pairing-verify"
    case sessionDrawer = "session-drawer"
    case settings = "settings"
    case canvasErrorZdr = "canvas-error-zdr"
    case canvasOffline = "canvas-offline"
    case canvasImageGen = "canvas-image-gen"
    case hostedAgent = "hosted-agent"
    case accountHub = "account-hub"
    case appUpdateRequired = "app-update-required"
    case admin = "admin"

    public static func fromArguments(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> ZDRQAScene? {
        #if DEBUG
        guard let flagIdx = arguments.firstIndex(of: "--qa-scene"),
              arguments.indices.contains(flagIdx + 1) else {
            return nil
        }
        return ZDRQAScene(rawValue: arguments[flagIdx + 1].lowercased())
        #else
        return nil
        #endif
    }
}

// MARK: - Isolated 120 Hz Streaming Draft Store (`P0.3`, `P1.3`)

/// Dedicated `@Observable` store holding live streaming text and reasoning for the active assistant
/// turn. Keeping 120 Hz deltas isolated here prevents `HarnessCoordinator.messages` from invalidating
/// settled historical conversation rows on every frame.
@MainActor
@Observable
public final class StreamingDraftStore {
    public var messageID: String?
    public var text: String = "" {
        didSet {
            let nonEmpty = !text.isEmpty
            if hasText != nonEmpty {
                hasText = nonEmpty
            }
        }
    }
    public private(set) var hasText: Bool = false
    public var reasoning: String = ""
    public var reasoningWordCount: Int = 0
    public var isActive: Bool = false
    public var isThinkingActive: Bool = false
    public var thinkingElapsedSeconds: Int = 0
    @ObservationIgnored private var lastReasoningCharWasWhitespace: Bool = true

    public init() {}

    public func begin(messageID: String, initialText: String = "", initialReasoning: String = "") {
        self.messageID = messageID
        self.text = initialText
        self.reasoning = initialReasoning
        self.reasoningWordCount = ChatMessage.computeWordCount(initialReasoning)
        self.lastReasoningCharWasWhitespace = initialReasoning.unicodeScalars.last?.properties.isWhitespace ?? true
        self.isActive = true
        self.isThinkingActive = initialText.isEmpty
        self.thinkingElapsedSeconds = 0
    }

    public func appendReasoning(_ delta: String) {
        guard !delta.isEmpty else { return }
        reasoning.append(delta)
        var addedWords = 0
        var prevWasSpace = lastReasoningCharWasWhitespace
        for scalar in delta.unicodeScalars {
            let isSpace = scalar.properties.isWhitespace
            if !isSpace && prevWasSpace {
                addedWords += 1
            }
            prevWasSpace = isSpace
        }
        lastReasoningCharWasWhitespace = prevWasSpace
        if addedWords > 0 {
            reasoningWordCount += addedWords
        }
    }

    public func appendText(_ delta: String) {
        guard !delta.isEmpty else { return }
        text.append(delta)
        if isThinkingActive {
            isThinkingActive = false
        }
    }

    public func reset() {
        messageID = nil
        text.removeAll(keepingCapacity: false)
        reasoning.removeAll(keepingCapacity: false)
        reasoningWordCount = 0
        lastReasoningCharWasWhitespace = true
        isActive = false
        isThinkingActive = false
        thinkingElapsedSeconds = 0
    }
}

// MARK: - Off-MainActor Coalesced Vault Persistence Queue (`P0.5`)

/// Off-MainActor persistence queue for `EphemeralLocalVault`:
/// - Runs `JSONEncoder`/`JSONDecoder` and vault I/O off `@MainActor`.
/// - Coalesces rapid per-session writes (250ms debounce, latest snapshot wins).
/// - Enforces a monotonic `burnGeneration` fence so `burnAllSessions()` synchronously drops
///   any queued or in-flight write before calling `localVault.burnAll()`.
public actor SessionVaultPersistenceQueue {
    public static let defaultDebounceNanoseconds: UInt64 = 250_000_000
    internal static let mediaBlobPrefix = "media-"

    private let localVault: EphemeralLocalVault
    private let debounceNanoseconds: UInt64
    private let onWriteFailure: (@Sendable () -> Void)?

    private var burnGeneration: UInt64 = 0
    private var pendingSessions: [String: (session: ConversationSession, generation: UInt64)] = [:]
    private var dirtySessionsToRetry: [String: (session: ConversationSession, generation: UInt64)] = [:]
    private var scheduledTasks: [String: Task<Void, Never>] = [:]
    private var deletedSessionIDs: Set<String> = []
    private var mediaBlobIDsBySessionID: [String: Set<String>] = [:]
    private var nextInFlightWriteID: UInt64 = 0
    private var inFlightWrites: [UInt64: (sessionID: String, task: Task<(succeeded: Bool, writtenBlobCount: Int), Never>)] = [:]
    internal private(set) var completedWriteCount: Int = 0
    internal private(set) var completedMediaBlobWriteCount: Int = 0

    public init(
        localVault: EphemeralLocalVault,
        debounceNanoseconds: UInt64 = SessionVaultPersistenceQueue.defaultDebounceNanoseconds,
        onWriteFailure: (@Sendable () -> Void)? = nil
    ) {
        self.localVault = localVault
        self.debounceNanoseconds = debounceNanoseconds
        self.onWriteFailure = onWriteFailure
    }

    public func currentBurnGeneration() -> UInt64 {
        burnGeneration
    }

    internal func pendingDeferredRetryCountForTesting() -> Int {
        dirtySessionsToRetry.count
    }

    public func enqueueSave(_ session: ConversationSession, generation: UInt64) {
        guard generation == burnGeneration else { return }
        guard !deletedSessionIDs.contains(session.id) else { return }
        dirtySessionsToRetry.removeValue(forKey: session.id)
        pendingSessions[session.id] = (session, generation)
        scheduledTasks[session.id]?.cancel()
        let sessionID = session.id
        let delay = debounceNanoseconds
        scheduledTasks[sessionID] = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled, let self else { return }
            await self.writePendingSession(id: sessionID)
        }
    }

    public func saveImmediately(_ session: ConversationSession, generation: UInt64) async {
        guard generation == burnGeneration else { return }
        guard !deletedSessionIDs.contains(session.id) else { return }
        scheduledTasks[session.id]?.cancel()
        scheduledTasks.removeValue(forKey: session.id)
        pendingSessions.removeValue(forKey: session.id)
        dirtySessionsToRetry.removeValue(forKey: session.id)
        await performWrite(session: session, expectedGeneration: generation)
    }

    public func cancelAndDelete(id sessionID: String) async {
        scheduledTasks[sessionID]?.cancel()
        scheduledTasks.removeValue(forKey: sessionID)
        pendingSessions.removeValue(forKey: sessionID)
        dirtySessionsToRetry.removeValue(forKey: sessionID)
        deletedSessionIDs.insert(sessionID)
        // Wait for any already-in-flight write for this session to finish before deleting on disk.
        let matchingInFlight = inFlightWrites.values.filter { $0.sessionID == sessionID }.map(\.task)
        for task in matchingInFlight {
            _ = await task.value
        }
        var blobIDs = mediaBlobIDsBySessionID.removeValue(forKey: sessionID) ?? []
        if blobIDs.isEmpty,
           var raw = try? await localVault.load(id: sessionID) {
            defer { zeroize(&raw) }
            if let decoded = try? JSONDecoder().decode(ConversationSession.self, from: raw) {
                blobIDs = Self.collectMediaBlobIDs(in: decoded)
            }
        }
        try? await localVault.delete(id: sessionID)
        for blobID in blobIDs {
            try? await localVault.delete(id: blobID)
        }
    }

    /// Bumps the monotonic burn generation, cancels all pending debounced writes synchronously,
    /// and awaits any already-in-flight disk writes BEFORE returning to `burnAllSessions()` so
    /// actor reentrancy can never resurrect a pre-burn write after `localVault.burnAll()`.
    @discardableResult
    public func fenceForBurnAll() async -> UInt64 {
        burnGeneration &+= 1
        let fencedGeneration = burnGeneration
        for (_, task) in scheduledTasks {
            task.cancel()
        }
        scheduledTasks.removeAll()
        pendingSessions.removeAll()
        dirtySessionsToRetry.removeAll()
        deletedSessionIDs.removeAll()
        mediaBlobIDsBySessionID.removeAll()
        let activeInFlight = Array(inFlightWrites.values.map(\.task))
        for task in activeInFlight {
            _ = await task.value
        }
        return fencedGeneration
    }

    /// Immediately flushes all pending debounced writes (called on `.background` scene phase).
    public func flushAll() async {
        for (_, task) in scheduledTasks {
            task.cancel()
        }
        scheduledTasks.removeAll()
        let snapshot = pendingSessions
        pendingSessions.removeAll()
        for (_, entry) in snapshot {
            await performWrite(session: entry.session, expectedGeneration: entry.generation)
        }
    }

    /// Retries any writes that previously failed transiently (for example while the device was
    /// locked with `NSFileProtectionComplete` / `errSecInteractionNotAllowed`).
    public func retryDeferredVaultWrites() async {
        guard !dirtySessionsToRetry.isEmpty else { return }
        let snapshot = dirtySessionsToRetry
        dirtySessionsToRetry.removeAll()
        for (sessionID, entry) in snapshot {
            guard entry.generation == burnGeneration,
                  !deletedSessionIDs.contains(sessionID),
                  pendingSessions[sessionID] == nil else {
                continue
            }
            await performWrite(session: entry.session, expectedGeneration: entry.generation)
        }
    }

    /// Loads and decodes all persisted sessions off `@MainActor` via bounded concurrency (`maxConcurrent = 4`).
    public func restoreAllSessions(autoBurnCutoff: Date?) async -> [ConversationSession] {
        guard let ids = try? await localVault.listIDs(), !ids.isEmpty else {
            return []
        }
        let sessionIDs = ids.filter { !$0.hasPrefix(Self.mediaBlobPrefix) }
        guard !sessionIDs.isEmpty else {
            return []
        }
        let vault = localVault
        let maxConcurrent = 4
        let restored: [ConversationSession] = await withTaskGroup(of: ConversationSession?.self) { group in
            var loaded: [ConversationSession] = []
            loaded.reserveCapacity(sessionIDs.count)
            var nextIndex = 0

            func addNext() {
                guard nextIndex < sessionIDs.count else { return }
                let id = sessionIDs[nextIndex]
                nextIndex += 1
                group.addTask {
                    guard var data = try? await vault.load(id: id) else { return nil }
                    defer { zeroize(&data) }
                    let localDecoder = JSONDecoder()
                    guard var session = try? localDecoder.decode(ConversationSession.self, from: data) else {
                        return nil
                    }
                    if let cutoff = autoBurnCutoff, session.updatedAt < cutoff {
                        let expiredBlobs = Self.collectMediaBlobIDs(in: session)
                        try? await vault.delete(id: id)
                        for blobID in expiredBlobs {
                            try? await vault.delete(id: blobID)
                        }
                        return nil
                    }
                    await Self.hydrateExternalMedia(in: &session, from: vault)
                    return session
                }
            }

            for _ in 0..<min(maxConcurrent, sessionIDs.count) {
                addNext()
            }
            for await maybeSession in group {
                if let session = maybeSession {
                    loaded.append(session)
                }
                addNext()
            }
            return loaded
        }
        for session in restored {
            mediaBlobIDsBySessionID[session.id] = Self.collectMediaBlobIDs(in: session)
        }
        return restored
    }

    private static func collectMediaBlobIDs(in session: ConversationSession) -> Set<String> {
        var ids: Set<String> = []
        for msg in session.messages {
            for img in msg.generatedImages {
                if let blobID = img.mediaBlobID, !blobID.isEmpty {
                    ids.insert(blobID)
                }
            }
            for photo in msg.attachedPhotos {
                if let blobID = photo.mediaBlobID, !blobID.isEmpty {
                    ids.insert(blobID)
                }
            }
        }
        return ids
    }

    private static func prepareSessionForPersistence(
        _ session: ConversationSession
    ) -> (strippedSession: ConversationSession, blobsToEnsure: [(id: String, data: Data)], referencedBlobIDs: Set<String>) {
        var stripped = session
        var blobsToEnsure: [(id: String, data: Data)] = []
        var referencedBlobIDs: Set<String> = []

        for mIdx in stripped.messages.indices {
            for iIdx in stripped.messages[mIdx].generatedImages.indices {
                if let pngData = stripped.messages[mIdx].generatedImages[iIdx].pngData, !pngData.isEmpty {
                    let blobID = stripped.messages[mIdx].generatedImages[iIdx].mediaBlobID
                        ?? GeneratedImageItem.makeMediaBlobID()
                    blobsToEnsure.append((id: blobID, data: pngData))
                    referencedBlobIDs.insert(blobID)
                    stripped.messages[mIdx].generatedImages[iIdx].stripInlineDataForExternalStorage(blobID: blobID)
                } else if let existingBlobID = stripped.messages[mIdx].generatedImages[iIdx].mediaBlobID,
                          !existingBlobID.isEmpty {
                    referencedBlobIDs.insert(existingBlobID)
                }
            }
            for pIdx in stripped.messages[mIdx].attachedPhotos.indices {
                let jpegData = stripped.messages[mIdx].attachedPhotos[pIdx].jpegData
                if !jpegData.isEmpty {
                    let blobID = stripped.messages[mIdx].attachedPhotos[pIdx].mediaBlobID
                        ?? GeneratedImageItem.makeMediaBlobID()
                    blobsToEnsure.append((id: blobID, data: jpegData))
                    referencedBlobIDs.insert(blobID)
                    stripped.messages[mIdx].attachedPhotos[pIdx].stripInlineDataForExternalStorage(blobID: blobID)
                } else if let existingBlobID = stripped.messages[mIdx].attachedPhotos[pIdx].mediaBlobID,
                          !existingBlobID.isEmpty {
                    referencedBlobIDs.insert(existingBlobID)
                }
            }
        }
        return (stripped, blobsToEnsure, referencedBlobIDs)
    }

    private static func hydrateExternalMedia(
        in session: inout ConversationSession,
        from vault: EphemeralLocalVault
    ) async {
        for mIdx in session.messages.indices {
            for iIdx in session.messages[mIdx].generatedImages.indices {
                if session.messages[mIdx].generatedImages[iIdx].pngData == nil,
                   let blobID = session.messages[mIdx].generatedImages[iIdx].mediaBlobID,
                   !blobID.isEmpty,
                   let data = try? await vault.load(id: blobID) {
                    session.messages[mIdx].generatedImages[iIdx].hydrateMediaData(data, blobID: blobID)
                }
            }
            for pIdx in session.messages[mIdx].attachedPhotos.indices {
                if session.messages[mIdx].attachedPhotos[pIdx].jpegData.isEmpty,
                   let blobID = session.messages[mIdx].attachedPhotos[pIdx].mediaBlobID,
                   !blobID.isEmpty,
                   let data = try? await vault.load(id: blobID) {
                    session.messages[mIdx].attachedPhotos[pIdx].hydrateMediaData(data, blobID: blobID)
                }
            }
        }
    }

    private func writePendingSession(id sessionID: String) async {
        scheduledTasks.removeValue(forKey: sessionID)
        guard let entry = pendingSessions.removeValue(forKey: sessionID) else { return }
        await performWrite(session: entry.session, expectedGeneration: entry.generation)
    }

    private func performWrite(session: ConversationSession, expectedGeneration: UInt64) async {
        guard expectedGeneration == burnGeneration,
              !deletedSessionIDs.contains(session.id) else {
            return
        }

        let vault = localVault
        let sessionID = session.id
        let (strippedSession, blobsToEnsure, referencedBlobIDs) = Self.prepareSessionForPersistence(session)
        let previousBlobIDs = mediaBlobIDsBySessionID[sessionID] ?? []

        nextInFlightWriteID &+= 1
        let writeID = nextInFlightWriteID
        let writeTask = Task<(succeeded: Bool, writtenBlobCount: Int), Never> {
            var writtenBlobCount = 0
            do {
                for blob in blobsToEnsure {
                    let alreadyStored = (try? await vault.contains(id: blob.id)) ?? false
                    if !alreadyStored {
                        try await vault.save(id: blob.id, plaintext: blob.data)
                        writtenBlobCount += 1
                    }
                }
            } catch {
                return (false, writtenBlobCount)
            }
            let localEncoder = JSONEncoder()
            guard var encoded = try? localEncoder.encode(strippedSession) else {
                return (false, writtenBlobCount)
            }
            defer { zeroize(&encoded) }
            do {
                try await vault.save(id: sessionID, plaintext: encoded)
                return (true, writtenBlobCount)
            } catch {
                return (false, writtenBlobCount)
            }
        }
        inFlightWrites[writeID] = (sessionID: sessionID, task: writeTask)
        let outcome = await writeTask.value
        inFlightWrites.removeValue(forKey: writeID)

        completedMediaBlobWriteCount += outcome.writtenBlobCount
        if outcome.succeeded {
            completedWriteCount += 1
            mediaBlobIDsBySessionID[sessionID] = referencedBlobIDs
            let staleBlobs = previousBlobIDs.subtracting(referencedBlobIDs)
            for staleID in staleBlobs {
                try? await localVault.delete(id: staleID)
            }
            if let deferred = dirtySessionsToRetry[sessionID],
               deferred.session.updatedAt <= session.updatedAt {
                dirtySessionsToRetry.removeValue(forKey: sessionID)
            }
        } else if expectedGeneration == burnGeneration,
                  !deletedSessionIDs.contains(sessionID),
                  pendingSessions[sessionID] == nil {
            dirtySessionsToRetry[sessionID] = (session, expectedGeneration)
            onWriteFailure?()
        }
    }
}

// MARK: - Main App Coordinator (`@MainActor @Observable`)

@MainActor
@Observable
public final class HarnessCoordinator {
    private static let cloudAPIKeyAccount = "zdr-cloud-api-key"
    public nonisolated static let onboardingCompletedKey = "zdr.onboardingCompleted.v1"
    private static let autoBurnIntervalSeconds: TimeInterval = 24 * 60 * 60
    /// 120 Hz stream coalescing interval (~8.33 ms) so rapid bursts flush smoothly at up to 120 fps.
    public static let streamCoalesceIntervalNanoseconds: UInt64 = 8_333_333

    // MARK: - Observable App State

    public var activeTarget: TargetSelection = .zdrCloud
    public var connectionState: TransportConnectionState = .disconnected
    public var activeTransportMode: HarnessTransportMode?

    public var pairedHarnesses: [PairedHarnessStatus] = []
    public var discoveredPeers: [DiscoveredHarnessPeer] = []

    public var cloudAuthState: CloudAuthState = .signedOut
    public var cloudAuthError: String?
    public var accountBalanceEur: Double?
    public private(set) var accountProfile: ZdrAccountProfile? {
        didSet { syncTelemetryPolicy() }
    }
    public private(set) var usageSummary: ZdrUsageSummary?
    public var cloudBetaEnabled: Bool = false
    public var cloudBetaStatus: CloudBetaStatus?
    public var cloudSandboxes: [CloudSandboxSummary] = []
    public var cloudSandboxImages: [CloudSandboxImage] = []
    public var cloudSandboxSnapshots: [CloudSandboxSnapshot] = []
    public var cloudSandboxGallerySnapshots: [CloudSandboxSnapshot] = []
    public var isLoadingCloudSandboxes: Bool = false
    public var isSubmittingCloudSandboxAction: Bool = false
    public var cloudSandboxOperationError: String? {
        didSet {
            if let message = cloudSandboxOperationError, !message.isEmpty {
                recordTelemetryError(
                    category: .tool,
                    errorCode: "tool.sandbox_operation_failed",
                    summary: "Cloud sandbox operation failed"
                )
            }
        }
    }
    public var models: [ZdrModelInfo] = ZDRModelCatalog.builtinModels {
        didSet {
            modelsByID = Dictionary(
                models.map { ($0.id, $0) },
                uniquingKeysWith: { _, latest in latest }
            )
        }
    }
    public var selectedModelID: String = ZDRModelCatalog.defaultModelID {
        didSet { savePreferences() }
    }
    public var reasoningEffort: ReasoningEffort = .medium {
        didSet { savePreferences() }
    }

    // Active harness workspace & remote agent state
    public var activeHarnessSessionID: String?
    public var activeWorkspaceCwd: String?
    public var activeGitBranch: String?
    public var activeGitDirty: Bool = false
    public var executionMode: ExecutionMode = .build
    public var permissionMode: PermissionMode = .workspaceWrite
    public var remoteSessions: [SessionSummaryView] = []
    public var activePlan: PlanDocument?
    public var activeGoal: GoalState?
    public var todos: [TodoItem] = []
    public var sessionDiffs: [FileDiffRecord] = []
    public var checkpoints: [CheckpointInfo] = []
    public var workspaceFiles: [WorkspaceFileEntry] = []
    public var lastTurnEndReason: String?

    // Sessions & conversation stream
    public var sessions: [ConversationSession] = []
    public var activeSessionID: String = ZDRBrandedID.makeSessionID()
    public var messages: [ChatMessage] = [] {
        didSet {
            messagesRevision &+= 1
        }
    }
    @ObservationIgnored public private(set) var messagesRevision: UInt64 = 0
    @ObservationIgnored private var savedMessagesRevisionBySessionID: [String: UInt64] = [:]
    /// Isolated 120 Hz live streaming text/reasoning store (`P0.3`).
    public let streamingDraft = StreamingDraftStore()
    public var draftsBySessionID: [String: String] = [:]
    public var composerDraft: String = "" {
        didSet {
            guard !suppressDraftSync else { return }
            if composerDraft.isEmpty {
                draftsBySessionID.removeValue(forKey: activeSessionID)
            } else {
                draftsBySessionID[activeSessionID] = composerDraft
            }
        }
    }
    public var pendingAttachments: [String] = []
    public var pendingAttachmentContents: [String: String] = [:]
    public var isImageCreationMode: Bool = false
    public var selectedImageStyle: ZDRImageStyle = .illustration
    public var pendingPhotos: [AttachedPhotoItem] = []
    public var editingUserMessageID: String?
    public private(set) var isVaultHardwareProtected: Bool = false

    public var isEditingMessage: Bool {
        editingUserMessageID != nil
    }

    // On-device private voice dictation state
    public var isDictating: Bool = false
    public var isDictationPaused: Bool = false
    public var dictationAudioLevel: Double = 0.0
    public var dictationElapsedSeconds: Int = 0
    public var dictationError: String?
    public var dictationErrorRequiresSettings: Bool = false
    public var voiceLanguageSelection: ZDRVoiceLanguageSelection = .automatic {
        didSet {
            invalidateVoiceLocaleCache()
            guard !suppressPreferencePersistence else { return }
            userDefaults.set(voiceLanguageSelection.rawStorageValue, forKey: PrefKey.voiceLanguageSelection)
        }
    }
    public private(set) var detectedVoiceLocale: Locale? {
        didSet { invalidateVoiceLocaleCache() }
    }
    public private(set) var recentDetectedVoiceLocales: [String] = [] {
        didSet { invalidateVoiceLocaleCache() }
    }
    @ObservationIgnored private var cachedVoiceLocale: Locale?
    @ObservationIgnored private var cachedVoiceLanguageBadgeLabel: String?

    private func invalidateVoiceLocaleCache() {
        cachedVoiceLocale = nil
        cachedVoiceLanguageBadgeLabel = nil
    }

    public var availableVoiceLanguages: [ZDRVoiceLanguageOption] {
        if let cachedVoiceLanguages {
            return cachedVoiceLanguages
        }
        let options = voiceLanguageOptionsProvider()
        cachedVoiceLanguages = options
        return options
    }

    private func computeResolvedVoiceLocale() -> Locale {
        switch voiceLanguageSelection {
        case .fixed:
            return ZDRVoiceLanguageCatalog.resolveEffectiveLocale(
                selection: voiceLanguageSelection,
                keyboardLanguage: keyboardLanguageProvider(),
                preferredLanguages: preferredLanguagesProvider(),
                supportedLocales: supportedVoiceLocalesProvider()
            )
        case .automatic:
            if let detectedVoiceLocale {
                let canonical = ZDRVoiceLanguageCatalog.canonicalBCP47(detectedVoiceLocale.identifier)
                if !canonical.isEmpty {
                    return ZDRVoiceLanguageCatalog.resolveEffectiveLocale(
                        selection: .fixed(canonical),
                        preferredLanguages: preferredLanguagesProvider(),
                        supportedLocales: supportedVoiceLocalesProvider()
                    )
                }
            }
            var prioritized: [String] = []
            prioritized.append(contentsOf: recentDetectedVoiceLocales)
            if let keyboardLanguage = keyboardLanguageProvider() {
                prioritized.append(keyboardLanguage)
            }
            prioritized.append(contentsOf: preferredLanguagesProvider())
            return ZDRVoiceLanguageCatalog.resolveEffectiveLocale(
                selection: .automatic,
                keyboardLanguage: nil,
                preferredLanguages: prioritized,
                supportedLocales: supportedVoiceLocalesProvider()
            )
        }
    }

    private func resolveAndCacheVoiceLocale() -> (locale: Locale, badgeLabel: String) {
        if let locale = cachedVoiceLocale, let label = cachedVoiceLanguageBadgeLabel {
            return (locale, label)
        }
        let resolved = computeResolvedVoiceLocale()
        let label = ZDRVoiceLanguageCatalog.shortBadgeLabel(
            for: voiceLanguageSelection,
            effectiveLocale: resolved
        )
        cachedVoiceLocale = resolved
        cachedVoiceLanguageBadgeLabel = label
        return (resolved, label)
    }

    public var resolvedVoiceLocale: Locale {
        let _ = (voiceLanguageSelection, detectedVoiceLocale, recentDetectedVoiceLocales)
        if usesDefaultSupportedVoiceLocalesProvider {
            return resolveAndCacheVoiceLocale().locale
        }
        return computeResolvedVoiceLocale()
    }

    public var voiceLanguageBadgeLabel: String {
        let _ = (voiceLanguageSelection, detectedVoiceLocale, recentDetectedVoiceLocales)
        if usesDefaultSupportedVoiceLocalesProvider {
            return resolveAndCacheVoiceLocale().badgeLabel
        }
        return ZDRVoiceLanguageCatalog.shortBadgeLabel(
            for: voiceLanguageSelection,
            effectiveLocale: resolvedVoiceLocale
        )
    }

    // Privacy-first local notification state
    public var notificationPreferences: ZDRNotificationPreferences = ZDRNotificationPreferences() {
        didSet {
            guard !suppressPreferencePersistence else { return }
            savePreferences()
            syncHostedAgentNotificationPreference()
        }
    }
    public var notificationAuthorizationState: ZDRNotificationAuthorizationState = .notDetermined

    // Safe app release policy & grace-period update gate
    public var appUpdateStatus: ZDRAppUpdateStatus = .upToDate
    public var isUpdateBannerDismissed: Bool = false
    public var isCheckingForUpdates: Bool = false
    public var lastUpdateCheckError: String? = nil

    public var isAppUpdateRequired: Bool {
        appUpdateStatus.isUpdateRequired
    }

    /// Optional main-actor hook invoked whenever local conversation data is burned
    /// (single-session or full vault burn) so host apps can wipe in-memory render caches
    /// such as `ZDRMarkdownCache.shared.clearAll()` with zero RAM residue.
    @ObservationIgnored
    public var onVaultBurned: (@MainActor () -> Void)?
    public var onAdminAuthorizationChanged: (@MainActor (Bool) -> Void)?
    public private(set) var isAdminAuthorized: Bool = false

    /// Hides even the operator sign-in entry when the signed-in account explicitly reports
    /// a non-admin staff role (`user`, `support`, or `viewer`).
    public var canShowOperatorSignIn: Bool {
        guard let rawRole = accountProfile?.role?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawRole.isEmpty else {
            return true
        }
        return AdminRole(rawRole: rawRole).isAdminCapable
    }

    public var isCloudSignedIn: Bool {
        if case .signedIn = cloudAuthState { return true }
        return false
    }

    public var activeModelInfo: ZdrModelInfo? {
        modelsByID[selectedModelID] ?? ZDRModelCatalog.builtinModelsByID[selectedModelID]
    }

    public var activeModelSupportedReasoningEfforts: [ReasoningEffort] {
        guard let rawEfforts = activeModelInfo?.supportedReasoningEfforts, !rawEfforts.isEmpty else {
            return []
        }
        var result: [ReasoningEffort] = [.off]
        for effort in [ReasoningEffort.low, .medium, .high, .max] {
            if rawEfforts.contains(where: { $0.caseInsensitiveCompare(effort.rawValue) == .orderedSame }) {
                result.append(effort)
            }
        }
        return result.count > 1 ? result : []
    }

    public func effectiveCloudReasoningEffort(for modelID: String) -> ReasoningEffort {
        let info = modelsByID[modelID] ?? ZDRModelCatalog.builtinModelsByID[modelID]
        guard let rawEfforts = info?.supportedReasoningEfforts, !rawEfforts.isEmpty else {
            return .off
        }
        if reasoningEffort == .off { return .off }
        func supports(_ raw: String) -> Bool {
            rawEfforts.contains { $0.caseInsensitiveCompare(raw) == .orderedSame }
        }
        if supports(reasoningEffort.rawValue) { return reasoningEffort }
        if reasoningEffort == .medium && supports("high") { return .high }
        if supports("low") { return .low }
        return .off
    }

    public func addAttachment(name: String, textContent: String? = nil) {
        guard !name.isEmpty, pendingAttachments.count < 8 else { return }
        if !pendingAttachments.contains(name) {
            pendingAttachments.append(name)
        }
        if let textContent, !textContent.isEmpty {
            pendingAttachmentContents[name] = textContent
        }
    }

    public func removeAttachment(_ name: String) {
        pendingAttachments.removeAll { $0 == name }
        pendingAttachmentContents.removeValue(forKey: name)
    }

    public func clearAttachments() {
        pendingAttachments.removeAll()
        pendingAttachmentContents.removeAll()
    }

    public func addPhoto(filename: String, jpegData: Data) {
        guard pendingPhotos.count < 4 else { return }
        guard let bounded = AttachedPhotoItem.boundedJPEGData(from: jpegData) else {
            bannerError = CanvasBannerError(
                kind: .general,
                message: "This photo is too large to attach. Choose a smaller image.",
                retryable: false
            )
            return
        }
        let trimmedName = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = trimmedName.isEmpty ? "photo.jpg" : trimmedName
        pendingPhotos.append(AttachedPhotoItem(filename: safeName, jpegData: bounded))
    }

    public func removePhoto(id: String) {
        pendingPhotos.removeAll { $0.id == id }
    }

    public func clearPhotos() {
        pendingPhotos.removeAll()
    }

    public func setReasoningEffort(_ effort: ReasoningEffort) async {
        reasoningEffort = effort
        guard let transport = activeHarnessTransport,
              let sessionID = activeHarnessSessionID else { return }
        do {
            let reply = try await transport.send(
                .setModel(sessionID: sessionID, model: selectedModelID, effort: effort),
                requestID: ZDRBrandedID.makeRequestID()
            )
            handleServerEvent(reply)
        } catch {
            handleTransportError(error)
        }
    }
    public var isGenerating: Bool = false
    public var activeStatusVerb: String?
    public var thinkingElapsedSeconds: Int = 0
    public var lastResponseMeta: ZdrResponseMeta?
    public var bannerError: CanvasBannerError?

    // Approval flow
    public var pendingApproval: ApprovalChallenge?
    public var isApprovalMinimized: Bool = false
    public var approvalState: ApprovalResolutionState = .pending
    public var approvalErrorMessage: String?

    // Pairing flow
    public var pairingState: PairingFlowState = .scanning

    // Sheet routing
    public var activeSheet: ActiveCoordinatorSheet? {
        didSet {
            if oldValue != activeSheet {
                updateBonjourDiscoveryState()
            }
        }
    }

    // First-run onboarding state (smart existing-user migration, isolated in QA scenes)
    public private(set) var hasCompletedOnboarding: Bool = false {
        didSet {
            if oldValue != hasCompletedOnboarding {
                updateBonjourDiscoveryState()
            }
        }
    }
    public private(set) var isRunningQAScene: Bool = false

    public var shouldPresentOnboarding: Bool {
        !hasCompletedOnboarding
    }

    public func completeOnboarding() {
        hasCompletedOnboarding = true
        if !isRunningQAScene {
            userDefaults.set(true, forKey: PrefKey.onboardingCompleted)
        }
    }

    public func presentOnboarding() {
        hasCompletedOnboarding = false
    }

    public func resetOnboardingForTesting() {
        hasCompletedOnboarding = false
        if !isRunningQAScene {
            userDefaults.removeObject(forKey: PrefKey.onboardingCompleted)
        }
    }

    // Non-sensitive UI & privacy preferences
    public var historyPolicy: SessionHistoryPolicy = .encryptedOnDevice {
        didSet {
            guard !suppressPreferencePersistence else { return }
            savePreferences()
            Task { await syncVaultMode() }
        }
    }
    public var appearance: AppAppearancePreference = .dark {
        didSet { savePreferences() }
    }
    public var hapticsEnabled: Bool = true {
        didSet { savePreferences() }
    }
    public var liveActivitiesEnabled: Bool = true {
        didSet { savePreferences() }
    }
    public var lockWithFaceID: Bool = false {
        didSet { savePreferences() }
    }
    public var requireBiometricsForHighRisk: Bool = true {
        didSet { savePreferences() }
    }
    public var disableKeyboardLearning: Bool = true {
        didSet { savePreferences() }
    }
    public var telemetryEnabled: Bool = true {
        didSet {
            telemetryReporter.isUserEnabled = telemetryEnabled
            savePreferences()
        }
    }
    private var deviceLoginTelemetryRequired: Bool = false {
        didSet { syncTelemetryPolicy() }
    }
    public var isTelemetryRequiredByPolicy: Bool {
        accountProfile?.telemetryRequired == true || deviceLoginTelemetryRequired
    }
    public var isTelemetryEffectivelyEnabled: Bool {
        isTelemetryRequiredByPolicy || telemetryEnabled
    }

    // MARK: - Computed Presentation Helpers

    public var activeCloudSandbox: CloudSandboxSummary? {
        guard case .cloudSandbox(let id, let name) = activeTarget else { return nil }
        return cloudSandboxes.first(where: { $0.id == id || $0.name == name })
    }

    public var targetDisplayName: String {
        switch activeTarget {
        case .zdrCloud:
            return "ZDR Cloud"
        case .cloudSandbox(_, let name):
            return name
        case .pairedHarness(let id):
            return pairedHarnesses.first(where: { $0.id == id })?.displayName ?? "Paired computer"
        case .loopback:
            return "Local harness"
        }
    }

    public var targetSubtitle: String {
        switch activeTarget {
        case .zdrCloud:
            return "Zero-retention chat on ZDR Cloud"
        case .cloudSandbox(_, let name):
            if let sandbox = activeCloudSandbox {
                return "Cloud sandbox · \(sandbox.displayStatus)"
            }
            return "Cloud sandbox · \(name)"
        case .pairedHarness, .loopback:
            if let cwd = activeWorkspaceCwd, !cwd.isEmpty {
                return "Connected to \(targetDisplayName) · \(cwd)"
            }
            return "Connected to \(targetDisplayName)"
        }
    }

    public var composerPlaceholder: String {
        if isImageCreationMode {
            return "Describe a picture to create"
        }
        return "Message \(targetDisplayName)"
    }

    public var starterPrompts: [String] {
        switch activeTarget {
        case .zdrCloud:
            return [
                "Review a Swift snippet",
                "Draft a migration plan",
                "Explain an error",
                "Compare two designs"
            ]
        case .cloudSandbox:
            return [
                "Inspect workspace files",
                "Run project tests",
                "Search documentation",
                "Check sandbox status"
            ]
        case .pairedHarness, .loopback:
            return [
                "Summarize git status",
                "Run tests",
                "Review uncommitted changes",
                "Plan a refactor"
            ]
        }
    }

    public var activeModelDisplayName: String {
        ZDRModelCatalog.displayName(for: selectedModelID, catalogByID: modelsByID)
    }

    public var isHarnessConnected: Bool {
        if case .connected = connectionState { return true }
        return false
    }

    public var isHarnessOffline: Bool {
        guard activeTarget.isHarness else { return false }
        switch connectionState {
        case .connected, .connecting, .handshaking:
            return false
        case .disconnected, .reconnecting, .failed:
            return true
        }
    }

    public var sanitizedApprovalCommand: SanitizedTextResult? {
        pendingApproval.map { ApprovalSanitizer.sanitizeForDisplay($0.commandPreview) }
    }

    public var sanitizedApprovalHeadline: SanitizedTextResult? {
        pendingApproval.map { ApprovalSanitizer.sanitizeForDisplay($0.consequenceHeadline) }
    }

    public var sanitizedApprovalCwd: SanitizedTextResult? {
        pendingApproval.map { ApprovalSanitizer.sanitizeForDisplay($0.cwd) }
    }

    /// Builds a privacy-safe Live Activity snapshot from live coordinator and
    /// hosted-agent state without spawning a new `HostedAgentStore` if unused.
    /// Returns `nil` whenever ZDR.sh has no active work or pending approval.
    public func currentLiveActivityContentState(
        startedAt: Date? = nil
    ) -> ZDRAgentActivityAttributes.ContentState? {
        let now = nowProvider()
        let hasActiveApproval = pendingApproval.map { !$0.isExpired(at: now) } ?? false
        let targetCategory: ZDRLiveActivityTargetCategory
        switch activeTarget {
        case .zdrCloud:
            targetCategory = .zdrCloud
        case .cloudSandbox:
            targetCategory = .cloudSandbox
        case .pairedHarness, .loopback:
            targetCategory = .pairedComputer
        }
        let hasGeneratingImage = messages.last?.generatedImages.contains(where: \.isGenerating) == true
        let hasActiveToolCalls = messages.last?.toolCalls.contains(where: \.isRunning) == true
        let hasLiveStreamingText = streamingDraft.hasText
        _ = hostedAgentStoreVersion
        let hostedStore = hostedAgentStoreStorage
        let input = ZDRLiveActivityInput(
            isGenerating: isGenerating,
            hasGeneratingImage: hasGeneratingImage,
            hasActiveToolCalls: hasActiveToolCalls,
            hasLiveStreamingText: hasLiveStreamingText,
            activeStatusVerb: activeStatusVerb,
            activeTargetCategory: targetCategory,
            hasPendingApproval: hasActiveApproval,
            isHostedAgentStreaming: hostedStore?.isSending == true
                || hostedStore?.isStreaming == true
                || hostedStore?.activeRun != nil,
            isHostedAgentProvisioning: hostedStore?.agent?.state.isProvisioning == true
                || hostedStore?.isWorkingOnAgent == true,
            hasHostedAgentPendingApproval: hostedStore.map { !$0.pendingApprovals.isEmpty } ?? false
        )
        return ZDRLiveActivitySnapshotBuilder.buildContentState(
            from: input,
            startedAt: startedAt ?? now
        )
    }

    /// Returns `true` when either the primary conversation or hosted agent ended in an error state
    /// so background Live Activity completion displays `"Needs attention"` instead of `"Ready"`.
    public var hasLiveActivityFailure: Bool {
        _ = hostedAgentStoreVersion
        if bannerError != nil {
            return true
        }
        if let hostedError = hostedAgentStoreStorage?.lastError,
           !hostedError.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }

    // MARK: - Private Dependencies & Tasks

    private let keychain: any KeychainStorage
    private let userDefaults: UserDefaults
    private let identityStore: DeviceIdentityStore
    private let pairedStore: PairedHarnessStore
    private let localVault: EphemeralLocalVault
    internal let persistenceQueue: SessionVaultPersistenceQueue
    private let burnService: VaultBurnService
    private let biometricGate: any BiometricAuthenticating
    private let bonjourDiscovery: BonjourHarnessDiscovery
    private let networkPathMonitor: any RemoteNetworkPathMonitoring
    private let cloudTransport: ZDRCloudTransport
    public let telemetryReporter: ZDRClientTelemetryReporter
    private let customImageGenerator: (any ZDRImageGenerating)?
    private let svgRasterizer: ZDRCloudImageGenerator.SVGRasterizer
    private let voiceDictationEngine: any ZDRVoiceDictationEngine
    private let notificationDeliverer: any ZDRNotificationDelivering
    private let appReleaseFetcher: any ZDRAppReleaseFetching
    private let currentAppVersionProvider: @Sendable () -> ZDRAppVersion
    private let nowProvider: @Sendable () -> Date
    private let keyboardLanguageProvider: @MainActor () -> String?
    private let preferredLanguagesProvider: @Sendable () -> [String]
    private let supportedVoiceLocalesProvider: @Sendable () -> Set<Locale>?
    private let usesDefaultSupportedVoiceLocalesProvider: Bool
    private let voiceLanguageOptionsProvider: @Sendable () -> [ZDRVoiceLanguageOption]
    private let streamCoalesceNanoseconds: UInt64
    private let pairingClient: RemotePairingClient
    private let wsConnector: any RemoteWebSocketConnector
    private let allowLoopbackForTesting: Bool

    @ObservationIgnored private var modelsByID: [String: ZdrModelInfo] = ZDRModelCatalog.builtinModelsByID
    @ObservationIgnored private var vaultBurnGeneration: UInt64 = 0
    @ObservationIgnored private var cloudAuthGeneration: UInt64 = 0
    @ObservationIgnored private var isDeviceLoginPollInFlight: Bool = false
    @ObservationIgnored private let telemetryTokenBox = OSAllocatedUnfairLock<String?>(initialState: nil)
    @ObservationIgnored private var redactionAPIKeySnapshot: String? {
        didSet {
            let snapshot = redactionAPIKeySnapshot
            telemetryTokenBox.withLock { $0 = snapshot }
        }
    }
    @ObservationIgnored private var hasLoadedRedactionAPIKeySnapshot: Bool = false
    @ObservationIgnored private var isSceneActive: Bool = true
    @ObservationIgnored private var hasBootstrapped: Bool = false
    @ObservationIgnored private var inFlightWorkbenchRefresh: (sessionID: String?, task: Task<Void, Error>)?
    @ObservationIgnored private var harnessAttachmentGeneration: UInt64 = 0
    @ObservationIgnored private var sandboxWorkspaceFilesCache: [String: [WorkspaceFileEntry]] = [:]
    @ObservationIgnored private var activeSandboxEventSubscriptions: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastSyncedVaultMode: ZDRStorageMode?
    public private(set) var hostedAgentStoreVersion: UInt64 = 0
    @ObservationIgnored internal var hostedAgentStoreStorage: HostedAgentStore? {
        didSet {
            hostedAgentStoreVersion &+= 1
        }
    }
    @ObservationIgnored private var hostedAgentStoreKey: String?
    @ObservationIgnored private let hostedAgentApprovalDecisionInbox: HostedAgentApprovalDecisionInbox
    @ObservationIgnored internal var adminStoreStorage: AdminStore?
    @ObservationIgnored private var cachedVoiceLanguages: [ZDRVoiceLanguageOption]?
    @ObservationIgnored private var deliveredNotificationDedupKeys: Set<String> = []

    private var activeHarnessTransport: (any HarnessTransport)?
    private var harnessEventTask: Task<Void, Never>?
    private var harnessStateTask: Task<Void, Never>?
    private var bonjourTask: Task<Void, Never>?
    private var networkPathTask: Task<Void, Never>?
    private var streamingTask: Task<Void, Never>?
    private var deviceLoginTask: Task<Void, Never>?
    private var thinkingTimerTask: Task<Void, Never>?
    /// Wall-clock start of the current reasoning phase. The displayed and
    /// persisted duration is derived from this instead of counting timer ticks,
    /// so suspension while backgrounded cannot under-report elapsed thinking.
    private var thinkingStartedAt: Date?
    private var dictationTask: Task<Void, Never>?
    private var dictationStopTask: Task<Void, Never>?
    private var dictationTimerTask: Task<Void, Never>?

    // Coalesced 120 Hz streaming buffer & response telemetry
    private var activeStreamGeneration: UInt64 = 0
    private var streamingMessageID: String?
    private var pendingTextBuffer: String = ""
    private var pendingReasoningBuffer: String = ""
    private var flushTask: Task<Void, Never>?
    private var flushTaskID: UInt64 = 0
    private var streamStartedAt: ContinuousClock.Instant?
    private var streamingReportedOutputTokens: Int?
    internal private(set) var streamFlushCount: Int = 0

    // Voice dictation & draft coordination
    private var dictationGeneration: UInt64 = 0
    private var dictationBaseDraft: String = ""
    private var voiceTranscriptAccumulator = ZDRVoiceTranscriptAccumulator()
    private var isStoppingDictation = false
    private var preEditComposerDraft: String = ""
    private var suppressDraftSync = false
    private var connectionPreferencesByHarness: [String: RemoteConnectionPreference] = [:]
    private var suppressPreferencePersistence = false
    private var pendingApprovalsByHarness: [String: ApprovalChallenge] = [:]
    private var pendingSandboxApprovalContinuation: (challengeID: String, continuation: CheckedContinuation<Bool, Never>)?
    private var cancelledSandboxApprovalChallengeIDs: Set<String> = []
    private var activeDeviceLoginCode: String?
    private var activeDeviceLoginExpiresAt: Date?
    internal var deviceLoginMaxTransientRetries: Int = 4
    public static let maxCloudSandboxToolRounds = 6
    public static let updateCheckMinimumIntervalSeconds: TimeInterval = 6 * 60 * 60

    // MARK: - Initialization

    public init(
        keychain: any KeychainStorage = SystemKeychainStorage(),
        userDefaults: UserDefaults = .standard,
        biometricGate: any BiometricAuthenticating = BiometricApprovalGate(),
        cloudTransport: ZDRCloudTransport? = nil,
        wsConnector: any RemoteWebSocketConnector = URLSessionRemoteWebSocketConnector(),
        networkPathMonitor: any RemoteNetworkPathMonitoring = NWRemoteNetworkPathMonitor(),
        allowLoopbackForTesting: Bool = false,
        vaultDirectoryURL: URL? = nil,
        imageGenerator: (any ZDRImageGenerating)? = nil,
        svgRasterizer: ZDRCloudImageGenerator.SVGRasterizer? = nil,
        voiceDictationEngine: any ZDRVoiceDictationEngine = OnDeviceVoiceDictationEngine(),
        streamCoalesceNanoseconds: UInt64 = HarnessCoordinator.streamCoalesceIntervalNanoseconds,
        notificationDeliverer: any ZDRNotificationDelivering = SystemZDRNotificationDeliverer(),
        hostedAgentApprovalDecisionInbox: HostedAgentApprovalDecisionInbox? = nil,
        appReleaseFetcher: any ZDRAppReleaseFetching = ZDRHTTPAppReleaseFetcher(),
        currentAppVersionProvider: @escaping @Sendable () -> ZDRAppVersion = { ZDRAppVersion.currentBundleVersion },
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        keyboardLanguageProvider: (@MainActor () -> String?)? = nil,
        preferredLanguagesProvider: (@Sendable () -> [String])? = nil,
        supportedVoiceLocalesProvider: (@Sendable () -> Set<Locale>?)? = nil,
        voiceLanguageOptionsProvider: (@Sendable () -> [ZDRVoiceLanguageOption])? = nil,
        telemetryReporter: ZDRClientTelemetryReporter? = nil
    ) {
        self.keychain = keychain
        self.userDefaults = userDefaults
        self.biometricGate = biometricGate
        self.wsConnector = wsConnector
        self.networkPathMonitor = networkPathMonitor
        self.allowLoopbackForTesting = allowLoopbackForTesting
        self.customImageGenerator = imageGenerator
        self.svgRasterizer = svgRasterizer ?? { svg, size in
            try await ZDRSVGRasterizer.rasterize(svg: svg, size: size, alreadySanitized: true)
        }
        self.voiceDictationEngine = voiceDictationEngine
        self.notificationDeliverer = notificationDeliverer
        self.hostedAgentApprovalDecisionInbox = hostedAgentApprovalDecisionInbox ?? .shared
        self.appReleaseFetcher = appReleaseFetcher
        self.currentAppVersionProvider = currentAppVersionProvider
        self.nowProvider = nowProvider
        let resolvedPreferredLanguagesProvider = preferredLanguagesProvider ?? { Locale.preferredLanguages }
        self.preferredLanguagesProvider = resolvedPreferredLanguagesProvider
        self.keyboardLanguageProvider = keyboardLanguageProvider ?? {
            resolvedPreferredLanguagesProvider().first
        }
        self.usesDefaultSupportedVoiceLocalesProvider = (supportedVoiceLocalesProvider == nil)
        self.supportedVoiceLocalesProvider = supportedVoiceLocalesProvider ?? { nil }
        self.voiceLanguageOptionsProvider = voiceLanguageOptionsProvider ?? {
            ZDRVoiceLanguageCatalog.availableOnDeviceOptions()
        }
        self.streamCoalesceNanoseconds = max(1_000_000, streamCoalesceNanoseconds)
        self.identityStore = DeviceIdentityStore(keychain: keychain)
        self.pairedStore = PairedHarnessStore(keychain: keychain)
        self.localVault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: vaultDirectoryURL
        )
        let resolvedCloudTransport: ZDRCloudTransport
        if let cloudTransport {
            resolvedCloudTransport = cloudTransport
        } else {
            resolvedCloudTransport = try! ZDRCloudTransport()
        }
        self.cloudTransport = resolvedCloudTransport
        let resolvedTelemetryReporter: ZDRClientTelemetryReporter
        if let telemetryReporter {
            resolvedTelemetryReporter = telemetryReporter
        } else {
            let tokenBox = self.telemetryTokenBox
            resolvedTelemetryReporter = ZDRClientTelemetryReporter(
                transport: ZDRHTTPTelemetryTransport(apiOrigin: resolvedCloudTransport.origin),
                tokenProvider: { tokenBox.withLock { $0 } }
            )
        }
        self.telemetryReporter = resolvedTelemetryReporter
        self.persistenceQueue = SessionVaultPersistenceQueue(
            localVault: self.localVault,
            onWriteFailure: {
                resolvedTelemetryReporter.record(
                    category: .runtime,
                    errorCode: "runtime.vault_save_failed",
                    summary: "Encrypted local vault persistence failed"
                )
            }
        )
        self.burnService = VaultBurnService(vault: self.localVault, keychain: keychain)
        self.bonjourDiscovery = BonjourHarnessDiscovery()
        self.pairingClient = RemotePairingClient(
            identityStore: self.identityStore,
            pairedStore: self.pairedStore,
            connector: wsConnector,
            allowLoopbackForTesting: allowLoopbackForTesting
        )

        loadPreferences()
        self.telemetryReporter.isUserEnabled = telemetryEnabled
        syncTelemetryPolicy()

        #if DEBUG
        if let qaScene = ZDRQAScene.fromArguments() {
            applyQAScene(qaScene)
        }
        #endif
    }

    // MARK: - Lifecycle Bootstrap

    public func bootstrap(arguments: [String] = ProcessInfo.processInfo.arguments) async {
        #if DEBUG
        // Skip live network bootstrap when running deterministic Simulator QA fixture scenes.
        if ZDRQAScene.fromArguments(arguments) != nil {
            return
        }
        #endif

        hasBootstrapped = true
        await syncVaultMode()

        // P0.6: Restore local state (paired harnesses + parallel vault sessions) IMMEDIATELY
        // in parallel with cloud auth/metadata so local history is visible in <50ms.
        async let localHarnesses: Void = reloadPairedHarnesses()
        async let localSessions: Void = restoreLocalSessionsIfPermitted()
        async let cloudRestore: Void = restoreCloudSessionFromKeychain()
        async let adminRestore: Void = restoreAdminSessionIfStored()
        _ = await (localHarnesses, localSessions, cloudRestore, adminRestore)

        migrateExistingUserOnboardingIfNeeded(includeAsyncRestoredState: true)
        updateBonjourDiscoveryState()
        startNetworkPathMonitoring()

        #if DEBUG
        // Support automated Simulator live loopback launch via arguments (DEBUG only):
        // --loopback-port <port> --loopback-token <token>
        let args = arguments
        if let portIdx = args.firstIndex(of: "--loopback-port"),
           let tokIdx = args.firstIndex(of: "--loopback-token"),
           args.indices.contains(portIdx + 1),
           args.indices.contains(tokIdx + 1),
           let port = UInt16(args[portIdx + 1]) {
            let token = args[tokIdx + 1]
            await selectTarget(.loopback(port: port, token: token))
        }
        #endif
    }

    /// Updates foreground/background scene activity so mDNS Bonjour pauses, active
    /// voice dictation stops cleanly (preserving accumulated text) when backgrounded (`P1.7`),
    /// and any locked-device deferred vault writes retry automatically upon returning active.
    public func setSceneActive(_ isActive: Bool) {
        isSceneActive = isActive
        if !isActive && (isDictating || isDictationPaused) {
            stopVoiceDictation()
        }
        if isActive && historyPolicy != .ephemeralRAMOnly {
            Task { [weak self] in
                await self?.retryDeferredVaultWrites()
            }
        }
        updateBonjourDiscoveryState()
        adminStoreStorage?.setSceneActive(isActive)
    }

    /// Flushes any debounced off-MainActor encrypted vault writes immediately (e.g. on `.background`).
    public func flushPendingVaultWrites() async {
        await persistenceQueue.flushAll()
    }

    /// Retries any vault writes that were deferred while the device was locked.
    public func retryDeferredVaultWrites() async {
        guard historyPolicy != .ephemeralRAMOnly else { return }
        await persistenceQueue.retryDeferredVaultWrites()
    }

    public func shutdownDiscovery() {
        bonjourTask?.cancel()
        bonjourTask = nil
        networkPathTask?.cancel()
        networkPathTask = nil
        networkPathMonitor.stop()
        Task { await bonjourDiscovery.stop() }
    }

    private func startNetworkPathMonitoring() {
        networkPathTask?.cancel()
        networkPathMonitor.start()
        let pathStream = networkPathMonitor.pathStream
        networkPathTask = Task { [weak self] in
            for await snapshot in pathStream {
                guard !Task.isCancelled, let self else { return }
                if let remote = self.activeHarnessTransport as? RemotePQCHarnessTransport {
                    await remote.handleNetworkPathChange(snapshot)
                }
            }
        }
    }

    // MARK: - Target Selection & Connection Management

    public func selectTarget(_ target: TargetSelection) async {
        guard target != activeTarget || (target.isHarness && !isHarnessConnected) else {
            return
        }

        cancelVoiceDictation()
        resolvePendingSandboxApprovalIfNeeded(approved: false)
        flushStreamingBuffersNow()
        if isGenerating || streamingMessageID != nil {
            cancelActiveGeneration()
        } else {
            saveCurrentSessionSnapshot()
        }

        // Preserve per-harness pending approval badge & challenge across target switches.
        if case .pairedHarness(let previousHarnessID) = activeTarget,
           let pending = pendingApproval,
           !pending.isExpired() {
            pendingApprovalsByHarness[previousHarnessID] = pending
            if let idx = pairedHarnesses.firstIndex(where: { $0.id == previousHarnessID }) {
                pairedHarnesses[idx].hasPendingApproval = true
            }
        }

        activeStreamGeneration &+= 1
        await disconnectCurrentHarness()

        activeTarget = target
        editingUserMessageID = nil
        preEditComposerDraft = ""
        isImageCreationMode = false
        bannerError = nil
        pendingApproval = nil
        isApprovalMinimized = false
        approvalState = .pending

        switch target {
        case .zdrCloud:
            clearHarnessAgentState()
            activeHarnessSessionID = nil
            activeWorkspaceCwd = nil
            activeGitBranch = nil
            activeGitDirty = false
            activeTransportMode = nil
            connectionState = .disconnected
            if let recentCloud = sessions.first(where: { !$0.targetIsHarness && $0.harnessID == nil }) {
                activeSessionID = recentCloud.id
                messages = recentCloud.messages
                selectedModelID = recentCloud.modelID
                setComposerDraftSilently(draftsBySessionID[recentCloud.id] ?? "")
                pendingAttachments = []
                pendingAttachmentContents = [:]
                pendingPhotos = []
                lastResponseMeta = nil
            } else {
                startNewSession()
            }

        case .cloudSandbox(let sandboxID, _):
            clearHarnessAgentState()
            activeHarnessSessionID = nil
            activeWorkspaceCwd = "/workspace"
            activeGitBranch = nil
            activeGitDirty = false
            activeTransportMode = nil
            connectionState = .disconnected
            if let recentSandbox = sessions.first(where: { !$0.targetIsHarness && $0.harnessID == sandboxID }) {
                activeSessionID = recentSandbox.id
                messages = recentSandbox.messages
                selectedModelID = recentSandbox.modelID
                setComposerDraftSilently(draftsBySessionID[recentSandbox.id] ?? "")
                pendingAttachments = []
                pendingAttachmentContents = [:]
                pendingPhotos = []
                lastResponseMeta = nil
            } else {
                startNewSession()
            }

        case .loopback(let port, let token):
            clearHarnessAgentState()
            do {
                let transport = try LoopbackHarnessTransport(
                    host: "127.0.0.1",
                    port: port,
                    authToken: token
                )
                try await attachAndConnect(transport: transport)
            } catch {
                handleTransportError(error)
            }

        case .pairedHarness(let harnessID):
            clearHarnessAgentState()
            if let savedChallenge = pendingApprovalsByHarness[harnessID], !savedChallenge.isExpired() {
                pendingApproval = savedChallenge
                isApprovalMinimized = true
                approvalState = .pending
            } else {
                pendingApprovalsByHarness.removeValue(forKey: harnessID)
            }
            await connectPairedHarness(id: harnessID)
        }
    }

    private func clearHarnessAgentState() {
        remoteSessions = []
        activePlan = nil
        activeGoal = nil
        todos = []
        sessionDiffs = []
        checkpoints = []
        workspaceFiles = []
        lastTurnEndReason = nil
    }

    public func retryConnection() async {
        switch activeTarget {
        case .zdrCloud:
            bannerError = nil
        case .cloudSandbox:
            bannerError = nil
            await refreshCloudSandboxes()
        case .pairedHarness(let id):
            await connectPairedHarness(id: id)
        case .loopback(let port, let token):
            await selectTarget(.loopback(port: port, token: token))
        }
    }

    internal func resolvedBonjourEndpoint(forHarnessID harnessID: String) async -> String? {
        if let peer = discoveredPeers.first(where: { $0.harnessID == harnessID }),
           let endpoint = peer.resolvedEndpoint,
           !endpoint.isEmpty {
            return endpoint
        }
        if let peer = await bonjourDiscovery.peer(forHarnessID: harnessID),
           let endpoint = peer.resolvedEndpoint,
           !endpoint.isEmpty {
            return endpoint
        }
        return nil
    }

    private func connectPairedHarness(
        id harnessID: String,
        hydrateStateOnConnect: Bool = true
    ) async {
        do {
            guard let record = try await pairedStore.load(harnessID: harnessID) else {
                bannerError = CanvasBannerError(
                    kind: .offline,
                    message: "This paired computer could not be found.",
                    retryable: false
                )
                return
            }
            let apiKey = loadCloudAPIKey()
            let pref = connectionPreferencesByHarness[harnessID] ?? .automatic
            let bonjourHint = await resolvedBonjourEndpoint(forHarnessID: harnessID)
            let transport = RemotePQCHarnessTransport(
                pairedHarness: record,
                identityStore: identityStore,
                bonjourEndpointHint: bonjourHint,
                cloudAPIKey: apiKey,
                connectionPreference: pref,
                connector: wsConnector,
                allowLoopbackForTesting: allowLoopbackForTesting
            )
            try await attachAndConnect(
                transport: transport,
                pairedHarnessID: harnessID,
                hydrateStateOnConnect: hydrateStateOnConnect
            )
            updatePairedStatus(id: harnessID, isOnline: true, mode: transport.mode)
        } catch {
            updatePairedStatus(id: harnessID, isOnline: false, mode: nil)
            handleTransportError(error)
        }
    }

    internal func attachAndConnect(
        transport: any HarnessTransport,
        pairedHarnessID: String? = nil,
        hydrateStateOnConnect: Bool = true
    ) async throws {
        harnessAttachmentGeneration &+= 1
        inFlightWorkbenchRefresh?.task.cancel()
        inFlightWorkbenchRefresh = nil
        activeHarnessTransport = transport
        connectionState = .connecting

        harnessStateTask?.cancel()
        harnessStateTask = Task { [weak self] in
            var hasConnectedOnce = false
            for await state in transport.stateStream {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    switch state {
                    case .connected:
                        self.connectionState = state
                        let mode = transport.mode
                        self.activeTransportMode = mode
                        self.bannerError = nil
                        if let hid = pairedHarnessID {
                            self.updatePairedStatus(id: hid, isOnline: true, mode: mode)
                        }
                        if hasConnectedOnce {
                            // Re-hydrate authoritative state after auto-reconnect (e.g. Wi-Fi <-> 5G switch).
                            // When the remote transport tracks event seq, it performs gapless `resumeFromSeq`
                            // with automatic fallback to `getState`; otherwise call `refreshWorkbenchState()` directly.
                            Task { [weak self] in
                                if let remote = transport as? RemotePQCHarnessTransport,
                                   await remote.lastReceivedSequence() != nil {
                                    return
                                }
                                try? await self?.refreshWorkbenchState()
                            }
                        }
                        hasConnectedOnce = true

                    case .reconnecting:
                        self.connectionState = state
                        if let hid = pairedHarnessID {
                            self.updatePairedReconnectingStatus(id: hid)
                        }

                    case .failed(let err):
                        self.connectionState = state
                        if let hid = pairedHarnessID {
                            self.updatePairedStatus(id: hid, isOnline: false, mode: nil)
                        }
                        self.handleTransportError(err)

                    case .disconnected:
                        self.connectionState = state
                        if let hid = pairedHarnessID {
                            self.updatePairedStatus(id: hid, isOnline: false, mode: nil)
                        }

                    case .connecting, .handshaking:
                        // Never allow stale startup `.connecting`/`.handshaking` events queued in
                        // `stateStream` to regress an already-established `.connected` state.
                        if !self.isHarnessConnected {
                            self.connectionState = state
                        }
                    }
                }
            }
        }

        harnessEventTask?.cancel()
        harnessEventTask = Task { [weak self] in
            do {
                for try await event in transport.eventStream {
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        self?.handleServerEvent(event)
                    }
                }
            } catch {
                await MainActor.run {
                    self?.handleTransportError(error)
                }
            }
        }

        try await transport.connect()
        activeTransportMode = transport.mode
        if !isHarnessConnected {
            connectionState = .connected(serverVersion: "zdr-remote/v1", zdrEnforced: true)
        }

        if hydrateStateOnConnect {
            // Hydrate authoritative WorkbenchState immediately after WS Ready.
            try await refreshWorkbenchState()
        }
    }

    private func disconnectCurrentHarness() async {
        harnessAttachmentGeneration &+= 1
        inFlightWorkbenchRefresh?.task.cancel()
        inFlightWorkbenchRefresh = nil
        harnessEventTask?.cancel()
        harnessEventTask = nil
        harnessStateTask?.cancel()
        harnessStateTask = nil
        if let transport = activeHarnessTransport {
            await transport.disconnect()
            activeHarnessTransport = nil
        }
    }

    public func refreshWorkbenchState(sessionID: String? = nil) async throws {
        guard let transport = activeHarnessTransport else { return }
        let resolvedSessionID = sessionID ?? activeHarnessSessionID
        if let existing = inFlightWorkbenchRefresh, existing.sessionID == resolvedSessionID {
            try await existing.task.value
            return
        }
        let expectedGeneration = harnessAttachmentGeneration
        let task = Task<Void, Error> { @MainActor [weak self] in
            let reply = try await transport.send(
                .getState(sessionID: resolvedSessionID),
                requestID: ZDRBrandedID.makeRequestID()
            )
            try Task.checkCancellation()
            guard let self,
                  self.harnessAttachmentGeneration == expectedGeneration,
                  self.activeHarnessTransport != nil else {
                return
            }
            self.handleServerEvent(reply)
        }
        inFlightWorkbenchRefresh = (resolvedSessionID, task)
        defer {
            if inFlightWorkbenchRefresh?.task == task {
                inFlightWorkbenchRefresh = nil
            }
        }
        try await task.value
    }

    // MARK: - Messaging, Picture Creation & Streaming

    public func beginEditingMessage(id messageID: String) {
        guard !isGenerating,
              let message = messages.first(where: { $0.id == messageID && $0.role == .user }) else {
            return
        }
        if isDictating || isDictationPaused {
            stopVoiceDictation()
        }
        if editingUserMessageID == nil {
            preEditComposerDraft = composerDraft
        }
        isImageCreationMode = false
        editingUserMessageID = message.id
        composerDraft = message.text
        bannerError = nil
    }

    public func cancelEditingMessage() {
        guard editingUserMessageID != nil else { return }
        editingUserMessageID = nil
        let restored = preEditComposerDraft
        preEditComposerDraft = ""
        composerDraft = restored
    }

    private func synthesizePrompt(
        trimmedPrompt: String,
        attachments: [String],
        photos: [AttachedPhotoItem]
    ) -> String {
        if !trimmedPrompt.isEmpty {
            return trimmedPrompt
        }
        if !photos.isEmpty && !attachments.isEmpty {
            return "Review the attached files and photos."
        }
        if !photos.isEmpty {
            return "Describe this photo."
        }
        return attachments.count == 1 ? "Review the attached file." : "Review the attached files."
    }

    private func canDispatchDraft(forPrompt trimmedPrompt: String, isImageMode: Bool) -> Bool {
        if isAppUpdateRequired {
            bannerError = CanvasBannerError(
                kind: .general,
                message: "Update ZDR.sh to continue sending messages.",
                retryable: false
            )
            return false
        }

        if isImageMode || Self.parseImageSlashCommand(trimmedPrompt) != nil {
            if customImageGenerator == nil, !isCloudSignedIn {
                bannerError = CanvasBannerError(
                    kind: .unauthorized,
                    message: ZDRImageGenerationError.signInRequired.localizedDescription,
                    retryable: false
                )
                return false
            }
            return true
        }

        switch activeTarget {
        case .zdrCloud:
            guard isCloudSignedIn else {
                bannerError = CanvasBannerError(
                    kind: .unauthorized,
                    message: "Sign in to ZDR Cloud to send messages.",
                    retryable: false
                )
                return false
            }
            return true
        case .cloudSandbox:
            guard isCloudSignedIn else {
                bannerError = CanvasBannerError(
                    kind: .unauthorized,
                    message: "Sign in to ZDR Cloud to use cloud sandboxes.",
                    retryable: false
                )
                return false
            }
            return true
        case .pairedHarness, .loopback:
            guard activeHarnessTransport != nil else {
                bannerError = CanvasBannerError(
                    kind: .offline,
                    message: "\(targetDisplayName) is offline",
                    retryable: true
                )
                return false
            }
            return true
        }
    }

    public func sendDraft() async {
        if isDictating || isDictationPaused || isStoppingDictation {
            stopVoiceDictation()
            await dictationStopTask?.value
        }
        guard !isGenerating else { return }
        let prompt = composerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if isImageCreationMode {
            guard !prompt.isEmpty else { return }
            guard canDispatchDraft(forPrompt: prompt, isImageMode: true) else { return }
            editingUserMessageID = nil
            preEditComposerDraft = ""
            composerDraft = ""
            isImageCreationMode = false
            await generateImage(prompt: prompt, style: selectedImageStyle)
            return
        }
        let editMessageID = editingUserMessageID
        let attachments = pendingAttachments
        let attachmentContents = pendingAttachmentContents
        let photos = pendingPhotos

        if let editMessageID,
           let editIndex = messages.firstIndex(where: { $0.id == editMessageID && $0.role == .user }) {
            let original = messages[editIndex]
            let mergedAttachments = attachments.isEmpty ? original.attachments : attachments
            let mergedAttachmentContents = attachments.isEmpty ? original.attachmentTexts : attachmentContents
            let mergedPhotos = photos.isEmpty ? original.attachedPhotos : photos
            guard !prompt.isEmpty || !mergedPhotos.isEmpty || !mergedAttachments.isEmpty else { return }
            guard canDispatchDraft(forPrompt: prompt, isImageMode: false) else { return }
            let effectivePrompt = synthesizePrompt(
                trimmedPrompt: prompt,
                attachments: mergedAttachments,
                photos: mergedPhotos
            )
            let remoteMessageIndex = messages[..<editIndex].filter { $0.role != .notice }.count
            editingUserMessageID = nil
            preEditComposerDraft = ""
            composerDraft = ""
            pendingAttachments = []
            pendingAttachmentContents = [:]
            pendingPhotos = []
            messages.removeSubrange(editIndex...)
            saveCurrentSessionSnapshot()
            if activeTarget.isHarness,
               let transport = activeHarnessTransport,
               let sessionID = activeHarnessSessionID {
                await sendHarnessEditMessage(
                    transport: transport,
                    sessionID: sessionID,
                    messageIndex: remoteMessageIndex,
                    newText: effectivePrompt,
                    attachments: mergedAttachments,
                    attachmentContents: mergedAttachmentContents,
                    photos: mergedPhotos
                )
                return
            }
            await sendPrompt(
                effectivePrompt,
                attachments: mergedAttachments,
                attachmentContents: mergedAttachmentContents,
                photos: mergedPhotos
            )
            return
        }

        guard !prompt.isEmpty || !photos.isEmpty || !attachments.isEmpty else { return }
        guard canDispatchDraft(forPrompt: prompt, isImageMode: false) else { return }
        editingUserMessageID = nil
        preEditComposerDraft = ""
        let effectivePrompt = synthesizePrompt(
            trimmedPrompt: prompt,
            attachments: attachments,
            photos: photos
        )
        composerDraft = ""
        pendingAttachments = []
        pendingAttachmentContents = [:]
        pendingPhotos = []
        await sendPrompt(
            effectivePrompt,
            attachments: attachments,
            attachmentContents: attachmentContents,
            photos: photos
        )
    }

    // MARK: - 100% On-Device Private Voice Dictation

    public func refreshAvailableVoiceLanguages() {
        cachedVoiceLanguages = voiceLanguageOptionsProvider()
    }

    /// Updates the preferred dictation language. If dictation is currently active, commits all
    /// transcribed segments cleanly and restarts in the newly chosen language with zero text loss.
    public func setVoiceLanguage(_ selection: ZDRVoiceLanguageSelection) {
        let wasDictating = isDictating
        detectedVoiceLocale = nil
        voiceLanguageSelection = selection
        guard wasDictating else { return }

        composerDraft = voiceTranscriptAccumulator.commitCurrentSegment()
        dictationGeneration &+= 1
        dictationTask?.cancel()
        dictationTask = nil
        dictationStopTask?.cancel()
        dictationStopTask = nil
        isStoppingDictation = false
        stopDictationTimer()
        dictationAudioLevel = 0.0

        startVoiceDictation(preservingAccumulator: true)
    }

    /// Toggles private on-device voice dictation, streaming live transcript smoothly into `composerDraft`.
    public func toggleVoiceDictation() {
        if isDictating {
            stopVoiceDictation()
        } else if isDictationPaused {
            resumeVoiceDictation()
        } else {
            startVoiceDictation(preservingAccumulator: false)
        }
    }

    private func startVoiceDictation(preservingAccumulator: Bool = false) {
        dictationGeneration &+= 1
        let generation = dictationGeneration
        dictationTask?.cancel()
        dictationTask = nil
        dictationStopTask?.cancel()
        dictationStopTask = nil
        isStoppingDictation = false
        dictationError = nil
        dictationErrorRequiresSettings = false
        dictationAudioLevel = 0.0

        if !preservingAccumulator {
            dictationBaseDraft = composerDraft
            voiceTranscriptAccumulator = ZDRVoiceTranscriptAccumulator(baseDraft: composerDraft)
            dictationElapsedSeconds = 0
        }
        isDictationPaused = false
        isDictating = true
        startDictationTimer(generation: generation)

        let engine = voiceDictationEngine
        let locale = resolvedVoiceLocale
        let isAutomatic = voiceLanguageSelection == .automatic
        let preferred = preferredLanguagesProvider()
        let recent = recentDetectedVoiceLocales
        let cachedLocales: Set<Locale>? = cachedVoiceLanguages.map { Set($0.map(\.locale)) }
        let injectedSupported = supportedVoiceLocalesProvider()
        let optionsProvider = voiceLanguageOptionsProvider

        dictationTask = Task { [weak self] in
            do {
                let automaticCandidates: [Locale]
                if !isAutomatic {
                    automaticCandidates = []
                } else if let knownLocales = cachedLocales ?? injectedSupported {
                    automaticCandidates = ZDRVoiceLanguageCatalog.automaticCandidateLocales(
                        preferredLanguages: preferred,
                        recentDetectedIdentifiers: recent,
                        supportedLocales: knownLocales,
                        onDeviceCheck: { _ in true }
                    )
                } else {
                    let loadedOptions = await withCheckedContinuation { continuation in
                        DispatchQueue.global(qos: .userInitiated).async {
                            continuation.resume(returning: optionsProvider())
                        }
                    }
                    try Task.checkCancellation()
                    guard let self, self.dictationGeneration == generation else { return }
                    self.cachedVoiceLanguages = loadedOptions
                    automaticCandidates = ZDRVoiceLanguageCatalog.automaticCandidateLocales(
                        preferredLanguages: preferred,
                        recentDetectedIdentifiers: recent,
                        supportedLocales: Set(loadedOptions.map(\.locale)),
                        onDeviceCheck: { _ in true }
                    )
                }

                let stream = engine.startDictation(
                    locale: locale,
                    automaticLanguageCandidates: automaticCandidates
                )
                for try await event in stream {
                    try Task.checkCancellation()
                    guard let self, self.dictationGeneration == generation else { return }
                    switch event {
                    case .started:
                        if !self.isStoppingDictation {
                            self.isDictating = true
                        }
                    case .audioLevel(let level):
                        if !self.isStoppingDictation {
                            self.dictationAudioLevel = min(max(level, 0.0), 1.0)
                        }
                    case .partialTranscript(let partial):
                        self.composerDraft = self.voiceTranscriptAccumulator.applyPartial(partial)
                    case .finalTranscript(let finalText):
                        self.composerDraft = self.voiceTranscriptAccumulator.applyFinal(finalText)
                    case .detectedLocale(let detected):
                        if self.voiceLanguageSelection == .automatic {
                            self.detectedVoiceLocale = detected
                            self.recordRecentDetectedVoiceLocale(detected)
                        }
                    case .revisedSegment(let revised):
                        self.composerDraft = self.voiceTranscriptAccumulator.replaceCurrentUtterance(revised)
                    case .stopped:
                        self.composerDraft = self.voiceTranscriptAccumulator.commitCurrentSegment()
                        self.stopDictationTimer()
                        self.isDictating = false
                        self.isStoppingDictation = false
                        self.dictationAudioLevel = 0.0
                    }
                }
                if let self, self.dictationGeneration == generation {
                    self.composerDraft = self.voiceTranscriptAccumulator.commitCurrentSegment()
                    self.stopDictationTimer()
                    self.isDictating = false
                    self.isStoppingDictation = false
                    self.dictationAudioLevel = 0.0
                }
            } catch is CancellationError {
                if let self, self.dictationGeneration == generation {
                    self.stopDictationTimer()
                    self.isDictating = false
                    self.isStoppingDictation = false
                    self.dictationAudioLevel = 0.0
                }
            } catch {
                guard let self, self.dictationGeneration == generation else { return }
                let mapped = ZDRVoiceDictationHelpers.mapRecognitionError(error)
                self.composerDraft = self.voiceTranscriptAccumulator.commitCurrentSegment()
                self.stopDictationTimer()
                self.isDictating = false
                self.isDictationPaused = false
                self.isStoppingDictation = false
                self.dictationAudioLevel = 0.0
                if mapped != .cancelled {
                    self.dictationError = mapped.localizedDescription
                    self.dictationErrorRequiresSettings = mapped.requiresSettingsPermission
                    self.recordTelemetryError(
                        category: .tool,
                        errorCode: "tool.voice_dictation_error",
                        summary: mapped.localizedDescription,
                        context: [
                            "requires_settings": .bool(mapped.requiresSettingsPermission),
                            "reason": .string(mapped.telemetryReason),
                            "expected": .bool(mapped.isExpectedUserCondition)
                        ]
                    )
                }
            }
        }
    }

    /// Pauses active microphone capture while preserving all transcribed segments in `composerDraft`.
    public func pauseVoiceDictation() {
        guard isDictating else { return }
        composerDraft = voiceTranscriptAccumulator.commitCurrentSegment()
        dictationGeneration &+= 1
        dictationTask?.cancel()
        dictationTask = nil
        dictationStopTask?.cancel()
        dictationStopTask = nil
        stopDictationTimer()
        isDictating = false
        isDictationPaused = true
        isStoppingDictation = false
        dictationAudioLevel = 0.0

        let engine = voiceDictationEngine
        Task.detached(priority: .utility) {
            await engine.stopDictation()
        }
    }

    /// Resumes dictation after a pause, appending new speech cleanly after the preserved draft.
    public func resumeVoiceDictation() {
        guard !isDictating else { return }
        if isDictationPaused {
            if composerDraft != voiceTranscriptAccumulator.composedText {
                voiceTranscriptAccumulator = ZDRVoiceTranscriptAccumulator(baseDraft: composerDraft)
            }
            startVoiceDictation(preservingAccumulator: true)
        } else {
            startVoiceDictation(preservingAccumulator: false)
        }
    }

    /// Gracefully stops active on-device voice dictation, flushing trailing speech cleanly
    /// and preserving `composerDraft` with zero audio retention.
    public func stopVoiceDictation() {
        let wasCapturing = isDictating || dictationTask != nil || isStoppingDictation
        let wasPaused = isDictationPaused
        guard wasCapturing || wasPaused else { return }

        stopDictationTimer()
        isDictating = false
        isDictationPaused = false
        dictationAudioLevel = 0.0
        dictationBaseDraft = ""

        guard wasCapturing else {
            composerDraft = voiceTranscriptAccumulator.commitCurrentSegment()
            return
        }

        if isStoppingDictation, dictationStopTask != nil {
            return
        }

        let generation = dictationGeneration
        isStoppingDictation = true
        let engine = voiceDictationEngine
        let activeStreamTask = dictationTask
        dictationStopTask?.cancel()
        dictationStopTask = Task { [weak self] in
            await self?.drainStopVoiceDictation(
                generation: generation,
                engine: engine,
                activeStreamTask: activeStreamTask
            )
        }
    }

    /// Stops dictation if active or paused and awaits completion of any trailing speech flush.
    public func stopVoiceDictationAndFlush() async {
        if isDictating || isDictationPaused || isStoppingDictation || dictationTask != nil {
            stopVoiceDictation()
            await dictationStopTask?.value
        }
    }

    private func drainStopVoiceDictation(
        generation: UInt64,
        engine: any ZDRVoiceDictationEngine,
        activeStreamTask: Task<Void, Never>?
    ) async {
        await engine.stopDictation()
        guard dictationGeneration == generation else { return }
        // Drain all already-yielded trailing events (`.detectedLocale`, `.revisedSegment`,
        // `.finalTranscript`, `.stopped`) on MainActor before cancelling any stream that
        // did not close automatically on `stopDictation()`. Under normal conditions this
        // exits on the first iteration once `.stopped` arrives; under heavy MainActor load
        // it waits up to ~1.5s before forcibly cancelling so trailing punctuation is never lost.
        for attempt in 0..<158 {
            if !isStoppingDictation || dictationGeneration != generation {
                break
            }
            if attempt < 8 {
                await Task.yield()
            } else {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        guard dictationGeneration == generation else { return }
        composerDraft = voiceTranscriptAccumulator.commitCurrentSegment()
        isStoppingDictation = false
        activeStreamTask?.cancel()
        if dictationTask == activeStreamTask {
            dictationTask = nil
        }
    }

    /// Immediately cancels active voice dictation, discards dictated segments, and restores `dictationBaseDraft`.
    public func cancelVoiceDictation() {
        let wasActive = isDictating || isDictationPaused || isStoppingDictation || dictationTask != nil || dictationStopTask != nil
        let shouldRestoreBase = isDictating || isDictationPaused || isStoppingDictation
        dictationGeneration &+= 1
        dictationTask?.cancel()
        dictationTask = nil
        dictationStopTask?.cancel()
        dictationStopTask = nil
        stopDictationTimer()
        isDictating = false
        isDictationPaused = false
        isStoppingDictation = false
        dictationAudioLevel = 0.0
        dictationElapsedSeconds = 0
        if shouldRestoreBase {
            composerDraft = voiceTranscriptAccumulator.discardAndRestoreBase()
        } else {
            _ = voiceTranscriptAccumulator.discardAndRestoreBase()
        }
        dictationBaseDraft = ""
        guard wasActive else { return }
        let engine = voiceDictationEngine
        Task.detached(priority: .utility) {
            await engine.cancelDictation()
        }
    }

    /// Commits and flushes all dictated text, stops dictation, and sends the composer draft.
    public func sendDictatedDraft() async {
        await stopVoiceDictationAndFlush()
        await sendDraft()
    }

    private func recordRecentDetectedVoiceLocale(_ locale: Locale) {
        let canonical = ZDRVoiceLanguageCatalog.canonicalBCP47(locale.identifier)
        guard !canonical.isEmpty else { return }
        let lower = canonical.lowercased()
        var updated = recentDetectedVoiceLocales.filter { $0.lowercased() != lower }
        updated.insert(canonical, at: 0)
        if updated.count > 8 {
            updated = Array(updated.prefix(8))
        }
        recentDetectedVoiceLocales = updated
        if !suppressPreferencePersistence {
            userDefaults.set(updated, forKey: PrefKey.recentVoiceLocales)
        }
    }

    private func startDictationTimer(generation: UInt64) {
        stopDictationTimer()
        dictationTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled,
                      let self,
                      self.dictationGeneration == generation,
                      self.isDictating,
                      !self.isDictationPaused else {
                    return
                }
                self.dictationElapsedSeconds += 1
            }
        }
    }

    private func stopDictationTimer() {
        dictationTimerTask?.cancel()
        dictationTimerTask = nil
    }

    internal func waitForDictationIdleForTesting() async {
        await dictationStopTask?.value
        await dictationTask?.value
    }

    public func sendPrompt(
        _ prompt: String,
        attachments: [String] = [],
        attachmentContents: [String: String] = [:],
        photos: [AttachedPhotoItem] = []
    ) async {
        guard !isGenerating else { return }
        if isAppUpdateRequired {
            bannerError = CanvasBannerError(
                kind: .general,
                message: "Update ZDR.sh to continue sending messages.",
                retryable: false
            )
            return
        }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !photos.isEmpty || !attachments.isEmpty else { return }
        let effectivePrompt = synthesizePrompt(
            trimmedPrompt: trimmed,
            attachments: attachments,
            photos: photos
        )
        bannerError = nil

        if let imageCommand = Self.parseImageSlashCommand(effectivePrompt) {
            guard !imageCommand.isEmpty else {
                bannerError = CanvasBannerError(
                    kind: .general,
                    message: ZDRImageGenerationError.emptyPrompt.localizedDescription,
                    retryable: false
                )
                return
            }
            await generateImage(prompt: imageCommand, style: selectedImageStyle)
            return
        }

        switch activeTarget {
        case .zdrCloud:
            await sendCloudPrompt(
                effectivePrompt,
                attachments: attachments,
                attachmentContents: attachmentContents,
                photos: photos,
                appendUserMessage: true
            )
        case .cloudSandbox(let sandboxID, let sandboxName):
            await sendCloudSandboxPrompt(
                sandboxID: sandboxID,
                sandboxName: sandboxName,
                prompt: effectivePrompt,
                attachments: attachments,
                attachmentContents: attachmentContents,
                photos: photos,
                appendUserMessage: true
            )
        case .pairedHarness, .loopback:
            await sendHarnessPrompt(
                effectivePrompt,
                attachments: attachments,
                attachmentContents: attachmentContents,
                photos: photos,
                appendUserMessage: true
            )
        }
    }

    /// Generates a zero-retention picture via ZDR.sh Cloud in the active conversation and saves to the local vault.
    public func generateImage(prompt: String, style: ZDRImageStyle? = nil) async {
        guard !isGenerating else { return }
        if isAppUpdateRequired {
            bannerError = CanvasBannerError(
                kind: .general,
                message: "Update ZDR.sh to continue generating pictures.",
                retryable: false
            )
            return
        }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            bannerError = CanvasBannerError(
                kind: .general,
                message: ZDRImageGenerationError.emptyPrompt.localizedDescription,
                retryable: false
            )
            return
        }

        if customImageGenerator == nil, !isCloudSignedIn {
            bannerError = CanvasBannerError(
                kind: .unauthorized,
                message: ZDRImageGenerationError.signInRequired.localizedDescription,
                retryable: false
            )
            return
        }

        let resolvedStyle = style ?? selectedImageStyle
        bannerError = nil

        let userMsg = ChatMessage(
            role: .user,
            text: trimmed,
            zdrVerified: true
        )
        messages.append(userMsg)
        saveCurrentSessionSnapshot(firstPromptHint: trimmed, pruneEmptyAssistantPlaceholders: false)

        let imageItem = GeneratedImageItem(
            prompt: trimmed,
            style: resolvedStyle,
            pngData: nil,
            isGenerating: true,
            errorMessage: nil,
            createdAt: Date()
        )
        let resolvedModels = resolveCloudImageModels()
        let assistantMsg = ChatMessage(
            role: .assistant,
            text: "",
            generatedImages: [imageItem],
            modelID: customImageGenerator == nil ? (resolvedModels.imageModelID ?? resolvedModels.chatModelID) : nil,
            isStreaming: true,
            zdrVerified: true
        )
        messages.append(assistantMsg)

        runImageGenerationTask(
            messageID: assistantMsg.id,
            imageID: imageItem.id,
            prompt: trimmed,
            style: resolvedStyle
        )
    }

    /// Regenerates an existing generated picture in place without duplicating the user message.
    public func regenerateImage(messageID: String, imageID: String) async {
        if isGenerating {
            cancelActiveGeneration()
        }
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }),
              let iIdx = messages[mIdx].generatedImages.firstIndex(where: { $0.id == imageID }) else {
            return
        }

        if customImageGenerator == nil, !isCloudSignedIn {
            let signInMsg = ZDRImageGenerationError.signInRequired.localizedDescription
            bannerError = CanvasBannerError(
                kind: .unauthorized,
                message: signInMsg,
                retryable: false
            )
            messages[mIdx].generatedImages[iIdx].isGenerating = false
            messages[mIdx].generatedImages[iIdx].errorMessage = signInMsg
            messages[mIdx].isStreaming = false
            saveCurrentSessionSnapshot()
            return
        }

        let prompt = messages[mIdx].generatedImages[iIdx].prompt
        let style = messages[mIdx].generatedImages[iIdx].style
        bannerError = nil

        messages[mIdx].generatedImages[iIdx].pngData = nil
        messages[mIdx].generatedImages[iIdx].isGenerating = true
        messages[mIdx].generatedImages[iIdx].errorMessage = nil
        messages[mIdx].generatedImages[iIdx].generationDurationSeconds = nil
        messages[mIdx].generatedImages[iIdx].createdAt = Date()
        messages[mIdx].isStreaming = true

        runImageGenerationTask(
            messageID: messageID,
            imageID: imageID,
            prompt: prompt,
            style: style
        )
    }

    internal func resolveCloudImageModels() -> (chatModelID: String, imageModelID: String?) {
        let imageModelID: String?
        if let active = activeModelInfo, active.supportsImageOutput {
            imageModelID = active.id
        } else if let dedicated = models.first(where: { $0.supportsImageOutput }) {
            imageModelID = dedicated.id
        } else {
            imageModelID = nil
        }

        let isTextCapable: (ZdrModelInfo) -> Bool = { model in
            !model.isEmbedding && (
                !model.supportsImageOutput
                    || model.outputModalities.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "text" }
            )
        }

        let chatModelID: String
        if let active = activeModelInfo, isTextCapable(active) {
            chatModelID = active.id
        } else if let fallbackText = models.first(where: isTextCapable) {
            chatModelID = fallbackText.id
        } else {
            chatModelID = ZDRModelCatalog.defaultModelID
        }

        return (chatModelID: chatModelID, imageModelID: imageModelID)
    }

    private func runImageGenerationTask(
        messageID: String,
        imageID: String,
        prompt: String,
        style: ZDRImageStyle
    ) {
        resetStreamingFlushBuffers()
        activeStreamGeneration &+= 1
        let streamGeneration = activeStreamGeneration
        let targetSessionID = activeSessionID
        streamingMessageID = messageID
        isGenerating = true
        activeStatusVerb = "Creating image"
        startThinkingTimer()
        let startedAt = ContinuousClock.now

        let generator: any ZDRImageGenerating
        if let customImageGenerator {
            generator = customImageGenerator
        } else {
            let selection = resolveCloudImageModels()
            generator = ZDRCloudImageGenerator(
                transport: cloudTransport,
                modelSelectionProvider: { selection },
                svgRasterizer: svgRasterizer
            )
        }

        streamingTask?.cancel()
        streamingTask = Task { [weak self] in
            guard let self else { return }
            do {
                let pngData = try await generator.generatePNG(prompt: prompt, style: style)
                try Task.checkCancellation()
                guard self.activeSessionID == targetSessionID,
                      self.activeStreamGeneration == streamGeneration else {
                    return
                }
                let elapsed = ContinuousClock.now - startedAt
                let elapsedSeconds = max(Int(elapsed.components.seconds), 1)
                if let mIdx = self.messages.firstIndex(where: { $0.id == messageID }),
                   let iIdx = self.messages[mIdx].generatedImages.firstIndex(where: { $0.id == imageID }) {
                    self.messages[mIdx].generatedImages[iIdx].pngData = pngData
                    self.messages[mIdx].generatedImages[iIdx].isGenerating = false
                    self.messages[mIdx].generatedImages[iIdx].errorMessage = nil
                    self.messages[mIdx].generatedImages[iIdx].generationDurationSeconds = elapsedSeconds
                    self.messages[mIdx].isStreaming = false
                }
                self.stopThinkingTimer()
                self.activeStatusVerb = nil
                self.streamingMessageID = nil
                self.saveCurrentSessionSnapshot(
                    firstPromptHint: nil,
                    pruneEmptyAssistantPlaceholders: true,
                    persistInBackground: false
                )
                await self.persistCurrentSessionIfPermitted()
                self.isGenerating = false
                self.notifyIfEligible(
                    .imageCompleted(sessionID: targetSessionID, dedupKey: "image-\(imageID)"),
                    requireBackground: true
                )
            } catch is CancellationError {
                guard self.activeSessionID == targetSessionID,
                      self.activeStreamGeneration == streamGeneration else {
                    return
                }
                if let mIdx = self.messages.firstIndex(where: { $0.id == messageID }),
                   let iIdx = self.messages[mIdx].generatedImages.firstIndex(where: { $0.id == imageID }) {
                    self.messages[mIdx].generatedImages[iIdx].isGenerating = false
                    if self.messages[mIdx].generatedImages[iIdx].pngData == nil {
                        self.messages[mIdx].generatedImages[iIdx].errorMessage = ZDRImageGenerationError.cancelled.localizedDescription
                    }
                    self.messages[mIdx].isStreaming = false
                }
                self.stopThinkingTimer()
                self.isGenerating = false
                self.activeStatusVerb = nil
                self.streamingMessageID = nil
                self.saveCurrentSessionSnapshot()
            } catch {
                guard self.activeSessionID == targetSessionID,
                      self.activeStreamGeneration == streamGeneration else {
                    return
                }
                let message: String
                if let genErr = error as? ZDRImageGenerationError {
                    message = genErr.localizedDescription
                    if genErr == .signInRequired {
                        self.bannerError = CanvasBannerError(
                            kind: .unauthorized,
                            message: message,
                            retryable: false
                        )
                    }
                } else if let transportErr = error as? ZDRTransportError {
                    message = transportErr.localizedDescription
                    self.handleTransportError(transportErr)
                } else {
                    let clean = SecretScanner.redact(error.localizedDescription).redacted
                    message = clean.isEmpty
                        ? ZDRImageGenerationError.creationFailed.localizedDescription
                        : clean
                }
                if (error as? ZDRImageGenerationError) != .cancelled {
                    self.recordTelemetryError(
                        category: .tool,
                        errorCode: "tool.image_generation_failed",
                        summary: "Image generation failed",
                        context: ["style": .string(style.rawValue)]
                    )
                }
                if let mIdx = self.messages.firstIndex(where: { $0.id == messageID }),
                   let iIdx = self.messages[mIdx].generatedImages.firstIndex(where: { $0.id == imageID }) {
                    self.messages[mIdx].generatedImages[iIdx].isGenerating = false
                    self.messages[mIdx].generatedImages[iIdx].errorMessage = message
                    self.messages[mIdx].isStreaming = false
                }
                self.stopThinkingTimer()
                self.isGenerating = false
                self.activeStatusVerb = nil
                self.streamingMessageID = nil
                self.saveCurrentSessionSnapshot()
            }
        }
    }

    private static func parseImageSlashCommand(_ trimmed: String) -> String? {
        let lower = trimmed.lowercased()
        if lower == "/image" {
            return ""
        }
        if lower.hasPrefix("/image ") || lower.hasPrefix("/image\n") || lower.hasPrefix("/image\t") {
            return String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    /// Regenerates an assistant reply in place without duplicating the preceding user message.
    public func regenerateAssistantMessage(id messageID: String? = nil) async {
        if isGenerating {
            cancelActiveGeneration()
        }

        let targetIdx: Int?
        if let messageID {
            targetIdx = messages.firstIndex(where: { $0.id == messageID && $0.role == .assistant })
        } else {
            targetIdx = messages.lastIndex(where: { $0.role == .assistant })
        }

        guard let targetIdx else {
            await retryLastTurn()
            return
        }

        guard let userIdx = messages[..<targetIdx].lastIndex(where: { $0.role == .user }) else {
            return
        }

        let userPrompt = messages[userIdx].text
        let userAttachments = messages[userIdx].attachments
        let userAttachmentTexts = messages[userIdx].attachmentTexts
        let userPhotos = messages[userIdx].attachedPhotos
        messages.removeSubrange(targetIdx...)
        bannerError = nil
        saveCurrentSessionSnapshot()

        switch activeTarget {
        case .zdrCloud:
            await sendCloudPrompt(
                userPrompt,
                attachments: userAttachments,
                attachmentContents: userAttachmentTexts,
                photos: userPhotos,
                appendUserMessage: false
            )
        case .cloudSandbox(let sandboxID, let sandboxName):
            await sendCloudSandboxPrompt(
                sandboxID: sandboxID,
                sandboxName: sandboxName,
                prompt: userPrompt,
                attachments: userAttachments,
                attachmentContents: userAttachmentTexts,
                photos: userPhotos,
                appendUserMessage: false
            )
        case .pairedHarness, .loopback:
            if let transport = activeHarnessTransport,
               let sessionID = activeHarnessSessionID {
                await sendHarnessRegenerateTurn(transport: transport, sessionID: sessionID)
            } else {
                await sendHarnessPrompt(
                    userPrompt,
                    attachments: userAttachments,
                    attachmentContents: userAttachmentTexts,
                    photos: userPhotos,
                    appendUserMessage: false
                )
            }
        }
    }

    /// Retries the latest turn cleanly (re-streaming without duplicating user bubbles if the last
    /// turn failed before an assistant reply, or regenerating if an assistant reply already exists).
    public func retryLastTurn() async {
        if isGenerating {
            cancelActiveGeneration()
        }
        bannerError = nil

        guard let lastNonNoticeIdx = messages.lastIndex(where: { $0.role != .notice }) else {
            return
        }
        let lastNonNotice = messages[lastNonNoticeIdx]
        switch lastNonNotice.role {
        case .assistant:
            await regenerateAssistantMessage(id: lastNonNotice.id)

        case .user:
            if lastNonNoticeIdx + 1 < messages.count {
                messages.removeSubrange((lastNonNoticeIdx + 1)...)
            }
            saveCurrentSessionSnapshot()
            switch activeTarget {
            case .zdrCloud:
                await sendCloudPrompt(
                    lastNonNotice.text,
                    attachments: lastNonNotice.attachments,
                    attachmentContents: lastNonNotice.attachmentTexts,
                    photos: lastNonNotice.attachedPhotos,
                    appendUserMessage: false
                )
            case .cloudSandbox(let sandboxID, let sandboxName):
                await sendCloudSandboxPrompt(
                    sandboxID: sandboxID,
                    sandboxName: sandboxName,
                    prompt: lastNonNotice.text,
                    attachments: lastNonNotice.attachments,
                    attachmentContents: lastNonNotice.attachmentTexts,
                    photos: lastNonNotice.attachedPhotos,
                    appendUserMessage: false
                )
            case .pairedHarness, .loopback:
                await sendHarnessPrompt(
                    lastNonNotice.text,
                    attachments: lastNonNotice.attachments,
                    attachmentContents: lastNonNotice.attachmentTexts,
                    photos: lastNonNotice.attachedPhotos,
                    appendUserMessage: false
                )
            }

        case .notice:
            break
        }
    }

    public func cancelActiveGeneration() {
        resolvePendingSandboxApprovalIfNeeded(approved: false)
        commitStreamingDraftToMessages()
        activeStreamGeneration &+= 1
        streamingTask?.cancel()
        streamingTask = nil
        stopThinkingTimer()
        let wasGenerating = isGenerating || streamingMessageID != nil
        streamingDraft.reset()
        isGenerating = false
        activeStatusVerb = nil

        if let msgID = streamingMessageID,
           let idx = messageIndexFastPath(id: msgID) {
            messages[idx].isStreaming = false
            for iIdx in messages[idx].generatedImages.indices {
                if messages[idx].generatedImages[iIdx].isGenerating {
                    messages[idx].generatedImages[iIdx].isGenerating = false
                    if messages[idx].generatedImages[iIdx].pngData == nil,
                       messages[idx].generatedImages[iIdx].errorMessage == nil {
                        messages[idx].generatedImages[iIdx].errorMessage = ZDRImageGenerationError.cancelled.localizedDescription
                    }
                }
            }
            if Self.isEmptyGhostAssistantMessage(messages[idx]) {
                messages.remove(at: idx)
            } else {
                if messages[idx].reasoning != nil, messages[idx].reasoningDurationSeconds == nil {
                    messages[idx].reasoningDurationSeconds = max(thinkingElapsedSeconds, 1)
                }
                applyFinalResponseTelemetry(to: idx)
            }
        }
        streamingMessageID = nil
        streamStartedAt = nil
        streamingReportedOutputTokens = nil

        if wasGenerating {
            saveCurrentSessionSnapshot()
        }

        if let transport = activeHarnessTransport,
           let sessionID = activeHarnessSessionID {
            Task {
                _ = try? await transport.send(
                    .cancelTurn(sessionID: sessionID),
                    requestID: ZDRBrandedID.makeRequestID()
                )
            }
        }
    }

    public func setExecutionMode(_ mode: ExecutionMode) async {
        inFlightWorkbenchRefresh?.task.cancel()
        inFlightWorkbenchRefresh = nil
        executionMode = mode
        guard let transport = activeHarnessTransport,
              let sessionID = activeHarnessSessionID else { return }
        do {
            let reply = try await transport.send(
                .setExecutionMode(sessionID: sessionID, mode: mode),
                requestID: ZDRBrandedID.makeRequestID()
            )
            handleServerEvent(reply)
        } catch {
            handleTransportError(error)
        }
    }

    public func setPermissionMode(_ mode: PermissionMode) async {
        // C5: Disallow escalating a paired remote harness to auto-review remotely.
        if mode == .autoReview, case .pairedHarness = activeTarget {
            bannerError = CanvasBannerError(
                kind: .general,
                message: "Auto review cannot be enabled remotely. Choose Read only or Workspace write.",
                retryable: false
            )
            return
        }
        inFlightWorkbenchRefresh?.task.cancel()
        inFlightWorkbenchRefresh = nil
        permissionMode = mode
        guard let transport = activeHarnessTransport,
              let sessionID = activeHarnessSessionID else { return }
        do {
            let reply = try await transport.send(
                .setPermissionMode(sessionID: sessionID, mode: mode),
                requestID: ZDRBrandedID.makeRequestID()
            )
            handleServerEvent(reply)
        } catch {
            handleTransportError(error)
        }
    }

    public func selectModel(_ modelID: String) async {
        inFlightWorkbenchRefresh?.task.cancel()
        inFlightWorkbenchRefresh = nil
        selectedModelID = modelID
        guard let transport = activeHarnessTransport,
              let sessionID = activeHarnessSessionID else { return }
        do {
            let reply = try await transport.send(
                .setModel(sessionID: sessionID, model: modelID, effort: reasoningEffort),
                requestID: ZDRBrandedID.makeRequestID()
            )
            handleServerEvent(reply)
        } catch {
            handleTransportError(error)
        }
    }

    /// Switches model on the active target (ZDR Cloud, Cloud Sandbox, or Paired Harness)
    /// without disconnecting the active computer or sandbox.
    public func selectModelForActiveTarget(_ modelID: String) async {
        inFlightWorkbenchRefresh?.task.cancel()
        inFlightWorkbenchRefresh = nil
        selectedModelID = modelID
        if let idx = sessions.firstIndex(where: { $0.id == activeSessionID }) {
            sessions[idx].modelID = modelID
            await persistCurrentSessionIfPermitted()
        }
        guard activeTarget.isHarness,
              let transport = activeHarnessTransport,
              let sessionID = activeHarnessSessionID else {
            return
        }
        do {
            let reply = try await transport.send(
                .setModel(sessionID: sessionID, model: modelID, effort: reasoningEffort),
                requestID: ZDRBrandedID.makeRequestID()
            )
            handleServerEvent(reply)
        } catch {
            handleTransportError(error)
        }
    }

    /// Selects a ZDR Cloud model in one tap, switching target to `.zdrCloud` if currently on a harness.
    public func selectCloudModel(_ modelID: String) async {
        if activeTarget != .zdrCloud {
            await selectTarget(.zdrCloud)
        }
        selectedModelID = modelID
        if let idx = sessions.firstIndex(where: { $0.id == activeSessionID }) {
            sessions[idx].modelID = modelID
            await persistCurrentSessionIfPermitted()
        }
    }

    // MARK: - Remote Agent Plan, Checkpoints, Workspace Files & Remote Sessions

    public func reviewActivePlan(
        decision: PlanReviewDecision,
        feedback: String? = nil
    ) async {
        let trimmedFeedback = feedback?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveFeedback = (trimmedFeedback?.isEmpty == false) ? trimmedFeedback : nil

        if let transport = activeHarnessTransport,
           let sessionID = activeHarnessSessionID {
            do {
                let reply = try await transport.send(
                    .reviewPlan(
                        sessionID: sessionID,
                        decision: decision,
                        feedback: effectiveFeedback
                    ),
                    requestID: ZDRBrandedID.makeRequestID()
                )
                handleServerEvent(reply)
            } catch {
                handleTransportError(error)
                return
            }
        }

        if let plan = activePlan {
            let approvedValue: Bool?
            switch decision {
            case .approveAndBuild:
                approvedValue = true
                executionMode = .build
            case .requestChanges:
                approvedValue = false
            case .keepPlanning:
                approvedValue = nil
            }
            activePlan = PlanDocument(
                title: plan.title,
                summary: plan.summary,
                steps: plan.steps,
                estimatedTokens: plan.estimatedTokens,
                estimatedCostEur: plan.estimatedCostEur,
                approved: approvedValue,
                reviewerFeedback: effectiveFeedback ?? plan.reviewerFeedback
            )
        }

        if activeHarnessTransport == nil,
           case .cloudSandbox = activeTarget,
           decision == .requestChanges,
           let effectiveFeedback,
           !effectiveFeedback.isEmpty,
           !isGenerating {
            await sendPrompt("Plan feedback: \(effectiveFeedback)")
        }
    }

    public func rewindToCheckpoint(id checkpointID: String) async {
        guard let transport = activeHarnessTransport,
              let sessionID = activeHarnessSessionID else { return }
        do {
            let reply = try await transport.send(
                .rewindCheckpoint(sessionID: sessionID, checkpointID: checkpointID),
                requestID: ZDRBrandedID.makeRequestID()
            )
            handleServerEvent(reply)
            try? await refreshWorkbenchState(sessionID: sessionID)
        } catch {
            handleTransportError(error)
        }
    }

    public func requestWorkspaceFiles(query: String? = nil) async {
        let trimmedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveQuery = (trimmedQuery?.isEmpty == false) ? trimmedQuery : nil

        if case .cloudSandbox(let sandboxID, let sandboxName) = activeTarget {
            guard isCloudSignedIn else { return }
            let boxIdentifier = sandboxID.isEmpty ? sandboxName : sandboxID
            var cached = sandboxWorkspaceFilesCache[sandboxID]
            if cached == nil {
                do {
                    let findCmd = "find /workspace -maxdepth 4 -type f -not -path '*/.git/*' -not -path '*/node_modules/*' -not -path '*/.build/*' 2>/dev/null | head -n 400"
                    let res = try await cloudTransport.execCloudSandboxCommand(
                        identifier: boxIdentifier,
                        command: findCmd,
                        cwd: "/workspace",
                        timeoutSeconds: 15
                    )
                    let parsed: [WorkspaceFileEntry] = res.stdout
                        .split(whereSeparator: \.isNewline)
                        .compactMap { rawLine in
                            var path = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !path.isEmpty else { return nil }
                            if path.hasPrefix("/workspace/") {
                                path = String(path.dropFirst("/workspace/".count))
                            } else if path.hasPrefix("./") {
                                path = String(path.dropFirst(2))
                            }
                            return WorkspaceFileEntry(path: path, isDirectory: false)
                        }
                    sandboxWorkspaceFilesCache[sandboxID] = parsed
                    cached = parsed
                } catch {
                    return
                }
            }
            guard let allEntries = cached else { return }
            if let q = effectiveQuery?.lowercased() {
                workspaceFiles = allEntries.filter {
                    $0.path.lowercased().contains(q) || $0.name.lowercased().contains(q)
                }
            } else {
                workspaceFiles = allEntries
            }
            return
        }

        guard let transport = activeHarnessTransport,
              let sessionID = activeHarnessSessionID else { return }
        do {
            let reply = try await transport.send(
                .listWorkspaceFiles(sessionID: sessionID, query: effectiveQuery),
                requestID: ZDRBrandedID.makeRequestID()
            )
            handleServerEvent(reply)
        } catch {
            handleTransportError(error)
        }
    }

    public func invalidateCloudSandboxWorkspaceFilesCache(for sandboxID: String? = nil) {
        if let sandboxID {
            sandboxWorkspaceFilesCache.removeValue(forKey: sandboxID)
        } else {
            sandboxWorkspaceFilesCache.removeAll()
        }
    }

    public func openRemoteSession(_ summary: SessionSummaryView) async {
        cancelVoiceDictation()
        flushStreamingBuffersNow()
        if isGenerating || streamingMessageID != nil {
            cancelActiveGeneration()
        } else {
            saveCurrentSessionSnapshot()
        }
        activeStreamGeneration &+= 1

        activeHarnessSessionID = summary.id
        activeSessionID = summary.id
        selectedModelID = summary.model
        reasoningEffort = summary.effort
        executionMode = summary.executionMode
        permissionMode = summary.permissionMode
        activeWorkspaceCwd = summary.cwd
        editingUserMessageID = nil
        setComposerDraftSilently(draftsBySessionID[summary.id] ?? "")
        pendingAttachments = []
        pendingAttachmentContents = [:]
        pendingPhotos = []
        bannerError = nil
        if activeSheet == .sessionDrawer {
            activeSheet = nil
        }

        guard let transport = activeHarnessTransport else { return }
        do {
            let reply = try await transport.send(
                .resumeSession(sessionID: summary.id),
                requestID: ZDRBrandedID.makeRequestID()
            )
            handleServerEvent(reply)
            try? await refreshWorkbenchState(sessionID: summary.id)
        } catch {
            handleTransportError(error)
        }
    }

    public func renameRemoteSession(id sessionID: String, title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let bounded = String(trimmed.prefix(80))

        if let transport = activeHarnessTransport {
            do {
                let reply = try await transport.send(
                    .renameSession(sessionID: sessionID, title: bounded),
                    requestID: ZDRBrandedID.makeRequestID()
                )
                handleServerEvent(reply)
            } catch {
                handleTransportError(error)
                return
            }
        }

        updateRemoteSessionTitle(id: sessionID, title: bounded)
        await renameSession(id: sessionID, title: bounded)
    }

    public func deleteRemoteSession(id sessionID: String) async {
        if let transport = activeHarnessTransport {
            do {
                let reply = try await transport.send(
                    .deleteSession(sessionID: sessionID),
                    requestID: ZDRBrandedID.makeRequestID()
                )
                handleServerEvent(reply)
            } catch {
                handleTransportError(error)
                return
            }
        }

        remoteSessions.removeAll(where: { $0.id == sessionID })
        if activeHarnessSessionID == sessionID {
            activeHarnessSessionID = nil
            startNewSession()
        }
    }

    // MARK: - Cloud Sandboxes Management

    public func openCloudSandboxDetail(boxID: String) {
        cloudSandboxOperationError = nil
        activeSheet = .cloudSandboxDetail(boxID: boxID)
    }

    public func openCreateCloudSandbox() {
        cloudSandboxOperationError = nil
        activeSheet = .createCloudSandbox
    }

    public func cloudSandbox(forIdentifier identifier: String) -> CloudSandboxSummary? {
        cloudSandboxes.first(where: { $0.id == identifier || $0.name == identifier })
    }

    private func spliceCloudSandbox(_ updated: CloudSandboxSummary) {
        if let idx = cloudSandboxes.firstIndex(where: { $0.id == updated.id || $0.name == updated.name }) {
            let existing = cloudSandboxes[idx]
            // Preserve richer existing metadata if a legacy stub returned minimal fields.
            let merged: CloudSandboxSummary
            if updated.image == nil && updated.size == nil && updated.vcpus == nil && existing.image != nil {
                merged = existing.withOptimisticState(updated.state)
            } else {
                merged = updated
            }
            cloudSandboxes[idx] = merged
        } else {
            cloudSandboxes.insert(updated, at: 0)
        }

        // Bug #10 fix: keep activeTarget & session targetName in sync after renames.
        if case .cloudSandbox(let activeID, let activeName) = activeTarget,
           (activeID == updated.id || activeName == updated.name),
           activeName != updated.name {
            activeTarget = .cloudSandbox(id: updated.id, name: updated.name)
        }
        for idx in sessions.indices where !sessions[idx].targetIsHarness && sessions[idx].harnessID == updated.id {
            if sessions[idx].targetName != updated.name {
                sessions[idx].targetName = updated.name
            }
        }
    }

    public func refreshCloudSandboxes() async {
        guard isCloudSignedIn else {
            cloudBetaStatus = nil
            cloudBetaEnabled = false
            cloudSandboxes = []
            cloudSandboxImages = []
            cloudSandboxSnapshots = []
            cloudSandboxGallerySnapshots = []
            return
        }
        let authGen = cloudAuthGeneration
        isLoadingCloudSandboxes = true
        defer { isLoadingCloudSandboxes = false }
        do {
            let beta = try await cloudTransport.fetchBetaStatus()
            guard cloudAuthGeneration == authGen, isCloudSignedIn else { return }
            cloudBetaStatus = beta
            cloudBetaEnabled = beta.isSandboxesAvailable
            if beta.isSandboxesAvailable {
                let list = try await cloudTransport.listCloudSandboxes()
                guard cloudAuthGeneration == authGen, isCloudSignedIn else { return }
                cloudSandboxes = list
                if case .cloudSandbox(let activeID, let activeName) = activeTarget,
                   let match = list.first(where: { $0.id == activeID }),
                   match.name != activeName {
                    activeTarget = .cloudSandbox(id: match.id, name: match.name)
                }
            } else {
                cloudSandboxes = []
            }
        } catch {
            guard cloudAuthGeneration == authGen else { return }
            // Preserve non-fatal behavior when beta routes are unavailable.
            if case ZDRTransportError.unauthorized = error {
                handleTransportError(error)
            }
        }
    }

    @discardableResult
    public func refreshCloudSandbox(identifier: String) async -> CloudSandboxSummary? {
        guard isCloudSignedIn else { return nil }
        do {
            let box = try await cloudTransport.getCloudSandbox(identifier: identifier)
            spliceCloudSandbox(box)
            return box
        } catch {
            handleTransportError(error)
            return nil
        }
    }

    public func loadCloudSandboxImages() async {
        guard isCloudSignedIn else { return }
        do {
            cloudSandboxImages = try await cloudTransport.listCloudSandboxImages()
        } catch {
            cloudSandboxOperationError = error.localizedDescription
        }
    }

    public func loadCloudSandboxSnapshots() async {
        guard isCloudSignedIn else { return }
        do {
            let list = try await cloudTransport.listCloudSandboxSnapshots()
            cloudSandboxSnapshots = list.snapshots
            cloudSandboxGallerySnapshots = list.gallery
        } catch {
            cloudSandboxOperationError = error.localizedDescription
        }
    }

    @discardableResult
    public func createCloudSandbox(
        _ request: CloudSandboxCreateRequest,
        selectAsActiveTarget: Bool = true
    ) async throws -> CloudSandboxSummary {
        isSubmittingCloudSandboxAction = true
        cloudSandboxOperationError = nil
        defer { isSubmittingCloudSandboxAction = false }
        do {
            let created = try await cloudTransport.createCloudSandbox(request)
            spliceCloudSandbox(created)
            if selectAsActiveTarget {
                await selectTarget(.cloudSandbox(id: created.id, name: created.name))
            }
            if activeSheet == .createCloudSandbox {
                activeSheet = nil
            }
            return created
        } catch {
            cloudSandboxOperationError = error.localizedDescription
            handleTransportError(error)
            throw error
        }
    }

    @discardableResult
    public func patchCloudSandbox(
        identifier: String,
        patch: CloudSandboxPatchRequest
    ) async throws -> CloudSandboxSummary {
        isSubmittingCloudSandboxAction = true
        cloudSandboxOperationError = nil
        defer { isSubmittingCloudSandboxAction = false }
        do {
            let updated = try await cloudTransport.patchCloudSandbox(identifier: identifier, patch: patch)
            spliceCloudSandbox(updated)
            return updated
        } catch {
            cloudSandboxOperationError = error.localizedDescription
            handleTransportError(error)
            throw error
        }
    }

    @discardableResult
    public func renameCloudSandbox(
        identifier: String,
        newName: String
    ) async throws -> CloudSandboxSummary {
        isSubmittingCloudSandboxAction = true
        cloudSandboxOperationError = nil
        defer { isSubmittingCloudSandboxAction = false }
        do {
            let updated = try await cloudTransport.renameCloudSandbox(identifier: identifier, newName: newName)
            spliceCloudSandbox(updated)
            return updated
        } catch {
            cloudSandboxOperationError = error.localizedDescription
            handleTransportError(error)
            throw error
        }
    }

    @discardableResult
    public func resizeCloudSandbox(
        identifier: String,
        size: CloudSandboxSize
    ) async throws -> CloudSandboxSummary {
        isSubmittingCloudSandboxAction = true
        cloudSandboxOperationError = nil
        let previous = cloudSandbox(forIdentifier: identifier)
        if let prev = previous {
            spliceCloudSandbox(prev.withOptimisticState("resizing"))
        }
        defer { isSubmittingCloudSandboxAction = false }
        do {
            let updated = try await cloudTransport.resizeCloudSandbox(identifier: identifier, size: size)
            spliceCloudSandbox(updated)
            return updated
        } catch {
            if let prev = previous {
                spliceCloudSandbox(prev)
            }
            cloudSandboxOperationError = error.localizedDescription
            handleTransportError(error)
            throw error
        }
    }

    @discardableResult
    public func forkCloudSandbox(
        identifier: String,
        count: Int? = nil,
        project: String? = nil
    ) async throws -> [CloudSandboxSummary] {
        isSubmittingCloudSandboxAction = true
        cloudSandboxOperationError = nil
        defer { isSubmittingCloudSandboxAction = false }
        do {
            let forked = try await cloudTransport.forkCloudSandbox(
                identifier: identifier,
                count: count,
                project: project
            )
            for box in forked.reversed() {
                spliceCloudSandbox(box)
            }
            return forked
        } catch {
            cloudSandboxOperationError = error.localizedDescription
            handleTransportError(error)
            throw error
        }
    }

    public func deleteCloudSandbox(identifier: String) async throws {
        isSubmittingCloudSandboxAction = true
        cloudSandboxOperationError = nil
        let existing = cloudSandbox(forIdentifier: identifier)
        if let existing {
            spliceCloudSandbox(existing.withOptimisticState("deleting"))
        }
        defer { isSubmittingCloudSandboxAction = false }
        do {
            try await cloudTransport.deleteCloudSandbox(identifier: identifier)
            let deletedID = existing?.id ?? identifier
            let deletedName = existing?.name ?? identifier
            cloudSandboxes.removeAll { $0.id == deletedID || $0.name == deletedName }
            sandboxWorkspaceFilesCache.removeValue(forKey: deletedID)
            activeSandboxEventSubscriptions[deletedID]?.cancel()
            activeSandboxEventSubscriptions.removeValue(forKey: deletedID)
            if case .cloudSandboxDetail(let detailID) = activeSheet,
               detailID == deletedID || detailID == deletedName {
                activeSheet = nil
            }
            if case .cloudSandbox(let activeID, let activeName) = activeTarget,
               activeID == deletedID || activeName == deletedName {
                await selectTarget(.zdrCloud)
            }
        } catch {
            if let existing {
                spliceCloudSandbox(existing)
            }
            cloudSandboxOperationError = error.localizedDescription
            handleTransportError(error)
            throw error
        }
    }

    public func performCloudSandboxLifecycle(
        identifier: String,
        action: CloudSandboxLifecycleAction
    ) async {
        let previous = cloudSandbox(forIdentifier: identifier)
        let resolvedIdentifier = previous?.id.isEmpty == false ? previous!.id : identifier
        if let prev = previous {
            spliceCloudSandbox(prev.withOptimisticState(action.optimisticState))
        }
        do {
            let updated = try await cloudTransport.performCloudSandboxAction(
                identifier: resolvedIdentifier,
                action: action
            )
            spliceCloudSandbox(updated)
        } catch {
            if let prev = previous {
                spliceCloudSandbox(prev)
            }
            handleTransportError(error)
        }
    }

    /// Backwards-compatible wrapper accepting `name:`.
    public func performCloudSandboxLifecycle(
        name: String,
        action: CloudSandboxLifecycleAction
    ) async {
        let previous = cloudSandbox(forIdentifier: name)
        if let prev = previous {
            spliceCloudSandbox(prev.withOptimisticState(action.optimisticState))
        }
        do {
            let updated = try await cloudTransport.performCloudSandboxAction(
                identifier: name,
                action: action
            )
            spliceCloudSandbox(updated)
        } catch {
            if let prev = previous {
                spliceCloudSandbox(prev)
            }
            handleTransportError(error)
        }
    }

    // MARK: - Cloud Sandbox Tools, Inspection, Snapshots, Ports, Egress & Events

    public func listCloudSandboxDirectory(
        identifier: String,
        directory: String = "/workspace"
    ) async throws -> [CloudSandboxFileEntry] {
        guard let resolvedDir = CloudSandboxValidator.resolveSandboxPath(directory, baseDirectory: "/workspace") else {
            throw ZDRTransportError.validationFailed(.invalidIdentifier("path"))
        }
        let quoted = CloudSandboxValidator.shellSingleQuote(resolvedDir)
        let result = try await cloudTransport.execCloudSandboxCommand(
            identifier: identifier,
            command: "ls -1Ap -- \(quoted)",
            cwd: "/workspace",
            timeoutSeconds: 20
        )
        guard result.exitCode == 0 else {
            let msg = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ZDRTransportError.commandRejected(
                code: "ls_failed",
                message: msg.isEmpty ? "Could not list files in \(resolvedDir)." : SecretScanner.redact(msg).redacted
            )
        }
        return CloudSandboxFileEntry.parseLsOutput(result.stdout, directory: resolvedDir)
    }

    public func readCloudSandboxFile(
        identifier: String,
        path: String,
        maxBytes: Int = 2 * 1024 * 1024
    ) async throws -> CloudSandboxFileReadResult {
        try await cloudTransport.readCloudSandboxFileResult(
            identifier: identifier,
            path: path,
            maxBytes: maxBytes
        )
    }

    public func writeCloudSandboxFile(
        identifier: String,
        path: String,
        content: String
    ) async throws {
        try await cloudTransport.writeCloudSandboxFile(
            identifier: identifier,
            path: path,
            content: content
        )
        if let box = cloudSandbox(forIdentifier: identifier) {
            sandboxWorkspaceFilesCache.removeValue(forKey: box.id)
        }
        sandboxWorkspaceFilesCache.removeValue(forKey: identifier)
    }

    public func streamCloudSandboxQuickCommand(
        identifier: String,
        command: String,
        cwd: String = "/workspace",
        timeoutSeconds: Int? = nil
    ) -> AsyncThrowingStream<CloudSandboxExecStreamEvent, Error> {
        cloudTransport.streamCloudSandboxCommand(
            identifier: identifier,
            command: command,
            cwd: cwd,
            timeoutSeconds: timeoutSeconds
        )
    }

    public func fetchCloudSandboxStats(identifier: String) async throws -> CloudSandboxStats {
        try await cloudTransport.fetchCloudSandboxStats(identifier: identifier)
    }

    public func fetchCloudSandboxLogs(identifier: String, tail: Int = 200) async throws -> CloudSandboxLogs {
        try await cloudTransport.fetchCloudSandboxLogs(identifier: identifier, tail: tail)
    }

    public func fetchCloudSandboxScreenshot(identifier: String) async throws -> Data {
        try await cloudTransport.fetchCloudSandboxScreenshot(identifier: identifier)
    }

    public func listCloudSandboxPorts(identifier: String) async throws -> [CloudSandboxPort] {
        try await cloudTransport.listCloudSandboxPorts(identifier: identifier)
    }

    @discardableResult
    public func setCloudSandboxPort(
        identifier: String,
        port: Int,
        access: CloudSandboxPort.Access
    ) async throws -> CloudSandboxPort {
        let updatedPort = try await cloudTransport.setCloudSandboxPort(
            identifier: identifier,
            port: port,
            access: access
        )
        if let idx = cloudSandboxes.firstIndex(where: { $0.id == identifier || $0.name == identifier }) {
            let box = cloudSandboxes[idx]
            var nextPorts = box.ports.filter { $0.port != updatedPort.port }
            nextPorts.append(updatedPort)
            nextPorts.sort { $0.port < $1.port }
            cloudSandboxes[idx] = Self.replacingPorts(on: box, ports: nextPorts)
        }
        return updatedPort
    }

    public func deleteCloudSandboxPort(identifier: String, port: Int) async throws {
        try await cloudTransport.deleteCloudSandboxPort(identifier: identifier, port: port)
        if let idx = cloudSandboxes.firstIndex(where: { $0.id == identifier || $0.name == identifier }) {
            let box = cloudSandboxes[idx]
            let nextPorts = box.ports.filter { $0.port != port }
            cloudSandboxes[idx] = Self.replacingPorts(on: box, ports: nextPorts)
        }
    }

    public func fetchCloudSandboxEgress(identifier: String) async throws -> CloudSandboxEgressPolicy {
        try await cloudTransport.fetchCloudSandboxEgress(identifier: identifier)
    }

    @discardableResult
    public func updateCloudSandboxEgress(
        identifier: String,
        policy: CloudSandboxEgressPolicy
    ) async throws -> CloudSandboxEgressPolicy {
        try await cloudTransport.updateCloudSandboxEgress(identifier: identifier, policy: policy)
    }

    @discardableResult
    public func createCloudSandboxSnapshot(
        identifier: String,
        name: String? = nil
    ) async throws -> CloudSandboxSnapshot {
        let snapshot = try await cloudTransport.createCloudSandboxSnapshot(identifier: identifier, name: name)
        cloudSandboxSnapshots.removeAll { $0.id == snapshot.id }
        cloudSandboxSnapshots.insert(snapshot, at: 0)
        return snapshot
    }

    @discardableResult
    public func renameCloudSandboxSnapshot(
        identifier: String,
        newName: String
    ) async throws -> CloudSandboxSnapshot {
        let updated = try await cloudTransport.renameCloudSandboxSnapshot(identifier: identifier, newName: newName)
        if let idx = cloudSandboxSnapshots.firstIndex(where: { $0.id == updated.id || $0.name == identifier }) {
            cloudSandboxSnapshots[idx] = updated
        }
        return updated
    }

    public func deleteCloudSandboxSnapshot(identifier: String) async throws {
        try await cloudTransport.deleteCloudSandboxSnapshot(identifier: identifier)
        cloudSandboxSnapshots.removeAll { $0.id == identifier || $0.name == identifier }
    }

    /// Subscribes to live SSE lifecycle events for a sandbox (never wakes stopped/suspended boxes)
    /// and reconciles matching sandbox state inside `cloudSandboxes`.
    public func subscribeToCloudSandboxEvents(
        identifier: String,
        after: String? = nil,
        lastEventID: String? = nil
    ) -> AsyncThrowingStream<CloudSandboxLifecycleEvent, Error> {
        let transport = cloudTransport
        let subscriptionKey = cloudSandbox(forIdentifier: identifier)?.id ?? identifier
        return AsyncThrowingStream { continuation in
            let task = Task { @MainActor [weak self] in
                do {
                    let stream = transport.streamCloudSandboxEvents(
                        identifier: identifier,
                        after: after,
                        lastEventID: lastEventID
                    )
                    for try await event in stream {
                        try Task.checkCancellation()
                        if let self, let inferred = event.inferredBoxState,
                           let box = self.cloudSandbox(forIdentifier: identifier) {
                            if inferred == "deleted" {
                                self.cloudSandboxes.removeAll { $0.id == box.id }
                            } else {
                                self.spliceCloudSandbox(box.withOptimisticState(inferred))
                            }
                        }
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            self.activeSandboxEventSubscriptions[subscriptionKey]?.cancel()
            self.activeSandboxEventSubscriptions[subscriptionKey] = task
            let trackedTask = task
            Task { @MainActor [weak self] in
                await trackedTask.value
                if self?.activeSandboxEventSubscriptions[subscriptionKey] == trackedTask {
                    self?.activeSandboxEventSubscriptions.removeValue(forKey: subscriptionKey)
                }
            }
            continuation.onTermination = { [weak self] _ in
                trackedTask.cancel()
                Task { @MainActor [weak self] in
                    if self?.activeSandboxEventSubscriptions[subscriptionKey] == trackedTask {
                        self?.activeSandboxEventSubscriptions.removeValue(forKey: subscriptionKey)
                    }
                }
            }
        }
    }

    private static func replacingPorts(on box: CloudSandboxSummary, ports: [CloudSandboxPort]) -> CloudSandboxSummary {
        CloudSandboxSummary(
            id: box.id,
            name: box.name,
            state: box.state,
            hostname: box.hostname,
            size: box.size,
            vcpus: box.vcpus,
            memMiB: box.memMiB,
            diskGiB: box.diskGiB,
            diskBytes: box.diskBytes,
            ip: box.ip,
            ipv6: box.ipv6,
            image: box.image,
            forkedFrom: box.forkedFrom,
            createdAt: box.createdAt,
            updatedAt: box.updatedAt,
            lastActiveAt: box.lastActiveAt,
            keepAwake: box.keepAwake,
            idleTimeoutSeconds: box.idleTimeoutSeconds,
            wakeOnStopped: box.wakeOnStopped,
            bootedFromDisk: box.bootedFromDisk,
            connected: box.connected,
            desktop: box.desktop,
            ports: ports,
            sshKeys: box.sshKeys,
            project: box.project,
            exitNode: box.exitNode,
            stopReason: box.stopReason,
            hostStatus: box.hostStatus,
            usage: box.usage,
            zdr: box.zdr,
            region: box.region
        )
    }

    private func updateRemoteSessionTitle(id sessionID: String, title: String) {
        guard let idx = remoteSessions.firstIndex(where: { $0.id == sessionID }) else { return }
        let old = remoteSessions[idx]
        remoteSessions[idx] = SessionSummaryView(
            id: old.id,
            title: title,
            cwd: old.cwd,
            model: old.model,
            effort: old.effort,
            executionMode: old.executionMode,
            permissionMode: old.permissionMode,
            messageCount: old.messageCount,
            totalTokens: old.totalTokens,
            costEur: old.costEur,
            savedEur: old.savedEur,
            hasPendingApproval: old.hasPendingApproval,
            activeInMemory: old.activeInMemory,
            createdAtMs: old.createdAtMs,
            isPinned: old.isPinned
        )
    }

    public func toggleToolCallExpanded(messageID: String, toolCallID: String) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }),
              let tIdx = messages[mIdx].toolCalls.firstIndex(where: { $0.id == toolCallID }) else {
            return
        }
        messages[mIdx].toolCalls[tIdx].isExpanded.toggle()
    }

    private static let maxCloudHistoryAttachmentChars = 120_000
    private static let maxCloudHistoryImageMessages = 2

    private func buildCloudHistoryMessages(
        excludingAssistantID: String,
        latestUserMessageID: String?,
        latestAttachments: [String],
        latestAttachmentContents: [String: String],
        capImageBearingMessages: Bool
    ) -> [CloudChatMessage] {
        let relevant = messages.filter { $0.id != excludingAssistantID }

        // Determine which image-bearing user messages retain inline base64 data URLs.
        var allowedImageMessageIDs: Set<String> = []
        if capImageBearingMessages {
            let imageUserIDs = relevant.compactMap { msg -> String? in
                guard msg.role == .user, !msg.attachedPhotos.isEmpty else { return nil }
                return msg.id
            }
            allowedImageMessageIDs = Set(imageUserIDs.suffix(Self.maxCloudHistoryImageMessages))
        }

        // Allocate the attachment text budget from newest user messages backward so recent context wins.
        var renderedAttachmentBlocksByMsgID: [String: String] = [:]
        var remainingAttachmentBudget = Self.maxCloudHistoryAttachmentChars
        for msg in relevant.reversed() where msg.role == .user {
            var effectiveContents = msg.attachmentTexts
            if msg.id == latestUserMessageID && !latestAttachmentContents.isEmpty {
                for (key, value) in latestAttachmentContents {
                    effectiveContents[key] = value
                }
            }
            guard !effectiveContents.isEmpty else { continue }

            var orderedNames: [String] = []
            var seenNames: Set<String> = []
            let preferredNames = (msg.id == latestUserMessageID && !latestAttachments.isEmpty)
                ? latestAttachments
                : msg.attachments
            for name in preferredNames where seenNames.insert(name).inserted {
                orderedNames.append(name)
            }
            for name in effectiveContents.keys.sorted() where seenNames.insert(name).inserted {
                orderedNames.append(name)
            }

            var blocks: [String] = []
            for name in orderedNames {
                guard let content = effectiveContents[name], !content.isEmpty else { continue }
                guard remainingAttachmentBudget > 0 else { break }
                let clipped: String
                if content.count <= remainingAttachmentBudget {
                    clipped = content
                } else if remainingAttachmentBudget >= 256 {
                    clipped = String(content.prefix(remainingAttachmentBudget)) + "\n[Truncated to fit context budget]"
                } else {
                    break
                }
                remainingAttachmentBudget = max(0, remainingAttachmentBudget - clipped.count)
                blocks.append("Attached file `\(name)`:\n```\n\(clipped)\n```")
            }
            if !blocks.isEmpty {
                renderedAttachmentBlocksByMsgID[msg.id] = blocks.joined(separator: "\n\n")
            }
        }

        var result: [CloudChatMessage] = []
        result.reserveCapacity(relevant.count)
        for msg in relevant {
            switch msg.role {
            case .user:
                var contentParts: [String] = [msg.text]
                if let attachmentBlock = renderedAttachmentBlocksByMsgID[msg.id] {
                    contentParts.append(attachmentBlock)
                }
                let photoURLs: [String]
                if !msg.attachedPhotos.isEmpty,
                   capImageBearingMessages,
                   !allowedImageMessageIDs.contains(msg.id) {
                    photoURLs = []
                    let omissionNote = msg.attachedPhotos.count == 1
                        ? "[Earlier attached image omitted to fit context window]"
                        : "[Earlier attached images omitted to fit context window]"
                    contentParts.append(omissionNote)
                } else {
                    photoURLs = msg.attachedPhotos.map(\.dataURL)
                }
                result.append(
                    CloudChatMessage(
                        role: .user,
                        content: contentParts.joined(separator: "\n\n"),
                        imageDataURLs: photoURLs
                    )
                )
            case .assistant:
                guard !msg.text.isEmpty else { continue }
                result.append(CloudChatMessage(role: .assistant, content: msg.text))
            case .notice:
                continue
            }
        }
        return result
    }

    private func sendCloudPrompt(
        _ prompt: String,
        attachments: [String],
        attachmentContents: [String: String] = [:],
        photos: [AttachedPhotoItem] = [],
        appendUserMessage: Bool = true
    ) async {
        guard isCloudSignedIn else {
            bannerError = CanvasBannerError(
                kind: .unauthorized,
                message: "Sign in to ZDR Cloud to send messages.",
                retryable: false
            )
            return
        }

        resetStreamingFlushBuffers()

        let latestUserMessageID: String?
        if appendUserMessage {
            let userMsg = ChatMessage(
                role: .user,
                text: prompt,
                attachments: attachments,
                attachmentTexts: attachmentContents,
                attachedPhotos: photos,
                zdrVerified: true
            )
            messages.append(userMsg)
            latestUserMessageID = userMsg.id
            saveCurrentSessionSnapshot(firstPromptHint: prompt, pruneEmptyAssistantPlaceholders: false)
        } else {
            latestUserMessageID = messages.last(where: { $0.role == .user })?.id
        }

        let assistantMsg = ChatMessage(
            role: .assistant,
            text: "",
            reasoning: nil,
            modelID: selectedModelID,
            isStreaming: true,
            zdrVerified: false
        )
        messages.append(assistantMsg)
        activeStreamGeneration &+= 1
        let streamGeneration = activeStreamGeneration
        let targetSessionID = activeSessionID
        streamingMessageID = assistantMsg.id
        streamingDraft.begin(messageID: assistantMsg.id)
        streamStartedAt = ContinuousClock.now
        streamingReportedOutputTokens = nil
        isGenerating = true
        activeStatusVerb = "Thinking"
        startThinkingTimer()

        var historyMessages: [CloudChatMessage] = [
            CloudChatMessage(
                role: .system,
                content: ZDRCloudSystemPrompt.build(now: nowProvider())
            )
        ]
        let conversationMessages = buildCloudHistoryMessages(
            excludingAssistantID: assistantMsg.id,
            latestUserMessageID: latestUserMessageID,
            latestAttachments: attachments,
            latestAttachmentContents: attachmentContents,
            capImageBearingMessages: true
        )
        historyMessages.append(contentsOf: conversationMessages)

        let request = CloudChatRequest(
            model: selectedModelID,
            messages: historyMessages,
            effort: effectiveCloudReasoningEffort(for: selectedModelID)
        )

        let transport = cloudTransport
        streamingTask?.cancel()
        streamingTask = Task { [weak self] in
            do {
                let stream = transport.streamChatCompletion(request)
                for try await event in stream {
                    try Task.checkCancellation()
                    guard let self,
                          self.activeSessionID == targetSessionID,
                          self.activeStreamGeneration == streamGeneration else {
                        return
                    }
                    switch event {
                    case .meta(let meta):
                        self.lastResponseMeta = meta
                        if let idx = self.messages.firstIndex(where: { $0.id == assistantMsg.id }) {
                            self.messages[idx].zdrVerified = meta.isVerifiedZDR
                        }
                    case .chunk(let chunk):
                        self.ingestStreamChunk(chunk)
                    case .completed:
                        break
                    }
                }
                guard let self,
                      self.activeSessionID == targetSessionID,
                      self.activeStreamGeneration == streamGeneration else {
                    return
                }
                self.finishStreamingMessage(assistantMsg.id, deferPersistenceToCaller: true)
                await self.persistCurrentSessionIfPermitted()
            } catch is CancellationError {
                guard let self,
                      self.activeSessionID == targetSessionID,
                      self.activeStreamGeneration == streamGeneration else {
                    return
                }
                self.finishStreamingMessage(assistantMsg.id, notifyOnCompletion: false)
            } catch {
                guard let self,
                      self.activeSessionID == targetSessionID,
                      self.activeStreamGeneration == streamGeneration else {
                    return
                }
                self.commitStreamingDraftToMessages()
                self.stopThinkingTimer()
                self.streamingDraft.reset()
                self.isGenerating = false
                self.activeStatusVerb = nil
                self.streamingMessageID = nil
                // Remove empty assistant placeholder if fail-closed rejected before first byte.
                if let idx = self.messages.firstIndex(where: { $0.id == assistantMsg.id }) {
                    if Self.isEmptyGhostAssistantMessage(self.messages[idx]) {
                        self.messages.remove(at: idx)
                    } else {
                        self.messages[idx].isStreaming = false
                        self.applyFinalResponseTelemetry(to: idx)
                    }
                }
                self.streamStartedAt = nil
                self.streamingReportedOutputTokens = nil
                self.saveCurrentSessionSnapshot()
                self.handleTransportError(error)
            }
        }
    }

    // MARK: - Cloud Sandbox Tool-Calling Agent Loop

    public nonisolated static let cloudSandboxToolDefinitions: [CloudToolDefinition] = [
        CloudToolDefinition(
            name: "run_command",
            description: "Execute a shell command inside the cloud sandbox workspace.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "command": .object([
                        "type": .string("string"),
                        "description": .string("Shell command to run inside the sandbox.")
                    ])
                ]),
                "required": .array([.string("command")])
            ])
        ),
        CloudToolDefinition(
            name: "read_file",
            description: "Read a UTF-8 text file from the cloud sandbox workspace.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "path": .object([
                        "type": .string("string"),
                        "description": .string("Relative or absolute path inside the sandbox.")
                    ])
                ]),
                "required": .array([.string("path")])
            ])
        ),
        CloudToolDefinition(
            name: "write_file",
            description: "Write UTF-8 content to a file inside the cloud sandbox workspace.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "path": .object([
                        "type": .string("string"),
                        "description": .string("Path to create or update inside the sandbox.")
                    ]),
                    "content": .object([
                        "type": .string("string"),
                        "description": .string("Full UTF-8 text content to write.")
                    ])
                ]),
                "required": .array([.string("path"), .string("content")])
            ])
        ),
        CloudToolDefinition(
            name: "web_search",
            description: "Search the public web for up-to-date documentation or references.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "queries": .object([
                        "type": .string("array"),
                        "items": .object(["type": .string("string")]),
                        "description": .string("One to four concise search queries.")
                    ])
                ]),
                "required": .array([.string("queries")])
            ])
        ),
        CloudToolDefinition(
            name: "web_browse",
            description: "Fetch and read text content from a public HTTPS webpage.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "url": .object([
                        "type": .string("string"),
                        "description": .string("Public HTTPS URL to read.")
                    ])
                ]),
                "required": .array([.string("url")])
            ])
        )
    ]

    internal static func classifySandboxCommandRisk(_ command: String) -> RiskTier {
        let lower = command.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let highRiskTokens = [
            "rm -rf", "rm -fr", "sudo ", "chmod ", "chown ", "mkfs", "dd ",
            "curl ", "wget ", "nc ", "ssh ", "scp ", "git push", "git reset --hard",
            "git clean", "shutdown", "reboot", "kill -9", "pkill", "eval ", "> /dev/"
        ]
        if highRiskTokens.contains(where: { lower.contains($0) }) {
            return .high
        }
        let lowRiskPrefixes = ["ls", "pwd", "cat ", "head ", "tail ", "wc ", "git status", "git diff", "git log", "echo "]
        let chainingChars = CharacterSet(charactersIn: ";&|`$><\n\r")
        if lower.rangeOfCharacter(from: chainingChars) == nil,
           lowRiskPrefixes.contains(where: { lower == $0.trimmingCharacters(in: .whitespaces) || lower.hasPrefix($0) }) {
            return .low
        }
        return .medium
    }

    internal static func classifySandboxWriteRisk(_ path: String) -> RiskTier {
        let lower = path.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains(".env") || lower.contains(".ssh") || lower.hasPrefix("/etc/") || lower.contains("secret") {
            return .high
        }
        return .medium
    }

    private func sendCloudSandboxPrompt(
        sandboxID: String,
        sandboxName: String,
        prompt: String,
        attachments: [String],
        attachmentContents: [String: String] = [:],
        photos: [AttachedPhotoItem] = [],
        appendUserMessage: Bool = true
    ) async {
        guard isCloudSignedIn else {
            bannerError = CanvasBannerError(
                kind: .unauthorized,
                message: "Sign in to ZDR Cloud to use cloud sandboxes.",
                retryable: false
            )
            return
        }

        resetStreamingFlushBuffers()

        let latestUserMessageID: String?
        if appendUserMessage {
            let userMsg = ChatMessage(
                role: .user,
                text: prompt,
                attachments: attachments,
                attachmentTexts: attachmentContents,
                attachedPhotos: photos,
                zdrVerified: true
            )
            messages.append(userMsg)
            latestUserMessageID = userMsg.id
            saveCurrentSessionSnapshot(firstPromptHint: prompt, pruneEmptyAssistantPlaceholders: false)
        } else {
            latestUserMessageID = messages.last(where: { $0.role == .user })?.id
        }

        let assistantMsg = ChatMessage(
            role: .assistant,
            text: "",
            reasoning: nil,
            modelID: selectedModelID,
            isStreaming: true,
            zdrVerified: false
        )
        messages.append(assistantMsg)
        activeStreamGeneration &+= 1
        let streamGeneration = activeStreamGeneration
        let targetSessionID = activeSessionID
        streamingMessageID = assistantMsg.id
        streamingDraft.begin(messageID: assistantMsg.id)
        streamStartedAt = ContinuousClock.now
        streamingReportedOutputTokens = nil
        isGenerating = true
        activeStatusVerb = "Thinking"
        startThinkingTimer()

        var conversation: [CloudChatMessage] = [
            CloudChatMessage(
                role: .system,
                content: "You are a ZDR coding agent operating inside cloud sandbox \(sandboxName) at /workspace. Use tools when inspecting files, running commands, or checking web documentation. Keep responses concise and grounded in observed tool output."
            )
        ]
        conversation.append(
            contentsOf: buildCloudHistoryMessages(
                excludingAssistantID: assistantMsg.id,
                latestUserMessageID: latestUserMessageID,
                latestAttachments: attachments,
                latestAttachmentContents: attachmentContents,
                capImageBearingMessages: false
            )
        )

        let transport = cloudTransport
        let modelID = selectedModelID
        let effort = effectiveCloudReasoningEffort(for: modelID)
        let resolvedBoxID = sandboxID.isEmpty ? sandboxName : sandboxID

        streamingTask?.cancel()
        streamingTask = Task { [weak self] in
            guard let self else { return }
            do {
                // Bug #7 fix: auto-start stopped or auto-resume suspended sandbox before running tools.
                if let knownBox = self.cloudSandbox(forIdentifier: resolvedBoxID)
                    ?? self.cloudSandbox(forIdentifier: sandboxName) {
                    if knownBox.isStopped {
                        self.activeStatusVerb = "Starting sandbox..."
                        self.spliceCloudSandbox(knownBox.withOptimisticState("starting"))
                        do {
                            let started = try await transport.performCloudSandboxAction(
                                identifier: knownBox.id.isEmpty ? knownBox.name : knownBox.id,
                                action: .start
                            )
                            self.spliceCloudSandbox(started)
                            self.activeStatusVerb = "Thinking"
                        } catch {
                            self.spliceCloudSandbox(knownBox)
                            throw error
                        }
                    } else if knownBox.isSuspended {
                        self.activeStatusVerb = "Resuming sandbox..."
                        self.spliceCloudSandbox(knownBox.withOptimisticState("resuming"))
                        do {
                            let resumed = try await transport.performCloudSandboxAction(
                                identifier: knownBox.id.isEmpty ? knownBox.name : knownBox.id,
                                action: .resume
                            )
                            self.spliceCloudSandbox(resumed)
                            self.activeStatusVerb = "Thinking"
                        } catch {
                            self.spliceCloudSandbox(knownBox)
                            throw error
                        }
                    }
                }

                var hadPriorAssistantText = false
                var needsFinalToollessSummary = false

                for round in 0..<Self.maxCloudSandboxToolRounds {
                    try Task.checkCancellation()
                    guard self.activeSessionID == targetSessionID,
                          self.activeStreamGeneration == streamGeneration else {
                        return
                    }
                    if round > 0 {
                        self.startThinkingTimer()
                    }

                    let request = CloudChatRequest(
                        model: modelID,
                        messages: conversation,
                        effort: effort,
                        tools: Self.cloudSandboxToolDefinitions
                    )

                    var roundText = ""
                    var insertedSeparatorForRound = false
                    var accumulator = CloudToolCallAccumulator()

                    let stream = transport.streamChatCompletion(request)
                    for try await event in stream {
                        try Task.checkCancellation()
                        guard self.activeSessionID == targetSessionID,
                              self.activeStreamGeneration == streamGeneration else {
                            return
                        }
                        switch event {
                        case .meta(let meta):
                            self.lastResponseMeta = meta
                            if let idx = self.messages.firstIndex(where: { $0.id == assistantMsg.id }) {
                                self.messages[idx].zdrVerified = meta.isVerifiedZDR
                            }
                        case .chunk(let chunk):
                            if case .textDelta(let idx, let delta) = chunk, !delta.isEmpty {
                                if round > 0 && hadPriorAssistantText && !insertedSeparatorForRound {
                                    insertedSeparatorForRound = true
                                    self.ingestStreamChunk(.textDelta(index: idx, delta: "\n\n"))
                                }
                                roundText.append(delta)
                            }
                            accumulator.ingest(chunk)
                            self.ingestStreamChunk(chunk)
                        case .completed:
                            break
                        }
                    }

                    if !roundText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        hadPriorAssistantText = true
                    }
                    self.commitStreamingDraftToMessages()
                    let toolCalls = accumulator.calls
                    if toolCalls.isEmpty {
                        break
                    }

                    conversation.append(
                        CloudChatMessage(
                            role: .assistant,
                            content: roundText,
                            toolCalls: toolCalls
                        )
                    )

                    for toolCall in toolCalls {
                        try Task.checkCancellation()
                        guard self.activeSessionID == targetSessionID,
                              self.activeStreamGeneration == streamGeneration else {
                            return
                        }
                        let toolOutput = await self.executeCloudSandboxToolCall(
                            toolCall,
                            sandboxID: sandboxID,
                            sandboxName: sandboxName,
                            transport: transport
                        )
                        conversation.append(
                            CloudChatMessage(
                                role: .tool,
                                content: toolOutput,
                                toolCallID: toolCall.id
                            )
                        )
                    }
                    self.activeStatusVerb = "Thinking"
                    if round == Self.maxCloudSandboxToolRounds - 1 {
                        needsFinalToollessSummary = true
                    }
                }

                // If the final tool-calling round executed tools, run one tool-less summary pass
                // so those tool outputs are never silently discarded.
                if needsFinalToollessSummary {
                    try Task.checkCancellation()
                    guard self.activeSessionID == targetSessionID,
                          self.activeStreamGeneration == streamGeneration else {
                        return
                    }
                    self.startThinkingTimer()
                    let summaryRequest = CloudChatRequest(
                        model: modelID,
                        messages: conversation,
                        effort: effort,
                        tools: []
                    )
                    var insertedSeparatorForSummary = false
                    let summaryStream = transport.streamChatCompletion(summaryRequest)
                    for try await event in summaryStream {
                        try Task.checkCancellation()
                        guard self.activeSessionID == targetSessionID,
                              self.activeStreamGeneration == streamGeneration else {
                            return
                        }
                        switch event {
                        case .meta(let meta):
                            self.lastResponseMeta = meta
                            if let idx = self.messages.firstIndex(where: { $0.id == assistantMsg.id }) {
                                self.messages[idx].zdrVerified = meta.isVerifiedZDR
                            }
                        case .chunk(let chunk):
                            if case .textDelta(let idx, let delta) = chunk,
                               !delta.isEmpty,
                               hadPriorAssistantText,
                               !insertedSeparatorForSummary {
                                insertedSeparatorForSummary = true
                                self.ingestStreamChunk(.textDelta(index: idx, delta: "\n\n"))
                            }
                            self.ingestStreamChunk(chunk)
                        case .completed:
                            break
                        }
                    }
                    self.commitStreamingDraftToMessages()
                }

                guard self.activeSessionID == targetSessionID,
                      self.activeStreamGeneration == streamGeneration else {
                    return
                }
                self.finishStreamingMessage(assistantMsg.id, deferPersistenceToCaller: true)
                await self.persistCurrentSessionIfPermitted()
            } catch is CancellationError {
                guard self.activeSessionID == targetSessionID,
                      self.activeStreamGeneration == streamGeneration else {
                    return
                }
                self.finishStreamingMessage(assistantMsg.id, notifyOnCompletion: false)
            } catch {
                guard self.activeSessionID == targetSessionID,
                      self.activeStreamGeneration == streamGeneration else {
                    return
                }
                self.commitStreamingDraftToMessages()
                self.stopThinkingTimer()
                self.streamingDraft.reset()
                self.isGenerating = false
                self.activeStatusVerb = nil
                self.streamingMessageID = nil
                if let idx = self.messages.firstIndex(where: { $0.id == assistantMsg.id }) {
                    if Self.isEmptyGhostAssistantMessage(self.messages[idx]) {
                        self.messages.remove(at: idx)
                    } else {
                        self.messages[idx].isStreaming = false
                        self.applyFinalResponseTelemetry(to: idx)
                    }
                }
                self.streamStartedAt = nil
                self.streamingReportedOutputTokens = nil
                self.saveCurrentSessionSnapshot()
                self.handleTransportError(error)
            }
        }
    }

    private static let maxStreamingToolOutputBytes = 64 * 1024

    internal static func trimTailBounded(_ buffer: inout String, limitBytes: Int = maxStreamingToolOutputBytes) {
        guard buffer.utf8.count > limitBytes else { return }
        let excess = buffer.utf8.count - limitBytes
        var utf8Idx = buffer.utf8.index(
            buffer.utf8.startIndex,
            offsetBy: excess,
            limitedBy: buffer.utf8.endIndex
        ) ?? buffer.utf8.endIndex
        while utf8Idx < buffer.utf8.endIndex, utf8Idx.samePosition(in: buffer) == nil {
            utf8Idx = buffer.utf8.index(after: utf8Idx)
        }
        if let aligned = utf8Idx.samePosition(in: buffer) {
            buffer = String(buffer[aligned...])
        } else {
            buffer = ""
        }
    }

    internal static func appendTailBounded(_ chunk: String, to buffer: inout String, limitBytes: Int = maxStreamingToolOutputBytes) {
        guard !chunk.isEmpty else { return }
        buffer.append(chunk)
        if buffer.utf8.count > limitBytes * 2 {
            trimTailBounded(&buffer, limitBytes: limitBytes)
        }
    }

    internal static func buildUnifiedDiff(path: String, before: String, after: String) -> FileDiffRecord {
        let oldLines = before.isEmpty ? [] : before.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let newLines = after.isEmpty ? [] : after.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var prefixCount = 0
        while prefixCount < oldLines.count && prefixCount < newLines.count && oldLines[prefixCount] == newLines[prefixCount] {
            prefixCount += 1
        }
        var oldEnd = oldLines.count
        var newEnd = newLines.count
        while oldEnd > prefixCount && newEnd > prefixCount && oldLines[oldEnd - 1] == newLines[newEnd - 1] {
            oldEnd -= 1
            newEnd -= 1
        }

        let removedSlice = oldLines[prefixCount..<oldEnd]
        let addedSlice = newLines[prefixCount..<newEnd]
        let removedCount = removedSlice.count
        let addedCount = addedSlice.count

        let contextStart = max(0, prefixCount - 2)
        let contextEndOld = min(oldLines.count, oldEnd + 2)
        let contextEndNew = min(newLines.count, newEnd + 2)
        let hunkOldLen = contextEndOld - contextStart
        let hunkNewLen = contextEndNew - contextStart

        var lines: [String] = [
            "--- a/\(path)",
            "+++ b/\(path)",
            "@@ -\(contextStart + 1),\(hunkOldLen) +\(contextStart + 1),\(hunkNewLen) @@"
        ]
        for idx in contextStart..<prefixCount {
            lines.append(" \(oldLines[idx])")
        }
        for line in removedSlice.prefix(250) {
            lines.append("-\(line)")
        }
        for line in addedSlice.prefix(250) {
            lines.append("+\(line)")
        }
        for idx in oldEnd..<contextEndOld {
            lines.append(" \(oldLines[idx])")
        }

        return FileDiffRecord(
            path: path,
            addedLines: addedCount,
            removedLines: removedCount,
            unifiedDiff: lines.joined(separator: "\n"),
            beforeBlake3: "",
            afterBlake3: ""
        )
    }

    private func executeCloudSandboxToolCall(
        _ toolCall: CloudToolCall,
        sandboxID: String,
        sandboxName: String,
        transport: ZDRCloudTransport
    ) async -> String {
        let args = toolCall.parsedArguments
        let startedAt = ContinuousClock.now
        let boxIdentifier = !sandboxID.isEmpty ? sandboxID : sandboxName
        let isPlanOrReadOnly = (executionMode == .plan || permissionMode == .readOnly)

        let runningItem = ToolCallItem(
            id: toolCall.id,
            name: toolCall.name,
            title: Self.toolActionTitle(name: toolCall.name, args: args, running: true),
            summary: "Running",
            argumentsPretty: args.prettyPrinted,
            output: "",
            isRunning: true,
            isError: false,
            durationMs: 0,
            diff: nil,
            sandbox: .firecrackerMicroVm,
            isExpanded: false
        )
        activeStatusVerb = runningItem.title
        attachOrUpdateToolCall(runningItem)

        func finishTool(
            output: String,
            isError: Bool,
            summaryOverride: String? = nil,
            diff: FileDiffRecord? = nil
        ) -> String {
            let elapsed = ContinuousClock.now - startedAt
            let durationMs = UInt64(max(0, elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000))
            let summary = summaryOverride ?? String(format: "%.1fs", Double(durationMs) / 1000.0)
            let completed = ToolCallItem(
                id: toolCall.id,
                name: toolCall.name,
                title: Self.toolActionTitle(name: toolCall.name, args: args, running: false, diff: diff),
                summary: summary,
                argumentsPretty: args.prettyPrinted,
                output: output,
                isRunning: false,
                isError: isError,
                durationMs: durationMs,
                diff: diff,
                sandbox: .firecrackerMicroVm,
                isExpanded: false
            )
            attachOrUpdateToolCall(completed)
            return output
        }

        let normalizedName = toolCall.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalizedName {
        case "run_command":
            let command = args.stringValue(forKey: "command")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !command.isEmpty else {
                return finishTool(output: "Missing command argument.", isError: true, summaryOverride: "Error")
            }
            let risk = Self.classifySandboxCommandRisk(command)
            if isPlanOrReadOnly && risk != .low {
                return finishTool(
                    output: "Running modifying commands is blocked in Plan or Read-only mode.",
                    isError: true,
                    summaryOverride: "Blocked"
                )
            }
            // Bug #9 fix: skip approval prompt for low-risk read-only commands in Build + Workspace-write mode.
            let needsApproval = risk != .low || isPlanOrReadOnly
            if needsApproval {
                let safeHeadline = ApprovalSanitizer.sanitizeForDisplay("Run command in \(sandboxName)").displayText
                let safePreview = ApprovalSanitizer.sanitizeForDisplay(command).displayText
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                let challenge = ApprovalChallenge(
                    challengeID: "appr-sandbox-\(UUID().uuidString.lowercased())",
                    sessionID: activeSessionID,
                    toolCallID: toolCall.id,
                    toolName: "run_command",
                    consequenceHeadline: safeHeadline,
                    commandPreview: safePreview,
                    cwd: "/workspace",
                    riskTier: risk,
                    sandboxKind: .firecrackerMicroVm,
                    argsBlake3: String(repeating: "0", count: 64),
                    issuedAtMs: nowMs,
                    expiresAtMs: nowMs + 300_000,
                    minHoldMs: risk.requiredHoldMs,
                    macHex: String(repeating: "0", count: 64)
                )
                let approved = await requestLocalSandboxApproval(challenge)
                guard approved else {
                    return finishTool(output: "Action denied by user.", isError: true, summaryOverride: "Denied")
                }
            }

            // Stream live stdout/stderr via /exec/stream (throttled ~100ms, 64 KiB tail-bounded, instant cancel).
            var liveStdout = ""
            var liveStderr = ""
            var exitCode = 0
            var lastUIUpdate = ContinuousClock.now

            func combinedLiveOutput(final: Bool) -> String {
                Self.trimTailBounded(&liveStdout)
                Self.trimTailBounded(&liveStderr)
                var parts: [String] = []
                if !liveStdout.isEmpty { parts.append(liveStdout) }
                if !liveStderr.isEmpty { parts.append("stderr:\n\(liveStderr)") }
                if parts.isEmpty {
                    return final ? "(no output, exit code \(exitCode))" : ""
                }
                return SecretScanner.redact(parts.joined(separator: "\n")).redacted
            }

            do {
                let stream = transport.streamCloudSandboxCommand(
                    identifier: boxIdentifier,
                    command: command,
                    cwd: "/workspace"
                )
                for try await event in stream {
                    try Task.checkCancellation()
                    switch event {
                    case .stdout(let chunk):
                        Self.appendTailBounded(chunk, to: &liveStdout)
                    case .stderr(let chunk):
                        Self.appendTailBounded(chunk, to: &liveStderr)
                    case .exit(let code, _, _, _, _):
                        exitCode = code
                    case .error(let msg):
                        Self.appendTailBounded("\n\(msg)", to: &liveStderr)
                        exitCode = exitCode == 0 ? 1 : exitCode
                    }
                    let now = ContinuousClock.now
                    if now - lastUIUpdate >= .milliseconds(100) {
                        lastUIUpdate = now
                        var interim = runningItem
                        interim.output = combinedLiveOutput(final: false)
                        attachOrUpdateToolCall(interim)
                    }
                }
                return finishTool(
                    output: combinedLiveOutput(final: true),
                    isError: exitCode != 0,
                    summaryOverride: exitCode == 0 ? "Exit 0" : "Exit \(exitCode)"
                )
            } catch is CancellationError {
                let partial = combinedLiveOutput(final: false)
                let finalText = partial.isEmpty ? "Command canceled." : "\(partial)\n(canceled)"
                return finishTool(output: finalText, isError: true, summaryOverride: "Canceled")
            } catch {
                let isUnservedStream: Bool
                switch error as? ZDRTransportError {
                case .serverError(let status) where status == 404 || status == 501:
                    isUnservedStream = true
                case .commandRejected(let code, _) where code == "not_found" || code == "unsupported":
                    isUnservedStream = true
                default:
                    isUnservedStream = false
                }
                if !isUnservedStream {
                    let errText = SecretScanner.redact(error.localizedDescription).redacted
                    return finishTool(output: errText, isError: true, summaryOverride: "Error")
                }
            }

            // Stream endpoint was unserved (404/501): fall back to synchronous exec.
            do {
                let res = try await transport.execCloudSandboxCommand(
                    identifier: boxIdentifier,
                    command: command,
                    cwd: "/workspace"
                )
                var parts: [String] = []
                if !res.stdout.isEmpty { parts.append(res.stdout) }
                if !res.stderr.isEmpty { parts.append("stderr:\n\(res.stderr)") }
                let combined = parts.isEmpty ? "(no output, exit code \(res.exitCode))" : parts.joined(separator: "\n")
                let redacted = SecretScanner.redact(combined).redacted
                return finishTool(
                    output: redacted,
                    isError: res.exitCode != 0,
                    summaryOverride: res.exitCode == 0 ? "Exit 0" : "Exit \(res.exitCode)"
                )
            } catch {
                let errText = SecretScanner.redact(error.localizedDescription).redacted
                return finishTool(output: errText, isError: true, summaryOverride: "Error")
            }

        case "write_file":
            let path = args.stringValue(forKey: "path")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let content = args.stringValue(forKey: "content") ?? ""
            guard !path.isEmpty else {
                return finishTool(output: "Missing file path argument.", isError: true, summaryOverride: "Error")
            }
            if isPlanOrReadOnly {
                return finishTool(
                    output: "Writing files is blocked in Plan or Read-only mode.",
                    isError: true,
                    summaryOverride: "Blocked"
                )
            }
            let risk = Self.classifySandboxWriteRisk(path)
            let safeHeadline = ApprovalSanitizer.sanitizeForDisplay("Write file in \(sandboxName)").displayText
            let safePreview = ApprovalSanitizer.sanitizeForDisplay("\(path) (\(content.utf8.count) bytes)").displayText
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            let challenge = ApprovalChallenge(
                challengeID: "appr-sandbox-\(UUID().uuidString.lowercased())",
                sessionID: activeSessionID,
                toolCallID: toolCall.id,
                toolName: "write_file",
                consequenceHeadline: safeHeadline,
                commandPreview: safePreview,
                cwd: "/workspace",
                riskTier: risk,
                sandboxKind: .firecrackerMicroVm,
                argsBlake3: String(repeating: "0", count: 64),
                issuedAtMs: nowMs,
                expiresAtMs: nowMs + 300_000,
                minHoldMs: risk.requiredHoldMs,
                macHex: String(repeating: "0", count: 64)
            )
            let approved = await requestLocalSandboxApproval(challenge)
            guard approved else {
                return finishTool(output: "Action denied by user.", isError: true, summaryOverride: "Denied")
            }
            do {
                let priorResult = try? await transport.readCloudSandboxFileResult(
                    identifier: boxIdentifier,
                    path: path,
                    maxBytes: 512 * 1024
                )
                let priorText = (priorResult?.isBinary == false) ? (priorResult?.content ?? "") : ""
                try await transport.writeCloudSandboxFile(identifier: boxIdentifier, path: path, content: content)
                sandboxWorkspaceFilesCache.removeValue(forKey: sandboxID)
                let diff = Self.buildUnifiedDiff(path: path, before: priorText, after: content)
                upsertSessionDiff(diff)
                let summary = (diff.addedLines > 0 || diff.removedLines > 0)
                    ? "+\(diff.addedLines) -\(diff.removedLines)"
                    : "Saved"
                return finishTool(
                    output: "Wrote \(content.utf8.count) bytes to \(path).",
                    isError: false,
                    summaryOverride: summary,
                    diff: diff
                )
            } catch {
                let errText = SecretScanner.redact(error.localizedDescription).redacted
                return finishTool(output: errText, isError: true, summaryOverride: "Error")
            }

        case "read_file":
            let path = args.stringValue(forKey: "path")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !path.isEmpty else {
                return finishTool(output: "Missing file path argument.", isError: true, summaryOverride: "Error")
            }
            do {
                let readRes = try await transport.readCloudSandboxFileResult(identifier: boxIdentifier, path: path)
                if readRes.isBinary {
                    return finishTool(
                        output: "Binary file (\(readRes.totalBytes) bytes) cannot be displayed as text.",
                        isError: false,
                        summaryOverride: "Binary"
                    )
                }
                let redacted = SecretScanner.redact(readRes.content).redacted
                let lineCount = redacted.split(separator: "\n", omittingEmptySubsequences: false).count
                let summary = readRes.isTruncated ? "\(lineCount) lines (truncated)" : "\(lineCount) lines"
                return finishTool(output: redacted, isError: false, summaryOverride: summary)
            } catch {
                let errText = SecretScanner.redact(error.localizedDescription).redacted
                return finishTool(output: errText, isError: true, summaryOverride: "Error")
            }

        case "web_search":
            var queries: [String] = []
            if case .object(let map) = args, case .array(let arr) = map["queries"] {
                queries = arr.compactMap { if case .string(let s) = $0 { return s } else { return nil } }
            } else if let single = args.stringValue(forKey: "query") {
                queries = [single]
            }
            guard !queries.isEmpty else {
                return finishTool(output: "Missing search query.", isError: true, summaryOverride: "Error")
            }
            do {
                let results = try await transport.webSearch(queries: queries)
                let formatted = results.map { "- \($0.title) (\($0.url)): \($0.snippet)" }.joined(separator: "\n")
                let body = formatted.isEmpty ? "No results found." : formatted
                return finishTool(output: body, isError: false, summaryOverride: "\(results.count) results")
            } catch {
                let errText = SecretScanner.redact(error.localizedDescription).redacted
                return finishTool(output: errText, isError: true, summaryOverride: "Error")
            }

        case "web_browse":
            let url = args.stringValue(forKey: "url")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !url.isEmpty else {
                return finishTool(output: "Missing URL argument.", isError: true, summaryOverride: "Error")
            }
            do {
                let page = try await transport.webBrowse(url: url)
                let header = page.title.isEmpty ? page.url : "\(page.title)\n\(page.url)"
                let body = "\(header)\n\n\(page.content)"
                return finishTool(output: body, isError: false, summaryOverride: page.truncated ? "Excerpt" : "Loaded")
            } catch {
                let errText = SecretScanner.redact(error.localizedDescription).redacted
                return finishTool(output: errText, isError: true, summaryOverride: "Error")
            }

        default:
            return finishTool(output: "Unsupported tool: \(toolCall.name)", isError: true, summaryOverride: "Error")
        }
    }

    private func requestLocalSandboxApproval(_ challenge: ApprovalChallenge) async -> Bool {
        resolvePendingSandboxApprovalIfNeeded(approved: false)
        let challengeID = challenge.challengeID
        cancelledSandboxApprovalChallengeIDs.remove(challengeID)
        if Task.isCancelled {
            return false
        }
        presentApproval(challenge)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || cancelledSandboxApprovalChallengeIDs.remove(challengeID) != nil {
                    continuation.resume(returning: false)
                    return
                }
                pendingSandboxApprovalContinuation = (challengeID, continuation)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.pendingSandboxApprovalContinuation?.challengeID == challengeID {
                    self.resolvePendingSandboxApprovalIfNeeded(approved: false, matchingChallengeID: challengeID)
                } else {
                    self.cancelledSandboxApprovalChallengeIDs.insert(challengeID)
                }
            }
        }
    }

    private func resolvePendingSandboxApprovalIfNeeded(
        approved: Bool,
        matchingChallengeID: String? = nil,
        clearPendingUI: Bool = true
    ) {
        guard let pending = pendingSandboxApprovalContinuation else { return }
        if let matchingChallengeID, pending.challengeID != matchingChallengeID {
            return
        }
        cancelledSandboxApprovalChallengeIDs.remove(pending.challengeID)
        pendingSandboxApprovalContinuation = nil
        if clearPendingUI, pendingApproval?.challengeID == pending.challengeID {
            pendingApproval = nil
            isApprovalMinimized = false
            approvalErrorMessage = nil
            approvalState = .pending
            if activeSheet == .approval {
                activeSheet = nil
            }
        }
        pending.continuation.resume(returning: approved)
    }

    private func sendHarnessPrompt(
        _ prompt: String,
        attachments: [String],
        attachmentContents: [String: String] = [:],
        photos: [AttachedPhotoItem] = [],
        appendUserMessage: Bool = true
    ) async {
        guard let transport = activeHarnessTransport else {
            bannerError = CanvasBannerError(
                kind: .offline,
                message: "\(targetDisplayName) is offline",
                retryable: true
            )
            return
        }

        // Ensure an active session exists on the harness first.
        var sid = activeHarnessSessionID
        if sid == nil {
            do {
                let created = try await transport.send(
                    .createSession(cwd: nil, model: selectedModelID, title: nil),
                    requestID: ZDRBrandedID.makeRequestID()
                )
                handleServerEvent(created)
                sid = activeHarnessSessionID
            } catch {
                handleTransportError(error)
                return
            }
        }
        guard let sessionID = sid else { return }

        let wirePrompt: String
        if !attachmentContents.isEmpty {
            let blocks = attachments.compactMap { name -> String? in
                guard let content = attachmentContents[name], !content.isEmpty else { return nil }
                return "Attached file `\(name)`:\n```\n\(content)\n```"
            }
            wirePrompt = blocks.isEmpty ? prompt : "\(prompt)\n\n\(blocks.joined(separator: "\n\n"))"
        } else {
            wirePrompt = prompt
        }

        let wireImages: [WireImageAttachment]? = photos.isEmpty ? nil : photos.map { photo in
            WireImageAttachment(
                mediaType: "image/jpeg",
                dataBase64: photo.jpegData.base64EncodedString(),
                filename: photo.filename
            )
        }

        if appendUserMessage {
            messages.append(
                ChatMessage(
                    role: .user,
                    text: prompt,
                    attachments: attachments,
                    attachmentTexts: attachmentContents,
                    attachedPhotos: photos
                )
            )
            saveCurrentSessionSnapshot(firstPromptHint: prompt, pruneEmptyAssistantPlaceholders: false)
        }
        runHarnessStreamingCommand(
            transport: transport,
            sessionID: sessionID,
            command: .submitPrompt(
                sessionID: sessionID,
                prompt: wirePrompt,
                attachments: attachments,
                imageAttachments: wireImages
            )
        )
    }

    private func sendHarnessEditMessage(
        transport: any HarnessTransport,
        sessionID: String,
        messageIndex: Int,
        newText: String,
        attachments: [String],
        attachmentContents: [String: String] = [:],
        photos: [AttachedPhotoItem]
    ) async {
        messages.append(
            ChatMessage(
                role: .user,
                text: newText,
                attachments: attachments,
                attachmentTexts: attachmentContents,
                attachedPhotos: photos
            )
        )
        runHarnessStreamingCommand(
            transport: transport,
            sessionID: sessionID,
            command: .editMessage(sessionID: sessionID, messageIndex: messageIndex, newText: newText)
        )
    }

    private func sendHarnessRegenerateTurn(
        transport: any HarnessTransport,
        sessionID: String
    ) async {
        runHarnessStreamingCommand(
            transport: transport,
            sessionID: sessionID,
            command: .regenerateTurn(sessionID: sessionID)
        )
    }

    private func runHarnessStreamingCommand(
        transport: any HarnessTransport,
        sessionID: String,
        command: ClientCommand
    ) {
        resetStreamingFlushBuffers()
        let assistantMsg = ChatMessage(
            role: .assistant,
            text: "",
            modelID: selectedModelID,
            isStreaming: true
        )
        messages.append(assistantMsg)
        activeStreamGeneration &+= 1
        let streamGeneration = activeStreamGeneration
        let targetSessionID = activeSessionID
        streamingMessageID = assistantMsg.id
        streamingDraft.begin(messageID: assistantMsg.id)
        streamStartedAt = ContinuousClock.now
        streamingReportedOutputTokens = nil
        isGenerating = true
        activeStatusVerb = "Thinking"
        startThinkingTimer()

        inFlightWorkbenchRefresh?.task.cancel()
        inFlightWorkbenchRefresh = nil
        streamingTask?.cancel()
        streamingTask = Task { [weak self] in
            guard let self else { return }
            do {
                let reply = try await transport.send(
                    command,
                    requestID: ZDRBrandedID.makeRequestID()
                )
                guard self.activeStreamGeneration == streamGeneration,
                      self.activeSessionID == targetSessionID || self.activeHarnessSessionID == sessionID else {
                    return
                }
                self.handleServerEvent(reply)
                self.finishStreamingMessage(assistantMsg.id)
                try? await self.refreshWorkbenchState(sessionID: sessionID)
            } catch is CancellationError {
                guard self.activeStreamGeneration == streamGeneration,
                      self.activeSessionID == targetSessionID || self.activeHarnessSessionID == sessionID else {
                    return
                }
                self.finishStreamingMessage(assistantMsg.id, notifyOnCompletion: false)
            } catch {
                guard self.activeStreamGeneration == streamGeneration,
                      self.activeSessionID == targetSessionID || self.activeHarnessSessionID == sessionID else {
                    return
                }
                self.finishStreamingMessage(assistantMsg.id, notifyOnCompletion: false)
                self.handleTransportError(error)
            }
        }
    }

    // MARK: - 120 Hz Coalesced Streaming Buffer & Response Telemetry

    private func ingestStreamChunk(_ chunk: StreamChunk) {
        if streamStartedAt == nil {
            streamStartedAt = ContinuousClock.now
        }
        switch chunk {
        case .reasoningDelta(_, let delta):
            pendingReasoningBuffer.append(delta)
            if activeStatusVerb == nil {
                activeStatusVerb = "Thinking"
            }
            scheduleCoalescedFlush()

        case .textDelta(_, let delta):
            pendingTextBuffer.append(delta)
            if activeStatusVerb != nil {
                activeStatusVerb = nil
            }
            // P1.3: stop thinking timer as soon as the first answer text token arrives.
            if thinkingTimerTask != nil {
                stopThinkingTimer()
            }
            scheduleCoalescedFlush()

        case .toolCallDelta(_, _, let name, _):
            if let name, !name.isEmpty {
                activeStatusVerb = "Running \(name)"
            }

        case .meta(let meta):
            lastResponseMeta = meta

        case .usage(let usage):
            if usage.outputTokens > 0 {
                streamingReportedOutputTokens = Int(usage.outputTokens)
            }

        case .finish:
            commitStreamingDraftToMessages()
        }
    }

    private func resetStreamingFlushBuffers() {
        flushTaskID &+= 1
        flushTask?.cancel()
        flushTask = nil
        pendingTextBuffer.removeAll(keepingCapacity: false)
        pendingReasoningBuffer.removeAll(keepingCapacity: false)
    }

    private func scheduleCoalescedFlush() {
        guard flushTask == nil else { return }
        flushTaskID &+= 1
        let taskID = flushTaskID
        let targetSessionID = activeSessionID
        let streamGeneration = activeStreamGeneration
        let delayNs = streamCoalesceNanoseconds
        // P1.3: Task inherits @MainActor directly without redundant inner `await MainActor.run`.
        flushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard let self else { return }
            defer {
                if self.flushTaskID == taskID {
                    self.flushTask = nil
                }
            }
            guard !Task.isCancelled,
                  self.activeSessionID == targetSessionID,
                  self.activeStreamGeneration == streamGeneration else {
                return
            }
            self.flushStreamingBuffersNow()
        }
    }

    /// Flushes pending 120 Hz text/reasoning buffers into the isolated `streamingDraft` store
    /// without mutating `messages` (so historical rows never re-evaluate during token bursts).
    public func flushStreamingBuffersNow() {
        flushTaskID &+= 1
        flushTask?.cancel()
        flushTask = nil

        guard !pendingTextBuffer.isEmpty || !pendingReasoningBuffer.isEmpty else { return }

        if streamingMessageID == nil {
            let msg = ChatMessage(role: .assistant, text: "", modelID: selectedModelID, isStreaming: true)
            messages.append(msg)
            streamingMessageID = msg.id
            streamingDraft.begin(messageID: msg.id)
        } else if let msgID = streamingMessageID, streamingDraft.messageID != msgID {
            let existing = messageIndexFastPath(id: msgID).map { messages[$0] }
            streamingDraft.begin(
                messageID: msgID,
                initialText: existing?.text ?? "",
                initialReasoning: existing?.reasoning ?? ""
            )
        }

        if let msgID = streamingMessageID, messageIndexFastPath(id: msgID) != nil {
            if !pendingReasoningBuffer.isEmpty {
                streamingDraft.appendReasoning(pendingReasoningBuffer)
                refreshThinkingElapsed()
                if thinkingElapsedSeconds > 0 {
                    streamingDraft.thinkingElapsedSeconds = thinkingElapsedSeconds
                }
                pendingReasoningBuffer.removeAll(keepingCapacity: true)
            }
            if !pendingTextBuffer.isEmpty {
                streamingDraft.appendText(pendingTextBuffer)
                if thinkingTimerTask != nil {
                    stopThinkingTimer()
                }
                pendingTextBuffer.removeAll(keepingCapacity: true)
            }
            streamFlushCount += 1
        } else {
            pendingTextBuffer.removeAll(keepingCapacity: false)
            pendingReasoningBuffer.removeAll(keepingCapacity: false)
        }
    }

    /// Commits buffered live text/reasoning from `streamingDraft` back into `messages[idx]`
    /// cleanly at tool boundaries, `.finish`, turn completion, cancel, snapshot, or export.
    public func commitStreamingDraftToMessages() {
        flushStreamingBuffersNow()
        refreshThinkingElapsed()
        guard let msgID = streamingDraft.messageID ?? streamingMessageID,
              let idx = messageIndexFastPath(id: msgID) else {
            return
        }
        if streamingDraft.messageID == msgID {
            if !streamingDraft.reasoning.isEmpty {
                messages[idx].reasoning = streamingDraft.reasoning
                let elapsed = max(streamingDraft.thinkingElapsedSeconds, thinkingElapsedSeconds)
                if elapsed > 0 {
                    messages[idx].reasoningDurationSeconds = elapsed
                }
            }
            if !streamingDraft.text.isEmpty {
                messages[idx].text = streamingDraft.text
            }
        }
    }

    /// O(1) fast-path lookup checking `messages.last` before falling back to linear scan (`P1.3`).
    private func messageIndexFastPath(id: String) -> Int? {
        if let last = messages.last, last.id == id {
            return messages.count - 1
        }
        return messages.firstIndex(where: { $0.id == id })
    }

    private func finishStreamingMessage(
        _ messageID: String,
        deferPersistenceToCaller: Bool = false,
        notifyOnCompletion: Bool = true
    ) {
        commitStreamingDraftToMessages()
        stopThinkingTimer()
        streamingDraft.reset()
        isGenerating = false
        activeStatusVerb = nil
        var completedPreview: String?
        if let idx = messageIndexFastPath(id: messageID) {
            messages[idx].isStreaming = false
            if Self.isEmptyGhostAssistantMessage(messages[idx]) {
                messages.remove(at: idx)
            } else {
                if messages[idx].reasoning != nil, messages[idx].reasoningDurationSeconds == nil {
                    messages[idx].reasoningDurationSeconds = max(thinkingElapsedSeconds, 1)
                }
                applyFinalResponseTelemetry(to: idx)
                let trimmedReply = messages[idx].text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedReply.isEmpty {
                    completedPreview = trimmedReply
                }
            }
        }
        streamingMessageID = nil
        streamStartedAt = nil
        streamingReportedOutputTokens = nil
        saveCurrentSessionSnapshot(
            firstPromptHint: nil,
            pruneEmptyAssistantPlaceholders: true,
            persistInBackground: !deferPersistenceToCaller
        )
        if notifyOnCompletion, let completedPreview {
            notifyIfEligible(
                .replyCompleted(
                    sessionID: activeSessionID,
                    targetName: targetDisplayName,
                    dedupKey: "reply-\(messageID)",
                    preview: completedPreview
                ),
                requireBackground: true
            )
        }
    }

    private func applyFinalResponseTelemetry(to index: Int) {
        guard messages.indices.contains(index) else { return }
        if messages[index].responseDurationSeconds == nil, let startedAt = streamStartedAt {
            let elapsed = ContinuousClock.now - startedAt
            let seconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1e18
            messages[index].responseDurationSeconds = max(0.01, seconds)
        }
        if messages[index].approximateOutputTokens == nil {
            if let reported = streamingReportedOutputTokens, reported > 0 {
                messages[index].approximateOutputTokens = reported
            } else {
                let estimated = ChatMessage.estimateApproximateTokens(
                    text: messages[index].text,
                    reasoning: messages[index].reasoning
                )
                if estimated > 0 {
                    messages[index].approximateOutputTokens = estimated
                }
            }
        }
    }

    private func startThinkingTimer() {
        stopThinkingTimer()
        thinkingElapsedSeconds = 0
        streamingDraft.thinkingElapsedSeconds = 0
        thinkingStartedAt = nowProvider()
        thinkingTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self, self.isGenerating else { return }
                self.refreshThinkingElapsed()
            }
        }
    }

    /// Derives the reasoning duration from the wall clock so time spent
    /// suspended in the background is counted, and never moves backwards.
    private func refreshThinkingElapsed(now: Date? = nil) {
        guard let thinkingStartedAt else { return }
        let elapsed = max(0, Int((now ?? nowProvider()).timeIntervalSince(thinkingStartedAt)))
        if elapsed > thinkingElapsedSeconds {
            thinkingElapsedSeconds = elapsed
        }
        if thinkingElapsedSeconds > 0 {
            streamingDraft.thinkingElapsedSeconds = thinkingElapsedSeconds
        }
    }

    private func stopThinkingTimer() {
        thinkingTimerTask?.cancel()
        thinkingTimerTask = nil
        refreshThinkingElapsed()
        thinkingStartedAt = nil
    }

    // MARK: - ServerEvent Handling

    public func handleServerEvent(_ event: ServerEvent) {
        switch event {
        case .ready(let version, _, let zdrEnforced):
            if !zdrEnforced {
                handleTransportError(ZDRTransportError.zdrRetentionUnverified)
                return
            }
            connectionState = .connected(serverVersion: version, zdrEnforced: true)

        case .sessionCreated(let header):
            activeHarnessSessionID = header.id
            activeWorkspaceCwd = header.cwd

        case .streamDelta(_, let chunk):
            ingestStreamChunk(chunk)

        case .durableEvent(let sessionID, let sessionEvent):
            handleDurableSessionEvent(sessionID: sessionID, event: sessionEvent)

        case .workbenchState(let snapshot):
            applyWorkbenchSnapshot(snapshot)

        case .commandRejected(_, let code, let message):
            let clean = SecretScanner.redact(message).redacted
            bannerError = CanvasBannerError(
                kind: .general,
                message: ZDRTransportError.commandRejected(code: code, message: clean).localizedDescription,
                retryable: true
            )

        case .workspaceFiles(let files):
            workspaceFiles = files.map { WorkspaceFileEntry(path: $0) }

        case .boostComparison(_, let winnerModel, let candidates):
            let displayWinner = ZDRModelCatalog.displayName(for: winnerModel, catalogByID: modelsByID)
            messages.append(
                ChatMessage(
                    role: .notice,
                    text: "Selected \(displayWinner) across \(candidates.count) candidates.",
                    noticeTitle: "Boost comparison"
                )
            )

        case .auditVerified(let entriesChecked, _, let intact):
            messages.append(
                ChatMessage(
                    role: .notice,
                    text: intact
                        ? "Verified \(entriesChecked) session log entries."
                        : "Session log verification reported an issue across \(entriesChecked) entries.",
                    noticeTitle: intact ? "Audit verified" : "Audit warning"
                )
            )

        case .microVmOutput(let boxID, let exitCode, let stdout, let stderr):
            var parts: [String] = []
            if !stdout.isEmpty { parts.append(stdout) }
            if !stderr.isEmpty { parts.append("stderr:\n\(stderr)") }
            let combined = SecretScanner.redact(parts.joined(separator: "\n")).redacted
            let item = ToolCallItem(
                id: "microvm-\(UUID().uuidString.lowercased())",
                name: "microvm_exec",
                title: "Sandbox \(boxID)",
                summary: exitCode == 0 ? "Exit 0" : "Exit \(exitCode)",
                argumentsPretty: "{}",
                output: combined,
                isRunning: false,
                isError: exitCode != 0,
                durationMs: 0,
                diff: nil,
                sandbox: .firecrackerMicroVm,
                isExpanded: false
            )
            if streamingMessageID != nil {
                attachOrUpdateToolCall(item)
            } else {
                messages.append(
                    ChatMessage(
                        role: .assistant,
                        text: "",
                        toolCalls: [item],
                        modelID: selectedModelID,
                        isStreaming: false
                    )
                )
            }

        case .updateStatus, .extraMetadata, .mcpContent, .unknown:
            break
        }
    }

    private func handleDurableSessionEvent(sessionID: String, event: SessionEvent) {
        switch event.data {
        case .turnStart:
            if streamStartedAt == nil {
                streamStartedAt = ContinuousClock.now
                streamingReportedOutputTokens = nil
            }
            isGenerating = true
            activeStatusVerb = "Thinking"
            startThinkingTimer()

        case .turnEnd(_, let reason):
            if let sid = streamingMessageID {
                finishStreamingMessage(sid)
            } else {
                stopThinkingTimer()
                isGenerating = false
                activeStatusVerb = nil
            }
            switch reason {
            case .completed:
                lastTurnEndReason = "completed"
            case .aborted(let detail):
                lastTurnEndReason = "aborted"
                let safe = SecretScanner.redact(detail).redacted.trimmingCharacters(in: .whitespacesAndNewlines)
                if !safe.isEmpty {
                    messages.append(ChatMessage(role: .notice, text: safe, noticeTitle: "Turn canceled"))
                }
            case .blocked(let detail):
                lastTurnEndReason = "blocked"
                let safe = SecretScanner.redact(detail).redacted.trimmingCharacters(in: .whitespacesAndNewlines)
                messages.append(
                    ChatMessage(
                        role: .notice,
                        text: safe.isEmpty ? "The action was blocked by workspace policy." : safe,
                        noticeTitle: "Turn blocked"
                    )
                )
            case .error(let detail):
                lastTurnEndReason = "error"
                let safe = SecretScanner.redact(detail).redacted.trimmingCharacters(in: .whitespacesAndNewlines)
                messages.append(
                    ChatMessage(
                        role: .notice,
                        text: safe.isEmpty ? "The turn ended with an error." : safe,
                        noticeTitle: "Turn error"
                    )
                )
            case .maxTokens:
                lastTurnEndReason = "max-tokens"
            case .interrupted:
                lastTurnEndReason = "interrupted"
            case .forked:
                lastTurnEndReason = "forked"
            }
            Task { [weak self] in
                try? await self?.refreshWorkbenchState(sessionID: sessionID)
            }

        case .stepEnd(_, let usage, let meta):
            lastResponseMeta = meta
            if usage.outputTokens > 0 {
                streamingReportedOutputTokens = Int(usage.outputTokens)
            }

        case .toolCallStarted(let callID, let name, let args, let sandbox):
            commitStreamingDraftToMessages()
            let item = ToolCallItem(
                id: callID,
                name: name,
                title: Self.toolActionTitle(name: name, args: args, running: true),
                summary: "Running",
                argumentsPretty: args.prettyPrinted,
                output: "",
                isRunning: true,
                isError: false,
                durationMs: 0,
                diff: nil,
                sandbox: sandbox,
                isExpanded: false
            )
            activeStatusVerb = item.title
            attachOrUpdateToolCall(item)

        case .toolCallCompleted(let callID, let name, let output, let isError, let durationMs, let diff):
            let summary: String
            if let diff {
                summary = "+\(diff.addedLines) -\(diff.removedLines)"
                upsertSessionDiff(diff)
            } else {
                let secs = Double(durationMs) / 1000.0
                summary = String(format: "%.1fs", secs)
            }
            let item = ToolCallItem(
                id: callID,
                name: name,
                title: Self.toolActionTitle(name: name, args: .object([:]), running: false, diff: diff),
                summary: summary,
                argumentsPretty: "{}",
                output: output,
                isRunning: false,
                isError: isError,
                durationMs: durationMs,
                diff: diff,
                sandbox: .seatbeltOrLandlock,
                isExpanded: false
            )
            attachOrUpdateToolCall(item)

        case .approvalRequested(let challenge):
            if case .pairedHarness(let hid) = activeTarget {
                pendingApprovalsByHarness[hid] = challenge
                if let idx = pairedHarnesses.firstIndex(where: { $0.id == hid }) {
                    pairedHarnesses[idx].hasPendingApproval = true
                }
            }
            presentApproval(challenge)

        case .approvalResolved(let challengeID, let approved, _):
            if case .pairedHarness(let hid) = activeTarget {
                if pendingApprovalsByHarness[hid]?.challengeID == challengeID {
                    pendingApprovalsByHarness.removeValue(forKey: hid)
                }
                if let idx = pairedHarnesses.firstIndex(where: { $0.id == hid }) {
                    pairedHarnesses[idx].hasPendingApproval = false
                }
            }
            if pendingApproval?.challengeID == challengeID {
                approvalState = approved ? .approved(label: "Allowed") : .denied
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 650_000_000)
                    guard let self else { return }
                    if self.pendingApproval?.challengeID == challengeID {
                        self.clearApprovalState()
                    }
                }
            }
            Task { [weak self] in
                try? await self?.refreshWorkbenchState(sessionID: sessionID)
            }

        case .planUpdated(let plan):
            activePlan = plan

        case .goalUpdated(let goal):
            activeGoal = goal

        case .todoUpdated(let items):
            todos = items

        case .checkpointCreated(let checkpointID, let label, _):
            let entry = CheckpointInfo(id: checkpointID, label: label, createdAtMs: event.timeMs)
            checkpoints.removeAll(where: { $0.id == checkpointID })
            checkpoints.insert(entry, at: 0)
            messages.append(
                ChatMessage(
                    role: .notice,
                    text: label.isEmpty ? "Saved workspace checkpoint." : label,
                    noticeTitle: "Checkpoint saved"
                )
            )

        case .compactionApplied(let prunedToolOutputs, _, let tokensBefore, let tokensAfter):
            messages.append(
                ChatMessage(
                    role: .notice,
                    text: "Trimmed \(prunedToolOutputs) tool outputs (\(tokensBefore) down to \(tokensAfter) tokens).",
                    noticeTitle: "Context compacted"
                )
            )

        case .securityEvent(let alert):
            let safeSummary = SecretScanner.redact(alert.summary).redacted.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeRemediation = SecretScanner.redact(alert.remediation).redacted.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = safeRemediation.isEmpty ? safeSummary : "\(safeSummary) \(safeRemediation)"
            messages.append(
                ChatMessage(
                    role: .notice,
                    text: body.isEmpty ? "Workspace security event recorded." : body,
                    noticeTitle: "Security alert"
                )
            )

        case .sessionTitleChanged(let title):
            if let idx = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[idx].title = title
            }
            updateRemoteSessionTitle(id: sessionID, title: title)

        default:
            break
        }
    }

    private func upsertSessionDiff(_ diff: FileDiffRecord) {
        if let idx = sessionDiffs.firstIndex(where: { $0.path == diff.path }) {
            sessionDiffs[idx] = diff
        } else {
            sessionDiffs.append(diff)
        }
    }

    private func applyWorkbenchSnapshot(_ snapshot: WorkbenchState) {
        if !snapshot.models.isEmpty {
            models = snapshot.models
        }
        remoteSessions = snapshot.sessions
        checkpoints = snapshot.checkpoints
        if !snapshot.workspaceFiles.isEmpty {
            workspaceFiles = snapshot.workspaceFiles.map { WorkspaceFileEntry(path: $0) }
        }

        if let active = snapshot.activeSession {
            let switchedSession = active.id != activeSessionID
            if switchedSession {
                flushStreamingBuffersNow()
                if !messages.isEmpty {
                    saveCurrentSessionSnapshot()
                }
            }
            activeHarnessSessionID = active.id
            activeSessionID = active.id
            if switchedSession {
                setComposerDraftSilently(draftsBySessionID[active.id] ?? "")
            }
            activeWorkspaceCwd = active.cwd
            activeGitBranch = active.gitBranch
            activeGitDirty = active.gitDirty
            selectedModelID = active.model
            reasoningEffort = active.effort
            executionMode = active.executionMode
            permissionMode = active.permissionMode
            activePlan = active.activePlan
            activeGoal = active.activeGoal
            todos = active.todos
            sessionDiffs = active.diffs
            lastTurnEndReason = active.lastTurnEndReason

            // Reconstruct chat items cleanly from authoritative transcript.
            var reconstructed = Self.convertTranscript(active.transcript)

            // Mid-turn reconnect recovery (`active_turn` from zdr-harness v0.13.0+).
            if let liveTurn = active.activeTurn {
                let liveTools: [ToolCallItem] = liveTurn.toolCalls.map { tc in
                    ToolCallItem(
                        id: tc.callID,
                        name: tc.name,
                        title: Self.toolActionTitle(name: tc.name, args: tc.arguments, running: tc.isRunning),
                        summary: tc.isRunning ? "Running" : String(format: "%.1fs", Double(tc.durationMs) / 1000.0),
                        argumentsPretty: tc.arguments.prettyPrinted,
                        output: tc.output ?? "",
                        isRunning: tc.isRunning,
                        isError: tc.isError,
                        durationMs: tc.durationMs,
                        diff: nil,
                        sandbox: tc.sandbox,
                        isExpanded: false
                    )
                }
                let liveID = liveTurn.turnID.isEmpty ? "active-turn-live" : "active-turn-\(liveTurn.turnID)"
                let liveMsg = ChatMessage(
                    id: liveID,
                    role: .assistant,
                    text: liveTurn.text,
                    reasoning: liveTurn.reasoning,
                    toolCalls: liveTools,
                    modelID: liveTurn.model ?? active.model,
                    isStreaming: true
                )
                reconstructed.append(liveMsg)
                streamingMessageID = liveMsg.id
                streamingDraft.begin(
                    messageID: liveMsg.id,
                    initialText: liveTurn.text,
                    initialReasoning: liveTurn.reasoning ?? ""
                )
                isGenerating = true
                activeStatusVerb = liveTurn.status ?? (liveTurn.text.isEmpty ? "Thinking" : nil)
                startThinkingTimer()
            } else {
                isGenerating = false
                streamingMessageID = nil
                streamingDraft.reset()
                stopThinkingTimer()
                activeStatusVerb = nil
                resetStreamingFlushBuffers()
            }

            messages = reconstructed
            if !messages.isEmpty {
                saveCurrentSessionSnapshot()
            }

            if let challenge = active.pendingApproval {
                if case .pairedHarness(let hid) = activeTarget {
                    pendingApprovalsByHarness[hid] = challenge
                }
                if pendingApproval?.challengeID != challenge.challengeID {
                    presentApproval(challenge)
                }
            } else if pendingApproval != nil, case .pending = approvalState {
                if case .pairedHarness(let hid) = activeTarget {
                    pendingApprovalsByHarness.removeValue(forKey: hid)
                }
                clearApprovalState()
            }

            if case .pairedHarness(let hid) = activeTarget,
               let idx = pairedHarnesses.firstIndex(where: { $0.id == hid }) {
                pairedHarnesses[idx].cwd = active.cwd
                pairedHarnesses[idx].gitBranch = active.gitBranch
                pairedHarnesses[idx].hasPendingApproval = active.pendingApproval != nil
                    || snapshot.sessions.contains(where: { $0.hasPendingApproval })
            }
        } else {
            activePlan = nil
            activeGoal = nil
            todos = []
            sessionDiffs = []
            lastTurnEndReason = nil
        }
    }

    private func attachOrUpdateToolCall(_ item: ToolCallItem) {
        if let msgID = streamingMessageID,
           let mIdx = messageIndexFastPath(id: msgID) {
            if let tIdx = messages[mIdx].toolCalls.firstIndex(where: { $0.id == item.id }) {
                var existing = messages[mIdx].toolCalls[tIdx]
                existing.summary = item.summary
                existing.output = item.output
                existing.isRunning = item.isRunning
                existing.isError = item.isError
                existing.durationMs = item.durationMs
                existing.diff = item.diff
                if !item.isRunning {
                    existing.title = item.title
                }
                messages[mIdx].toolCalls[tIdx] = existing
            } else {
                messages[mIdx].toolCalls.append(item)
            }
        } else {
            let msg = ChatMessage(
                role: .assistant,
                text: "",
                toolCalls: [item],
                modelID: selectedModelID,
                isStreaming: true
            )
            messages.append(msg)
            streamingMessageID = msg.id
            streamingDraft.begin(messageID: msg.id)
        }
    }

    // MARK: - High-Trust Approval Resolution

    public func presentApproval(_ challenge: ApprovalChallenge) {
        pendingApproval = challenge
        isApprovalMinimized = false
        approvalErrorMessage = nil
        approvalState = challenge.isExpired() ? .expired : .pending
        activeSheet = .approval
        if !challenge.isExpired() {
            notifyIfEligible(
                .approvalRequired(
                    targetName: targetDisplayName,
                    summary: challenge.consequenceHeadline,
                    approvalID: challenge.challengeID,
                    isHostedAgent: false
                ),
                requireBackground: true
            )
        }
    }

    public func minimizeApproval() {
        guard pendingApproval != nil else { return }
        isApprovalMinimized = true
        if activeSheet == .approval {
            activeSheet = nil
        }
    }

    public func restoreMinimizedApproval() {
        guard pendingApproval != nil else { return }
        isApprovalMinimized = false
        activeSheet = .approval
    }

    public func resolvePendingApproval(
        decision: ApprovalDecisionKind,
        ruleGrant: ApprovalRuleGrant? = nil
    ) async {
        guard let challenge = pendingApproval else { return }
        guard case .pending = approvalState else { return }
        approvalErrorMessage = nil

        if challenge.isExpired() {
            approvalState = .expired
            return
        }

        if let ruleGrant {
            do {
                try ruleGrant.validate(for: challenge)
            } catch {
                approvalErrorMessage = error.localizedDescription
                return
            }
        }

        // Fresh biometric verification: unconditional for Critical; enabled by default for High.
        let needsBiometrics = decision != .deny
            && (challenge.riskTier == .critical
                || (challenge.riskTier == .high && requireBiometricsForHighRisk))
        if needsBiometrics {
            approvalState = .authenticating
            do {
                let confirmed = try await biometricGate.confirmHighRiskApproval(
                    reason: "Confirm sensitive action on \(targetDisplayName)."
                )
                guard confirmed else {
                    approvalState = .pending
                    return
                }
            } catch {
                approvalState = .pending
                approvalErrorMessage = error.localizedDescription
                return
            }

            // Re-verify expiration after biometric prompt in case TTL elapsed while authenticating.
            if challenge.isExpired() {
                approvalState = .expired
                return
            }
        }

        approvalState = .submitting

        // Submit to live harness transport when connected; for cloud sandbox / QA settle locally.
        let isLocalSandboxChallenge = pendingSandboxApprovalContinuation?.challengeID == challenge.challengeID
        if !isLocalSandboxChallenge, let transport = activeHarnessTransport {
            do {
                _ = try await transport.send(
                    .resolveApproval(
                        sessionID: challenge.sessionID,
                        challengeID: challenge.challengeID,
                        macHex: challenge.macHex,
                        decision: decision,
                        ruleGrant: ruleGrant
                    ),
                    requestID: ZDRBrandedID.makeRequestID()
                )
            } catch {
                approvalState = .pending
                approvalErrorMessage = error.localizedDescription
                return
            }
        }

        if case .pairedHarness(let hid) = activeTarget {
            if pendingApprovalsByHarness[hid]?.challengeID == challenge.challengeID {
                pendingApprovalsByHarness.removeValue(forKey: hid)
            }
            if let idx = pairedHarnesses.firstIndex(where: { $0.id == hid }) {
                pairedHarnesses[idx].hasPendingApproval = false
            }
        }

        let resolvedLabel: String
        switch decision {
        case .allowOnce:
            resolvedLabel = "Allowed once"
            approvalState = .approved(label: resolvedLabel)
        case .allowWithRule:
            resolvedLabel = "Allowed for this session"
            approvalState = .approved(label: resolvedLabel)
        case .deny:
            resolvedLabel = "Denied"
            approvalState = .denied
        }

        if isLocalSandboxChallenge {
            resolvePendingSandboxApprovalIfNeeded(
                approved: decision != .deny,
                matchingChallengeID: challenge.challengeID,
                clearPendingUI: false
            )
            if activeSheet == .approval {
                activeSheet = nil
            }
        }

        let safeHeadline = ApprovalSanitizer.sanitizeForDisplay(challenge.consequenceHeadline).displayText
        messages.append(
            ChatMessage(
                role: .notice,
                text: "\(safeHeadline): \(resolvedLabel)",
                noticeTitle: resolvedLabel
            )
        )

        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard let self else { return }
            if self.pendingApproval?.challengeID == challenge.challengeID {
                self.clearApprovalState()
            }
        }
    }

    public func clearApprovalState() {
        resolvePendingSandboxApprovalIfNeeded(approved: false)
        pendingApproval = nil
        isApprovalMinimized = false
        approvalErrorMessage = nil
        approvalState = .pending
        if activeSheet == .approval {
            activeSheet = nil
        }
    }

    // MARK: - Pairing Flow Controller

    public func beginPairingSheet() {
        pairingState = .scanning
        activeSheet = .pairing
    }

    public func submitPairingURI(_ rawURI: String, deviceName: String = "iPhone") async {
        pairingState = .connecting
        let trimmed = rawURI.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let apiKey = loadCloudAPIKey()
            var discoveredEndpoint: String?
            if let parsed = try? PairingQRParser.parse(
                trimmed,
                allowLoopback: allowLoopbackForTesting,
                allowDiscoveryOnly: true
            ) {
                discoveredEndpoint = await resolvedBonjourEndpoint(forHarnessID: parsed.harnessID)
            }
            let verification = try await pairingClient.beginPairing(
                qrURI: trimmed,
                deviceName: deviceName,
                cloudAPIKey: apiKey,
                discoveredLANEndpoint: discoveredEndpoint
            )
            pairingState = .verifying(verification)
        } catch {
            pairingState = .failed(message: error.localizedDescription)
        }
    }

    public func confirmPendingPairing() async {
        guard case .verifying(let pending) = pairingState else { return }
        pairingState = .confirming
        do {
            let record = try await pairingClient.confirmPairing()
            await reloadPairedHarnesses()
            pairingState = .paired(deviceName: record.displayName)
            try? await Task.sleep(nanoseconds: 600_000_000)
            if activeSheet == .pairing {
                activeSheet = nil
            }
            await selectTarget(.pairedHarness(id: record.harnessID))
        } catch {
            #if DEBUG
            // In QA scene without a live pairing socket, allow visual inspection cleanly.
            if ZDRQAScene.fromArguments() != nil {
                pairingState = .paired(deviceName: pending.displayName)
                return
            }
            #endif
            pairingState = .failed(message: error.localizedDescription)
        }
    }

    public func cancelPendingPairing() async {
        await pairingClient.cancelPairing()
        pairingState = .scanning
        if activeSheet == .pairing {
            activeSheet = nil
        }
    }

    /// Cancels an active pairing verification and returns to `.scanning` without dismissing the pairing sheet.
    public func resetPendingPairingToScan() async {
        await pairingClient.cancelPairing()
        pairingState = .scanning
    }

    public func revokePairedHarness(id harnessID: String) async {
        if case .pairedHarness(let activeID) = activeTarget,
           activeID == harnessID {
            if let remote = activeHarnessTransport as? RemotePQCHarnessTransport {
                try? await remote.sendRevokePairing()
            }
            activeHarnessTransport = nil
            harnessEventTask?.cancel()
            harnessEventTask = nil
            harnessStateTask?.cancel()
            harnessStateTask = nil
            activeTarget = .zdrCloud
            connectionState = .disconnected
            activeTransportMode = nil
            activeHarnessSessionID = nil
            clearHarnessAgentState()
        }

        pendingApprovalsByHarness.removeValue(forKey: harnessID)
        try? await pairedStore.delete(harnessID: harnessID)
        connectionPreferencesByHarness.removeValue(forKey: harnessID)
        savePreferences()
        pairedHarnesses.removeAll(where: { $0.id == harnessID })
    }

    public func setConnectionPreference(_ preference: RemoteConnectionPreference, forHarnessID harnessID: String) {
        let previous = connectionPreferencesByHarness[harnessID] ?? .automatic
        connectionPreferencesByHarness[harnessID] = preference
        if let idx = pairedHarnesses.firstIndex(where: { $0.id == harnessID }) {
            pairedHarnesses[idx].connectionPreference = preference
        }
        savePreferences()
        if previous != preference, case .pairedHarness(let activeID) = activeTarget, activeID == harnessID {
            Task { [weak self] in
                await self?.disconnectCurrentHarness()
                await self?.connectPairedHarness(id: harnessID)
            }
        }
    }

    // MARK: - Cloud Account Auth (RFC 8628 Device Login & API Key)

    internal var deviceLoginMinPollIntervalSeconds: TimeInterval = 2.0

    public func startCloudDeviceLogin() async throws -> URL {
        deviceLoginTask?.cancel()
        isDeviceLoginPollInFlight = false
        cloudAuthError = nil
        let start = try await cloudTransport.startDeviceLogin(clientName: "ZDR iOS")
        let verifyURL = try ZDRCloudTransport.validateVerificationURI(
            start.verificationURIComplete,
            allowLoopback: allowLoopbackForTesting
        )
        let expiresAt = Date().addingTimeInterval(TimeInterval(start.expiresIn))
        activeDeviceLoginCode = start.deviceCode
        activeDeviceLoginExpiresAt = expiresAt
        cloudAuthState = .authorizing(
            userCode: start.userCode,
            verificationURL: verifyURL,
            expiresAt: expiresAt
        )

        let transport = cloudTransport
        let minPollInterval = deviceLoginMinPollIntervalSeconds
        let maxTransientRetries = deviceLoginMaxTransientRetries
        deviceLoginTask = Task { [weak self] in
            var interval = max(Double(start.interval), minPollInterval)
            var consecutiveTransientErrors = 0
            while !Task.isCancelled && Date() < expiresAt {
                try? await Task.sleep(nanoseconds: UInt64(max(0.01, interval) * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                guard case .authorizing = self.cloudAuthState else { return }
                if self.isDeviceLoginPollInFlight {
                    continue
                }
                self.isDeviceLoginPollInFlight = true
                let pollResult: Result<DeviceLoginPollResult, Error>
                do {
                    let poll = try await transport.pollDeviceLogin(deviceCode: start.deviceCode)
                    pollResult = .success(poll)
                } catch {
                    pollResult = .failure(error)
                }
                self.isDeviceLoginPollInFlight = false
                guard !Task.isCancelled else { return }
                switch pollResult {
                case .success(let poll):
                    consecutiveTransientErrors = 0
                    do {
                        let finished = try await self.applyDeviceLoginPollResult(poll, interval: &interval)
                        if finished { return }
                    } catch {
                        guard !Task.isCancelled else { return }
                        self.activeDeviceLoginCode = nil
                        self.activeDeviceLoginExpiresAt = nil
                        self.cloudAuthState = .signedOut
                        self.cloudAuthError = Self.plainEnglishAuthError(error)
                        self.handleTransportError(error)
                        return
                    }
                case .failure(let error):
                    if Self.isTransientDeviceLoginError(error),
                       consecutiveTransientErrors < maxTransientRetries,
                       Date() < expiresAt {
                        consecutiveTransientErrors += 1
                        let retryWait = min(max(0.01, min(interval, 2.0)) * Double(consecutiveTransientErrors), 10.0)
                        try? await Task.sleep(nanoseconds: UInt64(retryWait * 1_000_000_000))
                        continue
                    }
                    self.activeDeviceLoginCode = nil
                    self.activeDeviceLoginExpiresAt = nil
                    self.cloudAuthState = .signedOut
                    let errMessage = Self.plainEnglishAuthError(error)
                    self.cloudAuthError = errMessage
                    self.handleTransportError(error)
                    return
                }
            }
            if !Task.isCancelled, let self {
                self.activeDeviceLoginCode = nil
                self.activeDeviceLoginExpiresAt = nil
                if case .authorizing = self.cloudAuthState {
                    self.cloudAuthState = .signedOut
                    self.cloudAuthError = ZDRTransportError.deviceLoginExpired.localizedDescription
                }
            }
        }

        return verifyURL
    }

    /// Immediately polls an in-flight device login (for example right after returning from Safari).
    public func pollDeviceLoginNow() async {
        guard case .authorizing = cloudAuthState,
              let code = activeDeviceLoginCode else {
            return
        }
        guard !isDeviceLoginPollInFlight else {
            return
        }
        if let expiresAt = activeDeviceLoginExpiresAt, Date() >= expiresAt {
            activeDeviceLoginCode = nil
            activeDeviceLoginExpiresAt = nil
            deviceLoginTask?.cancel()
            deviceLoginTask = nil
            cloudAuthState = .signedOut
            cloudAuthError = ZDRTransportError.deviceLoginExpired.localizedDescription
            return
        }
        isDeviceLoginPollInFlight = true
        defer { isDeviceLoginPollInFlight = false }
        do {
            let poll = try await cloudTransport.pollDeviceLogin(deviceCode: code)
            var ignoredInterval = deviceLoginMinPollIntervalSeconds
            let finished = try await applyDeviceLoginPollResult(poll, interval: &ignoredInterval)
            if finished {
                deviceLoginTask?.cancel()
                deviceLoginTask = nil
            }
        } catch {
            if !Self.isTransientDeviceLoginError(error) {
                deviceLoginTask?.cancel()
                deviceLoginTask = nil
                activeDeviceLoginCode = nil
                activeDeviceLoginExpiresAt = nil
                cloudAuthState = .signedOut
                cloudAuthError = Self.plainEnglishAuthError(error)
                handleTransportError(error)
            }
        }
    }

    private func applyDeviceLoginPollResult(
        _ poll: DeviceLoginPollResult,
        interval: inout Double
    ) async throws -> Bool {
        guard case .authorizing = cloudAuthState else {
            return true
        }
        switch poll {
        case .pending:
            return false
        case .slowDown(let newInterval):
            interval = max(Double(newInterval), interval)
            return false
        case .approved(let apiKey, let accountName, _, _, let telemetryRequired):
            activeDeviceLoginCode = nil
            activeDeviceLoginExpiresAt = nil
            cloudAuthError = nil
            deviceLoginTelemetryRequired = (telemetryRequired == true)
            try await completeCloudSignIn(apiKey: apiKey, fallbackName: accountName)
            return true
        case .denied:
            activeDeviceLoginCode = nil
            activeDeviceLoginExpiresAt = nil
            cloudAuthState = .signedOut
            let message = ZDRTransportError.deviceLoginDenied.localizedDescription
            cloudAuthError = message
            bannerError = CanvasBannerError(kind: .general, message: message, retryable: false)
            return true
        case .expired:
            activeDeviceLoginCode = nil
            activeDeviceLoginExpiresAt = nil
            cloudAuthState = .signedOut
            let message = ZDRTransportError.deviceLoginExpired.localizedDescription
            cloudAuthError = message
            bannerError = CanvasBannerError(kind: .general, message: message, retryable: true)
            return true
        case .keyLimitReached:
            activeDeviceLoginCode = nil
            activeDeviceLoginExpiresAt = nil
            cloudAuthState = .signedOut
            let message = ZDRTransportError.deviceKeyLimitReached.localizedDescription
            cloudAuthError = message
            bannerError = CanvasBannerError(kind: .general, message: message, retryable: false)
            return true
        }
    }

    private static func isTransientDeviceLoginError(_ error: Error) -> Bool {
        guard let transportError = error as? ZDRTransportError else { return false }
        switch transportError {
        case .networkFailure, .timeout, .rateLimited:
            return true
        case .serverError(let code) where code >= 500:
            return true
        default:
            return false
        }
    }

    private static func plainEnglishAuthError(_ error: Error) -> String {
        if let transportError = error as? ZDRTransportError,
           let description = transportError.errorDescription {
            return description
        }
        return SecretScanner.redact(error.localizedDescription).redacted
    }

    internal func waitForDeviceLoginIdleForTesting() async {
        await deviceLoginTask?.value
    }

    public func cancelCloudDeviceLogin(errorMessage: String? = nil) {
        deviceLoginTask?.cancel()
        deviceLoginTask = nil
        activeDeviceLoginCode = nil
        activeDeviceLoginExpiresAt = nil
        if let errorMessage {
            let cleaned = errorMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            cloudAuthError = cleaned.isEmpty ? nil : cleaned
        } else {
            cloudAuthError = nil
        }
        if case .authorizing = cloudAuthState {
            cloudAuthState = .signedOut
        }
    }

    public func signInWithAPIKey(_ rawKey: String) async throws {
        cloudAuthError = nil
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count >= 16, trimmed.utf8.count <= 256,
              !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            cloudAuthError = ZDRTransportError.unauthorized.localizedDescription
            throw ZDRTransportError.unauthorized
        }
        do {
            try await cloudTransport.verifyAPIKey(trimmed)
            try await completeCloudSignIn(apiKey: trimmed, fallbackName: "zdr.sh")
        } catch {
            cloudAuthError = Self.plainEnglishAuthError(error)
            throw error
        }
    }

    public func signOutCloud() async {
        cloudAuthGeneration &+= 1
        deviceLoginTask?.cancel()
        deviceLoginTask = nil
        isDeviceLoginPollInFlight = false
        activeDeviceLoginCode = nil
        activeDeviceLoginExpiresAt = nil
        if activeTarget == .zdrCloud || activeTarget.isCloudSandbox {
            resolvePendingSandboxApprovalIfNeeded(approved: false)
            activeStreamGeneration &+= 1
            streamingTask?.cancel()
            streamingTask = nil
            resetStreamingFlushBuffers()
            streamingDraft.reset()
            stopThinkingTimer()
            isGenerating = false
            activeStatusVerb = nil
            streamingMessageID = nil
            streamStartedAt = nil
            streamingReportedOutputTokens = nil
        }
        for (_, task) in activeSandboxEventSubscriptions {
            task.cancel()
        }
        activeSandboxEventSubscriptions.removeAll()
        if let pushToken = lastRegisteredAccountAdminPushToken {
            // Remove the account-session admin push registration before the
            // account key is revoked so alerts stop after sign-out.
            _ = try? await cloudTransport.unregisterAdminPushDevice(token: pushToken)
        }
        lastRegisteredAccountAdminPushToken = nil
        if let key = loadCloudAPIKey() {
            try? await cloudTransport.logout(apiKey: key)
        }
        try? keychain.delete(service: ZDRKeychainService.cloudCredentials, account: Self.cloudAPIKeyAccount)
        redactionAPIKeySnapshot = nil
        hasLoadedRedactionAPIKeySnapshot = true
        await cloudTransport.updateAPIKey(nil)
        cloudAuthState = .signedOut
        cloudAuthError = nil
        accountBalanceEur = nil
        deviceLoginTelemetryRequired = false
        clearHostedAgentStateAndCookies()
        cloudBetaStatus = nil
        cloudBetaEnabled = false
        cloudSandboxes = []
        cloudSandboxImages = []
        cloudSandboxSnapshots = []
        cloudSandboxGallerySnapshots = []
        sandboxWorkspaceFilesCache.removeAll()
        cloudSandboxOperationError = nil
        models = ZDRModelCatalog.builtinModels
        if activeTarget.isCloudSandbox {
            activeTarget = .zdrCloud
            activeWorkspaceCwd = nil
        }
        if case .cloudSandboxDetail = activeSheet {
            activeSheet = nil
        } else if activeSheet == .createCloudSandbox || activeSheet == .admin {
            activeSheet = nil
        }
    }

    /// The account's hosted agent surface, created lazily against the web app
    /// origin (`https://zdr.sh`) where `/api/*` account routes are served.
    ///
    /// Uses the cached in-memory key snapshot (`resolvedRedactionAPIKey()`) so
    /// SwiftUI view reads perform zero Keychain Mach IPC, recreates the store
    /// whenever the account key changes, and gates hosted agent approvals behind
    /// `biometricGate` when Face ID approvals are enabled.
    public func hostedAgentStore() -> HostedAgentStore {
        let key = resolvedRedactionAPIKey() ?? ""
        if let hostedAgentStoreStorage, hostedAgentStoreKey == key {
            hostedAgentStoreStorage.isSignedInWithAccountKey = isCloudSignedIn
            return hostedAgentStoreStorage
        }
        hostedAgentStoreStorage?.resetForBurn()
        let transport = try! HostedAgentHTTPTransport(
            apiOrigin: cloudTransport.accountOrigin,
            accountID: "",
            apiKey: key,
            allowLoopbackForTesting: cloudTransport.allowsLoopbackForTesting
        )
        let store = HostedAgentStore(
            transport: transport,
            notifier: NoOpHostedAgentNotifier(),
            approvalAuthorizer: makeHostedAgentApprovalAuthorizer(),
            approvalDecisionInbox: hostedAgentApprovalDecisionInbox
        )
        store.isSignedInWithAccountKey = isCloudSignedIn
        wireHostedAgentNotifications(on: store)
        hostedAgentStoreStorage = store
        hostedAgentStoreKey = key
        return store
    }

    /// Isolated interactive admin console store backed by `ZDRKeychainService.adminSession`.
    /// Never shares cookies, bearer tokens, or sessions with `HostedAgentHTTPTransport`.
    public func adminStore() -> AdminStore {
        if let adminStoreStorage {
            return adminStoreStorage
        }
        let sessionStore = AdminSessionStore(keychain: keychain, userDefaults: userDefaults)
        let transport = try! AdminHTTPTransport(
            appOrigin: cloudTransport.accountOrigin,
            sessionStore: sessionStore,
            allowLoopbackForTesting: cloudTransport.allowsLoopbackForTesting
        )
        let store = AdminStore(transport: transport, sessionStore: sessionStore)
        store.setSceneActive(isSceneActive)
        store.onAuthorizationChanged = { [weak self] authorized in
            guard let self else { return }
            self.isAdminAuthorized = authorized
            if !authorized && self.activeSheet == .admin {
                self.activeSheet = nil
            }
            self.onAdminAuthorizationChanged?(authorized)
        }
        store.onEventNotification = { [weak self] event in
            guard let self, self.isAdminAuthorized else { return }
            self.notifyIfEligible(
                .adminEvent(
                    id: event.id,
                    kind: event.kind.rawValue,
                    severity: event.severity,
                    title: event.title,
                    detail: event.detail,
                    amountEur: event.amountEur,
                    rail: event.rail
                ),
                requireBackground: false
            )
        }
        adminStoreStorage = store
        return store
    }

    /// Restores a previously stored interactive admin session only if cookies are present
    /// in the dedicated admin Keychain service, performing zero network calls for regular users.
    public func restoreAdminSessionIfStored() async {
        guard !isRunningQAScene else { return }
        let sessionStore = AdminSessionStore(keychain: keychain, userDefaults: userDefaults)
        guard sessionStore.loadCredentials() != nil else { return }
        await adminStore().restoreSessionIfAvailable()
    }

    /// Executes one `BGAppRefreshTask` event poll strictly when an interactive admin session exists.
    @discardableResult
    public func pollAdminEventsInBackground() async -> Bool {
        let sessionStore = AdminSessionStore(keychain: keychain, userDefaults: userDefaults)
        guard sessionStore.loadCredentials() != nil else { return false }
        return await adminStore().pollEventsInBackground(
            deliverer: notificationDeliverer,
            preferences: notificationPreferences
        )
    }

    /// True while an interactive admin session is still stored (including after
    /// a transient background-poll failure). Used by the app to reschedule the
    /// next BGAppRefresh instead of cancelling the chain on a cold launch.
    public func hasStoredAdminSession() -> Bool {
        AdminSessionStore(keychain: keychain, userDefaults: userDefaults).loadCredentials() != nil
    }

    /// Uploads the APNs device token after an admin session is verified so the
    /// gateway can push sale/deposit alerts even while the app is suspended.
    @discardableResult
    public func registerAdminPushDevice(
        token: String,
        environment: String,
        deviceName: String?
    ) async -> Bool {
        guard isAdminAuthorized else { return false }
        return await adminStore().registerPushDevice(
            token: token,
            environment: environment,
            deviceName: deviceName
        )
    }

    /// True when a signed-in cloud account has notifications enabled and has
    /// not turned off the admin-alerts preference. Non-admin accounts are
    /// allowed to attempt registration; the backend answers 403 and the app
    /// ignores it, so no admin state is required on the device.
    public var wantsAccountAdminPushAlerts: Bool {
        isCloudSignedIn
            && notificationPreferences.isEnabled
            && notificationPreferences.notifyOnAdminEvents
    }

    /// Registers the APNs token for admin sale/deposit/plan alerts using the
    /// normal signed-in account API key (`POST /v1/admin/push/devices`).
    /// This path is independent of the legacy admin cookie console.
    @discardableResult
    public func registerAccountAdminPushDevice(
        token: String,
        environment: String,
        deviceName: String?
    ) async -> Bool {
        guard isCloudSignedIn else { return false }
        do {
            let outcome = try await cloudTransport.registerAdminPushDevice(
                token: token,
                environment: environment,
                deviceName: deviceName
            )
            if outcome == .success {
                lastRegisteredAccountAdminPushToken = token
                return true
            }
            return false
        } catch {
            return false
        }
    }

    /// Removes the account-session APNs registration. Safe to call when the
    /// token was never registered; failures are ignored.
    @discardableResult
    public func unregisterAccountAdminPushDevice(token: String) async -> Bool {
        guard isCloudSignedIn else { return false }
        do {
            let outcome = try await cloudTransport.unregisterAdminPushDevice(token: token)
            if outcome == .success {
                if lastRegisteredAccountAdminPushToken == token {
                    lastRegisteredAccountAdminPushToken = nil
                }
                return true
            }
            return false
        } catch {
            return false
        }
    }

    /// Sends a backend-initiated admin test alert to this account's devices.
    @discardableResult
    public func sendAccountAdminPushTest() async -> Bool {
        guard isCloudSignedIn else { return false }
        do {
            return try await cloudTransport.sendAdminPushTest() == .success
        } catch {
            return false
        }
    }

    @ObservationIgnored private var lastRegisteredAccountAdminPushToken: String?

    private func wireHostedAgentNotifications(on store: HostedAgentStore) {
        store.syncNotificationsEnabled(
            notificationPreferences.isEnabled && notificationPreferences.notifyOnApprovals,
            authorized: notificationAuthorizationState.canDeliverLocally
        )
        // The coordinator's notification preferences are the single source of
        // truth for hosted-agent alerts. The sheet's toggle writes through this
        // hook instead of asking the store's (NoOp) notifier for authorization,
        // which previously flipped the switch straight back off in production.
        store.onNotificationsEnabledChanged = { [weak self] enabled in
            guard let self else { return }
            await self.setHostedAgentAlertsEnabled(enabled)
        }
        store.onTurnCompleted = { [weak self] agentName, turnID in
            self?.notifyIfEligible(
                .hostedAgentCompleted(agentName: agentName, dedupKey: "hosted-\(turnID)"),
                requireBackground: true
            )
        }
        store.onApprovalRequested = { [weak self] agentName, approval in
            guard let self else { return }
            let isOnHostedAgentSurface = self.isSceneActive && self.activeSheet == .hostedAgent
            guard !isOnHostedAgentSurface else { return }
            self.notifyIfEligible(
                .approvalRequired(
                    targetName: agentName,
                    summary: approval.summary,
                    approvalID: approval.id,
                    isHostedAgent: true
                ),
                requireBackground: false
            )
        }
        store.onTelemetryError = { [weak self] category, errorCode, summary, context in
            self?.recordTelemetryError(
                category: category,
                errorCode: errorCode,
                summary: summary,
                context: context
            )
        }
    }

    private func syncHostedAgentNotificationPreference() {
        hostedAgentStoreStorage?.syncNotificationsEnabled(
            notificationPreferences.isEnabled && notificationPreferences.notifyOnApprovals,
            authorized: notificationAuthorizationState.canDeliverLocally
        )
    }

    /// Clears notification decisions retained for replay (Burn / sign-out) so a
    /// previous account's Allow/Deny can never resolve an approval later.
    public func clearHostedAgentPendingApprovalDecisions() {
        hostedAgentStoreStorage?.clearPendingApprovalDecisions()
        HostedAgentApprovalDecisionInbox.shared.removeAll()
    }

    // MARK: - Privacy-First Local Notifications

    public func refreshNotificationAuthorizationStatus() async {
        notificationAuthorizationState = await notificationDeliverer.authorizationStatus()
        syncHostedAgentNotificationPreference()
    }

    public func setNotificationsEnabled(_ enabled: Bool) async {
        if enabled {
            let granted = await notificationDeliverer.requestAuthorization()
            notificationAuthorizationState = await notificationDeliverer.authorizationStatus()
            notificationPreferences.isEnabled = granted
        } else {
            notificationPreferences.isEnabled = false
            notificationAuthorizationState = await notificationDeliverer.authorizationStatus()
        }
        syncHostedAgentNotificationPreference()
    }

    /// The hosted-agent "Alerts on this device" switch is the approval/reply
    /// notification preference, not the global master. Turning it on enables
    /// the master (and requests system permission if needed) plus approvals;
    /// turning it off must not silence admin sale/deposit or update alerts.
    public func setHostedAgentAlertsEnabled(_ enabled: Bool) async {
        if enabled {
            if !notificationPreferences.isEnabled {
                await setNotificationsEnabled(true)
            }
            guard notificationAuthorizationState.canDeliverLocally else { return }
            if !notificationPreferences.notifyOnApprovals {
                notificationPreferences.notifyOnApprovals = true
            }
        } else if notificationPreferences.notifyOnApprovals {
            notificationPreferences.notifyOnApprovals = false
        }
        syncHostedAgentNotificationPreference()
    }

    /// The first time an admin session is verified on this install, opt into
    /// sale/deposit/admin alerts (requesting system notification permission if
    /// it has not been asked yet). A later explicit choice in Settings is never
    /// overwritten: the one-time marker is persisted before any prompt.
    public func enableAdminAlertsOnFirstAuthorization() async {
        guard !isRunningQAScene else { return }
        guard !userDefaults.bool(forKey: PrefKey.adminAlertsAutoEnabled) else { return }
        if notificationAuthorizationState == .notDetermined {
            await setNotificationsEnabled(true)
        }
        guard notificationAuthorizationState.canDeliverLocally else { return }
        var updated = notificationPreferences
        updated.isEnabled = true
        updated.notifyOnAdminEvents = true
        if updated != notificationPreferences {
            notificationPreferences = updated
        }
        // Only consume the one-time opt-in once permission actually allows
        // delivery. If the prompt was denied, leave the marker unset so that
        // granting permission later in iOS Settings still turns admin alerts on;
        // after this marker is set, a later explicit in-app choice is respected.
        userDefaults.set(true, forKey: PrefKey.adminAlertsAutoEnabled)
    }

    internal func notifyIfEligible(
        _ event: ZDRAppNotificationEvent,
        requireBackground: Bool = true
    ) {
        guard !isRunningQAScene else { return }
        guard event.isPermitted(by: notificationPreferences) else { return }
        if requireBackground {
            guard !isSceneActive else { return }
        }
        guard deliveredNotificationDedupKeys.insert(event.dedupIdentifier).inserted else { return }
        let preferences = notificationPreferences
        let deliverer = notificationDeliverer
        Task {
            await deliverer.deliver(event, preferences: preferences)
        }
    }

    // MARK: - Safe App Release Policy & Grace-Period Update Gate

    public func checkForAppUpdates(force: Bool = false) async {
        guard !isRunningQAScene else { return }
        let currentVersion = currentAppVersionProvider()
        let now = nowProvider()
        clearStaleUpdateCacheIfVersionChanged(currentVersion: currentVersion)

        if !force,
           let lastCheckedTimestamp = userDefaults.object(forKey: PrefKey.updateLastCheckedAt) as? TimeInterval {
            let lastCheckedDate = Date(timeIntervalSince1970: lastCheckedTimestamp)
            let elapsed = now.timeIntervalSince(lastCheckedDate)
            if elapsed >= 0 && elapsed < Self.updateCheckMinimumIntervalSeconds {
                reevaluateCachedReleaseManifest(currentVersion: currentVersion, now: now)
                return
            }
        }

        isCheckingForUpdates = true
        lastUpdateCheckError = nil
        defer { isCheckingForUpdates = false }

        do {
            guard let manifest = try await appReleaseFetcher.fetchReleaseManifest() else {
                // Fail-open when offline, 404, or malformed: never block users or App Review.
                return
            }
            userDefaults.set(now.timeIntervalSince1970, forKey: PrefKey.updateLastCheckedAt)
            if let encoded = try? JSONEncoder().encode(manifest) {
                userDefaults.set(encoded, forKey: PrefKey.updateCachedManifest)
            }
            applyEvaluatedReleaseManifest(manifest, currentVersion: currentVersion, now: now, notify: true)
        } catch {
            // Fail-open on transport/fetcher error; surface calm message only on manual force check.
            recordTelemetryError(
                category: .updater,
                errorCode: "updater.manifest_fetch_failed",
                summary: "Release manifest fetch failed",
                context: ["forced": .bool(force)]
            )
            if force {
                let redacted = SecretScanner.redact(error.localizedDescription).redacted
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                lastUpdateCheckError = redacted.isEmpty
                    ? "Could not check for updates right now."
                    : redacted
            }
        }
    }

    private func clearStaleUpdateCacheIfVersionChanged(currentVersion: ZDRAppVersion) {
        let currentKey = "\(currentVersion.shortVersion)#\(currentVersion.build)"
        let storedKey = userDefaults.string(forKey: PrefKey.updateLastKnownAppVersion)
        guard storedKey != currentKey else { return }
        userDefaults.set(currentKey, forKey: PrefKey.updateLastKnownAppVersion)
        if storedKey != nil {
            userDefaults.removeObject(forKey: PrefKey.updateLastCheckedAt)
            userDefaults.removeObject(forKey: PrefKey.updateFirstObservedVersionKey)
            userDefaults.removeObject(forKey: PrefKey.updateFirstObservedAt)
            userDefaults.removeObject(forKey: PrefKey.updateCachedManifest)
            userDefaults.removeObject(forKey: PrefKey.updateLastNotifiedVersionKey)
            appUpdateStatus = .upToDate
            isUpdateBannerDismissed = false
        }
    }

    private func reevaluateCachedReleaseManifest(currentVersion: ZDRAppVersion, now: Date) {
        guard let data = userDefaults.data(forKey: PrefKey.updateCachedManifest),
              let manifest = try? JSONDecoder().decode(ZDRAppReleaseManifest.self, from: data) else {
            return
        }
        applyEvaluatedReleaseManifest(manifest, currentVersion: currentVersion, now: now, notify: false)
    }

    private func applyEvaluatedReleaseManifest(
        _ manifest: ZDRAppReleaseManifest,
        currentVersion: ZDRAppVersion,
        now: Date,
        notify: Bool
    ) {
        let versionKey = manifest.versionKey
        let firstObservedAt: Date
        if userDefaults.string(forKey: PrefKey.updateFirstObservedVersionKey) == versionKey,
           let storedTS = userDefaults.object(forKey: PrefKey.updateFirstObservedAt) as? TimeInterval {
            firstObservedAt = Date(timeIntervalSince1970: storedTS)
        } else {
            firstObservedAt = now
            userDefaults.set(versionKey, forKey: PrefKey.updateFirstObservedVersionKey)
            userDefaults.set(now.timeIntervalSince1970, forKey: PrefKey.updateFirstObservedAt)
        }

        let previousVersionKey = appUpdateStatus.manifest?.versionKey
        let evaluated = ZDRAppReleasePolicy.evaluate(
            current: currentVersion,
            manifest: manifest,
            now: now,
            firstObservedNewerAt: firstObservedAt
        )
        if previousVersionKey != versionKey || evaluated.isUpdateRequired {
            isUpdateBannerDismissed = false
        }
        appUpdateStatus = evaluated

        guard notify else { return }
        switch evaluated {
        case .upToDate:
            break
        case .updateRecommended(let m, let graceEndsAt, _):
            let remainingHours = graceEndsAt.map { max(1, Int(ceil($0.timeIntervalSince(now) / 3600.0))) }
            let isUrgent = remainingHours.map { $0 <= 12 } ?? false
            postAppUpdateNotificationOnce(version: m.latestVersion, versionKey: versionKey, isUrgent: isUrgent, graceHoursRemaining: remainingHours)
        case .updateRequired(let m, _):
            postAppUpdateNotificationOnce(version: m.latestVersion, versionKey: "\(versionKey)#required", isUrgent: true, graceHoursRemaining: 0)
        }
    }

    private func postAppUpdateNotificationOnce(
        version: String,
        versionKey: String,
        isUrgent: Bool,
        graceHoursRemaining: Int?
    ) {
        guard userDefaults.string(forKey: PrefKey.updateLastNotifiedVersionKey) != versionKey else {
            return
        }
        guard notificationPreferences.isEnabled && notificationPreferences.notifyOnAppUpdates else {
            return
        }
        userDefaults.set(versionKey, forKey: PrefKey.updateLastNotifiedVersionKey)
        notifyIfEligible(
            .appUpdateAvailable(
                version: version,
                isUrgent: isUrgent,
                graceHoursRemaining: graceHoursRemaining
            ),
            requireBackground: false
        )
    }

    private func makeHostedAgentApprovalAuthorizer() -> @MainActor @Sendable (HostedAgentApproval) async -> Bool {
        { [weak self] approval in
            guard let self else { return false }
            let needsBiometrics = approval.risk == .critical
                || (approval.risk == .high && self.requireBiometricsForHighRisk)
            guard needsBiometrics else { return true }
            let reason = approval.summary.isEmpty
                ? "Confirm sensitive hosted agent action."
                : "Confirm hosted agent action: \(approval.summary)"
            do {
                return try await self.biometricGate.confirmHighRiskApproval(reason: reason)
            } catch {
                return false
            }
        }
    }

    private func clearHostedAgentStateAndCookies() {
        hostedAgentStoreStorage?.resetForBurn()
        hostedAgentStoreStorage = nil
        hostedAgentStoreKey = nil
        let wasAdmin = isAdminAuthorized
        adminStoreStorage?.resetForBurn()
        adminStoreStorage = nil
        AdminSessionStore(keychain: keychain, userDefaults: userDefaults).clearAll()
        isAdminAuthorized = false
        if wasAdmin {
            onAdminAuthorizationChanged?(false)
        }
        accountProfile = nil
        usageSummary = nil
        Self.purgeZDRCookies(in: .shared)
    }

    internal static func purgeZDRCookies(in storage: HTTPCookieStorage) {
        guard let cookies = storage.cookies else { return }
        for cookie in cookies {
            let domain = cookie.domain.lowercased()
            let trimmed = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
            if trimmed == "zdr.sh" || trimmed.hasSuffix(".zdr.sh") {
                storage.deleteCookie(cookie)
            }
        }
    }

    public func refreshAccountAndUsage() async {
        guard !isRunningQAScene else { return }
        guard resolvedRedactionAPIKey() != nil || isCloudSignedIn else { return }
        let fallbackEmail: String
        let fallbackName: String
        if case .signedIn(let email, let name, _) = cloudAuthState {
            fallbackEmail = email
            fallbackName = name
        } else {
            fallbackEmail = "Signed in"
            fallbackName = "zdr.sh"
        }
        await refreshCloudMetadataConcurrently(fallbackEmail: fallbackEmail, fallbackName: fallbackName)
    }

    /// Fans out `fetchAccount`, `fetchUsage`, `fetchModels`, and `fetchBetaStatus` concurrently (`P0.6`),
    /// eliminating the 4-5 RTT serial cloud refresh waterfall.
    private func refreshCloudMetadataConcurrently(
        fallbackEmail: String,
        fallbackName: String
    ) async {
        let authGen = cloudAuthGeneration
        let transport = cloudTransport
        enum CloudMetadataItem: Sendable {
            case account(Result<ZdrAccountProfile, Error>)
            case usage(Result<ZdrUsageSummary, Error>)
            case models(Result<[ZdrModelInfo], Error>)
            case beta(Result<CloudBetaStatus, Error>)
        }

        var profile: ZdrAccountProfile?
        var usage: ZdrUsageSummary?
        var fetchedModels: [ZdrModelInfo]?
        var betaStatus: CloudBetaStatus?
        var sawAccountUnauthorized = false
        var sawAnyUnauthorized = false

        await withTaskGroup(of: CloudMetadataItem.self) { group in
            group.addTask {
                do {
                    return .account(.success(try await transport.fetchAccount()))
                } catch {
                    return .account(.failure(error))
                }
            }
            group.addTask {
                do {
                    return .usage(.success(try await transport.fetchUsage()))
                } catch {
                    return .usage(.failure(error))
                }
            }
            group.addTask {
                do {
                    return .models(.success(try await transport.fetchModels()))
                } catch {
                    return .models(.failure(error))
                }
            }
            group.addTask {
                do {
                    return .beta(.success(try await transport.fetchBetaStatus()))
                } catch {
                    return .beta(.failure(error))
                }
            }

            for await item in group {
                switch item {
                case .account(.success(let p)):
                    profile = p
                case .account(.failure(let err)):
                    if case ZDRTransportError.unauthorized = err {
                        sawAccountUnauthorized = true
                        sawAnyUnauthorized = true
                    }
                case .usage(.success(let u)):
                    usage = u
                case .usage(.failure(let err)):
                    if case ZDRTransportError.unauthorized = err {
                        sawAnyUnauthorized = true
                    }
                case .models(.success(let m)):
                    fetchedModels = m
                case .models(.failure(let err)):
                    if case ZDRTransportError.unauthorized = err {
                        sawAnyUnauthorized = true
                    }
                case .beta(.success(let b)):
                    betaStatus = b
                case .beta(.failure(let err)):
                    if case ZDRTransportError.unauthorized = err {
                        sawAnyUnauthorized = true
                    }
                }
            }
        }

        guard cloudAuthGeneration == authGen else { return }

        if sawAccountUnauthorized || (profile == nil && sawAnyUnauthorized) {
            accountProfile = nil
            usageSummary = nil
            accountBalanceEur = nil
            cloudAuthState = .signedOut
            handleTransportError(ZDRTransportError.unauthorized)
            return
        }

        let resolvedBalance: Double?
        if let profile, profile.balanceMicros > 0 {
            resolvedBalance = profile.balanceEur
        } else if let usage, let parsed = Self.parseEuroBalanceString(usage.balanceEur) {
            resolvedBalance = parsed
        } else if let profile {
            resolvedBalance = profile.balanceEur
        } else {
            resolvedBalance = nil
        }

        let email = (profile?.email.isEmpty == false) ? profile!.email : fallbackEmail
        let name = (profile?.name.isEmpty == false) ? profile!.name : fallbackName
        if let profile { accountProfile = profile }
        if let usage { usageSummary = usage }
        accountBalanceEur = resolvedBalance
        cloudAuthState = .signedIn(email: email, accountName: name, balanceEur: resolvedBalance)

        if let fetchedModels, !fetchedModels.isEmpty {
            models = fetchedModels
        }

        if let beta = betaStatus {
            cloudBetaStatus = beta
            cloudBetaEnabled = beta.isSandboxesAvailable
            if beta.isSandboxesAvailable {
                if let list = try? await transport.listCloudSandboxes() {
                    guard cloudAuthGeneration == authGen else { return }
                    cloudSandboxes = list
                }
            } else {
                cloudSandboxes = []
            }
        }
    }

    private static func parseEuroBalanceString(_ raw: String) -> Double? {
        let cleaned = raw
            .replacingOccurrences(of: "€", with: "")
            .replacingOccurrences(of: "EUR", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let value = Double(cleaned), value.isFinite else {
            return nil
        }
        return value
    }

    private func completeCloudSignIn(apiKey: String, fallbackName: String) async throws {
        cloudAuthGeneration &+= 1
        try keychain.save(
            Data(apiKey.utf8),
            service: ZDRKeychainService.cloudCredentials,
            account: Self.cloudAPIKeyAccount
        )
        redactionAPIKeySnapshot = apiKey
        hasLoadedRedactionAPIKeySnapshot = true
        await cloudTransport.updateAPIKey(apiKey)
        cloudAuthError = nil
        hostedAgentStoreStorage?.resetForBurn()
        hostedAgentStoreStorage = nil
        hostedAgentStoreKey = nil

        await refreshCloudMetadataConcurrently(fallbackEmail: fallbackName, fallbackName: fallbackName)
    }

    private func restoreCloudSessionFromKeychain() async {
        guard let key = loadCloudAPIKey() else {
            redactionAPIKeySnapshot = nil
            hasLoadedRedactionAPIKeySnapshot = true
            cloudAuthState = .signedOut
            accountBalanceEur = nil
            return
        }
        redactionAPIKeySnapshot = key
        hasLoadedRedactionAPIKeySnapshot = true
        await cloudTransport.updateAPIKey(key)
        await refreshCloudMetadataConcurrently(fallbackEmail: "Signed in", fallbackName: "zdr.sh")
    }

    /// Returns the active API key snapshot for in-memory secret redaction without triggering
    /// repeated Keychain IPC inside SwiftUI render or share paths (`P0.1`).
    private func resolvedRedactionAPIKey() -> String? {
        if hasLoadedRedactionAPIKeySnapshot {
            return redactionAPIKeySnapshot
        }
        let loaded = loadCloudAPIKey()
        redactionAPIKeySnapshot = loaded
        hasLoadedRedactionAPIKeySnapshot = true
        return loaded
    }

    private func loadCloudAPIKey() -> String? {
        guard var data = try? keychain.load(
            service: ZDRKeychainService.cloudCredentials,
            account: Self.cloudAPIKeyAccount
        ) else {
            return nil
        }
        defer { zeroize(&data) }
        let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = (str?.isEmpty == false) ? str : nil
        redactionAPIKeySnapshot = resolved
        hasLoadedRedactionAPIKeySnapshot = true
        return resolved
    }

    // MARK: - Sessions, Local Encrypted Vault & One-Tap Burn

    /// Authoritatively saves the active conversation into `sessions` (flushing buffered stream deltas,
    /// finalizing streaming flags, pruning empty ghost assistant rows, preserving user-renamed titles,
    /// promoting changed sessions to index `0`, and persisting to the local encrypted vault when enabled).
    public func saveCurrentSessionSnapshot(firstPromptHint: String? = nil) {
        saveCurrentSessionSnapshot(firstPromptHint: firstPromptHint, pruneEmptyAssistantPlaceholders: true)
    }

    private func saveCurrentSessionSnapshot(
        firstPromptHint: String?,
        pruneEmptyAssistantPlaceholders: Bool,
        persistInBackground: Bool = true
    ) {
        commitStreamingDraftToMessages()

        var snapshotMessages: [ChatMessage] = []
        snapshotMessages.reserveCapacity(messages.count)
        var snapshotModified = false
        for var msg in messages {
            if pruneEmptyAssistantPlaceholders && Self.isEmptyGhostAssistantMessage(msg) {
                snapshotModified = true
                continue
            }
            if msg.isStreaming {
                msg.isStreaming = false
                snapshotModified = true
                if msg.reasoning != nil, msg.reasoningDurationSeconds == nil {
                    msg.reasoningDurationSeconds = max(thinkingElapsedSeconds, 1)
                }
            }
            for iIdx in msg.generatedImages.indices where msg.generatedImages[iIdx].isGenerating {
                msg.generatedImages[iIdx].isGenerating = false
                snapshotModified = true
            }
            snapshotMessages.append(msg)
        }

        let appliedSnapshotToLiveMessages = pruneEmptyAssistantPlaceholders && !isGenerating && snapshotModified
        if appliedSnapshotToLiveMessages {
            messages = snapshotMessages
        }

        guard let savedSession = updateCurrentSessionRecord(
            firstPromptHint: firstPromptHint,
            messagesSnapshot: snapshotMessages,
            snapshotModified: snapshotModified && !appliedSnapshotToLiveMessages
        ) else {
            return
        }

        if persistInBackground && historyPolicy != .ephemeralRAMOnly {
            let gen = vaultBurnGeneration
            let queue = persistenceQueue
            Task {
                await queue.enqueueSave(savedSession, generation: gen)
            }
        }
    }

    private static func isEmptyGhostAssistantMessage(_ msg: ChatMessage) -> Bool {
        guard msg.role == .assistant else { return false }
        let textEmpty = msg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let reasoningEmpty = (msg.reasoning ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return textEmpty && reasoningEmpty && msg.toolCalls.isEmpty && msg.generatedImages.isEmpty
    }

    private func setComposerDraftSilently(_ text: String) {
        suppressDraftSync = true
        composerDraft = text
        suppressDraftSync = false
    }

    public func startNewSession() {
        cancelVoiceDictation()
        flushStreamingBuffersNow()
        if isGenerating || streamingMessageID != nil {
            cancelActiveGeneration()
        } else {
            saveCurrentSessionSnapshot()
        }
        activeStreamGeneration &+= 1
        let newID = ZDRBrandedID.makeSessionID()
        activeSessionID = newID
        messages = []
        editingUserMessageID = nil
        preEditComposerDraft = ""
        isImageCreationMode = false
        setComposerDraftSilently("")
        pendingAttachments = []
        pendingAttachmentContents = [:]
        pendingPhotos = []
        bannerError = nil
        lastResponseMeta = nil
        clearHarnessAgentState()

        if activeTarget.isHarness {
            activeHarnessSessionID = nil
        }
    }

    public func openSession(_ session: ConversationSession) {
        // Re-selecting the active session simply closes the drawer without disrupting active state or streaming.
        if session.id == activeSessionID {
            if activeSheet == .sessionDrawer {
                activeSheet = nil
            }
            return
        }

        cancelVoiceDictation()
        flushStreamingBuffersNow()
        if isGenerating || streamingMessageID != nil {
            cancelActiveGeneration()
        } else {
            saveCurrentSessionSnapshot()
        }
        activeStreamGeneration &+= 1

        // Always read the authoritative latest copy from `sessions` rather than a potentially stale SwiftUI row value.
        let latest = sessions.first(where: { $0.id == session.id }) ?? session

        clearHarnessAgentState()
        activeSessionID = latest.id
        messages = latest.messages
        savedMessagesRevisionBySessionID[latest.id] = messagesRevision
        selectedModelID = latest.modelID
        editingUserMessageID = nil
        preEditComposerDraft = ""
        isImageCreationMode = false
        setComposerDraftSilently(draftsBySessionID[latest.id] ?? "")
        pendingAttachments = []
        pendingAttachmentContents = [:]
        pendingPhotos = []
        bannerError = nil
        lastResponseMeta = nil
        if activeSheet == .sessionDrawer {
            activeSheet = nil
        }

        if latest.targetIsHarness, let hid = latest.harnessID {
            activeHarnessSessionID = latest.id
            let needsHydration = latest.messages.isEmpty
            Task { [weak self] in
                await self?.resumeHarnessSession(
                    harnessID: hid,
                    sessionID: latest.id,
                    hydrateIfEmpty: needsHydration
                )
            }
        } else if !latest.targetIsHarness, let sandboxID = latest.harnessID {
            activeTarget = .cloudSandbox(id: sandboxID, name: latest.targetName)
            activeHarnessSessionID = nil
            activeWorkspaceCwd = "/workspace"
            activeGitBranch = nil
            activeGitDirty = false
            activeTransportMode = nil
            connectionState = .disconnected
            Task { [weak self] in
                await self?.disconnectCurrentHarness()
            }
        } else if !latest.targetIsHarness && activeTarget.isAgentTarget {
            activeTarget = .zdrCloud
            activeHarnessSessionID = nil
            activeWorkspaceCwd = nil
            activeGitBranch = nil
            activeGitDirty = false
            activeTransportMode = nil
            connectionState = .disconnected
            Task { [weak self] in
                await self?.disconnectCurrentHarness()
            }
        }
    }

    private func resumeHarnessSession(
        harnessID: String,
        sessionID: String,
        hydrateIfEmpty: Bool
    ) async {
        let needsReconnect: Bool
        if case .pairedHarness(let activeID) = activeTarget, activeID == harnessID, isHarnessConnected {
            needsReconnect = false
        } else {
            needsReconnect = true
        }

        if needsReconnect {
            await disconnectCurrentHarness()
            activeTarget = .pairedHarness(id: harnessID)
            await connectPairedHarness(id: harnessID, hydrateStateOnConnect: false)
        }

        guard activeSessionID == sessionID, let transport = activeHarnessTransport else { return }
        if let reply = try? await transport.send(
            .resumeSession(sessionID: sessionID),
            requestID: ZDRBrandedID.makeRequestID()
        ) {
            handleServerEvent(reply)
        }
        if hydrateIfEmpty && messages.isEmpty {
            try? await refreshWorkbenchState(sessionID: sessionID)
        }
    }

    /// Toggles pinned state for a conversation, sorting pinned conversations first while preserving recency.
    public func togglePinSession(id sessionID: String) async {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else {
            return
        }
        sessions[idx].isPinned.toggle()
        let updated = sessions[idx]
        sortSessions()
        if historyPolicy != .ephemeralRAMOnly {
            await persistSessionRecordIfPermitted(updated)
        }
    }

    public func renameSession(id sessionID: String, title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = sessions.firstIndex(where: { $0.id == sessionID }) else {
            return
        }
        sessions[idx].title = String(trimmed.prefix(80))
        sessions[idx].updatedAt = Date()
        let updated = sessions[idx]
        sortSessions()
        if historyPolicy != .ephemeralRAMOnly {
            await persistSessionRecordIfPermitted(updated)
        }
    }

    /// Redacts detected secrets and the active ZDR Cloud API key before sharing text externally.
    /// Reads the zeroized-on-signOut/Burn in-memory snapshot with zero Keychain IPC (`P0.1`).
    public func redactedShareText(_ rawText: String) -> String {
        var cleaned = SecretScanner.redact(rawText).redacted
        if let key = resolvedRedactionAPIKey(), !key.isEmpty {
            cleaned = cleaned.replacingOccurrences(of: key, with: "[REDACTED:zdr-key]")
        }
        return cleaned
    }

    /// Exports a clean, readable Markdown transcript of user prompts, assistant replies, and code blocks.
    /// Always redacts secrets and API keys before returning without hitting Keychain IPC (`P0.1`).
    public func exportSessionMarkdown(id sessionID: String) -> String {
        let storedSession = sessions.first(where: { $0.id == sessionID })
        let exportMessages: [ChatMessage]
        let rawTitle: String
        let targetLabel: String
        let fallbackModelID: String

        if sessionID == activeSessionID {
            commitStreamingDraftToMessages()
            exportMessages = messages.isEmpty ? (storedSession?.messages ?? []) : messages
            rawTitle = storedSession?.title ?? "Conversation"
            targetLabel = storedSession?.targetName ?? targetDisplayName
            fallbackModelID = storedSession?.modelID ?? selectedModelID
        } else if let session = storedSession {
            exportMessages = session.messages
            rawTitle = session.title
            targetLabel = session.targetName
            fallbackModelID = session.modelID
        } else {
            return ""
        }

        let activeAPIKey = resolvedRedactionAPIKey()
        func redactForExport(_ value: String) -> String {
            var cleaned = SecretScanner.redact(value).redacted
            if let key = activeAPIKey, !key.isEmpty {
                cleaned = cleaned.replacingOccurrences(of: key, with: "[REDACTED:zdr-key]")
            }
            return cleaned
        }

        let safeTitle = redactForExport(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
        let modelName = ZDRModelCatalog.displayName(for: fallbackModelID, catalogByID: modelsByID)
        var sections: [String] = [
            "# \(safeTitle.isEmpty ? "Conversation" : safeTitle)",
            "Target: \(redactForExport(targetLabel)) | Model: \(redactForExport(modelName))"
        ]

        for msg in exportMessages {
            switch msg.role {
            case .user:
                var bodyParts: [String] = []
                let redactedText = redactForExport(msg.text).trimmingCharacters(in: .whitespacesAndNewlines)
                if !redactedText.isEmpty {
                    bodyParts.append(redactedText)
                }
                if !msg.attachments.isEmpty {
                    let safeFiles = msg.attachments.map { "`\(redactForExport($0))`" }.joined(separator: ", ")
                    bodyParts.append("Attachments: \(safeFiles)")
                }
                if !msg.attachedPhotos.isEmpty {
                    let count = msg.attachedPhotos.count
                    bodyParts.append(count == 1 ? "[1 attached photo]" : "[\(count) attached photos]")
                }
                if !bodyParts.isEmpty {
                    sections.append("## You\n\n\(bodyParts.joined(separator: "\n\n"))")
                }

            case .assistant:
                var bodyParts: [String] = []
                let redactedText = redactForExport(msg.text).trimmingCharacters(in: .whitespacesAndNewlines)
                if !redactedText.isEmpty {
                    bodyParts.append(redactedText)
                }
                for image in msg.generatedImages where !image.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let safePrompt = redactForExport(image.prompt)
                    bodyParts.append("[Generated picture (\(image.style.displayName)): \(safePrompt)]")
                }
                if !bodyParts.isEmpty {
                    let heading: String
                    if let msgModel = msg.modelID, !msgModel.isEmpty {
                        let name = ZDRModelCatalog.displayName(for: msgModel, catalogByID: modelsByID)
                        heading = "## Assistant (\(redactForExport(name)))"
                    } else {
                        heading = "## Assistant"
                    }
                    sections.append("\(heading)\n\n\(bodyParts.joined(separator: "\n\n"))")
                }

            case .notice:
                continue
            }
        }

        return sections.joined(separator: "\n\n") + "\n"
    }

    public func burnSession(id sessionID: String) async {
        let wasActive = (activeSessionID == sessionID)
        var shouldCancelHarnessTurn = false
        var harnessSessionToCancel: String?
        if wasActive {
            cancelVoiceDictation()
            shouldCancelHarnessTurn = isGenerating
            harnessSessionToCancel = activeHarnessSessionID
            activeStreamGeneration &+= 1
            streamingTask?.cancel()
            streamingTask = nil
            resetStreamingFlushBuffers()
            streamingDraft.reset()
            stopThinkingTimer()
            isGenerating = false
            activeStatusVerb = nil
            streamingMessageID = nil
            streamStartedAt = nil
            streamingReportedOutputTokens = nil
            activeSessionID = ZDRBrandedID.makeSessionID()
            messages = []
            editingUserMessageID = nil
            preEditComposerDraft = ""
            isImageCreationMode = false
            setComposerDraftSilently("")
            pendingAttachments = []
            pendingAttachmentContents = [:]
            pendingPhotos = []
            bannerError = nil
            dictationError = nil
            lastResponseMeta = nil
            if activeTarget.isHarness {
                activeHarnessSessionID = nil
            }
        }
        sessions.removeAll(where: { $0.id == sessionID })
        draftsBySessionID.removeValue(forKey: sessionID)
        savedMessagesRevisionBySessionID.removeValue(forKey: sessionID)
        await persistenceQueue.cancelAndDelete(id: sessionID)
        sessions.removeAll(where: { $0.id == sessionID })
        draftsBySessionID.removeValue(forKey: sessionID)

        if wasActive,
           activeTarget.isHarness,
           shouldCancelHarnessTurn,
           let transport = activeHarnessTransport,
           let sid = harnessSessionToCancel {
            Task.detached(priority: .utility) {
                _ = try? await transport.send(
                    .cancelTurn(sessionID: sid),
                    requestID: ZDRBrandedID.makeRequestID()
                )
            }
        }
        onVaultBurned?()
    }

    /// One-tap cryptographic Burn of all local conversations, buffers, and caches.
    public func burnAllSessions() async {
        // P0.5 Burn-Safety Fence: synchronously bump generation and cancel active tasks BEFORE any await.
        vaultBurnGeneration &+= 1
        cloudAuthGeneration &+= 1
        savedMessagesRevisionBySessionID.removeAll()
        cancelVoiceDictation()
        let shouldCancelHarnessTurn = isGenerating
        let harnessSessionToCancel = activeHarnessSessionID
        activeStreamGeneration &+= 1
        streamingTask?.cancel()
        streamingTask = nil
        deviceLoginTask?.cancel()
        deviceLoginTask = nil
        isDeviceLoginPollInFlight = false
        activeDeviceLoginCode = nil
        activeDeviceLoginExpiresAt = nil
        inFlightWorkbenchRefresh?.task.cancel()
        inFlightWorkbenchRefresh = nil
        for (_, task) in activeSandboxEventSubscriptions {
            task.cancel()
        }
        activeSandboxEventSubscriptions.removeAll()
        cancelledSandboxApprovalChallengeIDs.removeAll()
        resetStreamingFlushBuffers()
        stopThinkingTimer()
        streamingDraft.reset()
        isGenerating = false
        activeStatusVerb = nil
        streamingMessageID = nil
        streamStartedAt = nil
        streamingReportedOutputTokens = nil
        draftsBySessionID.removeAll()
        sandboxWorkspaceFilesCache.removeAll()
        redactionAPIKeySnapshot = nil
        hasLoadedRedactionAPIKeySnapshot = false
        deviceLoginTelemetryRequired = false
        telemetryReporter.resetForBurn()
        clearHostedAgentStateAndCookies()
        deliveredNotificationDedupKeys.removeAll()
        let delivererToClear = notificationDeliverer
        Task {
            await delivererToClear.removeAllDeliveredAndPending()
        }
        editingUserMessageID = nil
        preEditComposerDraft = ""
        setComposerDraftSilently("")
        pendingAttachments = []
        pendingAttachmentContents = [:]
        pendingPhotos = []
        isImageCreationMode = false
        messages = []
        sessions = []
        lastResponseMeta = nil
        bannerError = nil
        dictationError = nil
        detectedVoiceLocale = nil
        recentDetectedVoiceLocales = []
        userDefaults.removeObject(forKey: PrefKey.recentVoiceLocales)
        activeHarnessSessionID = nil
        clearHarnessAgentState()
        clearApprovalState()

        let fencedGen = await persistenceQueue.fenceForBurnAll()
        vaultBurnGeneration = max(vaultBurnGeneration, fencedGen)
        await cloudTransport.clearCaches()

        if shouldCancelHarnessTurn,
           let transport = activeHarnessTransport,
           let sid = harnessSessionToCancel {
            Task.detached(priority: .utility) {
                _ = try? await transport.send(
                    .cancelTurn(sessionID: sid),
                    requestID: ZDRBrandedID.makeRequestID()
                )
            }
        }

        try? await burnService.burnLocalSessions()
        isVaultHardwareProtected = await localVault.isHardwareProtected
        activeSessionID = ZDRBrandedID.makeSessionID()
        draftsBySessionID.removeAll()
        onVaultBurned?()
    }

    /// Destructive full Burn: revokes paired devices, logs out Cloud, and erases Keychain + local vault.
    public func burnAllAndSignOut() async {
        await burnAllSessions()

        if let remote = activeHarnessTransport as? RemotePQCHarnessTransport {
            try? await remote.sendRevokePairing()
        }
        await disconnectCurrentHarness()
        if let pooledConnector = wsConnector as? URLSessionRemoteWebSocketConnector {
            pooledConnector.invalidateSessions()
        }
        await signOutCloud()
        try? await burnService.burnAllAndDisconnect(resetDeviceIdentity: false)
        pendingApprovalsByHarness.removeAll()
        pairedHarnesses = []
        activeTarget = .zdrCloud
        connectionState = .disconnected
        updateBonjourDiscoveryState()
    }

    @discardableResult
    private func updateCurrentSessionRecord(
        firstPromptHint: String?,
        messagesSnapshot: [ChatMessage]? = nil,
        snapshotModified: Bool = false
    ) -> ConversationSession? {
        let effectiveMessages = messagesSnapshot ?? messages
        let now = Date()
        if let idx = sessions.firstIndex(where: { $0.id == activeSessionID }) {
            let messagesChanged: Bool
            if let lastSavedRevision = savedMessagesRevisionBySessionID[activeSessionID],
               lastSavedRevision == messagesRevision,
               !snapshotModified {
                messagesChanged = false
            } else {
                messagesChanged = true
            }
            if messagesChanged, !effectiveMessages.isEmpty || !sessions[idx].messages.isEmpty {
                sessions[idx].messages = effectiveMessages
            }
            sessions[idx].modelID = selectedModelID
            let existingTitle = sessions[idx].title.trimmingCharacters(in: .whitespacesAndNewlines)
            if existingTitle.isEmpty || existingTitle == "New conversation" || existingTitle == "Conversation" {
                if let derived = Self.deriveSessionTitle(firstPromptHint: firstPromptHint, messages: effectiveMessages) {
                    sessions[idx].title = derived
                }
            }
            if !snapshotModified {
                savedMessagesRevisionBySessionID[activeSessionID] = messagesRevision
            }
            if messagesChanged {
                sessions[idx].updatedAt = now
                let updated = sessions[idx]
                sortSessions()
                return updated
            }
            return sessions[idx]
        } else if !effectiveMessages.isEmpty {
            let derivedTitle = Self.deriveSessionTitle(firstPromptHint: firstPromptHint, messages: effectiveMessages)
                ?? "Conversation"
            let hid: String?
            switch activeTarget {
            case .pairedHarness(let id): hid = id
            case .cloudSandbox(let id, _): hid = id
            case .zdrCloud, .loopback: hid = nil
            }
            let newSession = ConversationSession(
                id: activeSessionID,
                title: derivedTitle,
                targetName: targetDisplayName,
                targetIsHarness: activeTarget.isHarness,
                harnessID: hid,
                modelID: selectedModelID,
                createdAt: now,
                updatedAt: now,
                messages: effectiveMessages
            )
            sessions.insert(newSession, at: 0)
            if !snapshotModified {
                savedMessagesRevisionBySessionID[activeSessionID] = messagesRevision
            }
            sortSessions()
            return newSession
        }
        return nil
    }

    private func sortSessions() {
        sessions.sort { lhs, rhs in
            if lhs.isPinned != rhs.isPinned {
                return lhs.isPinned && !rhs.isPinned
            }
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id < rhs.id
        }
    }

    private static func deriveSessionTitle(
        firstPromptHint: String?,
        messages: [ChatMessage]
    ) -> String? {
        if let hint = firstPromptHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            return String(hint.prefix(56))
        }
        if let firstUser = messages.first(where: {
            $0.role == .user && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return String(firstUser.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(56))
        }
        return nil
    }

    public func refreshVaultProtectionStatus() async {
        isVaultHardwareProtected = await localVault.isHardwareProtected
    }

    internal func syncVaultMode() async {
        if !messages.isEmpty {
            saveCurrentSessionSnapshot(
                firstPromptHint: nil,
                pruneEmptyAssistantPlaceholders: !isGenerating,
                persistInBackground: false
            )
        }
        let targetMode = historyPolicy.vaultMode
        let modeChanged = (lastSyncedVaultMode != targetMode)
        if targetMode == .ephemeralInMemory {
            vaultBurnGeneration &+= 1
            let fencedGen = await persistenceQueue.fenceForBurnAll()
            vaultBurnGeneration = max(vaultBurnGeneration, fencedGen)
        }
        try? await localVault.setMode(targetMode)
        lastSyncedVaultMode = targetMode
        if historyPolicy != .ephemeralRAMOnly {
            try? await localVault.prepareKeyIfNeeded()
        }
        isVaultHardwareProtected = await localVault.isHardwareProtected
        if historyPolicy == .autoBurn24Hours {
            await pruneExpiredSessions()
        }
        // Only write in-memory sessions when switching into persistent mode or when sessions exist.
        if historyPolicy != .ephemeralRAMOnly && !sessions.isEmpty && modeChanged {
            let snapshotSessions = sessions
            let gen = vaultBurnGeneration
            for session in snapshotSessions {
                await persistenceQueue.saveImmediately(session, generation: gen)
            }
        }
    }

    private func persistCurrentSessionIfPermitted() async {
        guard historyPolicy != .ephemeralRAMOnly else { return }
        guard let session = sessions.first(where: { $0.id == activeSessionID }) else { return }
        await persistSessionRecordIfPermitted(session)
    }

    private func persistSessionRecordIfPermitted(_ session: ConversationSession) async {
        guard historyPolicy != .ephemeralRAMOnly else { return }
        await persistenceQueue.saveImmediately(session, generation: vaultBurnGeneration)
    }

    private func restoreLocalSessionsIfPermitted() async {
        guard historyPolicy != .ephemeralRAMOnly else {
            sessions = []
            return
        }
        let expectedBurnGen = vaultBurnGeneration
        let cutoff: Date? = historyPolicy == .autoBurn24Hours
            ? Date().addingTimeInterval(-Self.autoBurnIntervalSeconds)
            : nil
        let loaded = await persistenceQueue.restoreAllSessions(autoBurnCutoff: cutoff)
        // Guard against Burn or policy change racing while restore was in flight.
        guard vaultBurnGeneration == expectedBurnGen,
              historyPolicy != .ephemeralRAMOnly else {
            return
        }
        var mergedByID: [String: ConversationSession] = Dictionary(
            loaded.map { ($0.id, $0) },
            uniquingKeysWith: { existing, incoming in
                incoming.updatedAt >= existing.updatedAt ? incoming : existing
            }
        )
        for inMemory in sessions {
            if let existing = mergedByID[inMemory.id] {
                if inMemory.updatedAt >= existing.updatedAt {
                    mergedByID[inMemory.id] = inMemory
                }
            } else {
                mergedByID[inMemory.id] = inMemory
            }
        }
        sessions = Array(mergedByID.values)
        sortSessions()
    }

    private func pruneExpiredSessions() async {
        let cutoff = Date().addingTimeInterval(-Self.autoBurnIntervalSeconds)
        let expired = sessions.filter { $0.updatedAt < cutoff }
        for item in expired {
            await persistenceQueue.cancelAndDelete(id: item.id)
        }
        sessions.removeAll { $0.updatedAt < cutoff }
    }

    // MARK: - Bonjour & Paired Harnesses

    private var shouldRunBonjourDiscovery: Bool {
        guard hasBootstrapped, !isRunningQAScene, isSceneActive else {
            return false
        }
        return !pairedHarnesses.isEmpty
            || activeSheet == .harnessSwitcher
            || activeSheet == .pairing
            || shouldPresentOnboarding
    }

    internal var isBonjourDiscoveryRunningForTesting: Bool {
        bonjourTask != nil
    }

    private func updateBonjourDiscoveryState() {
        if shouldRunBonjourDiscovery {
            if bonjourTask == nil {
                startBonjourDiscovery()
            }
        } else {
            pauseBonjourDiscovery()
        }
    }

    private func pauseBonjourDiscovery() {
        guard bonjourTask != nil else { return }
        bonjourTask?.cancel()
        bonjourTask = nil
        let discovery = bonjourDiscovery
        Task { await discovery.stop() }
    }

    private func startBonjourDiscovery() {
        bonjourTask?.cancel()
        let discovery = bonjourDiscovery
        bonjourTask = Task { [weak self] in
            await discovery.start()
            for await peers in discovery.peersStream {
                guard !Task.isCancelled, let self else { return }
                self.discoveredPeers = peers
                self.reconcileDiscoveredPeers(peers)
            }
        }
    }

    public func reloadPairedHarnesses() async {
        guard let records = try? await pairedStore.listAll() else { return }
        let existingMap = Dictionary(
            pairedHarnesses.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        pairedHarnesses = records.map { rec in
            let prev = existingMap[rec.harnessID]
            let discovered = discoveredPeers.first(where: { $0.harnessID == rec.harnessID })
            let isOnline = prev?.isOnline ?? (discovered != nil)
            let label: String
            if let prev, prev.isOnline {
                label = prev.connectionLabel
            } else if discovered != nil {
                label = "Direct on Wi-Fi"
            } else {
                label = "Offline"
            }
            return PairedHarnessStatus(
                id: rec.harnessID,
                displayName: rec.displayName,
                kind: discovered?.kind ?? prev?.kind ?? .cli,
                isOnline: isOnline,
                connectionLabel: label,
                cwd: prev?.cwd,
                gitBranch: prev?.gitBranch,
                activeStatusText: prev?.activeStatusText,
                hasPendingApproval: prev?.hasPendingApproval ?? false,
                connectionPreference: connectionPreferencesByHarness[rec.harnessID] ?? .automatic,
                lastSeenAt: discovered?.lastSeenAt ?? prev?.lastSeenAt,
                pairedAt: Date(timeIntervalSince1970: TimeInterval(rec.pairedAtMs) / 1000.0)
            )
        }
        updateBonjourDiscoveryState()
    }

    internal func reconcileDiscoveredPeers(_ peers: [DiscoveredHarnessPeer]) {
        let byID = Dictionary(
            peers.map { ($0.harnessID, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        for idx in pairedHarnesses.indices {
            let hid = pairedHarnesses[idx].id
            if let peer = byID[hid] {
                pairedHarnesses[idx].kind = peer.kind
                pairedHarnesses[idx].lastSeenAt = peer.lastSeenAt
                if !pairedHarnesses[idx].isOnline {
                    pairedHarnesses[idx].isOnline = true
                    pairedHarnesses[idx].connectionLabel = "Direct on Wi-Fi"
                }
            }
        }
    }

    private func updatePairedStatus(id: String, isOnline: Bool, mode: HarnessTransportMode?) {
        guard let idx = pairedHarnesses.firstIndex(where: { $0.id == id }) else { return }
        pairedHarnesses[idx].isOnline = isOnline
        pairedHarnesses[idx].connectionLabel = isOnline ? (mode?.connectionLabel ?? "Connected") : "Offline"
        if isOnline {
            pairedHarnesses[idx].lastSeenAt = Date()
        }
    }

    private func updatePairedReconnectingStatus(id: String) {
        guard let idx = pairedHarnesses.firstIndex(where: { $0.id == id }) else { return }
        pairedHarnesses[idx].isOnline = false
        pairedHarnesses[idx].connectionLabel = "Reconnecting..."
    }

    // MARK: - Privacy-First Client Diagnostics Telemetry

    public func recordTelemetryError(
        category: ZDRTelemetryCategory,
        errorCode: String,
        summary: String,
        context: [String: ZDRTelemetryContextValue] = [:]
    ) {
        guard !isRunningQAScene else { return }
        telemetryReporter.record(
            category: category,
            errorCode: errorCode,
            summary: summary,
            context: context
        )
    }

    private func syncTelemetryPolicy() {
        telemetryReporter.isRequiredByPolicy = isTelemetryRequiredByPolicy
    }

    private var telemetryTargetKind: String {
        switch activeTarget {
        case .zdrCloud:
            return "cloud"
        case .cloudSandbox:
            return "cloud_sandbox"
        case .loopback:
            return "loopback"
        case .pairedHarness:
            return "paired_harness"
        }
    }

    private func recordTransportTelemetry(_ error: Error) {
        let targetCtx: [String: ZDRTelemetryContextValue] = ["target": .string(telemetryTargetKind)]
        guard let transportError = error as? ZDRTransportError else {
            recordTelemetryError(
                category: .network,
                errorCode: "network.transport_error",
                summary: "Transport operation failed",
                context: targetCtx
            )
            return
        }
        switch transportError {
        case .unauthorized:
            recordTelemetryError(
                category: .auth,
                errorCode: "auth.unauthorized",
                summary: "Authentication rejected",
                context: targetCtx
            )
        case .rateLimited(let retryAfter):
            recordTelemetryError(
                category: .network,
                errorCode: "network.rate_limited",
                summary: "Rate limit encountered",
                context: ["target": .string(telemetryTargetKind), "retry_after_s": .int(Int64(retryAfter))]
            )
        case .timeout:
            recordTelemetryError(
                category: .network,
                errorCode: "network.timeout",
                summary: "Transport request timed out",
                context: targetCtx
            )
        case .serverError(let statusCode):
            recordTelemetryError(
                category: .network,
                errorCode: "network.server_error",
                summary: "Server returned HTTP error",
                context: ["target": .string(telemetryTargetKind), "status": .int(Int64(statusCode))]
            )
        case .zdrRetentionUnverified, .zdrRouteUnavailable:
            recordTelemetryError(
                category: .network,
                errorCode: "network.zdr_verification_failed",
                summary: "Zero-retention verification failed",
                context: targetCtx
            )
        case .contextWindowExceeded:
            recordTelemetryError(
                category: .network,
                errorCode: "network.context_window_exceeded",
                summary: "Context window exceeded",
                context: targetCtx
            )
        case .notConnected, .networkFailure, .insufficientBalance:
            break
        default:
            recordTelemetryError(
                category: .network,
                errorCode: "network.transport_error",
                summary: "Transport operation failed",
                context: targetCtx
            )
        }
    }

    // MARK: - Error Mapping

    internal func handleTransportError(_ error: Error) {
        recordTransportTelemetry(error)
        if let transportError = error as? ZDRTransportError {
            switch transportError {
            case .unauthorized:
                bannerError = CanvasBannerError(
                    kind: .unauthorized,
                    message: transportError.localizedDescription,
                    retryable: false
                )
            case .zdrRetentionUnverified, .zdrRouteUnavailable:
                bannerError = CanvasBannerError(
                    kind: .zdrBlocked,
                    message: transportError.localizedDescription,
                    retryable: true
                )
            case .insufficientBalance:
                bannerError = CanvasBannerError(
                    kind: .insufficientBalance,
                    message: "No usage credit remaining on this account.",
                    retryable: false,
                    actionURL: nil
                )
            case .rateLimited:
                bannerError = CanvasBannerError(
                    kind: .rateLimited,
                    message: transportError.localizedDescription,
                    retryable: true
                )
            case .notConnected, .timeout, .networkFailure:
                bannerError = CanvasBannerError(
                    kind: .offline,
                    message: activeTarget.isHarness
                        ? "\(targetDisplayName) is offline"
                        : transportError.localizedDescription,
                    retryable: true
                )
            default:
                bannerError = CanvasBannerError(
                    kind: .general,
                    message: transportError.localizedDescription,
                    retryable: true
                )
            }
        } else {
            let scrubbed = SecretScanner.redact(error.localizedDescription).redacted
            bannerError = CanvasBannerError(kind: .general, message: scrubbed, retryable: true)
        }
    }

    // MARK: - Non-Sensitive UI Preferences Only

    private enum PrefKey {
        static let selectedModelID = "zdr.pref.selectedModelID"
        static let reasoningEffort = "zdr.pref.reasoningEffort"
        static let historyPolicy = "zdr.pref.historyPolicy"
        static let appearance = "zdr.pref.appearance"
        static let hapticsEnabled = "zdr.pref.hapticsEnabled"
        static let lockWithFaceID = "zdr.pref.lockWithFaceID"
        static let requireBiometricsForHighRisk = "zdr.pref.requireBiometricsForHighRisk"
        static let disableKeyboardLearning = "zdr.pref.disableKeyboardLearning"
        static let connectionPreferences = "zdr.pref.connectionPreferencesByHarness"
        static let onboardingCompleted = "zdr.onboardingCompleted.v1"
        static let voiceLanguageSelection = "sh.zdr.voiceLanguageSelection"
        static let recentVoiceLocales = "sh.zdr.recentVoiceLocales"
        static let notificationPreferences = "sh.zdr.notificationPreferences"
        static let adminAlertsAutoEnabled = "sh.zdr.adminAlertsAutoEnabled.v1"
        static let liveActivitiesEnabled = "sh.zdr.liveActivitiesEnabled"
        static let telemetryEnabled = "sh.zdr.telemetryEnabled"
        static let updateLastCheckedAt = "sh.zdr.appUpdate.lastCheckedAt"
        static let updateLastKnownAppVersion = "sh.zdr.appUpdate.lastKnownAppVersion"
        static let updateFirstObservedVersionKey = "sh.zdr.appUpdate.firstObservedVersionKey"
        static let updateFirstObservedAt = "sh.zdr.appUpdate.firstObservedAt"
        static let updateCachedManifest = "sh.zdr.appUpdate.cachedManifest"
        static let updateLastNotifiedVersionKey = "sh.zdr.appUpdate.lastNotifiedVersionKey"
    }

    private func migrateExistingUserOnboardingIfNeeded(includeAsyncRestoredState: Bool) {
        guard !isRunningQAScene else { return }
        guard userDefaults.object(forKey: PrefKey.onboardingCompleted) == nil else { return }
        let hasSavedAPIKey = loadCloudAPIKey() != nil
        let hasPairedInKeychain = ((try? keychain.listAccounts(service: ZDRKeychainService.pairedHarnesses))?.isEmpty == false)
        let hasRestoredState = includeAsyncRestoredState
            && (isCloudSignedIn || !pairedHarnesses.isEmpty || !sessions.isEmpty)
        if hasSavedAPIKey || hasPairedInKeychain || hasRestoredState {
            hasCompletedOnboarding = true
            userDefaults.set(true, forKey: PrefKey.onboardingCompleted)
        }
    }

    private func loadPreferences() {
        suppressPreferencePersistence = true
        defer { suppressPreferencePersistence = false }
        if let model = userDefaults.string(forKey: PrefKey.selectedModelID), !model.isEmpty {
            selectedModelID = ZDRModelCatalog.normalizedModelID(model)
        }
        if let effortRaw = userDefaults.string(forKey: PrefKey.reasoningEffort),
           let effort = ReasoningEffort(rawValue: effortRaw) {
            reasoningEffort = effort
        }
        if let policyRaw = userDefaults.string(forKey: PrefKey.historyPolicy),
           let policy = SessionHistoryPolicy(rawValue: policyRaw) {
            historyPolicy = policy
        }
        if let appRaw = userDefaults.string(forKey: PrefKey.appearance),
           let app = AppAppearancePreference(rawValue: appRaw) {
            appearance = app
        }
        if userDefaults.object(forKey: PrefKey.hapticsEnabled) != nil {
            hapticsEnabled = userDefaults.bool(forKey: PrefKey.hapticsEnabled)
        }
        if userDefaults.object(forKey: PrefKey.liveActivitiesEnabled) != nil {
            liveActivitiesEnabled = userDefaults.bool(forKey: PrefKey.liveActivitiesEnabled)
        }
        if userDefaults.object(forKey: PrefKey.telemetryEnabled) != nil {
            telemetryEnabled = userDefaults.bool(forKey: PrefKey.telemetryEnabled)
        }
        if userDefaults.object(forKey: PrefKey.lockWithFaceID) != nil {
            lockWithFaceID = userDefaults.bool(forKey: PrefKey.lockWithFaceID)
        }
        if userDefaults.object(forKey: PrefKey.requireBiometricsForHighRisk) != nil {
            requireBiometricsForHighRisk = userDefaults.bool(forKey: PrefKey.requireBiometricsForHighRisk)
        }
        if userDefaults.object(forKey: PrefKey.disableKeyboardLearning) != nil {
            disableKeyboardLearning = userDefaults.bool(forKey: PrefKey.disableKeyboardLearning)
        }
        if let rawPrefs = userDefaults.dictionary(forKey: PrefKey.connectionPreferences) as? [String: String] {
            var restored: [String: RemoteConnectionPreference] = [:]
            for (hid, rawValue) in rawPrefs {
                if let pref = RemoteConnectionPreference(rawValue: rawValue) {
                    restored[hid] = pref
                }
            }
            connectionPreferencesByHarness = restored
        }
        if userDefaults.object(forKey: PrefKey.onboardingCompleted) != nil {
            hasCompletedOnboarding = userDefaults.bool(forKey: PrefKey.onboardingCompleted)
        } else {
            hasCompletedOnboarding = false
            migrateExistingUserOnboardingIfNeeded(includeAsyncRestoredState: false)
        }
        if let rawVoiceLang = userDefaults.string(forKey: PrefKey.voiceLanguageSelection) {
            voiceLanguageSelection = ZDRVoiceLanguageSelection(rawStorageValue: rawVoiceLang)
        }
        if let storedRecentVoiceLocales = userDefaults.stringArray(forKey: PrefKey.recentVoiceLocales) {
            var cleaned: [String] = []
            var seen: Set<String> = []
            for raw in storedRecentVoiceLocales {
                let canonical = ZDRVoiceLanguageCatalog.canonicalBCP47(raw)
                let key = canonical.lowercased()
                guard !canonical.isEmpty, !seen.contains(key) else { continue }
                seen.insert(key)
                cleaned.append(canonical)
                if cleaned.count >= 8 { break }
            }
            recentDetectedVoiceLocales = cleaned
        }
        if let notifData = userDefaults.data(forKey: PrefKey.notificationPreferences),
           let decodedPrefs = try? JSONDecoder().decode(ZDRNotificationPreferences.self, from: notifData) {
            notificationPreferences = decodedPrefs
        }
    }

    private func savePreferences() {
        guard !suppressPreferencePersistence else { return }
        userDefaults.set(selectedModelID, forKey: PrefKey.selectedModelID)
        userDefaults.set(reasoningEffort.rawValue, forKey: PrefKey.reasoningEffort)
        userDefaults.set(historyPolicy.rawValue, forKey: PrefKey.historyPolicy)
        userDefaults.set(appearance.rawValue, forKey: PrefKey.appearance)
        userDefaults.set(hapticsEnabled, forKey: PrefKey.hapticsEnabled)
        userDefaults.set(liveActivitiesEnabled, forKey: PrefKey.liveActivitiesEnabled)
        userDefaults.set(telemetryEnabled, forKey: PrefKey.telemetryEnabled)
        userDefaults.set(lockWithFaceID, forKey: PrefKey.lockWithFaceID)
        userDefaults.set(requireBiometricsForHighRisk, forKey: PrefKey.requireBiometricsForHighRisk)
        userDefaults.set(disableKeyboardLearning, forKey: PrefKey.disableKeyboardLearning)
        let encodedPrefs = connectionPreferencesByHarness.mapValues(\.rawValue)
        userDefaults.set(encodedPrefs, forKey: PrefKey.connectionPreferences)
        userDefaults.set(voiceLanguageSelection.rawStorageValue, forKey: PrefKey.voiceLanguageSelection)
        if recentDetectedVoiceLocales.isEmpty {
            userDefaults.removeObject(forKey: PrefKey.recentVoiceLocales)
        } else {
            userDefaults.set(recentDetectedVoiceLocales, forKey: PrefKey.recentVoiceLocales)
        }
        if let encodedNotif = try? JSONEncoder().encode(notificationPreferences) {
            userDefaults.set(encodedNotif, forKey: PrefKey.notificationPreferences)
        }
    }

    // MARK: - Transcript Conversion Helpers

    private static func convertTranscript(_ items: [TranscriptItem]) -> [ChatMessage] {
        var result: [ChatMessage] = []
        for (idx, item) in items.enumerated() {
            switch item {
            case .user(let text, let attachments, let tsMs, _):
                result.append(
                    ChatMessage(
                        id: "tr-user-\(idx)-\(tsMs)",
                        role: .user,
                        text: text,
                        attachments: attachments,
                        timestamp: Date(timeIntervalSince1970: TimeInterval(tsMs) / 1000.0)
                    )
                )
            case .assistant(let model, let reasoning, let text, let tsMs, _):
                result.append(
                    ChatMessage(
                        id: "tr-asst-\(idx)-\(tsMs)",
                        role: .assistant,
                        text: text,
                        reasoning: reasoning,
                        modelID: model,
                        timestamp: Date(timeIntervalSince1970: TimeInterval(tsMs) / 1000.0)
                    )
                )
            case .tool(let callID, let name, let args, let sandbox, let output, let isError, let durationMs, let diff, let tsMs, _):
                let summary: String
                if let diff {
                    summary = "+\(diff.addedLines) -\(diff.removedLines)"
                } else {
                    summary = String(format: "%.1fs", Double(durationMs) / 1000.0)
                }
                let toolItem = ToolCallItem(
                    id: callID,
                    name: name,
                    title: toolActionTitle(name: name, args: args, running: false, diff: diff),
                    summary: summary,
                    argumentsPretty: args.prettyPrinted,
                    output: output,
                    isRunning: false,
                    isError: isError,
                    durationMs: durationMs,
                    diff: diff,
                    sandbox: sandbox,
                    isExpanded: false
                )
                if let lastIdx = result.indices.last, result[lastIdx].role == .assistant {
                    result[lastIdx].toolCalls.append(toolItem)
                } else {
                    result.append(
                        ChatMessage(
                            id: "tr-tool-\(callID)",
                            role: .assistant,
                            text: "",
                            toolCalls: [toolItem],
                            timestamp: Date(timeIntervalSince1970: TimeInterval(tsMs) / 1000.0)
                        )
                    )
                }
            case .notice(let title, let text, let tsMs, let severity, _):
                let resolvedTitle: String
                if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    resolvedTitle = title
                } else if severity?.lowercased() == "error" {
                    resolvedTitle = "Error"
                } else {
                    resolvedTitle = "Notice"
                }
                result.append(
                    ChatMessage(
                        id: "tr-notice-\(idx)-\(tsMs)",
                        role: .notice,
                        text: text,
                        timestamp: Date(timeIntervalSince1970: TimeInterval(tsMs) / 1000.0),
                        noticeTitle: resolvedTitle
                    )
                )
            case .unknown:
                continue
            }
        }
        return result
    }

    private static func toolActionTitle(
        name: String,
        args: JSONValue,
        running: Bool,
        diff: FileDiffRecord? = nil
    ) -> String {
        let target = diff?.path
            ?? args.stringValue(forKey: "path")
            ?? args.stringValue(forKey: "command")
            ?? args.stringValue(forKey: "pattern")
        let shortTarget = target.map { ($0 as NSString).lastPathComponent }

        switch name.lowercased() {
        case "read", "read_file":
            if let shortTarget { return running ? "Reading \(shortTarget)" : "Read \(shortTarget)" }
            return running ? "Reading file" : "Read file"
        case "edit", "write", "write_file", "patch":
            if let shortTarget { return running ? "Editing \(shortTarget)" : "Edited \(shortTarget)" }
            return running ? "Editing file" : "Edited file"
        case "bash", "shell", "exec", "run_command":
            if let cmd = args.stringValue(forKey: "command"), !cmd.isEmpty {
                let compact = String(cmd.prefix(36))
                return running ? "Running \(compact)" : "Ran \(compact)"
            }
            return running ? "Running command" : "Ran command"
        case "web_search":
            return running ? "Searching web" : "Searched web"
        case "web_browse":
            return running ? "Reading webpage" : "Read webpage"
        case "glob", "grep", "search":
            return running ? "Searching workspace" : "Searched workspace"
        default:
            return running ? "Running \(name)" : "Ran \(name)"
        }
    }

    #if DEBUG
    // MARK: - Deterministic Visual QA Fixture Loader (`--qa-scene <name>`)

    public func applyQAScene(_ scene: ZDRQAScene) {
        isRunningQAScene = true
        suppressPreferencePersistence = true
        defer { suppressPreferencePersistence = false }
        hasCompletedOnboarding = (scene != .onboarding)
        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)

        let macbook = PairedHarnessStatus(
            id: "hns-0102030405060708090a0b0c0d0e0f10",
            displayName: "macbook-pro",
            kind: .cli,
            isOnline: true,
            connectionLabel: "Direct on Wi-Fi",
            cwd: "~/dev/zdr-ios",
            gitBranch: "main",
            activeStatusText: scene == .harnessSwitcher ? "Running tests · 12s" : nil,
            hasPendingApproval: scene == .approvalStandard || scene == .approvalDestructive || scene == .canvasOffline,
            connectionPreference: .automatic,
            lastSeenAt: now,
            pairedAt: now.addingTimeInterval(-86_400 * 3)
        )
        let studio = PairedHarnessStatus(
            id: "hns-1112131415161718191a1b1c1d1e1f20",
            displayName: "mac-studio",
            kind: .desktop,
            isOnline: true,
            connectionLabel: "Private relay",
            cwd: "~/src/zdr-harness",
            gitBranch: "feat/remote-bridge",
            activeStatusText: nil,
            hasPendingApproval: false,
            connectionPreference: .relayOnly,
            lastSeenAt: now.addingTimeInterval(-120),
            pairedAt: now.addingTimeInterval(-86_400 * 9)
        )
        let linuxBox = PairedHarnessStatus(
            id: "hns-2122232425262728292a2b2c2d2e2f30",
            displayName: "linux-workstation",
            kind: .cli,
            isOnline: false,
            connectionLabel: "Offline",
            cwd: "~/work/api-gateway",
            gitBranch: "release/2.4",
            activeStatusText: nil,
            hasPendingApproval: false,
            connectionPreference: .automatic,
            lastSeenAt: now.addingTimeInterval(-3600 * 5),
            pairedAt: now.addingTimeInterval(-86_400 * 14)
        )

        pairedHarnesses = [macbook, studio, linuxBox]
        if !hasLoadedRedactionAPIKeySnapshot {
            redactionAPIKeySnapshot = nil
            hasLoadedRedactionAPIKeySnapshot = true
        }
        hostedAgentStoreStorage?.resetForBurn()
        hostedAgentStoreStorage = nil
        hostedAgentStoreKey = nil
        adminStoreStorage?.resetForBurn()
        adminStoreStorage = nil
        isAdminAuthorized = false
        accountProfile = nil
        usageSummary = nil
        cloudAuthState = .signedIn(email: "alessandro@zdr.sh", accountName: "alessandro", balanceEur: 24.50)
        cloudAuthError = nil
        accountBalanceEur = (scene == .onboarding) ? nil : 24.50
        cloudBetaEnabled = false
        cloudBetaStatus = nil
        cloudSandboxes = []
        cloudSandboxImages = []
        cloudSandboxSnapshots = []
        cloudSandboxGallerySnapshots = []
        cloudSandboxOperationError = nil
        appUpdateStatus = .upToDate
        isUpdateBannerDismissed = false
        lastUpdateCheckError = nil
        streamingDraft.reset()
        remoteSessions = []
        activePlan = nil
        activeGoal = nil
        todos = []
        sessionDiffs = []
        checkpoints = []
        workspaceFiles = []
        lastTurnEndReason = nil
        executionMode = .build
        permissionMode = .workspaceWrite
        activeGitDirty = false
        models = ZDRModelCatalog.builtinModels
        selectedModelID = ZDRModelCatalog.defaultModelID
        historyPolicy = .encryptedOnDevice
        bannerError = nil
        pendingApproval = nil
        isApprovalMinimized = false
        approvalState = .pending
        activeSheet = nil
        isGenerating = false
        activeStatusVerb = nil
        isImageCreationMode = false
        selectedImageStyle = .illustration
        pendingPhotos = []
        editingUserMessageID = nil
        isDictating = false
        dictationAudioLevel = 0.0
        dictationError = nil
        draftsBySessionID = [:]
        setComposerDraftSilently("")

        let qaCloudSandboxes: [CloudSandboxSummary] = [
            CloudSandboxSummary(
                id: "box-dev-sandbox-eu",
                name: "dev-sandbox-eu",
                state: "running",
                hostname: "dev-sandbox-eu.box.zdr.sh",
                size: "s",
                vcpus: 2,
                memMiB: 4096,
                diskGiB: 64,
                diskBytes: 2_576_980_377,
                ip: "10.24.0.12",
                image: "agent",
                createdAt: "2026-12-06T10:00:00Z",
                updatedAt: "2026-12-07T22:10:00Z",
                lastActiveAt: "2026-12-07T22:09:40Z",
                keepAwake: false,
                idleTimeoutSeconds: 300,
                wakeOnStopped: false,
                connected: true,
                desktop: false,
                ports: [
                    CloudSandboxPort(port: 3000, url: "https://3000-dev-sandbox-eu.box.zdr.sh", access: .private)
                ],
                project: "default",
                hostStatus: "online",
                usage: CloudSandboxUsage(computeSeconds: 4_320, storageGiB: 2.4, costEur: 0.04),
                zdr: CloudSandboxZDRMeta(dataResidency: "eu", retentionDays: 0)
            ),
            CloudSandboxSummary(
                id: "box-py-research-eu",
                name: "py-research-eu",
                state: "suspended",
                hostname: "py-research-eu.box.zdr.sh",
                size: "m",
                vcpus: 4,
                memMiB: 8192,
                diskGiB: 64,
                diskBytes: 3_328_599_654,
                ip: "10.24.0.18",
                image: "python",
                createdAt: "2026-12-05T14:20:00Z",
                updatedAt: "2026-12-07T20:15:00Z",
                lastActiveAt: "2026-12-07T20:10:00Z",
                keepAwake: false,
                idleTimeoutSeconds: 900,
                wakeOnStopped: false,
                connected: false,
                desktop: false,
                ports: [],
                project: "default",
                hostStatus: "online",
                usage: CloudSandboxUsage(computeSeconds: 1_850, storageGiB: 3.1, costEur: 0.03),
                zdr: CloudSandboxZDRMeta(dataResidency: "eu", retentionDays: 0)
            ),
            CloudSandboxSummary(
                id: "box-build-runner-eu",
                name: "build-runner-eu",
                state: "stopped",
                hostname: "build-runner-eu.box.zdr.sh",
                size: "l",
                vcpus: 8,
                memMiB: 16384,
                diskGiB: 64,
                diskBytes: 1_932_735_283,
                ip: "10.24.0.21",
                image: "dev",
                createdAt: "2026-12-04T09:00:00Z",
                updatedAt: "2026-12-07T19:45:00Z",
                lastActiveAt: "2026-12-07T19:30:00Z",
                keepAwake: false,
                idleTimeoutSeconds: 300,
                wakeOnStopped: true,
                connected: false,
                desktop: false,
                ports: [],
                project: "default",
                stopReason: "user",
                hostStatus: "online",
                usage: CloudSandboxUsage(computeSeconds: 920, storageGiB: 1.8, costEur: 0.02),
                zdr: CloudSandboxZDRMeta(dataResidency: "eu", retentionDays: 0)
            )
        ]

        let qaCloudSandboxImages: [CloudSandboxImage] = [
            CloudSandboxImage(
                name: "agent",
                displayName: "Agent",
                description: "Preconfigured coding environment with Git, compilers, and shell tools.",
                desktop: false,
                isDefault: true,
                sizes: ["micro", "s", "m", "l"],
                tags: ["default", "coding"],
                warmSizes: ["s", "m"],
                readyHosts: 4
            ),
            CloudSandboxImage(
                name: "python",
                displayName: "Python",
                description: "Python 3.13 with uv, pytest, and scientific packages.",
                desktop: false,
                isDefault: false,
                sizes: ["micro", "s", "m", "l"],
                tags: ["python"],
                warmSizes: ["s"],
                readyHosts: 4
            ),
            CloudSandboxImage(
                name: "node",
                displayName: "Node.js",
                description: "Node.js LTS, TypeScript, and modern web toolchains.",
                desktop: false,
                isDefault: false,
                sizes: ["micro", "s", "m", "l"],
                tags: ["node"],
                warmSizes: ["s"],
                readyHosts: 4
            ),
            CloudSandboxImage(
                name: "desktop",
                displayName: "Desktop",
                description: "Graphical Linux desktop with live screen preview.",
                desktop: true,
                isDefault: false,
                sizes: ["s", "m", "l"],
                tags: ["gui"],
                warmSizes: ["m"],
                readyHosts: 2
            )
        ]

        let qaCloudSandboxSnapshots: [CloudSandboxSnapshot] = [
            CloudSandboxSnapshot(
                id: "snap-qa-1",
                name: "dev-baseline-v1",
                alias: "Dev Baseline",
                gallery: false,
                createdAt: "2026-12-07T18:00:00Z",
                size: "s",
                project: "default",
                sourceBox: "dev-sandbox-eu",
                diskBytes: 1_850_000_000,
                memoryBytes: 640_000_000
            )
        ]

        let qaRemoteSessions: [SessionSummaryView] = [
            SessionSummaryView(
                id: "remote-qa-1",
                title: "Fix reconnect timeout after sleep",
                cwd: "~/dev/zdr-ios",
                model: ZDRModelCatalog.defaultModelID,
                effort: .high,
                executionMode: .plan,
                permissionMode: .readOnly,
                messageCount: 6,
                totalTokens: 14_200,
                costEur: 0.03,
                savedEur: 0.01,
                hasPendingApproval: false,
                activeInMemory: true,
                createdAtMs: nowMs - 600_000,
                isPinned: true
            ),
            SessionSummaryView(
                id: "remote-qa-2",
                title: "Refactor stream delta coalescing",
                cwd: "~/dev/zdr-ios",
                model: "glm-5.3",
                effort: .medium,
                executionMode: .build,
                permissionMode: .workspaceWrite,
                messageCount: 11,
                totalTokens: 28_900,
                costEur: 0.07,
                savedEur: 0.02,
                hasPendingApproval: true,
                activeInMemory: true,
                createdAtMs: nowMs - 3_600_000,
                isPinned: false
            ),
            SessionSummaryView(
                id: "remote-qa-3",
                title: "Audit workspace file permissions",
                cwd: "~/dev/zdr-ios",
                model: ZDRModelCatalog.defaultModelID,
                effort: .low,
                executionMode: .build,
                permissionMode: .readOnly,
                messageCount: 4,
                totalTokens: 5_400,
                costEur: 0.01,
                savedEur: 0.0,
                hasPendingApproval: false,
                activeInMemory: false,
                createdAtMs: nowMs - 86_400_000,
                isPinned: false
            )
        ]

        let qaCheckpoints: [CheckpointInfo] = [
            CheckpointInfo(id: "chk-qa-2", label: "Before reconnect refactor", createdAtMs: nowMs - 420_000),
            CheckpointInfo(id: "chk-qa-1", label: "Clean workspace baseline", createdAtMs: nowMs - 1_800_000)
        ]

        let qaWorkspaceFiles: [WorkspaceFileEntry] = [
            WorkspaceFileEntry(path: "Sources/RelayClient.swift"),
            WorkspaceFileEntry(path: "Sources/HarnessCoordinator.swift"),
            WorkspaceFileEntry(path: "Sources/WireTypes.swift"),
            WorkspaceFileEntry(path: "Tests/RelayReliabilityTests.swift"),
            WorkspaceFileEntry(path: "Package.swift")
        ]

        let sampleDiff = FileDiffRecord(
            path: "RelayClient.swift",
            addedLines: 8,
            removedLines: 3,
            unifiedDiff: """
            --- a/Sources/RelayClient.swift
            +++ b/Sources/RelayClient.swift
            @@ -38,9 +38,14 @@ actor RelayClient {
                 func handleSocketClosed(reason: CloseReason) {
            -        self.sessionToken = nil
            -        self.reconnectAttempts = 0
            -        self.state = .disconnected
            +        guard reason == .explicitBurn else {
            +            self.scheduleReconnect(preservingSession: true)
            +            self.state = .reconnecting(attempt: reconnectAttempts + 1)
            +            return
            +        }
            +        self.zeroizeSessionBuffers()
            +        self.sessionToken = nil
            +        self.state = .disconnected
                 }
            """,
            beforeBlake3: "0011223344556677",
            afterBlake3: "8899aabbccddeeff"
        )

        let richMessages: [ChatMessage] = [
            ChatMessage(
                id: "qa-msg-user-1",
                role: .user,
                text: "Fix the reconnect timeout when returning from sleep on Wi-Fi.",
                timestamp: now.addingTimeInterval(-42)
            ),
            ChatMessage(
                id: "qa-msg-asst-1",
                role: .assistant,
                text: """
                The reconnect loop cleared the active session state whenever the socket closed in the background. I updated `RelayClient.swift` to preserve the session across transient network drops while keeping explicit burn resets intact.

                ### Key changes
                - Preserved the active session when the socket closes due to sleep or roaming.
                - Added bounded exponential backoff on reconnect attempts.
                - Kept full memory wipe when an explicit burn is triggered.

                ```swift
                // Preserve session across transient Wi-Fi sleep drops
                guard reason == .explicitBurn else {
                    scheduleReconnect(delaySeconds: 1.5)
                    return
                }
                zeroizeSessionBuffers()
                ```
                """,
                reasoning: "Checked RelayClient.swift handleSocketClosed. Socket teardown on app backgrounding cleared sessionToken unconditionally instead of distinguishing transient drops from explicit burn.",
                reasoningDurationSeconds: 6,
                toolCalls: [
                    ToolCallItem(
                        id: "call-qa-read-1",
                        name: "read",
                        title: "Read RelayClient.swift",
                        summary: "142 lines",
                        output: "actor RelayClient {\n    private var sessionToken: Data?\n    private var reconnectAttempts = 0\n}",
                        isRunning: false,
                        isError: false,
                        durationMs: 180,
                        diff: nil,
                        isExpanded: false
                    ),
                    ToolCallItem(
                        id: "call-qa-edit-2",
                        name: "edit",
                        title: "Edited RelayClient.swift",
                        summary: "+8 -3",
                        output: "Updated handleSocketClosed(reason:) cleanly.",
                        isRunning: false,
                        isError: false,
                        durationMs: 420,
                        diff: sampleDiff,
                        isExpanded: true
                    )
                ],
                modelID: ZDRModelCatalog.defaultModelID,
                isStreaming: false,
                zdrVerified: true,
                timestamp: now.addingTimeInterval(-12),
                responseDurationSeconds: 1.8,
                approximateOutputTokens: 148
            )
        ]

        sessions = [
            ConversationSession(
                id: "session-qa-1",
                title: "Fix reconnect timeout after sleep",
                targetName: "macbook-pro",
                targetIsHarness: true,
                harnessID: macbook.id,
                modelID: ZDRModelCatalog.defaultModelID,
                createdAt: now.addingTimeInterval(-840),
                updatedAt: now.addingTimeInterval(-120),
                messages: richMessages
            ),
            ConversationSession(
                id: "session-qa-2",
                title: "Review Swift concurrency actor isolation",
                targetName: "ZDR Cloud",
                targetIsHarness: false,
                harnessID: nil,
                modelID: "glm-5.3",
                createdAt: now.addingTimeInterval(-3600 * 3),
                updatedAt: now.addingTimeInterval(-3600 * 2),
                messages: [
                    ChatMessage(
                        id: "qa-s2-u1",
                        role: .user,
                        text: "Check whether our stream flush buffer needs MainActor isolation.",
                        timestamp: now.addingTimeInterval(-3600 * 3)
                    ),
                    ChatMessage(
                        id: "qa-s2-a1",
                        role: .assistant,
                        text: "Isolating buffer updates on the main actor avoids data races and keeps token coalescing deterministic.",
                        modelID: "glm-5.3",
                        timestamp: now.addingTimeInterval(-3600 * 2)
                    )
                ]
            ),
            ConversationSession(
                id: "session-qa-3",
                title: "Draft database migration checkpoints",
                targetName: "ZDR Cloud",
                targetIsHarness: false,
                harnessID: nil,
                modelID: "deepseek-dgx",
                createdAt: now.addingTimeInterval(-86_400 - 1800),
                updatedAt: now.addingTimeInterval(-86_400),
                messages: [
                    ChatMessage(
                        id: "qa-s3-u1",
                        role: .user,
                        text: "Outline a zero-downtime migration strategy for adding tenant scoping.",
                        timestamp: now.addingTimeInterval(-86_400 - 1800)
                    ),
                    ChatMessage(
                        id: "qa-s3-a1",
                        role: .assistant,
                        text: "Add the nullable column first, backfill in bounded batches, then switch reads before enforcing not null.",
                        modelID: "deepseek-dgx",
                        timestamp: now.addingTimeInterval(-86_400)
                    )
                ]
            ),
            ConversationSession(
                id: "session-qa-4",
                title: "Audit approval sheet expiry countdown",
                targetName: "mac-studio",
                targetIsHarness: true,
                harnessID: studio.id,
                modelID: ZDRModelCatalog.defaultModelID,
                createdAt: now.addingTimeInterval(-86_400 * 3),
                updatedAt: now.addingTimeInterval(-86_400 * 3),
                messages: [
                    ChatMessage(
                        id: "qa-s4-u1",
                        role: .user,
                        text: "Verify that approval challenges expire cleanly if biometrics take too long.",
                        timestamp: now.addingTimeInterval(-86_400 * 3)
                    ),
                    ChatMessage(
                        id: "qa-s4-a1",
                        role: .assistant,
                        text: "Confirmed the expiry check runs again immediately after biometric confirmation returns.",
                        modelID: ZDRModelCatalog.defaultModelID,
                        timestamp: now.addingTimeInterval(-86_400 * 3)
                    )
                ]
            )
        ]
        activeSessionID = "session-qa-1"

        switch scene {
        case .onboarding:
            hasCompletedOnboarding = false
            activeTarget = .zdrCloud
            connectionState = .disconnected
            activeTransportMode = nil
            activeWorkspaceCwd = nil
            activeGitBranch = nil
            activeGitDirty = false
            cloudAuthState = .signedOut
            pairedHarnesses = []
            sessions = []
            messages = []
            activeSheet = nil

        case .canvasEmpty:
            activeTarget = .zdrCloud
            connectionState = .disconnected
            messages = []

        case .canvasEmptyHarness:
            activeTarget = .pairedHarness(id: macbook.id)
            connectionState = .connected(serverVersion: "0.1.0", zdrEnforced: true)
            activeTransportMode = .remoteLAN(harnessID: macbook.id, endpoint: "192.168.1.42:4195")
            activeWorkspaceCwd = "~/dev/zdr-ios"
            activeGitBranch = "main"
            messages = []

        case .canvasStreamingTools:
            activeTarget = .pairedHarness(id: macbook.id)
            connectionState = .connected(serverVersion: "0.1.0", zdrEnforced: true)
            activeTransportMode = .remoteLAN(harnessID: macbook.id, endpoint: "192.168.1.42:4195")
            activeWorkspaceCwd = "~/dev/zdr-ios"
            activeGitBranch = "main"
            messages = richMessages
            isGenerating = true
            activeStatusVerb = "Running tests"
            thinkingElapsedSeconds = 4

        case .canvasAgentPlan:
            activeTarget = .pairedHarness(id: macbook.id)
            connectionState = .connected(serverVersion: "0.13.0", zdrEnforced: true)
            activeTransportMode = .remoteLAN(harnessID: macbook.id, endpoint: "192.168.1.42:47832")
            activeHarnessSessionID = "remote-qa-1"
            activeWorkspaceCwd = "~/dev/zdr-ios"
            activeGitBranch = "main"
            activeGitDirty = true
            executionMode = .plan
            permissionMode = .readOnly
            cloudBetaEnabled = true
            cloudSandboxes = qaCloudSandboxes
            remoteSessions = qaRemoteSessions
            checkpoints = qaCheckpoints
            workspaceFiles = qaWorkspaceFiles
            let secondDiff = FileDiffRecord(
                path: "SessionReconnect.swift",
                addedLines: 14,
                removedLines: 2,
                unifiedDiff: """
                --- a/Sources/SessionReconnect.swift
                +++ b/Sources/SessionReconnect.swift
                @@ -12,4 +12,16 @@ actor SessionReconnect {
                -    func resume() async { await fullReload() }
                +    func resume(after seq: UInt64?) async {
                +        guard let seq else {
                +            await fullReload()
                +            return
                +        }
                +        let ok = await requestReplay(after: seq)
                +        if !ok { await fullReload() }
                +    }
                 }
                """,
                beforeBlake3: "1122334455667788",
                afterBlake3: "99aabbccddeeff00"
            )
            sessionDiffs = [sampleDiff, secondDiff]
            activePlan = PlanDocument(
                title: "Stabilize reconnect recovery",
                summary: "Preserve active turns and replay missed events across Wi-Fi and cellular handoffs.",
                steps: [
                    PlanStep(index: 1, title: "Track last event sequence on transport", files: ["Sources/RelayClient.swift"], verification: "Unit tests confirm monotonic sequence tracking", completed: true),
                    PlanStep(index: 2, title: "Request gapless replay after reconnect", files: ["Sources/SessionReconnect.swift"], verification: "Reconnect test replays missed turns", completed: true),
                    PlanStep(index: 3, title: "Hydrate active turn snapshot on resume", files: ["Sources/HarnessCoordinator.swift"], verification: "Mid-turn reconnect restores live stream", completed: false),
                    PlanStep(index: 4, title: "Run full package test suite", files: ["Tests/RelayReliabilityTests.swift"], verification: "All tests pass with zero warnings", completed: false)
                ],
                estimatedTokens: 18_400,
                estimatedCostEur: 0.04,
                approved: nil,
                reviewerFeedback: nil
            )
            todos = [
                TodoItem(id: "todo-1", content: "Track monotonic event sequence", status: .completed),
                TodoItem(id: "todo-2", content: "Wire gapless resume fallback", status: .completed),
                TodoItem(id: "todo-3", content: "Hydrate mid-turn active snapshot", status: .inProgress),
                TodoItem(id: "todo-4", content: "Verify reconnect test coverage", status: .pending)
            ]
            messages = richMessages

        case .cloudSandbox:
            activeTarget = .cloudSandbox(id: "box-dev-sandbox-eu", name: "dev-sandbox-eu")
            connectionState = .disconnected
            activeTransportMode = nil
            activeWorkspaceCwd = "/workspace"
            activeGitBranch = nil
            activeGitDirty = false
            cloudBetaEnabled = true
            cloudBetaStatus = CloudBetaStatus(enabled: true, member: true, product: true, tier: "payg", betaOnly: false, microvm: true, boxes: true)
            cloudSandboxes = qaCloudSandboxes
            cloudSandboxImages = qaCloudSandboxImages
            cloudSandboxSnapshots = qaCloudSandboxSnapshots
            workspaceFiles = qaWorkspaceFiles
            messages = [
                ChatMessage(
                    id: "qa-sb-u1",
                    role: .user,
                    text: "Run the test suite and inspect Cargo.toml inside dev-sandbox-eu.",
                    timestamp: now.addingTimeInterval(-35)
                ),
                ChatMessage(
                    id: "qa-sb-a1",
                    role: .assistant,
                    text: "All 42 workspace tests passed cleanly in `dev-sandbox-eu`. The package targets edition 2024 with zero warnings.",
                    reasoning: "Checked workspace package manifest and ran the test suite inside the isolated cloud sandbox.",
                    reasoningDurationSeconds: 3,
                    toolCalls: [
                        ToolCallItem(
                            id: "call-sb-read-1",
                            name: "read_file",
                            title: "Read Cargo.toml",
                            summary: "24 lines",
                            argumentsPretty: "{\n  \"path\" : \"Cargo.toml\"\n}",
                            output: "[package]\nname = \"zdr-service\"\nversion = \"0.4.2\"\nedition = \"2024\"",
                            isRunning: false,
                            isError: false,
                            durationMs: 140,
                            diff: nil,
                            sandbox: .firecrackerMicroVm,
                            isExpanded: false
                        ),
                        ToolCallItem(
                            id: "call-sb-exec-2",
                            name: "run_command",
                            title: "Ran cargo test --workspace",
                            summary: "Exit 0",
                            argumentsPretty: "{\n  \"command\" : \"cargo test --workspace\"\n}",
                            output: "running 42 tests\ntest result: ok. 42 passed; 0 failed; 0 ignored",
                            isRunning: false,
                            isError: false,
                            durationMs: 2_380,
                            diff: nil,
                            sandbox: .firecrackerMicroVm,
                            isExpanded: true
                        )
                    ],
                    modelID: ZDRModelCatalog.defaultModelID,
                    isStreaming: false,
                    zdrVerified: true,
                    timestamp: now.addingTimeInterval(-8),
                    responseDurationSeconds: 2.6,
                    approximateOutputTokens: 64
                )
            ]

        case .cloudSandboxDetail:
            activeTarget = .cloudSandbox(id: "box-dev-sandbox-eu", name: "dev-sandbox-eu")
            connectionState = .disconnected
            activeTransportMode = nil
            activeWorkspaceCwd = "/workspace"
            cloudBetaEnabled = true
            cloudBetaStatus = CloudBetaStatus(enabled: true, member: true, product: true, tier: "payg", betaOnly: false, microvm: true, boxes: true)
            cloudSandboxes = qaCloudSandboxes
            cloudSandboxImages = qaCloudSandboxImages
            cloudSandboxSnapshots = qaCloudSandboxSnapshots
            messages = []
            activeSheet = .cloudSandboxDetail(boxID: "box-dev-sandbox-eu")

        case .createCloudSandbox:
            activeTarget = .zdrCloud
            connectionState = .disconnected
            activeTransportMode = nil
            cloudBetaEnabled = true
            cloudBetaStatus = CloudBetaStatus(enabled: true, member: true, product: true, tier: "payg", betaOnly: false, microvm: true, boxes: true)
            cloudSandboxes = qaCloudSandboxes
            cloudSandboxImages = qaCloudSandboxImages
            cloudSandboxSnapshots = qaCloudSandboxSnapshots
            messages = []
            activeSheet = .createCloudSandbox

        case .harnessSwitcher:
            activeTarget = .pairedHarness(id: macbook.id)
            connectionState = .connected(serverVersion: "0.13.0", zdrEnforced: true)
            activeWorkspaceCwd = "~/dev/zdr-ios"
            activeGitBranch = "main"
            cloudBetaEnabled = true
            cloudBetaStatus = CloudBetaStatus(enabled: true, member: true, product: true, tier: "payg", betaOnly: false, microvm: true, boxes: true)
            cloudSandboxes = qaCloudSandboxes
            cloudSandboxImages = qaCloudSandboxImages
            cloudSandboxSnapshots = qaCloudSandboxSnapshots
            remoteSessions = qaRemoteSessions
            checkpoints = qaCheckpoints
            workspaceFiles = qaWorkspaceFiles
            messages = []
            activeSheet = .harnessSwitcher

        case .approvalStandard:
            activeTarget = .pairedHarness(id: macbook.id)
            connectionState = .connected(serverVersion: "0.1.0", zdrEnforced: true)
            activeWorkspaceCwd = "~/dev/zdr-ios"
            activeGitBranch = "main"
            messages = richMessages
            pendingApproval = ApprovalChallenge(
                challengeID: "appr-qa-standard",
                sessionID: "session-qa-1",
                toolCallID: "call-qa-test",
                toolName: "bash",
                consequenceHeadline: "Run unit test suite in workspace",
                commandPreview: "swift test --filter ZDRProtocolTests",
                cwd: "/Users/alessandro/dev/zdr-ios",
                riskTier: .low,
                sandboxKind: .seatbeltOrLandlock,
                argsBlake3: String(repeating: "a", count: 64),
                issuedAtMs: nowMs - 15_000,
                expiresAtMs: nowMs + 282_000,
                minHoldMs: 0,
                macHex: String(repeating: "b", count: 64)
            )
            approvalState = .pending
            activeSheet = .approval

        case .approvalDestructive:
            activeTarget = .pairedHarness(id: macbook.id)
            connectionState = .connected(serverVersion: "0.1.0", zdrEnforced: true)
            activeWorkspaceCwd = "~/dev/zdr-ios"
            activeGitBranch = "main"
            messages = richMessages
            pendingApproval = ApprovalChallenge(
                challengeID: "appr-qa-destructive",
                sessionID: "session-qa-1",
                toolCallID: "call-qa-clean",
                toolName: "bash",
                consequenceHeadline: "Delete untracked build artifacts",
                commandPreview: "git clean -fdx && swift package reset",
                cwd: "/Users/alessandro/dev/zdr-ios",
                riskTier: .high,
                sandboxKind: .seatbeltOrLandlock,
                argsBlake3: String(repeating: "c", count: 64),
                issuedAtMs: nowMs - 18_000,
                expiresAtMs: nowMs + 282_000,
                minHoldMs: 900,
                macHex: String(repeating: "d", count: 64)
            )
            approvalState = .pending
            activeSheet = .approval

        case .pairingVerify:
            activeTarget = .zdrCloud
            messages = []
            pairingState = .verifying(
                PendingPairingVerification(
                    harnessID: macbook.id,
                    displayName: "macbook-pro",
                    verificationCode: "482 917",
                    connectionLabel: "Direct on Wi-Fi",
                    expiresAt: now.addingTimeInterval(110)
                )
            )
            activeSheet = .pairing

        case .sessionDrawer:
            activeTarget = .pairedHarness(id: macbook.id)
            connectionState = .connected(serverVersion: "0.13.0", zdrEnforced: true)
            activeWorkspaceCwd = "~/dev/zdr-ios"
            activeGitBranch = "main"
            cloudBetaEnabled = true
            cloudSandboxes = qaCloudSandboxes
            remoteSessions = qaRemoteSessions
            checkpoints = qaCheckpoints
            workspaceFiles = qaWorkspaceFiles
            sessionDiffs = [sampleDiff]
            messages = richMessages
            activeSheet = .sessionDrawer

        case .settings:
            activeTarget = .zdrCloud
            messages = []
            activeSheet = .settings

        case .canvasErrorZdr:
            activeTarget = .zdrCloud
            messages = [
                ChatMessage(
                    id: "qa-err-u1",
                    role: .user,
                    text: "Summarize the diff in RelayClient.swift"
                )
            ]
            bannerError = CanvasBannerError(
                kind: .zdrBlocked,
                message: ZDRTransportError.zdrRouteUnavailable.localizedDescription,
                retryable: true
            )

        case .canvasOffline:
            activeTarget = .pairedHarness(id: macbook.id)
            connectionState = .reconnecting(attempt: 2)
            activeWorkspaceCwd = "~/dev/zdr-ios"
            activeGitBranch = "main"
            messages = richMessages
            bannerError = CanvasBannerError(
                kind: .offline,
                message: "macbook-pro is offline",
                retryable: true
            )
            pendingApproval = ApprovalChallenge(
                challengeID: "appr-qa-min",
                sessionID: "session-qa-1",
                toolCallID: "call-qa-min",
                toolName: "bash",
                consequenceHeadline: "Delete untracked build artifacts",
                commandPreview: "git clean -fdx",
                cwd: "/Users/alessandro/dev/zdr-ios",
                riskTier: .high,
                sandboxKind: .seatbeltOrLandlock,
                argsBlake3: String(repeating: "e", count: 64),
                issuedAtMs: nowMs - 10_000,
                expiresAtMs: nowMs + 285_000,
                minHoldMs: 900,
                macHex: String(repeating: "f", count: 64)
            )
            isApprovalMinimized = true

        case .canvasImageGen:
            activeTarget = .zdrCloud
            connectionState = .disconnected
            isImageCreationMode = true
            selectedImageStyle = .illustration
            let samplePNG = OnDeviceImageGenerator.makeSampleArchitecturalLandscapePNG()
            messages = [
                ChatMessage(
                    id: "qa-img-u1",
                    role: .user,
                    text: "A quiet glass pavilion beside a mountain lake at dusk, architectural illustration",
                    timestamp: now.addingTimeInterval(-38)
                ),
                ChatMessage(
                    id: "qa-img-a1",
                    role: .assistant,
                    text: "",
                    generatedImages: [
                        GeneratedImageItem(
                            id: "qa-gen-complete",
                            prompt: "A quiet glass pavilion beside a mountain lake at dusk, architectural illustration",
                            style: .illustration,
                            pngData: samplePNG,
                            isGenerating: false,
                            errorMessage: nil,
                            createdAt: now.addingTimeInterval(-32),
                            generationDurationSeconds: 4
                        )
                    ],
                    modelID: nil,
                    isStreaming: false,
                    zdrVerified: true,
                    timestamp: now.addingTimeInterval(-32)
                ),
                ChatMessage(
                    id: "qa-img-u2",
                    role: .user,
                    text: "A minimalist timber studio in morning mist, ink sketch",
                    timestamp: now.addingTimeInterval(-6)
                ),
                ChatMessage(
                    id: "qa-img-a2",
                    role: .assistant,
                    text: "",
                    generatedImages: [
                        GeneratedImageItem(
                            id: "qa-gen-live",
                            prompt: "A minimalist timber studio in morning mist, ink sketch",
                            style: .sketch,
                            pngData: nil,
                            isGenerating: true,
                            errorMessage: nil,
                            createdAt: now.addingTimeInterval(-3)
                        )
                    ],
                    modelID: nil,
                    isStreaming: true,
                    zdrVerified: true,
                    timestamp: now.addingTimeInterval(-3)
                )
            ]
            isGenerating = true
            activeStatusVerb = "Creating image"
            thinkingElapsedSeconds = 3

        case .hostedAgent:
            activeTarget = .zdrCloud
            connectionState = .disconnected
            messages = []
            cloudAuthState = .signedIn(email: "alessandro@zdr.sh", accountName: "Alessandro", balanceEur: 24.50)
            accountBalanceEur = 24.50
            let previewAgent = HostedAgent(
                id: "qa-ag-1",
                name: "Atlas",
                purpose: "Monitor iOS releases and check pull requests",
                state: .ready,
                billingSuspended: false,
                kind: "hermes",
                conversationID: "qa-conv-1",
                createdAt: "2026-12-01T09:00:00Z",
                health: .healthy,
                lastCheckedAt: "2026-12-09T09:00:00Z"
            )
            let previewProduct = HostedAgentProduct(
                feeEUR: "0.00",
                period: "month",
                model: "glm-5.3"
            )
            let previewApproval = HostedAgentApproval(
                id: "qa-ap-1",
                runID: "qa-run-2",
                callID: "qa-call-1",
                tool: "shell",
                effect: "network",
                summary: "Fetch release notes from zdr.sh",
                command: "curl -fsSL https://zdr.sh/releases.json",
                target: "zdr.sh",
                state: .pending,
                expiresAt: "2026-12-09T09:30:00Z"
            )
            let previewMessages = [
                HostedAgentMessage(
                    id: "qa-msg-1",
                    sequence: 1,
                    turnID: "qa-turn-1",
                    role: .user,
                    text: "Check the latest iOS release notes and pull requests.",
                    createdAt: "2026-12-09T08:58:00Z",
                    state: .completed
                ),
                HostedAgentMessage(
                    id: "qa-msg-2",
                    sequence: 2,
                    turnID: "qa-turn-1",
                    role: .assistant,
                    text: "Checked the open pull requests and verified the release branch:\n\n```swift\nlet releaseStatus = \"ready\"\n```\n\nWaiting for your approval before fetching the release feed.",
                    createdAt: "2026-12-09T08:59:12Z",
                    state: .completed
                )
            ]
            let previewRuns = [
                HostedAgentRun(
                    id: "qa-run-2",
                    turnID: "qa-turn-2",
                    startedAt: "2026-12-09T08:59:30Z",
                    finishedAt: "2026-12-09T09:00:05Z",
                    state: .stopped,
                    inputTokens: 1_240,
                    outputTokens: 320,
                    toolCalls: 2,
                    toolCapabilities: ["shell"]
                ),
                HostedAgentRun(
                    id: "qa-run-1",
                    turnID: "qa-turn-1",
                    startedAt: "2026-12-09T08:58:00Z",
                    finishedAt: "2026-12-09T08:59:12Z",
                    state: .ok,
                    inputTokens: 2_180,
                    outputTokens: 640,
                    toolCalls: 3,
                    toolCapabilities: ["git", "shell"]
                )
            ]
            let previewTransitions = [
                HostedAgentTransition(
                    at: "2026-12-09T09:00:00Z",
                    state: "ready",
                    reason: "healthy",
                    health: "healthy"
                )
            ]
            let previewHome = HostedAgentHome(
                agent: previewAgent,
                product: previewProduct,
                kinds: [
                    HostedAgentKind(
                        id: "hermes",
                        name: "Hosted agent",
                        summary: "Managed cloud agent",
                        available: true,
                        capabilities: [
                            "agentkit.tools.v1",
                            "shell",
                            "file",
                            "agentkit.approvals.v1",
                        ]
                    )
                ],
                defaultKind: "hermes"
            )
            let previewSettings = HostedAgentSettings(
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
                instructions: "Keep answers short and check the release feed before replying.",
                reasoningEffort: "medium",
                boxSize: "micro",
                keepAwake: true,
                vaultID: nil,
                applies: "next_rebuild"
            )
            let previewTransport = QAPreviewHostedAgentTransport(
                home: previewHome,
                messages: previewMessages,
                runs: previewRuns,
                transitions: previewTransitions,
                settings: previewSettings
            )
            let previewStore = HostedAgentStore(
                transport: previewTransport,
                notifier: RecordingHostedAgentNotifier(),
                approvalAuthorizer: makeHostedAgentApprovalAuthorizer()
            )
            previewStore.applyQAPreviewState(
                agent: previewAgent,
                product: previewProduct,
                kinds: previewHome.kinds,
                defaultKind: previewHome.defaultKind,
                settings: previewSettings,
                conversationID: "qa-conv-1",
                messages: previewMessages,
                runs: previewRuns,
                approvals: [previewApproval],
                transitions: previewTransitions,
                connection: .ready
            )
            hostedAgentStoreStorage = previewStore
            hostedAgentStoreKey = resolvedRedactionAPIKey() ?? ""
            activeSheet = .hostedAgent

        case .accountHub:
            activeTarget = .zdrCloud
            connectionState = .disconnected
            messages = []
            cloudAuthState = .signedIn(email: "alessandro@zdr.sh", accountName: "Alessandro", balanceEur: 24.50)
            accountBalanceEur = 24.50
            accountProfile = ZdrAccountProfile(
                email: "alessandro@zdr.sh",
                slug: "alessandro",
                name: "Alessandro",
                balanceMicros: 24_500_000,
                spentMicros: 1_250_000,
                offlineFallback: false
            )
            usageSummary = ZdrUsageSummary(
                balanceEur: "24.50",
                plan: ZdrUsagePlan(code: "pro"),
                today: ZdrUsageToday(spendEur: "0.42", tokens: 18_450, requests: 14),
                offlineFallback: false
            )
            cloudBetaEnabled = true
            cloudBetaStatus = CloudBetaStatus(
                enabled: true,
                member: true,
                product: true,
                tier: "pro",
                betaOnly: false,
                microvm: true,
                boxes: true,
                features: ["sandboxes", "hosted-agent"]
            )
            cloudSandboxes = Array(qaCloudSandboxes.prefix(2))
            activeSheet = .accountHub

        case .appUpdateRequired:
            activeTarget = .zdrCloud
            connectionState = .disconnected
            messages = []
            cloudAuthState = .signedIn(email: "alessandro@zdr.sh", accountName: "Alessandro", balanceEur: 24.50)
            accountBalanceEur = 24.50
            let sampleManifest = ZDRAppReleaseManifest(
                latestVersion: "1.4.0",
                latestBuild: 42,
                minimumVersion: "1.4.0",
                minimumBuild: 40,
                graceHours: 48,
                releasedAt: "2026-12-01T00:00:00Z",
                enforceAfter: "2026-12-03T00:00:00Z",
                releaseNotes: "Includes multilingual on-device voice dictation, privacy-first local notifications, and reliability fixes.",
                updateURL: ZDRAppReleasePolicy.defaultUpdateURL.absoluteString
            )
            appUpdateStatus = .updateRequired(
                manifest: sampleManifest,
                updateURL: ZDRAppReleasePolicy.defaultUpdateURL
            )
            isUpdateBannerDismissed = false
            activeSheet = nil

        case .admin:
            activeTarget = .zdrCloud
            connectionState = .disconnected
            messages = []
            let samplePulse = AdminPulseResponse(
                generatedAt: "2026-12-16T20:00:00Z",
                window: "24h",
                rails: AdminRailsStatus(
                    depositsOpen: true,
                    moneroOpen: true,
                    trocadorOpen: true,
                    anyOpen: true,
                    moneroHeight: 3_350_000,
                    moneroDaemon: "node-eu-1",
                    moneroRateEur: 185.50,
                    moneroPendingCount: 1
                ),
                totals: AdminPulseTotals(
                    revenue24hEur: 420.00,
                    cost24hEur: 226.80,
                    margin24hPct: 46.0,
                    revenue30dEur: 11_400.00,
                    cost30dEur: 6_156.00,
                    margin30dPct: 46.0,
                    requests24h: 48_200,
                    errorRate24hPct: 0.2,
                    activeAccounts: 312,
                    activeUsers24h: 128,
                    newAccounts7d: 29,
                    activeSubscriptions: 94,
                    runningSandboxes: 14,
                    prepaidLiabilityEur: 3_820.00
                ),
                topUsers: [
                    AdminTopUser(accountID: "acc-1", accountName: "Acme Lab", ownerEmail: "ops@example.com", planCode: "max", balanceEur: 120.00, spendEur: 84.50, requests: 9_120, tokens: 4_200_000)
                ],
                recentSales: [
                    AdminRecentSale(id: "sale-1", kind: "subscription", rail: "card", status: "settled", amountEur: 50.00, planCode: "pro", accountName: "Acme Lab", ownerEmail: "ops@example.com", createdAt: "2026-12-16T19:45:00Z")
                ],
                providerBalances: [
                    AdminProviderBalance(providerID: "prov-1", name: "Primary", kind: "inference", enabled: true, balanceUSD: 1_250.00, currency: "USD", status: "ok"),
                    AdminProviderBalance(providerID: "lutheos", name: "Lutheos", kind: "inference", enabled: true, balanceUSD: nil, currency: "USD", status: "unsupported")
                ],
                moneroTreasury: AdminMoneroTreasury(balanceXMR: 12.5, unlockedXMR: 11.2, balanceEur: 2_318.75, status: "ok"),
                warnings: [
                    AdminWarning(id: "warn-1", severity: "warning", code: "provider_latency", title: "Elevated latency", detail: "One upstream route is slower than baseline.")
                ],
                degraded: []
            )
            let sampleOverview = AdminOverview(
                activeAccounts: 312,
                newAccounts7d: 29,
                moneroOpen: true,
                trocadorOpen: true,
                anyDepositsOpen: true,
                moneroOpenDeposits: 1,
                premiumPct: 16.0,
                targetMarginPct: 46.0,
                floorMarginPct: 30.0,
                belowFloorModels: 0,
                pricingMode: "auto"
            )
            let sampleEconomics = AdminEconomics(
                live: AdminEconomicsLive(usageRevenue30dEur: 11_400.00, upstreamCost30dEur: 6_156.00, contributionMargin30dPct: 46.0, activeSandboxes: 14, fixedOpexExcluded: true),
                constants: AdminEconomicsConstants(floorPct: 30.0, premiumPct: 16.0, targetMarginPct: 46.0, fixedOpexExcluded: true)
            )
            let sampleEvents = [
                AdminEvent(id: 101, kind: .depositCredited, severity: "info", title: "Deposit credited", detail: "Monero deposit confirmed.", amountEur: 50.00, rail: "monero", accountName: "Acme Lab", createdAt: "2026-12-16T19:50:00Z")
            ]
            let sampleCustomers = [
                AdminCustomerSummary(userID: "usr-1", email: "ops@example.com", name: "Acme Lab", planCode: "max", balanceEur: 120.00, spend30dEur: 410.00, requests30d: 42_000, createdAt: "2026-11-01T10:00:00Z")
            ]
            adminStoreStorage = AdminStore.preview(
                pulse: samplePulse,
                overview: sampleOverview,
                economics: sampleEconomics,
                events: sampleEvents,
                customers: sampleCustomers
            )
            isAdminAuthorized = true
            activeSheet = .admin
        }
    }
    #endif
}

#if DEBUG
private actor QAPreviewHostedAgentTransport: HostedAgentTransport {
    private var home: HostedAgentHome
    private let messages: [HostedAgentMessage]
    private let runs: [HostedAgentRun]
    private let transitions: [HostedAgentTransition]
    private var settings: HostedAgentSettings

    init(
        home: HostedAgentHome,
        messages: [HostedAgentMessage],
        runs: [HostedAgentRun],
        transitions: [HostedAgentTransition],
        settings: HostedAgentSettings = HostedAgentSettings()
    ) {
        self.home = home
        self.messages = messages
        self.runs = runs
        self.transitions = transitions
        self.settings = settings
    }

    func fetchHome() async throws -> HostedAgentHome { home }
    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome { home }
    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        HostedAgentConversation(conversationID: home.agent?.conversationID ?? "qa-conv-1")
    }
    func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        HostedAgentRunList(runs: runs, nextBefore: nil)
    }
    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { transitions }
    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        let filtered = sequence.map { seq in messages.filter { $0.sequence > seq } } ?? messages
        return HostedAgentMessagePage(messages: filtered, hasMore: false)
    }
    func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval {
        HostedAgentApproval(id: approvalID, state: decision == .deny ? .denied : .approved)
    }
    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState {
        let state: HostedAgentState = paused ? .paused : .ready
        home.agent?.state = state
        return state
    }
    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome { home }
    func deleteAgent(agentID: String) async throws { home.agent = nil }
    func fetchAgentSettings(agentID: String) async throws -> HostedAgentSettings { settings }
    func updateAgentSettings(agentID: String, patch: HostedAgentSettingsPatch) async throws -> HostedAgentSettings {
        if let model = patch.model {
            settings.model.value = model
            settings.model.inEffect = model
        }
        if let externalEffects = patch.externalEffects { settings.externalEffects.value = externalEffects }
        if let instructions = patch.instructions { settings.instructions = instructions }
        if let reasoningEffort = patch.reasoningEffort { settings.reasoningEffort = reasoningEffort }
        if let boxSize = patch.boxSize { settings.boxSize = boxSize }
        if let keepAwake = patch.keepAwake { settings.keepAwake = keepAwake }
        if patch.clearVaultID {
            settings.vaultID = nil
        } else if let vaultID = patch.vaultID {
            settings.vaultID = vaultID
        }
        return settings
    }
    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        let (stream, continuation) = AsyncThrowingStream<HostedAgentTurnEvent, Error>.makeStream()
        continuation.yield(.text("Preview response for: \(text)"))
        continuation.yield(.done)
        continuation.finish()
        return HostedAgentTurnStream(events: stream) { continuation.finish() }
    }
}
#endif
