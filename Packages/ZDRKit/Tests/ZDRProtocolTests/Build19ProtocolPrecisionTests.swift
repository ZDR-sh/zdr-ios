import Foundation
import os
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRCrypto
@testable import ZDRProtocol

private final class B19PKeychain: KeychainStorage, @unchecked Sendable {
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

private struct B19PThrowingIdentityKeychain: KeychainStorage {
    func save(_ data: Data, service: String, account: String) throws {
        throw URLError(.cannotWriteToFile)
    }
    func load(service: String, account: String) throws -> Data? {
        throw URLError(.cannotOpenFile)
    }
    func delete(service: String, account: String) throws {}
    func listAccounts(service: String) throws -> [String] { [] }
    func deleteAll(service: String) throws {}
}

private struct B19PNilReleaseFetcher: ZDRAppReleaseFetching {
    func fetchReleaseManifest() async throws -> ZDRAppReleaseManifest? { nil }
}

private struct B19PFailingConnector: RemoteWebSocketConnector {
    let error: Error
    func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink {
        throw error
    }
}

private struct B19PNonURLError: Error {}

private final class B19PURLProtocol: URLProtocol, @unchecked Sendable {
    enum Mode: Sendable {
        case single(HTTPURLResponse, Data)
        case chunked(HTTPURLResponse, [Data])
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
        cfg.protocolClasses = [B19PURLProtocol.self]
        cfg.httpAdditionalHeaders = ["X-B19P-Mock": handlerID]
        return URLSession(configuration: cfg, delegate: ZDRRedirectBlockingDelegate(), delegateQueue: nil)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-B19P-Mock") != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-B19P-Mock") ?? ""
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
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class B19PDelayedStreamProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-B19P-Hang") != nil
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let resp = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": "text/event-stream",
                "X-Zero-Data-Retention": "true",
                "X-Token-Retention": "zero"
            ]
        )!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n".utf8))
    }
    override func stopLoading() {}
}

private final class B19PBufferedVoiceBackend: VoiceDictationBackend, @unchecked Sendable {
    let shouldThrowCancellation = OSAllocatedUnfairLock(initialState: false)
    let localesToEmit = OSAllocatedUnfairLock(initialState: [String]())

    func isOnDeviceAvailable(locale: Locale) -> Bool { true }
    func requestSpeechAuthorization() async -> Bool { true }
    func requestMicrophoneAuthorization() async -> Bool { true }

    func startCapture(locale: Locale, callbacks: VoiceDictationCallbacks) async throws {
        if shouldThrowCancellation.withLock({ $0 }) {
            throw CancellationError()
        }
        callbacks.onStarted()
        let locs = localesToEmit.withLock { $0 }
        for id in locs {
            callbacks.onDetectedLocale(Locale(identifier: id))
        }
        callbacks.onPartial("live text")
    }

    func finishAudioInput() async {}
    func tearDownCapture() async {}
}

@Suite("Build 19 Precision Protocol Coverage")
struct Build19ProtocolPrecisionTests {

    @MainActor
    @Test("HarnessCoordinator sandbox switching, streaming buffer flush, device login expiry, signOut sheets & history truncation")
    func coordinatorPrecisionBranches() async throws {
        let mockID = "b19p-coord-\(UUID().uuidString)"
        let reqCount = OSAllocatedUnfairLock(initialState: 0)
        B19PURLProtocol.register(id: mockID) { req in
            let url = req.url!
            let path = url.path
            let headers = ["Content-Type": "application/json"]

            if path.hasSuffix("/api/cli/device") {
                let json = """
                {"device_code":"dc-1","user_code":"EFGH-5678","verification_uri":"http://127.0.0.1:18891/app/device","verification_uri_complete":"http://127.0.0.1:18891/app/device?code=EFGH-5678","expires_in":120,"interval":1}
                """
                return .single(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!, Data(json.utf8))
            }
            if path.contains("/api/cli/device/poll") {
                return .single(HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: headers)!, Data("{\"error\":\"server_error\"}".utf8))
            }
            if path.contains("/v1/auth/me") || path.contains("/api/auth/me") || path.contains("/api/account") || path.contains("/v1/models") {
                return .single(HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: headers)!, Data("{\"error\":\"unauthorized\"}".utf8))
            }
            if path.hasSuffix("/exec/stream") {
                return .single(HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: headers)!, Data("{}".utf8))
            }
            if path.hasSuffix("/exec") {
                return .single(HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: headers)!, Data("{\"error\":\"boom\"}".utf8))
            }
            if path.contains("/tools/browse") {
                return .single(HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: headers)!, Data("{\"error\":\"browse_fail\"}".utf8))
            }
            if path.hasSuffix("/start") {
                return .single(HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: headers)!, Data("{\"error\":\"start_fail\"}".utf8))
            }
            if path.contains("/v1/boxes/") && req.httpMethod == "DELETE" {
                return .single(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!, Data("{}".utf8))
            }
            if path.hasSuffix("/v1/chat/completions") {
                let n = reqCount.withLock { v -> Int in v += 1; return v }
                let zdrHeaders = [
                    "Content-Type": "text/event-stream",
                    "X-Zero-Data-Retention": "true",
                    "X-Token-Retention": "zero"
                ]
                if n == 1 {
                    let toolCalls: [[String: Any]] = [
                        ["index": 0, "id": "tc-e1", "type": "function", "function": ["name": "run_command", "arguments": "{\"command\":\"fail\"}"]],
                        ["index": 1, "id": "tc-e2", "type": "function", "function": ["name": "web_browse", "arguments": "{\"url\":\"https://zdr.sh\"}"]]
                    ]
                    let obj: [String: Any] = ["choices": [["delta": ["content": "", "tool_calls": toolCalls]]]]
                    let payload = String(data: try JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!
                    return .chunked(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: zdrHeaders)!, [Data("data: \(payload)\n\ndata: [DONE]\n\n".utf8)])
                }
                // Deliberately omit trailing newline after [DONE] to test ZDRSSEParser.flush()
                return .chunked(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: zdrHeaders)!, [Data("data: {\"choices\":[{\"delta\":{\"content\":\"done\"}}]}\n\ndata: [DONE]".utf8)])
            }
            return .single(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!, Data("{}".utf8))
        }
        defer { B19PURLProtocol.unregister(id: mockID) }

        let session = B19PURLProtocol.makeSession(handlerID: mockID)
        let transport = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:18891")!,
            apiOrigin: URL(string: "http://127.0.0.1:18891")!,
            apiKey: "zdr_test_key_1234567890abcdef",
            session: session,
            allowLoopbackForTesting: true
        )
        let suiteName = "sh.zdr.b19p.coord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let voiceBackend = B19PBufferedVoiceBackend()
        let voiceEngine = OnDeviceVoiceDictationEngine(backend: voiceBackend)

        let coord = HarnessCoordinator(
            keychain: B19PKeychain(),
            userDefaults: defaults,
            cloudTransport: transport,
            allowLoopbackForTesting: true,
            voiceDictationEngine: voiceEngine,
            appReleaseFetcher: B19PNilReleaseFetcher()
        )
        coord.cloudAuthState = .signedIn(email: "dev@zdr.sh", accountName: "Dev", balanceEur: 12)

        // 1. computePreviewSnippet with no space before triple backtick fence
        let fenceMsg = ChatMessage(role: .assistant, text: "Check```swift\nlet x = 1\n```done")
        #expect(ConversationSession.computePreviewSnippet(from: [fenceMsg]).contains("Check"))

        // 2. selectTarget(.cloudSandbox) restores existing sandbox session
        let sbSession = ConversationSession(
            id: "sb-sess-1",
            title: "Sandbox chat",
            targetIsHarness: false,
            harnessID: "sb-restore",
            modelID: coord.selectedModelID,
            messages: [ChatMessage(role: .user, text: "saved sandbox prompt")]
        )
        coord.sessions.append(sbSession)
        coord.cloudSandboxes = [CloudSandboxSummary(id: "sb-restore", name: "sb-restore", state: "running", size: "small", image: "ubuntu")]
        await coord.selectTarget(.cloudSandbox(id: "sb-restore", name: "sb-restore"))
        #expect(coord.activeSessionID == "sb-sess-1")
        #expect(coord.messages.count == 1)

        // 3. Sandbox tool failures: /exec 500 + web_browse 500
        coord.executionMode = .build
        coord.permissionMode = .workspaceWrite
        await coord.sendPrompt("run failing tools")
        #expect(coord.messages.last?.role == .assistant)

        // 4. performCloudSandboxLifecycle failure restores previous sandbox
        await coord.performCloudSandboxLifecycle(name: "sb-restore", action: .start)

        // 5. deleteCloudSandbox while active switches back to .zdrCloud
        try await coord.deleteCloudSandbox(identifier: "sb-restore")
        #expect(coord.activeTarget == .zdrCloud)

        // 6. sendPrompt with oversized attachments exercises buildCloudHistoryMessages truncation + budget break + [DONE] flush
        let bigA = String(repeating: "A", count: 40_000)
        let bigB = String(repeating: "B", count: 40_000)
        let bigC = String(repeating: "C", count: 40_000)
        await coord.sendPrompt(
            "Check files",
            attachments: ["a.txt", "b.txt", "c.txt"],
            attachmentContents: ["a.txt": bigA, "b.txt": bigB, "c.txt": bigC]
        )
        #expect(coord.messages.contains(where: { $0.role == .assistant }))

        // 7. Voice dictation emitting 9 detected locales (exercises truncation > 8 & persistence) + beginEditingMessage stops dictation
        voiceBackend.localesToEmit.withLock {
            $0 = ["en-US", "it-IT", "fr-FR", "de-DE", "es-ES", "pt-BR", "ja-JP", "ko-KR", "nl-NL"]
        }
        coord.toggleVoiceDictation()
        try? await Task.sleep(nanoseconds: 60_000_000)
        let editUserMsg = ChatMessage(role: .user, text: "Edit me")
        coord.messages = [editUserMsg, ChatMessage(role: .assistant, text: "Reply")]
        coord.isGenerating = false
        coord.beginEditingMessage(id: editUserMsg.id)
        #expect(coord.isEditingMessage)
        coord.cancelEditingMessage()

        // 8. Voice dictation CancellationError cleanup
        for _ in 0..<20 where coord.isDictating || coord.isDictationPaused {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        voiceBackend.shouldThrowCancellation.withLock { $0 = true }
        coord.toggleVoiceDictation()
        for _ in 0..<30 where coord.isDictating {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        #expect(!coord.isDictating)

        // 9. applyWorkbenchSnapshot pairedHarness approval present + cleared, notice empty title, and expired approval resolution
        let harness = PairedHarnessStatus(
            id: "h-pair-1",
            displayName: "Mac",
            isOnline: true,
            connectionLabel: "Relay",
            hasPendingApproval: true
        )
        coord.pairedHarnesses = [harness]
        coord.activeTarget = .pairedHarness(id: "h-pair-1")
        let expiredChallenge = ApprovalChallenge(
            challengeID: "ch-exp",
            sessionID: "rs-1",
            toolCallID: "tc-1",
            toolName: "run_command",
            consequenceHeadline: "Run",
            commandPreview: "ls",
            cwd: "/tmp",
            riskTier: .low,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: String(repeating: "0", count: 64),
            issuedAtMs: 0,
            expiresAtMs: 1,
            minHoldMs: 0,
            macHex: String(repeating: "0", count: 64)
        )
        let activeWithApproval = ActiveSessionView(
            id: "rs-1",
            title: "Remote",
            cwd: "/tmp",
            gitBranch: "main",
            gitDirty: false,
            model: "gpt-5",
            effort: .medium,
            executionMode: .build,
            permissionMode: .workspaceWrite,
            usage: SessionUsageSummary(),
            transcript: [.notice(title: "", text: "Just info", tsMs: 1, severity: nil)],
            diffs: [],
            traceSpans: [],
            activePlan: nil,
            activeGoal: nil,
            todos: [],
            swarm: nil,
            pendingApproval: expiredChallenge,
            activeTurn: nil,
            lastEventSeq: 1,
            lastTurnEndReason: nil
        )
        coord.handleServerEvent(.workbenchState(snapshot: WorkbenchState(sessions: [], activeSession: activeWithApproval, models: [])))
        #expect(coord.pendingApproval?.challengeID == "ch-exp")
        #expect(coord.messages.contains(where: { $0.noticeTitle == "Notice" }))
        await coord.resolvePendingApproval(decision: .allowOnce)
        #expect(coord.approvalState == .expired)

        let activeNoApproval = ActiveSessionView(
            id: "rs-1",
            title: "Remote",
            cwd: "/tmp",
            gitBranch: "main",
            gitDirty: false,
            model: "gpt-5",
            effort: .medium,
            executionMode: .build,
            permissionMode: .workspaceWrite,
            usage: SessionUsageSummary(),
            transcript: [],
            diffs: [],
            traceSpans: [],
            activePlan: nil,
            activeGoal: nil,
            todos: [],
            swarm: nil,
            pendingApproval: nil,
            activeTurn: nil,
            lastEventSeq: 2,
            lastTurnEndReason: nil
        )
        coord.approvalState = .pending
        coord.handleServerEvent(.workbenchState(snapshot: WorkbenchState(sessions: [], activeSession: activeNoApproval, models: [])))
        #expect(coord.pendingApproval == nil)

        // 10. openRemoteSession closes sessionDrawer & deleteRemoteSession resets active
        let remoteSummary = SessionSummaryView(
            id: "rs-1",
            title: "Remote",
            cwd: "/tmp",
            model: "gpt-5",
            effort: .medium,
            executionMode: .build,
            permissionMode: .workspaceWrite,
            messageCount: 0,
            totalTokens: 0,
            costEur: 0,
            savedEur: 0,
            hasPendingApproval: false,
            activeInMemory: true,
            createdAtMs: 1,
            isPinned: false
        )
        coord.activeSheet = .sessionDrawer
        await coord.openRemoteSession(remoteSummary)
        #expect(coord.activeSheet == nil)
        coord.activeHarnessSessionID = "rs-1"
        coord.remoteSessions = [remoteSummary]
        await coord.deleteRemoteSession(id: "rs-1")
        #expect(coord.activeHarnessSessionID == nil)

        // 11. Device login non-transient poll failure + signInWithAPIKey failure + signOutCloud sheets
        _ = try await coord.startCloudDeviceLogin()
        try? await Task.sleep(nanoseconds: 120_000_000)

        await #expect(throws: Error.self) {
            try await coord.signInWithAPIKey("zdr_bad_key_1234567890abcdef")
        }
        coord.activeSheet = .cloudSandboxDetail(boxID: "b1")
        await coord.signOutCloud()
        #expect(coord.activeSheet == nil)
        coord.activeSheet = .createCloudSandbox
        await coord.signOutCloud()
        #expect(coord.activeSheet == nil)

        // 12. checkForAppUpdates nil manifest fail-open & refreshAccountAndUsage signed-out fallback
        await coord.checkForAppUpdates(force: true)
        coord.cloudAuthState = .signedOut
        await coord.refreshAccountAndUsage()

        // 13. regenerateAssistantMessage & retryLastTurn while isGenerating == true
        coord.activeTarget = .zdrCloud
        coord.cloudAuthState = .signedIn(email: "dev@zdr.sh", accountName: "Dev", balanceEur: 12)
        coord.messages = [ChatMessage(role: .user, text: "Hi"), ChatMessage(role: .assistant, text: "Hello")]
        coord.isGenerating = true
        await coord.regenerateAssistantMessage(id: coord.messages[1].id)
        coord.isGenerating = true
        await coord.retryLastTurn()

        // 14. Streaming chat cancellation mid-flight
        let hangCfg = URLSessionConfiguration.ephemeral
        hangCfg.protocolClasses = [B19PDelayedStreamProtocol.self]
        hangCfg.httpAdditionalHeaders = ["X-B19P-Hang": "1"]
        let hangSession = URLSession(configuration: hangCfg)
        let hangTransport = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:18892")!,
            apiOrigin: URL(string: "http://127.0.0.1:18892")!,
            apiKey: "zdr_test_key_1234567890abcdef",
            session: hangSession,
            allowLoopbackForTesting: true
        )
        let hangCoord = HarnessCoordinator(
            keychain: B19PKeychain(),
            userDefaults: defaults,
            cloudTransport: hangTransport,
            allowLoopbackForTesting: true
        )
        hangCoord.cloudAuthState = .signedIn(email: "dev@zdr.sh", accountName: "Dev", balanceEur: 10)
        let sendTask = Task { await hangCoord.sendPrompt("Stream and cancel") }
        try? await Task.sleep(nanoseconds: 80_000_000)
        hangCoord.cancelActiveGeneration()
        await sendTask.value
        #expect(!hangCoord.isGenerating)
    }

    @Test("ZDRCloudTransport SSE parsers, binary file read, screenshot content-length, chat retry & RemotePQC / HostedAgent / LiveActivityViews edge cases")
    func transportAndViewPrecisionBranches() async throws {
        // 1. ZDRSSEParser oversized ingest+flush + SSEErrorDTO non-string/int code
        var sse = ZDRSSEParser(maxLineBytes: 4096)
        _ = sse.ingest(Data(("data: " + String(repeating: "x", count: 5000)).utf8))
        let flushed = sse.flush()
        #expect(flushed.chunks.isEmpty && sse.droppedOversizedLineCount >= 1)

        var errParser = ZDRSSEParser()
        _ = errParser.ingest(Data("data: {\"error\":{\"code\":true,\"message\":\"weird\"}}\n\n".utf8))

        // 2. ZDRSandboxExecSSEParser & ZDRSandboxEventsSSEParser chunk split across newline
        var execParser = ZDRSandboxExecSSEParser()
        _ = execParser.ingest(Data("event: stdout\ndata: {\"da".utf8))
        let execEvs = execParser.ingest(Data("ta\":\"hi\"}\n\n".utf8))
        #expect(!execEvs.isEmpty)

        var evParser = ZDRSandboxEventsSSEParser()
        _ = evParser.ingest(Data("data: {\"id\":\"e1\",\"at\":\"2026-01-01T00:00:00Z\",\"ty".utf8))
        let boxEvs = evParser.ingest(Data("pe\":\"state\"}\n\n".utf8))
        #expect(!boxEvs.isEmpty)

        // 3. ZDRCloudTransport binary file read, screenshot with Content-Length, non-transport error retry
        let mockID = "b19p-ct-\(UUID().uuidString)"
        B19PURLProtocol.register(id: mockID) { req in
            let url = req.url!
            if url.path.hasSuffix("/files") {
                let rawBinary = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0xFF, 0xFE])
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/octet-stream"])!
                return .single(resp, rawBinary)
            }
            if url.path.hasSuffix("/screenshot") {
                let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
                    "Content-Type": "image/png",
                    "Content-Length": "\(png.count)"
                ])!
                return .single(resp, png)
            }
            if url.path.hasSuffix("/v1/chat/completions") {
                throw B19PNonURLError()
            }
            return .single(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { B19PURLProtocol.unregister(id: mockID) }

        let session = B19PURLProtocol.makeSession(handlerID: mockID)
        let transport = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:18893")!,
            apiOrigin: URL(string: "http://127.0.0.1:18893")!,
            apiKey: "zdr_test_key_1234567890abcdef",
            session: session,
            allowLoopbackForTesting: true
        )
        let binRead = try await transport.readCloudSandboxFileResult(identifier: "b1", path: "/workspace/bin.dat")
        #expect(binRead.isBinary)
        let shot = try await transport.fetchCloudSandboxScreenshot(identifier: "b1")
        #expect(shot.count == 8)
        let stream = transport.streamChatCompletion(
            CloudChatRequest(model: "gpt-5", messages: [CloudChatMessage(role: .user, content: "hi")])
        )
        var caughtChatErr = false
        do {
            for try await _ in stream {}
        } catch {
            caughtChatErr = true
        }
        #expect(caughtChatErr)

        // 4. URLSessionRemoteWebSocketConnector TLS 1.3 pool create + pool hit
        let wsConn = URLSessionRemoteWebSocketConnector()
        let tlsCand = RemoteCarrierCandidate(
            mode: .remoteBlindRelay(harnessID: "h1", roomID: "r1"),
            url: URL(string: "wss://127.0.0.1:1/ws")!,
            requiresTLS13: true,
            connectBudgetSeconds: 0.1
        )
        _ = try? await wsConn.connect(to: tlsCand)
        _ = try? await wsConn.connect(to: tlsCand)

        // 5. RemotePQCHarnessTransport identity load failure & non-transport connector error
        let paired = PairedHarnessRecord(
            harnessIDRaw: Data(repeating: 0x11, count: 16),
            displayName: "Fail Mac",
            harnessSigPK: Data(repeating: 0x22, count: 32),
            harnessStaticKemPK: Data(repeating: 0x33, count: 32),
            pairPSK: Data(repeating: 0x44, count: 32),
            lanHint: "ws://127.0.0.1:1/ws",
            relayAccountBound: false,
            pairedAtMs: 1
        )
        let throwingIDStore = DeviceIdentityStore(keychain: B19PThrowingIdentityKeychain())
        let idFailTransport = RemotePQCHarnessTransport(
            pairedHarness: paired,
            identityStore: throwingIDStore,
            connector: B19PFailingConnector(error: B19PNonURLError()),
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        await #expect(throws: ZDRTransportError.handshakeFailed) {
            try await idFailTransport.connect()
        }

        let okIDStore = DeviceIdentityStore(keychain: B19PKeychain())
        let connFailTransport = RemotePQCHarnessTransport(
            pairedHarness: paired,
            identityStore: okIDStore,
            connector: B19PFailingConnector(error: B19PNonURLError()),
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        await #expect(throws: ZDRTransportError.self) {
            try await connFailTransport.connect()
        }

        // 6. HostedAgentHTTPTransport readAccountIDs URLError & non-URLError + bootstrapSession retry URLError
        let haID = "b19p-ha-\(UUID().uuidString)"
        let haStep = OSAllocatedUnfairLock(initialState: 0)
        B19PURLProtocol.register(id: haID) { req in
            let url = req.url!
            let n = haStep.withLock { c -> Int in c += 1; return c }
            if url.path.hasSuffix("/api/accounts") {
                if n == 1 { throw URLError(.timedOut) }
                throw B19PNonURLError()
            }
            if url.path.hasSuffix("/api/auth/session") {
                if n == 3 {
                    return .single(HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: ["Set-Cookie": "__Host-rd_csrf=c1; Path=/"])!, Data())
                }
                if n == 4 { throw URLError(.networkConnectionLost) }
                if n == 5 {
                    return .single(HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: ["Set-Cookie": "__Host-rd_csrf=c2; Path=/"])!, Data())
                }
                throw B19PNonURLError()
            }
            return .single(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
        }
        defer { B19PURLProtocol.unregister(id: haID) }

        let haSession = B19PURLProtocol.makeSession(handlerID: haID)
        let haTransport = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "http://127.0.0.1:18894")!,
            accountID: "",
            apiKey: "zdr_test_key_1234567890abcdef",
            session: haSession,
            allowLoopbackForTesting: true
        )
        await #expect(throws: HostedAgentError.self) { _ = try await haTransport.fetchAccountIDs() }
        await #expect(throws: HostedAgentError.self) { _ = try await haTransport.fetchAccountIDs() }
        await #expect(throws: HostedAgentError.self) { try await haTransport.bootstrapSession(force: true) }
        await #expect(throws: HostedAgentError.self) { try await haTransport.bootstrapSession(force: true) }

        // 7. ZDRLiveActivityLockScreenBanner with .completed & .failed
        await MainActor.run {
            let doneState = ZDRAgentActivityAttributes.ContentState(
                phase: .completed,
                targetLabel: "ZDR Cloud",
                statusVerb: "Done",
                startedAt: Date(),
                route: .session
            )
            let banner = ZDRLiveActivityLockScreenBanner(state: doneState)
            #if canImport(UIKit)
            let host = UIHostingController(rootView: banner)
            host.view.frame = CGRect(x: 0, y: 0, width: 360, height: 120)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            #endif
        }
    }
}
