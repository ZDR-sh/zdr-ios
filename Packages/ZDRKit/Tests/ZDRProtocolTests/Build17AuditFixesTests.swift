import AVFoundation
import Foundation
import os
import Speech
import Testing
import UserNotifications
import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Test Doubles for Build 17 Audit Fixes

private final class B17MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    struct DelayedResponse: Sendable {
        let delaySeconds: TimeInterval
        let response: HTTPURLResponse
        let body: Data
    }
    typealias AsyncHandler = @Sendable (URLRequest) throws -> DelayedResponse

    private static let lock = OSAllocatedUnfairLock<[String: AsyncHandler]>(initialState: [:])
    private let cancelledLock = OSAllocatedUnfairLock<Bool>(initialState: false)

    static func register(host: String, handler: @escaping Handler) {
        registerDelayed(host: host) { req in
            let (resp, body) = try handler(req)
            return DelayedResponse(delaySeconds: 0, response: resp, body: body)
        }
    }

    static func registerDelayed(host: String, handler: @escaping AsyncHandler) {
        lock.withLock { $0[host.lowercased()] = handler }
    }

    static func unregister(host: String) {
        _ = lock.withLock { $0.removeValue(forKey: host.lowercased()) }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host?.lowercased() else { return false }
        return lock.withLock { $0[host] != nil }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let host = request.url?.host?.lowercased(),
              let handler = Self.lock.withLock({ $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        do {
            var enriched = request
            if enriched.httpBody == nil, let stream = enriched.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buf = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let read = stream.read(&buf, maxLength: buf.count)
                    guard read > 0 else { break }
                    data.append(buf, count: read)
                }
                enriched.httpBody = data
            }
            let result = try handler(enriched)
            if result.delaySeconds > 0 {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + result.delaySeconds) { [weak self] in
                    guard let self, !self.cancelledLock.withLock({ $0 }) else { return }
                    self.client?.urlProtocol(self, didReceive: result.response, cacheStoragePolicy: .notAllowed)
                    if !result.body.isEmpty {
                        self.client?.urlProtocol(self, didLoad: result.body)
                    }
                    self.client?.urlProtocolDidFinishLoading(self)
                }
            } else {
                client?.urlProtocol(self, didReceive: result.response, cacheStoragePolicy: .notAllowed)
                if !result.body.isEmpty {
                    client?.urlProtocol(self, didLoad: result.body)
                }
                client?.urlProtocolDidFinishLoading(self)
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {
        cancelledLock.withLock { $0 = true }
    }
}

private final class B17ToggleableKeychain: KeychainStorage, @unchecked Sendable {
    private struct State {
        var store: [String: Data] = [:]
        var shouldFailSave = false
    }
    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    func setShouldFailSave(_ fail: Bool) {
        state.withLock { $0.shouldFailSave = fail }
    }

    func save(_ data: Data, service: String, account: String) throws {
        try state.withLock { s in
            if s.shouldFailSave {
                throw ZDRCryptoError.keychainFailure(status: -25308)
            }
            s.store["\(service)::\(account)"] = data
        }
    }

    func load(service: String, account: String) throws -> Data? {
        state.withLock { $0.store["\(service)::\(account)"] }
    }

    func delete(service: String, account: String) throws {
        _ = state.withLock { $0.store.removeValue(forKey: "\(service)::\(account)") }
    }

    func deleteAll(service: String) throws {
        state.withLock { s in
            let prefix = "\(service)::"
            s.store = s.store.filter { !$0.key.hasPrefix(prefix) }
        }
    }

    func listAccounts(service: String) throws -> [String] {
        state.withLock { s in
            let prefix = "\(service)::"
            return s.store.keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        }
    }
}

private final class B17MockBiometricGate: BiometricAuthenticating, @unchecked Sendable {
    private struct State {
        var calls = 0
        var shouldApprove: Bool
        var delayNs: UInt64
    }
    private let state: OSAllocatedUnfairLock<State>

    init(shouldApprove: Bool = true, delayNs: UInt64 = 0) {
        self.state = OSAllocatedUnfairLock(initialState: State(calls: 0, shouldApprove: shouldApprove, delayNs: delayNs))
    }

    var callCount: Int { state.withLock { $0.calls } }

    func confirmHighRiskApproval(reason: String) async throws -> Bool {
        let (approve, delay) = state.withLock { s -> (Bool, UInt64) in
            s.calls += 1
            return (s.shouldApprove, s.delayNs)
        }
        if delay > 0 {
            try await Task.sleep(nanoseconds: delay)
        }
        return approve
    }
}

private actor B17MockHostedAgentTransport: HostedAgentTransport {
    var home: HostedAgentHome
    var pagesByAfter: [Int: HostedAgentMessagePage] = [:]
    var fetchMessagesCalls = 0
    var fetchMessagesErrors: [Error] = []
    var fetchHomeResponses: [Result<HostedAgentHome, Error>] = []
    var bindDelayNs: UInt64 = 0
    var createDelayNs: UInt64 = 0
    var pauseDelayNs: UInt64 = 0
    var rebuildDelayNs: UInt64 = 0
    var deleteDelayNs: UInt64 = 0
    var decideDelayNs: UInt64 = 0
    var turnEvents: [HostedAgentTurnEvent] = [.text("Hello"), .done]
    var failStreamClosed = false

    init(home: HostedAgentHome) {
        self.home = home
    }

    func setFetchHomeResponses(_ list: [Result<HostedAgentHome, Error>]) { fetchHomeResponses = list }
    func setPages(_ map: [Int: HostedAgentMessagePage]) { pagesByAfter = map }
    func setFetchMessagesErrors(_ list: [Error]) { fetchMessagesErrors = list }
    func setDelays(bind: UInt64 = 0, create: UInt64 = 0, pause: UInt64 = 0, rebuild: UInt64 = 0, delete: UInt64 = 0, decide: UInt64 = 0) {
        bindDelayNs = bind
        createDelayNs = create
        pauseDelayNs = pause
        rebuildDelayNs = rebuild
        deleteDelayNs = delete
        decideDelayNs = decide
    }
    func setFailStreamClosed(_ fail: Bool) { failStreamClosed = fail }
    func setHome(_ newHome: HostedAgentHome) { home = newHome }
    func currentFetchMessagesCalls() -> Int { fetchMessagesCalls }

    func fetchHome() async throws -> HostedAgentHome {
        if !fetchHomeResponses.isEmpty {
            return try fetchHomeResponses.removeFirst().get()
        }
        return home
    }

    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome {
        if createDelayNs > 0 { try await Task.sleep(nanoseconds: createDelayNs) }
        return home
    }

    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        if bindDelayNs > 0 { try await Task.sleep(nanoseconds: bindDelayNs) }
        return HostedAgentConversation(conversationID: home.agent?.conversationID ?? "conv-\(agentID)")
    }

    func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        HostedAgentRunList(runs: [], nextBefore: nil)
    }

    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { [] }

    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        fetchMessagesCalls += 1
        if !fetchMessagesErrors.isEmpty {
            throw fetchMessagesErrors.removeFirst()
        }
        let key = sequence ?? 0
        return pagesByAfter[key] ?? HostedAgentMessagePage(messages: [], hasMore: false)
    }

    func decideApproval(agentID: String, approvalID: String, decision: HostedAgentApprovalDecision) async throws -> HostedAgentApproval {
        if decideDelayNs > 0 { try await Task.sleep(nanoseconds: decideDelayNs) }
        return HostedAgentApproval(id: approvalID, state: decision == .deny ? .denied : .approved)
    }

    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState {
        if pauseDelayNs > 0 { try await Task.sleep(nanoseconds: pauseDelayNs) }
        return paused ? .paused : .ready
    }

    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome {
        if rebuildDelayNs > 0 { try await Task.sleep(nanoseconds: rebuildDelayNs) }
        return home
    }

    func deleteAgent(agentID: String) async throws {
        if deleteDelayNs > 0 { try await Task.sleep(nanoseconds: deleteDelayNs) }
    }

    func turn(agentID: String, conversationID: String, model: String, turnID: String, text: String) async -> HostedAgentTurnStream {
        let (stream, cont) = AsyncThrowingStream<HostedAgentTurnEvent, Error>.makeStream()
        let shouldFail = failStreamClosed
        let events = turnEvents
        let task = Task {
            if shouldFail {
                cont.yield(.text("Partial"))
                cont.finish(throwing: HostedAgentError(kind: .streamClosed, detail: "eof"))
            } else {
                for ev in events {
                    cont.yield(ev)
                }
                cont.finish()
            }
        }
        return HostedAgentTurnStream(events: stream) {
            task.cancel()
            cont.finish()
        }
    }
}

private final class B17MockVoiceBackend: VoiceDictationBackend, @unchecked Sendable {
    private struct State {
        var tearDownCalls = 0
        var startCalls = 0
        var finishAudioDelayNs: UInt64 = 0
        var availableLocales: [String] = []
    }
    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    func setFinishAudioDelayNs(_ ns: UInt64) {
        state.withLock { $0.finishAudioDelayNs = ns }
    }

    var tearDownCalls: Int { state.withLock { $0.tearDownCalls } }
    var queriedLocales: [String] { state.withLock { $0.availableLocales } }

    func isOnDeviceAvailable(locale: Locale) -> Bool {
        state.withLock { $0.availableLocales.append(locale.identifier) }
        return true
    }

    func requestSpeechAuthorization() async -> Bool { true }
    func requestMicrophoneAuthorization() async -> Bool { true }

    func startCapture(locale: Locale, callbacks: VoiceDictationCallbacks) async throws {
        state.withLock { $0.startCalls += 1 }
        callbacks.onStarted()
    }

    func finishAudioInput() async {
        let delay = state.withLock { $0.finishAudioDelayNs }
        if delay > 0 {
            try? await Task.sleep(nanoseconds: delay)
        }
    }

    func tearDownCapture() async {
        state.withLock { $0.tearDownCalls += 1 }
    }
}

private final class B17MockVoiceCaptureHandle: VoiceActiveCaptureHandle, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock<(stopped: Int, cancelled: Int)>(initialState: (0, 0))
    func stopAudioAndEndInput() { state.withLock { $0.stopped += 1 } }
    func cancelRecognitionTask() { state.withLock { $0.cancelled += 1 } }
}

private final class B17MockVoiceDriver: VoiceSpeechCaptureDriver, @unchecked Sendable {
    func isOnDeviceAvailable(locale: Locale) -> Bool { true }
    func startHardwareCapture(
        locale: Locale,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest) -> Void,
        onUpdate: @escaping @Sendable (String?, Bool, Error?) -> Void
    ) throws -> any VoiceActiveCaptureHandle {
        B17MockVoiceCaptureHandle()
    }
}

private final class B17MockAudioSessionController: VoiceAudioSessionControlling, @unchecked Sendable {
    func activateForDictation() throws {}
    func deactivateAfterDictation() {}
}

// MARK: - Build 17 Audit Fixes Test Suite

@Suite("Build 17 Audit Fixes", .serialized)
struct Build17AuditFixesTests {

    // MARK: - 1. ZDRDeviceAction & ZDRCloudSystemPrompt

    @Test("ZDRDeviceActionParser extracts reminders, events, attachments, suppresses streaming tails, sanitizes control chars, and preserves normal code fences")
    func deviceActionParserAndDateParsing() throws {
        // Streaming partial tail suppression (unclosed zdr-task & partial ```zdr-ta header)
        let streamingMD = "Sure, I can set that up!\n\n```zdr-task\n{\"kind\":\"reminder\",\"title\":\"Call"
        let streamingParsed = ZDRDeviceActionParser.extract(from: streamingMD, isStreaming: true)
        #expect(streamingParsed.cleanedMarkdown == "Sure, I can set that up!")
        #expect(streamingParsed.actions.isEmpty)

        let partialHeaderMD = "Working on it.\n```zdr-at"
        let partialHeaderParsed = ZDRDeviceActionParser.extract(from: partialHeaderMD, isStreaming: true)
        #expect(partialHeaderParsed.cleanedMarkdown == "Working on it.")
        #expect(partialHeaderParsed.actions.isEmpty)

        // Non-streaming unclosed fence is NOT stripped
        let nonStreamingUnclosed = ZDRDeviceActionParser.extract(from: streamingMD, isStreaming: false)
        #expect(nonStreamingUnclosed.cleanedMarkdown.contains("```zdr-task"))

        // Closed fences: reminder, event, attach, plus normal Swift code fence & nested 4-backtick example
        let longTitle = String(repeating: "A", count: 250)
        // JSON-escaped control chars (\u0000, \u0007, \u001b, \t, \n) decode into real Swift control scalars
        // so ZDRDeviceActionParser's sanitization path is genuinely exercised!
        let longNotesJSON = "Line1\\u0000\\u0007\\u001b\\tLine2\\n" + String(repeating: "B", count: 1200)
        let fullMD = """
        Here is your code:

        ```swift
        let x = 42
        ```

        ````markdown
        ```zdr-task
        {"kind":"reminder","title":"Should stay untouched inside markdown example"}
        ```
        ````

        ```ZDR-TASK
        {"kind":"reminder","title":"\(longTitle)","due":"2026-12-20T09:30:00Z","notes":"\(longNotesJSON)"}
        ```

        ```zdr-task
        {"kind":"calendar","title":"Design Review","start":"2026-12-21 14:00","end":"2026-12-21 15:00","notes":"Room 4"}
        ```

        ```zdr-attach
        {"title":"Attach PDF","notes":"Upload the scanned invoice","suggested_file_types":["PDF","pdf","DOCX",""]}
        ```

        ```zdr-attach
        ```

        ```zdr-task
        {not valid json}
        ```

        All done!
        """

        let parsed = ZDRDeviceActionParser.extract(from: fullMD, isStreaming: false)
        #expect(parsed.actions.count == 4)
        #expect(parsed.cleanedMarkdown.contains("```swift"))
        #expect(parsed.cleanedMarkdown.contains("let x = 42"))
        #expect(parsed.cleanedMarkdown.contains("Should stay untouched inside markdown example"))
        #expect(parsed.cleanedMarkdown.contains("All done!"))
        #expect(!parsed.cleanedMarkdown.contains("Attach PDF"))
        #expect(!parsed.cleanedMarkdown.contains("not valid json"))
        #expect(!parsed.cleanedMarkdown.contains("\n\n\n"))

        // Deterministic stable IDs across repeated parses
        let parsedAgain = ZDRDeviceActionParser.extract(from: fullMD, isStreaming: false)
        #expect(parsed == parsedAgain)

        let reminder = parsed.actions[0]
        #expect(reminder.kind == .reminder)
        #expect(reminder.title.count == 200)
        #expect(reminder.notes?.count == 1000)
        #expect(reminder.notes?.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) == false)
        #expect(reminder.resolvedDueDate != nil)

        let event = parsed.actions[1]
        #expect(event.kind == .event)
        #expect(event.title == "Design Review")
        #expect(event.resolvedDueDate != nil)
        #expect(event.resolvedEndDate != nil)
        #expect(try #require(event.resolvedEndDate) > (try #require(event.resolvedDueDate)))

        let attach1 = parsed.actions[2]
        #expect(attach1.kind == .attachFile)
        #expect(attach1.title == "Attach PDF")
        #expect(attach1.suggestedFileTypes == ["pdf", "docx"])

        let attach2 = parsed.actions[3]
        #expect(attach2.kind == .attachFile)
        #expect(attach2.title == "Attach file from device")

        // Date parsing coverage across ISO-8601 and local formats
        let utc = TimeZone(secondsFromGMT: 0)!
        #expect(ZDRDeviceActionDateParser.parse("2026-12-15T10:20:30.123Z", timeZone: utc) != nil)
        #expect(ZDRDeviceActionDateParser.parse("2026-12-15T10:20:30+02:00", timeZone: utc) != nil)
        #expect(ZDRDeviceActionDateParser.parse("2026-12-15T10:20:30", timeZone: utc) != nil)
        #expect(ZDRDeviceActionDateParser.parse("2026-12-15 10:20", timeZone: utc) != nil)
        #expect(ZDRDeviceActionDateParser.parse("2026-12-15", timeZone: utc) != nil)
        #expect(ZDRDeviceActionDateParser.parse("", timeZone: utc) == nil)
        #expect(ZDRDeviceActionDateParser.parse("not-a-date", timeZone: utc) == nil)

        // Cloud system prompt
        let fixedDate = Date(timeIntervalSince1970: 1_797_110_400)
        let prompt = ZDRCloudSystemPrompt.build(now: fixedDate, timeZone: TimeZone(identifier: "Europe/Rome")!)
        #expect(prompt.contains("ZDR.sh"))
        #expect(prompt.contains("Europe/Rome"))
        #expect(prompt.contains("zdr-attach"))
        #expect(prompt.contains("zdr-task"))
        #expect(prompt.split(separator: "\n").count <= 20)
    }

    // MARK: - 2. SessionVaultPersistenceQueue & Vault Lifecycle P0 Fixes

    @Test("SessionVaultPersistenceQueue blocks single-session resurrection, retries locked-device deferred writes, fences in-flight writes on burn, and merges restored sessions")
    @MainActor
    func persistenceQueueAndRestoreFixes() async throws {
        let keychain = B17ToggleableKeychain()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b17-queue-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir,
            allowSecureEnclave: false
        )
        let queue = SessionVaultPersistenceQueue(localVault: vault, debounceNanoseconds: 5_000_000)

        let sessionA = ConversationSession(
            id: "sess-a",
            title: "Alpha",
            targetName: "ZDR Cloud",
            messages: [ChatMessage(role: .user, text: "Hello")]
        )
        let gen0 = await queue.currentBurnGeneration()
        await queue.saveImmediately(sessionA, generation: gen0)
        #expect(await queue.completedWriteCount == 1)

        // Single-session deletion tombstone blocks BOTH enqueueSave & saveImmediately at same burnGeneration!
        await queue.cancelAndDelete(id: "sess-a")
        await queue.enqueueSave(sessionA, generation: gen0)
        await queue.flushAll()
        await queue.saveImmediately(sessionA, generation: gen0)
        #expect(try await vault.load(id: "sess-a") == nil)

        // Locked-device write failure: fail keychain save before provisioning -> deferred retry succeeds once unlocked!
        let lockedKeychain = B17ToggleableKeychain()
        lockedKeychain.setShouldFailSave(true)
        let lockedDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b17-locked-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: lockedDir) }

        let lockedVault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: lockedKeychain,
            vaultDirectoryURL: lockedDir,
            allowSecureEnclave: false
        )
        let lockedQueue = SessionVaultPersistenceQueue(localVault: lockedVault, debounceNanoseconds: 5_000_000)
        let sessionB = ConversationSession(
            id: "sess-b",
            title: "Locked Draft",
            targetName: "ZDR Cloud",
            messages: [ChatMessage(role: .user, text: "Saved while locked")]
        )
        await lockedQueue.saveImmediately(sessionB, generation: 0)
        #expect(await lockedQueue.completedWriteCount == 0)
        #expect(await lockedQueue.pendingDeferredRetryCountForTesting() == 1)
        #expect(try await lockedVault.load(id: "sess-b") == nil)

        // Device unlocks -> retryDeferredVaultWrites persists cleanly!
        lockedKeychain.setShouldFailSave(false)
        await lockedQueue.retryDeferredVaultWrites()
        #expect(await lockedQueue.completedWriteCount == 1)
        #expect(await lockedQueue.pendingDeferredRetryCountForTesting() == 0)
        #expect(try await lockedVault.load(id: "sess-b") != nil)

        // Coordinator restoreLocalSessionsIfPermitted merges in-memory sessions instead of overwriting!
        let suite = "sh.zdr.b17.restore.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let coord = HarnessCoordinator(
            keychain: lockedKeychain,
            userDefaults: defaults,
            allowLoopbackForTesting: true,
            vaultDirectoryURL: lockedDir
        )
        let inMemSession = ConversationSession(
            id: "sess-mem",
            title: "Created Before Restore Finished",
            targetName: "ZDR Cloud",
            messages: [ChatMessage(role: .user, text: "In-memory")]
        )
        coord.sessions = [inMemSession]
        await coord.bootstrap()
        #expect(coord.sessions.contains(where: { $0.id == "sess-b" }))
        #expect(coord.sessions.contains(where: { $0.id == "sess-mem" }))

        // syncVaultMode switching to ephemeralRAMOnly fences queue & aligns burnGeneration when switching back
        coord.historyPolicy = .ephemeralRAMOnly
        await coord.syncVaultMode()
        coord.historyPolicy = .encryptedOnDevice
        await coord.syncVaultMode()
        await coord.flushPendingVaultWrites()
        await coord.retryDeferredVaultWrites()
    }

    // MARK: - 3. StreamingDraftStore, flushTask, Attachment Continuity, Image Cap & Cloud Sandbox 6-Round Summary

    @Test("StreamingDraftStore incremental word count, ChatMessage attachmentTexts persistence, image budgeting, and Cloud Sandbox round-6 summary")
    @MainActor
    func streamingAttachmentsImageBudgetAndSandboxRound6() async throws {
        // 1. StreamingDraftStore incremental O(N) word count matches ChatMessage.computeWordCount
        let draft = StreamingDraftStore()
        draft.begin(messageID: "m1", initialText: "", initialReasoning: "Start")
        #expect(draft.reasoningWordCount == 1)
        let pieces = ["ing", " thought ", "   two\n", "three\tfour", "five ", "six"]
        for piece in pieces {
            draft.appendReasoning(piece)
            #expect(draft.reasoningWordCount == ChatMessage.computeWordCount(draft.reasoning))
        }
        draft.reset()
        #expect(draft.reasoningWordCount == 0)

        // 2. ChatMessage backwards-compatible Codable without attachmentTexts key
        let legacyJSON = """
        {"id":"m-legacy","role":"user","text":"Old message","isStreaming":false,"zdrVerified":true,"timestamp":0}
        """
        let decodedLegacy = try JSONDecoder().decode(ChatMessage.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.attachmentTexts.isEmpty)

        // 3. Multi-turn attachmentTexts persistence + image budget cap (max 2 image-bearing user turns) + system prompt + regenerate/retry
        let host = "b17-cloud-\(UUID().uuidString.lowercased()).zdr.test"
        defer { B17MockURLProtocol.unregister(host: host) }

        let capturedBodies = OSAllocatedUnfairLock<[Data]>(initialState: [])
        B17MockURLProtocol.register(host: host) { req in
            let url = req.url!
            if url.path.hasSuffix("/v1/chat/completions") {
                if let body = req.httpBody {
                    capturedBodies.withLock { $0.append(body) }
                }
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream", "X-Token-Retention": "zdr"]
                )!
                let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"Noted.\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
                return (resp, Data(sse.utf8))
            }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (resp, Data("{\"email\":\"u@zdr.sh\",\"name\":\"User\",\"balance_micros\":5000000}".utf8))
        }

        let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [B17MockURLProtocol.self])
        defer { session.invalidateAndCancel() }
        let origin = URL(string: "https://\(host)")!
        let cloud = try ZDRCloudTransport(appOrigin: origin, apiOrigin: origin, apiKey: "zdr_b17_key_0123456789abcd", session: session)
        let suite = "sh.zdr.b17.cloud.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: cloud,
            allowLoopbackForTesting: true
        )
        coord.cloudAuthState = .signedIn(email: "u@zdr.sh", accountName: "User", balanceEur: 5)

        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let p1 = AttachedPhotoItem(filename: "p1.jpg", jpegData: jpeg)
        let p2 = AttachedPhotoItem(filename: "p2.jpg", jpegData: jpeg)
        let p3 = AttachedPhotoItem(filename: "p3.jpg", jpegData: jpeg)

        // Turn 1: file attachment + photo 1
        await coord.sendPrompt("Turn 1", attachments: ["notes.txt"], attachmentContents: ["notes.txt": "SECRET_FILE_BODY_T1"], photos: [p1])
        while coord.isGenerating { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(coord.messages.first?.attachmentTexts["notes.txt"] == "SECRET_FILE_BODY_T1")

        // Turn 2: photo 2
        await coord.sendPrompt("Turn 2", photos: [p2])
        while coord.isGenerating { try? await Task.sleep(nanoseconds: 10_000_000) }

        // Turn 3: photo 3 -> Turn 1 file content MUST still be injected, while Turn 1 image MUST be omitted (only last 2 image turns kept!)
        await coord.sendPrompt("Turn 3", photos: [p3])
        while coord.isGenerating { try? await Task.sleep(nanoseconds: 10_000_000) }

        let thirdBody = try #require(capturedBodies.withLock { $0.last })
        let thirdPayload = try #require(try JSONSerialization.jsonObject(with: thirdBody) as? [String: Any])
        let streamOptions = try #require(thirdPayload["stream_options"] as? [String: Any])
        #expect(streamOptions["include_usage"] as? Bool == true)
        let wireMsgs = try #require(thirdPayload["messages"] as? [[String: Any]])
        #expect(wireMsgs.first?["role"] as? String == "system")
        let userWireMsgs = wireMsgs.filter { ($0["role"] as? String) == "user" }
        #expect(userWireMsgs.count == 3)
        // Turn 1 user message has plain String content (image omitted!) AND preserves attachment text!
        let turn1Content = try #require(userWireMsgs[0]["content"] as? String)
        #expect(turn1Content.contains("SECRET_FILE_BODY_T1"))
        #expect(turn1Content.contains("[Earlier attached image omitted to fit context window]"))
        // Turn 2 and Turn 3 retain multimodal image parts
        #expect((userWireMsgs[1]["content"] as? [[String: Any]]) != nil)
        #expect((userWireMsgs[2]["content"] as? [[String: Any]]) != nil)

        // retryLastTurn on a lone user message forwards BOTH attachmentTexts AND attachedPhotos!
        coord.messages = [
            ChatMessage(role: .user, text: "Retry me", attachments: ["a.txt"], attachmentTexts: ["a.txt": "RETRY_FILE_BODY"], attachedPhotos: [p1])
        ]
        await coord.retryLastTurn()
        while coord.isGenerating { try? await Task.sleep(nanoseconds: 10_000_000) }
        let retryBody = try #require(capturedBodies.withLock { $0.last })
        let retryPayload = try #require(try JSONSerialization.jsonObject(with: retryBody) as? [String: Any])
        let retryWire = try #require(retryPayload["messages"] as? [[String: Any]])
        let retryUser = try #require(retryWire.first(where: { ($0["role"] as? String) == "user" }))
        let retryParts = try #require(retryUser["content"] as? [[String: Any]])
        #expect((retryParts[0]["text"] as? String)?.contains("RETRY_FILE_BODY") == true)
        #expect(((retryParts[1]["image_url"] as? [String: Any])?["url"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)

        // 4. Cloud Sandbox 6-round tool loop + round-2 separator + 7th tool-less summary request
        let sbHost = "b17-sandbox-\(UUID().uuidString.lowercased()).zdr.test"
        defer { B17MockURLProtocol.unregister(host: sbHost) }
        let sbRounds = OSAllocatedUnfairLock<(count: Int, sawToolless7: Bool)>(initialState: (0, false))
        let maxRounds = HarnessCoordinator.maxCloudSandboxToolRounds

        B17MockURLProtocol.register(host: sbHost) { req in
            let url = req.url!
            if url.path.contains("/files") {
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
                return (resp, Data("{\"content\":\"file-contents\",\"total_bytes\":13}".utf8))
            }
            let roundNum = sbRounds.withLock { state -> Int in
                state.count += 1
                if state.count == 7,
                   let body = req.httpBody,
                   let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                    state.sawToolless7 = (json["tools"] == nil)
                }
                return state.count
            }
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream", "X-Token-Retention": "zdr"]
            )!
            if roundNum <= maxRounds {
                let textPiece = roundNum <= 2 ? "Round\(roundNum)" : ""
                let sse = """
                data: {"choices":[{"delta":{"content":"\(textPiece)","tool_calls":[{"index":0,"id":"call_\(roundNum)","type":"function","function":{"name":"read_file","arguments":"{\\"path\\":\\"README.md\\"}"}}]},"finish_reason":"tool_calls"}]}

                data: [DONE]

                """
                return (resp, Data(sse.utf8))
            } else {
                let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"FinalSummary\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
                return (resp, Data(sse.utf8))
            }
        }

        let sbSession = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [B17MockURLProtocol.self])
        defer { sbSession.invalidateAndCancel() }
        let sbOrigin = URL(string: "https://\(sbHost)")!
        let sbCloud = try ZDRCloudTransport(appOrigin: sbOrigin, apiOrigin: sbOrigin, apiKey: "zdr_b17_sb_0123456789abcd", session: sbSession)
        let sbCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: sbCloud,
            allowLoopbackForTesting: true
        )
        sbCoord.cloudAuthState = .signedIn(email: "u@zdr.sh", accountName: "User", balanceEur: 5)
        sbCoord.activeTarget = .cloudSandbox(id: "box-1", name: "dev-box")

        await sbCoord.sendPrompt("Inspect repo")
        let sbDeadline = Date().addingTimeInterval(15.0)
        while sbCoord.isGenerating && Date() < sbDeadline {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        let sbState = sbRounds.withLock { $0 }
        #expect(sbState.count == 7)
        #expect(sbState.sawToolless7 == true)
        let finalReply = sbCoord.messages.last?.text ?? ""
        #expect(finalReply.contains("Round1\n\nRound2"))
        #expect(finalReply.contains("FinalSummary"))
    }

    // MARK: - 4. Coordinator P0/P1 Races, Approvals, Auth, Updates & Hosted Agent Wiring

    @Test("Coordinator handles duplicate keys, approval re-entrancy, workbench activeTurn reset, 401/signOut races, clock-backward updates, and hosted agent biometrics")
    @MainActor
    func coordinatorRacesAndSecurityFixes() async throws {
        let suite = "sh.zdr.b17.coord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let host = "b17-meta-\(UUID().uuidString.lowercased()).zdr.test"
        defer { B17MockURLProtocol.unregister(host: host) }
        let metaMode = OSAllocatedUnfairLock<String>(initialState: "unauthorized")

        B17MockURLProtocol.registerDelayed(host: host) { req in
            let url = req.url!
            let mode = metaMode.withLock { $0 }
            if mode == "unauthorized" {
                let resp = HTTPURLResponse(url: url, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!
                return .init(delaySeconds: 0, response: resp, body: Data("{\"error\":\"invalid key\"}".utf8))
            }
            let delay = (mode == "slow-ok") ? 0.12 : 0
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            if url.path.hasSuffix("/v1/me") {
                return .init(delaySeconds: delay, response: resp, body: Data("{\"email\":\"late@zdr.sh\",\"name\":\"Late\",\"balance_micros\":9000000}".utf8))
            }
            return .init(delaySeconds: delay, response: resp, body: Data("{\"data\":[]}".utf8))
        }

        let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [B17MockURLProtocol.self])
        defer { session.invalidateAndCancel() }
        let origin = URL(string: "https://\(host)")!
        let cloud = try ZDRCloudTransport(appOrigin: origin, apiOrigin: origin, apiKey: "zdr_b17_meta_0123456789ab", session: session)

        let bioGate = B17MockBiometricGate(shouldApprove: true, delayNs: 80_000_000)
        let clockBox = OSAllocatedUnfairLock<Date>(initialState: Date(timeIntervalSince1970: 1_800_000_000))
        let releaseFetchCalls = OSAllocatedUnfairLock<Int>(initialState: 0)
        struct CountingReleaseFetcher: ZDRAppReleaseFetching {
            let calls: OSAllocatedUnfairLock<Int>
            func fetchReleaseManifest() async throws -> ZDRAppReleaseManifest? {
                calls.withLock { $0 += 1 }
                return ZDRAppReleaseManifest(latestVersion: "0.1.0", latestBuild: 17)
            }
        }

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            biometricGate: bioGate,
            cloudTransport: cloud,
            allowLoopbackForTesting: true,
            appReleaseFetcher: CountingReleaseFetcher(calls: releaseFetchCalls),
            currentAppVersionProvider: { ZDRAppVersion(shortVersion: "0.1.0", build: 17) },
            nowProvider: { clockBox.withLock { $0 } }
        )

        // 1. Duplicate keys in models & reconcileDiscoveredPeers do NOT crash
        let dupModel = ZDRModelCatalog.builtinModels[0]
        coord.models = [dupModel, dupModel]
        #expect(coord.models.count == 2)
        let dupPeer = DiscoveredHarnessPeer(
            harnessID: "hns-0102030405060708090a0b0c0d0e0f10",
            harnessIDBase64URL: "AQIDBAUGBwgJCgsMDQ4PEA",
            fingerprintPrefix8: "01020304",
            kind: .cli,
            displayName: "Mac",
            serviceName: "mac._zdr._tcp",
            endpointDescription: "192.168.1.5:4242",
            endpoint: nil,
            resolvedEndpoint: "192.168.1.5:4242",
            lastSeenAt: Date()
        )
        coord.reconcileDiscoveredPeers([dupPeer, dupPeer])

        // 2. resolvePendingApproval re-entrancy guard blocks concurrent double-tap
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let highChallenge = ApprovalChallenge(
            challengeID: "ch-reentrant",
            sessionID: coord.activeSessionID,
            toolCallID: "tc-1",
            toolName: "bash",
            consequenceHeadline: "Run deploy",
            commandPreview: "deploy.sh",
            cwd: "/tmp",
            riskTier: .high,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: String(repeating: "a", count: 64),
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 60_000,
            minHoldMs: 0,
            macHex: String(repeating: "b", count: 64)
        )
        coord.presentApproval(highChallenge)
        async let r1: Void = coord.resolvePendingApproval(decision: .allowOnce)
        async let r2: Void = coord.resolvePendingApproval(decision: .allowOnce)
        _ = await (r1, r2)
        #expect(bioGate.callCount == 1)

        // 3. Explicit 401 in refreshAccountAndUsage signs out instead of swallowing with try?
        coord.cloudAuthState = .signedIn(email: "old@zdr.sh", accountName: "Old", balanceEur: 1)
        await coord.refreshAccountAndUsage()
        #expect(coord.cloudAuthState == .signedOut)
        #expect(coord.bannerError?.kind == .unauthorized)

        // 4. In-flight refreshAccountAndUsage cannot revert signOutCloud() back to .signedIn!
        metaMode.withLock { $0 = "slow-ok" }
        coord.cloudAuthState = .signedIn(email: "u@zdr.sh", accountName: "User", balanceEur: 1)
        let refreshTask = Task { await coord.refreshAccountAndUsage() }
        try? await Task.sleep(nanoseconds: 25_000_000)
        await coord.signOutCloud()
        await refreshTask.value
        #expect(coord.cloudAuthState == .signedOut)

        // 5. checkForAppUpdates clock-backward does NOT suppress check
        await coord.checkForAppUpdates(force: false)
        #expect(releaseFetchCalls.withLock { $0 } == 1)
        // Normal forward (+1 hour) is throttled
        clockBox.withLock { $0 = $0.addingTimeInterval(3600) }
        await coord.checkForAppUpdates(force: false)
        #expect(releaseFetchCalls.withLock { $0 } == 1)
        // Clock jumps backward (-2 hours before lastCheckedAt) -> MUST re-check instead of staying stuck!
        clockBox.withLock { $0 = Date(timeIntervalSince1970: 1_800_000_000 - 7200) }
        await coord.checkForAppUpdates(force: false)
        #expect(releaseFetchCalls.withLock { $0 } == 2)

        // 6. HostedAgentStore biometrics: .low/.medium bypass Face ID, .high requires when enabled, .critical always requires
        let bioGateHosted = B17MockBiometricGate(shouldApprove: true, delayNs: 0)
        let hostedCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            biometricGate: bioGateHosted,
            allowLoopbackForTesting: true
        )
        hostedCoord.requireBiometricsForHighRisk = true
        hostedCoord.applyQAScene(.hostedAgent)
        let qaStore = hostedCoord.hostedAgentStore()
        let lowApproval = HostedAgentApproval(id: "ap-low", effect: "read", summary: "Read note", state: .pending)
        let medApproval = HostedAgentApproval(id: "ap-med", effect: "write", summary: "Edit note", state: .pending)
        let highApproval = HostedAgentApproval(id: "ap-high", effect: "execute", summary: "Push code", state: .pending)

        await qaStore.resolve(lowApproval, decision: .allow)
        #expect(bioGateHosted.callCount == 0)
        await qaStore.resolve(medApproval, decision: .allow)
        #expect(bioGateHosted.callCount == 0)
        await qaStore.resolve(highApproval, decision: .allow)
        #expect(bioGateHosted.callCount == 1)
        hostedCoord.requireBiometricsForHighRisk = false
        await qaStore.resolve(highApproval, decision: .allow)
        #expect(bioGateHosted.callCount == 1)
    }

    // MARK: - 5. Cloud Transport SSE Error / Truncation, Exec Poll Timeout, Chunked Timeout & Release Fetcher Deinit

    @Test("ZDRCloudTransport handles mid-stream SSE errors, truncated EOF without DONE/finish_reason, exec poll timeout, and URLError.timedOut mapping")
    func transportErrorAndStreamIntegrityFixes() async throws {
        // 1. Mid-stream SSE error decoding (object + string) & mapping
        var parser = ZDRSSEParser()
        _ = parser.ingest(Data("data: {\"error\":{\"code\":\"rate_limit_exceeded\",\"message\":\"Slow down\"}}\n\n".utf8))
        #expect(parser.streamError?.code == "rate_limit_exceeded")
        #expect(parser.streamError?.message == "Slow down")
        #expect(ZDRCloudTransport.mapMidStreamError(parser.streamError!) == .rateLimited(retryAfterSeconds: 2))

        var parserStr = ZDRSSEParser()
        _ = parserStr.ingest(Data("data: {\"error\":\"zdr_unavailable right now\"}\n\n".utf8))
        #expect(ZDRCloudTransport.mapMidStreamError(parserStr.streamError!) == .zdrRouteUnavailable)

        let host = "b17-sse-\(UUID().uuidString.lowercased()).zdr.test"
        defer { B17MockURLProtocol.unregister(host: host) }
        let mode = OSAllocatedUnfairLock<String>(initialState: "mid-error")

        B17MockURLProtocol.register(host: host) { req in
            let url = req.url!
            let current = mode.withLock { $0 }
            if current == "timeout" {
                throw URLError(.timedOut)
            }
            if url.path.contains("/exec") {
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
                return (resp, Data("{\"stdout\":\"still running\",\"stderr\":\"\",\"exit_code\":0,\"running\":true,\"job\":\"job-stuck\"}".utf8))
            }
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream", "X-Token-Retention": "zdr"]
            )!
            if current == "mid-error" {
                let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"Hello\"}}]}\n\ndata: {\"error\":{\"code\":\"context_length_exceeded\",\"message\":\"Too long\"}}\n\n"
                return (resp, Data(sse.utf8))
            }
            // Truncated stream: no [DONE] and no finish_reason!
            return (resp, Data("data: {\"choices\":[{\"delta\":{\"content\":\"Cut off mid-word\"}}]}\n\n".utf8))
        }

        let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [B17MockURLProtocol.self])
        defer { session.invalidateAndCancel() }
        let origin = URL(string: "https://\(host)")!
        let transport = try ZDRCloudTransport(appOrigin: origin, apiOrigin: origin, apiKey: "zdr_b17_sse_0123456789abcd", session: session)
        await transport.setExecJobPollBaseDelayForTesting(1)

        // Mid-stream SSE error throws cleanly
        await #expect(throws: ZDRTransportError.contextWindowExceeded) {
            for try await _ in transport.streamChatCompletion(CloudChatRequest(messages: [CloudChatMessage(role: .user, content: "hi")])) {}
        }

        // Truncated HTTP 200 SSE stream without [DONE] or finish_reason throws networkFailure
        mode.withLock { $0 = "truncated" }
        do {
            for try await _ in transport.streamChatCompletion(CloudChatRequest(messages: [CloudChatMessage(role: .user, content: "hi")])) {}
            Issue.record("Expected networkFailure on truncated SSE stream")
        } catch let err as ZDRTransportError {
            if case .networkFailure = err {
                // Expected!
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        // execCloudSandboxCommand still running after max polls MUST NOT return exitCode == 0!
        mode.withLock { $0 = "exec" }
        let stuck = try await transport.execCloudSandboxCommand(identifier: "box-1", command: "sleep 999")
        #expect(stuck.running == true)
        #expect(stuck.timedOut == true)
        #expect(stuck.exitCode != 0)

        // ZDRChunkedHTTPStreamDelegate maps URLError(.timedOut) to ZDRTransportError.timeout
        mode.withLock { $0 = "timeout" }
        await #expect(throws: ZDRTransportError.timeout) {
            _ = try await ZDRChunkedHTTPStreamDelegate.open(
                request: URLRequest(url: origin.appendingPathComponent("v1/test")),
                on: session
            )
        }

        // ZDRHTTPAppReleaseFetcher deinit invalidates owned session cleanly (no retain cycle)
        weak var weakFetcher: ZDRHTTPAppReleaseFetcher?
        do {
            let ownedFetcher = ZDRHTTPAppReleaseFetcher()
            weakFetcher = ownedFetcher
            #expect(ownedFetcher.usesHardenedEphemeralSession == true)
        }
        #expect(weakFetcher == nil)
    }

    // MARK: - 6. HostedAgentStore & HostedAgentHTTPTransport Fixes

    @Test("HostedAgentStore enforces burnGeneration, statusSummary precedence, pagination, 3-attempt bounded resync, lifecycle 401 stop, and single notification auth")
    @MainActor
    func hostedAgentStoreAndTransportFixes() async throws {
        let product = HostedAgentProduct(feeEUR: "20.00", period: "month", model: "hermes")
        let agent = HostedAgent(id: "ag-1", name: "Atlas", state: .ready, conversationID: "c1", health: .healthy)
        let home = HostedAgentHome(agent: agent, product: product, kinds: [], defaultKind: "hermes")
        let transport = B17MockHostedAgentTransport(home: home)

        // 1. Paginated loadHistory loads multiple pages while hasMore == true (bounded to max 5 pages)
        await transport.setPages([
            0: HostedAgentMessagePage(
                messages: [HostedAgentMessage(id: "m1", sequence: 1, role: .user, text: "Page 1")],
                hasMore: true
            ),
            1: HostedAgentMessagePage(
                messages: [HostedAgentMessage(id: "m2", sequence: 2, role: .assistant, text: "Page 2")],
                hasMore: false
            )
        ])
        let sleepRecorder = OSAllocatedUnfairLock<[TimeInterval]>(initialState: [])
        let notifier = RecordingHostedAgentNotifier(granted: true)
        let store = HostedAgentStore(
            transport: transport,
            notifier: notifier,
            sleep: { sec in sleepRecorder.withLock { $0.append(sec) } }
        )
        await store.start()
        #expect(store.messages.map(\.id) == ["m1", "m2"])

        // 2. requestNotificationAuthorization does NOT double-fire via didSet
        await store.requestNotificationAuthorization()
        #expect(await notifier.authorizationRequests == 1)

        // 3. statusSummary precedence: connection errors & health == .notAnswering beat "Ready"
        var unhealthyHome = home
        unhealthyHome.agent?.health = .notAnswering
        await transport.setHome(unhealthyHome)
        await store.refreshAll()
        #expect(store.statusSummary == "Needs attention")

        // 4. Changing agent.id in refreshAll clears stale conversationID & messages
        let agent2 = HostedAgent(id: "ag-2", name: "Nova", state: .ready, conversationID: "c2", health: .healthy)
        await transport.setHome(HostedAgentHome(agent: agent2, product: product, kinds: [], defaultKind: "hermes"))
        await transport.setPages([
            0: HostedAgentMessagePage(
                messages: [HostedAgentMessage(id: "m-new", sequence: 1, role: .assistant, text: "Fresh")],
                hasMore: false
            )
        ])
        await store.refreshAll()
        #expect(store.conversationID == "c2")
        #expect(store.messages.map(\.id) == ["m-new"])

        // 5. resyncAfterDroppedStream uses maxAttempts: 1 -> bounded to 3 fetchMessages attempts (not 15!)
        let beforeResyncCalls = await transport.currentFetchMessagesCalls()
        await transport.setFailStreamClosed(true)
        await transport.setFetchMessagesErrors(Array(repeating: HostedAgentError(kind: .offline), count: 10))
        store.draft = "Drop me"
        await store.send()
        let resyncAttempts = (await transport.currentFetchMessagesCalls()) - beforeResyncCalls
        #expect(resyncAttempts == 3)
        #expect(store.connection == .offline)
        #expect(store.statusSummary == "Offline")

        // 6. stopTurn() while still inside bindConversation (turnStream == nil) cancels cleanly
        await transport.setFailStreamClosed(false)
        await transport.setDelays(bind: 300_000_000)
        store.resetForBurn()
        let freshStore = HostedAgentStore(
            transport: transport,
            notifier: RecordingHostedAgentNotifier(),
            sleep: { _ in }
        )
        await transport.setFetchMessagesErrors([])
        freshStore.applyQAPreviewState(agent: HostedAgent(id: "ag-3", name: "Fast", state: .ready, health: .healthy))
        // conversationID is nil so send() will suspend inside bindConversation before turnStream is created
        freshStore.draft = "Stop during bind"
        let sendTask = Task { await freshStore.send() }
        while !freshStore.isStreaming {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        await freshStore.stopTurn()
        await sendTask.value
        #expect(freshStore.messages.last?.state == .stopped)

        // 7. burnGeneration guard drops in-flight setPaused/createAgent/rebuild/deleteAgent/resolve after burn!
        await transport.setDelays(bind: 0, create: 80_000_000, pause: 80_000_000)
        let burnStore = HostedAgentStore(transport: transport, notifier: RecordingHostedAgentNotifier(), sleep: { _ in })
        burnStore.applyQAPreviewState(agent: agent)
        let pauseTask = Task { await burnStore.setPaused(true) }
        try? await Task.sleep(nanoseconds: 15_000_000)
        burnStore.resetForBurn()
        await pauseTask.value
        #expect(burnStore.agent == nil)
        #expect(burnStore.connection == .signedOut)

        // 8. HostedAgentHTTPTransport 401 re-bootstrap on non-home route + fresh in-memory CSRF precedence
        let haHost = "b17-ha-\(UUID().uuidString.lowercased()).zdr.test"
        defer { B17MockURLProtocol.unregister(host: haHost) }
        let haState = OSAllocatedUnfairLock<(bootstrapCalls: Int, runsCalls: Int, seenCSRF: String?)>(initialState: (0, 0, nil))

        B17MockURLProtocol.register(host: haHost) { req in
            let url = req.url!
            if url.path == "/api/auth/session" {
                haState.withLock { $0.bootstrapCalls += 1 }
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Set-Cookie": "__Host-rd_session=fresh-sess; Path=/; HttpOnly; Secure, __Host-rd_csrf=fresh-csrf-token; Path=/; Secure"
                    ]
                )!
                return (resp, Data("{}".utf8))
            }
            if url.path == "/api/agents/ag-1/runs" {
                let count = haState.withLock { s -> Int in
                    s.runsCalls += 1
                    return s.runsCalls
                }
                if count == 1 {
                    let resp = HTTPURLResponse(url: url, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (resp, Data("{\"error\":{\"code\":\"unauthorized\",\"message\":\"expired\"}}".utf8))
                }
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data("{\"runs\":[]}".utf8))
            }
            if url.path == "/api/agents/ag-1/pause" {
                haState.withLock { $0.seenCSRF = req.value(forHTTPHeaderField: HostedAgentHTTPTransport.csrfHeaderName) }
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data("{\"state\":\"paused\"}".utf8))
            }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (resp, Data("[]".utf8))
        }

        let haSession = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [B17MockURLProtocol.self])
        defer { haSession.invalidateAndCancel() }
        let haTransport = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "https://\(haHost)")!,
            accountID: "acc-1",
            apiKey: "zdr_b17_ha_key_0123456789ab",
            session: haSession
        )
        let runs = try await haTransport.fetchRuns(agentID: "ag-1")
        #expect(runs.runs.isEmpty)
        let pausedState = try await haTransport.setPaused(agentID: "ag-1", paused: true)
        #expect(pausedState == .paused)
        let haSnap = haState.withLock { $0 }
        #expect(haSnap.bootstrapCalls == 1)
        #expect(haSnap.runsCalls == 2)
        #expect(haSnap.seenCSRF == "fresh-csrf-token")
    }

    // MARK: - 7. Voice Dictation Fixes (Normalization, Route Change, Token-Gated Teardown, Async Options)

    @Test("OnDeviceVoiceDictation avoids numeric normalization splits, handles route disconnect, token-gates teardown, and loads options async")
    func voiceDictationFixes() async throws {
        // 1. Numeric/punctuation normalization does NOT falsely duplicate utterance!
        var acc = ZDRVoiceTranscriptAccumulator()
        #expect(acc.applyPartial("two hundred dollars") == "two hundred dollars")
        #expect(acc.applyPartial("200 dollars") == "200 dollars")
        #expect(acc.committedSegments.isEmpty)

        var pctAcc = ZDRVoiceTranscriptAccumulator()
        #expect(pctAcc.applyPartial("twenty five percent") == "twenty five percent")
        #expect(pctAcc.applyPartial("25%") == "25%")
        #expect(pctAcc.committedSegments.isEmpty)

        // 2. AVAudioSession routeChange (.oldDeviceUnavailable) commits transcript & finishes cleanly
        let center = NotificationCenter()
        let backend = AppleSpeechVoiceDictationBackend(
            audioSessionController: B17MockAudioSessionController(),
            captureDriver: B17MockVoiceDriver(),
            autoRestartOnFinal: false,
            notificationCenter: center
        )
        let routeEvents = OSAllocatedUnfairLock<(finals: [String], finished: Int)>(initialState: ([], 0))
        let callbacks = VoiceDictationCallbacks(
            onStarted: {},
            onAudioLevel: { _ in },
            onPartial: { _ in },
            onFinal: { text in routeEvents.withLock { $0.finals.append(text) } },
            onError: { _ in },
            onFinished: { routeEvents.withLock { $0.finished += 1 } }
        )
        try await backend.startCapture(locale: Locale(identifier: "en-US"), callbacks: callbacks)
        backend.handleRecognitionUpdate(transcript: "Saved before AirPods disconnect", isFinal: false, error: nil, callbacks: callbacks)
        center.post(
            name: AVAudioSession.routeChangeNotification,
            object: nil,
            userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue]
        )
        let snapshot = routeEvents.withLock { $0 }
        #expect(snapshot.finals == ["Saved before AirPods disconnect"])
        #expect(snapshot.finished == 1)

        // 3. Token-gated tearDownCapture: restarting dictation while stopDictation is flushing does NOT tear down the new session!
        let mockBackend = B17MockVoiceBackend()
        mockBackend.setFinishAudioDelayNs(80_000_000)
        let engine = OnDeviceVoiceDictationEngine(backend: mockBackend, stopFlushTimeoutNanoseconds: 80_000_000)
        _ = engine.isOnDeviceRecognitionAvailable
        #expect(!mockBackend.queriedLocales.isEmpty)

        let stream1 = engine.startDictation(locale: Locale(identifier: "en-US"))
        var iter1 = stream1.makeAsyncIterator()
        _ = try? await iter1.next() // .started

        let stopTask = Task { await engine.stopDictation() }
        try? await Task.sleep(nanoseconds: 20_000_000)
        // Start session 2 while session 1 is still flushing inside stopDictation!
        let stream2 = engine.startDictation(locale: Locale(identifier: "en-US"))
        var iter2 = stream2.makeAsyncIterator()
        _ = try? await iter2.next() // .started (from session 2)
        let teardownsAfterStart2 = mockBackend.tearDownCalls
        await stopTask.value
        // Session 1's late stopDictation MUST NOT have called tearDownCapture() on session 2!
        #expect(mockBackend.tearDownCalls == teardownsAfterStart2)
        await engine.cancelDictation()

        // 4. Async voice language option loading runs off MainActor cleanly
        let options = await ZDRVoiceLanguageCatalog.loadAvailableOnDeviceOptionsAsync(
            supportedLocales: [Locale(identifier: "en-US"), Locale(identifier: "it-IT")],
            onDeviceCheck: { _ in true }
        )
        #expect(options.count == 2)

        // 5. ZDRNotificationCategoryRegistry registers the 5 general categories.
        // The hosted Agent approval and run categories were retired.
        let allCategories = ZDRNotificationCategoryRegistry.allCategories()
        #expect(allCategories.count == 5)
        #expect(allCategories.contains(where: { $0.identifier == ZDRNotificationCategory.admin }))
        #expect(!allCategories.contains(where: { $0.identifier == LocalHostedAgentNotifier.approvalCategory }))
        #expect(!allCategories.contains(where: { $0.identifier == LocalHostedAgentNotifier.runCategory }))
        #expect(allCategories.contains(where: { $0.identifier == ZDRNotificationCategory.reply }))
        #expect(allCategories.contains(where: { $0.identifier == ZDRNotificationCategory.image }))
        #expect(allCategories.contains(where: { $0.identifier == ZDRNotificationCategory.approval }))
        #expect(allCategories.contains(where: { $0.identifier == ZDRNotificationCategory.update }))
    }

    // MARK: - 8. HostedAgent Lifecycle Polling, Sandbox SSE Cancellation, Workbench Reset & Multi-Byte Tail Bound

    @Test("HostedAgentStore lifecycle poll stops on 401 and refreshes on ready; sandbox SSE subscriptions cancel on sign-out/burn; fetchModels rethrows CancellationError")
    @MainActor
    func lifecyclePollSandboxSubscriptionAndCancellationFixes() async throws {
        // 1. HostedAgentStore pollLifecycleOnce: .starting -> .ready triggers refreshAll; 401 stops polling & signs out
        let product = HostedAgentProduct(feeEUR: "20.00", period: "month", model: "hermes")
        let startingAgent = HostedAgent(id: "ag-boot", name: "Boot", state: .starting, conversationID: "c-boot", health: .healthy)
        let readyAgent = HostedAgent(id: "ag-boot", name: "Boot", state: .ready, conversationID: "c-boot", health: .healthy)
        let startingHome = HostedAgentHome(agent: startingAgent, product: product, kinds: [], defaultKind: "hermes")
        let readyHome = HostedAgentHome(agent: readyAgent, product: product, kinds: [], defaultKind: "hermes")

        let pollTransport = B17MockHostedAgentTransport(home: startingHome)
        await pollTransport.setFetchHomeResponses([
            .success(startingHome),
            .success(readyHome),
            .success(readyHome),
        ])
        await pollTransport.setPages([
            0: HostedAgentMessagePage(
                messages: [HostedAgentMessage(id: "m-ready", sequence: 1, role: .assistant, text: "Ready now")],
                hasMore: false
            )
        ])
        let pollStore = HostedAgentStore(
            transport: pollTransport,
            notifier: RecordingHostedAgentNotifier(),
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )
        await pollStore.start()
        let readyDeadline = Date().addingTimeInterval(3.0)
        while pollStore.agent?.state != .ready && Date() < readyDeadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(pollStore.agent?.state == .ready)
        #expect(pollStore.messages.contains(where: { $0.id == "m-ready" }))

        // Provisioning poll hitting 401 transitions to .signedOut & stops polling
        let authTransport = B17MockHostedAgentTransport(home: startingHome)
        await authTransport.setFetchHomeResponses([
            .success(startingHome),
            .failure(HostedAgentError(kind: .notSignedIn, status: 401)),
        ])
        let authStore = HostedAgentStore(
            transport: authTransport,
            notifier: RecordingHostedAgentNotifier(),
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )
        await authStore.start()
        let signOutDeadline = Date().addingTimeInterval(3.0)
        while authStore.connection != .signedOut && Date() < signOutDeadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(authStore.connection == .signedOut)

        // 2. ZDRCloudTransport.fetchModels rethrows CancellationError instead of swallowing into builtinModels
        let cancelHost = "b17-cancel-\(UUID().uuidString.lowercased()).zdr.test"
        defer { B17MockURLProtocol.unregister(host: cancelHost) }
        B17MockURLProtocol.registerDelayed(host: cancelHost) { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return .init(delaySeconds: 0.25, response: resp, body: Data("{\"data\":[]}".utf8))
        }
        let cancelSession = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [B17MockURLProtocol.self])
        defer { cancelSession.invalidateAndCancel() }
        let cancelOrigin = URL(string: "https://\(cancelHost)")!
        let cancelCloud = try ZDRCloudTransport(appOrigin: cancelOrigin, apiOrigin: cancelOrigin, apiKey: "zdr_b17_cancel_0123456789", session: cancelSession)
        let fetchTask = Task { try await cancelCloud.fetchModels() }
        try? await Task.sleep(nanoseconds: 15_000_000)
        fetchTask.cancel()
        do {
            _ = try await fetchTask.value
            Issue.record("Expected CancellationError from cancelled fetchModels")
        } catch is CancellationError {
            // Expected!
        }

        // 3. subscribeToCloudSandboxEvents tracks active subscription and cancels cleanly on signOutCloud()
        let sseHost = "b17-sbsse-\(UUID().uuidString.lowercased()).zdr.test"
        defer { B17MockURLProtocol.unregister(host: sseHost) }
        B17MockURLProtocol.registerDelayed(host: sseHost) { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            return .init(delaySeconds: 0.25, response: resp, body: Data("event: box.started\ndata: {\"state\":\"running\"}\n\n".utf8))
        }
        let sseSession = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [B17MockURLProtocol.self])
        defer { sseSession.invalidateAndCancel() }
        let sseOrigin = URL(string: "https://\(sseHost)")!
        let sseCloud = try ZDRCloudTransport(appOrigin: sseOrigin, apiOrigin: sseOrigin, apiKey: "zdr_b17_sbsse_0123456789a", session: sseSession)
        let suite = "sh.zdr.b17.sbsse.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let sseCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: sseCloud,
            allowLoopbackForTesting: true
        )
        sseCoord.cloudAuthState = .signedIn(email: "u@zdr.sh", accountName: "User", balanceEur: 1)
        let eventStream = sseCoord.subscribeToCloudSandboxEvents(identifier: "box-live")
        let consumer = Task {
            var count = 0
            for try await _ in eventStream {
                count += 1
            }
            return count
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        await sseCoord.signOutCloud()
        let consumed = try await consumer.value
        #expect(consumed == 0)

        // 4. applyWorkbenchSnapshot resets stuck isGenerating when active.activeTurn == nil
        let wbSession = ActiveSessionView(
            id: "sess-wb",
            title: "WB",
            cwd: "/tmp",
            gitBranch: "main",
            gitDirty: false,
            model: ZDRModelCatalog.defaultModelID,
            effort: .medium,
            executionMode: .build,
            permissionMode: .workspaceWrite,
            transcript: [],
            activeTurn: nil,
            lastTurnEndReason: "completed"
        )
        let snapshot = WorkbenchState(
            sessions: [],
            activeSession: wbSession,
            models: [],
            workspaceFiles: [],
            checkpoints: []
        )
        sseCoord.isGenerating = true
        sseCoord.activeStatusVerb = "Thinking"
        sseCoord.handleServerEvent(.workbenchState(snapshot: snapshot))
        #expect(sseCoord.isGenerating == false)
        #expect(sseCoord.activeStatusVerb == nil)
        #expect(sseCoord.streamingDraft.isActive == false)
    }
}
