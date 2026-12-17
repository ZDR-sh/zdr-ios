import Foundation
import Network
import os
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif
@testable import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Test Doubles

private final class B19Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ date: Date = Date(timeIntervalSince1970: 1_760_000_000)) {
        self.current = date
    }

    func now() -> Date { lock.withLock { current } }
    func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

private enum B19LiveActivityError: LocalizedError, Equatable {
    case visibilityDenied

    var errorDescription: String? { "Activity cannot start in background." }
}

private final class B19MockLiveActivityDriver: ZDRLiveActivityDriver, @unchecked Sendable {
    struct StartRecord: Sendable {
        let id: String
        let state: ZDRAgentActivityAttributes.ContentState
    }

    struct UpdateRecord: Sendable {
        let activityID: String
        let state: ZDRAgentActivityAttributes.ContentState
    }

    struct EndRecord: Sendable {
        let activityID: String?
        let finalState: ZDRAgentActivityAttributes.ContentState?
        let dismissal: ZDRLiveActivityDismissalPolicy
    }

    private let lock = NSLock()
    private var enabled: Bool
    private var activeIDs: Set<String>
    private var startError: Error?
    private var nextSeq = 1
    private var _starts: [StartRecord] = []
    private var _updates: [UpdateRecord] = []
    private var _ends: [EndRecord] = []

    init(
        areActivitiesEnabled: Bool = true,
        orphanedIDs: [String] = [],
        startError: Error? = nil
    ) {
        self.enabled = areActivitiesEnabled
        self.activeIDs = Set(orphanedIDs)
        self.startError = startError
    }

    var areActivitiesEnabled: Bool { lock.withLock { enabled } }
    var hasAnyActiveActivities: Bool { lock.withLock { !activeIDs.isEmpty } }

    func isActivityActive(id: String) -> Bool {
        lock.withLock { activeIDs.contains(id) }
    }

    func simulateUserSwipeDismissal(id: String) {
        lock.withLock { _ = activeIDs.remove(id) }
    }

    func setStartError(_ error: Error?) {
        lock.withLock { startError = error }
    }

    func setEnabled(_ flag: Bool) {
        lock.withLock { enabled = flag }
    }

    var starts: [StartRecord] { lock.withLock { _starts } }
    var updates: [UpdateRecord] { lock.withLock { _updates } }
    var ends: [EndRecord] { lock.withLock { _ends } }

    func start(
        attributes: ZDRAgentActivityAttributes,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> String {
        try lock.withLock {
            if let startError {
                throw startError
            }
            let id = "b19-la-\(nextSeq)"
            nextSeq += 1
            activeIDs.insert(id)
            _starts.append(StartRecord(id: id, state: state))
            return id
        }
    }

    func update(
        activityID: String,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) async {
        lock.withLock {
            _updates.append(UpdateRecord(activityID: activityID, state: state))
        }
    }

    func end(
        activityID: String?,
        finalState: ZDRAgentActivityAttributes.ContentState?,
        dismissal: ZDRLiveActivityDismissalPolicy
    ) async {
        lock.withLock {
            if let activityID {
                activeIDs.remove(activityID)
            } else {
                activeIDs.removeAll()
            }
            _ends.append(EndRecord(activityID: activityID, finalState: finalState, dismissal: dismissal))
        }
    }
}

private final class B19URLProtocol: URLProtocol, @unchecked Sendable {
    enum Mode: Sendable {
        case single(HTTPURLResponse, Data)
        case chunked(HTTPURLResponse, [Data])
        case nonHTTP(URLResponse, Data)
    }

    typealias Handler = @Sendable (URLRequest) throws -> Mode

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]

    static func register(id: String, handler: @escaping Handler) {
        lock.withLock { handlers[id] = handler }
    }

    static func unregister(id: String) {
        lock.withLock { _ = handlers.removeValue(forKey: id) }
    }

    static func makeSession(handlerID: String) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [B19URLProtocol.self]
        cfg.httpAdditionalHeaders = ["X-B19-Mock": handlerID]
        return URLSession(configuration: cfg, delegate: ZDRRedirectBlockingDelegate(), delegateQueue: nil)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-B19-Mock") != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-B19-Mock") ?? ""
        let handler = Self.lock.withLock { Self.handlers[id] }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            switch try handler(request) {
            case .single(let resp, let data):
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
                client?.urlProtocolDidFinishLoading(self)
            case .chunked(let resp, let chunks):
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                for chunk in chunks where !chunk.isEmpty {
                    client?.urlProtocol(self, didLoad: chunk)
                }
                client?.urlProtocolDidFinishLoading(self)
            case .nonHTTP(let resp, let data):
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
                client?.urlProtocolDidFinishLoading(self)
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class B19InMemoryKeychain: KeychainStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: [String: Data]] = [:]

    func save(_ data: Data, service: String, account: String) throws {
        lock.withLock { storage[service, default: [:]][account] = data }
    }

    func load(service: String, account: String) throws -> Data? {
        lock.withLock { storage[service]?[account] }
    }

    func delete(service: String, account: String) throws {
        lock.withLock { _ = storage[service]?.removeValue(forKey: account) }
    }

    func listAccounts(service: String) throws -> [String] {
        lock.withLock { Array(storage[service]?.keys ?? Dictionary<String, Data>().keys) }
    }

    func deleteAll(service: String) throws {
        lock.withLock { _ = storage.removeValue(forKey: service) }
    }
}

private final class B19FakeCancelableTask: SpeechTaskCancelable, @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelCount = 0

    var cancelCount: Int { lock.withLock { _cancelCount } }

    func cancel() {
        lock.withLock { _cancelCount += 1 }
    }
}

private let b19DefaultProduct = HostedAgentProduct(
    feeEUR: "0.00",
    period: "month",
    model: "zdr-auto"
)

private final class B19MockHostedTransport: HostedAgentTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var homeResponses: [Result<HostedAgentHome, Error>] = []
    private var messagesResponses: [Result<HostedAgentMessagePage, Error>] = []
    private var createAgentResponse: Result<HostedAgentHome, Error>?
    private var turnEvents: [HostedAgentTurnEvent] = []
    private var turnError: Error?

    func enqueueHomes(_ list: [Result<HostedAgentHome, Error>]) {
        lock.withLock { homeResponses = list }
    }

    func enqueueMessages(_ list: [Result<HostedAgentMessagePage, Error>]) {
        lock.withLock { messagesResponses = list }
    }

    func setCreateAgentResult(_ result: Result<HostedAgentHome, Error>) {
        lock.withLock { createAgentResponse = result }
    }

    func setTurnStream(events: [HostedAgentTurnEvent], error: Error? = nil) {
        lock.withLock {
            turnEvents = events
            turnError = error
        }
    }

    func fetchHome() async throws -> HostedAgentHome {
        let next = lock.withLock { () -> Result<HostedAgentHome, Error>? in
            homeResponses.isEmpty ? nil : homeResponses.removeFirst()
        }
        guard let next else {
            return HostedAgentHome(agent: nil, product: b19DefaultProduct, kinds: [], defaultKind: "hermes")
        }
        return try next.get()
    }

    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome {
        if let res = lock.withLock({ createAgentResponse }) {
            return try res.get()
        }
        throw HostedAgentError(kind: .offline, detail: "not configured")
    }

    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        HostedAgentConversation(conversationID: "conv-1")
    }

    func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        HostedAgentRunList(runs: [])
    }

    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { [] }

    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        let next = lock.withLock { () -> Result<HostedAgentMessagePage, Error>? in
            messagesResponses.isEmpty ? nil : messagesResponses.removeFirst()
        }
        if let next { return try next.get() }
        return HostedAgentMessagePage(messages: [], hasMore: false)
    }

    func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval {
        HostedAgentApproval(
            id: approvalID,
            runID: "run-1",
            callID: "call-1",
            tool: "run_command",
            effect: "local",
            summary: "echo ok",
            command: "echo ok",
            target: "",
            state: decision == .allow ? .approved : .denied,
            expiresAt: nil
        )
    }

    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState {
        paused ? .paused : .ready
    }

    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome {
        try await fetchHome()
    }

    func deleteAgent(agentID: String) async throws {}

    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        let (events, err) = lock.withLock { (turnEvents, turnError) }
        let stream = AsyncThrowingStream<HostedAgentTurnEvent, Error> { continuation in
            for ev in events {
                continuation.yield(ev)
            }
            if let err {
                continuation.finish(throwing: err)
            } else {
                continuation.finish()
            }
        }
        return HostedAgentTurnStream(events: stream, cancellation: {})
    }
}

// MARK: - Helpers

private func b19HTTPResponse(
    url: URL,
    status: Int = 200,
    headers: [String: String] = [:]
) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
}

private func b19ZDRHeaders(extra: [String: String] = [:]) -> [String: String] {
    var h: [String: String] = [
        "Content-Type": "text/event-stream",
        "Cache-Control": "no-store",
        "X-Token-Retention": "zero",
        "X-ZDR-Verified": "true",
        "X-ZDR-Provider": "anthropic",
        "X-ZDR-Request-ID": "req-b19"
    ]
    for (k, v) in extra { h[k] = v }
    return h
}

#if canImport(UIKit)
@MainActor
private func renderViewInTestWindow<V: View>(
    _ view: V,
    size: CGSize = CGSize(width: 380, height: 180),
    colorScheme: ColorScheme = .dark
) {
    let bounds = CGRect(origin: .zero, size: size)
    let window: UIWindow
    if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
        let win = UIWindow(windowScene: scene)
        win.frame = bounds
        window = win
    } else {
        let windowClass: UIView.Type = UIWindow.self
        guard let win = windowClass.init(frame: bounds) as? UIWindow else { return }
        window = win
    }
    let host = UIHostingController(rootView: view.environment(\.colorScheme, colorScheme))
    host.view.frame = bounds
    window.rootViewController = host
    window.makeKeyAndVisible()
    host.view.setNeedsLayout()
    host.view.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.015))
    window.isHidden = true
    window.rootViewController = nil
}
#endif

// MARK: - Test Suite

@Suite("Build 19 Live Activity & Deep Protocol Coverage")
struct Build19LiveActivityAndProtocolCoverageTests {

    // MARK: 1. Live Activity Views, Presentation Spec, Controller & Coordinator Integration

    @Test("Live Activity views render all 8 phases with single and multiple tasks, and presentation spec matches")
    @MainActor
    func liveActivityViewsAndPresentationSpec() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        for phase in ZDRLiveActivityPhase.allCases {
            let showsTimer = ZDRLiveActivityPresentationSpec.showsLiveTimer(for: phase)
            #expect(showsTimer == (phase.isActiveWork && phase != .waitingApproval))

            let trailing = ZDRLiveActivityPresentationSpec.expandedTrailingLabel(for: phase)
            #expect(!trailing.isEmpty)

            let tone = ZDRLiveActivityPresentationSpec.accentTone(for: phase)
            let fraction = ZDRLiveActivityPresentationSpec.railFillFraction(for: phase)
            #expect(fraction > 0 && fraction <= 1.0)
            _ = ZDRLiveActivityPalette.accentColor(for: phase)
            _ = ZDRLiveActivityPalette.railColor(for: phase)
            if phase == .completed { #expect(tone == .emerald) }
            if phase == .waitingApproval || phase == .failed { #expect(tone == .amber) }

            let singleState = ZDRAgentActivityAttributes.ContentState(
                phase: phase,
                targetLabel: "Cloud Sandbox",
                statusVerb: phase.defaultStatusVerb,
                startedAt: now,
                completedAt: phase.isTerminal ? now.addingTimeInterval(5) : nil,
                route: .session,
                activeTaskCount: 1
            )
            let multiState = ZDRAgentActivityAttributes.ContentState(
                phase: phase,
                targetLabel: "Hosted Agent",
                statusVerb: phase.defaultStatusVerb,
                startedAt: now,
                completedAt: nil,
                route: .hostedAgent,
                activeTaskCount: 3
            )

            #if canImport(UIKit)
            let composite = VStack(spacing: 8) {
                ZDRLiveActivityLockScreenBanner(state: singleState)
                ZDRLiveActivityLockScreenBanner(state: multiState)
                HStack {
                    ZDRLiveActivityExpandedLeading(state: singleState)
                    ZDRLiveActivityExpandedTrailing(state: singleState)
                }
                ZDRLiveActivityExpandedBottom(state: multiState)
                HStack {
                    ZDRLiveActivityCompactLeading(state: singleState)
                    ZDRLiveActivityCompactTrailing(state: singleState)
                    ZDRLiveActivityMinimal(state: singleState)
                }
            }
            .background(ZDRLiveActivityPalette.obsidianBackground)
            renderViewInTestWindow(composite, size: CGSize(width: 393, height: 420), colorScheme: .dark)
            #endif
        }

        #expect(ZDRLiveActivityPresentationSpec.extraTaskBadgeText(activeTaskCount: 0) == nil)
        #expect(ZDRLiveActivityPresentationSpec.extraTaskBadgeText(activeTaskCount: 1) == nil)
        #expect(ZDRLiveActivityPresentationSpec.extraTaskBadgeText(activeTaskCount: 2) == "+1")
        #expect(ZDRLiveActivityPresentationSpec.extraTaskBadgeText(activeTaskCount: 4, suffix: " more") == "+3 more")
    }

    @Test("Live Activity controller foreground-sync, orphan sweep, swipe dismissal, start error, and coordinator failure signal")
    @MainActor
    func liveActivityControllerForegroundLifecycleAndFailureSignal() async {
        let clock = B19Clock()
        let driver = B19MockLiveActivityDriver(areActivitiesEnabled: true, orphanedIDs: ["stale-orphan-1"])
        let ctrl = ZDRLiveActivityController(
            driver: driver,
            nowProvider: { clock.now() },
            completionDisplaySeconds: 4.0,
            staleIntervalSeconds: 600.0,
            isEnabled: true
        )

        // 1. Cold idle foreground sync sweeps orphaned OS activity immediately.
        await ctrl.handleForegroundSync(activeState: nil)
        #expect(driver.ends.count == 1)
        #expect(!driver.hasAnyActiveActivities)
        #expect(ctrl.activeActivityID == nil)

        // 2. Starting while another stale orphan exists sweeps before starting fresh activity.
        let orphanDriver = B19MockLiveActivityDriver(areActivitiesEnabled: true, orphanedIDs: ["stale-orphan-2"])
        let ctrl2 = ZDRLiveActivityController(driver: orphanDriver, nowProvider: { clock.now() })
        let thinkingState = ZDRAgentActivityAttributes.ContentState(
            phase: .thinking,
            targetLabel: "Cloud",
            statusVerb: "Thinking",
            startedAt: clock.now(),
            route: .session,
            activeTaskCount: 1
        )
        await ctrl2.handleForegroundSync(activeState: thinkingState)
        #expect(orphanDriver.ends.count == 1)
        #expect(orphanDriver.starts.count == 1)
        #expect(ctrl2.activeActivityID == "b19-la-1")
        #expect(ctrl2.lastStartErrorDescription == nil)

        // 3. Foreground return while STILL active keeps activity alive and updates phase.
        let toolsState = ZDRAgentActivityAttributes.ContentState(
            phase: .runningTools,
            targetLabel: "Cloud",
            statusVerb: "Running tools",
            startedAt: clock.now(),
            route: .session,
            activeTaskCount: 1
        )
        await ctrl2.handleEnterForeground(activeState: toolsState)
        #expect(ctrl2.activeActivityID == "b19-la-1")
        #expect(orphanDriver.updates.count == 1)

        // 4. User swipes away Live Activity on Lock Screen -> controller respects dismissal across foreground & background syncs until work ends.
        orphanDriver.simulateUserSwipeDismissal(id: "b19-la-1")
        await ctrl2.handleForegroundSync(activeState: toolsState)
        #expect(ctrl2.activeActivityID == nil)
        #expect(orphanDriver.starts.count == 1)

        await ctrl2.handleEnterBackground(activeState: toolsState)
        #expect(orphanDriver.starts.count == 1)

        await ctrl2.handleBackgroundUpdate(activeState: toolsState)
        #expect(orphanDriver.starts.count == 1)

        // 5. Work clears -> dismissal flag resets -> next work starts cleanly.
        await ctrl2.handleForegroundSync(activeState: nil)
        await ctrl2.handleForegroundSync(activeState: thinkingState)
        #expect(orphanDriver.starts.count == 2)
        #expect(ctrl2.activeActivityID == "b19-la-2")

        // 6. User swipes away during background transition -> detected in handleEnterBackground and handleBackgroundUpdate.
        orphanDriver.simulateUserSwipeDismissal(id: "b19-la-2")
        await ctrl2.handleEnterBackground(activeState: toolsState)
        #expect(ctrl2.activeActivityID == nil)

        await ctrl2.handleForegroundSync(activeState: nil)
        await ctrl2.handleForegroundSync(activeState: thinkingState)
        #expect(ctrl2.activeActivityID == "b19-la-3")
        orphanDriver.simulateUserSwipeDismissal(id: "b19-la-3")
        await ctrl2.handleBackgroundUpdate(activeState: toolsState)
        #expect(ctrl2.activeActivityID == nil)

        // 7. Disabled controller sweeps any active/orphaned activity on foreground sync and background update.
        let disabledDriver = B19MockLiveActivityDriver(areActivitiesEnabled: true, orphanedIDs: ["orphan-disabled"])
        let disabledCtrl = ZDRLiveActivityController(driver: disabledDriver, nowProvider: { clock.now() }, isEnabled: false)
        await disabledCtrl.handleForegroundSync(activeState: thinkingState)
        #expect(disabledDriver.ends.count == 1)
        await disabledCtrl.handleBackgroundUpdate(activeState: thinkingState)
        #expect(disabledDriver.ends.count == 2)

        // 8. Start error records lastStartErrorDescription and clears on burn.
        let errDriver = B19MockLiveActivityDriver(areActivitiesEnabled: true, startError: B19LiveActivityError.visibilityDenied)
        let errCtrl = ZDRLiveActivityController(driver: errDriver, nowProvider: { clock.now() })
        await errCtrl.handleForegroundSync(activeState: thinkingState)
        #expect(errCtrl.lastStartErrorDescription?.contains("visibilityDenied") == true)
        await errCtrl.endAllImmediatelyForBurn()
        #expect(errCtrl.lastStartErrorDescription == nil)

        // 9. Enter foreground with nil ends immediately.
        await ctrl2.handleForegroundSync(activeState: nil)
        await ctrl2.handleForegroundSync(activeState: thinkingState)
        await ctrl2.handleEnterForeground(activeState: nil)
        #expect(ctrl2.activeActivityID == nil)

        // 10. SystemZDRLiveActivityDriver safe read queries on simulator
        let sysDriver = SystemZDRLiveActivityDriver()
        _ = sysDriver.areActivitiesEnabled
        _ = sysDriver.hasAnyActiveActivities
        #expect(sysDriver.isActivityActive(id: "nonexistent-b19-id") == false)
        await sysDriver.end(activityID: "nonexistent-b19-id", finalState: nil, dismissal: .immediate)

        // 11. HarnessCoordinator.hasLiveActivityFailure & StreamingDraftStore.hasText
        let suiteName = "sh.zdr.b19.la.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let transport = try! ZDRCloudTransport(
            apiOrigin: URL(string: "http://127.0.0.1:18881")!,
            allowLoopbackForTesting: true
        )
        let coordinator = HarnessCoordinator(
            keychain: B19InMemoryKeychain(),
            userDefaults: defaults,
            cloudTransport: transport,
            allowLoopbackForTesting: true
        )
        #expect(!coordinator.hasLiveActivityFailure)
        #expect(!coordinator.streamingDraft.hasText)
        coordinator.streamingDraft.begin(messageID: "msg-b19")
        coordinator.streamingDraft.appendText("hello")
        #expect(coordinator.streamingDraft.hasText)
        coordinator.streamingDraft.reset()
        #expect(!coordinator.streamingDraft.hasText)

        coordinator.bannerError = CanvasBannerError(kind: .general, message: "Request timed out", retryable: true)
        #expect(coordinator.hasLiveActivityFailure)
        coordinator.bannerError = nil
        #expect(!coordinator.hasLiveActivityFailure)

        let failingHostedTransport = B19MockHostedTransport()
        failingHostedTransport.setCreateAgentResult(.failure(HostedAgentError(kind: .offline, detail: "Host unreachable")))
        let hostedStore = HostedAgentStore(transport: failingHostedTransport, notifier: NoOpHostedAgentNotifier())
        coordinator.hostedAgentStoreStorage = hostedStore
        await hostedStore.createAgent(name: "Test", purpose: "Check")
        #expect(coordinator.hasLiveActivityFailure)
        hostedStore.resetForBurn()
        #expect(!coordinator.hasLiveActivityFailure)
    }

    // MARK: 2. ZDRCloudTransport Edge Cases, Retries, Multi-Chunk File Reads, SSE & Mid-Stream Errors

    @Test("ZDRCloudTransport streaming retries, ZDR verification, multi-chunk file read, mid-stream error mapping, and SSE parsers")
    func cloudTransportDeepEdgeCases() async throws {
        // mapMidStreamError all branches
        #expect(ZDRCloudTransport.mapMidStreamError(.init(code: "zdr_unavailable", message: "no route")) == .zdrRouteUnavailable)
        #expect(ZDRCloudTransport.mapMidStreamError(.init(code: nil, message: "exceeded context window")) == .contextWindowExceeded)
        #expect(ZDRCloudTransport.mapMidStreamError(.init(code: "rate_limit", message: "rate limit hit")) == .rateLimited(retryAfterSeconds: 2))
        #expect(ZDRCloudTransport.mapMidStreamError(.init(code: nil, message: "insufficient balance")) == .insufficientBalance)
        #expect(ZDRCloudTransport.mapMidStreamError(.init(code: nil, message: "   ")) == .serverError(statusCode: 200))
        #expect(ZDRCloudTransport.mapMidStreamError(.init(code: "tool_err", message: "bad tool")) == .commandRejected(code: "tool_err", message: "bad tool"))

        // validateSandboxName
        #expect(try ZDRCloudTransport.validateSandboxName("dev-box_1") == "dev-box_1")
        #expect(throws: Error.self) { _ = try ZDRCloudTransport.validateSandboxName("../evil") }

        // ZDRSSEParser.SSEErrorDTO decoding (string code, int code, flush)
        var chatSSE = ZDRSSEParser()
        let errRes = ZDRSSEParser.parsePayloadDataDetailed(Data("{\"error\":{\"message\":\"context window full\",\"code\":400}}".utf8))
        #expect(errRes.error?.code == "400")
        let strErrRes = ZDRSSEParser.parsePayloadDataDetailed(Data("{\"error\":{\"message\":\"rate limited\",\"code\":\"rate_limit\"}}".utf8))
        #expect(strErrRes.error?.code == "rate_limit")
        _ = chatSSE.ingest(Data("data: {\"choices\":[{\"delta\":{\"content\":\"tail\"}}]}".utf8))
        let flushed = chatSSE.flush()
        #expect(!flushed.chunks.isEmpty)

        // ZDRSandboxEventsSSEParser with normal events + chunk split + oversized line discard
        var sandboxEvents = ZDRSandboxEventsSSEParser(maxLineBytes: 80)
        let ev1 = sandboxEvents.ingest(Data("id: 42\nevent: lifecycle\ndata: {\"id\":\"e1\",\"at\":\"2026-12-14T10:00:00Z\",\"type\":\"started\"}\n\n".utf8))
        #expect(ev1.count == 1)
        // Oversized line split across chunks (hits discardingOversizedLine branches!)
        let oversized = Data(repeating: 0x61, count: 100)
        _ = sandboxEvents.ingest(oversized) // enters discardingOversizedLine
        _ = sandboxEvents.ingest(Data("still-no-newline".utf8)) // stays discarding
        let evAfterOversized = sandboxEvents.ingest(Data("end\ndata: {\"id\":\"e2\",\"at\":\"2026-12-14T10:00:01Z\",\"type\":\"stopped\"}\n".utf8))
        #expect(evAfterOversized.count == 1)
        // Single-chunk line exceeding maxLineBytes with newline
        _ = sandboxEvents.ingest(Data((String(repeating: "x", count: 100) + "\n").utf8))

        // ZDRSandboxExecSSEParser normal events + oversized line discard + flush
        var execSSE = ZDRSandboxExecSSEParser(maxLineBytes: 80)
        let ex1 = execSSE.ingest(Data("event: stdout\ndata: {\"data\":\"hi\"}\n\nevent: stderr\ndata: {\"data\":\"warn\"}\n\nevent: exit\ndata: {\"exit_code\":0}\n\nevent: error\ndata: {\"error\":\"boom\"}\n\n".utf8))
        #expect(ex1.count == 4)
        _ = execSSE.ingest(Data(repeating: 0x61, count: 100))
        _ = execSSE.ingest(Data("tail".utf8))
        _ = execSSE.flush()
        _ = execSSE.ingest(Data((String(repeating: "y", count: 100) + "\n").utf8))

        // Streaming chat: transient network failure -> retryable 502 with large body -> success with ZDR headers
        let mockID = "b19-stream-\(UUID().uuidString)"
        let attemptCounter = OSAllocatedUnfairLock(initialState: 0)
        let modelsStep = OSAllocatedUnfairLock(initialState: 0)
        B19URLProtocol.register(id: mockID) { req in
            let url = req.url!
            let path = url.path
            if path.hasSuffix("/v1/chat/completions") {
                let n = attemptCounter.withLock { c -> Int in c += 1; return c }
                if n == 1 {
                    throw URLError(.networkConnectionLost)
                }
                if n == 2 {
                    let bigErr = Data(repeating: 0x65, count: 12_000)
                    return .chunked(b19HTTPResponse(url: url, status: 502, headers: ["Retry-After": "0"]), [bigErr])
                }
                if n == 3 {
                    let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\ndata: [DONE]\n\n"
                    return .chunked(b19HTTPResponse(url: url, status: 200, headers: b19ZDRHeaders()), [Data(sse.utf8)])
                }
                if n == 4 {
                    // x-should-retry: false -> fails immediately without retry
                    return .single(b19HTTPResponse(url: url, status: 502, headers: ["x-should-retry": "false"]), Data("{\"error\":\"no retry\"}".utf8))
                }
                // Missing X-Token-Retention header -> fails closed with zdrRetentionUnverified
                return .chunked(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "text/event-stream"]), [Data("data: [DONE]\n\n".utf8)])
            }
            if path.contains("/files") {
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let filePath = query.first(where: { $0.name == "path" })?.value ?? ""
                let offset = Int(query.first(where: { $0.name == "offset" })?.value ?? "0") ?? 0
                if filePath.contains("bad-b64") {
                    let body = "{\"size\":10,\"encoding\":\"base64\",\"content\":\"!!!invalid-base64!!!\"}"
                    return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data(body.utf8))
                }
                if filePath.contains("huge") {
                    let huge = Data(repeating: 0x41, count: 4 * 1024 * 1024 + 16)
                    return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "text/plain"]), huge)
                }
                if filePath.contains("paged") {
                    if offset == 0 {
                        let body = "{\"size\":12,\"offset\":0,\"encoding\":\"utf8\",\"content\":\"hello \"}"
                        return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data(body.utf8))
                    } else {
                        let body = "{\"size\":12,\"offset\":6,\"encoding\":\"utf8\",\"content\":\"world!\"}"
                        return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data(body.utf8))
                    }
                }
                if filePath.contains("trunc") {
                    let big = String(repeating: "a", count: 1500)
                    let body = "{\"size\":3000,\"offset\":0,\"encoding\":\"utf8\",\"content\":\"\(big)\"}"
                    return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data(body.utf8))
                }
                return .nonHTTP(URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil), Data())
            }
            if path.hasSuffix("/v1/models") {
                let m = modelsStep.withLock { c -> Int in c += 1; return c }
                if m == 1 {
                    throw URLError(.timedOut)
                }
                let json = "{\"data\":[{\"id\":\"zdr-auto\",\"name\":\"ZDR Auto\"}]}"
                return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data(json.utf8))
            }
            if path.hasSuffix("/api/cli/device") {
                return .single(b19HTTPResponse(url: url, status: 404), Data())
            }
            if path.hasSuffix("/v1/cli/login") {
                let json = """
                {"device_code":"dc-fb","user_code":"FALL-BACK","verify_url":"http://127.0.0.1:18882/app/device","expires_in":120,"interval_s":2}
                """
                return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data(json.utf8))
            }
            return .single(b19HTTPResponse(url: url, status: 404), Data())
        }
        defer { B19URLProtocol.unregister(id: mockID) }

        let session = B19URLProtocol.makeSession(handlerID: mockID)
        let transport = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:18882")!,
            apiOrigin: URL(string: "http://127.0.0.1:18882")!,
            apiKey: "zdr_test_key_1234567890abcdef",
            projectSlug: "proj-b19",
            session: session,
            allowLoopbackForTesting: true
        )

        var receivedText = ""
        let req = CloudChatRequest(
            model: "zdr-auto",
            messages: [CloudChatMessage(role: .user, content: "hi")],
            fallbackModels: ["zdr-fast"]
        )
        for try await ev in transport.streamChatCompletion(req) {
            if case .chunk(.textDelta(_, let delta)) = ev {
                receivedText.append(delta)
            }
        }
        #expect(receivedText == "ok")
        #expect(attemptCounter.withLock { $0 } == 3)

        // x-should-retry: false
        await #expect(throws: Error.self) {
            for try await _ in transport.streamChatCompletion(req) {}
        }

        // Missing ZDR header -> zdrRetentionUnverified
        await #expect(throws: ZDRTransportError.zdrRetentionUnverified) {
            for try await _ in transport.streamChatCompletion(req) {}
        }

        // Multi-chunk file read with user param + truncation over maxBytes
        let paged = try await transport.readCloudSandboxFileResult(identifier: "box-1", path: "/workspace/paged.txt", maxBytes: 4096, user: "dev")
        #expect(paged.content == "hello world!")
        #expect(!paged.isBinary)

        let truncated = try await transport.readCloudSandboxFileResult(identifier: "box-1", path: "/workspace/trunc.txt", maxBytes: 1024)
        #expect(truncated.isTruncated)

        // Invalid base64 returns isBinary == true
        let badB64 = try await transport.readCloudSandboxFileResult(identifier: "box-1", path: "/workspace/bad-b64.bin")
        #expect(badB64.isBinary)

        // >4MB returns frameTooLarge
        await #expect(throws: ZDRTransportError.frameTooLarge) {
            _ = try await transport.readCloudSandboxFileResult(identifier: "box-1", path: "/workspace/huge.bin")
        }

        // Non-HTTP response -> protocolViolation
        await #expect(throws: ZDRTransportError.protocolViolation) {
            _ = try await transport.readCloudSandboxFileResult(identifier: "box-1", path: "/workspace/nonhttp.txt")
        }

        // fetchModels transient timeout falls back to builtin catalog -> then concurrent success + cache hit
        let fallbackModels = try await transport.fetchModels()
        #expect(!fallbackModels.isEmpty)
        async let m1 = transport.fetchModels()
        async let m2 = transport.fetchModels()
        let models = try await m1
        _ = try await m2
        #expect(models.count == 1)

        // startDeviceLogin 404 fallback -> /v1/cli/login
        let loginResp = try await transport.startDeviceLogin(clientName: "ZDR iOS")
        #expect(loginResp.deviceCode == "dc-fb")
    }

    // MARK: 3. HarnessCoordinator Cloud Sandbox Tools, Approvals, Flush & Device Login

    @Test("HarnessCoordinator cloud sandbox tool calls, stopped/suspended auto-resume, approval cancel, and device login")
    @MainActor
    func coordinatorCloudSandboxToolsAndDeviceLogin() async throws {
        let mockID = "b19-coord-\(UUID().uuidString)"
        let chatRound = OSAllocatedUnfairLock(initialState: 0)
        let pollStep = OSAllocatedUnfairLock(initialState: 0)

        B19URLProtocol.register(id: mockID) { req in
            let url = req.url!
            let path = url.path

            // Device login endpoints
            if path.hasSuffix("/api/cli/device") {
                let json = """
                {"device_code":"dev-code-1","user_code":"ABCD-1234","verification_uri":"http://127.0.0.1:18883/app/device","verification_uri_complete":"http://127.0.0.1:18883/app/device?code=ABCD-1234","expires_in":120,"interval":0}
                """
                return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data(json.utf8))
            }
            if path.contains("/api/cli/device/poll") || path.contains("/cli/login") {
                let step = pollStep.withLock { s -> Int in s += 1; return s }
                switch step {
                case 1:
                    return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data("{\"status\":\"slow_down\",\"interval\":1}".utf8))
                case 2:
                    return .single(b19HTTPResponse(url: url, status: 503), Data("{\"error\":\"temporary\"}".utf8))
                case 3:
                    return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data("{\"status\":\"denied\"}".utf8))
                case 4:
                    return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data("{\"status\":\"expired\"}".utf8))
                case 5:
                    return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data("{\"status\":\"key_limit_reached\"}".utf8))
                default:
                    return .single(b19HTTPResponse(url: url, status: 400), Data("{\"error\":\"invalid_grant\"}".utf8))
                }
            }

            // Sandbox start / resume
            if path.hasSuffix("/start") {
                let body = "{\"id\":\"sb-1\",\"name\":\"dev-box\",\"state\":\"running\",\"image\":\"ubuntu\",\"size\":\"small\"}"
                return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data(body.utf8))
            }
            if path.hasSuffix("/resume") {
                let body = "{\"id\":\"sb-2\",\"name\":\"sus-box\",\"state\":\"running\",\"image\":\"ubuntu\",\"size\":\"small\"}"
                return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data(body.utf8))
            }

            // Sandbox exec stream -> 404 fallback to /exec
            if path.hasSuffix("/exec/stream") {
                return .single(b19HTTPResponse(url: url, status: 404), Data("{\"error\":\"not_found\"}".utf8))
            }
            if path.hasSuffix("/exec") {
                let body = "{\"stdout\":\"ls output\",\"stderr\":\"minor warn\",\"exit_code\":0}"
                return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data(body.utf8))
            }

            // Sandbox read / write file
            if path.hasSuffix("/files") {
                if req.httpMethod == "PUT" || req.httpMethod == "POST" {
                    return .single(b19HTTPResponse(url: url, status: 200), Data("{}".utf8))
                }
                let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let fp = q.first(where: { $0.name == "path" })?.value ?? ""
                if fp.contains("binary") {
                    let body = "{\"size\":8,\"encoding\":\"base64\",\"content\":\"!!!bad!!!\"}"
                    return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data(body.utf8))
                }
                if fp.contains("missing") {
                    return .single(b19HTTPResponse(url: url, status: 404), Data("{\"error\":\"not_found\"}".utf8))
                }
                let body = "{\"size\":10,\"encoding\":\"utf8\",\"content\":\"line1\\nline2\"}"
                return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data(body.utf8))
            }

            // Web search & browse
            if path.contains("/tools/search") {
                let body = "{\"results\":[{\"title\":\"ZDR Docs\",\"url\":\"https://zdr.sh\",\"snippet\":\"Zero retention\"}]}"
                return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data(body.utf8))
            }
            if path.contains("/tools/browse") {
                let body = "{\"url\":\"https://zdr.sh\",\"title\":\"\",\"content\":\"Body text\",\"truncated\":true}"
                return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data(body.utf8))
            }

            // Chat completions
            if path.hasSuffix("/v1/chat/completions") {
                let r = chatRound.withLock { c -> Int in c += 1; return c }
                if r == 1 {
                    let toolCallsPayload: [[String: Any]] = [
                        ["index": 0, "id": "tc-1", "type": "function", "function": ["name": "run_command", "arguments": "{\"command\":\"\"}"]],
                        ["index": 1, "id": "tc-2", "type": "function", "function": ["name": "run_command", "arguments": "{\"command\":\"ls -la\"}"]],
                        ["index": 2, "id": "tc-3", "type": "function", "function": ["name": "read_file", "arguments": "{\"path\":\"\"}"]],
                        ["index": 3, "id": "tc-4", "type": "function", "function": ["name": "read_file", "arguments": "{\"path\":\"/workspace/binary.dat\"}"]],
                        ["index": 4, "id": "tc-5", "type": "function", "function": ["name": "read_file", "arguments": "{\"path\":\"/workspace/app.swift\"}"]],
                        ["index": 5, "id": "tc-6", "type": "function", "function": ["name": "read_file", "arguments": "{\"path\":\"/workspace/missing.txt\"}"]],
                        ["index": 6, "id": "tc-7", "type": "function", "function": ["name": "web_search", "arguments": "{\"queries\":[\"zdr\"]}"]],
                        ["index": 7, "id": "tc-8", "type": "function", "function": ["name": "web_search", "arguments": "{}"]],
                        ["index": 8, "id": "tc-9", "type": "function", "function": ["name": "web_browse", "arguments": "{\"url\":\"https://zdr.sh\"}"]],
                        ["index": 9, "id": "tc-10", "type": "function", "function": ["name": "web_browse", "arguments": "{}"]],
                        ["index": 10, "id": "tc-11", "type": "function", "function": ["name": "write_file", "arguments": "{\"path\":\"\"}"]],
                        ["index": 11, "id": "tc-12", "type": "function", "function": ["name": "unknown_tool", "arguments": "{}"]],
                    ]
                    let deltaObj: [String: Any] = ["choices": [["delta": ["content": "Checking sandbox.", "tool_calls": toolCallsPayload]]]]
                    let jsonData = try JSONSerialization.data(withJSONObject: deltaObj)
                    let line = "data: \(String(data: jsonData, encoding: .utf8)!)\n\ndata: [DONE]\n\n"
                    return .chunked(b19HTTPResponse(url: url, status: 200, headers: b19ZDRHeaders()), [Data(line.utf8)])
                }
                if r == 2 {
                    let finalLine = "data: {\"choices\":[{\"delta\":{\"content\":\"All checks complete.\"}}]}\n\ndata: [DONE]\n\n"
                    return .chunked(b19HTTPResponse(url: url, status: 200, headers: b19ZDRHeaders()), [Data(finalLine.utf8)])
                }
                if r == 3 {
                    // Round 3: request a write_file requiring local approval -> we will cancelGeneration() mid-approval!
                    let toolCallsPayload: [[String: Any]] = [
                        ["index": 0, "id": "tc-w1", "type": "function", "function": ["name": "write_file", "arguments": "{\"path\":\"/workspace/note.txt\",\"content\":\"hello\"}"]]
                    ]
                    let deltaObj: [String: Any] = ["choices": [["delta": ["content": "Writing file.", "tool_calls": toolCallsPayload]]]]
                    let jsonData = try JSONSerialization.data(withJSONObject: deltaObj)
                    let line = "data: \(String(data: jsonData, encoding: .utf8)!)\n\ndata: [DONE]\n\n"
                    return .chunked(b19HTTPResponse(url: url, status: 200, headers: b19ZDRHeaders()), [Data(line.utf8)])
                }
                if r == 4 {
                    // Plan/ReadOnly mode blocked run_command + write_file
                    let toolCallsPayload: [[String: Any]] = [
                        ["index": 0, "id": "tc-b1", "type": "function", "function": ["name": "run_command", "arguments": "{\"command\":\"rm -rf /tmp/x\"}"]],
                        ["index": 1, "id": "tc-b2", "type": "function", "function": ["name": "write_file", "arguments": "{\"path\":\"/workspace/a.txt\",\"content\":\"x\"}"]]
                    ]
                    let deltaObj: [String: Any] = ["choices": [["delta": ["content": "", "tool_calls": toolCallsPayload]]]]
                    let jsonData = try JSONSerialization.data(withJSONObject: deltaObj)
                    let line = "data: \(String(data: jsonData, encoding: .utf8)!)\n\ndata: [DONE]\n\n"
                    return .chunked(b19HTTPResponse(url: url, status: 200, headers: b19ZDRHeaders()), [Data(line.utf8)])
                }
                let doneLine = "data: {\"choices\":[{\"delta\":{\"content\":\"Blocked cleanly.\"}}]}\n\ndata: [DONE]\n\n"
                return .chunked(b19HTTPResponse(url: url, status: 200, headers: b19ZDRHeaders()), [Data(doneLine.utf8)])
            }

            return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data("{}".utf8))
        }
        defer { B19URLProtocol.unregister(id: mockID) }

        let session = B19URLProtocol.makeSession(handlerID: mockID)
        let transport = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:18883")!,
            apiOrigin: URL(string: "http://127.0.0.1:18883")!,
            apiKey: "zdr_test_key_1234567890abcdef",
            session: session,
            allowLoopbackForTesting: true
        )
        let suiteName = "sh.zdr.b19.coord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coordinator = HarnessCoordinator(
            keychain: B19InMemoryKeychain(),
            userDefaults: defaults,
            cloudTransport: transport,
            allowLoopbackForTesting: true
        )
        coordinator.cloudAuthState = .signedIn(email: "test@zdr.sh", accountName: "Test", balanceEur: 10)
        coordinator.executionMode = .build
        coordinator.permissionMode = .workspaceWrite

        // 1. Stopped sandbox auto-starts and executes 12 tool calls across rounds 1 & 2
        let stoppedBox = CloudSandboxSummary(id: "sb-1", name: "dev-box", state: "stopped", size: "small", image: "ubuntu")
        let suspendedBox = CloudSandboxSummary(id: "sb-2", name: "sus-box", state: "suspended", size: "small", image: "ubuntu")
        coordinator.cloudSandboxes = [stoppedBox, suspendedBox]
        await coordinator.selectTarget(.cloudSandbox(id: "sb-1", name: "dev-box"))

        await coordinator.sendPrompt("Inspect workspace")
        for _ in 0..<80 where coordinator.isGenerating {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(!coordinator.isGenerating)
        let lastAssistant = coordinator.messages.last(where: { $0.role == .assistant })
        #expect(lastAssistant?.text.contains("All checks complete.") == true)
        #expect((lastAssistant?.toolCalls.count ?? 0) >= 10)

        // 2. Suspended sandbox auto-resumes -> write_file requests local sandbox approval -> cancel mid-approval!
        await coordinator.selectTarget(.cloudSandbox(id: "sb-2", name: "sus-box"))
        await coordinator.sendPrompt("Write note")
        for _ in 0..<80 where coordinator.pendingApproval == nil && coordinator.isGenerating {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(coordinator.pendingApproval != nil)
        coordinator.cancelActiveGeneration()
        for _ in 0..<40 where coordinator.isGenerating {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(coordinator.pendingApproval == nil)

        // 3. Plan mode blocks modifying run_command and write_file
        coordinator.executionMode = .plan
        await coordinator.sendPrompt("Try modifying in plan mode")
        for _ in 0..<80 where coordinator.isGenerating {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(!coordinator.isGenerating)

        // 4. Invalidate sandbox workspace files cache + Bonjour getter
        coordinator.invalidateCloudSandboxWorkspaceFilesCache(for: "sb-1")
        coordinator.invalidateCloudSandboxWorkspaceFilesCache(for: nil)
        #expect(coordinator.isBonjourDiscoveryRunningForTesting == false)

        // 5. Device login polling edge cases (slow_down, transient 503, denied, expired, key_limit_reached)
        coordinator.deviceLoginMinPollIntervalSeconds = 0.02
        _ = try await coordinator.startCloudDeviceLogin()
        await coordinator.pollDeviceLoginNow() // slow_down
        await coordinator.pollDeviceLoginNow() // 503 transient
        await coordinator.pollDeviceLoginNow() // denied
        #expect(coordinator.cloudAuthState == .signedOut)

        _ = try await coordinator.startCloudDeviceLogin()
        await coordinator.pollDeviceLoginNow() // expired
        #expect(coordinator.cloudAuthState == .signedOut)

        _ = try await coordinator.startCloudDeviceLogin()
        await coordinator.pollDeviceLoginNow() // key_limit_reached
        #expect(coordinator.cloudAuthState == .signedOut)

        // 6. signOutCloud resets state cleanly
        await coordinator.signOutCloud()
        #expect(coordinator.cloudAuthState == .signedOut)
    }

    // MARK: 4. HostedAgentStore, HostedAgentTransport, HostedAgentModels & Notifications

    @Test("HostedAgentStore lifecycle polling, dropped stream resync, createAgent, HostedAgentTurnFrameDecoder & HTTP bootstrap")
    @MainActor
    func hostedAgentStoreAndTransportDeepPaths() async throws {
        let mockTransport = B19MockHostedTransport()
        let store = HostedAgentStore(
            transport: mockTransport,
            notifier: NoOpHostedAgentNotifier(),
            sleep: { _ in },
            approvalDecisionInbox: HostedAgentApprovalDecisionInbox(defaults: nil)
        )

        let provAgent = HostedAgent(id: "ag-1", name: "Builder", purpose: "code", state: .starting, kind: "dev")
        let readyAgent = HostedAgent(id: "ag-2", name: "Builder 2", purpose: "code", state: .ready, kind: "dev")
        let homeProv = HostedAgentHome(agent: provAgent, product: b19DefaultProduct, kinds: [], defaultKind: "dev")
        let homeReady = HostedAgentHome(agent: readyAgent, product: b19DefaultProduct, kinds: [], defaultKind: "dev")
        let homeEmpty = HostedAgentHome(agent: nil, product: b19DefaultProduct, kinds: [], defaultKind: "dev")

        // 1. Initial load enters starting -> lifecycle polling transitions to different ready agent ID -> resets & refreshes
        mockTransport.enqueueHomes([
            .success(homeProv),
            .failure(HostedAgentError(kind: .offline, detail: "transient")),
            .success(homeReady),
            .success(homeReady)
        ])
        await store.start()
        for _ in 0..<25 where store.agent?.id != "ag-2" {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(store.agent?.id == "ag-2")

        // 2. Dropped turn stream triggers resyncAfterDroppedStream (1st attempt retryable error, 2nd succeeds!)
        mockTransport.setTurnStream(
            events: [.text("partial reply")],
            error: HostedAgentError(kind: .streamClosed, detail: "stream dropped")
        )
        mockTransport.enqueueMessages([
            .failure(HostedAgentError(kind: .offline, detail: "still reconnecting")),
            .success(HostedAgentMessagePage(
                messages: [HostedAgentMessage(id: "srv-1", sequence: 1, role: .assistant, text: "authoritative reply", state: .completed)],
                hasMore: false
            ))
        ])
        store.draft = "hello agent"
        await store.send()
        #expect(store.connection == .ready)
        #expect(store.messages.contains(where: { $0.text == "authoritative reply" }))

        // 3. Dropped stream where all 3 resync attempts fail -> falls back to .offline
        mockTransport.setTurnStream(
            events: [.text("partial 2")],
            error: HostedAgentError(kind: .streamClosed, detail: "dropped again")
        )
        mockTransport.enqueueMessages([
            .failure(HostedAgentError(kind: .offline, detail: "e1")),
            .failure(HostedAgentError(kind: .offline, detail: "e2")),
            .failure(HostedAgentError(kind: .offline, detail: "e3"))
        ])
        store.draft = "hello again"
        await store.send()
        #expect(store.connection == .offline)

        // 4. Agent disappears during lifecycle poll -> clears transitions & stops polling
        mockTransport.enqueueHomes([.success(homeProv), .success(homeEmpty)])
        await store.refreshAll()
        for _ in 0..<25 where store.agent != nil {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(store.agent == nil)

        // 5. Account suspended error during lifecycle poll -> stops polling & records error
        mockTransport.enqueueHomes([
            .success(homeProv),
            .failure(HostedAgentError(kind: .forbidden, code: "account_suspended", detail: "suspended"))
        ])
        await store.refreshAll()
        for _ in 0..<25 where store.lastError == nil {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(store.lastError != nil || store.connection != .connecting)

        // 6. createAgent success and error + refreshIfIdle
        mockTransport.setCreateAgentResult(.success(homeReady))
        await store.createAgent(name: "New", purpose: "Build")
        #expect(store.agent?.id == "ag-2")

        mockTransport.setCreateAgentResult(.failure(HostedAgentError(kind: .offline, detail: "down")))
        await store.createAgent(name: "Fail", purpose: "Test")
        #expect(store.lastError != nil)
        await store.refreshIfIdle()

        // 7. HostedAgentTurnFrameDecoder fallback/default fields across all event variants
        let framePayloads = [
            "{\"error\":{}}",
            "{\"type\":\"settled\"}",
            "{\"type\":\"notice\"}",
            "{\"type\":\"agent_event\",\"event\":{}}",
            "{\"type\":\"agent_event\",\"event_type\":\"approval_required\",\"event\":{\"approval_id\":\"ap-1\"}}",
            "{\"type\":\"agent_event\",\"event_type\":\"approval_required\",\"event\":{}}",
            "{\"type\":\"agent_event\"}",
            "{\"usage\":{}}",
            "{\"type\":\"future_type\"}",
            "[]",
            "{\"choices\":[{\"delta\":{\"reasoning_content\":\"hmm\"}}]}"
        ]
        for json in framePayloads {
            _ = HostedAgentTurnFrameDecoder.event(for: HostedAgentSSEFrame(event: "", data: json))
        }

        // 8. NoOpHostedAgentNotifier
        let noop = NoOpHostedAgentNotifier()
        #expect(await noop.requestAuthorization() == false)
        await noop.deliver(
            HostedAgentNotification(
                id: "n1",
                kind: .runCompleted,
                title: "Done",
                body: "Ready",
                agentID: "ag-1"
            )
        )

        // 9. HostedAgentHTTPTransport.bootstrapSession CSRF 403 retry -> 200, 404, 405, URLError & resetSessionForBurn
        let httpID = "b19-ha-http-\(UUID().uuidString)"
        let csrfStep = OSAllocatedUnfairLock(initialState: 0)
        B19URLProtocol.register(id: httpID) { req in
            let url = req.url!
            if url.path.hasSuffix("/api/auth/session") {
                let n = csrfStep.withLock { c -> Int in c += 1; return c }
                if n == 1 {
                    return .single(b19HTTPResponse(url: url, status: 403, headers: ["Set-Cookie": "__Host-rd_csrf=tok123; Path=/"]), Data())
                }
                if n == 2 {
                    return .single(b19HTTPResponse(url: url, status: 200, headers: ["Set-Cookie": "__Host-rd_session=sess1; Path=/"]), Data("{}".utf8))
                }
                if n == 3 {
                    return .single(b19HTTPResponse(url: url, status: 403, headers: ["Set-Cookie": "__Host-rd_csrf=tok456; Path=/"]), Data())
                }
                if n == 4 {
                    return .single(b19HTTPResponse(url: url, status: 404), Data())
                }
                if n == 5 {
                    return .single(b19HTTPResponse(url: url, status: 405), Data())
                }
                throw URLError(.notConnectedToInternet)
            }
            return .single(b19HTTPResponse(url: url, status: 200, headers: ["Content-Type": "application/json"]), Data("{\"accounts\":[{\"id\":\"acct-1\"}]}".utf8))
        }
        defer { B19URLProtocol.unregister(id: httpID) }

        let httpSession = B19URLProtocol.makeSession(handlerID: httpID)
        let httpTransport = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "http://127.0.0.1:18884")!,
            accountID: "",
            apiKey: "zdr_test_key_1234567890abcdef",
            session: httpSession,
            allowLoopbackForTesting: true
        )
        try await httpTransport.bootstrapSession(force: true) // 403 -> retry 200
        try await httpTransport.bootstrapSession(force: false) // already established fast path
        try await httpTransport.bootstrapSession(force: true) // 403 -> retry 404
        try await httpTransport.bootstrapSession(force: true) // 405
        await #expect(throws: HostedAgentError.self) {
            try await httpTransport.bootstrapSession(force: true) // URLError -> offline
        }
        await httpTransport.resetSessionForBurn()

        // 10. ZDRNotificationAuthorizationState all cases
        #if canImport(UserNotifications)
        #expect(ZDRNotificationAuthorizationState.from(.authorized) == .authorized)
        #expect(ZDRNotificationAuthorizationState.from(.denied) == .denied)
        #expect(ZDRNotificationAuthorizationState.from(.notDetermined) == .notDetermined)
        #expect(ZDRNotificationAuthorizationState.from(.provisional) == .provisional)
        #expect(ZDRNotificationAuthorizationState.from(.ephemeral) == .provisional)
        #endif
    }

    // MARK: 5. WireTypes, DeviceActions, Voice Helpers, Bonjour, Image, Transport & Release Policy

    @Test("WireTypes, ZDRDeviceActionParser, CancelableSpeechTaskBox, Bonjour, Image, Transport & ReleasePolicy edge cases")
    func wireTypesDeviceActionsVoiceBonjourAndReleaseEdgeCases() async throws {
        let dec = JSONDecoder()

        // CloudSandboxStats.GuestStats.init & CloudSandboxLogs.init
        let guest = CloudSandboxStats.GuestStats(
            cpuNs: 100,
            memoryUsedBytes: 1024,
            memoryTotalBytes: 4096,
            diskUsedBytes: 8192,
            netRxBytes: 10,
            netTxBytes: 20,
            processes: 5,
            loadAvg1m: 0.42,
            bootID: "boot-1",
            uptimeSeconds: 300
        )
        let stats = CloudSandboxStats(boxID: "b1", guest: guest)
        #expect(stats.effectiveUptimeSeconds == 300)
        #expect(stats.effectiveMemoryTotalBytes == 4096)
        #expect(stats.effectiveProcessCount == 5)
        let logs = CloudSandboxLogs(lines: ["ready"])
        #expect(logs.lines == ["ready"])

        // JSONValue all cases
        let allJSON = try dec.decode(JSONValue.self, from: Data("[null,true,42,3.14,\"str\",{\"k\":\"v\"}]".utf8))
        #expect(allJSON.prettyPrinted.contains("3.14"))

        // ApprovalRuleGrant edge cases
        let badGrant = ApprovalRuleGrant.commandPrefix(prefix: "bash -c ls")
        let dummyChallenge = ApprovalChallenge(
            challengeID: "c1",
            sessionID: "s1",
            toolCallID: "t1",
            toolName: "run_command",
            consequenceHeadline: "Run",
            commandPreview: "bash -c ls",
            cwd: "/workspace",
            riskTier: .medium,
            sandboxKind: .firecrackerMicroVm,
            argsBlake3: String(repeating: "0", count: 64),
            issuedAtMs: 0,
            expiresAtMs: 1000,
            minHoldMs: 500,
            macHex: String(repeating: "0", count: 64)
        )
        #expect(throws: Error.self) { try badGrant.validate(for: dummyChallenge) }
        #expect(ApprovalRuleGrant.leadingExecutableBasename(from: "FOO=1 env -i /usr/bin/git status") == "git")
        #expect(ApprovalRuleGrant.suggestedSafeCommandPrefix(for: "swift test --filter Foo") == nil)
        #expect(ApprovalRuleGrant.suggestedSafeCommandPrefix(for: "git status") != nil)

        // CloudSandboxValidator.resolveSandboxPath
        #expect(CloudSandboxValidator.resolveSandboxPath("src/main.swift") == "/workspace/src/main.swift")
        #expect(CloudSandboxValidator.resolveSandboxPath("../../etc/passwd") == nil)
        #expect(CloudSandboxValidator.resolveSandboxPath("") == nil)

        // ZDRModelCatalog.displayName
        #expect(!ZDRModelCatalog.displayName(for: "custom-model-x", catalog: []).isEmpty)

        // Minimal JSON decoding covering default-value nil-coalescing lines across WireTypes
        _ = try dec.decode(CloudWebBrowseResult.self, from: Data("{}".utf8))
        _ = try dec.decode(CloudWebSearchResult.self, from: Data("{}".utf8))
        _ = try dec.decode(CloudSandboxEgressPolicy.self, from: Data("{}".utf8))
        _ = try dec.decode(CloudSandboxStats.self, from: Data("{}".utf8))
        _ = try dec.decode(CloudSandboxSnapshotList.self, from: Data("{}".utf8))
        _ = try dec.decode(CloudSandboxSnapshot.self, from: Data("{}".utf8))
        _ = try dec.decode(CloudSandboxPort.self, from: Data("{\"port\":8080}".utf8))
        _ = try dec.decode(ZdrUsagePlan.self, from: Data("{}".utf8))
        _ = try dec.decode(ActiveTurnToolCallSnapshot.self, from: Data("{\"call_id\":\"c1\",\"name\":\"bash\"}".utf8))
        _ = try dec.decode(ActiveTurnSnapshot.self, from: Data("{}".utf8))
        _ = try dec.decode(TranscriptItem.self, from: Data("{\"kind\":\"user\",\"text\":\"hi\",\"ts_ms\":1}".utf8))
        _ = try dec.decode(TranscriptItem.self, from: Data("{\"kind\":\"assistant\",\"text\":\"ok\",\"ts_ms\":2}".utf8))
        _ = try dec.decode(TranscriptItem.self, from: Data("{\"kind\":\"tool\",\"call_id\":\"c1\",\"name\":\"bash\",\"output\":\"done\",\"is_error\":false,\"duration_ms\":5,\"ts_ms\":3}".utf8))
        _ = try dec.decode(TranscriptItem.self, from: Data("{\"kind\":\"notice\"}".utf8))
        _ = try dec.decode(TranscriptItem.self, from: Data("{\"kind\":\"error\"}".utf8))
        _ = try dec.decode(TranscriptItem.self, from: Data("{\"kind\":\"future_kind\"}".utf8))

        // HostedAgentModels minimal JSON defaults
        _ = try dec.decode(HostedAgentApproval.self, from: Data("{\"id\":\"a1\"}".utf8))
        _ = try dec.decode(HostedAgentApproval.self, from: Data("{\"approval_id\":\"a2\"}".utf8))
        _ = try dec.decode(HostedAgentMessage.self, from: Data("{\"id\":\"m1\"}".utf8))
        _ = try dec.decode(HostedAgentMessage.self, from: Data("{}".utf8))

        // ZDRDeviceActionParser fence & proposal edge cases
        let complexMarkdown = """
        Intro line.


           ```zdr-task extra
        [{"kind":"todo","title":"Ship patch","notes":"Check CI","due":"2026-12-20"},
         {"kind":"meeting","title":"Review","start":"2026-12-20T10:00:00Z","end":"2026-12-20T11:00:00Z"},
         {"kind":"photo","title":"","fileTypes":["pdf","PDF","png","jpg","txt","md","swift","json","csv"]},
         {"kind":"reminder","title":""}]
           ```   

        ```zdr-attach
        ```

        ```zdr-task `bad-backtick`
        not a fence
        ```

        ```zdr-task
        {"title":"Still open"}
        ```trailing-not-closing
        ```
        """
        let parsed = ZDRDeviceActionParser.extract(from: complexMarkdown, isStreaming: false)
        #expect(parsed.actions.count >= 4)
        #expect(parsed.actions.contains(where: { $0.kind == .reminder && $0.title == "Ship patch" }))
        #expect(parsed.actions.contains(where: { $0.kind == .event && $0.title == "Review" }))
        #expect(parsed.actions.contains(where: { $0.kind == .attachFile }))

        // CancelableSpeechTaskBox idempotent thread-safe cancel
        let fakeTask = B19FakeCancelableTask()
        let box = CancelableSpeechTaskBox(fakeTask)
        box.cancel()
        box.cancel()
        #expect(fakeTask.cancelCount == 1)

        // ZDRVoiceLanguageCatalog & helpers
        let opts = ZDRVoiceLanguageCatalog.availableOnDeviceOptions(
            supportedLocales: [Locale(identifier: "en-US"), Locale(identifier: "it-IT")],
            onDeviceCheck: { _ in true }
        )
        #expect(opts.count == 2)
        let resolvedAuto = ZDRVoiceLanguageCatalog.resolveEffectiveLocale(
            selection: .automatic,
            keyboardLanguage: "it-IT",
            preferredLanguages: ["en-US"],
            supportedLocales: [Locale(identifier: "en-GB"), Locale(identifier: "en-US"), Locale(identifier: "it-IT")]
        )
        #expect(resolvedAuto.identifier == "it-IT")
        #expect(ZDRVoiceDictationHelpers.averageSegmentConfidence(from: nil) == nil)

        // BonjourHarnessDiscovery replacePeers, parseBrowseResults, start & stop
        let discovery = BonjourHarnessDiscovery(allowLoopbackForTesting: true)
        #expect(BonjourHarnessDiscovery.parseBrowseResults([]).isEmpty)
        let peer1 = DiscoveredHarnessPeer(
            harnessID: "h1",
            harnessIDBase64URL: "aDE",
            fingerprintPrefix8: "12345678",
            kind: .desktop,
            displayName: "Mac Studio",
            serviceName: "zdr-mac",
            endpointDescription: "127.0.0.1:9443",
            endpoint: nil,
            resolvedEndpoint: "127.0.0.1:9443"
        )
        await discovery.replacePeers([peer1])
        #expect(await discovery.peer(forHarnessID: "h1")?.resolvedEndpoint == "127.0.0.1:9443")
        let peer1Uncached = DiscoveredHarnessPeer(
            harnessID: "h1",
            harnessIDBase64URL: "aDE",
            fingerprintPrefix8: "12345678",
            kind: .desktop,
            displayName: "Mac Studio",
            serviceName: "zdr-mac",
            endpointDescription: "127.0.0.1:9443",
            endpoint: nil,
            resolvedEndpoint: nil
        )
        await discovery.replacePeers([peer1Uncached])
        #expect(await discovery.peer(forHarnessID: "h1")?.resolvedEndpoint == "127.0.0.1:9443")
        await discovery.replacePeers([])
        #expect(await discovery.currentPeers().isEmpty)
        await discovery.start()
        await discovery.stop()

        // OnDeviceImageGenerator helpers (ZDRSVGSanitizer + ZDRCloudImageGenerator + normalizeCGImage + cancellation)
        let sanitized = ZDRSVGSanitizer.sanitize("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 100 100\"><text>&lt;svg&gt;&#x41;&#66;&amp;&quot;&apos;</text></svg>")
        #expect(sanitized?.contains("<svg") == true)
        _ = ZDRCloudImageGenerator()
        #if canImport(UIKit)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40))
        let img = renderer.image { ctx in
            UIColor.systemPurple.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        if let cg = img.cgImage {
            let normalized = ZDRSVGRasterizer.normalizeCGImage(cg, targetSize: 64)
            #expect(normalized.width == 64 && normalized.height == 64)
        }
        #endif

        // URLSessionRemoteWebSocketConnector sharedSession local + TLS13 pool paths
        let wsConnector = URLSessionRemoteWebSocketConnector()
        let localCand = RemoteCarrierCandidate(
            mode: .remoteLAN(harnessID: "h1", endpoint: "ws://127.0.0.1:1/ws"),
            url: URL(string: "ws://127.0.0.1:1/ws")!,
            requiresTLS13: false,
            connectBudgetSeconds: 0.2
        )
        _ = try? await wsConnector.connect(to: localCand)
        _ = try? await wsConnector.connect(to: localCand) // pool hit

        // ZDRAppReleasePolicy edge cases
        let cur = ZDRAppVersion(shortVersion: "0.1.0", build: 18)
        let manifest = ZDRAppReleaseManifest(
            latestVersion: "0.2.0",
            latestBuild: 20,
            minimumVersion: "0.1.5",
            minimumBuild: 19,
            graceHours: 24,
            updateURL: "https://apps.apple.com/app/id6843836238"
        )
        let status = ZDRAppReleasePolicy.evaluate(
            current: cur,
            manifest: manifest,
            now: Date(timeIntervalSince1970: 1_760_000_000),
            firstObservedNewerAt: Date(timeIntervalSince1970: 1_760_000_000)
        )
        #expect(status.graceEndsAt != nil)
    }
}
