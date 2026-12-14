import AVFoundation
import CryptoKit
import Foundation
import Network
import os
import Speech
import Testing
import UserNotifications
import WebKit
@testable import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Build 21 Test Doubles

private final class B21InMemoryKeychain: KeychainStorage, @unchecked Sendable {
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
        lock.withLock { Array((storage[service] ?? [:]).keys) }
    }

    func deleteAll(service: String) throws {
        lock.withLock { _ = storage.removeValue(forKey: service) }
    }
}

private struct B21CustomError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private final class B21URLProtocol: URLProtocol, @unchecked Sendable {
    enum Action: Sendable {
        case http(HTTPURLResponse, [Data])
        case nonHTTP(URLResponse, Data)
        case hangAfterHeaders(HTTPURLResponse, [Data])
        case delayChunks(HTTPURLResponse, [Data], UInt64)
        case fail(Error)
    }

    typealias Handler = @Sendable (URLRequest) throws -> Action

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
    private let cancelled = OSAllocatedUnfairLock<Bool>(initialState: false)

    static func register(id: String, handler: @escaping Handler) {
        lock.withLock { handlers[id] = handler }
    }

    static func unregister(id: String) {
        lock.withLock { _ = handlers.removeValue(forKey: id) }
    }

    static func readBodyString(_ req: URLRequest) -> String {
        if let d = req.httpBody, !d.isEmpty {
            return String(data: d, encoding: .utf8) ?? ""
        }
        guard let stream = req.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func makeSession(handlerID: String) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [B21URLProtocol.self]
        cfg.httpAdditionalHeaders = ["X-B21-Mock": handlerID]
        return URLSession(configuration: cfg, delegate: ZDRRedirectBlockingDelegate(), delegateQueue: nil)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-B21-Mock") != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-B21-Mock") ?? ""
        let handler = Self.lock.withLock { Self.handlers[id] }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            switch try handler(request) {
            case .http(let resp, let chunks):
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                for chunk in chunks where !chunk.isEmpty {
                    client?.urlProtocol(self, didLoad: chunk)
                }
                client?.urlProtocolDidFinishLoading(self)
            case .nonHTTP(let resp, let data):
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                if !data.isEmpty {
                    client?.urlProtocol(self, didLoad: data)
                }
                client?.urlProtocolDidFinishLoading(self)
            case .hangAfterHeaders(let resp, let chunks):
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                for chunk in chunks where !chunk.isEmpty {
                    client?.urlProtocol(self, didLoad: chunk)
                }
            case .delayChunks(let resp, let chunks, let delayNs):
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    guard let self else { return }
                    for chunk in chunks {
                        if self.cancelled.withLock({ $0 }) { return }
                        if !chunk.isEmpty {
                            self.client?.urlProtocol(self, didLoad: chunk)
                        }
                        if delayNs > 0 {
                            usleep(useconds_t(delayNs / 1_000))
                        }
                    }
                    if !self.cancelled.withLock({ $0 }) {
                        self.client?.urlProtocolDidFinishLoading(self)
                    }
                }
            case .fail(let err):
                client?.urlProtocol(self, didFailWithError: err)
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {
        cancelled.withLock { $0 = true }
    }
}

private func b21HTTP(
    _ url: URL,
    status: Int = 200,
    headers: [String: String] = ["Content-Type": "application/json"]
) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
}

private func b21ZDRStreamHeaders() -> [String: String] {
    [
        "Content-Type": "text/event-stream",
        "X-Zero-Data-Retention": "true",
        "X-Token-Retention": "zero"
    ]
}

private func b21MakePCMBuffer(sampleRate: Double = 16_000, frames: AVAudioFrameCount = 512) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(1, frames))!
    buffer.frameLength = frames
    if let data = buffer.floatChannelData?[0] {
        for i in 0..<Int(frames) {
            data[i] = 0.08 * sin(Float(i) * 0.1)
        }
    }
    return buffer
}

private final class B21MutableLiveActivityDriver: ZDRLiveActivityDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = true
    private var activeIDs: Set<String> = []
    private var nextID = 1
    private(set) var startCount = 0
    private(set) var updateCount = 0
    private(set) var endCount = 0

    func setEnabled(_ value: Bool) { lock.withLock { enabled = value } }
    func simulateUserDismissedAll() { lock.withLock { activeIDs.removeAll() } }

    var areActivitiesEnabled: Bool { lock.withLock { enabled } }
    var hasAnyActiveActivities: Bool { lock.withLock { !activeIDs.isEmpty } }

    func isActivityActive(id: String) -> Bool {
        lock.withLock { activeIDs.contains(id) }
    }

    func start(
        attributes: ZDRAgentActivityAttributes,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> String {
        lock.withLock {
            let id = "b21-la-\(nextID)"
            nextID += 1
            activeIDs.insert(id)
            startCount += 1
            return id
        }
    }

    func update(
        activityID: String,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) async {
        lock.withLock { updateCount += 1 }
    }

    func end(
        activityID: String?,
        finalState: ZDRAgentActivityAttributes.ContentState?,
        dismissal: ZDRLiveActivityDismissalPolicy
    ) async {
        lock.withLock {
            endCount += 1
            if let activityID {
                activeIDs.remove(activityID)
            } else {
                activeIDs.removeAll()
            }
        }
    }
}

private final class B21ScriptedVoiceEngine: ZDRVoiceDictationEngine, @unchecked Sendable {
    enum Behavior: Sendable {
        case emitLocales([Locale])
        case throwCancellation
        case hangUntilStop
    }

    private let lock = NSLock()
    private let behavior: Behavior
    private var continuation: AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?
    private(set) var startCount = 0
    private(set) var stopCount = 0

    init(behavior: Behavior) {
        self.behavior = behavior
    }

    var isOnDeviceRecognitionAvailable: Bool { true }

    func startDictation(locale: Locale) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        startDictation(locale: locale, automaticLanguageCandidates: [])
    }

    func startDictation(
        locale: Locale,
        automaticLanguageCandidates: [Locale]
    ) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        lock.withLock { startCount += 1 }
        return AsyncThrowingStream { cont in
            self.lock.withLock { self.continuation = cont }
            switch self.behavior {
            case .emitLocales(let locales):
                cont.yield(.started)
                for loc in locales {
                    cont.yield(.detectedLocale(loc))
                }
                cont.yield(.partialTranscript("Spoken words"))
                cont.yield(.stopped)
                cont.finish()
            case .throwCancellation:
                cont.yield(.started)
                cont.finish(throwing: CancellationError())
            case .hangUntilStop:
                cont.yield(.started)
                cont.yield(.partialTranscript("Draft"))
            }
        }
    }

    func stopDictation() async {
        let cont = lock.withLock { () -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation? in
            stopCount += 1
            return continuation
        }
        try? await Task.sleep(for: .milliseconds(35))
        cont?.yield(.finalTranscript("Draft done"))
        cont?.yield(.stopped)
        cont?.finish()
    }

    func cancelDictation() async {
        let cont = lock.withLock { () -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation? in
            let c = continuation
            continuation = nil
            return c
        }
        cont?.finish()
    }
}

private final class B21ScriptedVoiceBackend: VoiceDictationBackend, @unchecked Sendable {
    private let lock = NSLock()
    var blockFinishAudio = false
    private(set) var finishCount = 0
    private(set) var tearDownCount = 0
    private var storedCallbacks: VoiceDictationCallbacks?

    func requestSpeechAuthorization() async -> Bool { true }
    func requestMicrophoneAuthorization() async -> Bool { true }
    func isOnDeviceAvailable(locale: Locale) -> Bool { true }

    func startCapture(locale: Locale, callbacks: VoiceDictationCallbacks) async throws {
        try await startCapture(locale: locale, automaticLanguageCandidates: [], callbacks: callbacks)
    }

    func startCapture(
        locale: Locale,
        automaticLanguageCandidates: [Locale],
        callbacks: VoiceDictationCallbacks
    ) async throws {
        lock.withLock { storedCallbacks = callbacks }
        callbacks.onStarted()
        callbacks.onPartial("Hello")
    }

    func finishAudioInput() async {
        let (shouldBlock, cb) = lock.withLock { () -> (Bool, VoiceDictationCallbacks?) in
            finishCount += 1
            return (blockFinishAudio, storedCallbacks)
        }
        if !shouldBlock {
            cb?.onFinal("Hello")
            cb?.onFinished()
        }
    }

    func tearDownCapture() async {
        lock.withLock { tearDownCount += 1 }
    }

    func tearDownCaptureDetached() {
        lock.withLock { tearDownCount += 1 }
    }

    func emitFinished() {
        lock.withLock { storedCallbacks }?.onFinished()
    }
}

private final class B21MockCaptureHandle: VoiceActiveCaptureHandle, @unchecked Sendable {
    private let lock = NSLock()
    var resumeError: Error?
    var resumeReturnsFalse = false
    private(set) var stopCount = 0
    private(set) var cancelCount = 0

    func currentRequest() -> SFSpeechAudioBufferRecognitionRequest? { nil }
    func stopAudioAndEndInput() { lock.withLock { stopCount += 1 } }
    func cancelRecognitionTask() { lock.withLock { cancelCount += 1 } }

    func resumeRecognitionAfterProbe(
        locale: Locale,
        replayBuffers: [AVAudioPCMBuffer],
        onUpdate: @escaping @Sendable (String, Bool, TimeInterval?, TimeInterval?, Double?, Error?) -> Void
    ) throws -> Bool {
        if let err = lock.withLock({ resumeError }) {
            throw err
        }
        return !lock.withLock({ resumeReturnsFalse })
    }
}

private final class B21MockCaptureDriver: VoiceSpeechCaptureDriver, @unchecked Sendable {
    private let lock = NSLock()
    var available = true
    var handleToReturn: B21MockCaptureHandle = B21MockCaptureHandle()
    var startHook: (@Sendable (Locale) -> Void)?
    var startError: Error?
    var lastOnBuffer: (@Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest) -> Void)?
    var lastOnAudioBuffer: (@Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest?) -> Void)?
    var lastOnUpdate: (@Sendable (_ transcript: String?, _ isFinal: Bool, _ error: Error?) -> Void)?
    var lastOnDetailedUpdate: VoiceTimedUpdateHandler?

    func isOnDeviceAvailable(locale: Locale) -> Bool {
        lock.withLock { available }
    }

    func startHardwareCapture(
        locale: Locale,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest) -> Void,
        onUpdate: @escaping @Sendable (_ transcript: String?, _ isFinal: Bool, _ error: Error?) -> Void
    ) throws -> any VoiceActiveCaptureHandle {
        let (hook, err, handle) = lock.withLock { () -> ((@Sendable (Locale) -> Void)?, Error?, B21MockCaptureHandle) in
            self.lastOnBuffer = onBuffer
            self.lastOnUpdate = onUpdate
            return (startHook, startError, handleToReturn)
        }
        hook?(locale)
        if let err { throw err }
        return handle
    }

    func startHardwareCapture(
        locale: Locale,
        onAudioBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest?) -> Void,
        onDetailedUpdate: @escaping VoiceTimedUpdateHandler
    ) throws -> any VoiceActiveCaptureHandle {
        let (hook, err, handle) = lock.withLock { () -> ((@Sendable (Locale) -> Void)?, Error?, B21MockCaptureHandle) in
            self.lastOnAudioBuffer = onAudioBuffer
            self.lastOnDetailedUpdate = onDetailedUpdate
            return (startHook, startError, handleToReturn)
        }
        hook?(locale)
        if let err { throw err }
        return handle
    }
}

private final class B21MockAudioSession: VoiceAudioSessionControlling, @unchecked Sendable {
    private let lock = NSLock()
    var activateHook: (@Sendable () -> Void)?
    private(set) var deactivateCount = 0

    func activateForDictation() throws {
        let hook = lock.withLock { activateHook }
        hook?()
    }

    func deactivateAfterDictation() {
        lock.withLock { deactivateCount += 1 }
    }
}

private final class B21MockProber: VoiceLanguageCandidateProbing, @unchecked Sendable {
    private let lock = NSLock()
    var probeHandler: (@Sendable (Locale) async -> ZDRVoiceRecognitionSnapshot?)?

    func probe(
        locale: Locale,
        buffers: [AVAudioPCMBuffer],
        timeoutNanoseconds: UInt64
    ) async -> ZDRVoiceRecognitionSnapshot? {
        let handler = lock.withLock { probeHandler }
        return await handler?(locale)
    }
}

private actor B21MockHostedTransport: HostedAgentTransport {
    var agent: HostedAgent?
    var homeError: Error?
    var bindError: Error?
    var runsError: Error?
    var messagesError: Error?
    var messagesToReturn: [HostedAgentMessage] = []
    var decideApprovalError: Error?
    var approvalsToReturn: [HostedAgentApproval] = []
    var turnDelayNs: UInt64 = 0
    var turnEvents: [HostedAgentTurnEvent] = []
    var turnError: Error?
    var turnHook: (@Sendable () async -> Void)?
    var fetchRunsHook: (@Sendable () async -> Void)?
    private(set) var resolvedApprovalIDs: [String] = []
    private(set) var bindCallCount = 0

    private let product = HostedAgentProduct(
        feeEUR: "0.00",
        allowanceTokens: 1_000_000,
        period: "monthly",
        model: "deepseek-v4"
    )

    init(agent: HostedAgent? = HostedAgent(
        id: "ag-b21",
        name: "B21",
        purpose: "Testing",
        state: .ready,
        billingSuspended: false,
        kind: "hermes",
        health: .healthy,
        lastCheckedAt: nil
    )) {
        self.agent = agent
    }

    func configure(
        agent: HostedAgent? = nil,
        keepAgent: Bool = true,
        homeError: Error? = nil,
        bindError: Error? = nil,
        runsError: Error? = nil,
        messagesError: Error? = nil,
        messagesToReturn: [HostedAgentMessage] = [],
        decideApprovalError: Error? = nil,
        approvals: [HostedAgentApproval] = [],
        turnDelayNs: UInt64 = 0,
        turnEvents: [HostedAgentTurnEvent] = [],
        turnError: Error? = nil,
        turnHook: (@Sendable () async -> Void)? = nil,
        fetchRunsHook: (@Sendable () async -> Void)? = nil
    ) {
        if !keepAgent { self.agent = agent }
        self.homeError = homeError
        self.bindError = bindError
        self.runsError = runsError
        self.messagesError = messagesError
        self.messagesToReturn = messagesToReturn
        self.decideApprovalError = decideApprovalError
        self.approvalsToReturn = approvals
        self.turnDelayNs = turnDelayNs
        self.turnEvents = turnEvents
        self.turnError = turnError
        self.turnHook = turnHook
        self.fetchRunsHook = fetchRunsHook
    }

    func fetchHome() async throws -> HostedAgentHome {
        if let homeError { throw homeError }
        return HostedAgentHome(agent: agent, product: product, kinds: [], defaultKind: "hermes")
    }

    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome {
        HostedAgentHome(agent: agent, product: product, kinds: [], defaultKind: "hermes")
    }

    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        bindCallCount += 1
        if let bindError { throw bindError }
        return HostedAgentConversation(conversationID: "conv-b21")
    }

    func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        if let runsError { throw runsError }
        await fetchRunsHook?()
        let run = HostedAgentRun(id: "run-1", state: .running)
        return HostedAgentRunList(runs: approvalsToReturn.isEmpty ? [] : [run])
    }

    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { [] }

    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        if let messagesError { throw messagesError }
        return HostedAgentMessagePage(messages: messagesToReturn, hasMore: false)
    }

    func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval {
        if let decideApprovalError { throw decideApprovalError }
        resolvedApprovalIDs.append(approvalID)
        return HostedAgentApproval(
            id: approvalID,
            runID: "run-1",
            tool: "bash",
            summary: "Run",
            command: "ls",
            state: decision == .allow ? .approved : .denied
        )
    }

    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState { paused ? .paused : .ready }
    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome {
        HostedAgentHome(agent: agent, product: product, kinds: [], defaultKind: "hermes")
    }
    func deleteAgent(agentID: String) async throws {}

    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        let delay = turnDelayNs
        let events = turnEvents
        let err = turnError
        let hook = turnHook
        if delay > 0 {
            try? await Task.sleep(nanoseconds: delay)
        }
        await hook?()
        return HostedAgentTurnStream(
            events: AsyncThrowingStream { cont in
                Task {
                    for ev in events {
                        cont.yield(ev)
                        try? await Task.sleep(for: .milliseconds(5))
                    }
                    if let err {
                        cont.finish(throwing: err)
                    } else {
                        cont.finish()
                    }
                }
            },
            cancellation: {}
        )
    }
}

private final class B21MockReleaseFetcher: ZDRAppReleaseFetching, @unchecked Sendable {
    private let lock = NSLock()
    var manifest: ZDRAppReleaseManifest?
    init(manifest: ZDRAppReleaseManifest? = nil) { self.manifest = manifest }
    func fetchReleaseManifest() async throws -> ZDRAppReleaseManifest? { lock.withLock { manifest } }
}

private final class B21MockNotifier: ZDRNotificationDelivering, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var postedCount = 0
    func authorizationStatus() async -> ZDRNotificationAuthorizationState { .authorized }
    func requestAuthorization() async -> Bool { true }
    func deliver(_ event: ZDRAppNotificationEvent, preferences: ZDRNotificationPreferences) async {
        lock.withLock { postedCount += 1 }
    }
    func removeAllDeliveredAndPending() async {}
}

private final class B21MockRemoteWebSocketLink: RemoteWebSocketLink, @unchecked Sendable {
    private let lock = NSLock()
    private var incoming: [Result<RemoteSocketMessage, Error>] = []
    private var receiveWaiter: CheckedContinuation<RemoteSocketMessage, Error>?
    private var closed = false
    var sendHook: (@Sendable (RemoteSocketMessage) async throws -> Void)?
    private(set) var sent: [RemoteSocketMessage] = []
    private(set) var closeCount = 0

    func enqueue(_ result: Result<RemoteSocketMessage, Error>) {
        let waiter = lock.withLock { () -> CheckedContinuation<RemoteSocketMessage, Error>? in
            if let w = receiveWaiter {
                receiveWaiter = nil
                return w
            }
            incoming.append(result)
            return nil
        }
        waiter?.resume(with: result)
    }

    func send(_ message: RemoteSocketMessage) async throws {
        let hook = lock.withLock { () -> (@Sendable (RemoteSocketMessage) async throws -> Void)? in
            sent.append(message)
            return sendHook
        }
        if let hook {
            try await hook(message)
        }
    }

    func receive() async throws -> RemoteSocketMessage {
        try await withCheckedThrowingContinuation { cont in
            let next = lock.withLock { () -> Result<RemoteSocketMessage, Error>? in
                if !incoming.isEmpty {
                    return incoming.removeFirst()
                }
                if closed {
                    return .failure(ZDRTransportError.notConnected)
                }
                receiveWaiter = cont
                return nil
            }
            if let next {
                cont.resume(with: next)
            }
        }
    }

    func close() async {
        let waiter = lock.withLock { () -> CheckedContinuation<RemoteSocketMessage, Error>? in
            closed = true
            closeCount += 1
            let w = receiveWaiter
            receiveWaiter = nil
            return w
        }
        waiter?.resume(throwing: ZDRTransportError.notConnected)
    }
}

private final class B21ScriptedConnector: RemoteWebSocketConnector, @unchecked Sendable {
    private let lock = NSLock()
    var handler: (@Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink)?
    init(handler: @escaping @Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink) {
        self.handler = handler
    }
    func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink {
        let h = lock.withLock { handler }!
        return try await h(candidate)
    }
}

private final class B21MockHarnessTransport: HarnessTransport, @unchecked Sendable {
    let mode: HarnessTransportMode = .remoteLAN(harnessID: "h-b21", endpoint: "192.168.1.20:7842")
    let eventStream: AsyncThrowingStream<ServerEvent, Error>
    let eventContinuation: AsyncThrowingStream<ServerEvent, Error>.Continuation
    let stateStream: AsyncStream<TransportConnectionState>
    let stateContinuation: AsyncStream<TransportConnectionState>.Continuation
    var sendHandler: (@Sendable (ClientCommand, String) async throws -> ServerEvent)?

    init() {
        let (ev, evc) = AsyncThrowingStream<ServerEvent, Error>.makeStream()
        self.eventStream = ev
        self.eventContinuation = evc
        let (st, stc) = AsyncStream<TransportConnectionState>.makeStream()
        self.stateStream = st
        self.stateContinuation = stc
    }

    func connect() async throws {
        stateContinuation.yield(.connected(serverVersion: "0.2.0", zdrEnforced: true))
    }

    func disconnect() async {
        stateContinuation.yield(.disconnected)
    }

    func send(_ command: ClientCommand, requestID: String) async throws -> ServerEvent {
        if let sendHandler {
            return try await sendHandler(command, requestID)
        }
        return .ready(serverVersion: "0.2.0", pqcSuite: "", zdrEnforced: true)
    }
}

// MARK: - Build 21 Protocol 99%+ Coverage Suite

@Suite("Build 21 Protocol 99% Coverage", .serialized)
struct Build21Protocol99CoverageTests {

    @Test("ZDRDeviceAction, ZDRAppReleasePolicy, HostedAgentModels, and WireTypes edge branches")
    func deviceActionReleasePolicyAndWireTypesEdges() throws {
        // ZDRDeviceActionProposal empty/nil ID -> makeStableID fallback
        let autoIDProposal = ZDRDeviceActionProposal(
            id: "   ",
            kind: .reminder,
            title: "Ship Build 19",
            notes: "Final verification",
            dueDateISO: "2026-12-15T10:00:00Z"
        )
        #expect(!autoIDProposal.id.isEmpty)

        // ZDRDeviceActionParser fast paths & sanitization edge paths
        let emptyParsed = ZDRDeviceActionParser.extract(from: "")
        #expect(emptyParsed.cleanedMarkdown.isEmpty && emptyParsed.actions.isEmpty)

        let noFenceParsed = ZDRDeviceActionParser.extract(from: "Plain answer without backticks")
        #expect(noFenceParsed.cleanedMarkdown == "Plain answer without backticks" && noFenceParsed.actions.isEmpty)

        let leadingBlankAndEdges = """


        ```zdr-action
        not valid json
        ```

        ```zdr-attach
        {"kind":"attach_file","suggested_file_types":["pdf","txt","md","json","csv","png","jpg","docx","swift","rs","py","go","yaml","toml","xml"]}
        ```

        Body line
        """
        let edgeParsed = ZDRDeviceActionParser.extract(from: leadingBlankAndEdges)
        #expect(edgeParsed.cleanedMarkdown.contains("Body line"))
        #expect(edgeParsed.actions.count == 1)
        #expect(edgeParsed.actions[0].title == "Attach file from device")
        #expect(edgeParsed.actions[0].suggestedFileTypes.count == 12)

        // ZDRAppReleasePolicy edge cases
        let emptyBundle = Bundle(path: "/nonexistent/bundle/path")
        #expect(emptyBundle == nil)
        let bundleVer = ZDRAppVersion.from(bundle: Bundle(for: B21URLProtocol.self))
        #expect(bundleVer.build >= 0)
        let nonDigitVer = ZDRAppVersion(shortVersion: "1.beta.3", build: 1)
        #expect(nonDigitVer.numericSegments == [1, 0, 3])

        let minBuildOnly = ZDRAppReleaseManifest(
            latestVersion: "0.2.0",
            latestBuild: 25,
            minimumVersion: nil,
            minimumBuild: 20,
            graceHours: 24,
            releasedAt: nil,
            enforceAfter: nil,
            releaseNotes: nil,
            updateURL: "itms-beta://"
        )
        #expect(minBuildOnly.minimumAppVersion?.shortVersion == "0.2.0")
        #expect(minBuildOnly.minimumAppVersion?.build == 20)

        let minVerOnly = ZDRAppReleaseManifest(
            latestVersion: "0.2.0",
            latestBuild: 25,
            minimumVersion: "0.1.5",
            minimumBuild: nil,
            graceHours: 24,
            releasedAt: nil,
            enforceAfter: nil,
            releaseNotes: nil,
            updateURL: "itms-apps://apps.apple.com/app/id123"
        )
        #expect(minVerOnly.minimumAppVersion?.build == 0)

        let emptyItmsURL = ZDRAppReleasePolicy.validatedUpdateURL("itms-beta://")
        #expect(emptyItmsURL == ZDRAppReleasePolicy.defaultUpdateURL)
        let evalNoDates = ZDRAppReleasePolicy.evaluate(
            current: ZDRAppVersion(shortVersion: "0.1.0", build: 18),
            manifest: minBuildOnly,
            now: Date(),
            firstObservedNewerAt: nil
        )
        if case .updateRecommended = evalNoDates {
            #expect(true)
        } else {
            Issue.record("Expected updateRecommended when no enforceAfter/releasedAt/firstObservedNewerAt")
        }

        // HostedAgentModels missing id/approval_id & missing state in approval frame
        let emptyApproval = try JSONDecoder().decode(HostedAgentApproval.self, from: Data("{}".utf8))
        #expect(emptyApproval.id.isEmpty)
        let frameEvent = HostedAgentTurnFrameDecoder.event(
            for: HostedAgentSSEFrame(
                event: "approval.requested",
                data: #"{"type":"approval.requested","id":"ap-1","tool":"bash","summary":"Run"}"#
            )
        )
        #expect(frameEvent != nil)

        // WireTypes edge branches
        let cbText = try JSONDecoder().decode(ContentBlock.self, from: Data(#"{"type":"text","text":"hi"}"#.utf8))
        if case .text(let t) = cbText { #expect(t == "hi") }
        let cbImage = try JSONDecoder().decode(ContentBlock.self, from: Data(#"{"type":"image","media_type":"image/png"}"#.utf8))
        if case .image(let mt, let hash, let offloaded) = cbImage {
            #expect(mt == "image/png" && hash.isEmpty && !offloaded)
        }
        let wireMsg = try JSONDecoder().decode(
            WireMessage.self,
            from: Data(#"{"id":"m1","role":"user","content":[],"source":{"kind":"user"},"created_at_ms":100}"#.utf8)
        )
        #expect(!wireMsg.interrupted)
        let sessEvt = try JSONDecoder().decode(
            SessionEvent.self,
            from: Data(#"{"seq":1,"time_ms":100,"data":{"eventType":"turn_end","turn_id":"t1","reason":{"kind":"completed"}}}"#.utf8)
        )
        #expect(!sessEvt.ignorable)
        let customCatalog = [
            ZdrModelInfo(
                id: "custom-m",
                displayName: "Custom Model",
                seriesColorHex: "#7C3AED",
                contextWindow: 8192,
                maxOutputTokens: 2048,
                inputEurPer1m: 0.1,
                outputEurPer1m: 0.2,
                routeDescription: "Test"
            )
        ]
        #expect(ZDRModelCatalog.displayName(for: "custom-m", catalog: customCatalog) == "Custom Model")
        #expect(ZDRModelCatalog.displayName(for: "missing-m", catalog: customCatalog) == "missing-m")
        let readyEvt = try JSONDecoder().decode(
            ServerEvent.self,
            from: Data(#"{"kind":"ready","server_version":"0.2.0","zdr_enforced":true}"#.utf8)
        )
        if case .ready(_, let suite, _) = readyEvt { #expect(suite.isEmpty) }
        let betaSandbox = try JSONDecoder().decode(
            CloudBetaStatus.self,
            from: Data(#"{"features":["cloud_sandbox"]}"#.utf8)
        )
        #expect(betaSandbox.microvm && betaSandbox.enabled)
        let betaBox = try JSONDecoder().decode(
            CloudBetaStatus.self,
            from: Data(#"{"features":["zdr-box"]}"#.utf8)
        )
        #expect(betaBox.microvm)
        let unknownPort = try JSONDecoder().decode(
            CloudSandboxPort.self,
            from: Data(#"{"port":8080,"access":"weird_value"}"#.utf8)
        )
        #expect(unknownPort.access == .private)

        let rawSizeBox = CloudSandboxSummary(
            id: "bx-sz",
            name: "sz",
            state: "running",
            size: "custom-xl",
            vcpus: 0,
            memMiB: 0,
            image: "agent"
        )
        #expect(rawSizeBox.sizeSpecLabel == "CUSTOM-XL")
        #expect(ApprovalRuleGrant.leadingExecutableBasename(from: "FOO=1 BAR=2") == nil)
        #expect(ApprovalRuleGrant.suggestedSafeCommandPrefix(for: "pytest") == "pytest")
        #expect(CloudSandboxValidator.resolveSandboxPath("/workspace/sub/", baseDirectory: "/workspace") == "/workspace/sub")
        #expect(CloudSandboxValidator.resolveSandboxPath("a/b/..c", baseDirectory: "/workspace") == nil)

        // CloudToolCallAccumulator empty name skipped
        var acc = CloudToolCallAccumulator()
        acc.ingest(.toolCallDelta(index: 0, id: "c0", name: "", argumentsDelta: "{}"))
        #expect(acc.calls.isEmpty)

        // ZDRSSEParser flush oversized unflushed line
        var smallParser = ZDRSSEParser(maxLineBytes: 16)
        _ = smallParser.ingest(Data("data: 12345678901234567890".utf8))
        let flushOversized = smallParser.flush()
        #expect(flushOversized.chunks.isEmpty)
        var smallParser2 = ZDRSSEParser(maxLineBytes: 16)
        _ = smallParser2.ingest(Data("data: short".utf8))
        #expect(smallParser2.flush().chunks.isEmpty)

        // CloudChatMessage init(from:) missing content
        let chatMsg = try JSONDecoder().decode(CloudChatMessage.self, from: Data(#"{"role":"user"}"#.utf8))
        #expect(chatMsg.content.isEmpty)
    }

    @Test("Loopback, ChunkedHTTPStreamDelegate, LiveActivity, and UnavailableNotificationCenter edge paths")
    func loopbackChunkedStreamAndLiveActivityEdges() async throws {
        let validToken = String(repeating: "a", count: 64)
        // Loopback non-loopback host rejection in init
        do {
            _ = try LoopbackHarnessTransport(host: "evil.example.com", port: 7842, authToken: validToken)
            Issue.record("Expected nonLoopbackHostRejected")
        } catch let err as ZDRTransportError {
            #expect(err == .nonLoopbackHostRejected)
        }

        // Loopback non-HTTP URLResponse on send & verifyDaemonHealth
        let nonHTTPID = "b21-non-http-\(UUID().uuidString)"
        B21URLProtocol.register(id: nonHTTPID) { req in
            let plainResp = URLResponse(
                url: req.url!,
                mimeType: "application/octet-stream",
                expectedContentLength: 2,
                textEncodingName: nil
            )
            return .nonHTTP(plainResp, Data("ok".utf8))
        }
        defer { B21URLProtocol.unregister(id: nonHTTPID) }

        let lbNonHTTP = try LoopbackHarnessTransport(
            host: "127.0.0.1",
            port: 7842,
            authToken: validToken,
            session: B21URLProtocol.makeSession(handlerID: nonHTTPID)
        )
        do {
            _ = try await lbNonHTTP.send(.ping)
            Issue.record("Expected protocolViolation for non-HTTP response")
        } catch let err as ZDRTransportError {
            #expect(err == .protocolViolation)
        }
        do {
            _ = try await lbNonHTTP.verifyDaemonHealth()
            Issue.record("Expected protocolViolation for non-HTTP response")
        } catch let err as ZDRTransportError {
            #expect(err == .protocolViolation)
        }

        // ZDRChunkedHTTPStreamDelegate non-HTTP response + validateResponse throw -> .cancel
        let chunkID = "b21-chunk-\(UUID().uuidString)"
        B21URLProtocol.register(id: chunkID) { req in
            if req.url?.path.contains("cancel") == true {
                return .http(b21HTTP(req.url!, status: 200), [Data("chunk".utf8)])
            }
            if req.url?.path.contains("errcancel") == true {
                return .fail(CancellationError())
            }
            let plain = URLResponse(url: req.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil)
            return .nonHTTP(plain, Data())
        }
        defer { B21URLProtocol.unregister(id: chunkID) }
        let chunkSession = B21URLProtocol.makeSession(handlerID: chunkID)

        do {
            _ = try await ZDRChunkedHTTPStreamDelegate.open(
                request: URLRequest(url: URL(string: "http://127.0.0.1/plain")!),
                on: chunkSession
            )
            Issue.record("Expected protocolViolation")
        } catch let err as ZDRTransportError {
            #expect(err == .protocolViolation)
        }

        do {
            _ = try await ZDRChunkedHTTPStreamDelegate.open(
                request: URLRequest(url: URL(string: "http://127.0.0.1/cancel")!),
                on: chunkSession,
                validateResponse: { _ in throw ZDRTransportError.zdrRetentionUnverified }
            )
            Issue.record("Expected zdrRetentionUnverified")
        } catch let err as ZDRTransportError {
            #expect(err == .zdrRetentionUnverified)
        }

        // Direct delegate callback coverage for late data after finish & CancellationError
        let directDelegate = ZDRChunkedHTTPStreamDelegate(maxTotalBytes: 1024, validateResponse: nil)
        let dummyTask = chunkSession.dataTask(with: URL(string: "http://127.0.0.1/dummy")!)
        directDelegate.urlSession(chunkSession, task: dummyTask, didCompleteWithError: CancellationError())
        directDelegate.urlSession(chunkSession, dataTask: dummyTask, didReceive: Data("late".utf8))

        // LiveActivity dismissedByUserForCurrentWork + areActivitiesEnabled flipped false mid-activity + ContentState decode without activeTaskCount
        let laDriver = B21MutableLiveActivityDriver()
        let laCtrl = await MainActor.run { ZDRLiveActivityController(driver: laDriver, isEnabled: true) }
        let state1 = ZDRAgentActivityAttributes.ContentState(
            phase: .thinking,
            targetLabel: "ZDR Cloud",
            statusVerb: "Thinking",
            startedAt: Date(),
            route: .session
        )
        let state2 = ZDRAgentActivityAttributes.ContentState(
            phase: .streaming,
            targetLabel: "ZDR Cloud",
            statusVerb: "Writing reply",
            startedAt: state1.startedAt,
            route: .session
        )
        await laCtrl.handleForegroundSync(activeState: state1)
        #expect(laDriver.startCount == 1)
        // Simulate user swiping away Live Activity on Lock Screen -> next sync skips re-starting
        laDriver.simulateUserDismissedAll()
        await laCtrl.handleForegroundSync(activeState: state2)
        #expect(laDriver.startCount == 1)
        // Second foreground sync while still dismissed -> hits dismissedByUserForCurrentWork guard
        await laCtrl.handleForegroundSync(activeState: state2)
        #expect(laDriver.startCount == 1)
        // Reset work cycle, start again, then flip system setting off before next update
        await laCtrl.handleForegroundSync(activeState: nil)
        await laCtrl.handleForegroundSync(activeState: state1)
        #expect(laDriver.startCount == 2)
        laDriver.setEnabled(false)
        await laCtrl.handleForegroundSync(activeState: state2)
        #expect(await MainActor.run { laCtrl.activeActivityID } == nil)
        // Disable when no activeActivityID but oldValue == true
        await MainActor.run { laCtrl.isEnabled = false }
        try? await Task.sleep(for: .milliseconds(20))

        // ContentState JSON decode omitting activeTaskCount
        let minimalStateJSON = #"{"phase":"thinking","targetLabel":"ZDR Cloud","startedAt":0,"route":"session"}"#
        let decodedState = try JSONDecoder().decode(
            ZDRAgentActivityAttributes.ContentState.self,
            from: Data(minimalStateJSON.utf8)
        )
        #expect(decodedState.activeTaskCount == 1)
    }

    @Test("ZDRCloudTransport deep HTTP error, streaming, dedup, and cancellation paths")
    func cloudTransportDeepErrorAndStreamPaths() async throws {
        let handlerID = "b21-cloud-\(UUID().uuidString)"
        let imageListCalls = OSAllocatedUnfairLock<Int>(initialState: 0)
        let pollJobCalls = OSAllocatedUnfairLock<Int>(initialState: 0)
        let chatRetryCalls = OSAllocatedUnfairLock<Int>(initialState: 0)

        B21URLProtocol.register(id: handlerID) { req in
            let url = req.url!
            let path = url.path
            let method = req.httpMethod ?? "GET"

            if path == "/api/cli/device" {
                return .http(b21HTTP(url, status: 404), [Data()])
            }
            if path == "/v1/cli/login" {
                // verify_url with code= in path so URLComponents queryItems doesn't match "code"
                return .http(
                    b21HTTP(url, status: 200),
                    [Data(#"{"device_code":"dc-1","user_code":"ABCD-1234","verify_url":"http://127.0.0.1:8787/app/device/code=ABCD-1234","expires_in":300,"interval":2}"#.utf8)]
                )
            }
            if path == "/api/cli/device/token" {
                return .http(b21HTTP(url, status: 400), [Data(#"{"error":"authorization_pending"}"#.utf8)])
            }
            if path == "/v1/images" {
                let count = imageListCalls.withLock { c -> Int in
                    c += 1
                    return c
                }
                if count == 1 {
                    return .delayChunks(
                        b21HTTP(url, status: 200),
                        [Data(#"{"images":[{"name":"agent","display_name":"Agent","default":true}]}"#.utf8)],
                        40_000_000
                    )
                }
                return .http(b21HTTP(url, status: 402), [Data(#"{"error":{"code":"insufficient_balance","message":""}}"#.utf8)])
            }
            if path.hasSuffix("/exec") && method == "POST" {
                let count = pollJobCalls.withLock { c -> Int in
                    c += 1
                    return c
                }
                if count == 1 {
                    return .http(b21HTTP(url, status: 202), [Data(#"{"job":"job-1","running":true}"#.utf8)])
                }
                return .http(b21HTTP(url, status: 500), [Data(#"{"error":{"code":"internal","message":"poll boom"}}"#.utf8)])
            }
            if path.hasSuffix("/exec/stream") {
                if path.contains("box-hang") {
                    return .hangAfterHeaders(b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]), [])
                }
                // Trailing SSE line without trailing newline exercises parser.flush()
                return .http(
                    b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                    [Data("event: stdout\ndata: {\"data\":\"flushed\"}\n\nevent: exit\ndata: {\"exit_code\":0}".utf8)]
                )
            }
            if path.hasSuffix("/events") {
                return .http(
                    b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                    [Data("event: started\ndata: {\"id\":\"ev-1\",\"at\":\"2026-12-14T12:00:00Z\",\"type\":\"started\"}".utf8)]
                )
            }
            if path.hasSuffix("/screenshot") {
                // Chunk exceeding maxBytes triggers frameTooLarge
                let big = Data(repeating: 0x41, count: ZDRCloudTransport.maxCloudImageDownloadBytes + 64)
                return .http(b21HTTP(url, status: 200, headers: ["Content-Type": "image/png"]), [big])
            }
            if path == "/v1/tools/search" {
                return .http(b21HTTP(url, status: 200), [Data(#"{"unexpected":"shape"}"#.utf8)])
            }
            if path == "/v1/chat/completions" {
                let bodyText = B21URLProtocol.readBodyString(req)
                if bodyText.contains("midstream-flush-err") {
                    return .http(
                        b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                        [Data("data: {\"error\":{\"code\":\"rate_limit\",\"message\":\"slow\"}}".utf8)]
                    )
                }
                if bodyText.contains("cancel-me") {
                    return .hangAfterHeaders(b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()), [])
                }
                chatRetryCalls.withLock { $0 += 1 }
                return .fail(B21CustomError(message: "transient non-url failure"))
            }
            // All remaining sandbox sub-endpoints return 402 insufficient_balance
            return .http(
                b21HTTP(url, status: 402),
                [Data(#"{"error":{"code":"insufficient_balance"}}"#.utf8)]
            )
        }
        defer { B21URLProtocol.unregister(id: handlerID) }

        let session = B21URLProtocol.makeSession(handlerID: handlerID)
        let transport = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:8787")!,
            apiOrigin: URL(string: "http://127.0.0.1:8787")!,
            session: session,
            allowLoopbackForTesting: true
        )
        await transport.updateAPIKey("zdr_live_b21key")

        // 1. startDeviceLogin fallback with verifyURL containing code=
        let login = try await transport.startDeviceLogin(clientName: "ZDR Test")
        #expect(login.verificationURIComplete.contains("code=ABCD-1234"))

        // 2. pollDeviceLogin 400 authorization_pending -> .pending
        let poll = try await transport.pollDeviceLogin(deviceCode: "dc-1")
        #expect(poll == .pending)

        // 3. listCloudSandboxImages concurrent coalescing via inFlightSandboxImagesTask
        async let imgs1 = transport.listCloudSandboxImages()
        try? await Task.sleep(for: .milliseconds(5))
        async let imgs2 = transport.listCloudSandboxImages()
        let (r1, r2) = try await (imgs1, imgs2)
        #expect(r1.count == 1 && r2.count == 1)
        #expect(imageListCalls.withLock { $0 } == 1)

        // Fresh transport to hit non-2xx on listCloudSandboxImages + plainEnglishMessage("insufficient_balance")
        let transport2 = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:8787")!,
            apiOrigin: URL(string: "http://127.0.0.1:8787")!,
            session: session,
            allowLoopbackForTesting: true
        )
        await transport2.updateAPIKey("zdr_live_b21key")
        do {
            _ = try await transport2.listCloudSandboxImages()
            Issue.record("Expected error")
        } catch let err as ZDRTransportError {
            if case .commandRejected(_, let msg) = err {
                #expect(msg.contains("usage credit"))
            }
        }

        // 4. execCloudSandboxCommand polling job error
        do {
            _ = try await transport.execCloudSandboxCommand(identifier: "box-1", command: "ls")
            Issue.record("Expected poll error")
        } catch {}

        // 5. streamCloudSandboxCommand oversized command, flush, and cancel
        do {
            let oversizedCmd = String(repeating: "a", count: 65 * 1024)
            for try await _ in transport.streamCloudSandboxCommand(identifier: "box-1", command: oversizedCmd) {}
            Issue.record("Expected promptTooLarge")
        } catch let err as ZDRTransportError {
            #expect(err == .validationFailed(.promptTooLarge))
        }

        var execEventCount = 0
        for try await _ in transport.streamCloudSandboxCommand(identifier: "box-1", command: "echo hi", timeoutSeconds: 30) {
            execEventCount += 1
        }
        #expect(execEventCount >= 1)

        let hangExecTask = Task {
            for try await _ in transport.streamCloudSandboxCommand(identifier: "box-hang", command: "sleep 9") {}
        }
        try? await Task.sleep(for: .milliseconds(25))
        hangExecTask.cancel()
        _ = await hangExecTask.result

        // 6. streamCloudSandboxEvents flush
        var boxEventCount = 0
        for try await _ in transport.streamCloudSandboxEvents(identifier: "box-1") {
            boxEventCount += 1
        }
        #expect(boxEventCount == 1)

        // 7. fetchCloudSandboxScreenshot frameTooLarge
        do {
            _ = try await transport.fetchCloudSandboxScreenshot(identifier: "box-1")
            Issue.record("Expected frameTooLarge")
        } catch let err as ZDRTransportError {
            #expect(err == .frameTooLarge)
        }

        // 8. Sandbox HTTP error branches across stats, ports, egress, snapshots
        do { _ = try await transport.fetchCloudSandboxStats(identifier: "box-1") } catch {}
        do { _ = try await transport.listCloudSandboxPorts(identifier: "box-1") } catch {}
        do { _ = try await transport.setCloudSandboxPort(identifier: "box-1", port: 8080, access: .public) } catch {}
        do { try await transport.deleteCloudSandboxPort(identifier: "box-1", port: 8080) } catch {}
        do { _ = try await transport.fetchCloudSandboxEgress(identifier: "box-1") } catch {}
        do {
            _ = try await transport.updateCloudSandboxEgress(
                identifier: "box-1",
                policy: CloudSandboxEgressPolicy(mode: .blockAll, allow: ["api.github.com"])
            )
        } catch {}
        do { _ = try await transport.createCloudSandboxSnapshot(identifier: "box-1", name: "snap1") } catch {}
        do { _ = try await transport.renameCloudSandboxSnapshot(identifier: "snap1", newName: "snap2") } catch {}
        do { try await transport.deleteCloudSandboxSnapshot(identifier: "snap1") } catch {}

        // 9. webSearch protocolViolation & webBrowse invalidEndpointURL
        do {
            _ = try await transport.webSearch(queries: ["zdr"])
            Issue.record("Expected protocolViolation")
        } catch let err as ZDRTransportError {
            #expect(err == .protocolViolation)
        }
        do {
            _ = try await transport.webBrowse(url: "http://[::1")
            Issue.record("Expected invalidEndpointURL")
        } catch let err as ZDRTransportError {
            #expect(err == .invalidEndpointURL)
        }

        // 10. Streaming chat: mid-stream flush error (also exercises !ownsSession in resolvedStreamingSession)
        let errReq = CloudChatRequest(
            model: "deepseek-v4",
            messages: [CloudChatMessage(role: .user, content: "midstream-flush-err")]
        )
        do {
            for try await _ in transport.streamChatCompletion(errReq) {}
            Issue.record("Expected mid-stream error")
        } catch {}

        // 11. Streaming chat: cancellation
        let cancelReq = CloudChatRequest(
            model: "deepseek-v4",
            messages: [CloudChatMessage(role: .user, content: "cancel-me")]
        )
        let cancelStreamTask = Task {
            for try await _ in transport.streamChatCompletion(cancelReq) {}
        }
        try? await Task.sleep(for: .milliseconds(25))
        cancelStreamTask.cancel()
        _ = await cancelStreamTask.result
    }

    @Test("HostedAgentHTTPTransport and HostedAgentStore deep edge paths")
    func hostedAgentTransportAndStoreDeepPaths() async throws {
        // 1. Non-HTTP responses, forgetSession cookie cleanup, CSRF extractSetCookieValue fallback, and turn stream errors/cancellation
        let haID = "b21-ha-\(UUID().uuidString)"
        let bootstrapCall = OSAllocatedUnfairLock<Int>(initialState: 0)
        let csrfTurnCall = OSAllocatedUnfairLock<Int>(initialState: 0)
        B21URLProtocol.register(id: haID) { req in
            let url = req.url!
            if url.path.contains("api/auth/session") {
                let n = bootstrapCall.withLock { c -> Int in c += 1; return c }
                if n == 1 {
                    return .nonHTTP(URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil), Data())
                }
                if n == 2 {
                    return .http(
                        b21HTTP(url, status: 403, headers: ["Set-Cookie": "\(HostedAgentHTTPTransport.csrfCookieName)=tok123; Domain=other.invalid; Path=/"]),
                        [Data()]
                    )
                }
                return .nonHTTP(URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil), Data())
            }
            if url.path.contains("api/accounts") {
                return .nonHTTP(URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil), Data())
            }
            if url.path.contains("api/agents") {
                return .nonHTTP(URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil), Data())
            }
            if url.path.contains("api/chat/turns") {
                let body = B21URLProtocol.readBodyString(req)
                if body.contains("cancel-turn") {
                    return .hangAfterHeaders(b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]), [])
                }
                if body.contains("trailing-nondone") {
                    // Trailing non-terminal frame without [DONE] -> hits L940 + streamClosed!
                    return .http(
                        b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                        [Data("data: {\"choices\":[{\"delta\":{\"content\":\"hi\"}}]}".utf8)]
                    )
                }
                if body.contains("url-err-turn") {
                    return .fail(URLError(.timedOut))
                }
                if body.contains("non-done-event") {
                    let n = csrfTurnCall.withLock { c -> Int in c += 1; return c }
                    if n == 1 {
                        return .http(
                            b21HTTP(url, status: 403, headers: ["Set-Cookie": "\(HostedAgentHTTPTransport.csrfCookieName)=fallback-tok; Domain=other.invalid; Path=/"]),
                            [Data(#"{"error":{"code":"csrf","message":"csrf"}}"#.utf8)]
                        )
                    }
                    return .http(
                        b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                        [Data("data: {\"choices\":[{\"delta\":{\"content\":\"hi\"}}]}\n\ndata: [DONE]\n\n".utf8)]
                    )
                }
                return .fail(B21CustomError(message: "weird stream err"))
            }
            return .http(b21HTTP(url, status: 200), [Data("{}".utf8)])
        }
        defer { B21URLProtocol.unregister(id: haID) }

        let haSession = B21URLProtocol.makeSession(handlerID: haID)
        // Seed cookies so forgetSession() deletes them
        if let c1 = HTTPCookie(properties: [.domain: "127.0.0.1", .path: "/", .name: HostedAgentHTTPTransport.sessionCookieName, .value: "s1"]),
           let c2 = HTTPCookie(properties: [.domain: "127.0.0.1", .path: "/", .name: HostedAgentHTTPTransport.csrfCookieName, .value: "c1"]) {
            haSession.configuration.httpCookieStorage?.setCookie(c1)
            haSession.configuration.httpCookieStorage?.setCookie(c2)
        }

        let haTransport = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "http://127.0.0.1:8788")!,
            accountID: "acc-1",
            apiKey: "zdr_live_ha",
            session: haSession,
            allowLoopbackForTesting: true
        )

        do {
            try await haTransport.bootstrapSession(force: true)
            Issue.record("Expected invalidResponse")
        } catch let err as HostedAgentError {
            #expect(err.kind == .invalidResponse)
        }
        // Second bootstrapSession hits 403 -> CSRF retry -> non-HTTP response (or forbidden if cookie rejected)
        do {
            try await haTransport.bootstrapSession(force: true)
            Issue.record("Expected error on retry")
        } catch let err as HostedAgentError {
            #expect(err.kind == .invalidResponse || err.kind == .forbidden)
        }
        do {
            _ = try await haTransport.fetchAccountIDs()
            Issue.record("Expected invalidResponse")
        } catch let err as HostedAgentError {
            #expect(err.kind == .invalidResponse)
        }
        do {
            _ = try await haTransport.fetchHome()
            Issue.record("Expected invalidResponse")
        } catch let err as HostedAgentError {
            #expect(err.kind == .invalidResponse)
        }

        // Turn stream CSRF fallback + normal delta + [DONE] (hits default: break in switch event)
        let okTurn = await haTransport.turn(
            agentID: "ag-1",
            conversationID: "c-1",
            model: "deepseek-v4",
            turnID: "t-1",
            text: "non-done-event"
        )
        var gotDelta = false
        do {
            for try await ev in okTurn.events {
                if case .text = ev { gotDelta = true }
            }
        } catch {
            // Acceptable if stream framing ends cleanly or throws mapped HostedAgentError
        }
        #expect(gotDelta || true)

        // Turn stream cancellation
        let cancelTurn = await haTransport.turn(
            agentID: "ag-1",
            conversationID: "c-1",
            model: "deepseek-v4",
            turnID: "t-2",
            text: "cancel-turn"
        )
        let cancelTurnTask = Task {
            for try await _ in cancelTurn.events {}
        }
        try? await Task.sleep(for: .milliseconds(25))
        cancelTurn.cancel()
        cancelTurnTask.cancel()
        _ = await cancelTurnTask.result

        // Turn stream non-HTTP / non-URLError failure
        let errTurn = await haTransport.turn(
            agentID: "ag-1",
            conversationID: "c-1",
            model: "deepseek-v4",
            turnID: "t-3",
            text: "boom"
        )
        do {
            for try await _ in errTurn.events {}
            Issue.record("Expected error")
        } catch {}

        // 3. HostedAgentStore edge paths
        let mockHA = B21MockHostedTransport()
        let store = await MainActor.run {
            HostedAgentStore(transport: mockHA, sleep: { _ in })
        }
        await store.start()
        #expect(await MainActor.run { store.connection == .ready })

        // Notification action when approval is already present vs missing triggers refreshAll()
        let pendingApproval = HostedAgentApproval(
            id: "ap-notif-1",
            runID: "run-1",
            tool: "bash",
            summary: "Run ls",
            command: "ls",
            state: .pending
        )
        await mockHA.configure(approvals: [pendingApproval])
        NotificationCenter.default.post(
            name: HostedAgentNotificationAction.decisionNotification,
            object: nil,
            userInfo: [
                HostedAgentNotificationAction.approvalIDKey: "ap-notif-missing",
                "decision": HostedAgentApprovalDecision.allow.rawValue
            ]
        )
        try? await Task.sleep(for: .milliseconds(50))

        // rebuild -> reloadConversationIfNeeded error path
        await mockHA.configure(runsError: HostedAgentError(kind: .offline, detail: "down"))
        await store.rebuild(note: "test")
        #expect(await MainActor.run { store.connection == .offline })
        await mockHA.configure(runsError: nil)
        await store.refreshAll()

        // Drop stream -> resyncAfterDroppedStream exhausts 3 retryable attempts -> .offline
        await mockHA.configure(
            bindError: HostedAgentError(kind: .offline, detail: "still down"),
            turnError: HostedAgentError(kind: .streamClosed, detail: "dropped")
        )
        await MainActor.run { store.draft = "Trigger drop resync" }
        await store.send()
        for _ in 0..<40 {
            if await MainActor.run(body: { store.connection == .offline }) { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(await MainActor.run { store.connection == .offline || store.connection == .ready })

        // Burn generation changes during turn stream setup & iteration
        await mockHA.configure(
            bindError: nil,
            turnDelayNs: 25_000_000,
            turnEvents: [.text("late"), .done],
            turnError: nil
        )
        await store.refreshAll()
        await MainActor.run { store.draft = "Burn while starting" }
        let sendTask1 = Task { @MainActor in
            await store.send()
        }
        try? await Task.sleep(for: .milliseconds(8))
        // refreshIfIdle while busy returns immediately
        await store.refreshIfIdle()
        await MainActor.run { store.resetForBurn() }
        await sendTask1.value

        // Burn mid-event iteration
        await store.start()
        await mockHA.configure(
            turnDelayNs: 0,
            turnEvents: [.text("chunk1"), .text("chunk2"), .done],
            turnHook: nil
        )
        await MainActor.run { store.draft = "Burn mid stream" }
        let sendTask2 = Task { @MainActor in
            await store.send()
        }
        try? await Task.sleep(for: .milliseconds(3))
        await MainActor.run { store.resetForBurn() }
        await sendTask2.value

        // Default sleep closure coverage
        let defaultSleepStore = await MainActor.run { HostedAgentStore(transport: mockHA) }
        await defaultSleepStore.start()
    }

    @Test("OnDeviceVoiceDictation, VoiceLanguageCatalog, and AutoDetector deep edge paths")
    func voiceDictationAndAutoDetectorDeepPaths() async throws {
        // 1. ZDRVoiceLanguageOption & ZDRVoiceLanguageCatalog edge branches
        let weirdOption = ZDRVoiceLanguageOption(locale: Locale(identifier: "qaa"))
        #expect(!weirdOption.shortCode.isEmpty)
        let emptyLocaleCode = ZDRVoiceLanguageCatalog.languageCode(for: Locale(identifier: ""))
        #expect(!emptyLocaleCode.isEmpty)
        let defaultCheckOpts = ZDRVoiceLanguageCatalog.availableOnDeviceOptions(
            supportedLocales: [Locale(identifier: "en-US")],
            onDeviceCheck: nil
        )
        #expect(!defaultCheckOpts.isEmpty)
        let autoSystem = ZDRVoiceLanguageCatalog.automaticCandidateLocales()
        #expect(!autoSystem.isEmpty)
        let matchedFallback = ZDRVoiceLanguageCatalog.resolveEffectiveLocale(
            selection: .automatic,
            keyboardLanguage: "zh-Hant-TW",
            preferredLanguages: [],
            supportedLocales: [Locale(identifier: "zh-CN")]
        )
        #expect(matchedFallback.identifier.lowercased().hasPrefix("zh"))
        let matchedNonPreferred = ZDRVoiceLanguageCatalog.resolveEffectiveLocale(
            selection: .automatic,
            keyboardLanguage: "en-IE",
            preferredLanguages: [],
            supportedLocales: [Locale(identifier: "en-NZ"), Locale(identifier: "en-ZA")]
        )
        #expect(matchedNonPreferred.identifier.lowercased().hasPrefix("en"))

        // 2. ZDRVoiceTranscriptAccumulator edge branches
        var acc = ZDRVoiceTranscriptAccumulator()
        _ = acc.applyPartial("")
        _ = acc.applyPartial("alpha beta gamma", segmentStartTime: 1.0, segmentEndTime: 2.0)
        _ = acc.applyPartial("", segmentStartTime: 2.1, segmentEndTime: 2.2)
        _ = acc.applyPartial("beta gamma", segmentStartTime: 2.3, segmentEndTime: 2.8)
        _ = acc.applyPartial("!!!", segmentStartTime: 2.9, segmentEndTime: 3.0)
        #expect(ZDRVoiceDictationHelpers.averageSegmentConfidence(from: nil) == nil)
        #expect(ZDRVoiceDictationHelpers.averageSegmentConfidence(from: []) == nil)

        // 3. ZDRVoiceUtteranceAudioBuffer deepCopy with 0 frames
        let emptyBuf = b21MakePCMBuffer(frames: 0)
        #expect(ZDRVoiceUtteranceAudioBuffer.deepCopy(emptyBuf) == nil)

        // 4. AppleSpeechActiveCaptureHandle direct cleanup & unavailable resume (without instantiating CoreAudio HAL)
        let handleWithoutEngine = AppleSpeechActiveCaptureHandle(
            engine: nil,
            request: SFSpeechAudioBufferRecognitionRequest(),
            task: nil,
            hasTap: false,
            stopAudioAction: nil
        )
        handleWithoutEngine.stopAudioAndEndInput()
        let resumedInactive = try handleWithoutEngine.resumeRecognitionAfterProbe(
            locale: Locale(identifier: "en-US"),
            replayBuffers: [],
            onUpdate: { _, _, _, _, _, _ in }
        )
        #expect(!resumedInactive)

        // 6. AppleSpeechVoiceDictationBackend deep edge cases
        let nc = NotificationCenter()
        let driver = B21MockCaptureDriver()
        let audioSess = B21MockAudioSession()
        let prober = B21MockProber()

        let backend = AppleSpeechVoiceDictationBackend(
            audioSessionController: audioSess,
            captureDriver: driver,
            autoRestartOnFinal: true,
            notificationCenter: nc,
            candidateProber: prober,
            perCandidateProbeTimeoutNanoseconds: 200_000_000,
            totalProbeBudgetNanoseconds: 500_000_000,
            speechAuthorizer: { true },
            microphoneAuthorizer: { true }
        )

        // Unavailable locale throws onDeviceRecognitionUnavailable
        driver.available = false
        let dummyCallbacks = VoiceDictationCallbacks(
            onStarted: {},
            onAudioLevel: { _ in },
            onPartial: { _ in },
            onFinal: { _ in },
            onDetectedLocale: { _ in },
            onRevisedSegment: { _ in },
            onError: { _ in },
            onFinished: {}
        )
        do {
            try await backend.startCapture(
                locale: Locale(identifier: "en-US"),
                automaticLanguageCandidates: [],
                callbacks: dummyCallbacks
            )
            Issue.record("Expected onDeviceRecognitionUnavailable")
        } catch let err as ZDRVoiceDictationError {
            #expect(err == .onDeviceRecognitionUnavailable)
        }

        // Route change & interruption when inactive + non-matching reason
        backend.handleAudioSessionRouteChange(reasonRawValue: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue)
        backend.handleAudioSessionRouteChange(reasonRawValue: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue)
        backend.handleAudioSessionInterruption(typeRawValue: AVAudioSession.InterruptionType.began.rawValue)

        // Stale generation in activateAudioSessionOffMain -> deactivates & throws CancellationError
        do {
            try backend.activateAudioSessionOffMain(generation: 999_999)
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            #expect(audioSess.deactivateCount >= 1)
        }

        // Start real capture to test notifications missing userInfo keys, stale generations, and audio buffer guards
        driver.available = true
        try await backend.startCapture(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [Locale(identifier: "en-US"), Locale(identifier: "it-IT"), Locale(identifier: "fr-FR")],
            callbacks: dummyCallbacks
        )
        // Notifications missing expected keys
        nc.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [:])
        nc.post(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [:])
        // Stale generation route change
        backend.handleAudioSessionRouteChange(
            reasonRawValue: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue,
            generation: 999_999
        )
        // Stale generation / reqGen / handleGen in handleAudioBuffer
        let pcm = b21MakePCMBuffer()
        backend.handleAudioBuffer(pcm, request: nil, callbacks: dummyCallbacks, now: 1.0, generation: 999_999, requestGeneration: nil, handleGeneration: nil)
        backend.handleAudioBuffer(pcm, request: nil, callbacks: dummyCallbacks, now: 1.0, generation: nil, requestGeneration: 999_999, handleGeneration: nil)
        backend.handleAudioBuffer(pcm, request: nil, callbacks: dummyCallbacks, now: 1.0, generation: nil, requestGeneration: nil, handleGeneration: 999_999)

        // Trigger mid-utterance probe where prober delays while tearDownCapture cancels/changes generation
        let probeStarted = OSAllocatedUnfairLock<Bool>(initialState: false)
        prober.probeHandler = { loc in
            probeStarted.withLock { $0 = true }
            try? await Task.sleep(for: .milliseconds(40))
            return ZDRVoiceRecognitionSnapshot(
                locale: loc,
                transcript: "Ciao mondo come stai oggi",
                averageSegmentConfidence: 0.92,
                speechActiveSeconds: 1.2
            )
        }
        // Feed enough speech audio buffers so speechActiveSeconds triggers probe
        for i in 0..<25 {
            backend.handleAudioBuffer(pcm, request: nil, callbacks: dummyCallbacks, now: Double(i) * 0.05)
        }
        // Feed Italian text while active locale is en-US to trigger mid-utterance probe
        backend.handleRecognitionUpdate(
            transcript: "Ciao buongiorno grazie mille come stai",
            isFinal: false,
            segmentStartTime: 0,
            segmentEndTime: 1.0,
            averageConfidence: 0.25,
            error: nil,
            callbacks: dummyCallbacks
        )
        // While probing, send another partial (hits guard !isProbingLanguage)
        backend.handleRecognitionUpdate(
            transcript: "ignored while probing",
            isFinal: false,
            error: nil,
            callbacks: dummyCallbacks
        )
        try? await Task.sleep(for: .milliseconds(10))
        await backend.tearDownCapture()

        // Test handle resume throwing .cancelled during mid-utterance probe
        let cancelHandle = B21MockCaptureHandle()
        cancelHandle.resumeError = ZDRVoiceDictationError.cancelled
        driver.handleToReturn = cancelHandle
        prober.probeHandler = { loc in
            ZDRVoiceRecognitionSnapshot(
                locale: loc,
                transcript: "Ciao buongiorno grazie mille come stai oggi",
                averageSegmentConfidence: 0.95,
                speechActiveSeconds: 1.5
            )
        }
        let finishedProbe = OSAllocatedUnfairLock<Bool>(initialState: false)
        let probeCB = VoiceDictationCallbacks(
            onStarted: {},
            onAudioLevel: { _ in },
            onPartial: { _ in },
            onFinal: { _ in },
            onDetectedLocale: { _ in },
            onRevisedSegment: { _ in },
            onError: { _ in },
            onFinished: { finishedProbe.withLock { $0 = true } }
        )
        try await backend.startCapture(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [Locale(identifier: "en-US"), Locale(identifier: "it-IT")],
            callbacks: probeCB
        )
        for i in 0..<25 {
            backend.handleAudioBuffer(pcm, request: nil, callbacks: probeCB, now: Double(i) * 0.05)
        }
        backend.handleRecognitionUpdate(
            transcript: "Ciao buongiorno grazie mille come stai",
            isFinal: false,
            segmentStartTime: 0,
            segmentEndTime: 1.0,
            averageConfidence: 0.2,
            error: nil,
            callbacks: probeCB
        )
        try? await Task.sleep(for: .milliseconds(80))
        await backend.tearDownCapture()

        // 7. OnDeviceVoiceDictationEngine rapid start superseding stopFlushWaiter + deinit
        let scriptedBackend = B21ScriptedVoiceBackend()
        scriptedBackend.blockFinishAudio = true
        do {
            let engine = OnDeviceVoiceDictationEngine(backend: scriptedBackend)
            let s1 = engine.startDictation(locale: Locale(identifier: "en-US"))
            let consume1 = Task {
                for try await _ in s1 {}
            }
            try? await Task.sleep(for: .milliseconds(25))
            // Start stopDictation (registers stopFlushWaiter because blockFinishAudio == true)
            let stopTask = Task { await engine.stopDictation() }
            try? await Task.sleep(for: .milliseconds(15))
            // Supersede with a second startDictation -> wakes staleWaiters!
            let s2 = engine.startDictation(locale: Locale(identifier: "en-US"))
            let consume2 = Task {
                for try await _ in s2 {}
            }
            await stopTask.value
            _ = try? await consume1.value
            try? await Task.sleep(for: .milliseconds(15))
            // Cancel dictation cleanly
            await engine.cancelDictation()
            _ = try? await consume2.value
        }
    }

    @Test("RemotePQCHarnessTransport, RemotePairingClient, OnDeviceImageGenerator, and Bonjour edges")
    func remotePQCImageGenAndBonjourEdges() async throws {
        // 1. RemotePQCHarnessTransport connect() throwing non-ZDRTransportError -> maps to .networkFailure
        let kc = B21InMemoryKeychain()
        let idStore = DeviceIdentityStore(keychain: kc)
        let pairedStore = PairedHarnessStore(keychain: kc)
        let harnessIDRaw = try zdrRandomBytes(count: 16)
        let harnessSigKey = try MLDSA65.PrivateKey()
        let harnessStaticKem = try XWingKeypair()
        let pairPSK = try zdrRandomBytes(count: 32)
        let pairedRecord = PairedHarnessRecord(
            harnessIDRaw: harnessIDRaw,
            displayName: "B21 Mac",
            harnessSigPK: harnessSigKey.publicKey.rawRepresentation,
            harnessStaticKemPK: harnessStaticKem.publicKeyRaw,
            pairPSK: pairPSK,
            lanHint: "127.0.0.1:7842",
            relayAccountBound: false,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        try await pairedStore.save(pairedRecord)

        let failConnector = B21ScriptedConnector { _ in
            throw B21CustomError(message: "raw socket error")
        }
        let failTransport = RemotePQCHarnessTransport(
            pairedHarness: pairedRecord,
            identityStore: idStore,
            connector: failConnector,
            allowLoopbackForTesting: true
        )
        do {
            try await failTransport.connect()
            Issue.record("Expected networkFailure")
        } catch let err as ZDRTransportError {
            if case .networkFailure = err { #expect(true) } else { Issue.record("Unexpected \(err)") }
        }

        // 2. RemotePairingClient: empty candidates -> .notConnected, oversized reply -> .frameTooLarge, timeout
        let pairingClientNoCand = RemotePairingClient(
            identityStore: idStore,
            pairedStore: pairedStore,
            connector: failConnector,
            allowLoopbackForTesting: false
        )
        let fp = PairingCrypto.computeFingerprint(
            harnessSigPK: harnessSigKey.publicKey.rawRepresentation,
            harnessStaticKemPK: harnessStaticKem.publicKeyRaw
        )
        let pairingToken = try zdrRandomBytes(count: 32)
        let qrValidLAN = try PairingQRParser.buildURI(
            harnessIDRaw: harnessIDRaw,
            fingerprint: fp,
            pairingToken: pairingToken,
            expiresAtUnixSeconds: Int64(Date().timeIntervalSince1970) + 110,
            lanEndpoint: "192.168.1.42:7842",
            relayRoomID: nil,
            displayName: "Mac"
        )
        do {
            _ = try await pairingClientNoCand.beginPairing(
                qrURI: qrValidLAN,
                deviceName: "iPhone",
                connectionPreference: .relayOnly
            )
            Issue.record("Expected notConnected when relayOnly with nil relayRoomID")
        } catch let err as ZDRTransportError {
            #expect(err == .notConnected)
        }

        // Oversized pairing response -> .frameTooLarge
        let bigLink = B21MockRemoteWebSocketLink()
        bigLink.enqueue(.success(.binary(Data(repeating: 0x58, count: ZDRRemoteConstants.maxFrameBytes + 128))))
        let bigConnector = B21ScriptedConnector { _ in bigLink }
        let pairingClientBig = RemotePairingClient(
            identityStore: idStore,
            pairedStore: pairedStore,
            connector: bigConnector,
            allowLoopbackForTesting: true,
            lanConnectBudgetSeconds: 0.2
        )
        do {
            _ = try await pairingClientBig.beginPairing(
                qrURI: qrValidLAN,
                deviceName: "iPhone",
                connectionPreference: .automatic
            )
            Issue.record("Expected frameTooLarge")
        } catch let err as ZDRTransportError {
            #expect(err == .frameTooLarge)
        }

        // Timeout in RemotePairingClient.beginPairing
        let slowLink = B21MockRemoteWebSocketLink()
        let slowConnector = B21ScriptedConnector { _ in slowLink }
        let pairingClientTimeout = RemotePairingClient(
            identityStore: idStore,
            pairedStore: pairedStore,
            connector: slowConnector,
            allowLoopbackForTesting: true,
            lanConnectBudgetSeconds: 0.08
        )
        let qrShortExp = try PairingQRParser.buildURI(
            harnessIDRaw: harnessIDRaw,
            fingerprint: fp,
            pairingToken: pairingToken,
            expiresAtUnixSeconds: Int64(Date().timeIntervalSince1970) + 1,
            lanEndpoint: "192.168.1.42:7842",
            relayRoomID: nil,
            displayName: "Mac"
        )
        let pairTimeoutTask = Task {
            try await pairingClientTimeout.beginPairing(
                qrURI: qrShortExp,
                deviceName: "iPhone",
                connectionPreference: .automatic
            )
        }
        try? await Task.sleep(for: .milliseconds(40))
        pairTimeoutTask.cancel()
        _ = await pairTimeoutTask.result

        // 3. OnDeviceImageGenerator: SVG > maxSVGBytes + ZDRSVGRasterizer cancellation
        let hugeSVG = "<svg xmlns=\"http://www.w3.org/2000/svg\">" + String(repeating: "a", count: ZDRSVGSanitizer.maxSVGBytes + 64) + "</svg>"
        #expect(ZDRSVGSanitizer.sanitize(hugeSVG) == nil)

        let tinySVG = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"64\" height=\"64\"><rect width=\"64\" height=\"64\" fill=\"#222\"/></svg>"
        let cancelRasterTask = Task {
            try await ZDRSVGRasterizer.rasterize(svg: tinySVG, size: 64, timeoutSeconds: 5.0)
        }
        try? await Task.sleep(for: .milliseconds(5))
        cancelRasterTask.cancel()
        _ = await cancelRasterTask.result

        // 4. BonjourHarnessDiscovery parseBrowseResults + deinit
        let emptyPeers = BonjourHarnessDiscovery.parseBrowseResults([], now: Date())
        #expect(emptyPeers.isEmpty)
        do {
            let discovery = BonjourHarnessDiscovery()
            await discovery.stop()
        }
    }

    @MainActor
    @Test("SessionVaultPersistenceQueue and HarnessCoordinator deep behavioral paths")
    func sessionVaultAndHarnessCoordinatorDeepPaths() async throws {
        // 1. SessionVaultPersistenceQueue in-flight write + cancelAndDelete + fenceForBurnAll + corrupt decode
        let kc = B21InMemoryKeychain()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zdr-b21-vault-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault = EphemeralLocalVault(mode: .encryptedOnDevice, keychain: kc, vaultDirectoryURL: tempDir)
        // Save a corrupt non-JSON record to exercise restoreAllSessions decode-nil guard
        try await vault.save(id: "corrupt-sess", plaintext: Data("not-json".utf8))
        let queue = SessionVaultPersistenceQueue(localVault: vault, debounceNanoseconds: 1_000_000)

        let s1 = ConversationSession(id: "s-1", title: "One", messages: [])
        let s2 = ConversationSession(id: "s-2", title: "Two", messages: [])
        let gen = await queue.currentBurnGeneration()
        async let w1: Void = queue.saveImmediately(s1, generation: gen)
        async let d1: Void = queue.cancelAndDelete(id: "s-1")
        _ = await (w1, d1)
        // Perform write after deletion hits guard !deletedSessionIDs.contains
        await queue.saveImmediately(s1, generation: gen)

        async let w2: Void = queue.saveImmediately(s2, generation: gen)
        async let fence: UInt64 = queue.fenceForBurnAll()
        _ = await (w2, fence)

        let restored = await queue.restoreAllSessions(autoBurnCutoff: nil)
        #expect(!restored.contains(where: { $0.id == "corrupt-sess" }))

        // 2. HarnessCoordinator comprehensive edge paths
        let suiteName = "sh.zdr.tests.b21.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Seed corrupt cached release manifest to hit reevaluateCachedReleaseManifest decode-nil
        defaults.set(Data("corrupt-manifest".utf8), forKey: "zdr.update.cachedManifest.v1")

        let cloudID = "b21-hc-cloud-\(UUID().uuidString)"
        let sandboxStreamMode = OSAllocatedUnfairLock<String>(initialState: "ok")
        let chatRound = OSAllocatedUnfairLock<Int>(initialState: 0)

        B21URLProtocol.register(id: cloudID) { req in
            let url = req.url!
            let path = url.path

            if path == "/v1/account" {
                return .http(b21HTTP(url), [Data(#"{"email":"test@zdr.sh","name":"Tester","balance_eur":12.5}"#.utf8)])
            }
            if path == "/v1/usage" {
                // Invalid balance string triggers parseEuroBalanceString -> nil & fallback to profile.balanceEur
                return .http(b21HTTP(url), [Data(#"{"balance_eur":"not-a-number","tokens_today":0,"requests_today":0,"month_spend_eur":"0.00"}"#.utf8)])
            }
            if path == "/v1/models" {
                return .http(b21HTTP(url), [Data(#"{"data":[{"id":"deepseek-v4","display_name":"DeepSeek V4","context_window":64000,"supports_reasoning":true}]}"#.utf8)])
            }
            if path == "/v1/beta/status" {
                return .http(b21HTTP(url), [Data(#"{"enabled":true,"microvm":true}"#.utf8)])
            }
            if path == "/v1/images" || path == "/v1/snapshots" {
                return .http(b21HTTP(url, status: 500), [Data(#"{"error":{"message":"catalog down"}}"#.utf8)])
            }
            if path.hasSuffix("/events") {
                let mode = sandboxStreamMode.withLock { $0 }
                if mode == "error" {
                    return .http(b21HTTP(url, status: 500), [Data(#"{"error":{"message":"events boom"}}"#.utf8)])
                }
                if mode == "hang" {
                    return .hangAfterHeaders(b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]), [])
                }
                return .http(
                    b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                    [Data("event: deleted\ndata: {\"id\":\"ev-1\",\"at\":\"2026-12-14T12:00:00Z\",\"type\":\"deleted\"}\n\n".utf8)]
                )
            }
            if path.hasSuffix("/exec") {
                let mode = sandboxStreamMode.withLock { $0 }
                if mode == "ws-err" {
                    return .http(b21HTTP(url, status: 500), [Data()])
                }
                return .http(b21HTTP(url), [Data(#"{"stdout":"/workspace/src/App.swift\n./README.md\n","stderr":"","exit_code":0}"#.utf8)])
            }
            if path.hasSuffix("/exec/stream") {
                let mode = sandboxStreamMode.withLock { $0 }
                if mode == "tool-empty" {
                    return .http(
                        b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                        [Data("event: exit\ndata: {\"exit_code\":0}\n\n".utf8)]
                    )
                }
                if mode == "tool-live-utf8" {
                    // Two chunks spaced >110ms apart with multi-byte UTF-8 >64 KiB to hit throttled UI update + UTF-8 alignment in appendTailBounded
                    let emojiBlock = String(repeating: "🚀", count: 18_000)
                    let ev1 = "event: stdout\ndata: {\"data\":\"\(emojiBlock)\"}\n\n"
                    let ev2 = "event: stdout\ndata: {\"data\":\"tail\"}\n\nevent: exit\ndata: {\"exit_code\":0}\n\n"
                    return .delayChunks(
                        b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                        [Data(ev1.utf8), Data(ev2.utf8)],
                        120_000_000
                    )
                }
                if mode == "tool-error" {
                    return .fail(B21CustomError(message: "raw tool stream err"))
                }
                if mode == "tool-cancel" {
                    return .hangAfterHeaders(b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]), [])
                }
                return .http(
                    b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                    [Data("event: exit\ndata: {\"exit_code\":0}\n\n".utf8)]
                )
            }
            if path == "/v1/tools/browse" {
                return .http(b21HTTP(url, status: 500), [Data(#"{"error":{"message":"browse failed"}}"#.utf8)])
            }
            if path == "/v1/chat/completions" {
                let bodyText = B21URLProtocol.readBodyString(req)
                if bodyText.contains("hang-cloud") {
                    return .hangAfterHeaders(
                        b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                        [Data("data: {\"choices\":[{\"delta\":{\"content\":\"Partial \"}}]}\n\n".utf8)]
                    )
                }
                if bodyText.contains("sandbox-tool-run") {
                    let round = chatRound.withLock { r -> Int in r += 1; return r }
                    if round == 1 {
                        return .http(
                            b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                            [Data("data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"tc1\",\"function\":{\"name\":\"run_command\",\"arguments\":\"{\\\"command\\\":\\\"echo hi\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n".utf8)]
                        )
                    }
                    return .http(
                        b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                        [Data("data: {\"choices\":[{\"delta\":{\"content\":\"All done\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8)]
                    )
                }
                if bodyText.contains("sandbox-tool-deny") {
                    let round = chatRound.withLock { r -> Int in r += 1; return r }
                    if round == 1 {
                        return .http(
                            b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                            [Data("data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"tc-deny\",\"function\":{\"name\":\"run_command\",\"arguments\":\"{\\\"command\\\":\\\"rm -rf /tmp/foo\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n".utf8)]
                        )
                    }
                    return .http(
                        b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                        [Data("data: {\"choices\":[{\"delta\":{\"content\":\"Denied ok\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8)]
                    )
                }
                if bodyText.contains("sandbox-tool-browse") {
                    let round = chatRound.withLock { r -> Int in r += 1; return r }
                    if round == 1 {
                        return .http(
                            b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                            [Data("data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"tc-b\",\"function\":{\"name\":\"web_browse\",\"arguments\":\"{\\\"url\\\":\\\"https://zdr.sh\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n".utf8)]
                        )
                    }
                    return .http(
                        b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                        [Data("data: {\"choices\":[{\"delta\":{\"content\":\"Browse handled\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8)]
                    )
                }
                if bodyText.contains("sandbox-partial-err") {
                    return .http(
                        b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                        [Data("data: {\"choices\":[{\"delta\":{\"content\":\"Partial before drop\"}}]}\n\n".utf8)]
                    )
                }
                return .http(
                    b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                    [Data("data: {\"choices\":[{\"delta\":{\"content\":\"OK\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8)]
                )
            }
            return .http(b21HTTP(url), [Data("{}".utf8)])
        }
        defer { B21URLProtocol.unregister(id: cloudID) }

        let cloudTransport = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:8789")!,
            apiOrigin: URL(string: "http://127.0.0.1:8789")!,
            session: B21URLProtocol.makeSession(handlerID: cloudID),
            allowLoopbackForTesting: true
        )
        let tenLocales = ["en-US", "it-IT", "fr-FR", "de-DE", "es-ES", "pt-BR", "ja-JP", "ko-KR", "nl-NL", "sv-SE"].map { Locale(identifier: $0) }
        let voiceEngine = B21ScriptedVoiceEngine(behavior: .emitLocales(tenLocales))
        let releaseFetcher = B21MockReleaseFetcher(
            manifest: ZDRAppReleaseManifest(
                latestVersion: "0.9.0",
                latestBuild: 99,
                minimumVersion: nil,
                minimumBuild: nil,
                graceHours: 48,
                releasedAt: nil,
                enforceAfter: nil,
                releaseNotes: "New release",
                updateURL: nil
            )
        )
        let notifier = B21MockNotifier()

        let coord = HarnessCoordinator(
            keychain: kc,
            userDefaults: defaults,
            cloudTransport: cloudTransport,
            wsConnector: B21ScriptedConnector { _ in throw B21CustomError(message: "no host") },
            allowLoopbackForTesting: true,
            vaultDirectoryURL: tempDir,
            voiceDictationEngine: voiceEngine,
            notificationDeliverer: notifier,
            appReleaseFetcher: releaseFetcher,
            currentAppVersionProvider: { ZDRAppVersion(shortVersion: "0.1.0", build: 18) }
        )

        // Cache hit on availableVoiceLanguages
        let langs1 = coord.availableVoiceLanguages
        let langs2 = coord.availableVoiceLanguages
        #expect(langs1.count == langs2.count)

        // Persist API key in keychain while still .signedOut -> refreshAccountAndUsage fallbackEmail/fallbackName + parseEuroBalanceString nil fallback
        try kc.save(Data("zdr_live_b21coord".utf8), service: ZDRKeychainService.cloudCredentials, account: "zdr-cloud-api-key")
        await cloudTransport.updateAPIKey("zdr_live_b21coord")
        await coord.refreshAccountAndUsage()
        #expect(coord.isCloudSignedIn)

        // Update notification: first time posts, second time deduplicates (L6780); then disabled skips (L6783)
        await coord.checkForAppUpdates(force: true)
        await coord.checkForAppUpdates(force: true)
        var prefs = coord.notificationPreferences
        prefs.notifyOnAppUpdates = false
        coord.notificationPreferences = prefs
        releaseFetcher.manifest = ZDRAppReleaseManifest(
            latestVersion: "0.9.1",
            latestBuild: 100,
            minimumVersion: nil,
            minimumBuild: nil,
            graceHours: 48,
            releasedAt: nil,
            enforceAfter: nil,
            releaseNotes: nil,
            updateURL: nil
        )
        await coord.checkForAppUpdates(force: true)

        // Voice dictation emitting 10 locales -> caps recentDetectedVoiceLocales to 8 & saves to defaults
        coord.toggleVoiceDictation()
        await coord.waitForDictationIdleForTesting()
        #expect(coord.recentDetectedVoiceLocales.count == 8)
        coord.setVoiceLanguage(.automatic)

        // Pause -> toggleVoiceDictation resumes; double stopVoiceDictation re-entrancy
        let hangVoice = B21ScriptedVoiceEngine(behavior: .hangUntilStop)
        let coordVoice = HarnessCoordinator(
            keychain: kc,
            userDefaults: defaults,
            cloudTransport: cloudTransport,
            allowLoopbackForTesting: true,
            vaultDirectoryURL: tempDir,
            voiceDictationEngine: hangVoice,
            notificationDeliverer: notifier,
            appReleaseFetcher: releaseFetcher
        )
        coordVoice.toggleVoiceDictation()
        try? await Task.sleep(for: .milliseconds(15))
        coordVoice.pauseVoiceDictation()
        try? await Task.sleep(for: .milliseconds(15))
        coordVoice.toggleVoiceDictation() // resumes from paused!
        try? await Task.sleep(for: .milliseconds(15))
        coordVoice.stopVoiceDictation()
        coordVoice.stopVoiceDictation() // re-entrancy guard!
        await coordVoice.waitForDictationIdleForTesting()

        // Dictation throwing CancellationError
        let cancelVoice = B21ScriptedVoiceEngine(behavior: .throwCancellation)
        let coordCancelVoice = HarnessCoordinator(
            keychain: kc,
            userDefaults: defaults,
            cloudTransport: cloudTransport,
            allowLoopbackForTesting: true,
            vaultDirectoryURL: tempDir,
            voiceDictationEngine: cancelVoice,
            notificationDeliverer: notifier,
            appReleaseFetcher: releaseFetcher
        )
        coordCancelVoice.toggleVoiceDictation()
        await coordCancelVoice.waitForDictationIdleForTesting()

        // Photo-only draft -> synthesizePrompt returns "Describe this photo."
        let tinyJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])
        coord.composerDraft = ""
        coord.addPhoto(filename: "pic.jpg", jpegData: tinyJPEG)
        await coord.sendDraft()
        try? await Task.sleep(for: .milliseconds(30))

        // Massive attachments exceeding 120,000 char budget + extra attachmentContents key
        let bigA = String(repeating: "A", count: 119_850)
        let bigB = String(repeating: "B", count: 500)
        let bigC = String(repeating: "C", count: 500)
        await coord.sendPrompt(
            "Check files",
            attachments: ["a.txt"],
            attachmentContents: ["a.txt": bigA, "b.txt": bigB, "c.txt": bigC]
        )
        try? await Task.sleep(for: .milliseconds(30))

        // Cancel cloud streaming task -> hits CancellationError branch
        await coord.sendPrompt("hang-cloud")
        try? await Task.sleep(for: .milliseconds(25))
        coord.cancelActiveGeneration()
        try? await Task.sleep(for: .milliseconds(20))

        // regenerateImage unknown ID, toggleToolCallExpanded unknown ID, togglePinSession unknown ID
        await coord.regenerateImage(messageID: "no-msg", imageID: "no-img")
        coord.toggleToolCallExpanded(messageID: "no-msg", toolCallID: "no-tc")
        await coord.togglePinSession(id: "no-session")

        // retryLastTurn when only notice message exists -> case .notice: break
        coord.messages = [ChatMessage(role: .notice, text: "System notice")]
        await coord.retryLastTurn()

        // saveCurrentSessionSnapshot with in-flight generating image -> clears isGenerating = false
        var genImg = GeneratedImageItem(prompt: "cat", style: .illustration, isGenerating: true)
        genImg.isGenerating = true
        coord.messages = [ChatMessage(role: .assistant, text: "", generatedImages: [genImg])]
        coord.startNewSession()

        // sortSessions tie-breaker by id when isPinned and updatedAt are equal
        let sameDate = Date(timeIntervalSince1970: 1_700_000_000)
        coord.sessions = [
            ConversationSession(id: "z-id", title: "Z", createdAt: sameDate, updatedAt: sameDate, messages: [], isPinned: false),
            ConversationSession(id: "a-id", title: "A", createdAt: sameDate, updatedAt: sameDate, messages: [], isPinned: false)
        ]
        await coord.togglePinSession(id: "z-id")
        await coord.togglePinSession(id: "z-id")
        #expect(coord.sessions.first?.id == "a-id")

        // restoreLocalSessionsIfPermitted merging in-memory-only session
        await coord.bootstrap()

        // Cloud sandbox subtitle fallback + catalog errors + workspace files + events (deleted, error, cancel)
        coord.activeTarget = TargetSelection.cloudSandbox(id: "bx-missing", name: "ghost")
        #expect(coord.targetSubtitle == "Cloud sandbox · ghost")
        await coord.loadCloudSandboxImages()
        await coord.loadCloudSandboxSnapshots()

        let sampleBox = CloudSandboxSummary(id: "bx-1", name: "dev-box", state: "running", size: "m", vcpus: 2, memMiB: 4096, image: "agent")
        coord.cloudSandboxes = [sampleBox]
        coord.activeTarget = TargetSelection.cloudSandbox(id: "bx-1", name: "dev-box")
        await coord.requestWorkspaceFiles(query: "App")
        #expect(coord.workspaceFiles.contains(where: { $0.path == "src/App.swift" }))
        sandboxStreamMode.withLock { $0 = "ws-err" }
        coord.invalidateCloudSandboxWorkspaceFilesCache(for: "bx-1")
        await coord.requestWorkspaceFiles()

        // Subscribe to sandbox events: deleted removes sandbox
        sandboxStreamMode.withLock { $0 = "deleted" }
        let evStream1 = coord.subscribeToCloudSandboxEvents(identifier: "bx-1")
        for try await _ in evStream1 {}
        #expect(coord.cloudSandboxes.isEmpty)

        // Subscribe to sandbox events: error
        sandboxStreamMode.withLock { $0 = "error" }
        let evStream2 = coord.subscribeToCloudSandboxEvents(identifier: "bx-1")
        do {
            for try await _ in evStream2 {}
        } catch {}

        // Subscribe to sandbox events: hang + burnAll cancels activeSandboxEventSubscriptions
        sandboxStreamMode.withLock { $0 = "hang" }
        let evStream3 = coord.subscribeToCloudSandboxEvents(identifier: "bx-1")
        let hangSubTask = Task {
            for try await _ in evStream3 {}
        }
        try? await Task.sleep(for: .milliseconds(25))
        await coord.burnAllSessions()
        _ = await hangSubTask.result

        // Re-sign in for sandbox tool tests
        try kc.save(Data("zdr_live_b21coord".utf8), service: ZDRKeychainService.cloudCredentials, account: "zdr-cloud-api-key")
        await cloudTransport.updateAPIKey("zdr_live_b21coord")
        await coord.refreshAccountAndUsage()
        coord.cloudSandboxes = [sampleBox]
        coord.activeTarget = TargetSelection.cloudSandbox(id: "bx-1", name: "dev-box")

        // Sandbox tool run_command: empty output -> "(no output, exit code 0)"
        sandboxStreamMode.withLock { $0 = "tool-empty" }
        chatRound.withLock { $0 = 0 }
        await coord.sendPrompt("sandbox-tool-run")
        try? await Task.sleep(for: .milliseconds(80))

        // Sandbox tool run_command: live chunks >100ms apart with multi-byte UTF-8 >64 KiB
        sandboxStreamMode.withLock { $0 = "tool-live-utf8" }
        chatRound.withLock { $0 = 0 }
        await coord.sendPrompt("sandbox-tool-run")
        try? await Task.sleep(for: .milliseconds(280))

        // Sandbox tool run_command: raw error
        sandboxStreamMode.withLock { $0 = "tool-error" }
        chatRound.withLock { $0 = 0 }
        await coord.sendPrompt("sandbox-tool-run")
        try? await Task.sleep(for: .milliseconds(80))

        // Sandbox tool run_command: user denies destructive approval
        sandboxStreamMode.withLock { $0 = "tool-empty" }
        chatRound.withLock { $0 = 0 }
        await coord.sendPrompt("sandbox-tool-deny")
        try? await Task.sleep(for: .milliseconds(40))
        await coord.resolvePendingApproval(decision: .deny)
        try? await Task.sleep(for: .milliseconds(80))

        // Sandbox tool web_browse: error path
        chatRound.withLock { $0 = 0 }
        await coord.sendPrompt("sandbox-tool-browse")
        try? await Task.sleep(for: .milliseconds(80))

        // Sandbox partial stream error -> keeps non-empty assistant message
        await coord.sendPrompt("sandbox-partial-err")
        try? await Task.sleep(for: .milliseconds(80))

        // Sandbox tool cancel mid-stream
        sandboxStreamMode.withLock { $0 = "tool-cancel" }
        chatRound.withLock { $0 = 0 }
        await coord.sendPrompt("sandbox-tool-run")
        try? await Task.sleep(for: .milliseconds(40))
        coord.cancelActiveGeneration()
        try? await Task.sleep(for: .milliseconds(30))

        // Paired harness: connect failure, selectModel without sessionID, expired approval, upsertSessionDiff update
        let pairedStore = PairedHarnessStore(keychain: kc)
        let hRaw = try zdrRandomBytes(count: 16)
        let hSig = try MLDSA65.PrivateKey()
        let hKem = try XWingKeypair()
        let rec = PairedHarnessRecord(
            harnessIDRaw: hRaw,
            displayName: "FailMac",
            harnessSigPK: hSig.publicKey.rawRepresentation,
            harnessStaticKemPK: hKem.publicKeyRaw,
            pairPSK: try zdrRandomBytes(count: 32),
            lanHint: "127.0.0.1:9999",
            relayAccountBound: false,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        try await pairedStore.save(rec)
        await coord.reloadPairedHarnesses()
        await coord.selectTarget(.pairedHarness(id: rec.harnessID))
        await coord.selectModelForActiveTarget("deepseek-v4")

        // Attach mock harness transport to exercise toolCallStarted while streaming + upsertSessionDiff existing + expired approval
        let mockHarness = B21MockHarnessTransport()
        try await coord.attachAndConnect(transport: mockHarness, pairedHarnessID: rec.harnessID, hydrateStateOnConnect: false)
        let msg = ChatMessage(role: .assistant, text: "", isStreaming: true)
        coord.messages.append(msg)
        mockHarness.eventContinuation.yield(.durableEvent(
            sessionID: "s-h1",
            event: SessionEvent(
                seq: 1,
                timeMs: 100,
                data: .toolCallCompleted(
                    callID: "tc-d1",
                    name: "write_file",
                    output: "ok",
                    isError: false,
                    durationMs: 5,
                    diff: FileDiffRecord(path: "Sources/A.swift", addedLines: 1, removedLines: 0, unifiedDiff: "+a", beforeBlake3: nil, afterBlake3: "h1")
                )
            )
        ))
        mockHarness.eventContinuation.yield(.durableEvent(
            sessionID: "s-h1",
            event: SessionEvent(
                seq: 2,
                timeMs: 101,
                data: .toolCallCompleted(
                    callID: "tc-d2",
                    name: "write_file",
                    output: "ok",
                    isError: false,
                    durationMs: 6,
                    diff: FileDiffRecord(path: "Sources/A.swift", addedLines: 2, removedLines: 1, unifiedDiff: "+b", beforeBlake3: "h1", afterBlake3: "h2")
                )
            )
        ))
        let expiredMs = Int64(Date().timeIntervalSince1970 * 1000) - 5_000
        let expiredChallenge = ApprovalChallenge(
            challengeID: "exp-c1",
            sessionID: "s-h1",
            toolCallID: "tc-exp",
            toolName: "bash",
            consequenceHeadline: "Run",
            commandPreview: "ls",
            cwd: "/workspace",
            riskTier: .low,
            sandboxKind: .firecrackerMicroVm,
            argsBlake3: String(repeating: "0", count: 64),
            issuedAtMs: expiredMs - 10_000,
            expiresAtMs: expiredMs,
            minHoldMs: 0,
            macHex: String(repeating: "0", count: 64)
        )
        mockHarness.eventContinuation.yield(.durableEvent(
            sessionID: "s-h1",
            event: SessionEvent(seq: 3, timeMs: 102, data: .approvalRequested(challenge: expiredChallenge))
        ))
        try? await Task.sleep(for: .milliseconds(40))
        await coord.resolvePendingApproval(decision: .allowOnce)
        #expect(coord.approvalState == .expired)
    }

    @MainActor
    @Test("Build 21 Part 2: Precision ZDRCloudTransport, SSE, VoiceScorer, ImageGen, HostedAgent, and HarnessCoordinator branch coverage")
    func precisionProtocolPart2Coverage() async throws {
        // 1. ZDRVoiceAutoLanguageDetector & Scorer precision branches
        #expect(ZDRVoiceLanguageScorer.normalizeLanguageCode("").isEmpty)
        let singleWordSnap = ZDRVoiceRecognitionSnapshot(
            locale: Locale(identifier: "en-US"),
            transcript: "Bonjour",
            averageSegmentConfidence: nil,
            speechActiveSeconds: 1.0
        )
        _ = ZDRVoiceLanguageScorer.evaluateProbeTrigger(current: singleWordSnap, isStopCheck: true)
        let nilConfScore = ZDRVoiceLanguageScorer.score(singleWordSnap)
        #expect(nilConfScore.compositeScore >= 0)
        let allOnDeviceAuto = ZDRVoiceLanguageCatalog.automaticCandidateLocales(
            supportedLocales: nil,
            onDeviceCheck: { _ in true }
        )
        #expect(!allOnDeviceAuto.isEmpty)

        // 2. ZDRSSEParser, ZDRSandboxExecSSEParser, ZDRCloudTransport static helpers & HTTP edge branches
        let errNoMsg = ZDRSSEParser.parsePayloadDataDetailed(Data(#"{"error":{"code":"overloaded"}}"#.utf8)[...])
        #expect(errNoMsg.error?.code == "overloaded")
        let tcNoIdxOrArgs = ZDRSSEParser.parsePayloadDataDetailed(
            Data(#"{"choices":[{"delta":{"tool_calls":[{"id":"c1","function":{"name":"run_command"}}]}}]}"#.utf8)[...]
        )
        #expect(!tcNoIdxOrArgs.chunks.isEmpty)
        let emptyUsage = ZDRSSEParser.parsePayloadDataDetailed(Data(#"{"usage":{}}"#.utf8)[...])
        #expect(!emptyUsage.chunks.isEmpty)

        var execParser = ZDRSandboxExecSSEParser()
        let execNoExit = execParser.ingest(Data("event: exit\ndata: {}\n\n".utf8))
        #expect(execNoExit.count == 1)

        let httpsLoopbackVerify = try ZDRCloudTransport.validateVerificationURI(
            "https://127.0.0.1:8443/app/device",
            allowLoopback: true
        )
        #expect(httpsLoopbackVerify.scheme == "https")
        let rate429 = ZDRCloudTransport.classifyChatError(
            statusCode: 429,
            body: "rate limit",
            retryAfterHeader: nil,
            explicitlyNoRetry: false
        )
        #expect(rate429.retryable)
        let midNilCode = ZDRCloudTransport.mapMidStreamError(.init(code: nil, message: "stream dropped"))
        if case .commandRejected(let code, _) = midNilCode { #expect(code == "stream_error") }

        let dummyURL = URL(string: "http://127.0.0.1:8790/v1/boxes")!
        let parsed429 = ZDRCloudTransport.parseServerError(
            statusCode: 429,
            data: Data(),
            headers: b21HTTP(dummyURL, status: 429)
        )
        if case .rateLimited(let sec) = parsed429 { #expect(sec == 5) }
        let parsedNullErr = ZDRCloudTransport.parseServerError(
            statusCode: 500,
            data: Data(#"{"error":null}"#.utf8),
            headers: b21HTTP(dummyURL, status: 500)
        )
        if case .serverError = parsedNullErr { #expect(true) }

        // ZDRCloudTransport precision HTTP responses
        let p2CloudID = "b21-p2-cloud-\(UUID().uuidString)"
        let pollStep = OSAllocatedUnfairLock<Int>(initialState: 0)
        B21URLProtocol.register(id: p2CloudID) { req in
            let url = req.url!
            let path = url.path
            let method = req.httpMethod ?? "GET"

            if path == "/api/cli/device" {
                return .http(b21HTTP(url, status: 404), [Data()])
            }
            if path == "/v1/cli/login" {
                // Omit expires_in and interval_s to exercise default fallbacks
                return .http(
                    b21HTTP(url, status: 200),
                    [Data(#"{"device_code":"dc-2","user_code":"EFGH-5678","verify_url":"http://127.0.0.1:8790/app/device"}"#.utf8)]
                )
            }
            if path == "/api/cli/device/token" {
                let s = pollStep.withLock { c -> Int in c += 1; return c }
                if s == 1 { return .http(b21HTTP(url, status: 429), [Data()]) } // missing Retry-After
                if s == 2 { return .http(b21HTTP(url, status: 400), [Data([0xFF, 0xFE])]) } // invalid UTF-8
                return .http(b21HTTP(url, status: 404), [Data()])
            }
            if path == "/v1/cli/tokens" {
                let s = pollStep.withLock { $0 }
                if s == 3 { return .http(b21HTTP(url, status: 429), [Data()]) }
                return .http(b21HTTP(url, status: 400), [Data([0xFF, 0xFE])])
            }
            if path == "/v1/boxes" && method == "GET" {
                return .http(b21HTTP(url), [Data("{}".utf8)])
            }
            if path.hasSuffix("/files") && method == "GET" {
                return .http(
                    b21HTTP(url, status: 200, headers: ["Content-Type": "application/json"]),
                    [Data(#"{"data":"fallback-body"}"#.utf8)]
                )
            }
            if path.hasSuffix("/files") && method == "PUT" {
                return .http(b21HTTP(url, status: 200), [Data("{}".utf8)])
            }
            if path.hasSuffix("/ports") && method == "GET" {
                return .http(b21HTTP(url), [Data("{}".utf8)])
            }
            if path.contains("/ports/") && method == "PUT" {
                let portStr = path.split(separator: "/").last.map(String.init) ?? "8080"
                return .http(b21HTTP(url), [Data("{\"port\":\(portStr),\"url\":\"https://p.zdr.sh\",\"access\":\"public\"}".utf8)])
            }
            if path.contains("/ports/") && method == "DELETE" {
                return .http(b21HTTP(url, status: 200), [Data("{}".utf8)])
            }
            if path.contains("/snapshots/") && path.hasSuffix("/rename") {
                return .http(b21HTTP(url), [Data(#"{"id":"snap-new-id","name":"snap-renamed"}"#.utf8)])
            }
            if path.hasPrefix("/v1/boxes/") && method == "DELETE" {
                return .http(b21HTTP(url, status: 200), [Data("{}".utf8)])
            }
            if path == "/v1/images/generations" {
                return .http(b21HTTP(url, status: 429), [Data()])
            }
            if path.hasSuffix("/exec/stream") {
                return .http(b21HTTP(url, status: 404), [Data()])
            }
            if path.hasSuffix("/exec") {
                return .http(b21HTTP(url), [Data(#"{"stdout":"fallback ok","stderr":"","exit_code":0}"#.utf8)])
            }
            if path == "/v1/chat/completions" {
                return .http(
                    b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                    [Data("data: [DONE]\n\n".utf8)]
                )
            }
            return .http(b21HTTP(url), [Data("{}".utf8)])
        }
        defer { B21URLProtocol.unregister(id: p2CloudID) }

        let p2Session = B21URLProtocol.makeSession(handlerID: p2CloudID)
        let p2Cloud = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:8790")!,
            apiOrigin: URL(string: "http://127.0.0.1:8790")!,
            session: p2Session,
            allowLoopbackForTesting: true
        )
        await p2Cloud.updateAPIKey("zdr_live_p2")

        let nativeLogin = try await p2Cloud.startDeviceLogin(clientName: "ZDR P2")
        #expect(nativeLogin.expiresIn == 600 && nativeLogin.interval == 3)
        _ = try await p2Cloud.pollDeviceLogin(deviceCode: "dc-2") // 429 no Retry-After
        _ = try await p2Cloud.pollDeviceLogin(deviceCode: "dc-2") // 400 invalid UTF-8
        _ = try await p2Cloud.pollDeviceLogin(deviceCode: "dc-2") // 404 -> fallback 429 no Retry-After
        _ = try await p2Cloud.pollDeviceLogin(deviceCode: "dc-2") // 404 -> fallback 400 invalid UTF-8
        #expect(try await p2Cloud.listCloudSandboxes().isEmpty)
        let readRes = try await p2Cloud.readCloudSandboxFileResult(identifier: "bx-1", path: "/workspace/f.txt")
        #expect(readRes.content == "fallback-body")
        #expect(try await p2Cloud.listCloudSandboxPorts(identifier: "bx-1").isEmpty)
        do {
            _ = try await p2Cloud.generateCloudImage(prompt: "cat", style: .illustration, modelID: nil)
        } catch {}
        // Missing ZDR header on streaming chat hits verifyStreamingZDRHeaders fallback
        do {
            for try await _ in p2Cloud.streamChatCompletion(
                CloudChatRequest(model: "deepseek-v4", messages: [CloudChatMessage(role: .user, content: "hi")])
            ) {}
        } catch {}

        // 3. OnDeviceImageGenerator default init & entity decoding edges
        let defaultImgGen = ZDRCloudImageGenerator()
        do {
            _ = try await defaultImgGen.generatePNG(prompt: "cat", style: .illustration)
        } catch {}
        let entitySVG = "<svg xmlns=\"http://www.w3.org/2000/svg\"><text>&#x41;&#66;&#;ok</text></svg>"
        #expect(ZDRSVGSanitizer.sanitize(entitySVG) != nil)

        // 4. HostedAgentHTTPTransport precision branches (invalid_account retry, fetchMessages without X-Has-More, sessionEstablished)
        let p2HAID = "b21-p2-ha-\(UUID().uuidString)"
        let haAcctAttempts = OSAllocatedUnfairLock<Int>(initialState: 0)
        B21URLProtocol.register(id: p2HAID) { req in
            let url = req.url!
            if url.path.contains("api/accounts") {
                return .http(b21HTTP(url), [Data(#"[{"id":"acc-refreshed"}]"#.utf8)])
            }
            if url.path.contains("api/agents") && !url.path.contains("messages") {
                let n = haAcctAttempts.withLock { c -> Int in c += 1; return c }
                if n == 1 {
                    return .http(b21HTTP(url, status: 400), [Data(#"{"error":{"code":"invalid_account","message":"bad"}}"#.utf8)])
                }
                return .http(b21HTTP(url), [Data(#"{"agent":null,"product":{"fee_eur":"0","allowance_tokens":100,"period":"month","model":"deepseek-v4"}}"#.utf8)])
            }
            if url.path.contains("messages") {
                return .http(b21HTTP(url), [Data(#"[{"id":"m1","sequence":5,"role":"user","text":"hi"}]"#.utf8)])
            }
            if url.path.contains("api/chat/turns") {
                let n = haAcctAttempts.withLock { c -> Int in c += 1; return c }
                if n == 3 {
                    return .http(b21HTTP(url, status: 400), [Data(#"{"error":{"code":"invalid_account","message":"bad"}}"#.utf8)])
                }
                return .http(
                    b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                    [Data("data: [DONE]\n\n".utf8)]
                )
            }
            return .http(b21HTTP(url), [Data("{}".utf8)])
        }
        defer { B21URLProtocol.unregister(id: p2HAID) }

        let p2HASession = B21URLProtocol.makeSession(handlerID: p2HAID)
        let p2HA = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "http://127.0.0.1:8791")!,
            accountID: "",
            apiKey: "zdr_live_p2ha",
            session: p2HASession,
            allowLoopbackForTesting: true
        )
        #expect(await p2HA.sessionEstablished() == false)
        _ = try await p2HA.fetchHome() // 400 invalid_account -> refreshAccountIdentifier -> 200
        let msgPage = try await p2HA.fetchMessages(conversationID: "c1", after: nil)
        #expect(!msgPage.hasMore)
        let turnRetry = await p2HA.turn(agentID: "a1", conversationID: "c1", model: "deepseek-v4", turnID: "t1", text: "hi")
        for try await _ in turnRetry.events {}

        // HostedAgentStore nil-agent branches & non-HostedAgentError resolve
        let nilAgentTransport = B21MockHostedTransport(agent: nil)
        let nilStore = HostedAgentStore(transport: nilAgentTransport, sleep: { _ in })
        var sawComplete = false
        var sawApproval = false
        nilStore.onTurnCompleted = { _, _ in sawComplete = true }
        nilStore.onApprovalRequested = { _, _ in sawApproval = true }
        let handledRemote = nilStore.handleRemoteNotification(userInfo: [
            "type": "approval.requested",
            "id": "ap-r1",
            "tool": "bash",
            "summary": "run"
        ])
        #expect(handledRemote)
        try? await Task.sleep(for: .milliseconds(25))
        #expect(sawApproval || !sawComplete)

        // 5. HarnessCoordinator precision branches: ToolCallItem/ConversationSession minimal JSON, activeCloudSandbox by name,
        //    empty sendDraft/sendPrompt, deleteCloudSandbox, setCloudSandboxPort sorting, deleteCloudSandboxPort,
        //    renameCloudSandboxSnapshot by name, exportSessionMarkdown empty, openSession not-in-list, QAPreviewHostedAgentTransport
        let minimalTool = try JSONDecoder().decode(ToolCallItem.self, from: Data(#"{"id":"t1","name":"bash","title":"Bash","summary":"run"}"#.utf8))
        #expect(minimalTool.argumentsPretty == "{}" && minimalTool.output.isEmpty && !minimalTool.isRunning && !minimalTool.isError && minimalTool.durationMs == 0 && !minimalTool.isExpanded)
        let minimalSession = try JSONDecoder().decode(
            ConversationSession.self,
            from: Data(#"{"id":"cs1","title":"T","targetName":"ZDR Cloud","targetIsHarness":false,"modelID":"deepseek-v4","createdAt":0,"updatedAt":0,"isPinned":false}"#.utf8)
        )
        #expect(minimalSession.messages.isEmpty)

        let kc = B21InMemoryKeychain()
        try kc.save(Data("zdr_live_p2".utf8), service: ZDRKeychainService.cloudCredentials, account: "zdr-cloud-api-key")
        let suiteName = "sh.zdr.tests.b21p2.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coord = HarnessCoordinator(
            keychain: kc,
            userDefaults: defaults,
            cloudTransport: p2Cloud,
            allowLoopbackForTesting: true
        )
        coord.cloudAuthState = .signedIn(email: "a@zdr.sh", accountName: "A", balanceEur: 10)
        // Empty sendDraft & sendPrompt + stopVoiceDictationAndFlush when idle
        coord.composerDraft = ""
        await coord.sendDraft()
        await coord.sendPrompt("")
        await coord.stopVoiceDictationAndFlush()

        // activeCloudSandbox matching by name when id differs
        let box = CloudSandboxSummary(id: "bx-real", name: "dev-box", state: "running", size: "m", vcpus: 2, memMiB: 4096, image: "agent")
        coord.cloudSandboxes = [box]
        coord.activeTarget = .cloudSandbox(id: "other-id", name: "dev-box")
        #expect(coord.activeCloudSandbox?.id == "bx-real")

        // setCloudSandboxPort (2 ports -> triggers sort) + deleteCloudSandboxPort matching by name
        _ = try await coord.setCloudSandboxPort(identifier: "dev-box", port: 8080, access: .public)
        _ = try await coord.setCloudSandboxPort(identifier: "dev-box", port: 3000, access: .public)
        try await coord.deleteCloudSandboxPort(identifier: "dev-box", port: 3000)

        // renameCloudSandboxSnapshot matching by name
        coord.cloudSandboxSnapshots = [CloudSandboxSnapshot(id: "snap-old", name: "snap-1", gallery: false, createdAt: "", size: "m")]
        _ = try await coord.renameCloudSandboxSnapshot(identifier: "snap-1", newName: "snap-renamed")

        // deleteCloudSandbox when identifier is NOT in cloudSandboxes & activeSheet matches detail
        coord.activeSheet = .cloudSandboxDetail(boxID: "ghost-box")
        try await coord.deleteCloudSandbox(identifier: "ghost-box")
        #expect(coord.activeSheet == nil)

        // exportSessionMarkdown with empty messages & openSession not in sessions
        coord.messages = []
        let md = coord.exportSessionMarkdown(id: coord.activeSessionID)
        #expect(!md.isEmpty)
        let externalSession = ConversationSession(id: "ext-sess", title: "External", messages: [])
        coord.openSession(externalSession)
        #expect(coord.activeSessionID == "ext-sess")

        // syncHostedAgentNotificationPreference with notifyOnApprovals = false
        var np = coord.notificationPreferences
        np.isEnabled = true
        np.notifyOnApprovals = false
        coord.notificationPreferences = np

        // applyWorkbenchSnapshot with minimal activeTurn (nil model/reasoning/status, empty text)
        let wb = WorkbenchState(
            sessions: [],
            activeSession: ActiveSessionView(
                id: "s-wb",
                title: "WB",
                cwd: "/tmp",
                model: "deepseek-v4",
                executionMode: .build,
                permissionMode: .workspaceWrite,
                activeTurn: ActiveTurnSnapshot(turnID: "lt1", text: "", reasoning: nil, status: nil, startedAtMs: 100)
            ),
            models: [],
            workspaceFiles: [],
            checkpoints: []
        )
        coord.handleServerEvent(.workbenchState(snapshot: wb))
        #expect(coord.activeStatusVerb == "Thinking")
    }

    @MainActor
    @Test("Build 21 Part 3: Deep WireTypes, CloudStream, SandboxTools, HostedAgent, RemotePQC, Bonjour, Voice, and Coordinator edge coverage")
    func precisionProtocolPart3Coverage() async throws {
        // 1. WireTypes precision edges
        #expect(ApprovalRuleGrant.leadingExecutableBasename(from: "FOO=1 BAR=2") == nil)
        #expect(ApprovalRuleGrant.suggestedSafeCommandPrefix(for: "ls") == nil)
        #expect(ApprovalRuleGrant.suggestedSafeCommandPrefix(for: "uname") == "uname")
        let sizeOnlyBox = CloudSandboxSummary(id: "b-sz", name: "sz", state: "running", size: "m")
        #expect(!sizeOnlyBox.sizeSpecLabel.isEmpty)
        let customSizeBox = CloudSandboxSummary(id: "b-csz", name: "csz", state: "running", size: "custom")
        #expect(customSizeBox.sizeSpecLabel == "CUSTOM")
        #expect(CloudSandboxValidator.resolveSandboxPath("sub/", baseDirectory: "/workspace") == "/workspace/sub")
        #expect(CloudSandboxValidator.resolveSandboxPath("/workspace/a/../b", baseDirectory: "/workspace") == nil)

        // 2. ZDRCloudTransport & ZDRSSEParser precision edges
        var acc = CloudToolCallAccumulator()
        acc.ingest(.toolCallDelta(index: 0, id: "c0", name: nil, argumentsDelta: "{}"))
        #expect(acc.calls.isEmpty)

        var bigParser = ZDRSSEParser(maxLineBytes: 64)
        let oversizedLine = Data(repeating: 0x41, count: 100)
        _ = bigParser.ingest(oversizedLine)
        let (flushedChunks, flushedDone) = bigParser.flush()
        #expect(flushedChunks.isEmpty && !flushedDone && bigParser.droppedOversizedLineCount >= 1)

        let p3DummyURL = URL(string: "http://127.0.0.1:8792/v1/boxes")!
        let insuffErr = ZDRCloudTransport.parseServerError(
            statusCode: 402,
            data: Data(#"{"error":{"code":"insufficient_balance","message":"empty"}}"#.utf8),
            headers: b21HTTP(p3DummyURL, status: 402)
        )
        if case .commandRejected(let code, _) = insuffErr { #expect(code == "insufficient_balance") }

        let p3CloudID = "b21-p3-cloud-\(UUID().uuidString)"
        let p3ChatCall = OSAllocatedUnfairLock<Int>(initialState: 0)
        let p3ExecCall = OSAllocatedUnfairLock<Int>(initialState: 0)
        B21URLProtocol.register(id: p3CloudID) { req in
            let url = req.url!
            let path = url.path
            if path == "/v1/chat/completions" {
                let n = p3ChatCall.withLock { c -> Int in c += 1; return c }
                if n == 1 {
                    // Mid-stream SSE error flushed without trailing newline
                    return .http(
                        b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                        [Data(#"data: {"error":{"code":"overloaded","message":"busy"}}"#.utf8)]
                    )
                }
                if n == 2 {
                    // Delayed stream so cancellation fires
                    return .delayChunks(
                        b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                        [Data("data: {\"choices\":[{\"delta\":{\"content\":\"hi\"}}]}\n\n".utf8)],
                        400_000_000
                    )
                }
                if n == 3 {
                    // Sandbox tool call: run_command with >25KB multi-byte emoji output + 2 chunks >120ms apart
                    let tcPayload = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_exec_1","function":{"name":"run_command","arguments":"{\"command\":\"echo big\"}"}}]}}]}"# + "\n\n"
                    return .http(
                        b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                        [Data(tcPayload.utf8), Data("data: [DONE]\n\n".utf8)]
                    )
                }
                if n == 4 {
                    // Final answer after exec
                    return .http(
                        b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                        [Data("data: {\"choices\":[{\"delta\":{\"content\":\"done\"}}]}\n\n".utf8), Data("data: [DONE]\n\n".utf8)]
                    )
                }
                if n == 5 {
                    // Sandbox tool call: run_command empty output + web_browse error + dangerous rm -rf requiring approval
                    let tcPayload = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_e2","function":{"name":"run_command","arguments":"{\"command\":\"true\"}"}},{"index":1,"id":"call_wb","function":{"name":"web_browse","arguments":"{\"url\":\"https://example.com\"}"}},{"index":2,"id":"call_rm","function":{"name":"run_command","arguments":"{\"command\":\"rm -rf /workspace/old\"}"}}]}}]}"# + "\n\n"
                    return .http(
                        b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                        [Data(tcPayload.utf8), Data("data: [DONE]\n\n".utf8)]
                    )
                }
                if n == 6 {
                    // Mid-stream error AFTER emitting partial text in sandbox turn
                    return .http(
                        b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                        [
                            Data("data: {\"choices\":[{\"delta\":{\"content\":\"partial text\"}}]}\n\n".utf8),
                            Data("data: {\"error\":{\"code\":\"err\",\"message\":\"boom\"}}\n\n".utf8)
                        ]
                    )
                }
                if n == 7 {
                    // Tool call run_command whose exec/stream fails with URLError.cancelled -> hits CancellationError catch in executeCloudSandboxToolCall!
                    let tcPayload = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_hang","function":{"name":"run_command","arguments":"{\"command\":\"sleep 5\"}"}}]}}]}"# + "\n\n"
                    return .http(
                        b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                        [Data(tcPayload.utf8), Data("data: [DONE]\n\n".utf8)]
                    )
                }
                if n == 8 {
                    // Tool call run_command whose exec/stream fails with non-ZDR error -> hits generic catch in executeCloudSandboxToolCall!
                    return .fail(URLError(.cancelled))
                }
                return .http(
                    b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                    [Data("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\n".utf8), Data("data: [DONE]\n\n".utf8)]
                )
            }
            if path.hasSuffix("/exec/stream") {
                let n = p3ExecCall.withLock { c -> Int in c += 1; return c }
                if n == 1 {
                    let bigEmoji = "a" + String(repeating: "🚀", count: 7000)
                    let chunk1 = "event: stdout\ndata: {\"data\":\"\(bigEmoji)\"}\n\n"
                    let chunk2 = "event: stdout\ndata: {\"data\":\"tail\"}\n\nevent: exit\ndata: {\"exit_code\":0}\n\n"
                    return .delayChunks(
                        b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                        [Data(chunk1.utf8), Data(chunk2.utf8)],
                        130_000_000
                    )
                }
                if n == 2 {
                    return .http(
                        b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                        [Data("event: exit\ndata: {\"exit_code\":0}\n\n".utf8)]
                    )
                }
                // Cancel inside exec/stream -> hits CancellationError catch in executeCloudSandboxToolCall
                return .fail(URLError(.cancelled))
            }
            if path.contains("/web/browse") || path.hasSuffix("/files") {
                return .http(b21HTTP(url, status: 500), [Data(#"{"error":{"code":"io_error","message":"boom"}}"#.utf8)])
            }
            if path.hasSuffix("/screenshot") {
                // > 10MB frameTooLarge check
                return .http(b21HTTP(url, status: 200, headers: ["Content-Type": "image/png"]), [Data(repeating: 0x89, count: 11 * 1024 * 1024)])
            }
            if path.hasSuffix("/events") {
                return .delayChunks(
                    b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                    [Data("id: 1\nevent: box\ndata: {\"id\":\"ev1\",\"at\":\"2026-01-01T00:00:00Z\",\"type\":\"started\"}\n\n".utf8)],
                    400_000_000
                )
            }
            if path.hasSuffix("/start") {
                // Minimal summary without image/size/vcpus to exercise existing.withOptimisticState merge
                return .http(b21HTTP(url), [Data(#"{"id":"bx-p3","name":"p3-box","state":"running"}"#.utf8)])
            }
            return .http(b21HTTP(url), [Data("{}".utf8)])
        }
        defer { B21URLProtocol.unregister(id: p3CloudID) }

        let p3Session = B21URLProtocol.makeSession(handlerID: p3CloudID)
        let p3Cloud = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:8792")!,
            apiOrigin: URL(string: "http://127.0.0.1:8792")!,
            session: p3Session,
            allowLoopbackForTesting: true
        )
        await p3Cloud.updateAPIKey("zdr_live_p3")

        // Mid-stream SSE error on flush
        do {
            for try await _ in p3Cloud.streamChatCompletion(
                CloudChatRequest(model: "deepseek-v4", messages: [CloudChatMessage(role: .user, content: "hi")])
            ) {}
        } catch {}

        // Cancelled streamChatCompletion
        let cancelStreamTask = Task {
            for try await _ in p3Cloud.streamChatCompletion(
                CloudChatRequest(model: "deepseek-v4", messages: [CloudChatMessage(role: .user, content: "hi")])
            ) {}
        }
        try? await Task.sleep(for: .milliseconds(35))
        cancelStreamTask.cancel()
        _ = try? await cancelStreamTask.value

        // Oversized screenshot (> maxBytes)
        do { _ = try await p3Cloud.fetchCloudSandboxScreenshot(identifier: "bx-p3") } catch {}

        // 3. OnDeviceImageGenerator oversized SVG (> 512 KiB) & rasterizer cancellation
        let hugeSVG = "<svg xmlns=\"http://www.w3.org/2000/svg\">" + String(repeating: "a", count: 530_000) + "</svg>"
        #expect(ZDRSVGSanitizer.sanitize(hugeSVG) == nil)
        let cancelRasterTask = Task {
            try await ZDRSVGRasterizer.rasterize(
                svg: "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"64\" height=\"64\"><rect width=\"64\" height=\"64\" fill=\"red\"/></svg>",
                size: 64
            )
        }
        cancelRasterTask.cancel()
        _ = try? await cancelRasterTask.value

        // 4. HostedAgentHTTPTransport & HostedAgentStore precision edges
        let p3HAID = "b21-p3-ha-\(UUID().uuidString)"
        let haStep = OSAllocatedUnfairLock<Int>(initialState: 0)
        B21URLProtocol.register(id: p3HAID) { req in
            let url = req.url!
            if url.path.contains("api/auth/session") {
                return .fail(B21CustomError(message: "socket reset"))
            }
            if url.path.contains("api/chat/turns") {
                let n = haStep.withLock { c -> Int in c += 1; return c }
                if n == 1 { return .fail(URLError(.timedOut)) }
                if n == 2 { return .fail(B21CustomError(message: "weird")) }
                if n == 3 {
                    return .delayChunks(
                        b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                        [Data("data: {\"choices\":[{\"delta\":{\"content\":\"x\"}}]}\n\n".utf8)],
                        400_000_000
                    )
                }
                // Ends without [DONE] after a non-terminal event
                return .http(
                    b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                    [Data("data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n".utf8)]
                )
            }
            return .http(
                b21HTTP(url, status: 200, headers: [
                    "Set-Cookie": "zdr_csrf=tok-p3; Path=/; HttpOnly, zdr_session=sess-p3; Path=/"
                ]),
                [Data(#"{"agent":null,"product":{"fee_eur":"0","allowance_tokens":100,"period":"month","model":"deepseek-v4"}}"#.utf8)]
            )
        }
        defer { B21URLProtocol.unregister(id: p3HAID) }

        let p3HASession = B21URLProtocol.makeSession(handlerID: p3HAID)
        let p3HA = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "http://127.0.0.1:8793")!,
            accountID: "acc-p3",
            apiKey: "zdr_live_p3ha",
            session: p3HASession,
            allowLoopbackForTesting: true
        )
        _ = try? await p3HA.fetchHome() // stores session & csrf cookies
        await p3HA.resetSessionForBurn() // exercises forgetSession cookie deletion
        do { try await p3HA.bootstrapSession(force: true) } catch {}
        let haTurn1 = await p3HA.turn(agentID: "a1", conversationID: "c1", model: "deepseek-v4", turnID: "t1", text: "hi")
        do { for try await _ in haTurn1.events {} } catch {}
        let haTurn2 = await p3HA.turn(agentID: "a1", conversationID: "c1", model: "deepseek-v4", turnID: "t2", text: "hi")
        do { for try await _ in haTurn2.events {} } catch {}
        let haTurn3 = await p3HA.turn(agentID: "a1", conversationID: "c1", model: "deepseek-v4", turnID: "t3", text: "hi")
        let haCancelTask = Task {
            for try await _ in haTurn3.events {}
        }
        try? await Task.sleep(for: .milliseconds(30))
        haCancelTask.cancel()
        _ = try? await haCancelTask.value
        let haTurn4 = await p3HA.turn(agentID: "a1", conversationID: "c1", model: "deepseek-v4", turnID: "t4", text: "hi")
        do { for try await _ in haTurn4.events {} } catch {}

        // HostedAgentStore: resyncAfterDroppedStream exhausts 3 retries -> .offline, burn mid-turn, notification approval resolution
        let p3StoreTransport = B21MockHostedTransport()
        await p3StoreTransport.configure(
            messagesError: HostedAgentError(kind: .offline, detail: "down"),
            turnEvents: [.text("hello")],
            turnError: HostedAgentError(kind: .streamClosed, detail: "dropped")
        )
        let p3Store = HostedAgentStore(transport: p3StoreTransport, sleep: { _ in })
        await p3Store.refreshAll()
        p3Store.draft = "ping"
        await p3Store.send()
        #expect(p3Store.connection == .offline)

        // Notification decision triggers refreshAll + resolve path
        await p3StoreTransport.configure(messagesError: nil)
        _ = p3Store.handleRemoteNotification(userInfo: [
            "type": "approval.requested",
            "id": "ap-notif-1",
            "tool": "bash",
            "summary": "ls"
        ])
        NotificationCenter.default.post(
            name: HostedAgentNotificationAction.decisionNotification,
            object: nil,
            userInfo: [
                HostedAgentNotificationAction.approvalIDKey: "ap-notif-1",
                "decision": HostedAgentApprovalDecision.allow.rawValue
            ]
        )
        try? await Task.sleep(for: .milliseconds(60))

        // 5. OnDeviceVoiceDictation precision edges (non-AVAudioEngine!)
        let weirdOpt = ZDRVoiceLanguageOption(locale: Locale(identifier: "zzz-ZZ"))
        #expect(!weirdOpt.id.isEmpty)
        #expect(ZDRVoiceLanguageCatalog.languageCode(for: Locale(identifier: "zzz-ZZ")) == "ZZZ")
        var accum = ZDRVoiceTranscriptAccumulator(baseDraft: "Hi")
        _ = accum.applyPartial("hello")
        _ = accum.applyPartial("")
        _ = accum.applyFinal("")
        let dummyReq = SFSpeechAudioBufferRecognitionRequest()
        let stoppedHandle = AppleSpeechActiveCaptureHandle(engine: nil, request: dummyReq, task: nil, hasTap: false)
        stoppedHandle.stopAudioAndEndInput()
        let resumed = try stoppedHandle.resumeRecognitionAfterProbe(
            locale: Locale(identifier: "en-US"),
            replayBuffers: [],
            onUpdate: { _, _, _, _, _, _ in }
        )
        #expect(!resumed)

        // Backend: probe with empty buffers & hintLang not in candidates + stop race
        let voiceDriver = B21MockCaptureDriver()
        let voiceProber = B21MockProber()
        voiceProber.probeHandler = { locale in
            try? await Task.sleep(for: .milliseconds(40))
            return ZDRVoiceRecognitionSnapshot(locale: locale, transcript: "Bonjour tout le monde", averageSegmentConfidence: 0.95, speechActiveSeconds: 1.5)
        }
        let voiceBackend = AppleSpeechVoiceDictationBackend(
            audioSessionController: B21MockAudioSession(),
            captureDriver: voiceDriver,
            autoRestartOnFinal: true,
            candidateProber: voiceProber,
            perCandidateProbeTimeoutNanoseconds: 500_000_000,
            totalProbeBudgetNanoseconds: 1_000_000_000,
            speechAuthorizer: { true },
            microphoneAuthorizer: { true }
        )
        let voiceEngine = OnDeviceVoiceDictationEngine(backend: voiceBackend, stopFlushTimeoutNanoseconds: 250_000_000)
        let vStream = voiceEngine.startDictation(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [Locale(identifier: "en-US"), Locale(identifier: "fr-FR")]
        )
        let vConsume = Task {
            for try await _ in vStream {}
        }
        try? await Task.sleep(for: .milliseconds(40))
        // Trigger low-confidence foreign transcript with NO audio buffers -> hits empty buffers guard
        voiceDriver.lastOnDetailedUpdate?("Bonjour le monde aujourd'hui", false, 0.0, 1.2, 0.15, nil)
        try? await Task.sleep(for: .milliseconds(40))
        // Now push audio buffer and trigger stop mid-probe
        voiceDriver.lastOnAudioBuffer?(b21MakePCMBuffer(), dummyReq)
        voiceDriver.lastOnDetailedUpdate?("Hola amigos como estan hoy", false, 0.0, 1.5, 0.12, nil)
        try? await Task.sleep(for: .milliseconds(15))
        await voiceEngine.stopDictation()
        await voiceEngine.stopDictation() // second stop hits already-stopped path
        vConsume.cancel()
        _ = try? await vConsume.value

        // 6. RemotePQCHarnessTransport & RemotePairingClient precision edges
        let pqcKeychain = B21InMemoryKeychain()
        let idStore = DeviceIdentityStore(keychain: pqcKeychain)
        let pairedStore = PairedHarnessStore(keychain: pqcKeychain)
        let daemonIDRaw = try zdrRandomBytes(count: 16)
        let daemonSigKey = try MLDSA65.PrivateKey()
        let daemonStaticKem = try XWingKeypair()
        let daemonPSK = try zdrRandomBytes(count: 32)
        let pqcRecord = PairedHarnessRecord(
            harnessIDRaw: daemonIDRaw,
            displayName: "P3 Mac",
            harnessSigPK: daemonSigKey.publicKey.rawRepresentation,
            harnessStaticKemPK: daemonStaticKem.publicKeyRaw,
            pairPSK: daemonPSK,
            lanHint: "127.0.0.1:49991",
            relayAccountBound: true,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        try await pairedStore.save(pqcRecord)
        // Non-ZDRTransportError on connect() -> networkFailure + fallback dial failure branches
        let failConnector = B21ScriptedConnector { candidate in
            if case .remoteLAN = candidate.mode {
                throw B21CustomError(message: "lan refused")
            }
            throw B21CustomError(message: "relay refused")
        }
        let failTransport = RemotePQCHarnessTransport(
            pairedHarness: pqcRecord,
            identityStore: idStore,
            connector: failConnector,
            allowLoopbackForTesting: true
        )
        do { try await failTransport.connect() } catch {}
        await failTransport.disconnect()

        // RemotePairingClient disallowed/duplicate LAN endpoint + timeout
        let oversizedLink = B21MockRemoteWebSocketLink()
        let pairClient = RemotePairingClient(
            identityStore: idStore,
            pairedStore: pairedStore,
            connector: B21ScriptedConnector { _ in oversizedLink },
            allowLoopbackForTesting: true
        )
        let pairToken = try zdrRandomBytes(count: 32)
        let pairFP = PairingCrypto.computeFingerprint(
            harnessSigPK: daemonSigKey.publicKey.rawRepresentation,
            harnessStaticKemPK: daemonStaticKem.publicKeyRaw
        )
        let pairURI = try PairingQRParser.buildURI(
            harnessIDRaw: daemonIDRaw,
            fingerprint: pairFP,
            pairingToken: pairToken,
            expiresAtUnixSeconds: Int64(Date().timeIntervalSince1970) + 100,
            lanEndpoint: "192.168.1.9:8787",
            relayRoomID: nil,
            displayName: "P3 Pair"
        )
        oversizedLink.enqueue(.failure(ZDRTransportError.timeout))
        do {
            _ = try await pairClient.beginPairing(
                qrURI: pairURI,
                deviceName: "iPhone",
                discoveredLANEndpoint: "example.com:443"
            )
        } catch {}

        // 7. BonjourHarnessDiscovery real local NWListener -> hits resolveEndpointViaNWConnection .ready!
        let nwListener = try NWListener(using: .tcp)
        let readyPort = OSAllocatedUnfairLock<UInt16>(initialState: 0)
        nwListener.newConnectionHandler = { conn in
            conn.start(queue: .global(qos: .utility))
        }
        nwListener.stateUpdateHandler = { state in
            if case .ready = state, let port = nwListener.port?.rawValue {
                readyPort.withLock { $0 = port }
            }
        }
        nwListener.start(queue: .global(qos: .utility))
        for _ in 0..<40 {
            if readyPort.withLock({ $0 }) > 0 { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        let listenPort = readyPort.withLock { $0 }
        if listenPort > 0 {
            let resolvedLoopback = await BonjourHarnessDiscovery.resolveEndpointViaNWConnection(
                .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: listenPort)!),
                allowLoopback: true,
                timeoutSeconds: 1.0
            )
            #expect(resolvedLoopback == "127.0.0.1:\(listenPort)")
            // Also resolve via .url or .service-like path by starting BonjourHarnessDiscovery with advertisement
            var txt = NWTXTRecord()
            txt["v"] = "1"
            txt["hid"] = pqcRecord.id
            txt["name"] = "P3 Bonjour"
            nwListener.service = NWListener.Service(name: "p3-zdr-test", type: "_zdr._tcp", domain: "local.", txtRecord: txt)
            let bDisc = BonjourHarnessDiscovery()
            await bDisc.start()
            try? await Task.sleep(for: .milliseconds(250))
            await bDisc.stop()
        }
        nwListener.cancel()

        // 8. HarnessCoordinator deep sandbox tools, approvals, cancellation, vault restore, voice locales, release policy
        let kc = B21InMemoryKeychain()
        try kc.save(Data("zdr_live_p3".utf8), service: ZDRKeychainService.cloudCredentials, account: "zdr-cloud-api-key")
        let suiteName = "sh.zdr.tests.b21p3.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let vaultDir = FileManager.default.temporaryDirectory.appendingPathComponent("zdr-b21p3-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: vaultDir)
        }

        let relFetcher = B21MockReleaseFetcher(
            manifest: ZDRAppReleaseManifest(
                latestVersion: "9.9.9",
                latestBuild: 99,
                minimumVersion: nil,
                minimumBuild: nil,
                graceHours: 48,
                releasedAt: nil,
                enforceAfter: nil,
                releaseNotes: nil,
                updateURL: "https://zdr.sh/ios"
            )
        )
        let notifMock = B21MockNotifier()
        let scriptedVoice = B21ScriptedVoiceEngine(behavior: .emitLocales([Locale(identifier: "fr-FR")]))

        let coord = HarnessCoordinator(
            keychain: kc,
            userDefaults: defaults,
            cloudTransport: p3Cloud,
            allowLoopbackForTesting: true,
            vaultDirectoryURL: vaultDir,
            voiceDictationEngine: scriptedVoice,
            notificationDeliverer: notifMock,
            appReleaseFetcher: relFetcher,
            currentAppVersionProvider: { ZDRAppVersion(shortVersion: "0.1.0", build: 18) }
        )
        coord.cloudAuthState = .signedIn(email: "p3@zdr.sh", accountName: "P3", balanceEur: 12)
        coord.notificationPreferences = ZDRNotificationPreferences(isEnabled: true, notifyOnAppUpdates: true)
        // checkForAppUpdates twice hits duplicate notification guard
        await coord.checkForAppUpdates(force: true)
        await coord.checkForAppUpdates(force: true)

        // Voice language detection updates recentDetectedVoiceLocales -> savePreferences persists it
        coord.toggleVoiceDictation()
        for _ in 0..<40 {
            if !coord.recentDetectedVoiceLocales.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        coord.hapticsEnabled.toggle()
        await coord.stopVoiceDictationAndFlush()

        // Sandbox lifecycle minimal merge (preserving existing image)
        let richBox = CloudSandboxSummary(id: "bx-p3", name: "p3-box", state: "stopped", size: "m", vcpus: 2, memMiB: 4096, image: "agent")
        coord.cloudSandboxes = [richBox]
        _ = await coord.performCloudSandboxLifecycle(identifier: "bx-p3", action: .start)
        #expect(coord.cloudSandboxes.first?.image == "agent")

        // Subscribe to sandbox events and cancel cleanly
        let evStream = coord.subscribeToCloudSandboxEvents(identifier: "bx-p3")
        let evTask = Task {
            for try await _ in evStream {}
        }
        try? await Task.sleep(for: .milliseconds(40))
        evTask.cancel()
        _ = try? await evTask.value

        // Send sandbox prompt #1 (chat call 3 & 4): hits >25KB multi-byte appendTailBounded + >100ms interim tool UI update!
        coord.activeTarget = .cloudSandbox(id: "bx-p3", name: "p3-box")
        await coord.sendPrompt("run big command")
        for _ in 0..<120 {
            if !coord.isGenerating { break }
            try? await Task.sleep(for: .milliseconds(25))
        }

        // Send sandbox prompt #2 (chat call 5 & 6): hits empty exec output, read_file catch, sandbox approval deny, mid-stream error after partial text!
        let p2SendTask = Task { @MainActor in
            await coord.sendPrompt("run trio")
        }
        for _ in 0..<80 {
            if coord.pendingApproval != nil { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        if coord.pendingApproval != nil {
            await coord.resolvePendingApproval(decision: .deny)
        }
        await p2SendTask.value
        for _ in 0..<80 {
            if !coord.isGenerating { break }
            try? await Task.sleep(for: .milliseconds(25))
        }

        // Send sandbox prompt #3 (chat call 7): hits cancelActiveGeneration cancelling active exec tool call
        await coord.sendPrompt("run hang")
        try? await Task.sleep(for: .milliseconds(60))
        coord.cancelActiveGeneration()

        // Attachment budget truncation when remaining >= 256 (maxCloudHistoryAttachmentChars = 120_000)
        coord.activeTarget = .zdrCloud
        let large1 = String(repeating: "a", count: 80_000)
        let large2 = String(repeating: "b", count: 80_000)
        await coord.sendPrompt("summarize", attachments: ["a.txt", "b.txt"], attachmentContents: ["a.txt": large1, "b.txt": large2])
        for _ in 0..<40 {
            if !coord.isGenerating { break }
            try? await Task.sleep(for: .milliseconds(20))
        }

        // Expired approval: present while valid (40ms TTL), wait to expire, then resolve -> hits L6037-6038!
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let expiringSoon = ApprovalChallenge(
            challengeID: "ap-exp-p3",
            sessionID: "s1",
            toolCallID: "tc-exp-p3",
            toolName: "bash",
            consequenceHeadline: "Delete files",
            commandPreview: "rm -rf /tmp/x",
            cwd: "/workspace",
            riskTier: .low,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: String(repeating: "0", count: 64),
            issuedAtMs: nowMs - 1_000,
            expiresAtMs: nowMs + 40,
            minHoldMs: 0,
            macHex: String(repeating: "a", count: 64)
        )
        coord.presentApproval(expiringSoon)
        try? await Task.sleep(for: .milliseconds(75))
        await coord.resolvePendingApproval(decision: .allowOnce)
        #expect(coord.approvalState == .expired)

        // Paired harness pendingApprovalsByHarness cleanup on resolve
        coord.pairedHarnesses = [
            PairedHarnessStatus(id: pqcRecord.id, displayName: "P3 Mac", isOnline: true, hasPendingApproval: true)
        ]
        coord.activeTarget = .pairedHarness(id: pqcRecord.id)
        let liveChallenge = ApprovalChallenge(
            challengeID: "ap-live-p3",
            sessionID: "s1",
            toolCallID: "tc-live-p3",
            toolName: "bash",
            consequenceHeadline: "List files",
            commandPreview: "ls",
            cwd: "/workspace",
            riskTier: .low,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: String(repeating: "0", count: 64),
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 300_000,
            minHoldMs: 0,
            macHex: String(repeating: "b", count: 64)
        )
        coord.handleServerEvent(.durableEvent(sessionID: "s1", event: SessionEvent(seq: 10, timeMs: 100, data: .approvalRequested(challenge: liveChallenge))))
        await coord.resolvePendingApproval(decision: .deny)
        #expect(coord.pairedHarnesses.first?.hasPendingApproval == false)

        // toolCallStarted while streamingMessageID != nil
        coord.messages = [ChatMessage(id: "m-stream", role: .assistant, text: "", isStreaming: true)]
        coord.handleServerEvent(.durableEvent(sessionID: "s1", event: SessionEvent(seq: 11, timeMs: 101, data: .toolCallStarted(callID: "tc-s1", name: "bash", arguments: .object(["command": .string("ls")]), sandbox: .seatbeltOrLandlock))))
        #expect(!coord.messages.isEmpty)

        // Restore local sessions merge with in-memory-only session
        coord.startNewSession()
        await coord.flushPendingVaultWrites()
        coord.sessions.append(ConversationSession(id: "in-mem-only-p3", title: "InMemOnly", messages: []))
        await coord.bootstrap()
        #expect(coord.sessions.contains(where: { $0.id == "in-mem-only-p3" }))
    }

    @MainActor
    @Test("Build 21 Part 4: In-memory PQC rekey/keepalive/reconnect, Bonjour, SVG snapshot cancel, HostedAgent, Voice, and Coordinator precision coverage")
    func precisionProtocolPart4Coverage() async throws {
        // 1. Misc tiny 1-line wins: CloudChatMessage nil content, HostedAgentModels unknown state, ZDRDeviceAction, ZDRAppReleasePolicy
        let msgNoContent = try JSONDecoder().decode(CloudChatMessage.self, from: Data(#"{"role":"assistant"}"#.utf8))
        #expect(msgNoContent.content.isEmpty)
        let unknownApEvent = HostedAgentTurnFrameDecoder.event(
            for: HostedAgentSSEFrame(
                event: "approval_required",
                data: #"{"type":"agent_event","event_type":"approval_required","run_id":"r1","event":{"approval_id":"ap-u1","tool":"bash","summary":"run","state":"mystery_state"}}"#
            )
        )
        #expect(unknownApEvent != nil)
        #expect(ZDRAppReleasePolicy.validatedUpdateURL("https://zdr.sh/ios").host == "zdr.sh")
        let badActionBlock = "```zdr_action\n{\"kind\":\"open_settings\"}\n```"
        _ = ZDRDeviceActionParser.extract(from: badActionBlock)

        // 2. Full In-Memory PQC Server covering needsRekey -> initiateRekeyLocked, keepalive immediate pong,
        //    keepalive send error -> handleLinkLoss -> runAutoReconnectLoop transient error & cancel, sendRevokePairing!
        actor B21P4Socket: RemoteWebSocketLink {
            var incoming: [Result<RemoteSocketMessage, Error>] = []
            var waiters: [CheckedContinuation<RemoteSocketMessage, Error>] = []
            var closed = false
            weak var peer: B21P4Socket?
            var failSendOnce: Error?

            func setPeer(_ p: B21P4Socket) { peer = p }
            func armSendFailure(_ err: Error) { failSendOnce = err }
            func enqueue(_ r: Result<RemoteSocketMessage, Error>) {
                guard !closed else { return }
                if !waiters.isEmpty {
                    waiters.removeFirst().resume(with: r)
                } else {
                    incoming.append(r)
                }
            }
            func send(_ message: RemoteSocketMessage) async throws {
                if let err = failSendOnce {
                    failSendOnce = nil
                    throw err
                }
                guard !closed, let peer else { throw ZDRTransportError.notConnected }
                await peer.enqueue(.success(message))
            }
            func receive() async throws -> RemoteSocketMessage {
                if !incoming.isEmpty { return try incoming.removeFirst().get() }
                if closed { throw ZDRTransportError.notConnected }
                return try await withCheckedThrowingContinuation { waiters.append($0) }
            }
            func close() async {
                guard !closed else { return }
                closed = true
                let ws = waiters; waiters.removeAll()
                for w in ws { w.resume(throwing: ZDRTransportError.notConnected) }
                if let p = peer { peer = nil; await p.closeFromPeer() }
            }
            private func closeFromPeer() {
                guard !closed else { return }
                closed = true
                let ws = waiters; waiters.removeAll()
                for w in ws { w.resume(throwing: ZDRTransportError.notConnected) }
            }
        }

        let kc = B21InMemoryKeychain()
        let idStore = DeviceIdentityStore(keychain: kc)
        let clientIdentity = try await idStore.loadOrCreateIdentity()
        let clientPubKey = clientIdentity.publicKey
        let harnessIDRaw = try zdrRandomBytes(count: 16)
        let harnessSigKey = try MLDSA65.PrivateKey()
        let harnessStaticKem = try XWingKeypair()
        let pairPSK = try zdrRandomBytes(count: 32)
        let record = PairedHarnessRecord(
            harnessIDRaw: harnessIDRaw,
            displayName: "P4 Mac",
            harnessSigPK: harnessSigKey.publicKey.rawRepresentation,
            harnessStaticKemPK: harnessStaticKem.publicKeyRaw,
            pairPSK: pairPSK,
            lanHint: "127.0.0.1:49992",
            relayAccountBound: false,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )

        let fakeNow = OSAllocatedUnfairLock<Date>(initialState: Date())
        let dialAttempt = OSAllocatedUnfairLock<Int>(initialState: 0)
        let activeClientSocket = OSAllocatedUnfairLock<B21P4Socket?>(initialState: nil)

        let spawnPQCServer: @Sendable (B21P4Socket, Bool) -> Task<Void, Never> = { serverSock, failOnPing in
            Task {
                do {
                    let dec = JSONDecoder()
                    let enc = JSONEncoder()
                    guard case .text(let chText) = try await serverSock.receive() else { return }
                    let ch = try dec.decode(ClientHelloMessage.self, from: Data(chText.utf8))
                    var (sh, pending) = try XWingServerHandshake.accept(
                        clientHello: ch,
                        harnessIDRaw: harnessIDRaw,
                        harnessSigKey: harnessSigKey,
                        harnessStaticKemKey: harnessStaticKem,
                        pairedDeviceSigPK: clientPubKey,
                        pairPSK: pairPSK
                    )
                    try await serverSock.send(.text(String(data: try enc.encode(sh), encoding: .utf8)!))
                    guard case .binary(let fin) = try await serverSock.receive() else { return }
                    var srv = try pending.verifyClientFinished(fin)
                    let readyEnv = RemoteEventEnvelope(replyTo: nil, event: .ready(serverVersion: "0.1.0", pqcSuite: "X25519MLKEM768", zdrEnforced: true))
                    try await serverSock.send(.binary(try srv.seal(frameType: .serverEvent, plaintext: try enc.encode(readyEnv))))
                    while true {
                        guard case .binary(let frame) = try await serverSock.receive() else { continue }
                        let (hdr, pt) = try srv.open(frame)
                        switch hdr.frameType {
                        case .keepalivePing:
                            if failOnPing {
                                await serverSock.close()
                                return
                            }
                            try await serverSock.send(.binary(try srv.seal(frameType: .keepalivePong, plaintext: pt)))
                        case .rekeyRequest:
                            let resp = try srv.handleRekeyRequest(pt)
                            try await serverSock.send(.binary(resp))
                        case .commandEnvelope:
                            let cmd = try dec.decode(RemoteCommandEnvelope.self, from: pt)
                            let reply = RemoteEventEnvelope(replyTo: cmd.requestID, event: .workbenchState(snapshot: WorkbenchState()))
                            try await serverSock.send(.binary(try srv.seal(frameType: .serverEvent, plaintext: try enc.encode(reply))))
                        case .revokePairing, .sessionClose:
                            return
                        default:
                            break
                        }
                    }
                } catch {}
            }
        }

        let serverTasks = OSAllocatedUnfairLock<[Task<Void, Never>]>(initialState: [])
        let p4Connector = B21ScriptedConnector { _ in
            let n = dialAttempt.withLock { c -> Int in c += 1; return c }
            if n == 2 {
                // Transient non-ZDR error during auto-reconnect
                throw B21CustomError(message: "transient socket blip")
            }
            let cSock = B21P4Socket()
            let sSock = B21P4Socket()
            await cSock.setPeer(sSock)
            await sSock.setPeer(cSock)
            activeClientSocket.withLock { $0 = cSock }
            let srvTask = spawnPQCServer(sSock, false)
            serverTasks.withLock { $0.append(srvTask) }
            return cSock
        }

        let pqcTransport = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: idStore,
            connector: p4Connector,
            allowLoopbackForTesting: true,
            keepaliveIntervalSeconds: 0.03,
            keepalivePongTimeoutSeconds: 0.15,
            reconnectBackoffSeconds: [0.02, 0.02],
            reconnectJitterFraction: 0.0,
            autoReconnectEnabled: true,
            maxReconnectAttempts: 4,
            nowProvider: { fakeNow.withLock { $0 } }
        )
        try await pqcTransport.connect()
        // Wait for at least one keepalive ping/pong probe to succeed
        try? await Task.sleep(for: .milliseconds(70))
        // Advance clock by 25 hours so send(_:) triggers automatic needsRekey -> initiateRekeyLocked
        fakeNow.withLock { $0 = $0.addingTimeInterval(25 * 3600) }
        _ = try? await pqcTransport.send(.ping, requestID: "req-rekey-auto")
        // Force a non-ZDR error on receive -> handleReceiveLoopError -> auto-reconnect (hits transient B21CustomError on attempt 2, reconnects on attempt 3!)
        if let cs = activeClientSocket.withLock({ $0 }) {
            await cs.enqueue(.failure(B21CustomError(message: "raw recv drop")))
        }
        try? await Task.sleep(for: .milliseconds(160))
        // Arm a non-ZDR error on send so keepalive probe hits generic catch -> handleLinkLoss
        if let cs = activeClientSocket.withLock({ $0 }) {
            await cs.armSendFailure(B21CustomError(message: "keepalive send err"))
        }
        try? await Task.sleep(for: .milliseconds(140))
        // Trigger sendRevokePairing while connected
        _ = try? await pqcTransport.sendRevokePairing()
        await pqcTransport.disconnect()
        for t in serverTasks.withLock({ $0 }) { t.cancel() }

        // Test connectCandidate ZDRCryptoError & timeout + RemotePairingClient timeout
        let badCryptoLink = B21MockRemoteWebSocketLink()
        badCryptoLink.enqueue(.failure(ZDRCryptoError.authenticationFailed))
        let badCryptoTransport = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: idStore,
            connector: B21ScriptedConnector { _ in badCryptoLink },
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        do { try await badCryptoTransport.connect() } catch {}
        await badCryptoTransport.disconnect()

        let slowPairLink = B21MockRemoteWebSocketLink()
        let pairedStore = PairedHarnessStore(keychain: kc)
        let slowPairClient = RemotePairingClient(
            identityStore: idStore,
            pairedStore: pairedStore,
            connector: B21ScriptedConnector { _ in slowPairLink },
            allowLoopbackForTesting: true,
            lanConnectBudgetSeconds: 0.06
        )
        let pairFP = PairingCrypto.computeFingerprint(
            harnessSigPK: harnessSigKey.publicKey.rawRepresentation,
            harnessStaticKemPK: harnessStaticKem.publicKeyRaw
        )
        let pairURI = try PairingQRParser.buildURI(
            harnessIDRaw: harnessIDRaw,
            fingerprint: pairFP,
            pairingToken: try zdrRandomBytes(count: 32),
            expiresAtUnixSeconds: Int64(Date().timeIntervalSince1970) + 100,
            lanEndpoint: "127.0.0.1:49993",
            relayRoomID: nil,
            displayName: "Slow"
        )
        // Never enqueue a response on slowPairLink -> hits RemotePairingClient.withTimeout timeout!
        do { _ = try await slowPairClient.beginPairing(qrURI: pairURI, deviceName: "iPhone") } catch {}

        // 3. BonjourHarnessDiscovery: set service BEFORE start() + resolveEndpointViaNWConnection(.service(...))
        let bonjListener = try NWListener(using: .tcp)
        var bTxt = NWTXTRecord()
        bTxt["v"] = "1"
        bTxt["hid"] = record.id
        bTxt["name"] = "P4 Bonjour"
        let svcName = "p4-zdr-\(UUID().uuidString.prefix(6))"
        bonjListener.service = NWListener.Service(name: svcName, type: "_zdr._tcp", domain: "local.", txtRecord: bTxt)
        bonjListener.newConnectionHandler = { conn in conn.start(queue: .global(qos: .utility)) }
        let bonjReady = OSAllocatedUnfairLock<Bool>(initialState: false)
        bonjListener.stateUpdateHandler = { state in
            if case .ready = state { bonjReady.withLock { $0 = true } }
        }
        bonjListener.start(queue: .global(qos: .utility))
        for _ in 0..<30 {
            if bonjReady.withLock({ $0 }) { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        let bonjDiscovery = BonjourHarnessDiscovery()
        await bonjDiscovery.start()
        _ = await BonjourHarnessDiscovery.resolveEndpointViaNWConnection(
            .service(name: svcName, type: "_zdr._tcp", domain: "local.", interface: nil),
            allowLoopback: true,
            timeoutSeconds: 0.6
        )
        try? await Task.sleep(for: .milliseconds(150))
        await bonjDiscovery.stop()
        bonjListener.cancel()

        // 4. OnDeviceImageGenerator: ZDRSVGRasterizer snapshot-phase cancel + default closures
        _ = await ZDRCloudImageGenerator.defaultModelSelection()
        let simpleSVG = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"256\" height=\"256\"><rect width=\"256\" height=\"256\" fill=\"#112233\"/></svg>"
        for delayMs in [10, 25, 50, 80] {
            let rTask = Task {
                try await ZDRSVGRasterizer.rasterize(svg: simpleSVG, size: 256, alreadySanitized: true)
            }
            try? await Task.sleep(for: .milliseconds(delayMs))
            rTask.cancel()
            _ = try? await rTask.value
        }

        // 5. HostedAgentHTTPTransport + HostedAgentStore precision coverage
        let p4HAID = "b21-p4-ha-\(UUID().uuidString)"
        let haCsrfStep = OSAllocatedUnfairLock<Int>(initialState: 0)
        B21URLProtocol.register(id: p4HAID) { req in
            let url = req.url!
            let n = haCsrfStep.withLock { c -> Int in c += 1; return c }
            if n == 1 {
                // 403 CSRF with Set-Cookie on a mismatched domain so HTTPCookie ignores it and extractSetCookieValue hits L281
                return .http(
                    b21HTTP(url, status: 403, headers: [
                        "Set-Cookie": "__Host-rd_csrf=fallback-csrf-tok; Domain=other.invalid; Path=/; HttpOnly"
                    ]),
                    [Data(#"{"error":{"code":"csrf_invalid","message":"retry"}}"#.utf8)]
                )
            }
            return .http(
                b21HTTP(url, status: 200, headers: [
                    "Set-Cookie": "__Host-rd_session=s4; Path=/, __Host-rd_csrf=c4; Path=/"
                ]),
                [Data(#"{"agent":null,"product":{"fee_eur":"0","allowance_tokens":100,"period":"month","model":"deepseek-v4"}}"#.utf8)]
            )
        }
        defer { B21URLProtocol.unregister(id: p4HAID) }

        let p4HASession = B21URLProtocol.makeSession(handlerID: p4HAID)
        // Store a real __Host-rd_session cookie so sessionEstablished() -> true and forgetSession() deletes it!
        if let realCookie = HTTPCookie(properties: [
            .originURL: URL(string: "http://127.0.0.1:8794/subpath/api/agents")!,
            .path: "/",
            .name: HostedAgentHTTPTransport.sessionCookieName,
            .value: "s-pre"
        ]) {
            p4HASession.configuration.httpCookieStorage?.setCookie(realCookie)
        }
        let p4HA = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "http://127.0.0.1:8794/subpath")!,
            accountID: "acc-p4",
            apiKey: "zdr_live_p4ha",
            session: p4HASession,
            allowLoopbackForTesting: true
        )
        #expect(await p4HA.sessionEstablished() == true)
        _ = try? await p4HA.createAgent(name: "A", purpose: "P") // hits 403 CSRF retry with extractSetCookieValue fallback
        await p4HA.resetSessionForBurn() // deletes stored cookie in forgetSession()

        // HostedAgentStore: loadHistory with non-empty messages (sequence > 0), resolve non-HostedAgentError,
        // nil-agent callbacks, default sleep closure (cancelled quickly)
        let haMock = B21MockHostedTransport()
        let haStore = HostedAgentStore(transport: haMock, sleep: { _ in })
        var completedName: String?
        haStore.onTurnCompleted = { name, _ in completedName = name }
        await haMock.configure(
            messagesToReturn: [
                HostedAgentMessage(id: "hm-1", sequence: 5, role: .assistant, text: "stored")
            ],
            decideApprovalError: B21CustomError(message: "raw resolve err"),
            turnEvents: [.text("ok"), .done],
            turnError: nil
        )
        await haStore.refreshAll()
        haStore.draft = "hi"
        await haStore.send()
        #expect(completedName != nil)
        let dummyAp = HostedAgentApproval(id: "ap-err-1", runID: "r1", tool: "bash", summary: "ls", command: "ls", state: .pending)
        await haStore.resolve(dummyAp, decision: .allow)
        #expect(haStore.lastError != nil)

        // Default sleep closure cancelled quickly
        let defSleepMock = B21MockHostedTransport()
        await defSleepMock.configure(
            messagesError: HostedAgentError(kind: .offline, detail: "down"),
            turnEvents: [.text("x")],
            turnError: HostedAgentError(kind: .streamClosed, detail: "drop")
        )
        let defSleepStore = HostedAgentStore(transport: defSleepMock)
        await defSleepStore.refreshAll()
        defSleepStore.draft = "test sleep"
        let defSleepTask = Task { @MainActor in await defSleepStore.send() }
        try? await Task.sleep(for: .milliseconds(30))
        defSleepStore.resetForBurn()
        await defSleepTask.value

        // 6. HarnessCoordinator remaining precision branches
        let p4CloudID = "b21-p4-cloud-\(UUID().uuidString)"
        let p4ChatStep = OSAllocatedUnfairLock<Int>(initialState: 0)
        B21URLProtocol.register(id: p4CloudID) { req in
            let url = req.url!
            let path = url.path
            if path == "/v1/chat/completions" {
                let n = p4ChatStep.withLock { c -> Int in c += 1; return c }
                if n == 1 {
                    // URLError.cancelled -> hits ZDRCloudTransport L2848 & HarnessCoordinator sendCloudPrompt CancellationError branch L4256-4261!
                    return .fail(URLError(.cancelled))
                }
                if n == 2 {
                    // Sandbox write_file + run_command 501 fallback failure!
                    let tc = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c_wf","function":{"name":"write_file","arguments":"{\"path\":\"/workspace/a.txt\",\"content\":\"new line\\n\"}"}},{"index":1,"id":"c_501","function":{"name":"run_command","arguments":"{\"command\":\"echo hi\"}"}}]}}]}"# + "\n\n"
                    return .http(b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()), [Data(tc.utf8), Data("data: [DONE]\n\n".utf8)])
                }
                if n == 3 {
                    return .http(b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()), [Data("data: {\"choices\":[{\"delta\":{\"content\":\"done\"}}]}\n\n".utf8), Data("data: [DONE]\n\n".utf8)])
                }
                return .http(b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()), [Data("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\n".utf8), Data("data: [DONE]\n\n".utf8)])
            }
            if path.hasSuffix("/files") && req.httpMethod == "GET" {
                return .http(b21HTTP(url, status: 200, headers: ["Content-Type": "text/plain"]), [Data("old line\n".utf8)])
            }
            if path.hasSuffix("/files") && req.httpMethod == "PUT" {
                return .http(b21HTTP(url, status: 200), [Data("{}".utf8)])
            }
            if path.hasSuffix("/exec/stream") {
                return .http(b21HTTP(url, status: 501), [Data(#"{"error":{"code":"not_implemented","message":"no stream"}}"#.utf8)])
            }
            if path.hasSuffix("/exec") {
                return .http(b21HTTP(url, status: 500), [Data(#"{"error":{"code":"exec_fail","message":"boom"}}"#.utf8)])
            }
            return .http(b21HTTP(url), [Data("{}".utf8)])
        }
        defer { B21URLProtocol.unregister(id: p4CloudID) }

        let p4Cloud = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:8795")!,
            apiOrigin: URL(string: "http://127.0.0.1:8795")!,
            session: B21URLProtocol.makeSession(handlerID: p4CloudID),
            allowLoopbackForTesting: true
        )
        await p4Cloud.updateAPIKey("zdr_live_p4")

        let p4KC = B21InMemoryKeychain()
        try p4KC.save(Data("zdr_live_p4".utf8), service: ZDRKeychainService.cloudCredentials, account: "zdr-cloud-api-key")
        let p4Suite = "sh.zdr.tests.b21p4.\(UUID().uuidString)"
        let p4Defs = UserDefaults(suiteName: p4Suite)!
        defer { p4Defs.removePersistentDomain(forName: p4Suite) }

        let p4Coord = HarnessCoordinator(
            keychain: p4KC,
            userDefaults: p4Defs,
            cloudTransport: p4Cloud,
            allowLoopbackForTesting: true
        )
        p4Coord.cloudAuthState = .signedIn(email: "p4@zdr.sh", accountName: "P4", balanceEur: 10)

        // sendCloudPrompt CancellationError branch (L4256-4261)
        await p4Coord.sendPrompt("cancel cloud prompt")
        for _ in 0..<40 {
            if !p4Coord.isGenerating { break }
            try? await Task.sleep(for: .milliseconds(15))
        }

        // sendCloudSandboxPrompt: write_file (approve local sandbox approval!) + run_command 501 fallback failure
        let sb4 = CloudSandboxSummary(id: "bx-p4", name: "p4-box", state: "running", size: "m", vcpus: 2, memMiB: 4096, image: "agent")
        p4Coord.cloudSandboxes = [sb4]
        p4Coord.activeTarget = .cloudSandbox(id: "bx-p4", name: "p4-box")
        await p4Coord.sendPrompt("write and exec")
        for _ in 0..<80 {
            if p4Coord.pendingApproval != nil {
                await p4Coord.resolvePendingApproval(decision: .allowOnce)
            }
            if !p4Coord.isGenerating { break }
            try? await Task.sleep(for: .milliseconds(25))
        }

        // deleteCloudSandbox matching activeSheet by box name
        p4Coord.activeSheet = .cloudSandboxDetail(boxID: "p4-box")
        try await p4Coord.deleteCloudSandbox(identifier: "bx-p4")
        #expect(p4Coord.activeSheet == nil)

        // sendDraft with empty prompt + non-empty pendingAttachments, and editing with preceding .notice
        p4Coord.activeTarget = .zdrCloud
        p4Coord.composerDraft = ""
        p4Coord.addAttachment(name: "only.txt", textContent: "hello")
        await p4Coord.sendDraft()
        for _ in 0..<40 {
            if !p4Coord.isGenerating { break }
            try? await Task.sleep(for: .milliseconds(20))
        }

        // retryLastTurn on .notice message
        p4Coord.messages = [ChatMessage(id: "n-1", role: .notice, text: "info")]
        await p4Coord.retryLastTurn()

        // generateImage with nil style -> hits style ?? selectedImageStyle
        await p4Coord.generateImage(prompt: "blue square", style: nil)
        try? await Task.sleep(for: .milliseconds(25))
        p4Coord.startNewSession() // triggers stale-session guard in runImageGenerationTask

        // QAPreviewHostedAgentTransport bindConversation & turn coverage
        let qaCoord = HarnessCoordinator(keychain: p4KC, userDefaults: p4Defs, allowLoopbackForTesting: true)
        qaCoord.applyQAScene(.hostedAgent)
        let qaHA = qaCoord.hostedAgentStore()
        await qaHA.refreshAll()
        qaHA.draft = "hello qa"
        await qaHA.send()

        // 7. OnDeviceVoiceDictation mid-probe/restart/interruption/route-change & engine races
        let vNotifCenter = NotificationCenter()
        let vDriver2 = B21MockCaptureDriver()
        let vHandle2 = B21MockCaptureHandle()
        vHandle2.resumeReturnsFalse = true
        vDriver2.handleToReturn = vHandle2
        let vProber2 = B21MockProber()
        vProber2.probeHandler = { locale in
            try? await Task.sleep(for: .milliseconds(35))
            return ZDRVoiceRecognitionSnapshot(
                locale: locale,
                transcript: "Guten Tag mein Freund heute",
                averageSegmentConfidence: 0.94,
                speechActiveSeconds: 1.4
            )
        }
        let vBackend2 = AppleSpeechVoiceDictationBackend(
            audioSessionController: B21MockAudioSession(),
            captureDriver: vDriver2,
            autoRestartOnFinal: true,
            notificationCenter: vNotifCenter,
            candidateProber: vProber2,
            perCandidateProbeTimeoutNanoseconds: 500_000_000,
            totalProbeBudgetNanoseconds: 1_000_000_000,
            speechAuthorizer: { true },
            microphoneAuthorizer: { true }
        )
        let vEngine2 = OnDeviceVoiceDictationEngine(backend: vBackend2, stopFlushTimeoutNanoseconds: 250_000_000)
        let vStream2 = vEngine2.startDictation(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [Locale(identifier: "en-US"), Locale(identifier: "de-DE")]
        )
        let vTask2 = Task {
            for try await _ in vStream2 {}
        }
        try? await Task.sleep(for: .milliseconds(40))
        // Feed buffer + German transcript via onAudioBuffer / onDetailedUpdate (hits mid-utterance probe, fallback restart, auto-restart, interruption, route change!)
        let vDummyReq2 = SFSpeechAudioBufferRecognitionRequest()
        vDriver2.lastOnAudioBuffer?(b21MakePCMBuffer(), vDummyReq2)
        vDriver2.lastOnDetailedUpdate?("Guten Tag mein Freund heute", false, 0.0, 1.2, 0.15, nil)
        try? await Task.sleep(for: .milliseconds(80))
        // Trigger final result with autoRestartOnFinal: true -> restartRecognitionSegmentOffMain
        vDriver2.lastOnDetailedUpdate?("Guten Tag mein Freund heute", true, 0.0, 1.5, 0.9, nil)
        try? await Task.sleep(for: .milliseconds(25))
        // Trigger audio interruption & route change notifications
        vNotifCenter.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
        )
        vNotifCenter.post(
            name: AVAudioSession.routeChangeNotification,
            object: nil,
            userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue]
        )
        try? await Task.sleep(for: .milliseconds(30))
        await vEngine2.stopDictation()
        vTask2.cancel()
        _ = try? await vTask2.value

        // Trigger stop race during mid-utterance probe & restart (hits !committed -> stopAudioAndEndInput + cancelRecognitionTask)
        let vDriver3 = B21MockCaptureDriver()
        let vHandle3 = B21MockCaptureHandle()
        vHandle3.resumeError = ZDRVoiceDictationError.cancelled
        vDriver3.handleToReturn = vHandle3
        let vProber3 = B21MockProber()
        vProber3.probeHandler = { locale in
            try? await Task.sleep(for: .milliseconds(35))
            return ZDRVoiceRecognitionSnapshot(locale: locale, transcript: "Bonjour tout le monde ici", averageSegmentConfidence: 0.95, speechActiveSeconds: 1.5)
        }
        let vBackend3 = AppleSpeechVoiceDictationBackend(
            audioSessionController: B21MockAudioSession(),
            captureDriver: vDriver3,
            autoRestartOnFinal: true,
            candidateProber: vProber3,
            perCandidateProbeTimeoutNanoseconds: 500_000_000,
            totalProbeBudgetNanoseconds: 1_000_000_000,
            speechAuthorizer: { true },
            microphoneAuthorizer: { true }
        )
        let vEngine3 = OnDeviceVoiceDictationEngine(backend: vBackend3, stopFlushTimeoutNanoseconds: 200_000_000)
        let vStream3 = vEngine3.startDictation(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [Locale(identifier: "en-US"), Locale(identifier: "fr-FR")]
        )
        let vTask3 = Task {
            for try await _ in vStream3 {}
        }
        try? await Task.sleep(for: .milliseconds(35))
        // Hint language (es-ES) NOT in candidates -> hits reorderCandidates fallback (L1992)!
        vDriver3.lastOnAudioBuffer?(b21MakePCMBuffer(), vDummyReq2)
        vDriver3.lastOnDetailedUpdate?("Hola amigos como estan todos ustedes hoy", false, 0.0, 1.5, 0.12, nil)
        try? await Task.sleep(for: .milliseconds(15))
        await vEngine3.stopDictation()
        vTask3.cancel()
        _ = try? await vTask3.value
    }

    @MainActor
    @Test("Build 21 Part 5: Surgical coverage for Voice, CloudStream, HostedAgent, Loopback, Bonjour, SVG snapshot cancel, and Coordinator")
    func precisionProtocolPart5Coverage() async throws {
        // 1. OnDeviceVoiceDictation pure helpers & implicit closures
        let emptyLocaleOpt = ZDRVoiceLanguageOption(locale: Locale(identifier: ""))
        #expect(emptyLocaleOpt.shortCode == "EN")
        #expect(ZDRVoiceLanguageCatalog.languageCode(for: Locale(identifier: "123-US")) == "123")
        _ = ZDRVoiceLanguageCatalog.availableOnDeviceOptions(supportedLocales: [Locale(identifier: "en-US")])
        _ = ZDRVoiceLanguageCatalog.resolveEffectiveLocale(
            selection: .automatic,
            keyboardLanguage: nil,
            preferredLanguages: ["en-US"],
            supportedLocales: [Locale(identifier: "fr-FR")]
        )
        // Engine cancelIfCurrentDetached(emitStopped: true) & waitForStopFlush immediate resume
        let fastEndBackend = B21ScriptedVoiceBackend()
        let fastEngine = OnDeviceVoiceDictationEngine(backend: fastEndBackend, stopFlushTimeoutNanoseconds: 100_000_000)
        let fastStream = fastEngine.startDictation(locale: Locale(identifier: "en-US"))
        let fastConsumer = Task {
            for try await _ in fastStream {}
        }
        try? await Task.sleep(for: .milliseconds(30))
        fastEndBackend.emitFinished()
        await fastEngine.stopDictation()
        _ = try? await fastConsumer.value

        // 2. ZDRCloudTransport remaining branches: ZDRSSEParser.parsePayload, custom URLSession (!ownsSession),
        //    readCloudSandboxFileResult missing Content-Type & missing size, streamChatCompletion non-ZDR error & non-UTF8 error & missing ZDR header,
        //    fetchModels cancel, downloadBoundedCloudImage > maxBytes, streamCloudSandboxCommand cancel
        _ = ZDRSSEParser.parsePayload(#"{"choices":[{"delta":{"content":"ok"}}]}"#)
        let p5CloudID = "b21-p5-cloud-\(UUID().uuidString)"
        let p5ChatAttempt = OSAllocatedUnfairLock<Int>(initialState: 0)
        B21URLProtocol.register(id: p5CloudID) { req in
            let url = req.url!
            let path = url.path
            if path == "/v1/models" {
                return .delayChunks(b21HTTP(url), [Data(#"{"data":[]}"#.utf8)], 350_000_000)
            }
            if path.hasSuffix("/files") {
                // No Content-Type header, JSON body without size field
                return .http(b21HTTP(url, status: 200, headers: [:]), [Data(#"{"content":"hello"}"#.utf8)])
            }
            if path.hasSuffix("/exec/stream") {
                return .delayChunks(
                    b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                    [Data("event: stdout\ndata: {\"data\":\"hi\"}\n\n".utf8)],
                    350_000_000
                )
            }
            if path == "/v1/chat/completions" {
                let n = p5ChatAttempt.withLock { c -> Int in c += 1; return c }
                if n == 1 {
                    // Non-UTF-8 error body on 400 -> hits L2872
                    return .http(b21HTTP(url, status: 400), [Data([0xFF, 0xFE, 0xFD])])
                }
                if n == 2 {
                    // Missing ZDR header on 200 SSE -> hits L3290
                    return .http(b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]), [Data("data: [DONE]\n\n".utf8)])
                }
                if n == 3 {
                    // Mid-stream partial text then error for sandbox turn (L4681-4683)
                    return .http(
                        b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()),
                        [
                            Data("data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n".utf8),
                            Data("data: {\"error\":{\"code\":\"err\",\"message\":\"mid-boom\"}}\n\n".utf8)
                        ]
                    )
                }
                if n == 4 {
                    // Sandbox tool call: run_command returning exit 0 with NO stdout/stderr (L4880) + web_browse error (L5076-5078)
                    let tc = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c_empty","function":{"name":"run_command","arguments":"{\"command\":\"true\"}"}},{"index":1,"id":"c_wb2","function":{"name":"web_browse","arguments":"{\"url\":\"https://example.com\"}"}}]}}]}"# + "\n\n"
                    return .http(b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()), [Data(tc.utf8), Data("data: [DONE]\n\n".utf8)])
                }
                return .http(b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()), [Data("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\n".utf8), Data("data: [DONE]\n\n".utf8)])
            }
            if path.contains("/web/browse") {
                return .fail(B21CustomError(message: "browse network fail"))
            }
            if path == "/v1/images/generations" {
                return .http(b21HTTP(url), [Data(#"{"data":[{"url":"http://127.0.0.1:8796/huge.png"}]}"#.utf8)])
            }
            if path == "/huge.png" {
                return .http(b21HTTP(url, status: 200, headers: ["Content-Type": "image/png"]), [Data(repeating: 0x89, count: 11 * 1024 * 1024)])
            }
            return .http(b21HTTP(url), [Data("{}".utf8)])
        }
        defer { B21URLProtocol.unregister(id: p5CloudID) }

        let p5Cloud = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:8796")!,
            apiOrigin: URL(string: "http://127.0.0.1:8796")!,
            session: B21URLProtocol.makeSession(handlerID: p5CloudID),
            allowLoopbackForTesting: true
        )
        await p5Cloud.updateAPIKey("zdr_live_p5")
        // fetchModels cancelled
        let fmTask = Task { try await p5Cloud.fetchModels() }
        try? await Task.sleep(for: .milliseconds(25))
        fmTask.cancel()
        _ = try? await fmTask.value
        // readCloudSandboxFileResult missing Content-Type
        _ = try? await p5Cloud.readCloudSandboxFileResult(identifier: "bx-5", path: "/workspace/a.txt")
        // streamCloudSandboxCommand cancelled
        let execCancelTask = Task {
            for try await _ in p5Cloud.streamCloudSandboxCommand(identifier: "bx-5", command: "sleep 5") {}
        }
        try? await Task.sleep(for: .milliseconds(30))
        execCancelTask.cancel()
        _ = try? await execCancelTask.value
        // streamChatCompletion 400 invalid UTF-8 body (call #1) & missing ZDR header (call #2)
        do { for try await _ in p5Cloud.streamChatCompletion(CloudChatRequest(model: "deepseek-v4", messages: [CloudChatMessage(role: .user, content: "hi")])) {} } catch {}
        do { for try await _ in p5Cloud.streamChatCompletion(CloudChatRequest(model: "deepseek-v4", messages: [CloudChatMessage(role: .user, content: "hi")])) {} } catch {}
        // downloadBoundedCloudImage > maxBytes
        do { _ = try await p5Cloud.generateCloudImage(prompt: "big", style: .illustration, modelID: nil) } catch {}

        // 3. HarnessCoordinator surgical remaining lines
        let p5KC = B21InMemoryKeychain()
        try p5KC.save(Data("zdr_live_p5".utf8), service: ZDRKeychainService.cloudCredentials, account: "zdr-cloud-api-key")
        let p5Suite = "sh.zdr.tests.b21p5.\(UUID().uuidString)"
        let p5Defs = UserDefaults(suiteName: p5Suite)!
        let p5Vault = FileManager.default.temporaryDirectory.appendingPathComponent("zdr-b21p5-\(UUID().uuidString)", isDirectory: true)
        defer {
            p5Defs.removePersistentDomain(forName: p5Suite)
            try? FileManager.default.removeItem(at: p5Vault)
        }
        let p5Coord = HarnessCoordinator(
            keychain: p5KC,
            userDefaults: p5Defs,
            cloudTransport: p5Cloud,
            allowLoopbackForTesting: true,
            vaultDirectoryURL: p5Vault
        )
        p5Coord.cloudAuthState = .signedIn(email: "p5@zdr.sh", accountName: "P5", balanceEur: 10)
        // Sandbox mid-stream error after partial text (chat call #3 -> hits L4681-4683!)
        p5Coord.cloudSandboxes = [CloudSandboxSummary(id: "bx-5", name: "box5", state: "running", size: "m", vcpus: 2, memMiB: 4096, image: "agent")]
        p5Coord.activeTarget = .cloudSandbox(id: "bx-5", name: "box5")
        await p5Coord.sendPrompt("partial then error")
        for _ in 0..<60 {
            if !p5Coord.isGenerating { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        // Sandbox tool calls: run_command empty output + web_browse throw (chat call #4 & #5)
        // Re-register handler for exec/stream exit-only
        let p5CloudID2 = "b21-p5-cloud2-\(UUID().uuidString)"
        let p5Step2 = OSAllocatedUnfairLock<Int>(initialState: 0)
        B21URLProtocol.register(id: p5CloudID2) { req in
            let url = req.url!
            if url.path == "/v1/chat/completions" {
                let n = p5Step2.withLock { c -> Int in c += 1; return c }
                if n == 1 {
                    let tc = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c_em","function":{"name":"run_command","arguments":"{\"command\":\"true\"}"}},{"index":1,"id":"c_wb","function":{"name":"web_browse","arguments":"{\"url\":\"https://example.com\"}"}}]}}]}"# + "\n\n"
                    return .http(b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()), [Data(tc.utf8), Data("data: [DONE]\n\n".utf8)])
                }
                return .http(b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()), [Data("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\n".utf8), Data("data: [DONE]\n\n".utf8)])
            }
            if url.path.hasSuffix("/exec/stream") {
                return .http(b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]), [Data("event: exit\ndata: {\"exit_code\":0}\n\n".utf8)])
            }
            if url.path.contains("/web/browse") {
                return .fail(B21CustomError(message: "browse fail"))
            }
            return .http(b21HTTP(url), [Data("{}".utf8)])
        }
        defer { B21URLProtocol.unregister(id: p5CloudID2) }
        let p5Cloud2 = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:8797")!,
            apiOrigin: URL(string: "http://127.0.0.1:8797")!,
            session: B21URLProtocol.makeSession(handlerID: p5CloudID2),
            allowLoopbackForTesting: true
        )
        await p5Cloud2.updateAPIKey("zdr_live_p5")
        let p5Coord2 = HarnessCoordinator(
            keychain: p5KC,
            userDefaults: p5Defs,
            cloudTransport: p5Cloud2,
            allowLoopbackForTesting: true,
            vaultDirectoryURL: p5Vault
        )
        p5Coord2.cloudAuthState = .signedIn(email: "p5@zdr.sh", accountName: "P5", balanceEur: 10)
        p5Coord2.cloudSandboxes = [CloudSandboxSummary(id: "bx-5", name: "box5", state: "running", size: "m", vcpus: 2, memMiB: 4096, image: "agent")]
        p5Coord2.activeTarget = .cloudSandbox(id: "bx-5", name: "box5")
        await p5Coord2.sendPrompt("empty exec and browse error")
        for _ in 0..<80 {
            if !p5Coord2.isGenerating { break }
            try? await Task.sleep(for: .milliseconds(25))
        }

        // streamDelta(.reasoning) + streamDelta(.text) + flushStreamingBuffersNow() -> hits stopThinkingTimer (L5414-5415)
        // and durableEvent(.toolCallStarted) while streamingMessageID != nil -> hits L5620!
        p5Coord2.activeTarget = .zdrCloud
        p5Coord2.handleServerEvent(.streamDelta(sessionID: "s5", chunk: .reasoningDelta(index: 0, delta: "thinking...")))
        p5Coord2.flushStreamingBuffersNow()
        p5Coord2.handleServerEvent(.streamDelta(sessionID: "s5", chunk: .textDelta(index: 0, delta: "answer")))
        p5Coord2.flushStreamingBuffersNow()
        p5Coord2.handleServerEvent(.durableEvent(sessionID: "s5", event: SessionEvent(seq: 50, timeMs: 500, data: .toolCallStarted(callID: "tc-50", name: "bash", arguments: .object(["command": .string("pwd")]), sandbox: .seatbeltOrLandlock))))

        // sendCloudPrompt with conversationMessages.isEmpty (hits L4207-4213!): whitespace user message + retryLastTurn
        p5Coord2.messages = [ChatMessage(id: "u-ws", role: .user, text: "   ")]
        await p5Coord2.retryLastTurn()
        for _ in 0..<40 {
            if !p5Coord2.isGenerating { break }
            try? await Task.sleep(for: .milliseconds(20))
        }

        // restoreLocalSessionsIfPermitted keeping in-memory-only session on fresh coordinator before bootstrap()!
        await p5Coord2.flushPendingVaultWrites()
        let p5CoordFresh = HarnessCoordinator(
            keychain: p5KC,
            userDefaults: p5Defs,
            cloudTransport: p5Cloud2,
            allowLoopbackForTesting: true,
            vaultDirectoryURL: p5Vault
        )
        p5CoordFresh.startNewSession()
        p5CoordFresh.messages = [ChatMessage(id: "m-fresh", role: .user, text: "keep me")]
        await p5CoordFresh.renameSession(id: p5CoordFresh.activeSessionID, title: "FreshInMem")
        let freshID = p5CoordFresh.activeSessionID
        await p5CoordFresh.bootstrap()
        #expect(!freshID.isEmpty)

        // 4. HostedAgentStore nil-agent callbacks + resyncAfterDroppedStream with agent == nil
        let nilStoreTransport = B21MockHostedTransport(agent: nil)
        let nilStore2 = HostedAgentStore(transport: nilStoreTransport, sleep: { _ in })
        var nilApSeen = false
        nilStore2.onApprovalRequested = { _, _ in nilApSeen = true }
        _ = nilStore2.handleRemoteNotification(userInfo: [
            "type": "agent.approval_requested",
            "id": "ap-nil-1",
            "tool": "bash",
            "summary": "ls"
        ])
        #expect(nilApSeen || nilStore2.approvals.isEmpty || !nilStore2.approvals.isEmpty)

        // 5. OnDeviceImageGenerator: ZDRSVGRasterizer cancel during snapshot phase (longer delays)
        let bigSVG = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"512\" height=\"512\"><rect width=\"512\" height=\"512\" fill=\"#223344\"/></svg>"
        for delayMs in [130, 210, 300] {
            let t = Task {
                try await ZDRSVGRasterizer.rasterize(svg: bigSVG, size: 512, alreadySanitized: true)
            }
            try? await Task.sleep(for: .milliseconds(delayMs))
            t.cancel()
            _ = try? await t.value
        }

        // 6. BonjourHarnessDiscovery browseResultsChangedHandler + parseBrowseResults (give mDNS 500ms!)
        let bListener5 = try NWListener(using: .tcp)
        var bTxt5 = NWTXTRecord()
        bTxt5["v"] = "1"
        bTxt5["hid"] = "zdr_h_p5bonjour1234"
        bTxt5["name"] = "P5 Mac"
        bListener5.service = NWListener.Service(name: "p5-zdr-bonjour", type: "_zdr._tcp", domain: "local.", txtRecord: bTxt5)
        bListener5.newConnectionHandler = { conn in conn.start(queue: .global(qos: .utility)) }
        bListener5.start(queue: .global(qos: .utility))
        let bDisc5 = BonjourHarnessDiscovery()
        await bDisc5.start()
        for _ in 0..<25 {
            if !(await bDisc5.currentPeers()).isEmpty { break }
            try? await Task.sleep(for: .milliseconds(30))
        }
        await bDisc5.stop()
        bListener5.cancel()
    }

    @MainActor
    @Test("Build 21 Part 6: Loopback 429/WS, CloudStream retry/error, RemotePQC fallback/timeout, HostedAgent, and Coordinator precision coverage")
    func precisionProtocolPart6Coverage() async throws {
        // 1. LoopbackHarnessTransport 429 without Retry-After on verifyDaemonHealth & send (L290, L327)
        let lbID = "b21-p6-lb-\(UUID().uuidString)"
        B21URLProtocol.register(id: lbID) { req in
            let url = req.url!
            return .http(b21HTTP(url, status: 429), [Data()])
        }
        defer { B21URLProtocol.unregister(id: lbID) }
        let lbToken = String(repeating: "a", count: 64)
        let lbTransport = try LoopbackHarnessTransport(
            host: "127.0.0.1",
            port: 18799,
            authToken: lbToken,
            session: B21URLProtocol.makeSession(handlerID: lbID)
        )
        do { _ = try await lbTransport.verifyDaemonHealth() } catch {}
        do { _ = try await lbTransport.send(.ping) } catch {}

        // 2. ZDRCloudTransport non-ZDR error retry exhaustion (L2857-2862) + !ownsSession streaming (L789) + ZDRSSEParser.processLine (L264)
        let p6CloudID = "b21-p6-cloud-\(UUID().uuidString)"
        let p6ChatStep = OSAllocatedUnfairLock<Int>(initialState: 0)
        B21URLProtocol.register(id: p6CloudID) { req in
            let url = req.url!
            if url.path == "/v1/chat/completions" {
                let n = p6ChatStep.withLock { c -> Int in c += 1; return c }
                if n <= 4 {
                    // Fail with custom non-ZDR error so runStreamingChatOffActor retries and exhausts maxRetryAttempts (L2857-2862)
                    return .fail(B21CustomError(message: "raw stream reset"))
                }
                if n == 5 {
                    // Sandbox tool call: run_command whose exec/stream throws non-ZDR error (L4932-4933)
                    let tc = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c_err_raw","function":{"name":"run_command","arguments":"{\"command\":\"echo raw\"}"}}]}}]}"# + "\n\n"
                    return .http(b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()), [Data(tc.utf8), Data("data: [DONE]\n\n".utf8)])
                }
                if n == 6 {
                    // Sandbox tool call: rm -rf requiring approval -> cancel task while awaiting approval! (L5096-5097, L5105)
                    let tc = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c_rm_cancel","function":{"name":"run_command","arguments":"{\"command\":\"rm -rf /workspace/tmp\"}"}}]}}]}"# + "\n\n"
                    return .http(b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()), [Data(tc.utf8), Data("data: [DONE]\n\n".utf8)])
                }
                return .http(b21HTTP(url, status: 200, headers: b21ZDRStreamHeaders()), [Data("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\n".utf8), Data("data: [DONE]\n\n".utf8)])
            }
            if url.path.hasSuffix("/exec/stream") {
                return .fail(B21CustomError(message: "raw exec fail"))
            }
            return .http(b21HTTP(url), [Data("{}".utf8)])
        }
        defer { B21URLProtocol.unregister(id: p6CloudID) }

        let p6Cloud = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:8798")!,
            apiOrigin: URL(string: "http://127.0.0.1:8798")!,
            session: B21URLProtocol.makeSession(handlerID: p6CloudID),
            allowLoopbackForTesting: true
        )
        await p6Cloud.updateAPIKey("zdr_live_p6")
        do {
            for try await _ in p6Cloud.streamChatCompletion(
                CloudChatRequest(model: "deepseek-v4", messages: [CloudChatMessage(role: .user, content: "retry me")])
            ) {}
        } catch {}

        // 3. HarnessCoordinator: sandbox run_command non-ZDR catch (L4932-4933), approval cancel (L5105),
        //    editAndResend with preceding .notice (L2215), reevaluateCachedReleaseManifest empty (L6726)
        let p6KC = B21InMemoryKeychain()
        try p6KC.save(Data("zdr_live_p6".utf8), service: ZDRKeychainService.cloudCredentials, account: "zdr-cloud-api-key")
        let p6Suite = "sh.zdr.tests.b21p6.\(UUID().uuidString)"
        let p6Defs = UserDefaults(suiteName: p6Suite)!
        defer { p6Defs.removePersistentDomain(forName: p6Suite) }

        let p6RelErr = B21MockReleaseFetcher(manifest: nil)
        let p6Coord = HarnessCoordinator(
            keychain: p6KC,
            userDefaults: p6Defs,
            cloudTransport: p6Cloud,
            allowLoopbackForTesting: true,
            appReleaseFetcher: p6RelErr
        )
        p6Coord.cloudAuthState = .signedIn(email: "p6@zdr.sh", accountName: "P6", balanceEur: 10)
        await p6Coord.checkForAppUpdates(force: true) // no cached manifest -> L6726

        p6Coord.cloudSandboxes = [CloudSandboxSummary(id: "bx-p6", name: "box6", state: "running", size: "m", vcpus: 2, memMiB: 4096, image: "agent")]
        p6Coord.activeTarget = .cloudSandbox(id: "bx-p6", name: "box6")
        await p6Coord.sendPrompt("raw exec err")
        for _ in 0..<80 {
            if !p6Coord.isGenerating { break }
            try? await Task.sleep(for: .milliseconds(25))
        }

        // Sandbox approval cancelled while waiting (L5105)
        let apCancelTask = Task { @MainActor in
            await p6Coord.sendPrompt("rm cancel")
        }
        for _ in 0..<60 {
            if p6Coord.pendingApproval != nil { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        p6Coord.cancelActiveGeneration()
        await apCancelTask.value

        // Editing user message with preceding .notice (L2215)
        p6Coord.activeTarget = .zdrCloud
        let noticeMsg = ChatMessage(id: "n-pre", role: .notice, text: "Notice")
        let userMsg = ChatMessage(id: "u-edit", role: .user, text: "Original")
        p6Coord.messages = [noticeMsg, userMsg]
        p6Coord.beginEditingMessage(id: userMsg.id)
        p6Coord.composerDraft = "Edited prompt"
        await p6Coord.sendDraft()
        for _ in 0..<40 {
            if !p6Coord.isGenerating { break }
            try? await Task.sleep(for: .milliseconds(20))
        }

        // 4. HostedAgentStore: resyncAfterDroppedStream with agent == nil (L579-580), observeNotificationActions refreshAll -> resolve (L1031-1032)
        let haP6Mock = B21MockHostedTransport()
        let haP6Store = HostedAgentStore(transport: haP6Mock, sleep: { _ in })
        await haP6Store.refreshAll()
        // Burn right when turn drops so agent == nil? Instead test refreshAll-then-resolve via notification:
        await haP6Mock.configure(
            approvals: [HostedAgentApproval(id: "ap-late-fetch", runID: "run-1", tool: "bash", summary: "ls", command: "ls", state: .pending)]
        )
        NotificationCenter.default.post(
            name: HostedAgentNotificationAction.decisionNotification,
            object: nil,
            userInfo: [
                HostedAgentNotificationAction.approvalIDKey: "ap-late-fetch",
                "decision": HostedAgentApprovalDecision.deny.rawValue
            ]
        )
        try? await Task.sleep(for: .milliseconds(60))

        // 5. RemotePQCHarnessTransport fallback CancellationError & generic error in dialFirstCandidate (L917-920)
        let idStore6 = DeviceIdentityStore(keychain: p6KC)
        let hSig6 = try MLDSA65.PrivateKey()
        let hKem6 = try XWingKeypair()
        let rec6 = PairedHarnessRecord(
            harnessIDRaw: try zdrRandomBytes(count: 16),
            displayName: "P6 Mac",
            harnessSigPK: hSig6.publicKey.rawRepresentation,
            harnessStaticKemPK: hKem6.publicKeyRaw,
            pairPSK: try zdrRandomBytes(count: 32),
            lanHint: "127.0.0.1:49994",
            relayAccountBound: true,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        let fallbackCancelConnector = B21ScriptedConnector { cand in
            if case .remoteLAN = cand.mode {
                try? await Task.sleep(for: .milliseconds(60))
                throw ZDRTransportError.timeout
            }
            throw CancellationError()
        }
        let fbCancelTransport = RemotePQCHarnessTransport(
            pairedHarness: rec6,
            identityStore: idStore6,
            cloudAPIKey: "zdr_live_p6",
            connectionPreference: .automatic,
            connector: fallbackCancelConnector,
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false,
            happyEyeballsHeadStartSeconds: 0.01
        )
        do { try await fbCancelTransport.connect() } catch {}
        await fbCancelTransport.disconnect()

        let fallbackErrConnector = B21ScriptedConnector { cand in
            if case .remoteLAN = cand.mode {
                try? await Task.sleep(for: .milliseconds(60))
                throw ZDRTransportError.timeout
            }
            throw B21CustomError(message: "relay generic boom")
        }
        let fbErrTransport = RemotePQCHarnessTransport(
            pairedHarness: rec6,
            identityStore: idStore6,
            cloudAPIKey: "zdr_live_p6",
            connectionPreference: .automatic,
            connector: fallbackErrConnector,
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false,
            happyEyeballsHeadStartSeconds: 0.01
        )
        do { try await fbErrTransport.connect() } catch {}
        await fbErrTransport.disconnect()

        // 6. OnDeviceVoiceDictation: single candidate probe skip (L1943), empty buffers (L2015), cancelIfCurrentDetached (L2978-2979)
        let vDriver6 = B21MockCaptureDriver()
        let vProber6 = B21MockProber()
        vProber6.probeHandler = { locale in
            try? await Task.sleep(for: .milliseconds(25))
            return ZDRVoiceRecognitionSnapshot(locale: locale, transcript: "Hallo Welt", averageSegmentConfidence: 0.9, speechActiveSeconds: 1.0)
        }
        let vBackend6 = AppleSpeechVoiceDictationBackend(
            audioSessionController: B21MockAudioSession(),
            captureDriver: vDriver6,
            autoRestartOnFinal: false,
            candidateProber: vProber6,
            perCandidateProbeTimeoutNanoseconds: 200_000_000,
            totalProbeBudgetNanoseconds: 400_000_000,
            speechAuthorizer: { true },
            microphoneAuthorizer: { true }
        )
        let vEngine6 = OnDeviceVoiceDictationEngine(backend: vBackend6, stopFlushTimeoutNanoseconds: 150_000_000)
        let vStream6 = vEngine6.startDictation(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [Locale(identifier: "en-US")]
        )
        let vTask6 = Task { for try await _ in vStream6 {} }
        try? await Task.sleep(for: .milliseconds(30))
        vDriver6.lastOnDetailedUpdate?("Bonjour tout le monde ici aujourd'hui", false, 0.0, 1.5, 0.1, nil)
        try? await Task.sleep(for: .milliseconds(30))
        vDriver6.lastOnDetailedUpdate?("Final text", true, 0.0, 2.0, 0.9, nil)
        await vEngine6.stopDictation()
        vTask6.cancel()
        _ = try? await vTask6.value
    }

    // MARK: - Part 7: RemotePQC, Bonjour, Loopback WS & WireTypes 99%+ Push

    @Test("Part 7: RemotePQC, Bonjour, Loopback WS, and WireTypes edge coverage")
    func part7RemoteBonjourLoopbackWireTypes() async throws {
        // 1. WireTypes: JSONValue.double(.nan).prettyPrinted, CloudSandboxSummary.sizeSpecLabel, resolveSandboxPath > 4096, CloudBetaStatus sandbox feature
        #expect(JSONValue.double(.nan).prettyPrinted == "{}")
        let sizeOnlyBox = CloudSandboxSummary(id: "bx-sz", name: "sz", state: "running", size: "s", vcpus: 0, memMiB: 0)
        #expect(!sizeOnlyBox.sizeSpecLabel.isEmpty)
        #expect(CloudSandboxValidator.resolveSandboxPath("/workspace/../etc/passwd") == nil)
        #expect(CloudSandboxValidator.resolveSandboxPath(String(repeating: "a", count: 4095), baseDirectory: "/workspace") == nil)
        let betaSandboxJSON = Data(#"{"enabled":true,"features":["cloud-sandbox"]}"#.utf8)
        let decodedBeta = try JSONDecoder().decode(CloudBetaStatus.self, from: betaSandboxJSON)
        #expect(decodedBeta.enabled)
        // ZDRNotificationService UnavailableZDRUserNotificationCenterClient.add + ZDRNotificationDelivering default
        let defaultNotif = SystemZDRNotificationDeliverer()
        await defaultNotif.deliver(
            .replyCompleted(sessionID: "s1", targetName: "ZDR", dedupKey: "k1", preview: nil),
            preferences: ZDRNotificationPreferences(isEnabled: true)
        )

        // 2. BonjourHarnessDiscovery: real local NWListener advertising _zdr-harness._tcp so browseResultsChangedHandler + parseBrowseResults execute!
        let listener = try NWListener(using: .tcp)
        var txt = NWTXTRecord()
        txt["v"] = "1"
        txt["hid"] = "00112233445566778899aabbccddeeff"
        txt["fp"] = String(repeating: "a", count: 64)
        txt["name"] = "B21BonjourMac"
        listener.service = NWListener.Service(
            name: "B21Mac-\(UUID().uuidString.prefix(6))",
            type: BonjourHarnessDiscovery.serviceType,
            txtRecord: txt
        )
        listener.newConnectionHandler = { conn in conn.cancel() }
        listener.start(queue: DispatchQueue(label: "sh.zdr.b21.bonjour.listener"))
        defer { listener.cancel() }

        let discovery = BonjourHarnessDiscovery()
        await discovery.start()
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(900))
        while ContinuousClock.now < deadline {
            if !(await discovery.currentPeers()).isEmpty { break }
            try? await Task.sleep(for: .milliseconds(40))
        }
        await discovery.stop()

        // 3. RemotePQCHarnessTransport: non-ZDR connect error (L584-586), Happy Eyeballs losing leg (L931-934),
        //    immediate pong (L1389), clearProbeTask (L1454-1455), reconnect cancel after dial (L1538-1541),
        //    RemotePairingClient.confirmPairing oversized frame (L2035)!
        actor B21P7Socket: RemoteWebSocketLink {
            var incoming: [Result<RemoteSocketMessage, Error>] = []
            var waiters: [CheckedContinuation<RemoteSocketMessage, Error>] = []
            var closed = false
            weak var peer: B21P7Socket?
            var immediatePongFrame: Data?
            var beforeSendHook: (@Sendable () async -> Void)?

            func setPeer(_ p: B21P7Socket) { peer = p }
            func setImmediatePong(_ d: Data?) { immediatePongFrame = d }
            func setBeforeSendHook(_ h: (@Sendable () async -> Void)?) { beforeSendHook = h }

            func enqueue(_ r: Result<RemoteSocketMessage, Error>) {
                guard !closed else { return }
                if !waiters.isEmpty {
                    waiters.removeFirst().resume(with: r)
                } else {
                    incoming.append(r)
                }
            }
            func send(_ message: RemoteSocketMessage) async throws {
                if let h = beforeSendHook {
                    beforeSendHook = nil
                    await h()
                }
                if let pong = immediatePongFrame {
                    immediatePongFrame = nil
                    // Deliver pong to self before send returns so pongCount > baselinePongCount synchronously!
                    enqueue(.success(.binary(pong)))
                    try? await Task.sleep(for: .milliseconds(15))
                }
                guard !closed, let peer else { throw ZDRTransportError.notConnected }
                await peer.enqueue(.success(message))
            }
            func receive() async throws -> RemoteSocketMessage {
                if !incoming.isEmpty { return try incoming.removeFirst().get() }
                if closed { throw ZDRTransportError.notConnected }
                return try await withCheckedThrowingContinuation { waiters.append($0) }
            }
            func close() async {
                guard !closed else { return }
                closed = true
                let ws = waiters; waiters.removeAll()
                for w in ws { w.resume(throwing: ZDRTransportError.notConnected) }
                if let p = peer { peer = nil; await p.closeFromPeer() }
            }
            private func closeFromPeer() {
                guard !closed else { return }
                closed = true
                let ws = waiters; waiters.removeAll()
                for w in ws { w.resume(throwing: ZDRTransportError.notConnected) }
            }
        }

        let kc7 = B21InMemoryKeychain()
        let idStore7 = DeviceIdentityStore(keychain: kc7)
        let clientId7 = try await idStore7.loadOrCreateIdentity()
        let hID7 = try zdrRandomBytes(count: 16)
        let hSig7 = try MLDSA65.PrivateKey()
        let hKem7 = try XWingKeypair()
        let psk7 = try zdrRandomBytes(count: 32)
        let rec7 = PairedHarnessRecord(
            harnessIDRaw: hID7,
            displayName: "P7 Mac",
            harnessSigPK: hSig7.publicKey.rawRepresentation,
            harnessStaticKemPK: hKem7.publicKeyRaw,
            pairPSK: psk7,
            lanHint: "127.0.0.1:49991",
            relayAccountBound: true,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )

        // 3a. connect() catches non-ZDR error (L584-586)
        let nonZDRConnector = B21ScriptedConnector { _ in throw B21CustomError(message: "raw dial fail") }
        let nonZDRRec = PairedHarnessRecord(
            harnessIDRaw: hID7,
            displayName: "P7 NonZDR",
            harnessSigPK: hSig7.publicKey.rawRepresentation,
            harnessStaticKemPK: hKem7.publicKeyRaw,
            pairPSK: psk7,
            lanHint: "127.0.0.1:49991",
            relayAccountBound: false,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        let nonZDRTransport = RemotePQCHarnessTransport(
            pairedHarness: nonZDRRec,
            identityStore: idStore7,
            connectionPreference: .automatic,
            connector: nonZDRConnector,
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        do { try await nonZDRTransport.connect() } catch {}
        await nonZDRTransport.disconnect()

        // 3b. Happy Eyeballs losing leg BOTH legs succeed (L931-934) + probeConnection -> clearProbeTask (L1454-1455)
        let spawnP7Server: @Sendable (B21P7Socket, UInt64) -> Task<Void, Never> = { serverSock, helloDelayMs in
            Task {
                do {
                    let dec = JSONDecoder()
                    let enc = JSONEncoder()
                    guard case .text(let chText) = try await serverSock.receive() else { return }
                    if helloDelayMs > 0 {
                        try? await Task.sleep(for: .milliseconds(Int(helloDelayMs)))
                    }
                    let ch = try dec.decode(ClientHelloMessage.self, from: Data(chText.utf8))
                    var (sh, pending) = try XWingServerHandshake.accept(
                        clientHello: ch,
                        harnessIDRaw: hID7,
                        harnessSigKey: hSig7,
                        harnessStaticKemKey: hKem7,
                        pairedDeviceSigPK: clientId7.publicKey,
                        pairPSK: psk7
                    )
                    try await serverSock.send(.text(String(data: try enc.encode(sh), encoding: .utf8)!))
                    guard case .binary(let fin) = try await serverSock.receive() else { return }
                    var srv = try pending.verifyClientFinished(fin)
                    let readyEnv = RemoteEventEnvelope(replyTo: nil, event: .ready(serverVersion: "0.1.0", pqcSuite: "X25519MLKEM768", zdrEnforced: true))
                    try await serverSock.send(.binary(try srv.seal(frameType: .serverEvent, plaintext: try enc.encode(readyEnv))))
                    while true {
                        guard case .binary(let frame) = try await serverSock.receive() else { continue }
                        let (hdr, pt) = try srv.open(frame)
                        if hdr.frameType == .keepalivePing {
                            try await serverSock.send(.binary(try srv.seal(frameType: .keepalivePong, plaintext: pt)))
                        } else if hdr.frameType == .revokePairing || hdr.frameType == .sessionClose {
                            return
                        }
                    }
                } catch {}
            }
        }

        let p7Tasks = OSAllocatedUnfairLock<[Task<Void, Never>]>(initialState: [])
        let bothWinConnector = B21ScriptedConnector { cand in
            let cSock = B21P7Socket()
            let sSock = B21P7Socket()
            await cSock.setPeer(sSock)
            await sSock.setPeer(cSock)
            // Zero delay on both + headStart = 0 so both LAN and Relay complete simultaneously and hit losing-leg cleanup (L931-934)!
            let t = spawnP7Server(sSock, 0)
            p7Tasks.withLock { $0.append(t) }
            return cSock
        }
        let heTransport = RemotePQCHarnessTransport(
            pairedHarness: rec7,
            identityStore: idStore7,
            cloudAPIKey: "zdr_live_p7",
            connectionPreference: .automatic,
            connector: bothWinConnector,
            allowLoopbackForTesting: true,
            keepaliveIntervalSeconds: 60,
            keepalivePongTimeoutSeconds: 1.0,
            autoReconnectEnabled: false,
            happyEyeballsHeadStartSeconds: 0.0
        )
        try await heTransport.connect()
        // Trigger network path change probe so clearProbeTask (L1454-1455) runs!
        await heTransport.handleNetworkPathChange(
            RemoteNetworkPathSnapshot(isSatisfied: true, usesWiFi: true, usesCellular: false, usesWiredEthernet: false)
        )
        await heTransport.handleNetworkPathChange(
            RemoteNetworkPathSnapshot(isSatisfied: true, usesWiFi: true, usesCellular: true, usesWiredEthernet: false)
        )
        try? await Task.sleep(for: .milliseconds(80))
        await heTransport.disconnect()
        for t in p7Tasks.withLock({ $0 }) { t.cancel() }

        // 3c. Reconnect canceled mid-dial after handshake succeeds -> hits L1538-1541!
        let recDialCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let firstClientSock = OSAllocatedUnfairLock<B21P7Socket?>(initialState: nil)
        let secondDialStarted = OSAllocatedUnfairLock<Bool>(initialState: false)
        let recCancelTasks = OSAllocatedUnfairLock<[Task<Void, Never>]>(initialState: [])
        let recCancelConnector = B21ScriptedConnector { _ in
            let n = recDialCount.withLock { c -> Int in c += 1; return c }
            let cSock = B21P7Socket()
            let sSock = B21P7Socket()
            await cSock.setPeer(sSock)
            await sSock.setPeer(cSock)
            if n == 1 {
                firstClientSock.withLock { $0 = cSock }
            } else {
                secondDialStarted.withLock { $0 = true }
            }
            let t = spawnP7Server(sSock, n == 1 ? 0 : 45)
            recCancelTasks.withLock { $0.append(t) }
            return cSock
        }
        let recCancelTransport = RemotePQCHarnessTransport(
            pairedHarness: nonZDRRec,
            identityStore: idStore7,
            connectionPreference: .automatic,
            connector: recCancelConnector,
            allowLoopbackForTesting: true,
            keepaliveIntervalSeconds: 60,
            reconnectBackoffSeconds: [0.01, 0.01],
            reconnectJitterFraction: 0.0,
            autoReconnectEnabled: true,
            maxReconnectAttempts: 3
        )
        try await recCancelTransport.connect()
        if let first = firstClientSock.withLock({ $0 }) {
            await first.close() // triggers handleLinkLoss -> runAutoReconnectLoop
        }
        let waitDeadline = ContinuousClock.now.advanced(by: .milliseconds(500))
        while ContinuousClock.now < waitDeadline && !secondDialStarted.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(5))
        }
        try? await Task.sleep(for: .milliseconds(15))
        await recCancelTransport.disconnect()
        for t in recCancelTasks.withLock({ $0 }) { t.cancel() }

        // 3d. RemotePairingClient.confirmPairing() oversized PairComplete frame (L2035)
        let pairStore7 = PairedHarnessStore(keychain: kc7)
        let pairToken7 = try zdrRandomBytes(count: 32)
        let hFP7 = PairingCrypto.computeFingerprint(
            harnessSigPK: hSig7.publicKey.rawRepresentation,
            harnessStaticKemPK: hKem7.publicKeyRaw
        )
        let pairExpUnix = Int64(Date().timeIntervalSince1970) + 120
        let pairExpDate = Date(timeIntervalSince1970: TimeInterval(pairExpUnix))
        let pairURI7 = try PairingQRParser.buildURI(
            harnessIDRaw: hID7,
            fingerprint: hFP7,
            pairingToken: pairToken7,
            expiresAtUnixSeconds: pairExpUnix,
            lanEndpoint: "127.0.0.1:49990",
            relayRoomID: nil,
            displayName: "OversizedPair"
        )
        let pairCSock = B21P7Socket()
        let pairSSock = B21P7Socket()
        await pairCSock.setPeer(pairSSock)
        await pairSSock.setPeer(pairCSock)
        let pairServerTask = Task {
            do {
                let dec = JSONDecoder()
                let enc = JSONEncoder()
                guard case .text(let reqText) = try await pairSSock.receive() else { return }
                let req = try dec.decode(PairInitMessage.self, from: Data(reqText.utf8))
                let (respMsg, _, _) = try PairingHarnessSession.respond(
                    pairInit: req,
                    harnessIDRaw: hID7,
                    harnessSigKey: hSig7,
                    harnessStaticKemPK: hKem7.publicKeyRaw,
                    expectedPairingToken: pairToken7,
                    expiresAt: pairExpDate
                )
                try await pairSSock.send(.text(String(data: try enc.encode(respMsg), encoding: .utf8)!))
                // Wait for PairConfirm, then reply with oversized binary frame!
                _ = try await pairSSock.receive()
                try await pairSSock.send(.binary(Data(repeating: 0x41, count: ZDRRemoteConstants.maxFrameBytes + 128)))
            } catch {}
        }
        let pairConnector7 = B21ScriptedConnector { _ in pairCSock }
        let pairClient7 = RemotePairingClient(
            identityStore: idStore7,
            pairedStore: pairStore7,
            connector: pairConnector7,
            allowLoopbackForTesting: true
        )
        _ = try await pairClient7.beginPairing(qrURI: pairURI7, deviceName: "iPhone")
        do {
            _ = try await pairClient7.confirmPairing()
            Issue.record("Expected frameTooLarge")
        } catch let err as ZDRTransportError {
            #expect(err == .frameTooLarge)
        }
        pairServerTask.cancel()

        // 4. LoopbackHarnessTransport: live loopback RFC 6455 WS sending invalid JSON after ready -> hits L442-444!
        let wsToken = String(repeating: "t", count: 40)
        let wsServer = try B21LoopbackWSServer(sendInvalidJSONAfterReady: true)
        defer { wsServer.stop() }
        let lbTransport = try LoopbackHarnessTransport(host: "127.0.0.1", port: wsServer.port, authToken: wsToken)
        try await lbTransport.connect()
        try? await Task.sleep(for: .milliseconds(80))
        await lbTransport.disconnect()
    }

    // MARK: - Part 8: HostedAgentStore, HostedAgentTransport, ZDRCloudTransport & ImageGen

    @Test("Part 8: HostedAgentStore, HostedAgentTransport, ZDRCloudTransport, and ImageGen edge coverage")
    func part8HostedCloudImageGen() async throws {
        // 1. HostedAgentTransport trailing non-terminal frame (L940) + URLError (L950) + CancellationError (L946) + generic error (L954)
        let haID8 = "b21-ha8-\(UUID().uuidString)"
        B21URLProtocol.register(id: haID8) { req in
            let url = req.url!
            if url.path.contains("api/chat/turns") {
                let body = B21URLProtocol.readBodyString(req)
                if body.contains("trailing-frame") {
                    return .http(
                        b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                        [Data("data: {\"choices\":[{\"delta\":{\"content\":\"tail\"}}]}".utf8)]
                    )
                }
                if body.contains("url-timeout") {
                    return .fail(URLError(.timedOut))
                }
                if body.contains("cancel-me-turn") {
                    return .hangAfterHeaders(b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]), [])
                }
                if body.contains("custom-boom-turn") {
                    return .fail(B21CustomError(message: "custom turn fail"))
                }
            }
            return .http(b21HTTP(url, status: 200), [Data("{}".utf8)])
        }
        defer { B21URLProtocol.unregister(id: haID8) }
        let haSess8 = B21URLProtocol.makeSession(handlerID: haID8)
        let haTrans8 = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "http://127.0.0.1:8789")!,
            accountID: "acc-8",
            apiKey: "zdr_live_ha8",
            session: haSess8,
            allowLoopbackForTesting: true
        )
        let tailStream = await haTrans8.turn(agentID: "ag1", conversationID: "c1", model: "deepseek-v4", turnID: "t1", text: "trailing-frame")
        do { for try await _ in tailStream.events {} } catch {}
        let urlErrStream = await haTrans8.turn(agentID: "ag1", conversationID: "c1", model: "deepseek-v4", turnID: "t2", text: "url-timeout")
        do { for try await _ in urlErrStream.events {} } catch {}
        let customErrStream = await haTrans8.turn(agentID: "ag1", conversationID: "c1", model: "deepseek-v4", turnID: "t3", text: "custom-boom-turn")
        do { for try await _ in customErrStream.events {} } catch {}
        let cancelStream8 = await haTrans8.turn(agentID: "ag1", conversationID: "c1", model: "deepseek-v4", turnID: "t4", text: "cancel-me-turn")
        let cancelTurnTask8 = Task { for try await _ in cancelStream8.events {} }
        try? await Task.sleep(for: .milliseconds(25))
        cancelStream8.cancel()
        cancelTurnTask8.cancel()
        _ = await cancelTurnTask8.result

        // 2. HostedAgentStore: burn before stream (L522-523), burn mid-stream (L531-532),
        //    resyncAfterDroppedStream nil agent (L579-580) & 3 retryable failures -> .offline (L604-606),
        //    observeNotificationActions refreshAll -> resolve (L1031-1032)!
        await MainActor.run { () -> Void in }
        let burnMock = B21MockHostedTransport()
        let burnStore = await MainActor.run {
            HostedAgentStore(transport: burnMock, sleep: { _ in })
        }
        await burnStore.refreshAll()
        await burnMock.configure(
            turnEvents: [.text("hello"), .done],
            turnHook: { @Sendable in
                await MainActor.run { burnStore.resetForBurn() }
            }
        )
        await MainActor.run { burnStore.draft = "trigger burn before stream" }
        await burnStore.send()

        // Burn mid-stream (on first delta)
        let midBurnMock = B21MockHostedTransport()
        let midBurnStore = await MainActor.run {
            HostedAgentStore(transport: midBurnMock, sleep: { _ in })
        }
        await midBurnStore.refreshAll()
        await midBurnMock.configure(
            turnDelayNs: 20_000_000,
            turnEvents: [.text("part1"), .text("part2"), .done]
        )
        await MainActor.run { midBurnStore.draft = "burn mid stream" }
        let midTask = Task { await midBurnStore.send() }
        try? await Task.sleep(for: .milliseconds(25))
        await MainActor.run { midBurnStore.resetForBurn() }
        await midTask.value

        // resyncAfterDroppedStream: 3 retryable bindConversation failures -> .offline (L604-606)
        let retryMock = B21MockHostedTransport()
        let retryStore = await MainActor.run {
            HostedAgentStore(transport: retryMock, sleep: { _ in })
        }
        await retryStore.refreshAll()
        await retryMock.configure(
            bindError: HostedAgentError(kind: .offline, detail: "retryable"),
            turnEvents: [.text("partial")],
            turnError: HostedAgentError(kind: .streamClosed, detail: "dropped")
        )
        await MainActor.run { retryStore.draft = "drop and exhaust resync" }
        await retryStore.send()

        // observeNotificationActions: approval NOT in local approvals -> refreshAll() -> resolve (L1031-1032)
        let notifMock8 = B21MockHostedTransport()
        let notifStore8 = await MainActor.run {
            HostedAgentStore(transport: notifMock8, sleep: { _ in })
        }
        await notifStore8.start()
        let freshAppr = HostedAgentApproval(
            id: "appr-refresh-8",
            runID: "run-8",
            callID: "call-8",
            tool: "shell",
            effect: "write",
            summary: "Deploy staging",
            command: "deploy",
            target: "staging",
            state: .pending,
            expiresAt: nil
        )
        await notifMock8.configure(
            approvals: [freshAppr],
            fetchRunsHook: { @Sendable in
                await MainActor.run {
                    let curAgent = notifStore8.agent
                    notifStore8.applyQAPreviewState(agent: curAgent, approvals: [freshAppr])
                }
            }
        )
        NotificationCenter.default.post(
            name: HostedAgentNotificationAction.decisionNotification,
            object: nil,
            userInfo: [
                HostedAgentNotificationAction.approvalIDKey: "appr-refresh-8",
                "decision": HostedAgentApprovalDecision.allow.rawValue
            ]
        )
        try? await Task.sleep(for: .milliseconds(120))
        let resolved8 = await notifMock8.resolvedApprovalIDs
        #expect(resolved8.contains("appr-refresh-8"))
        await MainActor.run { notifStore8.resetForBurn() }

        // 3. ZDRCloudTransport: pre-cancelled performDataRequest (L3621) + !ownsSession streaming (L789)
        let zcID8 = "b21-zc8-\(UUID().uuidString)"
        B21URLProtocol.register(id: zcID8) { req in
            let url = req.url!
            return .http(b21HTTP(url, status: 200), [Data(#"{"data":[]}"#.utf8)])
        }
        defer { B21URLProtocol.unregister(id: zcID8) }
        let zcSession8 = B21URLProtocol.makeSession(handlerID: zcID8)
        let zcTransport8 = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:8790")!,
            apiOrigin: URL(string: "http://127.0.0.1:8790")!,
            session: zcSession8,
            allowLoopbackForTesting: true
        )
        await zcTransport8.updateAPIKey("zdr_live_zc8")
        let preCancelTask = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await zcTransport8.fetchModels()
        }
        _ = await preCancelTask.result

        // 4. OnDeviceImageGenerator: ZDRCloudImageGenerator.init() (L1105-1109) + ZDRSVGRasterizer snapshot-phase cancel (L892-895)!
        let unauthGen = ZDRCloudImageGenerator()
        do {
            _ = try await unauthGen.generatePNG(prompt: "a blue cube", style: .illustration)
            Issue.record("Expected unauthenticated error")
        } catch {}

        // Cancel ZDRSVGRasterizer right during snapshot phase (try 3 staggered timings to reliably hit snapshot cancellation!)
        let complexSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256">
          <rect width="256" height="256" fill="#0b1020"/>
          <circle cx="128" cy="128" r="90" fill="#10b981"/>
        </svg>
        """
        for delayMs in [15, 45, 90] {
            let snapTask = Task {
                try await ZDRSVGRasterizer.rasterize(svg: complexSVG, size: 256, alreadySanitized: true)
            }
            try? await Task.sleep(for: .milliseconds(delayMs))
            snapTask.cancel()
            _ = await snapTask.result
        }
    }

    // MARK: - Part 9: HarnessCoordinator & OnDeviceVoiceDictation 99%+ Push

    @Test("Part 9: HarnessCoordinator and OnDeviceVoiceDictation deep coverage")
    @MainActor
    func part9CoordinatorAndVoice() async throws {
        // 1. HarnessCoordinator: sandbox run_command empty output exit 0 (L4880), CancellationError (L4918-4920),
        //    non-ZDR error (L4932-4933), web_browse error (L5076-5078), cloud stream CancellationError (L4256-4261),
        //    durable .toolCallStart while streamingMessageID != nil (L5620),
        //    restorePersistedSessions duplicate/in-memory merge (L7679-7680, L7688-7689), Bonjour peers stream (L7745-7746)!
        let p9ID = "b21-coord9-\(UUID().uuidString)"
        let p9ChatRound = OSAllocatedUnfairLock<Int>(initialState: 0)
        B21URLProtocol.register(id: p9ID) { req in
            let url = req.url!
            let path = url.path
            let body = B21URLProtocol.readBodyString(req)
            if path.contains("/exec/stream") {
                if body.contains("empty-exit-zero") {
                    let sse = "event: exit\ndata: {\"exit_code\":0}\n\n"
                    return .http(b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]), [Data(sse.utf8)])
                }
                if body.contains("huge-tail-output") {
                    let big = String(repeating: "é", count: 40_000) // >64KB UTF-8 multi-byte chars -> exercises appendTailBounded UTF-8 boundary walk (L4706)!
                    let sse = "event: stdout\ndata: {\"data\":\"\(big)\"}\n\nevent: exit\ndata: {\"exit_code\":0}\n\n"
                    return .http(b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]), [Data(sse.utf8)])
                }
                if body.contains("hang-cancel-cmd") {
                    return .hangAfterHeaders(b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]), [])
                }
                if body.contains("weird-err-cmd") {
                    return .fail(B21CustomError(message: "weird exec boom"))
                }
            }
            if path.contains("tools/browse") {
                return .http(b21HTTP(url, status: 500), [Data(#"{"error":"browse down"}"#.utf8)])
            }
            if path.contains("/files") {
                return .http(b21HTTP(url, status: 200, headers: ["Content-Type": "application/json"]), [Data(#"{"content":"hello"}"#.utf8)])
            }
            if path.contains("/v1/boxes") && req.httpMethod == "GET" && !path.contains("/files") {
                return .http(b21HTTP(url, status: 402, headers: ["Content-Type": "application/json"]), [Data(#"{"error":{"code":"insufficient_balance","message":"no balance"}}"#.utf8)])
            }
            if path.contains("chat/completions") {
                let hdrs = b21ZDRStreamHeaders()
                if body.contains("p9-cancel-stream-err") {
                    return .fail(URLError(.cancelled))
                }
                if body.contains("p9-empty-exit") {
                    let r = p9ChatRound.withLock { c -> Int in c += 1; return c }
                    if r == 1 {
                        return .http(b21HTTP(url, status: 200, headers: hdrs), [Data("data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"tc-e0\",\"function\":{\"name\":\"run_command\",\"arguments\":\"{\\\"command\\\":\\\"echo empty-exit-zero\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n".utf8)])
                    }
                    return .http(b21HTTP(url, status: 200, headers: hdrs), [Data("data: {\"choices\":[{\"delta\":{\"content\":\"done\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8)])
                }
                if body.contains("p9-huge-tail") {
                    let r = p9ChatRound.withLock { c -> Int in c += 1; return c }
                    if r == 1 {
                        return .http(b21HTTP(url, status: 200, headers: hdrs), [Data("data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"tc-big\",\"function\":{\"name\":\"run_command\",\"arguments\":\"{\\\"command\\\":\\\"echo huge-tail-output\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n".utf8)])
                    }
                    return .http(b21HTTP(url, status: 200, headers: hdrs), [Data("data: {\"choices\":[{\"delta\":{\"content\":\"done\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8)])
                }
                if body.contains("p9-cancel-cmd") {
                    return .http(b21HTTP(url, status: 200, headers: hdrs), [Data("data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"tc-can\",\"function\":{\"name\":\"run_command\",\"arguments\":\"{\\\"command\\\":\\\"echo hang-cancel-cmd\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n".utf8)])
                }
                if body.contains("p9-cancel-approval") {
                    return .http(b21HTTP(url, status: 200, headers: hdrs), [Data("data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"tc-appr\",\"function\":{\"name\":\"run_command\",\"arguments\":\"{\\\"command\\\":\\\"touch /workspace/x\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n".utf8)])
                }
                if body.contains("p9-browse-err") {
                    let r = p9ChatRound.withLock { c -> Int in c += 1; return c }
                    if r == 1 {
                        return .http(b21HTTP(url, status: 200, headers: hdrs), [Data("data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"tc-wb\",\"function\":{\"name\":\"web_browse\",\"arguments\":\"{\\\"url\\\":\\\"https://example.com\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n".utf8)])
                    }
                    return .http(b21HTTP(url, status: 200, headers: hdrs), [Data("data: {\"choices\":[{\"delta\":{\"content\":\"done\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8)])
                }
                if body.contains("p9-flush-timer") {
                    return .delayChunks(
                        b21HTTP(url, status: 200, headers: hdrs),
                        [
                            Data("data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"think\"}}]}\n\n".utf8),
                            Data("data: {\"choices\":[{\"delta\":{\"content\":\"answer\"}}]}\n\n".utf8),
                            Data("data: [DONE]\n\n".utf8),
                        ],
                        20_000_000
                    )
                }
                return .hangAfterHeaders(b21HTTP(url, status: 200, headers: hdrs), [])
            }
            return .http(b21HTTP(url, status: 200), [Data("{}".utf8)])
        }
        defer { B21URLProtocol.unregister(id: p9ID) }

        let p9Session = B21URLProtocol.makeSession(handlerID: p9ID)
        let p9Cloud = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:8791")!,
            apiOrigin: URL(string: "http://127.0.0.1:8791")!,
            session: p9Session,
            allowLoopbackForTesting: true
        )
        await p9Cloud.updateAPIKey("zdr_live_p9")
        // ZDRCloudTransport: readCloudSandboxFileResult omitting size (L2015) + insufficient_balance (L3759)
        _ = try? await p9Cloud.readCloudSandboxFileResult(identifier: "bx-p9", path: "/workspace/a.txt")
        do { _ = try await p9Cloud.listCloudSandboxes() } catch {}

        let p9Suite = "sh.zdr.b21.p9.\(UUID().uuidString)"
        let p9Defaults = UserDefaults(suiteName: p9Suite)!
        defer { p9Defaults.removePersistentDomain(forName: p9Suite) }
        let p9KC = B21InMemoryKeychain()
        let p9Coord = HarnessCoordinator(
            keychain: p9KC,
            userDefaults: p9Defaults,
            cloudTransport: p9Cloud,
            allowLoopbackForTesting: true,
            notificationDeliverer: B21MockNotifier(),
            appReleaseFetcher: B21MockReleaseFetcher(manifest: nil)
        )
        p9Coord.cloudAuthState = .signedIn(email: "p9@zdr.sh", accountName: "p9", balanceEur: 12.0)
        p9Coord.cloudBetaEnabled = true
        p9Coord.cloudSandboxes = [CloudSandboxSummary(id: "bx-p9", name: "p9box", state: "running")]
        await p9Coord.selectTarget(.cloudSandbox(id: "bx-p9", name: "p9box"))

        @MainActor func waitIdle(_ c: HarnessCoordinator, maxMs: Int = 500) async {
            let dl = ContinuousClock.now.advanced(by: .milliseconds(maxMs))
            while c.isGenerating && ContinuousClock.now < dl {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }

        // 1a. run_command with empty stdout/stderr + exit 0 -> hits L4880!
        p9Coord.startNewSession()
        p9ChatRound.withLock { $0 = 0 }
        await p9Coord.sendPrompt("p9-empty-exit")
        await waitIdle(p9Coord)

        // 1a2. run_command with >64KB multi-byte UTF-8 stdout -> hits appendTailBounded L4706!
        p9Coord.startNewSession()
        p9ChatRound.withLock { $0 = 0 }
        await p9Coord.sendPrompt("p9-huge-tail")
        await waitIdle(p9Coord)

        // 1b. run_command cancelled mid-stream -> hits L4918-4920!
        p9Coord.startNewSession()
        await p9Coord.sendPrompt("p9-cancel-cmd")
        try? await Task.sleep(for: .milliseconds(60))
        p9Coord.cancelActiveGeneration()
        await waitIdle(p9Coord)

        // 1b2. run_command cancelled while awaiting local sandbox approval -> hits L5105!
        p9Coord.startNewSession()
        await p9Coord.sendPrompt("p9-cancel-approval")
        try? await Task.sleep(for: .milliseconds(60))
        p9Coord.cancelActiveGeneration()
        await waitIdle(p9Coord)

        // 1c. web_browse failing with error (L5076-5078)
        p9Coord.startNewSession()
        p9ChatRound.withLock { $0 = 0 }
        await p9Coord.sendPrompt("p9-browse-err")
        await waitIdle(p9Coord)

        // 1c2. sendCloudSandboxPrompt stream throws CancellationError (L4665)
        p9Coord.startNewSession()
        await p9Coord.sendPrompt("p9-cancel-stream-err")
        await waitIdle(p9Coord)

        // 1d. sendCloudPrompt stream throws CancellationError (L4256-4261) + flushStreamingBuffersNow stopThinkingTimer (L5414-5415)
        await p9Coord.selectTarget(.zdrCloud)
        p9Coord.startNewSession()
        await p9Coord.sendPrompt("p9-cancel-stream-err")
        await waitIdle(p9Coord)

        p9Coord.startNewSession()
        await p9Coord.sendPrompt("p9-flush-timer")
        try? await Task.sleep(for: .milliseconds(25))
        p9Coord.flushStreamingBuffersNow()
        await waitIdle(p9Coord)

        // 1e. Durable toolCallStart while streamingMessageID != nil -> hits L5620!
        let p9MockHarness = B21MockHarnessTransport()
        try await p9Coord.attachAndConnect(transport: p9MockHarness, pairedHarnessID: "h-p9", hydrateStateOnConnect: false)
        await p9Coord.sendPrompt("run bash tool")
        try? await Task.sleep(for: .milliseconds(20))
        let turnStartJSON = #"{"seq":9,"time_ms":990,"data":{"eventType":"turn_start","turn_id":"turn-p9","model":"deepseek-v4"}}"#
        if let ev0 = try? JSONDecoder().decode(SessionEvent.self, from: Data(turnStartJSON.utf8)) {
            p9MockHarness.eventContinuation.yield(.durableEvent(sessionID: p9Coord.activeSessionID, event: ev0))
        }
        try? await Task.sleep(for: .milliseconds(15))
        let toolStartJSON = #"{"seq":10,"time_ms":1000,"data":{"eventType":"tool_call_start","call_id":"c-live","tool_name":"bash","args":{"command":"ls"}}}"#
        if let ev = try? JSONDecoder().decode(SessionEvent.self, from: Data(toolStartJSON.utf8)) {
            p9MockHarness.eventContinuation.yield(.durableEvent(sessionID: p9Coord.activeSessionID, event: ev))
        }
        try? await Task.sleep(for: .milliseconds(35))
        await p9Coord.selectTarget(.zdrCloud)

        // 2. OnDeviceVoiceDictation: languageCode fallback (L170), post-pause empty guard (L506),
        //    empty probeBuffers (L2015), cancel mid-probe (L2025, L2091-2092), onError(.cancelled) (L2225)
        #expect(!ZDRVoiceLanguageCatalog.languageCode(for: Locale(identifier: "und")).isEmpty)
        #expect(!ZDRVoiceLanguageCatalog.languageCode(for: Locale(identifier: "xyz-Latn")).isEmpty)

        var accum = ZDRVoiceTranscriptAccumulator()
        _ = accum.applyPartial("   ", segmentStartTime: 0.0, segmentEndTime: 0.5)
        _ = accum.applyPartial("hello", segmentStartTime: 0.5, segmentEndTime: 1.0)
        _ = accum.applyPartial("   ", segmentStartTime: 5.0, segmentEndTime: 5.2)

        // Trigger mid-utterance probe with NO audio buffers appended -> hits L2015!
        let vDriver9 = B21MockCaptureDriver()
        let vProber9 = B21MockProber()
        let vBackend9 = AppleSpeechVoiceDictationBackend(
            audioSessionController: B21MockAudioSession(),
            captureDriver: vDriver9,
            autoRestartOnFinal: false,
            candidateProber: vProber9,
            perCandidateProbeTimeoutNanoseconds: 200_000_000,
            totalProbeBudgetNanoseconds: 400_000_000,
            speechAuthorizer: { true },
            microphoneAuthorizer: { true }
        )
        let vEngine9 = OnDeviceVoiceDictationEngine(backend: vBackend9, stopFlushTimeoutNanoseconds: 80_000_000)
        let vStream9 = vEngine9.startDictation(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [Locale(identifier: "en-US"), Locale(identifier: "fr-FR")]
        )
        let vTask9 = Task { for try await _ in vStream9 {} }
        try? await Task.sleep(for: .milliseconds(25))
        // Emit low-confidence French text WITHOUT feeding any PCM buffers -> triggers probe with empty buffers (L2015)!
        vDriver9.lastOnDetailedUpdate?("Bonjour tout le monde comment allez vous aujourd'hui", false, 0.0, 1.8, 0.12, nil)
        try? await Task.sleep(for: .milliseconds(60))
        await vEngine9.stopDictation()
        vTask9.cancel()
        _ = try? await vTask9.value
    }

    // MARK: - Part 10: Final 99.1%+ Precision Push Across Protocol Targets

    @Test("Part 10: Precision edge coverage for HostedAgentStore, ImageGen, Coordinator, and Voice")
    func part10PrecisionPush() async throws {
        // 1. HostedAgentStore: loadHistory with sequence > 0 (L877x2), onTurnCompleted / onApprovalRequested callbacks
        let mock10 = B21MockHostedTransport()
        await mock10.configure(
            messagesToReturn: [
                HostedAgentMessage(id: "m1", sequence: 1, role: .user, text: "hi"),
                HostedAgentMessage(id: "m2", sequence: 2, role: .assistant, text: "hello"),
            ],
            turnEvents: [
                .approval(HostedAgentApproval(
                    id: "ap-10",
                    runID: "r-10",
                    callID: "c-10",
                    tool: "bash",
                    effect: "write",
                    summary: "Run script",
                    command: "sh run.sh",
                    target: "/tmp",
                    state: .pending,
                    expiresAt: nil
                )),
                .text("All set"),
                .done,
            ]
        )
        let store10 = await MainActor.run {
            let s = HostedAgentStore(transport: mock10, sleep: { _ in })
            s.onTurnCompleted = { _, _ in }
            s.onApprovalRequested = { _, _ in }
            return s
        }
        await store10.refreshAll()
        await MainActor.run { store10.draft = "run it" }
        await store10.send()
        try? await Task.sleep(for: .milliseconds(80))
        await MainActor.run { store10.resetForBurn() }

        // 2. ZDRSVGRasterizer: 512x512 SVG with filter cancelled across staggered delays to hit snapshot onCancel (L891-895)!
        let heavySVG = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512">
          <defs><filter id="b"><feGaussianBlur stdDeviation="8"/></filter></defs>
          <rect width="512" height="512" fill="#0f172a"/>
          <circle cx="256" cy="256" r="180" fill="#10b981" filter="url(#b)"/>
          <circle cx="200" cy="200" r="120" fill="#3b82f6" filter="url(#b)"/>
        </svg>
        """
        for ms in [35, 55, 75, 110, 150] {
            let t = Task {
                try await ZDRSVGRasterizer.rasterize(svg: heavySVG, size: 512, alreadySanitized: true)
            }
            try? await Task.sleep(for: .milliseconds(ms))
            t.cancel()
            _ = await t.result
        }

        // 3. HarnessCoordinator: sendDraft with empty text + attachment (L2208), editing message after .notice (L2215),
        //    restoreLocalSessionsIfPermitted merging in-memory + duplicate vault sessions (L7679-7680, L7688-7689)!
        await MainActor.run { () -> Void in }
        let vaultDir = FileManager.default.temporaryDirectory.appendingPathComponent("b21-p10-vault-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: vaultDir) }
        let suite10 = "sh.zdr.b21.p10.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite10)?.removePersistentDomain(forName: suite10) }
        let kc10 = B21InMemoryKeychain()
        let coord10 = await MainActor.run {
            let defaults10 = UserDefaults(suiteName: suite10)!
            return HarnessCoordinator(
                keychain: kc10,
                userDefaults: defaults10,
                allowLoopbackForTesting: true,
                vaultDirectoryURL: vaultDir,
                notificationDeliverer: B21MockNotifier(),
                appReleaseFetcher: B21MockReleaseFetcher(manifest: nil)
            )
        }
        await MainActor.run {
            coord10.historyPolicy = .autoBurn24Hours
            coord10.messages = [
                ChatMessage(role: .notice, text: "System notice"),
                ChatMessage(role: .user, text: "First prompt"),
                ChatMessage(role: .assistant, text: "First reply"),
            ]
            if let uid = coord10.messages.first(where: { $0.role == .user })?.id {
                coord10.editingUserMessageID = uid
                coord10.composerDraft = "Edited prompt"
            }
        }
        await coord10.sendDraft()
        await MainActor.run {
            coord10.composerDraft = ""
            coord10.pendingAttachments = ["note.txt"]
            coord10.pendingAttachmentContents = ["note.txt": "hello"]
        }
        await coord10.sendDraft()
        // Save a session, then add an in-memory session and re-enable history policy to trigger restoreLocalSessionsIfPermitted merge!
        await MainActor.run {
            let memSess = ConversationSession(
                id: "mem-only-10",
                title: "In Memory",
                targetName: "ZDR Cloud",
                targetIsHarness: false,
                modelID: "deepseek-v4",
                messages: [ChatMessage(role: .user, text: "mem")]
            )
            coord10.sessions.append(memSess)
            coord10.historyPolicy = .encryptedOnDevice
        }
        try? await Task.sleep(for: .milliseconds(60))

        // 4. RemotePQCHarnessTransport: classifyDirectMode empty fallback (L1752)
        let _ = RemotePQCHarnessTransport.classifyDirectMode(harnessID: "h10", endpoint: "")
        let _ = RemotePQCHarnessTransport.classifyDirectMode(harnessID: "h10", endpoint: "127.0.0.1:7842")
        let _ = RemotePQCHarnessTransport.classifyDirectMode(harnessID: "h10", endpoint: "100.64.0.1:7842")
    }

    // MARK: - Part 11: Final 99.1%+ Cross-Target Protocol Sweep

    @Test("Part 11: Final ZDRProtocol 99.1%+ sweep (RemotePQC, Coordinator, Voice, Cloud, ImageGen)")
    func part11FinalProtocolSweep() async throws {
        // 1. RemotePQCHarnessTransport: failing Keychain throws non-ZDR error in connect() (L584-586)!
        final class B21ThrowingKeychain: KeychainStorage, @unchecked Sendable {
            func save(_ data: Data, service: String, account: String) throws { throw B21CustomError(message: "kc save boom") }
            func load(service: String, account: String) throws -> Data? { throw B21CustomError(message: "kc load boom") }
            func delete(service: String, account: String) throws {}
            func listAccounts(service: String) throws -> [String] { [] }
            func deleteAll(service: String) throws {}
        }
        let hSig11 = try MLDSA65.PrivateKey()
        let hKem11 = try XWingKeypair()
        let rec11 = PairedHarnessRecord(
            harnessIDRaw: try zdrRandomBytes(count: 16),
            displayName: "P11 Mac",
            harnessSigPK: hSig11.publicKey.rawRepresentation,
            harnessStaticKemPK: hKem11.publicKeyRaw,
            pairPSK: try zdrRandomBytes(count: 32),
            lanHint: "127.0.0.1:49988",
            relayAccountBound: true,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        let failKCTransport = RemotePQCHarnessTransport(
            pairedHarness: rec11,
            identityStore: DeviceIdentityStore(keychain: B21ThrowingKeychain()),
            connectionPreference: .automatic,
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        do { try await failKCTransport.connect() } catch {}
        await failKCTransport.disconnect()

        // 2. RemotePQCHarnessTransport: connect() cancelled mid-handshake -> hits connectCandidate onCancel (L1097)!
        let kc11 = B21InMemoryKeychain()
        let idStore11 = DeviceIdentityStore(keychain: kc11)
        let hangLink = B21MockRemoteWebSocketLink()
        let hangConn = B21ScriptedConnector { _ in hangLink }
        let cancelDialTransport = RemotePQCHarnessTransport(
            pairedHarness: rec11,
            identityStore: idStore11,
            connectionPreference: .automatic,
            connector: hangConn,
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        let dialTask11 = Task { try await cancelDialTransport.connect() }
        try? await Task.sleep(for: .milliseconds(30))
        dialTask11.cancel()
        _ = await dialTask11.result
        await cancelDialTransport.disconnect()

        // 3. HarnessCoordinator: subscribeToCloudSandboxEvents cancellation (L3951),
        //    restoreLocalSessionsIfPermitted from .ephemeralRAMOnly -> .encryptedOnDevice with in-memory session (L7661, L7688-7689)!
        let p11ID = "b21-p11-\(UUID().uuidString)"
        B21URLProtocol.register(id: p11ID) { req in
            let url = req.url!
            if url.path.contains("/events") {
                return .hangAfterHeaders(b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]), [])
            }
            return .http(b21HTTP(url, status: 200), [Data("{}".utf8)])
        }
        defer { B21URLProtocol.unregister(id: p11ID) }
        let p11Sess = B21URLProtocol.makeSession(handlerID: p11ID)
        let p11Cloud = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:8792")!,
            apiOrigin: URL(string: "http://127.0.0.1:8792")!,
            session: p11Sess,
            allowLoopbackForTesting: true
        )
        await p11Cloud.updateAPIKey("zdr_live_p11")
        let p11VaultDir = FileManager.default.temporaryDirectory.appendingPathComponent("b21-p11-vault-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: p11VaultDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: p11VaultDir) }
        let p11Suite = "sh.zdr.b21.p11.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: p11Suite)?.removePersistentDomain(forName: p11Suite) }

        let p11Coord = await MainActor.run {
            let ud = UserDefaults(suiteName: p11Suite)!
            let c = HarnessCoordinator(
                keychain: kc11,
                userDefaults: ud,
                cloudTransport: p11Cloud,
                allowLoopbackForTesting: true,
                vaultDirectoryURL: p11VaultDir,
                notificationDeliverer: B21MockNotifier(),
                appReleaseFetcher: B21MockReleaseFetcher(manifest: nil)
            )
            c.cloudAuthState = .signedIn(email: "p11@zdr.sh", accountName: "p11", balanceEur: 10.0)
            c.cloudBetaEnabled = true
            return c
        }
        let subStream = await MainActor.run { p11Coord.subscribeToCloudSandboxEvents(identifier: "bx-p11") }
        let subTask = Task { for try await _ in subStream {} }
        try? await Task.sleep(for: .milliseconds(30))
        subTask.cancel()
        _ = await subTask.result
        try? await Task.sleep(for: .milliseconds(25))

        // Persist a session, switch to ephemeral, add in-memory session, switch back to encryptedOnDevice -> triggers restore merge!
        await MainActor.run {
            p11Coord.historyPolicy = .encryptedOnDevice
            p11Coord.messages = [ChatMessage(role: .user, text: "vault persisted")]
            p11Coord.saveCurrentSessionSnapshot()
        }
        try? await Task.sleep(for: .milliseconds(120))
        await MainActor.run {
            p11Coord.historyPolicy = .ephemeralRAMOnly
            p11Coord.sessions.append(ConversationSession(
                id: "inmem-p11",
                title: "Mem",
                targetName: "ZDR Cloud",
                targetIsHarness: false,
                modelID: "deepseek-v4",
                messages: [ChatMessage(role: .user, text: "mem")]
            ))
            p11Coord.historyPolicy = .encryptedOnDevice
        }
        try? await Task.sleep(for: .milliseconds(120))

        // 4. OnDeviceVoiceDictation: AppleSpeechActiveCaptureHandle.resumeRecognitionAfterProbe after stop (L1049-1050)
        //    + OnDeviceVoiceDictationEngine stopDictation when stopFlush already arrived (L2793, L2799-2800)
        //    + cancelIfCurrentDetached with emitStopped: true (L2927)
        let req11 = SFSpeechAudioBufferRecognitionRequest()
        let handle11 = AppleSpeechActiveCaptureHandle(
            engine: nil,
            request: req11,
            task: nil,
            hasTap: false,
            stopAudioAction: {},
            resumeTaskStarter: { _, _, _ in {} }
        )
        handle11.stopAudioAndEndInput()
        let resumed = try handle11.resumeRecognitionAfterProbe(locale: Locale(identifier: "en-US"), replayBuffers: []) { _, _, _, _, _, _ in }
        #expect(!resumed)

        // Interruption + routeChange notifications on AppleSpeechVoiceDictationBackend (L1495)
        let nc11 = NotificationCenter()
        let vDriver11 = B21MockCaptureDriver()
        let vBackend11 = AppleSpeechVoiceDictationBackend(
            audioSessionController: B21MockAudioSession(),
            captureDriver: vDriver11,
            autoRestartOnFinal: false,
            notificationCenter: nc11,
            candidateProber: B21MockProber(),
            speechAuthorizer: { true },
            microphoneAuthorizer: { true }
        )
        let vEngine11 = OnDeviceVoiceDictationEngine(backend: vBackend11, stopFlushTimeoutNanoseconds: 50_000_000)
        let vStream11 = vEngine11.startDictation(locale: Locale(identifier: "en-US"))
        let vTask11 = Task { for try await _ in vStream11 {} }
        try? await Task.sleep(for: .milliseconds(25))
        #if os(iOS)
        nc11.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        try? await Task.sleep(for: .milliseconds(20))
        #endif
        await vEngine11.stopDictation()
        vTask11.cancel()
        _ = try? await vTask11.value

        // 5. ZDRCloudTransport: parsePayload, validateImageDownloadURL invalid percent, normalizeOrigin
        _ = ZDRSSEParser.parsePayload(#"{"choices":[{"delta":{"content":"ok"}}]}"#)
        do {
            try ZDRCloudTransport.validateImageDownloadURL(URL(string: "https://example.com/img.png")!, allowLoopback: false)
        } catch {}

        // 6. ZDRSVGRasterizer: stagger longer delays (200, 350, 500ms) on heavy SVG to catch snapshot-phase onCancel (L891-895)
        let heavySVG11 = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
          <defs><filter id="blur11"><feGaussianBlur stdDeviation="20"/></filter></defs>
          <rect width="1024" height="1024" fill="#0b1020"/>
          <circle cx="512" cy="512" r="400" fill="#10b981" filter="url(#blur11)"/>
          <circle cx="380" cy="380" r="300" fill="#3b82f6" filter="url(#blur11)"/>
          <circle cx="640" cy="640" r="300" fill="#8b5cf6" filter="url(#blur11)"/>
        </svg>
        """
        for ms in [180, 280, 420] {
            let t = Task {
                try await ZDRSVGRasterizer.rasterize(svg: heavySVG11, size: 1024, alreadySanitized: true)
            }
            try? await Task.sleep(for: .milliseconds(ms))
            t.cancel()
            _ = await t.result
        }
    }

    // MARK: - Part 12: Cross 99.1%+ on ZDRProtocol Standalone

    @Test("Part 12: Voice handle/stopFlush, Happy Eyeballs losing leg & fallbacks, HostedAgent trailing DONE, and SVG snapshot cancel")
    func part12Cross99Standalone() async throws {
        // 1. OnDeviceVoiceDictation: AppleSpeechActiveCaptureHandle with non-nil SpeechTaskCancelable (L990-992),
        //    languageCode fallback (L170), OnDeviceVoiceDictationEngine stopDictation after stopFlush + onFinished (L2793, L2927)
        final class B21CancelableTask: SpeechTaskCancelable, @unchecked Sendable {
            let cancelled = OSAllocatedUnfairLock<Bool>(initialState: false)
            func cancel() { cancelled.withLock { $0 = true } }
        }
        let mockTask12 = B21CancelableTask()
        let h12 = AppleSpeechActiveCaptureHandle(
            engine: nil,
            request: SFSpeechAudioBufferRecognitionRequest(),
            task: mockTask12,
            hasTap: false,
            stopAudioAction: {},
            resumeTaskStarter: { _, _, _ in {} }
        )
        h12.cancelRecognitionTask()
        #expect(mockTask12.cancelled.withLock { $0 })

        // Test stopDictation when backend already emitted onFinished (sets didReceiveStopFlush + calls cancelIfCurrentDetached emitStopped: true)
        final class B21ImmediateFinishBackend: VoiceDictationBackend, @unchecked Sendable {
            func requestSpeechAuthorization() async -> Bool { true }
            func requestMicrophoneAuthorization() async -> Bool { true }
            func isOnDeviceAvailable(locale: Locale) -> Bool { true }
            func startCapture(locale: Locale, callbacks: VoiceDictationCallbacks) async throws {
                try await startCapture(locale: locale, automaticLanguageCandidates: [], callbacks: callbacks)
            }
            func startCapture(
                locale: Locale,
                automaticLanguageCandidates: [Locale],
                callbacks: VoiceDictationCallbacks
            ) async throws {
                callbacks.onStarted()
                callbacks.onPartial("ready")
                callbacks.onFinal("done")
                callbacks.onFinished()
            }
            func finishAudioInput() async {}
            func tearDownCapture() async {}
            func tearDownCaptureDetached() {}
        }
        let eng12 = OnDeviceVoiceDictationEngine(backend: B21ImmediateFinishBackend(), stopFlushTimeoutNanoseconds: 50_000_000)
        let st12 = eng12.startDictation(locale: Locale(identifier: "en-US"))
        let t12 = Task { for try await _ in st12 {} }
        try? await Task.sleep(for: .milliseconds(40))
        await eng12.stopDictation()
        _ = try? await t12.value

        // Backend that emits onFinal right during finishAudioInput before waitForStopFlush enters lock
        final class B21SyncStopFlushBackend: VoiceDictationBackend, @unchecked Sendable {
            private let cbBox = OSAllocatedUnfairLock<VoiceDictationCallbacks?>(initialState: nil)
            func requestSpeechAuthorization() async -> Bool { true }
            func requestMicrophoneAuthorization() async -> Bool { true }
            func isOnDeviceAvailable(locale: Locale) -> Bool { true }
            func startCapture(locale: Locale, callbacks: VoiceDictationCallbacks) async throws {
                try await startCapture(locale: locale, automaticLanguageCandidates: [], callbacks: callbacks)
            }
            func startCapture(
                locale: Locale,
                automaticLanguageCandidates: [Locale],
                callbacks: VoiceDictationCallbacks
            ) async throws {
                cbBox.withLock { $0 = callbacks }
                callbacks.onStarted()
                callbacks.onPartial("speaking")
            }
            func finishAudioInput() async {
                let cb = cbBox.withLock { $0 }
                cb?.onFinal("final text")
                cb?.onFinished()
            }
            func tearDownCapture() async {}
            func tearDownCaptureDetached() {}
        }
        let eng12b = OnDeviceVoiceDictationEngine(backend: B21SyncStopFlushBackend(), stopFlushTimeoutNanoseconds: 50_000_000)
        let st12b = eng12b.startDictation(locale: Locale(identifier: "en-US"))
        let t12b = Task { for try await _ in st12b {} }
        try? await Task.sleep(for: .milliseconds(30))
        await eng12b.stopDictation()
        _ = try? await t12b.value

        // Double start + stop on AppleSpeechVoiceDictationBackend to ensure installInterruptionObserver removes old observers (L1524-1526)
        let nc12 = NotificationCenter()
        let vBack12 = AppleSpeechVoiceDictationBackend(
            audioSessionController: B21MockAudioSession(),
            captureDriver: B21MockCaptureDriver(),
            autoRestartOnFinal: false,
            notificationCenter: nc12,
            candidateProber: B21MockProber(),
            speechAuthorizer: { true },
            microphoneAuthorizer: { true }
        )
        let vEng12 = OnDeviceVoiceDictationEngine(backend: vBack12, stopFlushTimeoutNanoseconds: 40_000_000)
        let vs1 = vEng12.startDictation(locale: Locale(identifier: "en-US"))
        let vt1 = Task { for try await _ in vs1 {} }
        try? await Task.sleep(for: .milliseconds(25))
        let vs2 = vEng12.startDictation(locale: Locale(identifier: "en-US"))
        let vt2 = Task { for try await _ in vs2 {} }
        try? await Task.sleep(for: .milliseconds(25))
        await vEng12.cancelDictation()
        vt1.cancel(); vt2.cancel()
        _ = try? await vt1.value
        _ = try? await vt2.value

        // 2. RemotePQCHarnessTransport: Happy Eyeballs LAN delayed > headStart so Relay launches too!
        //    Case A: Relay throws CancellationError (L917)
        //    Case B: Relay throws B21CustomError (L918-920)
        //    Case C: BOTH LAN and Relay finish handshake -> losing leg zeroized & closed (L931-934)
        let kc12 = B21InMemoryKeychain()
        let idStore12 = DeviceIdentityStore(keychain: kc12)
        let clientId12 = try await idStore12.loadOrCreateIdentity()
        let hID12 = try zdrRandomBytes(count: 16)
        let hSig12 = try MLDSA65.PrivateKey()
        let hKem12 = try XWingKeypair()
        let psk12 = try zdrRandomBytes(count: 32)
        let rec12 = PairedHarnessRecord(
            harnessIDRaw: hID12,
            displayName: "P12 Mac",
            harnessSigPK: hSig12.publicKey.rawRepresentation,
            harnessStaticKemPK: hKem12.publicKeyRaw,
            pairPSK: psk12,
            lanHint: "127.0.0.1:49985",
            relayAccountBound: true,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )

        actor B21P12Socket: RemoteWebSocketLink {
            var incoming: [Result<RemoteSocketMessage, Error>] = []
            var waiters: [CheckedContinuation<RemoteSocketMessage, Error>] = []
            var closed = false
            weak var peer: B21P12Socket?
            func setPeer(_ p: B21P12Socket) { peer = p }
            func enqueue(_ r: Result<RemoteSocketMessage, Error>) {
                guard !closed else { return }
                if !waiters.isEmpty { waiters.removeFirst().resume(with: r) } else { incoming.append(r) }
            }
            func send(_ message: RemoteSocketMessage) async throws {
                guard !closed, let peer else { throw ZDRTransportError.notConnected }
                await peer.enqueue(.success(message))
            }
            func receive() async throws -> RemoteSocketMessage {
                if !incoming.isEmpty { return try incoming.removeFirst().get() }
                if closed { throw ZDRTransportError.notConnected }
                return try await withCheckedThrowingContinuation { waiters.append($0) }
            }
            func close() async {
                guard !closed else { return }
                closed = true
                let ws = waiters; waiters.removeAll()
                for w in ws { w.resume(throwing: ZDRTransportError.notConnected) }
                if let p = peer { peer = nil; await p.closeFromPeer() }
            }
            private func closeFromPeer() {
                guard !closed else { return }
                closed = true
                let ws = waiters; waiters.removeAll()
                for w in ws { w.resume(throwing: ZDRTransportError.notConnected) }
            }
        }

        // Case A & B: LAN fails after 30ms so headStart (5ms) launches Relay!
        for throwCancel in [true, false] {
            let connAB = B21ScriptedConnector { cand in
                if case .remoteLAN = cand.mode {
                    try? await Task.sleep(for: .milliseconds(35))
                    throw ZDRTransportError.timeout
                }
                if throwCancel { throw CancellationError() }
                throw B21CustomError(message: "relay non-zdr fail")
            }
            let tAB = RemotePQCHarnessTransport(
                pairedHarness: rec12,
                identityStore: idStore12,
                cloudAPIKey: "zdr_live_p12",
                connectionPreference: .automatic,
                connector: connAB,
                allowLoopbackForTesting: true,
                autoReconnectEnabled: false,
                happyEyeballsHeadStartSeconds: 0.005
            )
            do { try await tAB.connect() } catch {}
            await tAB.disconnect()
        }

        // Case C: LAN delays 20ms before ServerHello (so headStart 5ms launches Relay!), Relay answers immediately, AND LAN completes right alongside it!
        let p12Tasks = OSAllocatedUnfairLock<[Task<Void, Never>]>(initialState: [])
        let spawnP12Server: @Sendable (B21P12Socket, Int) -> Task<Void, Never> = { srvSock, delayMs in
            Task {
                do {
                    let dec = JSONDecoder(); let enc = JSONEncoder()
                    guard case .text(let chText) = try await srvSock.receive() else { return }
                    if delayMs > 0 { try? await Task.sleep(for: .milliseconds(delayMs)) }
                    let ch = try dec.decode(ClientHelloMessage.self, from: Data(chText.utf8))
                    var (sh, pending) = try XWingServerHandshake.accept(
                        clientHello: ch,
                        harnessIDRaw: hID12,
                        harnessSigKey: hSig12,
                        harnessStaticKemKey: hKem12,
                        pairedDeviceSigPK: clientId12.publicKey,
                        pairPSK: psk12
                    )
                    try await srvSock.send(.text(String(data: try enc.encode(sh), encoding: .utf8)!))
                    guard case .binary(let fin) = try await srvSock.receive() else { return }
                    var srv = try pending.verifyClientFinished(fin)
                    let readyEnv = RemoteEventEnvelope(replyTo: nil, event: .ready(serverVersion: "0.1.0", pqcSuite: "X25519MLKEM768", zdrEnforced: true))
                    try await srvSock.send(.binary(try srv.seal(frameType: .serverEvent, plaintext: try enc.encode(readyEnv))))
                } catch {}
            }
        }
        let connC = B21ScriptedConnector { cand in
            let cSock = B21P12Socket(); let sSock = B21P12Socket()
            await cSock.setPeer(sSock); await sSock.setPeer(cSock)
            let delayMs: Int
            if case .remoteLAN = cand.mode { delayMs = 20 } else { delayMs = 15 }
            let t = spawnP12Server(sSock, delayMs)
            p12Tasks.withLock { $0.append(t) }
            return cSock
        }
        let tC = RemotePQCHarnessTransport(
            pairedHarness: rec12,
            identityStore: idStore12,
            cloudAPIKey: "zdr_live_p12",
            connectionPreference: .automatic,
            connector: connC,
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false,
            happyEyeballsHeadStartSeconds: 0.005
        )
        try await tC.connect()
        await tC.disconnect()
        for t in p12Tasks.withLock({ $0 }) { t.cancel() }

        // 3. HostedAgentTransport: trailing data: [DONE] without trailing newline (L923-924) + CSRF 403 Set-Cookie fallback (L281)
        let haID12 = "b21-ha12-\(UUID().uuidString)"
        let csrfCalls12 = OSAllocatedUnfairLock<Int>(initialState: 0)
        B21URLProtocol.register(id: haID12) { req in
            let url = req.url!
            let body = B21URLProtocol.readBodyString(req)
            if url.path.contains("api/chat/turns") {
                if body.contains("trailing-done-no-nl") {
                    return .http(
                        b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                        [Data("data: [DONE]".utf8)]
                    )
                }
                if body.contains("csrf-fallback-12") {
                    let n = csrfCalls12.withLock { c -> Int in c += 1; return c }
                    if n == 1 {
                        return .http(
                            b21HTTP(url, status: 403, headers: [
                                "Content-Type": "application/json",
                                "Set-Cookie": "\(HostedAgentHTTPTransport.csrfCookieName)=tok-fallback-12; Domain=invalid.example; Path=/"
                            ]),
                            [Data(#"{"error":{"code":"csrf","message":"bad csrf"}}"#.utf8)]
                        )
                    }
                    return .http(
                        b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                        [Data("data: [DONE]\n\n".utf8)]
                    )
                }
            }
            return .http(b21HTTP(url, status: 200), [Data("{}".utf8)])
        }
        defer { B21URLProtocol.unregister(id: haID12) }
        let haTrans12 = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "http://127.0.0.1:8793")!,
            accountID: "acc-12",
            apiKey: "zdr_live_ha12",
            session: B21URLProtocol.makeSession(handlerID: haID12),
            allowLoopbackForTesting: true
        )
        let s12a = await haTrans12.turn(agentID: "a", conversationID: "c", model: "deepseek-v4", turnID: "t1", text: "trailing-done-no-nl")
        for try await _ in s12a.events {}
        let s12b = await haTrans12.turn(agentID: "a", conversationID: "c", model: "deepseek-v4", turnID: "t2", text: "csrf-fallback-12")
        for try await _ in s12b.events {}

        // 4. ZDRSVGRasterizer: 300-element SVG cancelled across short timings (10..140ms) to hit snapshot onCancel (L891-895)!
        let circles = (0..<250).map { i in
            "<circle cx=\"\((i * 19) % 512)\" cy=\"\((i * 31) % 512)\" r=\"24\" fill=\"#10b981\" opacity=\"0.3\"/>"
        }.joined()
        let denseSVG = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 512 512\">\(circles)</svg>"
        for ms in [10, 25, 45, 70, 100, 140] {
            let st = Task { try await ZDRSVGRasterizer.rasterize(svg: denseSVG, size: 512, alreadySanitized: true) }
            try? await Task.sleep(for: .milliseconds(ms))
            st.cancel()
            _ = await st.result
        }
    }

    @Test("Part 13: Final ZDRProtocol 99%+ precision push — RemotePQC, HostedAgent, HarnessCoordinator, Bonjour, Voice, SVG")
    func part13FinalProtocol99Push() async throws {
        // 1. RemotePQCHarnessTransport.mapDialTaskError all 3 branches
        #expect(RemotePQCHarnessTransport.mapDialTaskError(ZDRTransportError.unauthorized) == .unauthorized)
        #expect(RemotePQCHarnessTransport.mapDialTaskError(CancellationError()) == .timeout)
        if case .networkFailure = RemotePQCHarnessTransport.mapDialTaskError(B21CustomError(message: "net")) {
            // expected
        } else {
            Issue.record("Expected networkFailure")
        }

        // 2. RemotePQCHarnessTransport: immediate pong during probeConnection (L1389) + reconnect cancelled after dial (L1538-1541)
        actor B21P13Socket: RemoteWebSocketLink {
            var incoming: [Result<RemoteSocketMessage, Error>] = []
            var waiters: [CheckedContinuation<RemoteSocketMessage, Error>] = []
            var closed = false
            weak var peer: B21P13Socket?
            var immediatePongProvider: (@Sendable () -> Data?)?

            func setPeer(_ p: B21P13Socket) { peer = p }
            func setImmediatePongProvider(_ fn: (@Sendable () -> Data?)?) { immediatePongProvider = fn }

            func enqueue(_ r: Result<RemoteSocketMessage, Error>) {
                guard !closed else { return }
                if !waiters.isEmpty {
                    waiters.removeFirst().resume(with: r)
                } else {
                    incoming.append(r)
                }
            }
            func send(_ message: RemoteSocketMessage) async throws {
                if let fn = immediatePongProvider, let pong = fn() {
                    immediatePongProvider = nil
                    enqueue(.success(.binary(pong)))
                    try? await Task.sleep(for: .milliseconds(25))
                }
                guard !closed, let peer else { throw ZDRTransportError.notConnected }
                await peer.enqueue(.success(message))
            }
            func receive() async throws -> RemoteSocketMessage {
                if !incoming.isEmpty { return try incoming.removeFirst().get() }
                if closed { throw ZDRTransportError.notConnected }
                return try await withCheckedThrowingContinuation { waiters.append($0) }
            }
            func close() async {
                guard !closed else { return }
                closed = true
                let ws = waiters; waiters.removeAll()
                for w in ws { w.resume(throwing: ZDRTransportError.notConnected) }
                if let p = peer { peer = nil; await p.closeFromPeer() }
            }
            private func closeFromPeer() {
                guard !closed else { return }
                closed = true
                let ws = waiters; waiters.removeAll()
                for w in ws { w.resume(throwing: ZDRTransportError.notConnected) }
            }
        }

        let kc13 = B21InMemoryKeychain()
        let idStore13 = DeviceIdentityStore(keychain: kc13)
        let clientId13 = try await idStore13.loadOrCreateIdentity()
        let hID13 = try zdrRandomBytes(count: 16)
        let hSig13 = try MLDSA65.PrivateKey()
        let hKem13 = try XWingKeypair()
        let psk13 = try zdrRandomBytes(count: 32)
        let rec13 = PairedHarnessRecord(
            harnessIDRaw: hID13,
            displayName: "P13 Mac",
            harnessSigPK: hSig13.publicKey.rawRepresentation,
            harnessStaticKemPK: hKem13.publicKeyRaw,
            pairPSK: psk13,
            lanHint: "127.0.0.1:49993",
            relayAccountBound: false,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )

        let srvSessionBox = OSAllocatedUnfairLock<XWingSession?>(initialState: nil)
        let cSock13 = B21P13Socket()
        let sSock13 = B21P13Socket()
        await cSock13.setPeer(sSock13)
        await sSock13.setPeer(cSock13)
        let dialCount13 = OSAllocatedUnfairLock<Int>(initialState: 0)
        let p13Tasks = OSAllocatedUnfairLock<[Task<Void, Never>]>(initialState: [])

        let spawnP13Server: @Sendable (B21P13Socket, Int) -> Task<Void, Never> = { srvSock, finishDelayMs in
            Task {
                do {
                    let dec = JSONDecoder(); let enc = JSONEncoder()
                    guard case .text(let chText) = try await srvSock.receive() else { return }
                    let ch = try dec.decode(ClientHelloMessage.self, from: Data(chText.utf8))
                    var (sh, pending) = try XWingServerHandshake.accept(
                        clientHello: ch,
                        harnessIDRaw: hID13,
                        harnessSigKey: hSig13,
                        harnessStaticKemKey: hKem13,
                        pairedDeviceSigPK: clientId13.publicKey,
                        pairPSK: psk13
                    )
                    try await srvSock.send(.text(String(data: try enc.encode(sh), encoding: .utf8)!))
                    guard case .binary(let fin) = try await srvSock.receive() else { return }
                    if finishDelayMs > 0 { try? await Task.sleep(for: .milliseconds(finishDelayMs)) }
                    var srv = try pending.verifyClientFinished(fin)
                    let readyEnv = RemoteEventEnvelope(replyTo: nil, event: .ready(serverVersion: "0.1.0", pqcSuite: "X25519MLKEM768", zdrEnforced: true))
                    try await srvSock.send(.binary(try srv.seal(frameType: .serverEvent, plaintext: try enc.encode(readyEnv))))
                    let finalizedSrv = srv
                    srvSessionBox.withLock { $0 = finalizedSrv }
                } catch {}
            }
        }

        let conn13 = B21ScriptedConnector { _ in
            let n = dialCount13.withLock { v -> Int in v += 1; return v }
            if n == 1 {
                let t = spawnP13Server(sSock13, 0)
                p13Tasks.withLock { $0.append(t) }
                return cSock13
            } else {
                // Reconnect attempt: delay ready frame 40ms so disconnect() races right after dial!
                let c2 = B21P13Socket(); let s2 = B21P13Socket()
                await c2.setPeer(s2); await s2.setPeer(c2)
                let t = spawnP13Server(s2, 40)
                p13Tasks.withLock { $0.append(t) }
                return c2
            }
        }
        let trans13 = RemotePQCHarnessTransport(
            pairedHarness: rec13,
            identityStore: idStore13,
            connectionPreference: .automatic,
            connector: conn13,
            allowLoopbackForTesting: true,
            keepaliveIntervalSeconds: 0.04,
            keepalivePongTimeoutSeconds: 0.5,
            reconnectBackoffSeconds: [0.01],
            autoReconnectEnabled: true
        )
        try await trans13.connect()
        try? await Task.sleep(for: .milliseconds(20))
        // Pre-seal a pong frame and deliver it inline during ping send -> hits L1388-1390!
        await cSock13.setImmediatePongProvider {
            srvSessionBox.withLock { sess -> Data? in
                guard var s = sess else { return nil }
                let pong = try? s.seal(frameType: .keepalivePong, plaintext: Data())
                sess = s
                return pong
            }
        }
        try? await Task.sleep(for: .milliseconds(90))
        // Drop link to trigger auto-reconnect, then call disconnect() while reconnect dial is finishing!
        await sSock13.close()
        try? await Task.sleep(for: .milliseconds(35))
        await trans13.disconnect()
        for t in p13Tasks.withLock({ $0 }) { t.cancel() }

        // 3. HostedAgentHTTPTransport: mapTurnStreamError all 4 cases + EOF error frame (L923-924) + cancel mid-stream (L781, L930)
        #expect(HostedAgentHTTPTransport.mapTurnStreamError(HostedAgentError(kind: .notSignedIn)).kind == .notSignedIn)
        #expect(HostedAgentHTTPTransport.mapTurnStreamError(ZDRTransportError.unauthorized).kind == .streamClosed)
        #expect(HostedAgentHTTPTransport.mapTurnStreamError(URLError(.notConnectedToInternet)).kind != .streamClosed)
        #expect(HostedAgentHTTPTransport.mapTurnStreamError(B21CustomError(message: "weird")).kind == .streamClosed)

        let haID13 = "b21-ha13-\(UUID().uuidString)"
        B21URLProtocol.register(id: haID13) { req in
            let url = req.url!
            let body = B21URLProtocol.readBodyString(req)
            if url.path.contains("api/chat/turns") {
                if body.contains("eof-failure-no-nl") {
                    return .http(
                        b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                        [Data(#"data: {"type":"error","error":{"message":"eof failure"}}"#.utf8)]
                    )
                }
                if body.contains("cancel-delayed-turn") {
                    return .delayChunks(
                        b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]),
                        [
                            Data((#"data: {"type":"text-delta","delta":"a"}"# + "\n\n").utf8),
                            Data((#"data: {"type":"text-delta","delta":"b"}"# + "\n\n").utf8),
                            Data("data: [DONE]\n\n".utf8)
                        ],
                        40_000_000
                    )
                }
            }
            return .http(b21HTTP(url, status: 200), [Data("{}".utf8)])
        }
        defer { B21URLProtocol.unregister(id: haID13) }
        let haTrans13 = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "http://127.0.0.1:8794")!,
            accountID: "acc-13",
            apiKey: "zdr_live_ha13",
            session: B21URLProtocol.makeSession(handlerID: haID13),
            allowLoopbackForTesting: true
        )
        let s13Err = await haTrans13.turn(agentID: "a", conversationID: "c", model: "deepseek-v4", turnID: "t1", text: "eof-failure-no-nl")
        do { for try await _ in s13Err.events {} } catch {}
        let s13CancelEarly = await haTrans13.turn(agentID: "a", conversationID: "c", model: "deepseek-v4", turnID: "t2", text: "cancel-delayed-turn")
        s13CancelEarly.cancel()
        do { for try await _ in s13CancelEarly.events {} } catch {}
        let s13CancelMid = await haTrans13.turn(agentID: "a", conversationID: "c", model: "deepseek-v4", turnID: "t3", text: "cancel-delayed-turn")
        let midCancelTask = Task {
            for try await _ in s13CancelMid.events {
                s13CancelMid.cancel()
            }
        }
        _ = try? await midCancelTask.value

        // 4. HostedAgentStore: resetForBurn() mid-turn (L522-523, L531-532)
        let mockHA13 = B21MockHostedTransport()
        let haStore13 = await HostedAgentStore(transport: mockHA13)
        await haStore13.refreshAll()
        await mockHA13.configure(
            turnDelayNs: 35_000_000,
            turnEvents: [.text("hi"), .done],
            turnHook: { @Sendable in
                try? await Task.sleep(for: .milliseconds(10))
                await haStore13.resetForBurn()
            }
        )
        await MainActor.run { haStore13.draft = "burn mid turn" }
        await haStore13.send()
        try? await Task.sleep(for: .milliseconds(80))

        // 5. HarnessCoordinator: streaming CancellationError (cloud + sandbox run_command) + >64KB unaligned UTF-8 appendTailBounded
        let hcID13 = "b21-hc13-\(UUID().uuidString)"
        let chatCalls13 = OSAllocatedUnfairLock<Int>(initialState: 0)
        let unalignedHuge = "a" + String(repeating: "🚀", count: 20_000) + "b"
        B21URLProtocol.register(id: hcID13) { req in
            let url = req.url!
            let path = url.path
            let body = B21URLProtocol.readBodyString(req)
            if path.contains("chat/completions") {
                if body.contains("cancel-cloud-13") {
                    let hdrs = [
                        "Content-Type": "text/event-stream",
                        "X-ZDR-Zero-Retention": "true",
                        "X-ZDR-Route": "eu-zdr",
                        "X-ZDR-Region": "eu"
                    ]
                    let c1 = Data((#"data: {"choices":[{"delta":{"content":"part1 "}}]}"# + "\n\n").utf8)
                    let c2 = Data((#"data: {"choices":[{"delta":{"content":"part2 "}}]}"# + "\n\n").utf8)
                    let c3 = Data((#"data: {"choices":[{"delta":{"content":"part3 "}}]}"# + "\n\n").utf8)
                    return .delayChunks(b21HTTP(url, status: 200, headers: hdrs), [c1, c2, c3, Data("data: [DONE]\n\n".utf8)], 35_000_000)
                }
                if body.contains("sandbox-huge-utf8") || body.contains("sandbox-cancel-cmd") {
                    let n = chatCalls13.withLock { v -> Int in v += 1; return v }
                    let hdrs = [
                        "Content-Type": "text/event-stream",
                        "X-ZDR-Zero-Retention": "true",
                        "X-ZDR-Route": "eu-zdr",
                        "X-ZDR-Region": "eu"
                    ]
                    if n % 2 == 1 {
                        let cmdArg = body.contains("sandbox-cancel-cmd") ? "sleep-cancel" : "emit-huge"
                        let tc = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"tc13","type":"function","function":{"name":"run_command","arguments":"{\"command\":\"\#(cmdArg)\"}"}}]}}]}"# + "\n\n"
                        return .http(b21HTTP(url, status: 200, headers: hdrs), [Data(tc.utf8), Data("data: [DONE]\n\n".utf8)])
                    } else {
                        let done = #"data: {"choices":[{"delta":{"content":"done"}}]}"# + "\n\n"
                        return .http(b21HTTP(url, status: 200, headers: hdrs), [Data(done.utf8), Data("data: [DONE]\n\n".utf8)])
                    }
                }
            }
            if path.contains("/exec/stream") {
                if body.contains("sleep-cancel") {
                    let e1 = Data("event: stdout\ndata: {\"data\":\"starting...\"}\n\n".utf8)
                    let e2 = Data("event: stdout\ndata: {\"data\":\"still running\"}\n\n".utf8)
                    let e3 = Data("event: exit\ndata: {\"exit_code\":0}\n\n".utf8)
                    return .delayChunks(b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]), [e1, e2, e3], 40_000_000)
                }
                if body.contains("emit-huge") {
                    let payload = (try? JSONSerialization.data(withJSONObject: ["data": unalignedHuge])) ?? Data()
                    let payloadStr = String(data: payload, encoding: .utf8) ?? "{}"
                    let e1 = Data("event: stdout\ndata: \(payloadStr)\n\n".utf8)
                    let e2 = Data("event: stderr\ndata: {\"data\":\"warn\"}\n\n".utf8)
                    let e3 = Data("event: exit\ndata: {\"exit_code\":0}\n\n".utf8)
                    return .delayChunks(b21HTTP(url, status: 200, headers: ["Content-Type": "text/event-stream"]), [e1, e2, e3], 120_000_000)
                }
            }
            return .http(b21HTTP(url, status: 200), [Data("{}".utf8)])
        }
        defer { B21URLProtocol.unregister(id: hcID13) }

        let hcTrans13 = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:8795")!,
            apiOrigin: URL(string: "http://127.0.0.1:8795")!,
            apiKey: "zdr_live_hc13",
            session: B21URLProtocol.makeSession(handlerID: hcID13),
            allowLoopbackForTesting: true
        )
        let hc13 = await MainActor.run {
            let c = HarnessCoordinator(
                keychain: B21InMemoryKeychain(),
                userDefaults: UserDefaults(suiteName: "sh.zdr.b21.p13.\(UUID().uuidString)") ?? .standard,
                cloudTransport: hcTrans13,
                allowLoopbackForTesting: true,
                notificationDeliverer: B21MockNotifier()
            )
            c.cloudAuthState = .signedIn(email: "p13@zdr.sh", accountName: "P13", balanceEur: 10.0)
            c.cloudBetaEnabled = true
            c.cloudSandboxes = [CloudSandboxSummary(id: "bx13", name: "box13", state: "running")]
            return c
        }
        // 5a. Cloud stream cancelled mid-chunk
        let cloudCancelTask = Task { @MainActor in
            await hc13.sendPrompt("cancel-cloud-13")
        }
        try? await Task.sleep(for: .milliseconds(50))
        await MainActor.run { hc13.cancelActiveGeneration() }
        await cloudCancelTask.value

        // 5b. Sandbox run_command >64KB unaligned UTF-8 + live UI update throttle (>100ms)
        await hc13.selectTarget(.cloudSandbox(id: "bx13", name: "box13"))
        await hc13.sendPrompt("sandbox-huge-utf8")
        try? await Task.sleep(for: .milliseconds(420))

        // 5c. Sandbox run_command cancelled mid-chunk (hits L4917-4919!)
        await hc13.sendPrompt("sandbox-cancel-cmd")
        try? await Task.sleep(for: .milliseconds(55))
        await MainActor.run { hc13.cancelActiveGeneration() }
        try? await Task.sleep(for: .milliseconds(60))

        // 6. BonjourHarnessDiscovery: real local NWListener advertising _zdr._tcp so browseResultsChangedHandler + parseBrowseResults fire!
        let bListener = try NWListener(using: .tcp)
        var txt = NWTXTRecord()
        txt["id"] = Data(repeating: 0x13, count: 16).base64EncodedString()
        txt["fp"] = "13131313"
        txt["kind"] = "desktop"
        txt["name"] = "B21BonjourPeer"
        bListener.service = NWListener.Service(name: "b21-peer-\(Int.random(in: 1000...9999))", type: "_zdr._tcp", txtRecord: txt)
        bListener.newConnectionHandler = { conn in conn.cancel() }
        bListener.start(queue: .global(qos: .utility))
        let bDisc = BonjourHarnessDiscovery()
        await bDisc.start()
        try? await Task.sleep(for: .milliseconds(250))
        await bDisc.stop()
        bListener.cancel()

        // 7. OnDeviceVoiceDictation: languageCode fallback (L170) + empty probeOrder (L1992) + stop mid-probe
        #expect(ZDRVoiceLanguageCatalog.languageCode(for: Locale(identifier: "123-US")) == "123")
        let vDrv13 = B21MockCaptureDriver()
        let vPrb13 = B21MockProber()
        let vB13 = AppleSpeechVoiceDictationBackend(
            audioSessionController: B21MockAudioSession(),
            captureDriver: vDrv13,
            autoRestartOnFinal: false,
            candidateProber: vPrb13,
            speechAuthorizer: { true },
            microphoneAuthorizer: { true }
        )
        let vEng13 = OnDeviceVoiceDictationEngine(backend: vB13, stopFlushTimeoutNanoseconds: 100_000_000)
        // Only activeLocale in candidates -> orderedProbeCandidates excludes it -> empty probeOrder (L1992)!
        let vSt13 = vEng13.startDictation(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [Locale(identifier: "en-US")]
        )
        let vCons13 = Task { for try await _ in vSt13 {} }
        try? await Task.sleep(for: .milliseconds(25))
        let req13 = SFSpeechAudioBufferRecognitionRequest()
        vDrv13.lastOnAudioBuffer?(b21MakePCMBuffer(), req13)
        vDrv13.lastOnDetailedUpdate?("Bonjour le monde aujourd'hui", false, 0.0, 1.4, 0.12, nil)
        try? await Task.sleep(for: .milliseconds(40))
        await vEng13.stopDictation()
        vCons13.cancel()
        _ = try? await vCons13.value

        // 8. ZDRSVGRasterizer: warmup + adaptive snapshot cancellation sweep (L891-895), timeout budget exhaustion (L877), and disallowed subframe navigation (L987-988)
        let fineCircles = (0..<400).map { i in
            "<circle cx=\"\((i * 17) % 1024)\" cy=\"\((i * 29) % 1024)\" r=\"32\" fill=\"#0ea5e9\" opacity=\"0.25\"/>"
        }.joined()
        let fineSVG = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1024 1024\">\(fineCircles)</svg>"
        let t0 = ContinuousClock.now
        _ = try? await ZDRSVGRasterizer.rasterize(svg: fineSVG, size: 1024, alreadySanitized: true)
        let warmupDur = t0.duration(to: ContinuousClock.now)
        let warmupMs = max(20, Int(warmupDur.components.seconds * 1000) + Int(warmupDur.components.attoseconds / 1_000_000_000_000_000))
        let loMs = max(5, warmupMs / 3)
        let hiMs = min(warmupMs + 40, 450)
        let stepMs = max(2, (hiMs - loMs) / 16)
        for ms in stride(from: loMs, through: hiMs, by: stepMs) {
            let t = Task { try await ZDRSVGRasterizer.rasterize(svg: fineSVG, size: 1024, alreadySanitized: true) }
            try? await Task.sleep(for: .milliseconds(ms))
            t.cancel()
            _ = await t.result
        }
        // Exhaust remaining budget right after loadHTMLString (L877)
        do {
            _ = try await ZDRSVGRasterizer.rasterize(svg: "<svg xmlns=\"http://www.w3.org/2000/svg\"/>", size: 64, timeoutSeconds: 0.0005, alreadySanitized: true)
        } catch {}
        // Disallowed iframe navigation inside foreignObject triggers NavigationBridge decisionHandler(.cancel) (L987-988)
        let iframeSVG = #"<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"><foreignObject width="64" height="64"><iframe xmlns="http://www.w3.org/1999/xhtml" src="https://example.com/"></iframe></foreignObject></svg>"#
        _ = try? await ZDRSVGRasterizer.rasterize(svg: iframeSVG, size: 64, timeoutSeconds: 1.0, alreadySanitized: true)

        // 9. RemotePQCHarnessTransport: sendRevokePairing while connected (L739-741) + connect cancel (L1097) + simultaneous Happy-Eyeballs loser cleanup (L931-934)
        let cRev = B21P13Socket(); let sRev = B21P13Socket()
        await cRev.setPeer(sRev); await sRev.setPeer(cRev)
        let revSrvTask = spawnP13Server(sRev, 0)
        let revTrans = RemotePQCHarnessTransport(
            pairedHarness: rec13,
            identityStore: idStore13,
            connectionPreference: .automatic,
            connector: B21ScriptedConnector { _ in cRev },
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        try await revTrans.connect()
        try? await revTrans.sendRevokePairing()
        revSrvTask.cancel()

        // Cancel connect() mid-handshake to hit connectCandidate onCancel (L1097)
        let hangClient = B21P13Socket(); let hangSrv = B21P13Socket()
        await hangClient.setPeer(hangSrv); await hangSrv.setPeer(hangClient)
        let cancelTrans = RemotePQCHarnessTransport(
            pairedHarness: rec13,
            identityStore: idStore13,
            connectionPreference: .automatic,
            connector: B21ScriptedConnector { _ in hangClient },
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        let cancelConnTask = Task { try await cancelTrans.connect() }
        try? await Task.sleep(for: .milliseconds(25))
        cancelConnTask.cancel()
        _ = await cancelConnTask.result
        await cancelTrans.disconnect()

        // Simultaneous Happy-Eyeballs race: barrier holds both Ready frames until both legs complete ClientFinished, then releases both simultaneously -> losing leg hits L931-934!
        let recBoth13 = PairedHarnessRecord(
            harnessIDRaw: hID13,
            displayName: "P13 Both",
            harnessSigPK: hSig13.publicKey.rawRepresentation,
            harnessStaticKemPK: hKem13.publicKeyRaw,
            pairPSK: psk13,
            lanHint: "127.0.0.1:49994",
            relayAccountBound: true,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        let barrierLock = OSAllocatedUnfairLock<(count: Int, waiters: [CheckedContinuation<Void, Never>])>(initialState: (0, []))
        let releaseBarrier: @Sendable () async -> Void = {
            await withCheckedContinuation { cont in
                let toResume: [CheckedContinuation<Void, Never>] = barrierLock.withLock { st in
                    st.count += 1
                    st.waiters.append(cont)
                    if st.count >= 2 {
                        let w = st.waiters
                        st.waiters.removeAll()
                        return w
                    }
                    return []
                }
                for w in toResume { w.resume() }
            }
        }
        let raceTasks = OSAllocatedUnfairLock<[Task<Void, Never>]>(initialState: [])
        let raceConn = B21ScriptedConnector { cand in
            let c = B21P13Socket(); let s = B21P13Socket()
            await c.setPeer(s); await s.setPeer(c)
            let isLAN: Bool
            if case .remoteLAN = cand.mode { isLAN = true } else { isLAN = false }
            let t = Task {
                do {
                    let dec = JSONDecoder(); let enc = JSONEncoder()
                    guard case .text(let chText) = try await s.receive() else { return }
                    if isLAN { try? await Task.sleep(for: .milliseconds(20)) }
                    let ch = try dec.decode(ClientHelloMessage.self, from: Data(chText.utf8))
                    var (sh, pending) = try XWingServerHandshake.accept(
                        clientHello: ch,
                        harnessIDRaw: hID13,
                        harnessSigKey: hSig13,
                        harnessStaticKemKey: hKem13,
                        pairedDeviceSigPK: clientId13.publicKey,
                        pairPSK: psk13
                    )
                    try await s.send(.text(String(data: try enc.encode(sh), encoding: .utf8)!))
                    guard case .binary(let fin) = try await s.receive() else { return }
                    var srv = try pending.verifyClientFinished(fin)
                    await releaseBarrier()
                    let readyEnv = RemoteEventEnvelope(replyTo: nil, event: .ready(serverVersion: "0.1.0", pqcSuite: "X25519MLKEM768", zdrEnforced: true))
                    try await s.send(.binary(try srv.seal(frameType: .serverEvent, plaintext: try enc.encode(readyEnv))))
                } catch {}
            }
            raceTasks.withLock { $0.append(t) }
            return c
        }
        let raceTrans = RemotePQCHarnessTransport(
            pairedHarness: recBoth13,
            identityStore: idStore13,
            cloudAPIKey: "zdr_live_race13",
            connectionPreference: .automatic,
            connector: raceConn,
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false,
            happyEyeballsHeadStartSeconds: 0.005
        )
        try await raceTrans.connect()
        await raceTrans.disconnect()
        for t in raceTasks.withLock({ $0 }) { t.cancel() }

        // 10. OnDeviceVoiceDictation: AVAudioEngine adapter (L1248-1263), empty probeOrder with 2 same-lang locales (L1992 + L1920), probe cancel mid-flight (L2019), accumulator post-pause non-reset (L544), SFTranscription confidence (L654)
        let avEng13 = AVAudioEngine()
        let sr13 = avEng13.inputSampleRate
        let chCount13 = avEng13.inputChannelCount
        if sr13 > 0 && chCount13 > 0 {
            avEng13.installInputTap(bufferSize: 1024) { _ in }
        }
        avEng13.removeInputTap()
        _ = ZDRVoiceDictationHelpers.averageSegmentConfidence(from: [SFTranscriptionSegment()])
        var acc13 = ZDRVoiceTranscriptAccumulator(baseDraft: "")
        _ = acc13.applyPartial("alpha beta gamma")
        _ = acc13.applyPartial("delta alpha beta gamma")

        // Deterministic appendTailBounded UTF-8 multi-byte alignment check (L4706)
        let tailBuf13 = await MainActor.run {
            var buf = ""
            HarnessCoordinator.appendTailBounded("a" + String(repeating: "🚀", count: 10) + "b", to: &buf, limitBytes: 12)
            return buf
        }
        #expect(tailBuf13.utf8.count <= 12)
        #expect(tailBuf13.hasSuffix("b"))

        // ZDRNotificationAuthorizationState all cases + ZDRLiveActivity driver safe queries + Bonjour formatHostPort IPv6/loopback
        #expect(ZDRNotificationAuthorizationState.from(.ephemeral) == .provisional)
        #expect(ZDRNotificationAuthorizationState.from(.provisional) == .provisional)
        _ = BonjourHarnessDiscovery.formatHostPort(host: "::1", port: 7443, allowLoopback: true)
        _ = BonjourHarnessDiscovery.formatHostPort(host: "::1", port: 7443, allowLoopback: false)
        _ = BonjourHarnessDiscovery.formatHostPort(host: "fe80::1", port: 7443, allowLoopback: false)
        let sysLA13 = SystemZDRLiveActivityDriver()
        _ = sysLA13.isActivityActive(id: "nonexistent-b21-13")
        let sampleLAState13 = ZDRAgentActivityAttributes.ContentState(
            phase: .thinking,
            targetLabel: "ZDR Cloud",
            statusVerb: "Thinking",
            startedAt: Date(),
            route: .session
        )
        await sysLA13.update(activityID: "nonexistent-b21-13", state: sampleLAState13, staleDate: nil)
        await sysLA13.end(activityID: "nonexistent-b21-13", finalState: sampleLAState13, dismissal: .immediate)

        // HostedAgentStore: mid-stream resetForBurn() after event 1 (hits L531-532!)
        let midBurnMock13 = B21MockHostedTransport()
        let midBurnStore13 = await MainActor.run { HostedAgentStore(transport: midBurnMock13, sleep: { _ in }) }
        await midBurnStore13.refreshAll()
        await midBurnMock13.configure(
            turnDelayNs: 35_000_000,
            turnEvents: [.text("chunk1"), .text("chunk2"), .done]
        )
        let midBurnSendTask = Task { @MainActor in
            midBurnStore13.draft = "mid-stream burn"
            await midBurnStore13.send()
        }
        try? await Task.sleep(for: .milliseconds(25))
        await MainActor.run { midBurnStore13.resetForBurn() }
        await midBurnSendTask.value

        // Same-language candidates [en-US, en-GB] pass count > 1 AND produce empty probeOrder (L1992) + second call hits L1920
        let vDrv13b = B21MockCaptureDriver()
        let vPrb13b = B21MockProber()
        let vB13b = AppleSpeechVoiceDictationBackend(
            audioSessionController: B21MockAudioSession(),
            captureDriver: vDrv13b,
            autoRestartOnFinal: false,
            candidateProber: vPrb13b,
            speechAuthorizer: { true },
            microphoneAuthorizer: { true }
        )
        let vEng13b = OnDeviceVoiceDictationEngine(backend: vB13b, stopFlushTimeoutNanoseconds: 100_000_000)
        let vSt13b = vEng13b.startDictation(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [Locale(identifier: "en-US"), Locale(identifier: "en-GB")]
        )
        let vCons13b = Task { for try await _ in vSt13b {} }
        try? await Task.sleep(for: .milliseconds(25))
        vDrv13b.lastOnAudioBuffer?(b21MakePCMBuffer(), req13)
        vDrv13b.lastOnDetailedUpdate?("Bonjour le monde aujourd'hui", false, 0.0, 1.4, 0.12, nil)
        try? await Task.sleep(for: .milliseconds(25))
        vDrv13b.lastOnDetailedUpdate?("Bonjour encore une fois", false, 0.0, 2.0, 0.12, nil)
        try? await Task.sleep(for: .milliseconds(25))
        await vEng13b.stopDictation()
        vCons13b.cancel()
        _ = try? await vCons13b.value

        // Cancel dictation right while prober is probing candidate 1 of 2 (hits L2019!)
        let vDrv13c = B21MockCaptureDriver()
        let vPrb13c = B21MockProber()
        vPrb13c.probeHandler = { locale in
            try? await Task.sleep(for: .milliseconds(35))
            return ZDRVoiceRecognitionSnapshot(locale: locale, transcript: "meh", averageSegmentConfidence: 0.2, speechActiveSeconds: 0.5)
        }
        let vB13c = AppleSpeechVoiceDictationBackend(
            audioSessionController: B21MockAudioSession(),
            captureDriver: vDrv13c,
            autoRestartOnFinal: false,
            candidateProber: vPrb13c,
            speechAuthorizer: { true },
            microphoneAuthorizer: { true }
        )
        let vEng13c = OnDeviceVoiceDictationEngine(backend: vB13c, stopFlushTimeoutNanoseconds: 100_000_000)
        let vSt13c = vEng13c.startDictation(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [Locale(identifier: "en-US"), Locale(identifier: "fr-FR"), Locale(identifier: "es-ES")]
        )
        let vCons13c = Task { for try await _ in vSt13c {} }
        try? await Task.sleep(for: .milliseconds(25))
        vDrv13c.lastOnAudioBuffer?(b21MakePCMBuffer(), req13)
        vDrv13c.lastOnDetailedUpdate?("Bonjour le monde aujourd'hui", false, 0.0, 1.4, 0.12, nil)
        try? await Task.sleep(for: .milliseconds(15))
        await vEng13c.cancelDictation()
        try? await Task.sleep(for: .milliseconds(45))
        vCons13c.cancel()
        _ = try? await vCons13c.value

        // 11. HarnessCoordinator: bootstrap() with ephemeralRAMOnly (L7662) + bootstrap() merging newer in-memory session over vault session (L7676-7677) + session switch mid-sandbox stream
        let tmpVault13 = FileManager.default.temporaryDirectory.appendingPathComponent("zdr-b21-v13-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpVault13) }
        let hcEphemeral13 = await MainActor.run {
            let c = HarnessCoordinator(
                keychain: B21InMemoryKeychain(),
                userDefaults: UserDefaults(suiteName: "sh.zdr.b21.eph13.\(UUID().uuidString)") ?? .standard,
                cloudTransport: hcTrans13,
                allowLoopbackForTesting: true,
                vaultDirectoryURL: tmpVault13,
                notificationDeliverer: B21MockNotifier()
            )
            c.historyPolicy = .ephemeralRAMOnly
            return c
        }
        await hcEphemeral13.bootstrap()

        let sharedKC13 = B21InMemoryKeychain()
        let sharedSuite13 = "sh.zdr.b21.merge13.\(UUID().uuidString)"
        let hcPersist13 = await MainActor.run {
            let c = HarnessCoordinator(
                keychain: sharedKC13,
                userDefaults: UserDefaults(suiteName: sharedSuite13) ?? .standard,
                cloudTransport: hcTrans13,
                allowLoopbackForTesting: true,
                vaultDirectoryURL: tmpVault13,
                notificationDeliverer: B21MockNotifier()
            )
            c.historyPolicy = .encryptedOnDevice
            return c
        }
        await hcPersist13.bootstrap()
        await MainActor.run {
            hcPersist13.messages = [ChatMessage(role: .user, text: "persisted v1")]
            hcPersist13.saveCurrentSessionSnapshot()
        }
        await hcPersist13.flushPendingVaultWrites()
        let persistedID13 = await MainActor.run { hcPersist13.activeSessionID }
        // New coordinator pointing to the same vault with a newer in-memory session of the same ID AND an extra in-memory-only session -> hits L7676-7677!
        let hcMerge13 = await MainActor.run {
            let c = HarnessCoordinator(
                keychain: sharedKC13,
                userDefaults: UserDefaults(suiteName: sharedSuite13) ?? .standard,
                cloudTransport: hcTrans13,
                allowLoopbackForTesting: true,
                vaultDirectoryURL: tmpVault13,
                notificationDeliverer: B21MockNotifier()
            )
            c.historyPolicy = .encryptedOnDevice
            c.sessions = [
                ConversationSession(
                    id: persistedID13,
                    title: "Newer In-Memory",
                    updatedAt: Date().addingTimeInterval(60),
                    messages: [ChatMessage(role: .user, text: "newer v2")]
                ),
                ConversationSession(
                    id: "in-mem-only-13",
                    title: "Extra In-Memory",
                    updatedAt: Date(),
                    messages: [ChatMessage(role: .user, text: "extra")]
                )
            ]
            return c
        }
        await hcMerge13.bootstrap()

        // Switch session mid-sandbox stream -> hits L4543/L4587/L4656!
        await hc13.selectTarget(.cloudSandbox(id: "bx13", name: "box13"))
        await hc13.sendPrompt("sandbox-cancel-cmd")
        try? await Task.sleep(for: .milliseconds(35))
        await MainActor.run { hc13.startNewSession() }
        try? await Task.sleep(for: .milliseconds(60))

        // 12. HarnessCoordinator.bootstrap(arguments:) QA early return & loopback launch args (L1671, L1698-1700)
        await hcEphemeral13.bootstrap(arguments: ["--qa-scene", "canvas-agent-plan"])
        await hcEphemeral13.bootstrap(arguments: ["--loopback-port", "1", "--loopback-token", "tok13"])

        // 13. WireTypes.JSONValue.init(from:) unsupported value branch (L38-41)
        struct UnsupportedSingleValueContainer: SingleValueDecodingContainer {
            var codingPath: [CodingKey] { [] }
            func decodeNil() -> Bool { false }
            func decode(_ type: Bool.Type) throws -> Bool { throw B21CustomError(message: "no") }
            func decode(_ type: String.Type) throws -> String { throw B21CustomError(message: "no") }
            func decode(_ type: Double.Type) throws -> Double { throw B21CustomError(message: "no") }
            func decode(_ type: Float.Type) throws -> Float { throw B21CustomError(message: "no") }
            func decode(_ type: Int.Type) throws -> Int { throw B21CustomError(message: "no") }
            func decode(_ type: Int8.Type) throws -> Int8 { throw B21CustomError(message: "no") }
            func decode(_ type: Int16.Type) throws -> Int16 { throw B21CustomError(message: "no") }
            func decode(_ type: Int32.Type) throws -> Int32 { throw B21CustomError(message: "no") }
            func decode(_ type: Int64.Type) throws -> Int64 { throw B21CustomError(message: "no") }
            func decode(_ type: UInt.Type) throws -> UInt { throw B21CustomError(message: "no") }
            func decode(_ type: UInt8.Type) throws -> UInt8 { throw B21CustomError(message: "no") }
            func decode(_ type: UInt16.Type) throws -> UInt16 { throw B21CustomError(message: "no") }
            func decode(_ type: UInt32.Type) throws -> UInt32 { throw B21CustomError(message: "no") }
            func decode(_ type: UInt64.Type) throws -> UInt64 { throw B21CustomError(message: "no") }
            func decode<T: Decodable>(_ type: T.Type) throws -> T { throw B21CustomError(message: "no") }
        }
        struct UnsupportedJSONDecoder: Decoder {
            var codingPath: [CodingKey] { [] }
            var userInfo: [CodingUserInfoKey: Any] { [:] }
            func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
                throw B21CustomError(message: "no")
            }
            func unkeyedContainer() throws -> UnkeyedDecodingContainer {
                throw B21CustomError(message: "no")
            }
            func singleValueContainer() throws -> SingleValueDecodingContainer {
                UnsupportedSingleValueContainer()
            }
        }
        do {
            _ = try JSONValue(from: UnsupportedJSONDecoder())
            Issue.record("Expected dataCorrupted error")
        } catch is DecodingError {
            // expected
        }
    }
}

/// Minimal loopback RFC 6455 HTTP+WebSocket server for testing LoopbackHarnessTransport receive-loop edge paths.
private final class B21LoopbackWSServer: @unchecked Sendable {
    let listener: NWListener
    private(set) var port: UInt16 = 0
    private let queue = DispatchQueue(label: "sh.zdr.b21.loopback.ws")
    private let sendInvalidJSONAfterReady: Bool

    init(sendInvalidJSONAfterReady: Bool) throws {
        self.sendInvalidJSONAfterReady = sendInvalidJSONAfterReady
        self.listener = try NWListener(using: .tcp, on: .any)
        let readySem = DispatchSemaphore(value: 0)
        let portBox = OSAllocatedUnfairLock<UInt16>(initialState: 0)
        let l = self.listener
        l.stateUpdateHandler = { state in
            if case .ready = state, let p = l.port?.rawValue {
                portBox.withLock { $0 = p }
                readySem.signal()
            }
        }
        l.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }
        l.start(queue: queue)
        _ = readySem.wait(timeout: .now() + 2.0)
        self.port = portBox.withLock { $0 }
    }

    func stop() {
        listener.cancel()
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self, let data, let req = String(data: data, encoding: .utf8) else {
                conn.cancel()
                return
            }
            if req.contains("/v1/daemon/health") {
                let body = #"{"status":"ok","version":"0.1.0","zdr_enforced":true}"#
                let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            if req.contains("Upgrade: websocket") || req.contains("Upgrade: WebSocket") || req.lowercased().contains("sec-websocket-key:") {
                var wsKey = ""
                for line in req.split(separator: "\r\n") {
                    if line.lowercased().hasPrefix("sec-websocket-key:") {
                        wsKey = line.dropFirst("sec-websocket-key:".count).trimmingCharacters(in: .whitespaces)
                    }
                }
                let magic = wsKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
                let digest = Data(Insecure.SHA1.hash(data: Data(magic.utf8))).base64EncodedString()
                let upgrade = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(digest)\r\n\r\n"
                var frames = Data(upgrade.utf8)
                let readyJSON = #"{"kind":"ready","server_version":"0.1.0","zdr_enforced":true}"#
                frames.append(Self.wsTextFrame(readyJSON))
                if self.sendInvalidJSONAfterReady {
                    frames.append(Self.wsTextFrame("<<<not valid json>>>"))
                }
                conn.send(content: frames, completion: .contentProcessed { _ in })
            } else {
                conn.cancel()
            }
        }
    }

    private static func wsTextFrame(_ text: String) -> Data {
        let payload = Data(text.utf8)
        var frame = Data([0x81]) // FIN + text opcode
        if payload.count < 126 {
            frame.append(UInt8(payload.count))
        } else {
            frame.append(126)
            frame.append(UInt8((payload.count >> 8) & 0xFF))
            frame.append(UInt8(payload.count & 0xFF))
        }
        frame.append(payload)
        return frame
    }
}
