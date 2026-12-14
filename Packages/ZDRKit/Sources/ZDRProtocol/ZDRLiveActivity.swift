#if canImport(ActivityKit)
import ActivityKit
#endif
import Foundation

// MARK: - Live Activity Phase

/// Coarse-grained, privacy-safe execution phase shown on the Lock Screen and Dynamic Island.
public enum ZDRLiveActivityPhase: String, Codable, Hashable, Sendable, CaseIterable {
    case thinking
    case runningTools
    case streaming
    case generatingImage
    case agentWorking
    case waitingApproval
    case completed
    case failed

    public var defaultStatusVerb: String {
        switch self {
        case .thinking:
            return "Thinking"
        case .runningTools:
            return "Running tools"
        case .streaming:
            return "Writing reply"
        case .generatingImage:
            return "Creating picture"
        case .agentWorking:
            return "Agent working"
        case .waitingApproval:
            return "Approval needed"
        case .completed:
            return "Done"
        case .failed:
            return "Needs attention"
        }
    }

    public var systemImage: String {
        switch self {
        case .thinking:
            return "sparkles"
        case .runningTools:
            return "terminal"
        case .streaming:
            return "text.bubble"
        case .generatingImage:
            return "wand.and.stars"
        case .agentWorking:
            return "cpu"
        case .waitingApproval:
            return "hand.raised.fill"
        case .completed:
            return "checkmark.circle.fill"
        case .failed:
            return "exclamationmark.circle.fill"
        }
    }

    /// Compact Dynamic Island trailing label. Active work phases return `nil` so the
    /// widget renders a live SpringBoard timer instead of a static badge.
    public var compactTrailingBadge: String? {
        switch self {
        case .waitingApproval:
            return "Wait"
        case .completed:
            return "Done"
        case .failed:
            return "Alert"
        case .thinking, .runningTools, .streaming, .generatingImage, .agentWorking:
            return nil
        }
    }

    public var isActiveWork: Bool {
        switch self {
        case .thinking, .runningTools, .streaming, .generatingImage, .agentWorking, .waitingApproval:
            return true
        case .completed, .failed:
            return false
        }
    }

    public var isTerminal: Bool {
        !isActiveWork
    }
}

// MARK: - Deep-Link Route

/// Strict deep-link routes opened when tapping a ZDR.sh Live Activity.
public enum ZDRLiveActivityRoute: String, Codable, Hashable, Sendable, CaseIterable {
    case session
    case hostedAgent = "hosted-agent"
    case approval

    public static let maxDeepLinkUTF8Bytes = 128

    public var deepLinkURL: URL {
        URL(string: "zdr://activity/\(rawValue)")!
    }

    /// Parses only canonical `zdr://activity/<route>` URLs up to 128 UTF-8 bytes
    /// with no credentials, port, query, fragment, percent-encoding, or extra segments.
    public static func parse(url: URL) -> ZDRLiveActivityRoute? {
        guard url.absoluteString.utf8.count <= maxDeepLinkUTF8Bytes,
              url.scheme?.lowercased() == "zdr",
              url.host()?.lowercased() == "activity",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.percentEncodedQuery == nil,
              components.percentEncodedFragment == nil else {
            return nil
        }

        let rawPath = components.percentEncodedPath
        guard !rawPath.contains("%"), !rawPath.contains("..") else {
            return nil
        }

        let segments = url.pathComponents.filter { $0 != "/" }
        guard segments.count == 1, let firstSegment = segments.first else {
            return nil
        }
        return ZDRLiveActivityRoute(rawValue: firstSegment.lowercased())
    }
}

// MARK: - Target Category

/// Privacy-safe coarse category describing where work is running.
/// Never carries machine names, sandbox names, hostnames, emails, or paths.
public enum ZDRLiveActivityTargetCategory: String, Codable, Hashable, Sendable, CaseIterable {
    case zdrCloud
    case cloudSandbox
    case pairedComputer

    public var targetLabel: String {
        switch self {
        case .zdrCloud:
            return "ZDR Cloud"
        case .cloudSandbox:
            return "Cloud sandbox"
        case .pairedComputer:
            return "Paired computer"
        }
    }
}

// MARK: - Activity Attributes & ContentState

/// Shared Live Activity attributes for ZDR.sh.
///
/// Privacy invariant: neither `ZDRAgentActivityAttributes` nor `ContentState` ever
/// stores prompts, replies, emails, hostnames, file paths, or shell commands.
public struct ZDRAgentActivityAttributes: Codable, Hashable, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public static let maxTargetLabelLength = 24
        public static let maxStatusVerbLength = 28

        private static let canonicalTargetLabels: [String: String] = [
            "zdr cloud": "ZDR Cloud",
            "hosted agent": "Hosted agent",
            "cloud sandbox": "Cloud sandbox",
            "paired computer": "Paired computer"
        ]

        private static let canonicalStatusVerbs: [String: String] = [
            "thinking": "Thinking",
            "running tools": "Running tools",
            "running command": "Running command",
            "running tests": "Running tests",
            "writing reply": "Writing reply",
            "creating picture": "Creating picture",
            "creating image": "Creating picture",
            "agent working": "Agent working",
            "starting agent": "Starting agent",
            "starting sandbox": "Starting sandbox",
            "resuming sandbox": "Resuming sandbox",
            "approval needed": "Approval needed",
            "waiting for approval": "Approval needed",
            "reading file": "Reading file",
            "editing file": "Editing file",
            "searching web": "Searching web",
            "reading webpage": "Reading webpage",
            "searching workspace": "Searching workspace",
            "done": "Done",
            "ready": "Ready",
            "needs attention": "Needs attention"
        ]

        public let phase: ZDRLiveActivityPhase
        public let targetLabel: String
        public let statusVerb: String
        public let startedAt: Date
        public let completedAt: Date?
        public let route: ZDRLiveActivityRoute
        public let activeTaskCount: Int

        private enum CodingKeys: String, CodingKey {
            case phase
            case targetLabel
            case statusVerb
            case startedAt
            case completedAt
            case route
            case activeTaskCount
        }

        public init(
            phase: ZDRLiveActivityPhase,
            targetLabel: String,
            statusVerb: String? = nil,
            startedAt: Date,
            completedAt: Date? = nil,
            route: ZDRLiveActivityRoute,
            activeTaskCount: Int = 1
        ) {
            self.phase = phase
            self.targetLabel = Self.sanitizeTargetLabel(targetLabel)
            self.statusVerb = Self.sanitizeStatusVerb(statusVerb, fallback: phase.defaultStatusVerb)
            self.startedAt = startedAt
            self.completedAt = completedAt
            self.route = route
            self.activeTaskCount = max(1, activeTaskCount)
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let decodedPhase = try container.decode(ZDRLiveActivityPhase.self, forKey: .phase)
            let decodedTarget = try container.decode(String.self, forKey: .targetLabel)
            let decodedVerb = try container.decodeIfPresent(String.self, forKey: .statusVerb)
            let decodedStartedAt = try container.decode(Date.self, forKey: .startedAt)
            let decodedCompletedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
            let decodedRoute = try container.decode(ZDRLiveActivityRoute.self, forKey: .route)
            let decodedCount = try container.decodeIfPresent(Int.self, forKey: .activeTaskCount) ?? 1

            self.init(
                phase: decodedPhase,
                targetLabel: decodedTarget,
                statusVerb: decodedVerb,
                startedAt: decodedStartedAt,
                completedAt: decodedCompletedAt,
                route: decodedRoute,
                activeTaskCount: decodedCount
            )
        }

        /// Maps any input strictly to one of the four generic safe target labels
        /// (`"ZDR Cloud"`, `"Hosted agent"`, `"Cloud sandbox"`, `"Paired computer"`),
        /// falling back to `"ZDR Cloud"` for anything unrecognized.
        public static func sanitizeTargetLabel(_ raw: String) -> String {
            let normalized = normalizeAllowlistKey(raw, stripTrailingEllipsis: false)
            guard normalized.count <= maxTargetLabelLength,
                  let canonical = canonicalTargetLabels[normalized] else {
                return "ZDR Cloud"
            }
            return canonical
        }

        /// Strictly allowlists generic short status verbs (`<= 28` chars) after
        /// stripping control characters and newlines. Never allows arbitrary user text,
        /// filenames, commands, emails, hostnames, or secrets through.
        public static func sanitizeStatusVerb(_ raw: String?, fallback: String) -> String {
            let fallbackKey = normalizeAllowlistKey(fallback, stripTrailingEllipsis: true)
            let safeFallback = canonicalStatusVerbs[fallbackKey] ?? ZDRLiveActivityPhase.thinking.defaultStatusVerb
            guard let raw else {
                return safeFallback
            }
            let key = normalizeAllowlistKey(raw, stripTrailingEllipsis: true)
            guard !key.isEmpty,
                  key.count <= maxStatusVerbLength,
                  let canonical = canonicalStatusVerbs[key] else {
                return safeFallback
            }
            return canonical
        }

        private static let toolExecutionStatusVerbs: Set<String> = [
            "running tools",
            "running command",
            "running tests",
            "reading file",
            "editing file",
            "searching web",
            "reading webpage",
            "searching workspace"
        ]

        internal static func isToolExecutionStatusVerb(_ raw: String?) -> Bool {
            guard let raw else { return false }
            let key = normalizeAllowlistKey(raw, stripTrailingEllipsis: true)
            return toolExecutionStatusVerbs.contains(key)
        }

        private static func normalizeAllowlistKey(_ raw: String, stripTrailingEllipsis: Bool) -> String {
            var scalars = String.UnicodeScalarView()
            scalars.reserveCapacity(raw.unicodeScalars.count)
            for scalar in raw.unicodeScalars {
                if scalar == "\n" || scalar == "\r" || scalar == "\t" {
                    scalars.append(" ")
                    continue
                }
                let category = scalar.properties.generalCategory
                if category == .control || category == .format {
                    continue
                }
                scalars.append(scalar)
            }
            var collapsed = String(scalars)
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if stripTrailingEllipsis {
                while collapsed.hasSuffix(".") || collapsed.hasSuffix("…") {
                    collapsed.removeLast()
                }
                collapsed = collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return collapsed.lowercased()
        }
    }

    public static let sessionNonceLength = 12

    /// Opaque random 12-character lowercase hex identifier carrying zero user metadata.
    public let sessionNonce: String

    private enum CodingKeys: String, CodingKey {
        case sessionNonce
    }

    public init(sessionNonce: String = ZDRAgentActivityAttributes.makeSessionNonce()) {
        self.sessionNonce = Self.sanitizeSessionNonce(sessionNonce)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedNonce = try container.decode(String.self, forKey: .sessionNonce)
        self.sessionNonce = Self.sanitizeSessionNonce(decodedNonce)
    }

    /// Generates an opaque random 12-character lowercase hexadecimal nonce.
    public static func makeSessionNonce() -> String {
        var generator = SystemRandomNumberGenerator()
        var hex = ""
        hex.reserveCapacity(sessionNonceLength)
        for _ in 0..<(sessionNonceLength / 2) {
            let byte = UInt8.random(in: 0...255, using: &generator)
            hex.append(String(format: "%02x", byte))
        }
        return hex
    }

    /// Accepts only exact 12-character hex nonces (normalized lowercase); any other
    /// input is replaced with a freshly generated opaque nonce.
    public static func sanitizeSessionNonce(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == sessionNonceLength,
              trimmed.unicodeScalars.allSatisfy({
                  ("0"..."9").contains($0) || ("a"..."f").contains($0) || ("A"..."F").contains($0)
              }) else {
            return makeSessionNonce()
        }
        return trimmed.lowercased()
    }
}

#if canImport(ActivityKit)
extension ZDRAgentActivityAttributes: ActivityAttributes {}
#endif

// MARK: - Pure Snapshot Builder

/// Pure, privacy-safe signal bundle derived from live coordinator and hosted-agent state.
public struct ZDRLiveActivityInput: Sendable, Equatable {
    public var isGenerating: Bool
    public var hasGeneratingImage: Bool
    public var hasActiveToolCalls: Bool
    public var hasLiveStreamingText: Bool
    public var activeStatusVerb: String?
    public var activeTargetCategory: ZDRLiveActivityTargetCategory
    public var hasPendingApproval: Bool
    public var isHostedAgentStreaming: Bool
    public var isHostedAgentProvisioning: Bool
    public var hasHostedAgentPendingApproval: Bool

    public init(
        isGenerating: Bool = false,
        hasGeneratingImage: Bool = false,
        hasActiveToolCalls: Bool = false,
        hasLiveStreamingText: Bool = false,
        activeStatusVerb: String? = nil,
        activeTargetCategory: ZDRLiveActivityTargetCategory = .zdrCloud,
        hasPendingApproval: Bool = false,
        isHostedAgentStreaming: Bool = false,
        isHostedAgentProvisioning: Bool = false,
        hasHostedAgentPendingApproval: Bool = false
    ) {
        self.isGenerating = isGenerating
        self.hasGeneratingImage = hasGeneratingImage
        self.hasActiveToolCalls = hasActiveToolCalls
        self.hasLiveStreamingText = hasLiveStreamingText
        self.activeStatusVerb = activeStatusVerb
        self.activeTargetCategory = activeTargetCategory
        self.hasPendingApproval = hasPendingApproval
        self.isHostedAgentStreaming = isHostedAgentStreaming
        self.isHostedAgentProvisioning = isHostedAgentProvisioning
        self.hasHostedAgentPendingApproval = hasHostedAgentPendingApproval
    }
}

public enum ZDRLiveActivitySnapshotBuilder: Sendable {
    /// Converts current work signals into a privacy-safe Live Activity `ContentState`.
    ///
    /// Zero-permanence invariant: returns `nil` whenever no active work or pending
    /// approval exists on either the primary surface or the hosted agent.
    public static func buildContentState(
        from input: ZDRLiveActivityInput,
        startedAt: Date
    ) -> ZDRAgentActivityAttributes.ContentState? {
        let mainIsActive = input.hasPendingApproval || input.hasGeneratingImage || input.isGenerating
        let hostedIsActive = input.hasHostedAgentPendingApproval
            || input.isHostedAgentStreaming
            || input.isHostedAgentProvisioning

        guard mainIsActive || hostedIsActive else {
            return nil
        }

        let activeTaskCount = (mainIsActive ? 1 : 0) + (hostedIsActive ? 1 : 0)

        if input.hasPendingApproval {
            return ZDRAgentActivityAttributes.ContentState(
                phase: .waitingApproval,
                targetLabel: input.activeTargetCategory.targetLabel,
                statusVerb: ZDRLiveActivityPhase.waitingApproval.defaultStatusVerb,
                startedAt: startedAt,
                completedAt: nil,
                route: .approval,
                activeTaskCount: activeTaskCount
            )
        }

        if input.hasHostedAgentPendingApproval {
            return ZDRAgentActivityAttributes.ContentState(
                phase: .waitingApproval,
                targetLabel: "Hosted agent",
                statusVerb: ZDRLiveActivityPhase.waitingApproval.defaultStatusVerb,
                startedAt: startedAt,
                completedAt: nil,
                route: .hostedAgent,
                activeTaskCount: activeTaskCount
            )
        }

        if input.hasGeneratingImage {
            return ZDRAgentActivityAttributes.ContentState(
                phase: .generatingImage,
                targetLabel: "ZDR Cloud",
                statusVerb: ZDRLiveActivityPhase.generatingImage.defaultStatusVerb,
                startedAt: startedAt,
                completedAt: nil,
                route: .session,
                activeTaskCount: activeTaskCount
            )
        }

        let indicatesToolVerb = ZDRAgentActivityAttributes.ContentState.isToolExecutionStatusVerb(
            input.activeStatusVerb
        )
        if input.isGenerating && (input.hasActiveToolCalls || indicatesToolVerb) {
            let candidateVerb: String?
            if let verb = input.activeStatusVerb,
               verb.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "thinking" {
                candidateVerb = nil
            } else {
                candidateVerb = input.activeStatusVerb
            }
            return ZDRAgentActivityAttributes.ContentState(
                phase: .runningTools,
                targetLabel: input.activeTargetCategory.targetLabel,
                statusVerb: candidateVerb,
                startedAt: startedAt,
                completedAt: nil,
                route: .session,
                activeTaskCount: activeTaskCount
            )
        }

        if input.isGenerating && input.hasLiveStreamingText {
            return ZDRAgentActivityAttributes.ContentState(
                phase: .streaming,
                targetLabel: input.activeTargetCategory.targetLabel,
                statusVerb: ZDRLiveActivityPhase.streaming.defaultStatusVerb,
                startedAt: startedAt,
                completedAt: nil,
                route: .session,
                activeTaskCount: activeTaskCount
            )
        }

        if input.isGenerating {
            return ZDRAgentActivityAttributes.ContentState(
                phase: .thinking,
                targetLabel: input.activeTargetCategory.targetLabel,
                statusVerb: input.activeStatusVerb,
                startedAt: startedAt,
                completedAt: nil,
                route: .session,
                activeTaskCount: activeTaskCount
            )
        }

        return ZDRAgentActivityAttributes.ContentState(
            phase: .agentWorking,
            targetLabel: "Hosted agent",
            statusVerb: input.isHostedAgentProvisioning
                ? "Starting agent"
                : ZDRLiveActivityPhase.agentWorking.defaultStatusVerb,
            startedAt: startedAt,
            completedAt: nil,
            route: .hostedAgent,
            activeTaskCount: activeTaskCount
        )
    }
}

// MARK: - Dismissal Policy & ActivityKit Driver

public enum ZDRLiveActivityDismissalPolicy: Sendable, Equatable {
    case immediate
    case after(Date)
    case defaultPolicy

    #if canImport(ActivityKit)
    internal var activityKitPolicy: ActivityUIDismissalPolicy {
        switch self {
        case .immediate:
            return .immediate
        case .after(let date):
            return .after(date)
        case .defaultPolicy:
            return .default
        }
    }
    #endif
}

// MARK: - Live Activity Presentation Spec

/// Semantic accent palette category shared across Lock Screen, StandBy, and Dynamic Island surfaces.
public enum ZDRLiveActivityAccentTone: String, Sendable, Equatable, CaseIterable {
    case violet
    case emerald
    case amber
}

/// Pure, privacy-safe layout and semantic styling helpers shared by the Live Activity widget extension
/// and unit tests. Contains zero user content and zero PII.
public enum ZDRLiveActivityPresentationSpec: Sendable {
    public static let compactTimerMaxWidth: Double = 46
    public static let expandedTimerMaxWidth: Double = 58
    public static let lockScreenTimerMaxWidth: Double = 68

    public static func showsLiveTimer(for phase: ZDRLiveActivityPhase) -> Bool {
        phase.isActiveWork && phase != .waitingApproval
    }

    public static func expandedTrailingLabel(for phase: ZDRLiveActivityPhase) -> String {
        switch phase {
        case .waitingApproval:
            return "Review"
        case .completed:
            return "Done"
        case .failed:
            return "Alert"
        case .thinking, .runningTools, .streaming, .generatingImage, .agentWorking:
            return phase.defaultStatusVerb
        }
    }

    public static func accentTone(for phase: ZDRLiveActivityPhase) -> ZDRLiveActivityAccentTone {
        switch phase {
        case .completed:
            return .emerald
        case .waitingApproval, .failed:
            return .amber
        case .thinking, .runningTools, .streaming, .generatingImage, .agentWorking:
            return .violet
        }
    }

    public static func railFillFraction(for phase: ZDRLiveActivityPhase) -> Double {
        switch phase {
        case .thinking:
            return 0.34
        case .runningTools:
            return 0.56
        case .agentWorking:
            return 0.58
        case .generatingImage:
            return 0.64
        case .streaming:
            return 0.78
        case .waitingApproval:
            return 0.72
        case .completed, .failed:
            return 1.0
        }
    }

    public static func extraTaskBadgeText(activeTaskCount: Int, suffix: String = "") -> String? {
        guard activeTaskCount > 1 else { return nil }
        return "+\(activeTaskCount - 1)\(suffix)"
    }
}

public protocol ZDRLiveActivityDriver: Sendable {
    var areActivitiesEnabled: Bool { get }
    var hasAnyActiveActivities: Bool { get }
    func isActivityActive(id: String) -> Bool
    func start(
        attributes: ZDRAgentActivityAttributes,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> String
    func update(
        activityID: String,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) async
    func end(
        activityID: String?,
        finalState: ZDRAgentActivityAttributes.ContentState?,
        dismissal: ZDRLiveActivityDismissalPolicy
    ) async
}

public extension ZDRLiveActivityDriver {
    var hasAnyActiveActivities: Bool { false }
    func isActivityActive(id: String) -> Bool { true }
}

/// System ActivityKit bridge using strictly local updates (`pushType: nil` — zero remote push tokens).
public struct SystemZDRLiveActivityDriver: ZDRLiveActivityDriver {
    public init() {}

    public var areActivitiesEnabled: Bool {
        #if canImport(ActivityKit)
        ActivityAuthorizationInfo().areActivitiesEnabled
        #else
        false
        #endif
    }

    public var hasAnyActiveActivities: Bool {
        #if canImport(ActivityKit)
        Activity<ZDRAgentActivityAttributes>.activities.contains { $0.activityState != .dismissed }
        #else
        false
        #endif
    }

    public func isActivityActive(id: String) -> Bool {
        #if canImport(ActivityKit)
        Activity<ZDRAgentActivityAttributes>.activities.contains {
            $0.id == id && ($0.activityState == .active || $0.activityState == .stale)
        }
        #else
        false
        #endif
    }

    public func start(
        attributes: ZDRAgentActivityAttributes,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> String {
        #if canImport(ActivityKit)
        let content = ActivityContent(state: state, staleDate: staleDate)
        let activity = try Activity<ZDRAgentActivityAttributes>.request(
            attributes: attributes,
            content: content,
            pushType: nil
        )
        return activity.id
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }

    public func update(
        activityID: String,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) async {
        #if canImport(ActivityKit)
        let content = ActivityContent(state: state, staleDate: staleDate)
        for activity in Activity<ZDRAgentActivityAttributes>.activities
        where activity.id == activityID && (activity.activityState == .active || activity.activityState == .stale) {
            await activity.update(content)
        }
        #endif
    }

    public func end(
        activityID: String?,
        finalState: ZDRAgentActivityAttributes.ContentState?,
        dismissal: ZDRLiveActivityDismissalPolicy
    ) async {
        #if canImport(ActivityKit)
        let finalContent = finalState.map { ActivityContent(state: $0, staleDate: nil) }
        let policy = dismissal.activityKitPolicy
        for activity in Activity<ZDRAgentActivityAttributes>.activities where activityID == nil || activity.id == activityID {
            await activity.end(finalContent, dismissalPolicy: policy)
        }
        #endif
    }
}

// MARK: - Live Activity Lifecycle Controller

/// Coordinates zero-permanence Live Activity lifecycle transitions in compliance with iOS ActivityKit rules.
///
/// Why foreground-started while active work runs:
/// - iOS ActivityKit rejects `Activity.request(...)` called after entering `.background` with
///   `ActivityAuthorizationError.visibility`. Starting the activity in the foreground the moment
///   work or an approval becomes active ensures Dynamic Island and Lock Screen render immediately
///   when the user switches apps or locks the device (while iOS hides the Dynamic Island pill
///   whenever ZDR.sh itself is frontmost).
///
/// Zero-permanence guarantees:
/// - Never starts a Live Activity while idle.
/// - Immediately ends the Live Activity when work finishes in the foreground, on idle foreground
///   return, on user opt-out, or on Burn All.
/// - Respects Lock Screen swipe-dismissal for the remainder of the current work cycle.
/// - Deduplicates identical state updates to stay well within ActivityKit update budgets.
@MainActor
public final class ZDRLiveActivityController {
    private let driver: any ZDRLiveActivityDriver
    private let nowProvider: @Sendable () -> Date
    private let completionDisplaySeconds: TimeInterval
    private let staleIntervalSeconds: TimeInterval

    private var pendingDisableTask: Task<Void, Never>?
    private var dismissedByUserForCurrentWork = false

    public var isEnabled: Bool {
        didSet {
            guard !isEnabled else { return }
            let hadActive = activeActivityID != nil
            dismissedByUserForCurrentWork = false
            clearLocalState()
            if hadActive || oldValue {
                let previousTask = pendingDisableTask
                let currentDriver = driver
                pendingDisableTask = Task {
                    await previousTask?.value
                    await currentDriver.end(activityID: nil, finalState: nil, dismissal: .immediate)
                }
            }
        }
    }

    public private(set) var activeActivityID: String?
    public private(set) var lastPublishedState: ZDRAgentActivityAttributes.ContentState?
    public private(set) var activeWorkStartedAt: Date?
    public private(set) var lastStartErrorDescription: String?
    public var onStartFailed: (@Sendable (String) -> Void)?

    public init(
        driver: any ZDRLiveActivityDriver = SystemZDRLiveActivityDriver(),
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        completionDisplaySeconds: TimeInterval = 4.0,
        staleIntervalSeconds: TimeInterval = 900.0,
        isEnabled: Bool = true,
        onStartFailed: (@Sendable (String) -> Void)? = nil
    ) {
        self.driver = driver
        self.nowProvider = nowProvider
        self.completionDisplaySeconds = max(0, completionDisplaySeconds)
        self.staleIntervalSeconds = max(30, staleIntervalSeconds)
        self.isEnabled = isEnabled
        self.onStartFailed = onStartFailed
    }

    /// Synchronizes Live Activity state while the app is in the foreground (`.active`).
    ///
    /// - When `activeState` is non-nil, starts or updates the Activity while foreground so
    ///   `Activity.request` succeeds on real iOS hardware and Simulator.
    /// - When `activeState` is `nil` (idle or finished in foreground), ends any active or
    ///   orphaned Activity immediately so no idle Live Activity ever lingers.
    public func handleForegroundSync(activeState: ZDRAgentActivityAttributes.ContentState?) async {
        await flushPendingDisableCleanup()
        guard isEnabled else {
            dismissedByUserForCurrentWork = false
            let needsEnd = activeActivityID != nil || driver.hasAnyActiveActivities
            clearLocalState()
            if needsEnd {
                await driver.end(activityID: nil, finalState: nil, dismissal: .immediate)
            }
            return
        }

        guard let activeState else {
            dismissedByUserForCurrentWork = false
            let needsEnd = activeActivityID != nil || driver.hasAnyActiveActivities
            clearLocalState()
            if needsEnd {
                await driver.end(activityID: nil, finalState: nil, dismissal: .immediate)
            }
            return
        }

        if let existingID = activeActivityID, !driver.isActivityActive(id: existingID) {
            dismissedByUserForCurrentWork = true
            clearLocalState()
            return
        }

        guard !dismissedByUserForCurrentWork else {
            return
        }

        await startOrUpdateActivity(with: activeState)
    }

    public func handleEnterBackground(activeState: ZDRAgentActivityAttributes.ContentState?) async {
        await flushPendingDisableCleanup()
        guard isEnabled, let activeState else {
            dismissedByUserForCurrentWork = false
            clearLocalState()
            await driver.end(activityID: nil, finalState: nil, dismissal: .immediate)
            return
        }

        if let existingID = activeActivityID, !driver.isActivityActive(id: existingID) {
            dismissedByUserForCurrentWork = true
            clearLocalState()
            return
        }

        guard !dismissedByUserForCurrentWork else {
            return
        }

        await startOrUpdateActivity(with: activeState)
    }

    public func handleBackgroundUpdate(
        activeState: ZDRAgentActivityAttributes.ContentState?,
        terminalPhase: ZDRLiveActivityPhase? = nil
    ) async {
        await flushPendingDisableCleanup()
        guard isEnabled else {
            dismissedByUserForCurrentWork = false
            clearLocalState()
            await driver.end(activityID: nil, finalState: nil, dismissal: .immediate)
            return
        }

        if let activeState {
            if let existingID = activeActivityID, !driver.isActivityActive(id: existingID) {
                dismissedByUserForCurrentWork = true
                clearLocalState()
                return
            }
            guard !dismissedByUserForCurrentWork else {
                return
            }
            await startOrUpdateActivity(with: activeState)
            return
        }

        dismissedByUserForCurrentWork = false
        guard let activityID = activeActivityID else {
            clearLocalState()
            return
        }

        let previous = lastPublishedState
        clearLocalState()

        if let terminalPhase, terminalPhase.isTerminal, let previous {
            let now = nowProvider()
            let terminalState = ZDRAgentActivityAttributes.ContentState(
                phase: terminalPhase,
                targetLabel: previous.targetLabel,
                statusVerb: terminalPhase == .completed ? "Ready" : "Needs attention",
                startedAt: previous.startedAt,
                completedAt: now,
                route: previous.route,
                activeTaskCount: 1
            )
            await driver.end(
                activityID: activityID,
                finalState: terminalState,
                dismissal: .after(now.addingTimeInterval(completionDisplaySeconds))
            )
        } else {
            await driver.end(
                activityID: activityID,
                finalState: nil,
                dismissal: .immediate
            )
        }
    }

    /// Reconciles Live Activity state when returning to the foreground.
    ///
    /// - When work is still active (`activeState != nil`), keeps or starts the foreground Activity
    ///   so re-backgrounding shows Dynamic Island seamlessly.
    /// - When idle (`activeState == nil`), immediately dismisses any `"Ready"`, `"Needs attention"`,
    ///   or orphaned Activity.
    public func handleEnterForeground(activeState: ZDRAgentActivityAttributes.ContentState?) async {
        await flushPendingDisableCleanup()
        guard isEnabled, let activeState else {
            dismissedByUserForCurrentWork = false
            clearLocalState()
            await driver.end(activityID: nil, finalState: nil, dismissal: .immediate)
            return
        }
        await handleForegroundSync(activeState: activeState)
    }

    public func handleEnterForeground() async {
        await flushPendingDisableCleanup()
        dismissedByUserForCurrentWork = false
        clearLocalState()
        await driver.end(activityID: nil, finalState: nil, dismissal: .immediate)
    }

    public func endAllImmediatelyForBurn() async {
        await flushPendingDisableCleanup()
        dismissedByUserForCurrentWork = false
        lastStartErrorDescription = nil
        clearLocalState()
        await driver.end(activityID: nil, finalState: nil, dismissal: .immediate)
    }

    internal func flushPendingDisableCleanup() async {
        if let task = pendingDisableTask {
            pendingDisableTask = nil
            await task.value
        }
    }

    private func clearLocalState() {
        activeActivityID = nil
        lastPublishedState = nil
        activeWorkStartedAt = nil
    }

    private func startOrUpdateActivity(with state: ZDRAgentActivityAttributes.ContentState) async {
        let now = nowProvider()
        let existingWorkStartedAt = activeWorkStartedAt
        let workStartedAt = existingWorkStartedAt ?? now

        let normalizedState = ZDRAgentActivityAttributes.ContentState(
            phase: state.phase,
            targetLabel: state.targetLabel,
            statusVerb: state.statusVerb,
            startedAt: workStartedAt,
            completedAt: state.completedAt,
            route: state.route,
            activeTaskCount: state.activeTaskCount
        )

        if let existingID = activeActivityID {
            guard lastPublishedState != normalizedState else {
                return
            }
            guard driver.areActivitiesEnabled else {
                clearLocalState()
                return
            }
            activeWorkStartedAt = workStartedAt
            let staleDate = now.addingTimeInterval(staleIntervalSeconds)
            await driver.update(activityID: existingID, state: normalizedState, staleDate: staleDate)
            if activeActivityID == existingID {
                lastPublishedState = normalizedState
            }
            return
        }

        guard driver.areActivitiesEnabled else {
            clearLocalState()
            return
        }

        activeWorkStartedAt = workStartedAt
        let staleDate = now.addingTimeInterval(staleIntervalSeconds)

        if driver.hasAnyActiveActivities {
            await driver.end(activityID: nil, finalState: nil, dismissal: .immediate)
        }

        let attributes = ZDRAgentActivityAttributes()
        do {
            let newID = try driver.start(
                attributes: attributes,
                state: normalizedState,
                staleDate: staleDate
            )
            lastStartErrorDescription = nil
            activeActivityID = newID
            lastPublishedState = normalizedState
        } catch {
            let description = String(describing: error)
            lastStartErrorDescription = description
            clearLocalState()
            onStartFailed?(description)
        }
    }
}
