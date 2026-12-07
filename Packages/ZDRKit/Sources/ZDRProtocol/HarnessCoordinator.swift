import Foundation
import Observation
import ZDRCrypto

// MARK: - App Coordination Models

public enum TargetSelection: Hashable, Sendable, Codable {
    case zdrCloud
    case pairedHarness(id: String)
    case loopback(port: UInt16, token: String)

    public var isHarness: Bool {
        switch self {
        case .zdrCloud: return false
        case .pairedHarness, .loopback: return true
        }
    }
}

public enum ActiveCoordinatorSheet: String, Identifiable, Sendable, Equatable {
    case harnessSwitcher
    case pairing
    case sessionDrawer
    case settings
    case approval

    public var id: String { rawValue }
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
        case .encryptedOnDevice: "Encrypted on this iPhone"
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
    public var argumentsPretty: String
    public var output: String
    public var isRunning: Bool
    public var isError: Bool
    public var durationMs: UInt64
    public var diff: FileDiffRecord?
    public var sandbox: SandboxKind
    public var isExpanded: Bool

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
        self.output = output
        self.isRunning = isRunning
        self.isError = isError
        self.durationMs = durationMs
        self.diff = diff
        self.sandbox = sandbox
        self.isExpanded = isExpanded
    }

    public var sfSymbolName: String {
        switch name.lowercased() {
        case "bash", "shell", "exec": return "terminal"
        case "read", "read_file", "cat": return "doc.text"
        case "edit", "write", "write_file", "patch": return "pencil"
        case "glob", "grep", "search", "find": return "magnifyingglass"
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
    public var reasoning: String?
    public var reasoningDurationSeconds: Int?
    public var attachments: [String]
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
        self.reasoningDurationSeconds = reasoningDurationSeconds
        self.attachments = attachments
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
        self.reasoning = try container.decodeIfPresent(String.self, forKey: .reasoning)
        self.reasoningDurationSeconds = try container.decodeIfPresent(Int.self, forKey: .reasoningDurationSeconds)
        self.attachments = try container.decodeIfPresent([String].self, forKey: .attachments) ?? []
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
    public var messages: [ChatMessage]
    public var isPinned: Bool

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
        self.messages = try container.decodeIfPresent([ChatMessage].self, forKey: .messages) ?? []
        self.isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
    }

    /// Clean single-line preview snippet of the latest conversation message.
    public var previewSnippet: String {
        if let latest = messages.last(where: {
            $0.role != .notice && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            var cleaned = latest.text
                .replacingOccurrences(of: "```", with: " ")
                .replacingOccurrences(of: "`", with: "")
                .replacingOccurrences(of: "### ", with: "")
                .replacingOccurrences(of: "## ", with: "")
                .replacingOccurrences(of: "# ", with: "")
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            while cleaned.contains("  ") {
                cleaned = cleaned.replacingOccurrences(of: "  ", with: " ")
            }
            let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count > 120 else { return trimmed }
            return String(trimmed.prefix(120)).trimmingCharacters(in: .whitespaces)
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
    case harnessSwitcher = "harness-switcher"
    case approvalStandard = "approval-standard"
    case approvalDestructive = "approval-destructive"
    case pairingVerify = "pairing-verify"
    case sessionDrawer = "session-drawer"
    case settings = "settings"
    case canvasErrorZdr = "canvas-error-zdr"
    case canvasOffline = "canvas-offline"
    case canvasImageGen = "canvas-image-gen"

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
    public var models: [ZdrModelInfo] = ZDRModelCatalog.builtinModels
    public var selectedModelID: String = ZDRModelCatalog.defaultModelID {
        didSet { savePreferences() }
    }
    public var reasoningEffort: ReasoningEffort = .medium {
        didSet { savePreferences() }
    }

    // Active harness workspace state
    public var activeHarnessSessionID: String?
    public var activeWorkspaceCwd: String?
    public var activeGitBranch: String?
    public var activeGitDirty: Bool = false
    public var executionMode: ExecutionMode = .build
    public var permissionMode: PermissionMode = .workspaceWrite

    // Sessions & conversation stream
    public var sessions: [ConversationSession] = []
    public var activeSessionID: String = ZDRBrandedID.makeSessionID()
    public var messages: [ChatMessage] = []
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
    public var dictationAudioLevel: Double = 0.0
    public var dictationError: String?

    /// Optional main-actor hook invoked whenever local conversation data is burned
    /// (single-session or full vault burn) so host apps can wipe in-memory render caches
    /// such as `ZDRMarkdownCache.shared.clearAll()` with zero RAM residue.
    @ObservationIgnored
    public var onVaultBurned: (@MainActor () -> Void)?

    public var isCloudSignedIn: Bool {
        if case .signedIn = cloudAuthState { return true }
        return false
    }

    public var activeModelInfo: ZdrModelInfo? {
        models.first(where: { $0.id == selectedModelID })
            ?? ZDRModelCatalog.builtinModels.first(where: { $0.id == selectedModelID })
    }

    public var activeModelSupportedReasoningEfforts: [ReasoningEffort] {
        let supported = Set((activeModelInfo?.supportedReasoningEfforts ?? []).map { $0.lowercased() })
        guard !supported.isEmpty else { return [] }
        return [.off, .low, .medium, .high, .max].filter { $0 == .off || supported.contains($0.rawValue) }
    }

    public func effectiveCloudReasoningEffort(for modelID: String) -> ReasoningEffort {
        let info = models.first(where: { $0.id == modelID })
            ?? ZDRModelCatalog.builtinModels.first(where: { $0.id == modelID })
        let supported = Set((info?.supportedReasoningEfforts ?? []).map { $0.lowercased() })
        guard !supported.isEmpty else { return .off }
        if reasoningEffort == .off { return .off }
        if supported.contains(reasoningEffort.rawValue) { return reasoningEffort }
        if reasoningEffort == .medium && supported.contains("high") { return .high }
        if supported.contains("low") { return .low }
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
    public var activeSheet: ActiveCoordinatorSheet?

    // First-run onboarding state (smart existing-user migration, isolated in QA scenes)
    public private(set) var hasCompletedOnboarding: Bool = false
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
    public var lockWithFaceID: Bool = false {
        didSet { savePreferences() }
    }
    public var requireBiometricsForHighRisk: Bool = true {
        didSet { savePreferences() }
    }
    public var disableKeyboardLearning: Bool = true {
        didSet { savePreferences() }
    }

    // MARK: - Computed Presentation Helpers

    public var targetDisplayName: String {
        switch activeTarget {
        case .zdrCloud:
            return "ZDR Cloud"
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
                "Explain an error"
            ]
        case .pairedHarness, .loopback:
            return [
                "Summarize git status",
                "Run tests",
                "Review uncommitted changes"
            ]
        }
    }

    public var activeModelDisplayName: String {
        ZDRModelCatalog.displayName(for: selectedModelID, catalog: models)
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

    // MARK: - Private Dependencies & Tasks

    private let keychain: any KeychainStorage
    private let userDefaults: UserDefaults
    private let identityStore: DeviceIdentityStore
    private let pairedStore: PairedHarnessStore
    private let localVault: EphemeralLocalVault
    private let burnService: VaultBurnService
    private let biometricGate: any BiometricAuthenticating
    private let bonjourDiscovery: BonjourHarnessDiscovery
    private let networkPathMonitor: any RemoteNetworkPathMonitoring
    private let cloudTransport: ZDRCloudTransport
    private let customImageGenerator: (any ZDRImageGenerating)?
    private let svgRasterizer: ZDRCloudImageGenerator.SVGRasterizer
    private let voiceDictationEngine: any ZDRVoiceDictationEngine
    private let streamCoalesceNanoseconds: UInt64
    private let pairingClient: RemotePairingClient
    private let wsConnector: any RemoteWebSocketConnector
    private let allowLoopbackForTesting: Bool

    private var activeHarnessTransport: (any HarnessTransport)?
    private var harnessEventTask: Task<Void, Never>?
    private var harnessStateTask: Task<Void, Never>?
    private var bonjourTask: Task<Void, Never>?
    private var networkPathTask: Task<Void, Never>?
    private var streamingTask: Task<Void, Never>?
    private var deviceLoginTask: Task<Void, Never>?
    private var thinkingTimerTask: Task<Void, Never>?
    private var dictationTask: Task<Void, Never>?

    // Coalesced 120 Hz streaming buffer & response telemetry
    private var activeStreamGeneration: UInt64 = 0
    private var streamingMessageID: String?
    private var pendingTextBuffer: String = ""
    private var pendingReasoningBuffer: String = ""
    private var flushTask: Task<Void, Never>?
    private var streamStartedAt: ContinuousClock.Instant?
    private var streamingReportedOutputTokens: Int?
    internal private(set) var streamFlushCount: Int = 0

    // Voice dictation & draft coordination
    private var dictationGeneration: UInt64 = 0
    private var dictationBaseDraft: String = ""
    private var suppressDraftSync = false
    private var connectionPreferencesByHarness: [String: RemoteConnectionPreference] = [:]
    private var suppressPreferencePersistence = false

    private let jsonEncoder = JSONEncoder()
    private let jsonDecoder = JSONDecoder()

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
        streamCoalesceNanoseconds: UInt64 = HarnessCoordinator.streamCoalesceIntervalNanoseconds
    ) {
        self.keychain = keychain
        self.userDefaults = userDefaults
        self.biometricGate = biometricGate
        self.wsConnector = wsConnector
        self.networkPathMonitor = networkPathMonitor
        self.allowLoopbackForTesting = allowLoopbackForTesting
        self.customImageGenerator = imageGenerator
        self.svgRasterizer = svgRasterizer ?? { svg, size in
            try await ZDRSVGRasterizer.rasterize(svg: svg, size: size)
        }
        self.voiceDictationEngine = voiceDictationEngine
        self.streamCoalesceNanoseconds = max(1_000_000, streamCoalesceNanoseconds)
        self.identityStore = DeviceIdentityStore(keychain: keychain)
        self.pairedStore = PairedHarnessStore(keychain: keychain)
        self.localVault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: vaultDirectoryURL
        )
        self.burnService = VaultBurnService(vault: self.localVault, keychain: keychain)
        self.bonjourDiscovery = BonjourHarnessDiscovery()
        self.pairingClient = RemotePairingClient(
            identityStore: self.identityStore,
            pairedStore: self.pairedStore,
            connector: wsConnector,
            allowLoopbackForTesting: allowLoopbackForTesting
        )
        if let cloudTransport {
            self.cloudTransport = cloudTransport
        } else {
            self.cloudTransport = try! ZDRCloudTransport()
        }

        loadPreferences()

        #if DEBUG
        if let qaScene = ZDRQAScene.fromArguments() {
            applyQAScene(qaScene)
        }
        #endif
    }

    // MARK: - Lifecycle Bootstrap

    public func bootstrap() async {
        #if DEBUG
        // Skip live network bootstrap when running deterministic Simulator QA fixture scenes.
        if ZDRQAScene.fromArguments() != nil {
            return
        }
        #endif

        await syncVaultMode()
        await restoreCloudSessionFromKeychain()
        await reloadPairedHarnesses()
        await restoreLocalSessionsIfPermitted()
        migrateExistingUserOnboardingIfNeeded(includeAsyncRestoredState: true)
        startBonjourDiscovery()
        startNetworkPathMonitoring()

        #if DEBUG
        // Support automated Simulator live loopback launch via arguments (DEBUG only):
        // --loopback-port <port> --loopback-token <token>
        let args = ProcessInfo.processInfo.arguments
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
        flushStreamingBuffersNow()
        if isGenerating || streamingMessageID != nil {
            cancelActiveGeneration()
        } else {
            saveCurrentSessionSnapshot()
        }
        activeStreamGeneration &+= 1
        await disconnectCurrentHarness()

        activeTarget = target
        editingUserMessageID = nil
        bannerError = nil
        pendingApproval = nil
        isApprovalMinimized = false
        approvalState = .pending

        switch target {
        case .zdrCloud:
            activeHarnessSessionID = nil
            activeWorkspaceCwd = nil
            activeGitBranch = nil
            activeGitDirty = false
            activeTransportMode = nil
            connectionState = .disconnected
            if let recentCloud = sessions.first(where: { !$0.targetIsHarness }) {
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

        case .loopback(let port, let token):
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
            await connectPairedHarness(id: harnessID)
        }
    }

    public func retryConnection() async {
        switch activeTarget {
        case .zdrCloud:
            bannerError = nil
        case .pairedHarness(let id):
            await connectPairedHarness(id: id)
        case .loopback(let port, let token):
            await selectTarget(.loopback(port: port, token: token))
        }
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
            let transport = RemotePQCHarnessTransport(
                pairedHarness: record,
                identityStore: identityStore,
                bonjourEndpointHint: nil,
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
                            // Re-hydrate authoritative state after auto-reconnect (e.g. Wi-Fi <-> 5G switch)
                            // so streamed replies and pending approvals are never missed.
                            Task { [weak self] in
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
        let reply = try await transport.send(
            .getState(sessionID: sessionID ?? activeHarnessSessionID),
            requestID: ZDRBrandedID.makeRequestID()
        )
        handleServerEvent(reply)
    }

    // MARK: - Messaging, Picture Creation & Streaming

    public func beginEditingMessage(id messageID: String) {
        guard !isGenerating,
              let message = messages.first(where: { $0.id == messageID && $0.role == .user }) else {
            return
        }
        if isDictating {
            stopVoiceDictation()
        }
        isImageCreationMode = false
        editingUserMessageID = message.id
        composerDraft = message.text
        bannerError = nil
    }

    public func cancelEditingMessage() {
        guard editingUserMessageID != nil else { return }
        editingUserMessageID = nil
        composerDraft = ""
    }

    public func sendDraft() async {
        if isDictating {
            stopVoiceDictation()
        }
        guard !isGenerating else { return }
        let prompt = composerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if isImageCreationMode {
            guard !prompt.isEmpty else { return }
            editingUserMessageID = nil
            composerDraft = ""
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
            let mergedPhotos = photos.isEmpty ? original.attachedPhotos : photos
            guard !prompt.isEmpty || !mergedPhotos.isEmpty else { return }
            let effectivePrompt = prompt.isEmpty ? "Describe this photo." : prompt
            editingUserMessageID = nil
            composerDraft = ""
            pendingAttachments = []
            pendingAttachmentContents = [:]
            pendingPhotos = []
            messages.removeSubrange(editIndex...)
            saveCurrentSessionSnapshot()
            await sendPrompt(
                effectivePrompt,
                attachments: mergedAttachments,
                attachmentContents: attachmentContents,
                photos: mergedPhotos
            )
            return
        }

        editingUserMessageID = nil
        guard !prompt.isEmpty || !photos.isEmpty else { return }
        let effectivePrompt = prompt.isEmpty ? "Describe this photo." : prompt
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

    /// Toggles private on-device voice dictation, streaming live transcript smoothly into `composerDraft`.
    public func toggleVoiceDictation() {
        if isDictating {
            stopVoiceDictation()
        } else {
            startVoiceDictation()
        }
    }

    private func startVoiceDictation() {
        dictationGeneration &+= 1
        let generation = dictationGeneration
        dictationTask?.cancel()
        dictationError = nil
        dictationAudioLevel = 0.0
        dictationBaseDraft = composerDraft
        isDictating = true

        let engine = voiceDictationEngine
        dictationTask = Task { [weak self] in
            do {
                let stream = engine.startDictation(locale: .current)
                for try await event in stream {
                    try Task.checkCancellation()
                    guard let self, self.dictationGeneration == generation else { return }
                    switch event {
                    case .started:
                        self.isDictating = true
                    case .audioLevel(let level):
                        self.dictationAudioLevel = min(max(level, 0.0), 1.0)
                    case .partialTranscript(let partial):
                        self.composerDraft = ZDRVoiceDictationHelpers.mergeTranscript(
                            prefix: self.dictationBaseDraft,
                            liveTranscript: partial
                        )
                    case .finalTranscript(let finalText):
                        let merged = ZDRVoiceDictationHelpers.mergeTranscript(
                            prefix: self.dictationBaseDraft,
                            liveTranscript: finalText
                        )
                        self.composerDraft = merged
                        self.dictationBaseDraft = merged
                    case .stopped:
                        self.isDictating = false
                        self.dictationAudioLevel = 0.0
                    }
                }
                if let self, self.dictationGeneration == generation {
                    self.isDictating = false
                    self.dictationAudioLevel = 0.0
                }
            } catch is CancellationError {
                if let self, self.dictationGeneration == generation {
                    self.isDictating = false
                    self.dictationAudioLevel = 0.0
                }
            } catch {
                guard let self, self.dictationGeneration == generation else { return }
                let mapped = ZDRVoiceDictationHelpers.mapRecognitionError(error)
                self.isDictating = false
                self.dictationAudioLevel = 0.0
                if mapped != .cancelled {
                    self.dictationError = mapped.localizedDescription
                }
            }
        }
    }

    /// Gracefully stops active on-device voice dictation, preserving transcribed text with zero audio retention.
    public func stopVoiceDictation() {
        let wasActive = isDictating || dictationTask != nil
        dictationGeneration &+= 1
        dictationTask?.cancel()
        dictationTask = nil
        isDictating = false
        dictationAudioLevel = 0.0
        dictationBaseDraft = ""
        guard wasActive else { return }
        let engine = voiceDictationEngine
        Task.detached(priority: .utility) {
            await engine.stopDictation()
        }
    }

    /// Immediately cancels active voice dictation and discards audio buffers cleanly.
    public func cancelVoiceDictation() {
        let wasActive = isDictating || dictationTask != nil
        dictationGeneration &+= 1
        dictationTask?.cancel()
        dictationTask = nil
        isDictating = false
        dictationAudioLevel = 0.0
        dictationBaseDraft = ""
        guard wasActive else { return }
        let engine = voiceDictationEngine
        Task.detached(priority: .utility) {
            await engine.cancelDictation()
        }
    }

    internal func waitForDictationIdleForTesting() async {
        await dictationTask?.value
    }

    public func sendPrompt(
        _ prompt: String,
        attachments: [String] = [],
        attachmentContents: [String: String] = [:],
        photos: [AttachedPhotoItem] = []
    ) async {
        guard !isGenerating else { return }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !photos.isEmpty else { return }
        bannerError = nil

        if let imageCommand = Self.parseImageSlashCommand(trimmed) {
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
                trimmed,
                attachments: attachments,
                attachmentContents: attachmentContents,
                photos: photos,
                appendUserMessage: true
            )
        case .pairedHarness, .loopback:
            await sendHarnessPrompt(
                trimmed,
                attachments: attachments,
                appendUserMessage: true
            )
        }
    }

    /// Generates a zero-retention picture via ZDR.sh Cloud in the active conversation and saves to the local vault.
    public func generateImage(prompt: String, style: ZDRImageStyle? = nil) async {
        guard !isGenerating else { return }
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
        messages.removeSubrange(targetIdx...)
        bannerError = nil
        saveCurrentSessionSnapshot()

        switch activeTarget {
        case .zdrCloud:
            await sendCloudPrompt(
                userPrompt,
                attachments: userAttachments,
                attachmentContents: [:],
                appendUserMessage: false
            )
        case .pairedHarness, .loopback:
            await sendHarnessPrompt(
                userPrompt,
                attachments: userAttachments,
                appendUserMessage: false
            )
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
                    attachmentContents: [:],
                    appendUserMessage: false
                )
            case .pairedHarness, .loopback:
                await sendHarnessPrompt(
                    lastNonNotice.text,
                    attachments: lastNonNotice.attachments,
                    appendUserMessage: false
                )
            }

        case .notice:
            break
        }
    }

    public func cancelActiveGeneration() {
        flushStreamingBuffersNow()
        activeStreamGeneration &+= 1
        streamingTask?.cancel()
        streamingTask = nil
        stopThinkingTimer()
        let wasGenerating = isGenerating || streamingMessageID != nil
        isGenerating = false
        activeStatusVerb = nil

        if let msgID = streamingMessageID,
           let idx = messages.firstIndex(where: { $0.id == msgID }) {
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

    public func toggleToolCallExpanded(messageID: String, toolCallID: String) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }),
              let tIdx = messages[mIdx].toolCalls.firstIndex(where: { $0.id == toolCallID }) else {
            return
        }
        messages[mIdx].toolCalls[tIdx].isExpanded.toggle()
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

        let latestUserMessageID: String?
        if appendUserMessage {
            let userMsg = ChatMessage(
                role: .user,
                text: prompt,
                attachments: attachments,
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
        streamStartedAt = ContinuousClock.now
        streamingReportedOutputTokens = nil
        isGenerating = true
        activeStatusVerb = "Thinking"
        startThinkingTimer()

        var historyMessages: [CloudChatMessage] = messages.compactMap { msg in
            guard msg.id != assistantMsg.id else { return nil }
            switch msg.role {
            case .user:
                let photoURLs = msg.attachedPhotos.map(\.dataURL)
                if msg.id == latestUserMessageID && !attachmentContents.isEmpty {
                    let blocks = attachments.compactMap { name -> String? in
                        guard let content = attachmentContents[name], !content.isEmpty else { return nil }
                        return "Attached file `\(name)`:\n```\n\(content)\n```"
                    }
                    if !blocks.isEmpty {
                        return CloudChatMessage(
                            role: .user,
                            content: "\(msg.text)\n\n\(blocks.joined(separator: "\n\n"))",
                            imageDataURLs: photoURLs
                        )
                    }
                }
                return CloudChatMessage(
                    role: .user,
                    content: msg.text,
                    imageDataURLs: photoURLs
                )
            case .assistant:
                guard !msg.text.isEmpty else { return nil }
                return CloudChatMessage(role: .assistant, content: msg.text)
            case .notice:
                return nil
            }
        }
        if historyMessages.isEmpty {
            historyMessages.append(
                CloudChatMessage(
                    role: .user,
                    content: prompt,
                    imageDataURLs: photos.map(\.dataURL)
                )
            )
        }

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
                self.finishStreamingMessage(assistantMsg.id)
                await self.persistCurrentSessionIfPermitted()
            } catch is CancellationError {
                guard let self,
                      self.activeSessionID == targetSessionID,
                      self.activeStreamGeneration == streamGeneration else {
                    return
                }
                self.finishStreamingMessage(assistantMsg.id)
            } catch {
                guard let self,
                      self.activeSessionID == targetSessionID,
                      self.activeStreamGeneration == streamGeneration else {
                    return
                }
                self.flushStreamingBuffersNow()
                self.stopThinkingTimer()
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

    private func sendHarnessPrompt(
        _ prompt: String,
        attachments: [String],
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

        if appendUserMessage {
            messages.append(ChatMessage(role: .user, text: prompt, attachments: attachments))
            saveCurrentSessionSnapshot(firstPromptHint: prompt, pruneEmptyAssistantPlaceholders: false)
        }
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
        streamStartedAt = ContinuousClock.now
        streamingReportedOutputTokens = nil
        isGenerating = true
        activeStatusVerb = "Thinking"
        startThinkingTimer()

        streamingTask?.cancel()
        streamingTask = Task { [weak self] in
            guard let self else { return }
            do {
                let reply = try await transport.send(
                    .submitPrompt(sessionID: sessionID, prompt: prompt, attachments: attachments),
                    requestID: ZDRBrandedID.makeRequestID()
                )
                guard self.activeSessionID == targetSessionID,
                      self.activeStreamGeneration == streamGeneration else {
                    return
                }
                self.handleServerEvent(reply)
                self.finishStreamingMessage(assistantMsg.id)
                try? await self.refreshWorkbenchState(sessionID: sessionID)
            } catch is CancellationError {
                guard self.activeSessionID == targetSessionID,
                      self.activeStreamGeneration == streamGeneration else {
                    return
                }
                self.finishStreamingMessage(assistantMsg.id)
            } catch {
                guard self.activeSessionID == targetSessionID,
                      self.activeStreamGeneration == streamGeneration else {
                    return
                }
                self.finishStreamingMessage(assistantMsg.id)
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
            activeStatusVerb = nil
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
            flushStreamingBuffersNow()
        }
    }

    private func scheduleCoalescedFlush() {
        guard flushTask == nil else { return }
        let targetSessionID = activeSessionID
        let streamGeneration = activeStreamGeneration
        let delayNs = streamCoalesceNanoseconds
        flushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            await MainActor.run {
                guard let self,
                      self.activeSessionID == targetSessionID,
                      self.activeStreamGeneration == streamGeneration else {
                    return
                }
                self.flushStreamingBuffersNow()
            }
        }
    }

    public func flushStreamingBuffersNow() {
        flushTask?.cancel()
        flushTask = nil

        guard !pendingTextBuffer.isEmpty || !pendingReasoningBuffer.isEmpty else { return }

        if streamingMessageID == nil {
            let msg = ChatMessage(role: .assistant, text: "", modelID: selectedModelID, isStreaming: true)
            messages.append(msg)
            streamingMessageID = msg.id
        }

        if let msgID = streamingMessageID,
           let idx = messages.firstIndex(where: { $0.id == msgID }) {
            if !pendingReasoningBuffer.isEmpty {
                let existing = messages[idx].reasoning ?? ""
                messages[idx].reasoning = existing + pendingReasoningBuffer
                if thinkingElapsedSeconds > 0 {
                    messages[idx].reasoningDurationSeconds = thinkingElapsedSeconds
                }
                pendingReasoningBuffer.removeAll(keepingCapacity: true)
            }
            if !pendingTextBuffer.isEmpty {
                messages[idx].text.append(pendingTextBuffer)
                pendingTextBuffer.removeAll(keepingCapacity: true)
            }
            streamFlushCount += 1
        } else {
            pendingTextBuffer.removeAll(keepingCapacity: false)
            pendingReasoningBuffer.removeAll(keepingCapacity: false)
        }
    }

    private func finishStreamingMessage(_ messageID: String) {
        flushStreamingBuffersNow()
        stopThinkingTimer()
        isGenerating = false
        activeStatusVerb = nil
        if let idx = messages.firstIndex(where: { $0.id == messageID }) {
            messages[idx].isStreaming = false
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
        saveCurrentSessionSnapshot()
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
        thinkingTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await MainActor.run {
                    guard let self, self.isGenerating else { return }
                    self.thinkingElapsedSeconds += 1
                }
            }
        }
    }

    private func stopThinkingTimer() {
        thinkingTimerTask?.cancel()
        thinkingTimerTask = nil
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

        case .workspaceFiles, .boostComparison, .auditVerified,
             .updateStatus, .extraMetadata, .mcpContent, .microVmOutput, .unknown:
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

        case .turnEnd:
            if let sid = streamingMessageID {
                finishStreamingMessage(sid)
            } else {
                stopThinkingTimer()
                isGenerating = false
                activeStatusVerb = nil
            }
            Task { [weak self] in
                try? await self?.refreshWorkbenchState(sessionID: sessionID)
            }

        case .toolCallStarted(let callID, let name, let args, let sandbox):
            flushStreamingBuffersNow()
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
            presentApproval(challenge)

        case .approvalResolved(let challengeID, let approved, _):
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

        case .sessionTitleChanged(let title):
            if let idx = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[idx].title = title
            }

        default:
            break
        }
    }

    private func applyWorkbenchSnapshot(_ snapshot: WorkbenchState) {
        if !snapshot.models.isEmpty {
            models = snapshot.models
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

            // Reconstruct chat items cleanly from authoritative transcript.
            messages = Self.convertTranscript(active.transcript)
            if !messages.isEmpty {
                saveCurrentSessionSnapshot()
            }

            if let challenge = active.pendingApproval {
                if pendingApproval?.challengeID != challenge.challengeID {
                    presentApproval(challenge)
                }
            } else if pendingApproval != nil, case .pending = approvalState {
                clearApprovalState()
            }

            if case .pairedHarness(let hid) = activeTarget,
               let idx = pairedHarnesses.firstIndex(where: { $0.id == hid }) {
                pairedHarnesses[idx].cwd = active.cwd
                pairedHarnesses[idx].gitBranch = active.gitBranch
                pairedHarnesses[idx].hasPendingApproval = active.pendingApproval != nil
            }
        }
    }

    private func attachOrUpdateToolCall(_ item: ToolCallItem) {
        if let msgID = streamingMessageID,
           let mIdx = messages.firstIndex(where: { $0.id == msgID }) {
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
        }
    }

    // MARK: - High-Trust Approval Resolution

    public func presentApproval(_ challenge: ApprovalChallenge) {
        pendingApproval = challenge
        isApprovalMinimized = false
        approvalErrorMessage = nil
        approvalState = challenge.isExpired() ? .expired : .pending
        activeSheet = .approval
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

        // Submit to live harness transport when connected; in QA fixture mode settle cleanly.
        if let transport = activeHarnessTransport {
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
            let verification = try await pairingClient.beginPairing(
                qrURI: trimmed,
                deviceName: deviceName,
                cloudAPIKey: apiKey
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

    public func revokePairedHarness(id harnessID: String) async {
        if case .pairedHarness(let activeID) = activeTarget,
           activeID == harnessID,
           let remote = activeHarnessTransport as? RemotePQCHarnessTransport {
            try? await remote.sendRevokePairing()
            activeHarnessTransport = nil
            harnessEventTask?.cancel()
            harnessStateTask?.cancel()
            activeTarget = .zdrCloud
            connectionState = .disconnected
        }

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
        let start = try await cloudTransport.startDeviceLogin(clientName: "ZDR iOS")
        let verifyURL = try ZDRCloudTransport.validateVerificationURI(
            start.verificationURIComplete,
            allowLoopback: allowLoopbackForTesting
        )
        let expiresAt = Date().addingTimeInterval(TimeInterval(start.expiresIn))
        cloudAuthState = .authorizing(
            userCode: start.userCode,
            verificationURL: verifyURL,
            expiresAt: expiresAt
        )

        let transport = cloudTransport
        let minPollInterval = deviceLoginMinPollIntervalSeconds
        deviceLoginTask = Task { [weak self] in
            var interval = max(Double(start.interval), minPollInterval)
            while !Task.isCancelled && Date() < expiresAt {
                try? await Task.sleep(nanoseconds: UInt64(max(0.01, interval) * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                do {
                    let poll = try await transport.pollDeviceLogin(deviceCode: start.deviceCode)
                    guard !Task.isCancelled else { return }
                    switch poll {
                    case .pending:
                        continue
                    case .slowDown(let newInterval):
                        interval = max(Double(newInterval), interval)
                    case .approved(let apiKey, let accountName, _):
                        try await self.completeCloudSignIn(apiKey: apiKey, fallbackName: accountName)
                        return
                    case .denied:
                        self.cloudAuthState = .signedOut
                        self.bannerError = CanvasBannerError(
                            kind: .general,
                            message: ZDRTransportError.deviceLoginDenied.localizedDescription,
                            retryable: false
                        )
                        return
                    case .expired:
                        self.cloudAuthState = .signedOut
                        self.bannerError = CanvasBannerError(
                            kind: .general,
                            message: ZDRTransportError.deviceLoginExpired.localizedDescription,
                            retryable: true
                        )
                        return
                    case .keyLimitReached:
                        self.cloudAuthState = .signedOut
                        self.bannerError = CanvasBannerError(
                            kind: .general,
                            message: ZDRTransportError.deviceKeyLimitReached.localizedDescription,
                            retryable: false
                        )
                        return
                    }
                } catch {
                    self.cloudAuthState = .signedOut
                    self.handleTransportError(error)
                    return
                }
            }
            if !Task.isCancelled, let self {
                self.cloudAuthState = .signedOut
            }
        }

        return verifyURL
    }

    internal func waitForDeviceLoginIdleForTesting() async {
        await deviceLoginTask?.value
    }

    public func cancelCloudDeviceLogin() {
        deviceLoginTask?.cancel()
        deviceLoginTask = nil
        if case .authorizing = cloudAuthState {
            cloudAuthState = .signedOut
        }
    }

    public func signInWithAPIKey(_ rawKey: String) async throws {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count >= 16, trimmed.utf8.count <= 256,
              !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            throw ZDRTransportError.unauthorized
        }
        try await cloudTransport.verifyAPIKey(trimmed)
        try await completeCloudSignIn(apiKey: trimmed, fallbackName: "zdr.sh")
    }

    public func signOutCloud() async {
        deviceLoginTask?.cancel()
        deviceLoginTask = nil
        if let key = loadCloudAPIKey() {
            try? await cloudTransport.logout(apiKey: key)
        }
        try? keychain.delete(service: ZDRKeychainService.cloudCredentials, account: Self.cloudAPIKeyAccount)
        await cloudTransport.updateAPIKey(nil)
        cloudAuthState = .signedOut
        models = ZDRModelCatalog.builtinModels
    }

    private func completeCloudSignIn(apiKey: String, fallbackName: String) async throws {
        try keychain.save(
            Data(apiKey.utf8),
            service: ZDRKeychainService.cloudCredentials,
            account: Self.cloudAPIKeyAccount
        )
        await cloudTransport.updateAPIKey(apiKey)

        let profile = try? await cloudTransport.fetchAccount()
        let email = (profile?.email.isEmpty == false) ? profile!.email : fallbackName
        let name = (profile?.name.isEmpty == false) ? profile!.name : fallbackName
        cloudAuthState = .signedIn(email: email, accountName: name, balanceEur: profile?.balanceEur)

        if let fetchedModels = try? await cloudTransport.fetchModels(), !fetchedModels.isEmpty {
            models = fetchedModels
        }
    }

    private func restoreCloudSessionFromKeychain() async {
        guard let key = loadCloudAPIKey() else {
            cloudAuthState = .signedOut
            return
        }
        await cloudTransport.updateAPIKey(key)
        if let profile = try? await cloudTransport.fetchAccount() {
            let email = profile.email.isEmpty ? "Signed in" : profile.email
            cloudAuthState = .signedIn(
                email: email,
                accountName: profile.name.isEmpty ? email : profile.name,
                balanceEur: profile.balanceEur
            )
        } else {
            cloudAuthState = .signedIn(email: "Signed in", accountName: "zdr.sh", balanceEur: nil)
        }
        if let fetched = try? await cloudTransport.fetchModels(), !fetched.isEmpty {
            models = fetched
        }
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
        return (str?.isEmpty == false) ? str : nil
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
        flushStreamingBuffersNow()

        var snapshotMessages: [ChatMessage] = []
        snapshotMessages.reserveCapacity(messages.count)
        for var msg in messages {
            if pruneEmptyAssistantPlaceholders && Self.isEmptyGhostAssistantMessage(msg) {
                continue
            }
            if msg.isStreaming {
                msg.isStreaming = false
                if msg.reasoning != nil, msg.reasoningDurationSeconds == nil {
                    msg.reasoningDurationSeconds = max(thinkingElapsedSeconds, 1)
                }
            }
            for iIdx in msg.generatedImages.indices where msg.generatedImages[iIdx].isGenerating {
                msg.generatedImages[iIdx].isGenerating = false
            }
            snapshotMessages.append(msg)
        }

        if pruneEmptyAssistantPlaceholders && !isGenerating {
            messages = snapshotMessages
        }

        guard let savedSession = updateCurrentSessionRecord(
            firstPromptHint: firstPromptHint,
            messagesSnapshot: snapshotMessages
        ) else {
            return
        }

        if persistInBackground && historyPolicy != .ephemeralRAMOnly {
            Task { [weak self] in
                await self?.persistSessionRecordIfPermitted(savedSession)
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
        setComposerDraftSilently("")
        pendingAttachments = []
        pendingAttachmentContents = [:]
        pendingPhotos = []
        bannerError = nil
        lastResponseMeta = nil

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

        activeSessionID = latest.id
        messages = latest.messages
        selectedModelID = latest.modelID
        editingUserMessageID = nil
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
        } else if !latest.targetIsHarness && activeTarget.isHarness {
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
    public func redactedShareText(_ rawText: String) -> String {
        var cleaned = SecretScanner.redact(rawText).redacted
        if let key = loadCloudAPIKey(), !key.isEmpty {
            cleaned = cleaned.replacingOccurrences(of: key, with: "[REDACTED:zdr-key]")
        }
        return cleaned
    }

    /// Exports a clean, readable Markdown transcript of user prompts, assistant replies, and code blocks.
    /// Always redacts secrets and API keys before returning.
    public func exportSessionMarkdown(id sessionID: String) -> String {
        let storedSession = sessions.first(where: { $0.id == sessionID })
        let exportMessages: [ChatMessage]
        let rawTitle: String
        let targetLabel: String
        let fallbackModelID: String

        if sessionID == activeSessionID {
            flushStreamingBuffersNow()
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

        let activeAPIKey = loadCloudAPIKey()
        func redactForExport(_ value: String) -> String {
            var cleaned = SecretScanner.redact(value).redacted
            if let key = activeAPIKey, !key.isEmpty {
                cleaned = cleaned.replacingOccurrences(of: key, with: "[REDACTED:zdr-key]")
            }
            return cleaned
        }

        let safeTitle = redactForExport(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
        let modelName = ZDRModelCatalog.displayName(for: fallbackModelID, catalog: models)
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
                        let name = ZDRModelCatalog.displayName(for: msgModel, catalog: models)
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
        sessions.removeAll(where: { $0.id == sessionID })
        draftsBySessionID.removeValue(forKey: sessionID)
        try? await localVault.delete(id: sessionID)
        if activeSessionID == sessionID {
            cancelVoiceDictation()
            let shouldCancelHarnessTurn = isGenerating
            let harnessSessionToCancel = activeHarnessSessionID
            activeStreamGeneration &+= 1
            streamingTask?.cancel()
            streamingTask = nil
            flushTask?.cancel()
            flushTask = nil
            pendingTextBuffer.removeAll(keepingCapacity: false)
            pendingReasoningBuffer.removeAll(keepingCapacity: false)
            stopThinkingTimer()
            isGenerating = false
            activeStatusVerb = nil
            streamingMessageID = nil
            streamStartedAt = nil
            streamingReportedOutputTokens = nil
            activeSessionID = ZDRBrandedID.makeSessionID()
            messages = []
            editingUserMessageID = nil
            setComposerDraftSilently("")
            pendingAttachments = []
            pendingAttachmentContents = [:]
            pendingPhotos = []
            bannerError = nil
            dictationError = nil
            lastResponseMeta = nil
            if activeTarget.isHarness {
                activeHarnessSessionID = nil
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
            }
        }
        onVaultBurned?()
    }

    /// One-tap cryptographic Burn of all local conversations, buffers, and caches.
    public func burnAllSessions() async {
        cancelVoiceDictation()
        let shouldCancelHarnessTurn = isGenerating
        let harnessSessionToCancel = activeHarnessSessionID
        activeStreamGeneration &+= 1
        streamingTask?.cancel()
        streamingTask = nil
        flushTask?.cancel()
        flushTask = nil
        stopThinkingTimer()
        isGenerating = false
        activeStatusVerb = nil
        streamingMessageID = nil
        streamStartedAt = nil
        streamingReportedOutputTokens = nil
        pendingTextBuffer.removeAll(keepingCapacity: false)
        pendingReasoningBuffer.removeAll(keepingCapacity: false)
        draftsBySessionID.removeAll()
        editingUserMessageID = nil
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
        activeHarnessSessionID = nil
        clearApprovalState()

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
        onVaultBurned?()
    }

    /// Destructive full Burn: revokes paired devices, logs out Cloud, and erases Keychain + local vault.
    public func burnAllAndSignOut() async {
        await burnAllSessions()

        if let remote = activeHarnessTransport as? RemotePQCHarnessTransport {
            try? await remote.sendRevokePairing()
        }
        await disconnectCurrentHarness()
        await signOutCloud()
        try? await burnService.burnAllAndDisconnect(resetDeviceIdentity: false)
        pairedHarnesses = []
        activeTarget = .zdrCloud
        connectionState = .disconnected
    }

    @discardableResult
    private func updateCurrentSessionRecord(
        firstPromptHint: String?,
        messagesSnapshot: [ChatMessage]? = nil
    ) -> ConversationSession? {
        let effectiveMessages = messagesSnapshot ?? messages
        let now = Date()
        if let idx = sessions.firstIndex(where: { $0.id == activeSessionID }) {
            let messagesChanged = sessions[idx].messages != effectiveMessages
            if !effectiveMessages.isEmpty || !sessions[idx].messages.isEmpty {
                sessions[idx].messages = effectiveMessages
            }
            sessions[idx].modelID = selectedModelID
            let existingTitle = sessions[idx].title.trimmingCharacters(in: .whitespacesAndNewlines)
            if existingTitle.isEmpty || existingTitle == "New conversation" || existingTitle == "Conversation" {
                if let derived = Self.deriveSessionTitle(firstPromptHint: firstPromptHint, messages: effectiveMessages) {
                    sessions[idx].title = derived
                }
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
            if case .pairedHarness(let id) = activeTarget { hid = id } else { hid = nil }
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
            saveCurrentSessionSnapshot(firstPromptHint: nil, pruneEmptyAssistantPlaceholders: !isGenerating)
        }
        try? await localVault.setMode(historyPolicy.vaultMode)
        if historyPolicy != .ephemeralRAMOnly {
            try? await localVault.prepareKeyIfNeeded()
        }
        isVaultHardwareProtected = await localVault.isHardwareProtected
        if historyPolicy == .autoBurn24Hours {
            await pruneExpiredSessions()
        }
        if historyPolicy != .ephemeralRAMOnly {
            let snapshotSessions = sessions
            for session in snapshotSessions {
                await persistSessionRecordIfPermitted(session)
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
        if var encoded = try? jsonEncoder.encode(session) {
            defer { zeroize(&encoded) }
            try? await localVault.save(id: session.id, plaintext: encoded)
        }
    }

    private func restoreLocalSessionsIfPermitted() async {
        guard historyPolicy != .ephemeralRAMOnly else {
            sessions = []
            return
        }
        guard let ids = try? await localVault.listIDs() else { return }
        var loaded: [ConversationSession] = []
        let cutoff = Date().addingTimeInterval(-Self.autoBurnIntervalSeconds)

        for id in ids {
            guard var data = try? await localVault.load(id: id) else { continue }
            defer { zeroize(&data) }
            if let session = try? jsonDecoder.decode(ConversationSession.self, from: data) {
                if historyPolicy == .autoBurn24Hours && session.updatedAt < cutoff {
                    try? await localVault.delete(id: id)
                } else {
                    loaded.append(session)
                }
            }
        }
        sessions = loaded
        sortSessions()
    }

    private func pruneExpiredSessions() async {
        let cutoff = Date().addingTimeInterval(-Self.autoBurnIntervalSeconds)
        let expired = sessions.filter { $0.updatedAt < cutoff }
        for item in expired {
            try? await localVault.delete(id: item.id)
        }
        sessions.removeAll { $0.updatedAt < cutoff }
    }

    // MARK: - Bonjour & Paired Harnesses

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
        let existingMap = Dictionary(uniqueKeysWithValues: pairedHarnesses.map { ($0.id, $0) })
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
    }

    internal func reconcileDiscoveredPeers(_ peers: [DiscoveredHarnessPeer]) {
        let byID = Dictionary(uniqueKeysWithValues: peers.map { ($0.harnessID, $0) })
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

    // MARK: - Error Mapping

    internal func handleTransportError(_ error: Error) {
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
            selectedModelID = model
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
    }

    private func savePreferences() {
        guard !suppressPreferencePersistence else { return }
        userDefaults.set(selectedModelID, forKey: PrefKey.selectedModelID)
        userDefaults.set(reasoningEffort.rawValue, forKey: PrefKey.reasoningEffort)
        userDefaults.set(historyPolicy.rawValue, forKey: PrefKey.historyPolicy)
        userDefaults.set(appearance.rawValue, forKey: PrefKey.appearance)
        userDefaults.set(hapticsEnabled, forKey: PrefKey.hapticsEnabled)
        userDefaults.set(lockWithFaceID, forKey: PrefKey.lockWithFaceID)
        userDefaults.set(requireBiometricsForHighRisk, forKey: PrefKey.requireBiometricsForHighRisk)
        userDefaults.set(disableKeyboardLearning, forKey: PrefKey.disableKeyboardLearning)
        let encodedPrefs = connectionPreferencesByHarness.mapValues(\.rawValue)
        userDefaults.set(encodedPrefs, forKey: PrefKey.connectionPreferences)
    }

    // MARK: - Transcript Conversion Helpers

    private static func convertTranscript(_ items: [TranscriptItem]) -> [ChatMessage] {
        var result: [ChatMessage] = []
        for (idx, item) in items.enumerated() {
            switch item {
            case .user(let text, let attachments, let tsMs):
                result.append(
                    ChatMessage(
                        id: "tr-user-\(idx)-\(tsMs)",
                        role: .user,
                        text: text,
                        attachments: attachments,
                        timestamp: Date(timeIntervalSince1970: TimeInterval(tsMs) / 1000.0)
                    )
                )
            case .assistant(let model, let reasoning, let text, let tsMs):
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
            case .tool(let callID, let name, let args, let sandbox, let output, let isError, let durationMs, let diff, let tsMs):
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
            case .notice(let title, let text, let tsMs):
                result.append(
                    ChatMessage(
                        id: "tr-notice-\(idx)-\(tsMs)",
                        role: .notice,
                        text: text,
                        timestamp: Date(timeIntervalSince1970: TimeInterval(tsMs) / 1000.0),
                        noticeTitle: title
                    )
                )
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
        case "bash", "shell":
            if let cmd = args.stringValue(forKey: "command"), !cmd.isEmpty {
                let compact = String(cmd.prefix(36))
                return running ? "Running \(compact)" : "Ran \(compact)"
            }
            return running ? "Running command" : "Ran command"
        case "glob", "grep", "search":
            return running ? "Searching workspace" : "Searched workspace"
        default:
            return running ? "Running \(name)" : "Ran \(name)"
        }
    }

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
        cloudAuthState = .signedIn(email: "alessandro@zdr.sh", accountName: "alessandro", balanceEur: 24.50)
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

        case .harnessSwitcher:
            activeTarget = .pairedHarness(id: macbook.id)
            connectionState = .connected(serverVersion: "0.1.0", zdrEnforced: true)
            activeWorkspaceCwd = "~/dev/zdr-ios"
            activeGitBranch = "main"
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
            connectionState = .connected(serverVersion: "0.1.0", zdrEnforced: true)
            activeWorkspaceCwd = "~/dev/zdr-ios"
            activeGitBranch = "main"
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
        }
    }
}
