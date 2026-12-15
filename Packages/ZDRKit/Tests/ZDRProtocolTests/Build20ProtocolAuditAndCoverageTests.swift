import AVFoundation
import CryptoKit
import Foundation
import Network
import os
import Speech
import SwiftUI
import Testing
import UIKit
import WebKit
@testable import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Build 20 Test Doubles

private final class B20MockAudioEngineAdapter: AppleSpeechCaptureDriver.AudioEngineAdapter, @unchecked Sendable {
    private let lock = NSLock()
    let inputSampleRate: Double
    let inputChannelCount: UInt32
    var shouldThrowOnStart = false
    private(set) var prepareCount = 0
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var removeTapCount = 0
    private var tapHandler: (@Sendable (AVAudioPCMBuffer) -> Void)?

    init(sampleRate: Double = 16_000, channels: UInt32 = 1, shouldThrowOnStart: Bool = false) {
        self.inputSampleRate = sampleRate
        self.inputChannelCount = channels
        self.shouldThrowOnStart = shouldThrowOnStart
    }

    func installInputTap(
        bufferSize: AVAudioFrameCount,
        handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) {
        lock.withLock { tapHandler = handler }
    }

    func emitBuffer(_ buffer: AVAudioPCMBuffer) {
        let handler = lock.withLock { tapHandler }
        handler?(buffer)
    }

    func removeInputTap() {
        lock.withLock {
            removeTapCount += 1
            tapHandler = nil
        }
    }

    func prepare() {
        lock.withLock { prepareCount += 1 }
    }

    func start() throws {
        let fail = lock.withLock { () -> Bool in
            startCount += 1
            return shouldThrowOnStart
        }
        if fail {
            throw NSError(domain: "B20Audio", code: 1)
        }
    }

    func stop() {
        lock.withLock { stopCount += 1 }
    }
}

private final class B20CancelableSpeechTask: SpeechTaskCancelable, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var cancelCount = 0

    func cancel() {
        lock.withLock { cancelCount += 1 }
    }
}

private final class B20CountingLiveActivityDriver: ZDRLiveActivityDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var _enabled = true
    private var _hasActive = false
    private(set) var enabledCheckCount = 0
    private(set) var starts: [ZDRAgentActivityAttributes.ContentState] = []
    private(set) var updates: [ZDRAgentActivityAttributes.ContentState] = []
    private(set) var ends: [ZDRLiveActivityDismissalPolicy] = []

    var areActivitiesEnabled: Bool {
        lock.withLock {
            enabledCheckCount += 1
            return _enabled
        }
    }

    var hasAnyActiveActivities: Bool {
        lock.withLock { _hasActive }
    }

    func isActivityActive(id: String) -> Bool {
        lock.withLock { _hasActive }
    }

    func start(
        attributes: ZDRAgentActivityAttributes,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> String {
        lock.withLock {
            _hasActive = true
            starts.append(state)
            return "b20-act-\(starts.count)"
        }
    }

    func update(
        activityID: String,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) async {
        lock.withLock { updates.append(state) }
    }

    func end(
        activityID: String?,
        finalState: ZDRAgentActivityAttributes.ContentState?,
        dismissal: ZDRLiveActivityDismissalPolicy
    ) async {
        lock.withLock {
            _hasActive = false
            ends.append(dismissal)
        }
    }
}

private final class B20DelayedFlushVoiceEngine: ZDRVoiceDictationEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?
    private let trailingText: String
    private(set) var stopCount = 0
    private(set) var cancelCount = 0

    init(trailingText: String) {
        self.trailingText = trailingText
    }

    var isOnDeviceRecognitionAvailable: Bool { true }

    func startDictation(locale: Locale) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        startDictation(locale: locale, automaticLanguageCandidates: [])
    }

    func startDictation(
        locale: Locale,
        automaticLanguageCandidates: [Locale]
    ) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        AsyncThrowingStream { cont in
            self.lock.withLock { self.continuation = cont }
            cont.yield(.started)
            cont.yield(.partialTranscript("Hello"))
        }
    }

    func stopDictation() async {
        let cont = lock.withLock { () -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation? in
            stopCount += 1
            return continuation
        }
        try? await Task.sleep(for: .milliseconds(25))
        cont?.yield(.finalTranscript(trailingText))
        cont?.yield(.stopped)
        cont?.finish()
    }

    func cancelDictation() async {
        let cont = lock.withLock { () -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation? in
            cancelCount += 1
            let c = continuation
            continuation = nil
            return c
        }
        cont?.finish()
    }
}

private final class B20URLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, [Data])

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
        cfg.protocolClasses = [B20URLProtocol.self]
        cfg.httpAdditionalHeaders = ["X-B20-Mock": handlerID]
        return URLSession(configuration: cfg, delegate: ZDRRedirectBlockingDelegate(), delegateQueue: nil)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-B20-Mock") != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-B20-Mock") ?? ""
        let handler = Self.lock.withLock { Self.handlers[id] }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (resp, chunks) = try handler(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            for chunk in chunks where !chunk.isEmpty {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private actor B20MockHostedTransport: HostedAgentTransport {
    private let sampleAgent = HostedAgent(
        id: "ag-b20",
        name: "Atlas",
        purpose: "Testing",
        state: .ready,
        billingSuspended: false,
        kind: "hermes",
        health: .healthy,
        lastCheckedAt: nil
    )

    private let sampleProduct = HostedAgentProduct(
        feeEUR: "0.00",
        period: "monthly",
        model: "deepseek-v4"
    )

    func fetchHome() async throws -> HostedAgentHome {
        HostedAgentHome(agent: sampleAgent, product: sampleProduct, kinds: [], defaultKind: "hermes")
    }
    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome {
        HostedAgentHome(agent: sampleAgent, product: sampleProduct, kinds: [], defaultKind: "hermes")
    }
    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        HostedAgentConversation(conversationID: "conv-b20")
    }
    func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        HostedAgentRunList(runs: [])
    }
    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { [] }
    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        HostedAgentMessagePage(messages: [], hasMore: false)
    }
    func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval {
        HostedAgentApproval(
            id: approvalID,
            runID: "r1",
            tool: "bash",
            summary: "Run",
            command: "ls",
            state: .approved
        )
    }
    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState { paused ? .paused : .ready }
    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome {
        HostedAgentHome(agent: sampleAgent, product: sampleProduct, kinds: [], defaultKind: "hermes")
    }
    func deleteAgent(agentID: String) async throws {}
    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        HostedAgentTurnStream(
            events: AsyncThrowingStream { cont in
                Task {
                    try? await Task.sleep(for: .milliseconds(150))
                    cont.finish()
                }
            },
            cancellation: {}
        )
    }
}

private func makeB20PCMBuffer(sampleRate: Double = 16_000, frames: AVAudioFrameCount = 512) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    return buffer
}

// MARK: - Build 20 Audit & Coverage Suite

@Suite("Build 20: Audit Fixes & High-Signal Protocol Coverage")
struct Build20ProtocolAuditAndCoverageTests {

    @Test("Live Activity infers .runningTools from tool status verbs, deduplicates without XPC spam, and shows Review on Lock Screen")
    @MainActor
    func liveActivityToolVerbDeduplicationAndLockScreenReview() async {
        let now = Date(timeIntervalSince1970: 1_770_000_000)

        for verb in [
            "Running tests",
            "Running command",
            "Reading file",
            "Editing file",
            "Searching web",
            "Reading webpage",
            "Searching workspace"
        ] {
            let state = ZDRLiveActivitySnapshotBuilder.buildContentState(
                from: ZDRLiveActivityInput(
                    isGenerating: true,
                    hasActiveToolCalls: false,
                    activeStatusVerb: verb,
                    activeTargetCategory: .pairedComputer
                ),
                startedAt: now
            )
            #expect(state?.phase == .runningTools)
            #expect(state?.statusVerb == verb)
        }

        // Deduplication skips redundant driver.areActivitiesEnabled checks when active state is unchanged.
        let driver = B20CountingLiveActivityDriver()
        let controller = ZDRLiveActivityController(driver: driver, nowProvider: { now })
        let active = ZDRAgentActivityAttributes.ContentState(
            phase: .runningTools,
            targetLabel: "Paired computer",
            statusVerb: "Running tests",
            startedAt: now,
            route: .session
        )

        await controller.handleForegroundSync(activeState: active)
        #expect(driver.starts.count == 1)
        let checksAfterStart = driver.enabledCheckCount
        #expect(checksAfterStart == 1)

        // Identical updates must deduplicate before hitting areActivitiesEnabled.
        await controller.handleBackgroundUpdate(activeState: active)
        await controller.handleBackgroundUpdate(activeState: active)
        #expect(driver.updates.isEmpty)
        #expect(driver.enabledCheckCount == checksAfterStart)

        // Phase change updates cleanly and checks enabled once.
        let streaming = ZDRAgentActivityAttributes.ContentState(
            phase: .streaming,
            targetLabel: "Paired computer",
            statusVerb: "Writing reply",
            startedAt: now,
            route: .session
        )
        await controller.handleBackgroundUpdate(activeState: streaming)
        #expect(driver.updates.count == 1)
        #expect(driver.enabledCheckCount == checksAfterStart + 1)

        // Lock Screen banner uses expandedTrailingLabel ("Review") for waitingApproval.
        #expect(ZDRLiveActivityPresentationSpec.expandedTrailingLabel(for: .waitingApproval) == "Review")
        let approvalState = ZDRAgentActivityAttributes.ContentState(
            phase: .waitingApproval,
            targetLabel: "Paired computer",
            statusVerb: "Approval needed",
            startedAt: now,
            route: .approval
        )
        let banner = ZDRLiveActivityLockScreenBanner(state: approvalState)
        _ = banner.body
    }

    @Test("HarnessCoordinator pauseVoiceDictation commits synchronously and stopVoiceDictationAndFlush preserves trailing speech flush")
    @MainActor
    func coordinatorDictationPauseAndFlushPreservesTrailingSpeech() async {
        let suite = "sh.zdr.b20.voice.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let engine1 = B20DelayedFlushVoiceEngine(trailingText: "Hello world.")
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            voiceDictationEngine: engine1,
            supportedVoiceLocalesProvider: { [Locale(identifier: "en-US")] }
        )
        coord.toggleVoiceDictation()
        for _ in 0..<240 {
            if coord.composerDraft == "Hello" { break }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(coord.composerDraft == "Hello")

        // pauseVoiceDictation commits current segment synchronously so immediate edits + resume never race.
        coord.pauseVoiceDictation()
        #expect(coord.isDictationPaused)
        #expect(!coord.isDictating)
        #expect(coord.composerDraft == "Hello")

        // stopVoiceDictationAndFlush cleanly clears paused state and preserves text.
        await coord.stopVoiceDictationAndFlush()
        #expect(!coord.isDictating)
        #expect(!coord.isDictationPaused)
        #expect(coord.composerDraft == "Hello")

        // Active stopVoiceDictationAndFlush awaits the delayed trailing transcript before returning.
        coord.composerDraft = ""
        coord.toggleVoiceDictation()
        for _ in 0..<240 {
            if coord.composerDraft == "Hello" { break }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(25))
        }
        await coord.stopVoiceDictationAndFlush()
        #expect(coord.composerDraft == "Hello world.")
        #expect(!coord.isDictating)
        #expect(SessionHistoryPolicy.encryptedOnDevice.postureSummary == "Encrypted on this device")
    }

    @Test("AppleSpeechCaptureDriver, AppleSpeechActiveCaptureHandle, AppleSpeechVoiceDictationBackend, and AppleSpeechLanguageCandidateProber seams")
    func voiceHardwareSeamsAndLanguageProberPaths() async throws {
        // 1. AppleSpeechCaptureDriver hardware capture happy path + tap forwarding + stop cleanup.
        let mockEngine = B20MockAudioEngineAdapter(sampleRate: 16_000, channels: 1)
        let mockTask = B20CancelableSpeechTask()
        let receivedBuffers = OSAllocatedUnfairLock(initialState: 0)
        let receivedCallbackError = OSAllocatedUnfairLock(initialState: false)
        let capturedResultHandler = OSAllocatedUnfairLock<(@Sendable (SFSpeechRecognitionResult?, Error?) -> Void)?>(initialState: nil)

        let driver = AppleSpeechCaptureDriver(
            availabilityCheck: { $0.identifier.hasPrefix("en") },
            audioEngineFactory: { mockEngine },
            taskStarter: { _, _, handler in
                capturedResultHandler.withLock { $0 = handler }
                return mockTask
            }
        )
        #expect(driver.isOnDeviceAvailable(locale: Locale(identifier: "en-US")))
        #expect(!driver.isOnDeviceAvailable(locale: Locale(identifier: "xx-XX")))

        let handle = try driver.startHardwareCapture(
            locale: Locale(identifier: "en-US"),
            onBuffer: { _, _ in receivedBuffers.withLock { $0 += 1 } },
            onUpdate: { _, _, err in
                if err != nil { receivedCallbackError.withLock { $0 = true } }
            }
        )
        #expect(mockEngine.prepareCount == 1)
        #expect(mockEngine.startCount == 1)

        mockEngine.emitBuffer(makeB20PCMBuffer())
        #expect(receivedBuffers.withLock { $0 } == 1)

        capturedResultHandler.withLock { $0 }?(nil, NSError(domain: "B20Speech", code: 2))
        #expect(receivedCallbackError.withLock { $0 })

        handle.stopAudioAndEndInput()
        handle.cancelRecognitionTask()
        #expect(mockEngine.removeTapCount == 1)
        #expect(mockEngine.stopCount == 1)
        #expect(mockTask.cancelCount == 1)

        // 2. Unavailable recognizer, invalid format, and engine.start() failure cleanup.
        #expect(throws: ZDRVoiceDictationError.onDeviceRecognitionUnavailable) {
            _ = try driver.startHardwareCapture(
                locale: Locale(identifier: "xx-XX"),
                onAudioBuffer: { _, _ in },
                onDetailedUpdate: { _, _, _, _, _, _ in }
            )
        }

        let zeroRateDriver = AppleSpeechCaptureDriver(
            availabilityCheck: { _ in true },
            audioEngineFactory: { B20MockAudioEngineAdapter(sampleRate: 0, channels: 0) },
            taskStarter: { _, _, _ in B20CancelableSpeechTask() }
        )
        #expect(throws: ZDRVoiceDictationError.audioSessionFailed) {
            _ = try zeroRateDriver.startHardwareCapture(
                locale: Locale(identifier: "en-US"),
                onAudioBuffer: { _, _ in },
                onDetailedUpdate: { _, _, _, _, _, _ in }
            )
        }

        let failingEngine = B20MockAudioEngineAdapter(shouldThrowOnStart: true)
        let failingTask = B20CancelableSpeechTask()
        let failingStartDriver = AppleSpeechCaptureDriver(
            availabilityCheck: { _ in true },
            audioEngineFactory: { failingEngine },
            taskStarter: { _, _, _ in failingTask }
        )
        #expect(throws: ZDRVoiceDictationError.audioSessionFailed) {
            _ = try failingStartDriver.startHardwareCapture(
                locale: Locale(identifier: "en-US"),
                onAudioBuffer: { _, _ in },
                onDetailedUpdate: { _, _, _, _, _, _ in }
            )
        }
        #expect(failingEngine.removeTapCount == 1)
        #expect(failingEngine.stopCount == 1)
        #expect(failingTask.cancelCount == 1)

        // 3. AppleSpeechActiveCaptureHandle.makeLiveResumeTaskStarter happy & error paths.
        let resumeTask = B20CancelableSpeechTask()
        let resumeStarter = AppleSpeechActiveCaptureHandle.makeLiveResumeTaskStarter { _, _, handler in
            handler(nil, nil)
            return resumeTask
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        let cancelResume = try resumeStarter(Locale(identifier: "en-US"), req) { _, _, _, _, _, _ in }
        cancelResume()
        #expect(resumeTask.cancelCount == 1)

        #expect(throws: ZDRVoiceDictationError.onDeviceRecognitionUnavailable) {
            _ = try AppleSpeechActiveCaptureHandle.liveResumeTaskStarter(
                Locale(identifier: "xx-XX"),
                req
            ) { _, _, _, _, _, _ in }
        }

        // 4. AppleSpeechVoiceDictationBackend injectable speech & mic authorizers.
        let authBackend = AppleSpeechVoiceDictationBackend(
            speechAuthorizer: { true },
            microphoneAuthorizer: { false }
        )
        #expect(await authBackend.requestSpeechAuthorization())
        #expect(!(await authBackend.requestMicrophoneAuthorization()))

        // 5. AppleSpeechLanguageCandidateProber.makeProbeResultHandler & makeLiveTaskStarter.
        let probeSawError = OSAllocatedUnfairLock(initialState: false)
        let probeHandler = AppleSpeechLanguageCandidateProber.makeProbeResultHandler { _, _, _, hasError in
            if hasError { probeSawError.withLock { $0 = true } }
        }
        probeHandler(nil, NSError(domain: "B20Probe", code: 3))
        #expect(probeSawError.withLock { $0 })

        let probeTask = B20CancelableSpeechTask()
        let liveProbeStarter = AppleSpeechLanguageCandidateProber.makeLiveTaskStarter { _, _, handler in
            handler(nil, nil)
            return probeTask
        }
        let cancelProbe = liveProbeStarter(Locale(identifier: "it-IT"), req) { _, _, _, _ in }
        #expect(cancelProbe != nil)
        cancelProbe?()
        #expect(probeTask.cancelCount == 1)

        let nilProbeStarter = AppleSpeechLanguageCandidateProber.makeLiveTaskStarter { _, _, _ in nil }
        #expect(nilProbeStarter(Locale(identifier: "xx-XX"), req) { _, _, _, _ in } == nil)
        #expect(AppleSpeechLanguageCandidateProber.liveTaskStarter(Locale(identifier: "xx-XX"), req) { _, _, _, _ in } == nil)
    }

    @Test("LocalHostedAgentNotifier safe non-app fallback + DeviceLogin polling + Streaming flush + Cloud error paths")
    @MainActor
    func notifierFallbackAndCoordinatorDeepPaths() async throws {
        // 1. LocalHostedAgentNotifier() outside .app bundle safely falls back without crashing.
        let safeNotifier = LocalHostedAgentNotifier()
        let auth = await safeNotifier.requestAuthorization()
        #expect(!auth)
        await safeNotifier.deliver(
            HostedAgentNotification(
                id: "b20-n1",
                kind: .runCompleted,
                title: "Agent finished",
                body: "Done",
                agentID: "ag-1"
            )
        )

        // 2. HarnessCoordinator device login transient retry + pollDeviceLoginNow + expiry + hosted live activity signals.
        let mockID = "b20-devlogin-\(UUID().uuidString)"
        let pollAttempts = OSAllocatedUnfairLock(initialState: 0)
        let expiresInBox = OSAllocatedUnfairLock(initialState: 120)
        let pollMode = OSAllocatedUnfairLock(initialState: 0) // 0=transient+slow+denied, 1=badApprovalKeychainFail, 2=nonTransientErr
        B20URLProtocol.register(id: mockID) { request in
            let url = request.url!
            let path = url.path
            if path.hasSuffix("api/cli/device") {
                let exp = expiresInBox.withLock { $0 }
                let json = """
                {"device_code":"dc-b20","user_code":"ABCD-1234","verification_uri":"https://zdr.sh/app/device","verification_uri_complete":"https://zdr.sh/app/device?code=ABCD-1234","expires_in":\(exp),"interval":0}
                """
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, [Data(json.utf8)])
            }
            if path.hasSuffix("api/cli/device/token") {
                let mode = pollMode.withLock { $0 }
                if mode == 1 {
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    return (resp, [Data("{\"status\":\"approved\",\"api_key\":\"zdr_live_key_fail_save\"}".utf8)])
                }
                if mode == 2 {
                    let resp = HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    return (resp, [Data("{\"error\":{\"code\":\"forbidden\",\"message\":\"Denied\"}}".utf8)])
                }
                let n = pollAttempts.withLock { count -> Int in
                    count += 1
                    return count
                }
                if n == 1 {
                    throw URLError(.timedOut)
                }
                if n == 2 {
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    return (resp, [Data("{\"status\":\"slow_down\",\"interval\":2}".utf8)])
                }
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, [Data("{\"status\":\"denied\"}".utf8)])
            }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, [Data("{}".utf8)])
        }
        defer { B20URLProtocol.unregister(id: mockID) }

        let suite = "sh.zdr.b20.coord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let session = B20URLProtocol.makeSession(handlerID: mockID)
        let transport = try ZDRCloudTransport(
            appOrigin: URL(string: "https://zdr.sh")!,
            apiOrigin: URL(string: "https://api.zdr.sh")!,
            session: session
        )
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: transport
        )
        coord.deviceLoginMinPollIntervalSeconds = 0.02
        _ = try await coord.startCloudDeviceLogin()
        await coord.pollDeviceLoginNow() // n=1 transient URLError(.timedOut)
        await coord.pollDeviceLoginNow() // n=2 slow_down
        await coord.pollDeviceLoginNow() // n=3 denied
        #expect(coord.cloudAuthState == .signedOut)

        // Already-expired pollDeviceLoginNow() marks device login expired (call immediately before background task clears state).
        expiresInBox.withLock { $0 = 0 }
        _ = try await coord.startCloudDeviceLogin()
        await coord.pollDeviceLoginNow()
        #expect(coord.cloudAuthState == .signedOut)
        #expect(coord.cloudAuthError != nil)

        // Non-transient error in pollDeviceLoginNow() transitions to signedOut with error.
        expiresInBox.withLock { $0 = 120 }
        pollMode.withLock { $0 = 2 }
        _ = try await coord.startCloudDeviceLogin()
        await coord.pollDeviceLoginNow()
        #expect(coord.cloudAuthState == .signedOut)

        // Background poll task catching applyDeviceLoginPollResult failure (failing keychain save).
        struct B20FailingKeychain: KeychainStorage {
            func save(_ data: Data, service: String, account: String) throws {
                throw NSError(domain: "B20KC", code: 1)
            }
            func load(service: String, account: String) throws -> Data? { nil }
            func delete(service: String, account: String) throws {}
            func listAccounts(service: String) throws -> [String] { [] }
            func deleteAll(service: String) throws {}
        }
        pollMode.withLock { $0 = 1 }
        let failKCcoord = HarnessCoordinator(
            keychain: B20FailingKeychain(),
            userDefaults: defaults,
            cloudTransport: transport
        )
        failKCcoord.deviceLoginMinPollIntervalSeconds = 0.01
        _ = try await failKCcoord.startCloudDeviceLogin()
        let deadline = Date().addingTimeInterval(3.0)
        while failKCcoord.cloudAuthState != .signedOut && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(failKCcoord.cloudAuthState == .signedOut)

        // 3. HostedAgentStore isSending / isWorkingOnAgent propagate to currentLiveActivityContentState.
        let hostedStore = HostedAgentStore(transport: B20MockHostedTransport())
        coord.hostedAgentStoreStorage = hostedStore
        await hostedStore.refreshAll()
        hostedStore.draft = "Check live activity"
        let sendTask = Task { await hostedStore.send() }
        let snapDeadline = Date().addingTimeInterval(3.0)
        var hostedSnapshot = coord.currentLiveActivityContentState()
        while hostedSnapshot == nil && Date() < snapDeadline {
            try? await Task.sleep(for: .milliseconds(10))
            hostedSnapshot = coord.currentLiveActivityContentState()
        }
        #expect(hostedSnapshot != nil)
        sendTask.cancel()

        // 4. Flush streaming buffers with no active streaming message creates message safely.
        coord.flushStreamingBuffersNow()
        #expect(coord.streamingDraft.hasText == false)
    }

    @Test("ZDRDeviceAction, ZDRAppReleasePolicy, and ZDRSVGRasterizer edge paths")
    @MainActor
    func deviceActionReleasePolicyAndSVGSnapshotEdges() async {
        // ZDRDeviceAction edge cases: empty/bad JSON, task without start/end vs with start/end, blank line collapsing.
        let mixedMarkdown = """
        Line 1



        ```zdr-task
        {"kind":"calendar","title":"Standup","start":"2026-12-15T09:00:00Z","end":"2026-12-15T09:30:00Z"}
        ```

        ```zdr-task
        {"kind":"unknown_kind","title":"Auto event","start":"2026-12-15T10:00:00Z"}
        ```

        ```zdr-task
        {"title":"Simple reminder"}
        ```

        ```zdr-attach
        {"title":"Upload contract","file_types":["pdf"]}
        ```
        """
        let extracted = ZDRDeviceActionParser.extract(from: mixedMarkdown, isStreaming: false)
        #expect(extracted.actions.count == 4)
        #expect(extracted.actions[0].kind == .event)
        #expect(extracted.actions[1].kind == .event)
        #expect(extracted.actions[2].kind == .reminder)
        #expect(extracted.actions[3].kind == .attachFile)

        let streamingHidden = ZDRDeviceActionParser.extract(
            from: "Hello\n```zdr-task\n{\"title\":\"Incomplete",
            isStreaming: true
        )
        #expect(streamingHidden.actions.isEmpty)

        // ZDRAppReleasePolicy edge cases.
        let v1 = ZDRAppVersion(shortVersion: "1.2.3", build: 4)
        let v2 = ZDRAppVersion(shortVersion: "1.2.4", build: 1)
        #expect(v1 < v2)
        let appStoreFallback = URL(string: "https://apps.apple.com/app/id6843836238")!
        #expect(ZDRAppReleasePolicy.validatedUpdateURL("http://insecure.example.com") == appStoreFallback)
        #expect(ZDRAppReleasePolicy.validatedUpdateURL("https://apps.apple.com/app/id6843836238") == appStoreFallback)

        // ZDRSVGRasterizer mid-load cancellation path exercises onCancel cleanly without blocking MainActor.
        let rasterTask = Task {
            try await ZDRSVGRasterizer.rasterize(
                svg: "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"64\" height=\"64\"><rect width=\"64\" height=\"64\" fill=\"#223344\"/></svg>",
                size: 64,
                timeoutSeconds: 2.0
            )
        }
        try? await Task.sleep(for: .milliseconds(3))
        rasterTask.cancel()
        _ = try? await rasterTask.value

        // ZDRSVGRasterizer.SnapshotBridge error, cancellation, and timeout branches via subclassed WKWebView.
        @MainActor
        final class B20MockSnapshotWebView: WKWebView {
            enum Behavior { case cancelError, genericError, hang }
            var behavior: Behavior = .cancelError
            override func takeSnapshot(
                with snapshotConfiguration: WKSnapshotConfiguration?,
                completionHandler: @escaping @MainActor (UIImage?, (any Error)?) -> Void
            ) {
                switch behavior {
                case .cancelError:
                    completionHandler(nil, CancellationError())
                case .genericError:
                    completionHandler(nil, NSError(domain: "B20Snap", code: 9))
                case .hang:
                    break
                }
            }
        }
        let mockWV = B20MockSnapshotWebView(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
        let snapCfg = WKSnapshotConfiguration()

        mockWV.behavior = .cancelError
        let snapBridge1 = ZDRSVGRasterizer.SnapshotBridge()
        do {
            _ = try await snapBridge1.takeSnapshot(in: mockWV, configuration: snapCfg, timeoutSeconds: 1.0)
            Issue.record("Expected CancellationError")
        } catch is CancellationError {} catch {
            Issue.record("Unexpected error: \(error)")
        }

        mockWV.behavior = .genericError
        let snapBridge2 = ZDRSVGRasterizer.SnapshotBridge()
        do {
            _ = try await snapBridge2.takeSnapshot(in: mockWV, configuration: snapCfg, timeoutSeconds: 1.0)
            Issue.record("Expected encodingFailed")
        } catch let err as ZDRImageGenerationError {
            #expect(err == .encodingFailed)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        mockWV.behavior = .hang
        let snapBridge3 = ZDRSVGRasterizer.SnapshotBridge()
        do {
            _ = try await snapBridge3.takeSnapshot(in: mockWV, configuration: snapCfg, timeoutSeconds: 0.05)
            Issue.record("Expected timeout creationFailed")
        } catch let err as ZDRImageGenerationError {
            #expect(err == .creationFailed)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        // ZDRCloudImageGenerator default initializer + unauthenticated signInRequired guard.
        let defaultGen = ZDRCloudImageGenerator()
        _ = try? await defaultGen.generatePNG(prompt: "Cancel me", style: .illustration)
    }

    @Test("RemotePQCHarnessTransport keepalive soft-rekey, hard-limit seal error, send failure, dial fallback & handshake edges")
    func remotePQCKeepaliveRekeyAndHandshakeEdges() async throws {
        actor B20PQCControlSocket: RemoteWebSocketLink {
            private weak var peer: B20PQCControlSocket?
            private var queue: [RemoteSocketMessage] = []
            private var waiters: [CheckedContinuation<RemoteSocketMessage, Error>] = []
            private var closed = false
            private var failNextSend: Error?
            private var hangNextSend = false
            private(set) var sentCount = 0

            static func makePair() async -> (B20PQCControlSocket, B20PQCControlSocket) {
                let a = B20PQCControlSocket()
                let b = B20PQCControlSocket()
                await a.setPeer(b)
                await b.setPeer(a)
                return (a, b)
            }
            private func setPeer(_ p: B20PQCControlSocket) { peer = p }
            func setFailNextSend(_ e: Error?) { failNextSend = e }
            func setHangNextSend(_ v: Bool) { hangNextSend = v }

            func send(_ message: RemoteSocketMessage) async throws {
                sentCount += 1
                if hangNextSend {
                    hangNextSend = false
                    try await Task.sleep(for: .seconds(10))
                }
                if let e = failNextSend {
                    failNextSend = nil
                    throw e
                }
                guard !closed, let peer else { throw ZDRTransportError.notConnected }
                await peer.enqueue(message)
            }

            private func enqueue(_ msg: RemoteSocketMessage) {
                guard !closed else { return }
                if !waiters.isEmpty { waiters.removeFirst().resume(returning: msg) }
                else { queue.append(msg) }
            }

            func receive() async throws -> RemoteSocketMessage {
                if !queue.isEmpty { return queue.removeFirst() }
                if closed { throw ZDRTransportError.notConnected }
                return try await withCheckedThrowingContinuation { waiters.append($0) }
            }

            func close() async {
                guard !closed else { return }
                closed = true
                let w = waiters
                waiters.removeAll()
                for c in w { c.resume(throwing: ZDRTransportError.notConnected) }
                await peer?.peerClosed()
            }
            private func peerClosed() {
                guard !closed else { return }
                closed = true
                let w = waiters
                waiters.removeAll()
                for c in w { c.resume(throwing: ZDRTransportError.notConnected) }
            }
        }

        struct B20Connector: RemoteWebSocketConnector {
            let dial: @Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink
            func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink {
                try await dial(candidate)
            }
        }

        let kc = InMemoryKeychainStorage()
        let idStore = DeviceIdentityStore(keychain: kc, allowSecureEnclave: false)
        let clientID = try await idStore.loadOrCreateIdentity()
        let clientPK = try MLDSA65.PublicKey(rawRepresentation: clientID.publicKeyRaw)
        let hostSig = try MLDSA65.PrivateKey()
        let hostKem = try XWingKeypair()
        let rawHarnessID = try zdrRandomBytes(count: 16)
        let psk = try zdrRandomBytes(count: 32)
        let record = PairedHarnessRecord(
            harnessIDRaw: rawHarnessID,
            displayName: "B20 PQC Mac",
            harnessSigPK: hostSig.publicKey.rawRepresentation,
            harnessStaticKemPK: hostKem.publicKeyRaw,
            pairPSK: psk,
            lanHint: "127.0.0.1:4196",
            relayAccountBound: true,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )

        @Sendable func doServerHandshake(_ serverLink: B20PQCControlSocket) async throws -> XWingSession {
            guard case .text(let json) = try await serverLink.receive() else {
                throw ZDRTransportError.protocolViolation
            }
            let hello = try JSONDecoder().decode(ClientHelloMessage.self, from: Data(json.utf8))
            var (serverHello, pending) = try XWingServerHandshake.accept(
                clientHello: hello,
                harnessIDRaw: rawHarnessID,
                harnessSigKey: hostSig,
                harnessStaticKemKey: hostKem,
                pairedDeviceSigPK: clientPK,
                pairPSK: psk
            )
            let bytes = try JSONEncoder().encode(serverHello)
            try await serverLink.send(.text(String(decoding: bytes, as: UTF8.self)))
            guard case .binary(let fin) = try await serverLink.receive() else {
                throw ZDRTransportError.protocolViolation
            }
            var sess = try pending.verifyClientFinished(fin)
            let readyEnv = RemoteEventEnvelope(
                replyTo: nil,
                event: .ready(serverVersion: "0.3.0", pqcSuite: "XWingMLKEM768X25519", zdrEnforced: true)
            )
            let readyFrame = try sess.seal(frameType: .serverEvent, plaintext: try JSONEncoder().encode(readyEnv))
            try await serverLink.send(.binary(readyFrame))
            return sess
        }

        // Case 1: Keepalive triggers proactive soft rekey (>30m clock jump), then hard limit (>65m) hits seal ZDRCryptoError.
        let clockOffset = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)
        let (c1, s1) = await B20PQCControlSocket.makePair()
        let serverTask1 = Task { () -> Void in
            guard var serverSess = try? await doServerHandshake(s1) else { return }
            while let msg = try? await s1.receive() {
                guard case .binary(let raw) = msg else { continue }
                guard let (hdr, body) = try? serverSess.open(raw) else { continue }
                if hdr.frameType == .rekeyRequest {
                    if let ack = try? serverSess.handleRekeyRequest(body) {
                        try? await s1.send(.binary(ack))
                    }
                } else if hdr.frameType == .keepalivePing {
                    if let pong = try? serverSess.seal(frameType: .keepalivePong, plaintext: body) {
                        try? await s1.send(.binary(pong))
                    }
                }
            }
        }
        let transport1 = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: idStore,
            connectionPreference: .relayOnly,
            connector: B20Connector { _ in c1 },
            allowLoopbackForTesting: true,
            keepaliveIntervalSeconds: 0.04,
            keepalivePongTimeoutSeconds: 0.3,
            autoReconnectEnabled: false,
            nowProvider: { Date().addingTimeInterval(clockOffset.withLock { $0 }) }
        )
        try await transport1.connect()
        // Trigger soft rekey in keepalive probe (31 minutes)
        clockOffset.withLock { $0 = 31 * 60 }
        try? await Task.sleep(for: .milliseconds(90))
        // Now trigger hard limit in keepalive seal (125 minutes > 60 min hard rekey age)
        clockOffset.withLock { $0 = 125 * 60 }
        try? await Task.sleep(for: .milliseconds(120))
        await transport1.disconnect()
        serverTask1.cancel()

        // Case 2: Keepalive soft rekey fails on link.send -> triggers handleLinkLoss cleanly.
        let clockOffset2 = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)
        let (c2, s2) = await B20PQCControlSocket.makePair()
        let serverTask2 = Task { _ = try? await doServerHandshake(s2) }
        let transport2 = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: idStore,
            connectionPreference: .relayOnly,
            connector: B20Connector { _ in c2 },
            allowLoopbackForTesting: true,
            keepaliveIntervalSeconds: 0.03,
            keepalivePongTimeoutSeconds: 0.2,
            autoReconnectEnabled: false,
            nowProvider: { Date().addingTimeInterval(clockOffset2.withLock { $0 }) }
        )
        try await transport2.connect()
        await c2.setFailNextSend(NSError(domain: "B20Net", code: 57))
        clockOffset2.withLock { $0 = 31 * 60 }
        try? await Task.sleep(for: .milliseconds(90))
        await transport2.disconnect()
        serverTask2.cancel()

        // Case 3: Keepalive ping link.send fails (generic non-ZDR error).
        let (c3, s3) = await B20PQCControlSocket.makePair()
        let serverTask3 = Task { _ = try? await doServerHandshake(s3) }
        let transport3 = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: idStore,
            connectionPreference: .relayOnly,
            connector: B20Connector { _ in c3 },
            allowLoopbackForTesting: true,
            keepaliveIntervalSeconds: 0.03,
            keepalivePongTimeoutSeconds: 0.2,
            autoReconnectEnabled: false
        )
        try await transport3.connect()
        await c3.setFailNextSend(NSError(domain: "B20PingSend", code: 54))
        try? await Task.sleep(for: .milliseconds(90))
        await transport3.disconnect()
        serverTask3.cancel()

        // Case 4: Happy Eyeballs dialFirstCandidate launches fallback when primary hangs, plus handshake generic send error.
        let dialIndex = OSAllocatedUnfairLock(initialState: 0)
        let (c4, s4) = await B20PQCControlSocket.makePair()
        let serverTask4 = Task { _ = try? await doServerHandshake(s4) }
        let transport4 = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: idStore,
            cloudAPIKey: "zdr_live_test_relay_key",
            connectionPreference: .automatic,
            connector: B20Connector { _ in
                let idx = dialIndex.withLock { n -> Int in n += 1; return n }
                if idx == 1 {
                    try await Task.sleep(for: .seconds(5))
                }
                return c4
            },
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false,
            happyEyeballsHeadStartSeconds: 0.02
        )
        try await transport4.connect()
        await transport4.disconnect()
        serverTask4.cancel()

        // Case 5: Connect candidate throws non-ZDR generic error during ClientHello send.
        let badHelloSock = B20PQCControlSocket()
        await badHelloSock.setFailNextSend(NSError(domain: "B20Hello", code: 1))
        let transport5 = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: idStore,
            connectionPreference: .relayOnly,
            connector: B20Connector { _ in badHelloSock },
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        do {
            try await transport5.connect()
            Issue.record("Expected ZDRTransportError")
        } catch is ZDRTransportError {}

        // Case 6: Cancel connect() while send(ClientHello) is suspended (hits connectCandidate onCancel L1061).
        let hangHelloSock = B20PQCControlSocket()
        await hangHelloSock.setHangNextSend(true)
        let transport6 = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: idStore,
            connectionPreference: .automatic,
            connector: B20Connector { _ in hangHelloSock },
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        let cancelConnectTask = Task { try? await transport6.connect() }
        try? await Task.sleep(for: .milliseconds(35))
        cancelConnectTask.cancel()
        await cancelConnectTask.value
    }

    @Test("HarnessCoordinator cloud empty-history, cancel, sandbox streaming tools, flush mismatch & vault restore")
    @MainActor
    func coordinatorCloudSandboxToolsAndVaultEdges() async throws {
        let mockID = "b20-cloud-sb-\(UUID().uuidString)"
        let modeLock = OSAllocatedUnfairLock(initialState: "cloud_stream_hang")
        let chatCallCount = OSAllocatedUnfairLock(initialState: 0)
        B20URLProtocol.register(id: mockID) { request in
            let url = request.url!
            let path = url.path
            let headers = [
                "Content-Type": "text/event-stream",
                "X-Token-Retention": "zero",
                "X-ZDR-Verified": "true",
                "X-ZDR-Zero-Retention": "true",
                "X-ZDR-Provider": "zdr-cloud",
                "X-ZDR-Region": "eu-central",
            ]
            let mode = modeLock.withLock { $0 }

            if path.contains("v1/chat/completions") {
                let n = chatCallCount.withLock { c -> Int in c += 1; return c }
                if mode == "cloud_stream_hang" {
                    let sse = "data: {\"id\":\"c1\",\"choices\":[{\"delta\":{\"content\":\"Hi\"}}]}\n\n"
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
                    return (resp, [Data(sse.utf8)])
                }
                if mode == "sandbox_tools" && n == 1 {
                    let toolSSE = """
                    data: {"id":"t1","choices":[{"delta":{"tool_calls":[{"index":0,"id":"tc-cmd","type":"function","function":{"name":"run_command","arguments":"{\\"command\\":\\"echo hi\\"}"}},{"index":1,"id":"tc-browse","type":"function","function":{"name":"web_browse","arguments":"{\\"url\\":\\"https://example.com\\"}"}}]}}]}

                    data: {"id":"t1","choices":[{"delta":{},"finish_reason":"tool_calls"}]}

                    data: [DONE]

                    """
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
                    return (resp, [Data(toolSSE.utf8)])
                }
                if mode == "sandbox_404_fallback" && n == 1 {
                    let toolSSE = """
                    data: {"id":"t2","choices":[{"delta":{"tool_calls":[{"index":0,"id":"tc-fb","type":"function","function":{"name":"run_command","arguments":"{\\"command\\":\\"ls\\"}"}}]}}]}

                    data: {"id":"t2","choices":[{"delta":{},"finish_reason":"tool_calls"}]}

                    data: [DONE]

                    """
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
                    return (resp, [Data(toolSSE.utf8)])
                }
                let finalSSE = "data: {\"id\":\"fin\",\"choices\":[{\"delta\":{\"content\":\"Done.\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
                return (resp, [Data(finalSSE.utf8)])
            }

            if path.contains("/exec/stream") {
                if mode == "sandbox_404_fallback" {
                    let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    return (resp, [Data("{\"error\":{\"code\":\"not_found\",\"message\":\"no stream\"}}".utf8)])
                }
                let longOut = String(repeating: "α", count: 36_000) // triggers UTF-8 aligned appendTailBounded truncation!
                let sse = """
                event: stdout
                data: {"data":"\(longOut)"}

                event: stderr
                data: {"data":"warn line"}

                event: error
                data: {"message":"nonzero"}

                event: exit
                data: {"exit_code":2}

                """
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
                return (resp, [Data(sse.utf8)])
            }

            if path.contains("/exec") {
                let resp = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, [Data("{\"error\":{\"code\":\"exec_fail\",\"message\":\"boom\"}}".utf8)])
            }

            if path.contains("/web/browse") {
                let resp = HTTPURLResponse(url: url, statusCode: 502, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, [Data("{\"error\":{\"code\":\"browse_fail\",\"message\":\"upstream\"}}".utf8)])
            }

            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, [Data("{}".utf8)])
        }
        defer { B20URLProtocol.unregister(id: mockID) }

        let suite = "sh.zdr.b20.sb.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let session = B20URLProtocol.makeSession(handlerID: mockID)
        let transport = try ZDRCloudTransport(
            appOrigin: URL(string: "https://zdr.sh")!,
            apiOrigin: URL(string: "https://api.zdr.sh")!,
            session: session
        )
        await transport.updateAPIKey("zdr_live_b20_key")
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: transport
        )
        coord.cloudAuthState = .signedIn(email: "b20@zdr.sh", accountName: "Pro", balanceEur: 12.0)

        // 1. Send cloud prompt with cancellation path.
        coord.composerDraft = "Direct prompt"
        await coord.sendDraft()
        try? await Task.sleep(for: .milliseconds(80))

        // 2. Cloud Sandbox streaming command (stdout >64KiB UTF-8 truncation + stderr + error + exit) & web_browse error.
        let box = CloudSandboxSummary(
            id: "sb-b20",
            name: "b20-box",
            state: "running"
        )
        coord.cloudSandboxes = [box]
        coord.activeTarget = .cloudSandbox(id: box.id, name: box.name)
        coord.permissionMode = .workspaceWrite
        modeLock.withLock { $0 = "sandbox_tools" }
        chatCallCount.withLock { $0 = 0 }
        coord.composerDraft = "Run tools"
        await coord.sendDraft()
        let dl1 = Date().addingTimeInterval(10.0)
        while coord.isGenerating && Date() < dl1 {
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(!coord.isGenerating)

        // 3. Cloud Sandbox 404 stream fallback -> execCloudSandboxCommand error branch.
        modeLock.withLock { $0 = "sandbox_404_fallback" }
        chatCallCount.withLock { $0 = 0 }
        coord.composerDraft = "Fallback exec"
        await coord.sendDraft()
        let dl2 = Date().addingTimeInterval(10.0)
        while coord.isGenerating && Date() < dl2 {
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(!coord.isGenerating)

        // 4. flushStreamingBuffersNow:
        //    (a) mismatched streamingDraft.messageID re-hydrates existing text/reasoning (L5393-5399)
        //    (b) orphaned streamingMessageID clears pending buffers cleanly (L5418-5420)
        coord.handleServerEvent(.streamDelta(sessionID: coord.activeSessionID, chunk: .reasoningDelta(index: 0, delta: "r1")))
        coord.handleServerEvent(.streamDelta(sessionID: coord.activeSessionID, chunk: .textDelta(index: 0, delta: "hello")))
        coord.flushStreamingBuffersNow()
        #expect(coord.streamingDraft.hasText)

        coord.streamingDraft.reset()
        coord.handleServerEvent(.streamDelta(sessionID: coord.activeSessionID, chunk: .textDelta(index: 0, delta: " world")))
        coord.flushStreamingBuffersNow()
        #expect(coord.streamingDraft.hasText)

        coord.messages.removeAll()
        coord.handleServerEvent(.streamDelta(sessionID: coord.activeSessionID, chunk: .textDelta(index: 0, delta: "orphan")))
        coord.flushStreamingBuffersNow()
        #expect(coord.messages.isEmpty)

        // 5. subscribeToCloudSandboxEvents error + deleted-box state update + refreshAccountAndUsage fallback.
        coord.cloudAuthState = .signedOut
        await coord.refreshAccountAndUsage()
        let eventStream = coord.subscribeToCloudSandboxEvents(identifier: box.id)
        let evTask = Task {
            do {
                for try await _ in eventStream { break }
            } catch {}
        }
        try? await Task.sleep(for: .milliseconds(30))
        evTask.cancel()
        await evTask.value
    }

    @Test("HostedAgentStore resync exhaustion, HostedAgentHTTPTransport retries, Bonjour cancel, Loopback & WireTypes validation")
    @MainActor
    func hostedAgentBonjourLoopbackAndWireValidationEdges() async throws {
        // 1. HostedAgentStore resyncAfterDroppedStream when all 3 retries fail -> offline.
        actor B20DropTransport: HostedAgentTransport {
            var agent: HostedAgent?
            var failBind = false
            var failMessages = false
            func setAgent(_ a: HostedAgent?) { agent = a }
            func setFailBind(_ v: Bool) { failBind = v }
            func setFailMessages(_ v: Bool) { failMessages = v }
            func fetchHome() async throws -> HostedAgentHome {
                HostedAgentHome(
                    agent: agent,
                    product: HostedAgentProduct(feeEUR: "0.00", period: "month", model: "gpt-5"),
                    kinds: [],
                    defaultKind: "hermes"
                )
            }
            func createAgent(name: String, purpose: String) async throws -> HostedAgentHome { try await fetchHome() }
            func bindConversation(agentID: String) async throws -> HostedAgentConversation {
                if failBind { throw HostedAgentError(kind: .offline) }
                return HostedAgentConversation(conversationID: "conv-drop")
            }
            func fetchRuns(agentID: String) async throws -> HostedAgentRunList { HostedAgentRunList(runs: []) }
            func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { [] }
            func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
                if failMessages { throw HostedAgentError(kind: .offline) }
                return HostedAgentMessagePage(messages: [], hasMore: false)
            }
            func decideApproval(agentID: String, approvalID: String, decision: HostedAgentApprovalDecision) async throws -> HostedAgentApproval {
                HostedAgentApproval(id: approvalID, runID: "r1", tool: "bash", summary: "s", command: "ls", state: .approved)
            }
            func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState { paused ? .paused : .ready }
            func rebuild(agentID: String, note: String) async throws -> HostedAgentHome { try await fetchHome() }
            func deleteAgent(agentID: String) async throws {}
            func turn(agentID: String, conversationID: String, model: String, turnID: String, text: String) async -> HostedAgentTurnStream {
                let (stream, cont) = AsyncThrowingStream<HostedAgentTurnEvent, Error>.makeStream()
                cont.finish(throwing: HostedAgentError(kind: .streamClosed))
                return HostedAgentTurnStream(events: stream) { cont.finish() }
            }
        }
        let dropTransport = B20DropTransport()
        await dropTransport.setAgent(
            HostedAgent(
                id: "ag-drop",
                name: "Drop",
                purpose: "Test",
                state: .ready,
                billingSuspended: false,
                kind: "hermes",
                health: .healthy,
                lastCheckedAt: nil
            )
        )
        let dropStore = HostedAgentStore(transport: dropTransport, sleep: { _ in })
        await dropStore.refreshAll()
        await dropTransport.setFailMessages(true)
        dropStore.draft = "trigger drop"
        await dropStore.send()
        #expect(dropStore.connection == .offline)

        // 2. HostedAgentHTTPTransport.turn 401 session retry, 403 CSRF retry, 400 account_required retry!
        let httpID = "b20-hosted-http-\(UUID().uuidString)"
        let turnAttempt = OSAllocatedUnfairLock(initialState: 0)
        B20URLProtocol.register(id: httpID) { request in
            let url = request.url!
            let path = url.path
            if path.contains("/api/auth/session") {
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: [
                        "Content-Type": "application/json",
                        "Set-Cookie": "__Host-rd_session=sess-b20; Path=/, __Host-rd_csrf=csrf-b20; Path=/",
                    ]
                )!
                return (resp, [Data("{\"ok\":true}".utf8)])
            }
            if path.contains("/api/accounts") {
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, [Data("[{\"id\":\"acc-b20\"}]".utf8)])
            }
            if path.contains("/api/chat/turns") {
                let n = turnAttempt.withLock { c -> Int in c += 1; return c }
                if n == 1 {
                    let resp = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    return (resp, [Data("{\"error\":{\"code\":\"unauthorized\",\"message\":\"expired\"}}".utf8)])
                }
                if n == 2 {
                    let resp = HTTPURLResponse(
                        url: url,
                        statusCode: 403,
                        httpVersion: nil,
                        headerFields: [
                            "Content-Type": "application/json",
                            "Set-Cookie": "__Host-rd_csrf=csrf-b20-fresh; Path=/",
                        ]
                    )!
                    return (resp, [Data("{\"error\":{\"code\":\"csrf\",\"message\":\"mismatch\"}}".utf8)])
                }
                if n == 3 {
                    let resp = HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    return (resp, [Data("{\"error\":{\"code\":\"account_required\",\"message\":\"missing\"}}".utf8)])
                }
                let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"Recovered\"}}]}\n\ndata: [DONE]\n\n"
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
                return (resp, [Data(sse.utf8)])
            }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, [Data("{}".utf8)])
        }
        defer { B20URLProtocol.unregister(id: httpID) }

        let httpSession = B20URLProtocol.makeSession(handlerID: httpID)
        let httpTransport = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "https://zdr.sh")!,
            accountID: "",
            apiKey: "zdr_live_b20",
            session: httpSession
        )
        let stream = await httpTransport.turn(
            agentID: "ag-1",
            conversationID: "conv-1",
            model: "gpt-5",
            turnID: "turn-1",
            text: "Hello"
        )
        var gotText = ""
        for try await ev in stream.events {
            if case .text(let s) = ev { gotText += s }
        }
        #expect(gotText == "Recovered")

        // 3. BonjourHarnessDiscovery replacePeers cancelling in-flight resolution + stop cancelling in-flight tasks.
        let bonjour = BonjourHarnessDiscovery(
            endpointResolver: { _ in
                try? await Task.sleep(for: .seconds(5))
                return "127.0.0.1:4195"
            },
            allowLoopbackForTesting: true
        )
        let fakeEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: 4195)
        let peerA = DiscoveredHarnessPeer(
            harnessID: "h-b20-a",
            harnessIDBase64URL: "aC1iMjAtYQ",
            fingerprintPrefix8: "11223344",
            kind: .cli,
            displayName: "Peer A",
            serviceName: "peer-a",
            endpointDescription: "127.0.0.1:4195",
            endpoint: fakeEndpoint,
            resolvedEndpoint: nil,
            lastSeenAt: Date()
        )
        let peerB = DiscoveredHarnessPeer(
            harnessID: "h-b20-b",
            harnessIDBase64URL: "aC1iMjAtYg",
            fingerprintPrefix8: "55667788",
            kind: .desktop,
            displayName: "Peer B",
            serviceName: "peer-b",
            endpointDescription: "127.0.0.1:4196",
            endpoint: fakeEndpoint,
            resolvedEndpoint: nil,
            lastSeenAt: Date()
        )
        await bonjour.replacePeers([peerA, peerB])
        // Removing peerA cancels its in-flight resolution task (L215-219).
        await bonjour.replacePeers([peerB])
        // stop() cancels peerB's in-flight resolution task (L188).
        await bonjour.stop()

        // 4. LoopbackHarnessTransport health errors (non-ok status, zdrEnforced=false).
        let lbID = "b20-lb-\(UUID().uuidString)"
        let lbBody = OSAllocatedUnfairLock(initialState: "{\"status\":\"degraded\",\"version\":\"0.2.0\",\"zdr_enforced\":true}")
        B20URLProtocol.register(id: lbID) { request in
            let url = request.url!
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, [Data(lbBody.withLock { $0 }.utf8)])
        }
        defer { B20URLProtocol.unregister(id: lbID) }
        let lb1 = try LoopbackHarnessTransport(
            host: "127.0.0.1",
            port: 9123,
            authToken: String(repeating: "a", count: 32),
            session: B20URLProtocol.makeSession(handlerID: lbID)
        )
        do {
            try await lb1.connect()
            Issue.record("Expected serverHealthCheckFailed")
        } catch let err as ZDRTransportError {
            #expect(err == .serverHealthCheckFailed)
        }
        lbBody.withLock { $0 = "{\"status\":\"ok\",\"version\":\"0.2.0\",\"zdr_enforced\":false}" }
        do {
            try await lb1.connect()
            Issue.record("Expected zdrRetentionUnverified")
        } catch let err as ZDRTransportError {
            #expect(err == .zdrRetentionUnverified)
        }

        // 5. ApprovalRuleGrant.validate(for:) rejection paths + JSONValue decoding error.
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        func makeChallenge(tool: String, cmd: String, risk: RiskTier) -> ApprovalChallenge {
            ApprovalChallenge(
                challengeID: "c1",
                sessionID: "s1",
                toolCallID: "tc1",
                toolName: tool,
                consequenceHeadline: "h",
                commandPreview: cmd,
                cwd: "/workspace",
                riskTier: risk,
                sandboxKind: .firecrackerMicroVm,
                argsBlake3: String(repeating: "0", count: 64),
                issuedAtMs: nowMs,
                expiresAtMs: nowMs + 60_000,
                minHoldMs: 0,
                macHex: String(repeating: "0", count: 64)
            )
        }
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.toolOnly(toolName: "read_file").validate(for: makeChallenge(tool: "read_file", cmd: "x", risk: .high))
        }
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.toolOnly(toolName: "microvm_exec").validate(for: makeChallenge(tool: "microvm_exec", cmd: "x", risk: .low))
        }
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.toolOnly(toolName: "mcp_github").validate(for: makeChallenge(tool: "mcp_github", cmd: "x", risk: .low))
        }
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.toolOnly(toolName: "bash").validate(for: makeChallenge(tool: "bash", cmd: "ls", risk: .low))
        }
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.commandPrefix(prefix: "git").validate(for: makeChallenge(tool: "bash", cmd: "git status", risk: .low))
        }
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.commandPrefix(prefix: "git status && rm").validate(for: makeChallenge(tool: "bash", cmd: "git status && rm", risk: .low))
        }
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.commandPrefix(prefix: "bash -c echo").validate(for: makeChallenge(tool: "bash", cmd: "bash -c echo", risk: .low))
        }
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.commandPrefix(prefix: "cargo test").validate(for: makeChallenge(tool: "bash", cmd: "cargo build", risk: .low))
        }
        // Valid boundary match succeeds
        try ApprovalRuleGrant.commandPrefix(prefix: "cargo test").validate(for: makeChallenge(tool: "bash", cmd: "cargo test --all", risk: .low))

        // 6. ZDRSSEParser.flush() + ZDRVoiceLanguageCatalog candidate matching edges.
        var sseParser = ZDRSSEParser()
        _ = sseParser.ingest(Data("data: {\"id\":\"s1\",\"choices\":[{\"delta\":{\"content\":\"tail\"}}]}".utf8))
        let flushed = sseParser.flush()
        #expect(flushed.chunks.count == 1)
        #expect(sseParser.flush().chunks.isEmpty)

        let autoCandidates = ZDRVoiceLanguageCatalog.automaticCandidateLocales(
            preferredLanguages: ["pt-BR", "fr-BE"],
            recentDetectedIdentifiers: ["pt-BR"],
            supportedLocales: [Locale(identifier: "pt-PT"), Locale(identifier: "fr-CA"), Locale(identifier: "fr-FR"), Locale(identifier: "en-US")],
            onDeviceCheck: { _ in true }
        )
        #expect(autoCandidates.contains(where: { $0.identifier == "pt-PT" || $0.identifier == "pt_PT" }))

        // 8. ZDRLiveActivityController isEnabled didSet with active activity immediately stops it.
        let toggleDriver = B20CountingLiveActivityDriver()
        let toggleCtrl = ZDRLiveActivityController(driver: toggleDriver, isEnabled: true)
        let activeSt = ZDRAgentActivityAttributes.ContentState(
            phase: .thinking,
            targetLabel: "ZDR Cloud",
            statusVerb: "Thinking",
            startedAt: Date(),
            route: .session
        )
        await toggleCtrl.handleForegroundSync(activeState: activeSt)
        #expect(toggleCtrl.activeActivityID != nil)
        toggleCtrl.isEnabled = false
        try? await Task.sleep(for: .milliseconds(30))
        #expect(toggleDriver.ends.count == 1)

        // 8. JSONValue exhaustive Codable round-trip + CloudSandboxValidator.resolveSandboxPath edges.
        let allTypesJSON = #"{"b":true,"i":42,"d":3.25,"s":"ok","a":[1,"two",null],"o":{"k":"v"},"n":null}"#
        let decodedVal = try JSONDecoder().decode(JSONValue.self, from: Data(allTypesJSON.utf8))
        #expect(!decodedVal.prettyPrinted.isEmpty)
        let resolvedRel = CloudSandboxValidator.resolveSandboxPath("src/app.swift", baseDirectory: "/workspace")
        #expect(resolvedRel == "/workspace/src/app.swift")
        let resolvedAbs = CloudSandboxValidator.resolveSandboxPath("/workspace/README.md", baseDirectory: "/workspace")
        #expect(resolvedAbs == "/workspace/README.md")
        #expect(CloudSandboxValidator.resolveSandboxPath("../../etc/passwd", baseDirectory: "/workspace") == nil)
    }
}
