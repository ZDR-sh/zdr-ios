import CryptoKit
import Foundation
import os
import Testing
import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Build 13 Isolated Mock Infrastructure

private final class Build13URLProtocol: URLProtocol, @unchecked Sendable {
    enum ResponseMode: Sendable {
        case single(HTTPURLResponse, Data)
        case chunked(HTTPURLResponse, [Data])
        case delayed(HTTPURLResponse, Data, TimeInterval)
    }

    typealias Handler = @Sendable (URLRequest) throws -> ResponseMode

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]

    static func register(id: String, handler: @escaping Handler) {
        lock.lock()
        handlers[id] = handler
        lock.unlock()
    }

    static func unregister(id: String) {
        lock.lock()
        handlers.removeValue(forKey: id)
        lock.unlock()
    }

    static func makeSession(handlerID: String) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [Build13URLProtocol.self]
        cfg.httpAdditionalHeaders = ["X-Build13-Mock-ID": handlerID]
        return URLSession(configuration: cfg, delegate: ZDRRedirectBlockingDelegate(), delegateQueue: nil)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handlerID = request.value(forHTTPHeaderField: "X-Build13-Mock-ID") ?? ""
        Self.lock.lock()
        let handler = Self.handlers[handlerID]
        Self.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            switch try handler(request) {
            case .single(let response, let data):
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if !data.isEmpty {
                    client?.urlProtocol(self, didLoad: data)
                }
                client?.urlProtocolDidFinishLoading(self)
            case .chunked(let response, let chunks):
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                for chunk in chunks where !chunk.isEmpty {
                    client?.urlProtocol(self, didLoad: chunk)
                }
                client?.urlProtocolDidFinishLoading(self)
            case .delayed(let response, let data, let delay):
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self else { return }
                    self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    if !data.isEmpty {
                        self.client?.urlProtocol(self, didLoad: data)
                    }
                    self.client?.urlProtocolDidFinishLoading(self)
                }
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func readBody(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    let cap = 4096
    let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
    defer { buf.deallocate() }
    while stream.hasBytesAvailable {
        let n = stream.read(buf, maxLength: cap)
        if n <= 0 { break }
        data.append(buf, count: n)
    }
    return data
}

private func httpResp(
    _ url: URL,
    status: Int = 200,
    headers: [String: String]? = ["Content-Type": "application/json"]
) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
}

private final class B13Counter: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<Int>(initialState: 0)
    @discardableResult
    func inc() -> Int { lock.withLock { $0 += 1; return $0 } }
    var value: Int { lock.withLock { $0 } }
}

private final class B13Box<T: Sendable>: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<T>
    init(_ initial: T) { self.lock = OSAllocatedUnfairLock(initialState: initial) }
    var value: T { lock.withLock { $0 } }
    func set(_ newValue: T) { lock.withLock { $0 = newValue } }
}

private final class CountingKeychainStorage: KeychainStorage, @unchecked Sendable {
    private let inner = InMemoryKeychainStorage()
    private let loadCounter = B13Counter()

    var loadCount: Int { loadCounter.value }

    func save(_ data: Data, service: String, account: String) throws {
        try inner.save(data, service: service, account: account)
    }

    func load(service: String, account: String) throws -> Data? {
        loadCounter.inc()
        return try inner.load(service: service, account: account)
    }

    func delete(service: String, account: String) throws {
        try inner.delete(service: service, account: account)
    }

    func listAccounts(service: String) throws -> [String] {
        try inner.listAccounts(service: service)
    }

    func deleteAll(service: String) throws {
        try inner.deleteAll(service: service)
    }
}

private actor B13MemorySocket: RemoteWebSocketLink {
    private weak var peer: B13MemorySocket?
    private var queue: [RemoteSocketMessage] = []
    private var waiters: [CheckedContinuation<RemoteSocketMessage, Error>] = []
    private var closed = false

    static func makePair() async -> (B13MemorySocket, B13MemorySocket) {
        let a = B13MemorySocket()
        let b = B13MemorySocket()
        await a.link(to: b)
        await b.link(to: a)
        return (a, b)
    }

    private func link(to other: B13MemorySocket) { self.peer = other }

    func send(_ message: RemoteSocketMessage) async throws {
        guard !closed, let peer else { throw ZDRTransportError.notConnected }
        await peer.enqueue(message)
    }

    private func enqueue(_ message: RemoteSocketMessage) {
        guard !closed else { return }
        if !waiters.isEmpty {
            let cont = waiters.removeFirst()
            cont.resume(returning: message)
        } else {
            queue.append(message)
        }
    }

    func receive() async throws -> RemoteSocketMessage {
        if !queue.isEmpty { return queue.removeFirst() }
        if closed { throw ZDRTransportError.notConnected }
        return try await withCheckedThrowingContinuation { cont in
            waiters.append(cont)
        }
    }

    func close() async {
        guard !closed else { return }
        closed = true
        let pending = waiters
        waiters.removeAll()
        for w in pending { w.resume(throwing: ZDRTransportError.notConnected) }
        await peer?.peerClosed()
    }

    private func peerClosed() {
        guard !closed else { return }
        closed = true
        let pending = waiters
        waiters.removeAll()
        for w in pending { w.resume(throwing: ZDRTransportError.notConnected) }
    }
}

private struct B13ClosureConnector: RemoteWebSocketConnector {
    let dial: @Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink
    func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink {
        try await dial(candidate)
    }
}

private actor B13MockHarnessTransport: HarnessTransport {
    nonisolated let mode: HarnessTransportMode = .remoteLAN(harnessID: "hns-mock", endpoint: "127.0.0.1:4195")
    nonisolated let stateStream: AsyncStream<TransportConnectionState>
    nonisolated let eventStream: AsyncThrowingStream<ServerEvent, Error>

    private let stateCont: AsyncStream<TransportConnectionState>.Continuation
    private let eventCont: AsyncThrowingStream<ServerEvent, Error>.Continuation
    private let handler: @Sendable (ClientCommand) async throws -> ServerEvent

    init(handler: @escaping @Sendable (ClientCommand) async throws -> ServerEvent) {
        let (s, sc) = AsyncStream<TransportConnectionState>.makeStream()
        let (e, ec) = AsyncThrowingStream<ServerEvent, Error>.makeStream()
        self.stateStream = s
        self.stateCont = sc
        self.eventStream = e
        self.eventCont = ec
        self.handler = handler
    }

    func connect() async throws {
        stateCont.yield(.connected(serverVersion: "zdr-remote/v1", zdrEnforced: true))
    }

    func disconnect() async {
        stateCont.yield(.disconnected)
        stateCont.finish()
        eventCont.finish()
    }

    func send(_ command: ClientCommand, requestID: String) async throws -> ServerEvent {
        try await handler(command)
    }
}

private func makeFullPublicBoxJSON(
    id: String = "box-uuid-1",
    name: String = "dev-sandbox-eu",
    state: String = "running",
    size: String = "m",
    image: String = "agent",
    desktop: Bool = false,
    keepAwake: Bool = false,
    idleTimeoutS: Int? = 900,
    wakeOnStopped: Bool = true
) -> String {
    let idlePart = idleTimeoutS.map(String.init) ?? "null"
    return """
    {
      "id": "\(id)",
      "name": "\(name)",
      "hostname": "\(name).sandbox.zdr.sh",
      "state": "\(state)",
      "size": "\(size)",
      "vcpus": 2,
      "mem_mib": 4096,
      "disk_gib": 64,
      "disk_bytes": 2147483648,
      "ip": "10.99.0.12",
      "ipv6": "fd00::12",
      "image": "\(image)",
      "forked_from": "box-parent-0",
      "created_at": "2026-12-08T08:00:00Z",
      "updated_at": "2026-12-08T09:15:00Z",
      "last_active_at": "2026-12-08T09:14:00Z",
      "keep_awake": \(keepAwake),
      "idle_timeout_s": \(idlePart),
      "wake_on_stopped": \(wakeOnStopped),
      "booted_from_disk": true,
      "connected": true,
      "desktop": \(desktop),
      "ports": [
        {"port": 3000, "url": "https://3000-\(name).sandbox.zdr.sh", "access": "private"}
      ],
      "project": "zdr-mobile",
      "stop_reason": null,
      "host_status": "online",
      "usage": {"compute_seconds": 3600, "storage_gib": 2.5, "cost_eur": 0.04},
      "zdr": {"data_residency": "eu", "retention_days": 0}
    }
    """
}

private struct B13PairedFixture: Sendable {
    let identityStore: DeviceIdentityStore
    let pairedRecord: PairedHarnessRecord
    let harnessIDRaw: Data
    let hostSigKey: MLDSA65.PrivateKey
    let hostKemKey: XWingKeypair
    let clientPubKey: MLDSA65.PublicKey

    static func make(lanHint: String? = "127.0.0.1:47891", relayBound: Bool = true) async throws -> B13PairedFixture {
        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let deviceIdentity = try await identityStore.loadOrCreateIdentity()
        let hostSigKey = try MLDSA65.PrivateKey()
        let hostKemKey = try XWingKeypair()
        let harnessIDRaw = try zdrRandomBytes(count: 16)
        let pairPSK = try zdrRandomBytes(count: 32)
        let pairedRecord = PairedHarnessRecord(
            harnessIDRaw: harnessIDRaw,
            displayName: "HappyEyeballs Host",
            harnessSigPK: hostSigKey.publicKey.rawRepresentation,
            harnessStaticKemPK: hostKemKey.publicKeyRaw,
            pairPSK: pairPSK,
            lanHint: lanHint,
            relayAccountBound: relayBound,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        let clientPubKey = try MLDSA65.PublicKey(rawRepresentation: deviceIdentity.publicKeyRaw)
        return B13PairedFixture(
            identityStore: identityStore,
            pairedRecord: pairedRecord,
            harnessIDRaw: harnessIDRaw,
            hostSigKey: hostSigKey,
            hostKemKey: hostKemKey,
            clientPubKey: clientPubKey
        )
    }

    func runServerHandshake(on serverLink: B13MemorySocket) async throws -> XWingSession {
        let msg = try await serverLink.receive()
        guard case .text(let jsonStr) = msg else {
            throw ZDRTransportError.protocolViolation
        }
        let clientHello = try JSONDecoder().decode(ClientHelloMessage.self, from: Data(jsonStr.utf8))
        var (serverHello, pendingSession) = try XWingServerHandshake.accept(
            clientHello: clientHello,
            harnessIDRaw: harnessIDRaw,
            harnessSigKey: hostSigKey,
            harnessStaticKemKey: hostKemKey,
            pairedDeviceSigPK: clientPubKey,
            pairPSK: pairedRecord.pairPSK
        )
        let helloBytes = try JSONEncoder().encode(serverHello)
        try await serverLink.send(.text(String(decoding: helloBytes, as: UTF8.self)))

        guard case .binary(let finData) = try await serverLink.receive() else {
            throw ZDRTransportError.protocolViolation
        }
        var serverSession = try pendingSession.verifyClientFinished(finData)
        let readyEnv = RemoteEventEnvelope(
            replyTo: nil,
            event: .ready(serverVersion: "0.2.0", pqcSuite: "XWingMLKEM768X25519", zdrEnforced: true)
        )
        let readyFrame = try serverSession.seal(frameType: .serverEvent, plaintext: try JSONEncoder().encode(readyEnv))
        try await serverLink.send(.binary(readyFrame))
        return serverSession
    }
}

// MARK: - Build 13 Comprehensive Suite

@Suite("Build 13: Cloud Sandboxes, Chunked Streaming & Performance")
struct Build13CloudSandboxAndPerfTests {

    // MARK: 1. Wire Types, DTOs, Validators & Performance Helpers

    @Test("CloudBetaStatus, CloudSandboxSize, CloudSandboxSummary, requests, stats, events, and validators cover all Build 13 contracts")
    func cloudSandboxModelsAndValidators() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        // 1. CloudBetaStatus backwards-compat & matrix
        let legacyEnabled = try decoder.decode(CloudBetaStatus.self, from: Data(#"{"enabled":true}"#.utf8))
        #expect(legacyEnabled.isSandboxesAvailable == true)
        #expect(legacyEnabled.member == true)

        let legacyMicrovm = try decoder.decode(CloudBetaStatus.self, from: Data(#"{"microvm":true}"#.utf8))
        #expect(legacyMicrovm.isSandboxesAvailable == true)

        let fullMember = try decoder.decode(
            CloudBetaStatus.self,
            from: Data(#"{"member":true,"product":true,"tier":"pro","enabled":true,"beta_only":true}"#.utf8)
        )
        #expect(fullMember.isSandboxesAvailable == true)
        #expect(fullMember.tier == "pro")
        let reencodedBeta = try encoder.encode(fullMember)
        let roundTrippedBeta = try decoder.decode(CloudBetaStatus.self, from: reencodedBeta)
        #expect(roundTrippedBeta == fullMember)

        // Wave 124: Cloud sandboxes are GA (`product && enabled`), so beta-membership gating no longer blocks access.
        let nonMemberBetaOnly = try decoder.decode(
            CloudBetaStatus.self,
            from: Data(#"{"member":false,"product":true,"enabled":true,"beta_only":true}"#.utf8)
        )
        #expect(nonMemberBetaOnly.isSandboxesAvailable == true)

        let publicGA = try decoder.decode(
            CloudBetaStatus.self,
            from: Data(#"{"member":false,"product":true,"enabled":true,"beta_only":false}"#.utf8)
        )
        #expect(publicGA.isSandboxesAvailable == true)

        let disabledProduct = CloudBetaStatus(enabled: true, member: true, product: false, betaOnly: false)
        #expect(disabledProduct.isSandboxesAvailable == false)

        // 2. CloudSandboxSize (matches real /v1/boxes size specs from gateway)
        #expect(CloudSandboxSize.defaultSize == .s)
        #expect(CloudSandboxSize.micro.vcpus == 1 && CloudSandboxSize.micro.memMiB == 2048 && CloudSandboxSize.micro.memGiB == 2 && CloudSandboxSize.micro.diskGiB == 64)
        #expect(CloudSandboxSize.micro.supportsDesktop == false)
        #expect(CloudSandboxSize.micro.largerSizes == [.s, .m, .l])
        #expect(CloudSandboxSize.s.vcpus == 2 && CloudSandboxSize.s.memGiB == 4 && CloudSandboxSize.s.diskGiB == 64 && CloudSandboxSize.s.supportsDesktop == true)
        #expect(CloudSandboxSize.s.largerSizes == [.m, .l])
        #expect(CloudSandboxSize.m.vcpus == 4 && CloudSandboxSize.m.memGiB == 8 && CloudSandboxSize.m.diskGiB == 64)
        #expect(CloudSandboxSize.m.largerSizes == [.l])
        #expect(CloudSandboxSize.l.vcpus == 8 && CloudSandboxSize.l.memGiB == 16 && CloudSandboxSize.l.diskGiB == 64)
        #expect(CloudSandboxSize.l.largerSizes.isEmpty)
        for sz in CloudSandboxSize.allCases {
            #expect(sz.id == sz.rawValue)
            #expect(sz.hourlyRateEur > 0)
            #expect(sz.hourlyRateLabel.contains("/hr"))
            #expect(!sz.displayName.isEmpty)
            #expect(sz.specLabel.contains("vCPU"))
        }

        // 3. Full CloudSandboxSummary decode + encode + state matrix
        let fullBox = try decoder.decode(CloudSandboxSummary.self, from: Data(makeFullPublicBoxJSON().utf8))
        #expect(fullBox.id == "box-uuid-1")
        #expect(fullBox.name == "dev-sandbox-eu")
        #expect(fullBox.hostname == "dev-sandbox-eu.sandbox.zdr.sh")
        #expect(fullBox.status == "running")
        #expect(fullBox.isRunning == true)
        #expect(fullBox.isSuspended == false)
        #expect(fullBox.isStopped == false)
        #expect(fullBox.isTransitioning == false)
        #expect(fullBox.isFailed == false)
        #expect(fullBox.parsedSize == .m)
        #expect(fullBox.displayStatus == "Running")
        #expect(fullBox.imageDisplayName == "Agent")
        #expect(fullBox.sizeSpecLabel == "2 vCPU · 4 GB")
        #expect(fullBox.detailSpecLine == "Agent · 2 vCPU · 4 GB · 64 GB")
        #expect(fullBox.preferredLifecycleAction == .suspend)
        #expect(fullBox.ports.count == 1)
        #expect(fullBox.ports[0].id == 3000)
        #expect(fullBox.ports[0].access == .private)
        #expect(fullBox.ports[0].access.displayName == "Private")
        #expect(CloudSandboxPort.Access.public.displayName == "Public")
        #expect(fullBox.usage?.computeSeconds == 3600)
        #expect(fullBox.zdr?.dataResidency == "eu" && fullBox.zdr?.retentionDays == 0)

        let encodedBox = try encoder.encode(fullBox)
        let decodedBox = try decoder.decode(CloudSandboxSummary.self, from: encodedBox)
        #expect(decodedBox.id == fullBox.id && decodedBox.ports == fullBox.ports)

        let stateChecks: [(String, String, CloudSandboxLifecycleAction?, Bool, Bool, Bool, Bool, Bool)] = [
            ("creating", "Creating", nil, false, false, false, true, false),
            ("starting", "Starting", nil, false, false, false, true, false),
            ("running", "Running", .suspend, true, false, false, false, false),
            ("suspending", "Suspending", nil, false, false, false, true, false),
            ("suspended", "Suspended", .resume, false, true, false, false, false),
            ("resuming", "Resuming", nil, false, false, false, true, false),
            ("stopping", "Stopping", nil, false, false, false, true, false),
            ("stopped", "Stopped", .start, false, false, true, false, false),
            ("snapshotting", "Snapshotting", nil, false, false, false, true, false),
            ("forking", "Forking", nil, false, false, false, true, false),
            ("resizing", "Resizing", nil, false, false, false, true, false),
            ("deleting", "Deleting", nil, false, false, false, true, false),
            ("failed", "Failed", nil, false, false, false, false, true),
            ("custom_state", "Custom_state", nil, false, false, false, false, false)
        ]
        for (raw, label, action, isRun, isSusp, isStop, isTrans, isFail) in stateChecks {
            let box = fullBox.withOptimisticState(raw)
            #expect(box.displayStatus == label)
            #expect(box.preferredLifecycleAction == action)
            #expect(box.isRunning == isRun)
            #expect(box.isSuspended == isSusp)
            #expect(box.isStopped == isStop)
            #expect(box.isTransitioning == isTrans)
            #expect(box.isFailed == isFail)
        }

        // Image display names & fallback spec labels
        let desktopBox = CloudSandboxSummary(id: "d1", name: "desk", state: "running", size: "s", image: "desktop", desktop: true)
        #expect(desktopBox.imageDisplayName == "Desktop")
        #expect(desktopBox.sizeSpecLabel == "2 vCPU · 4 GB")
        #expect(desktopBox.detailSpecLine == "Desktop · 2 vCPU · 4 GB · 64 GB")
        let pythonBox = CloudSandboxSummary(id: "p1", name: "py", state: "running", vcpus: 1, memMiB: 512, image: "python")
        #expect(pythonBox.imageDisplayName == "Python")
        #expect(pythonBox.sizeSpecLabel == "1 vCPU · 0.5 GB")
        let customBox = CloudSandboxSummary(id: "c1", name: "c", state: "running", image: "rust-nightly")
        #expect(customBox.imageDisplayName == "rust-nightly")
        #expect(customBox.sizeSpecLabel.isEmpty)
        let plainBox = CloudSandboxSummary(id: "x1", name: "x", status: "stopped")
        #expect(plainBox.imageDisplayName == "Agent")

        // Lifecycle actions
        #expect(CloudSandboxLifecycleAction.start.displayName == "Start" && CloudSandboxLifecycleAction.start.optimisticState == "starting")
        #expect(CloudSandboxLifecycleAction.stop.displayName == "Stop" && CloudSandboxLifecycleAction.stop.optimisticState == "stopping")
        #expect(CloudSandboxLifecycleAction.suspend.displayName == "Suspend" && CloudSandboxLifecycleAction.suspend.optimisticState == "suspending")
        #expect(CloudSandboxLifecycleAction.resume.displayName == "Resume" && CloudSandboxLifecycleAction.resume.optimisticState == "resuming")

        // 4. Images & Snapshots
        let img = try decoder.decode(
            CloudSandboxImage.self,
            from: Data(#"{"name":"desktop","display_name":"","desktop":true,"is_default":false,"warm_sizes":["m"],"ready_hosts":2}"#.utf8)
        )
        #expect(img.id == "desktop" && img.displayName == "Desktop")
        #expect(img.supportedSizes == [.s, .m, .l])
        #expect(img.isWarm(for: .m) == true && img.isWarm(for: .s) == false)

        let explicitImg = CloudSandboxImage(name: "agent", displayName: "Agent", sizes: ["micro", "m"], warmSizes: ["micro"])
        #expect(explicitImg.supportedSizes == [.micro, .m])
        #expect(CloudSandboxImage(name: "base", displayName: "Base", sizes: []).supportedSizes == CloudSandboxSize.allCases)

        let snapWithAlias = try decoder.decode(
            CloudSandboxSnapshot.self,
            from: Data(#"{"id":"snap-1","name":"raw-1","alias":"clean-node","gallery":false,"size":"l","disk_bytes":1024}"#.utf8)
        )
        #expect(snapWithAlias.displayName == "clean-node" && snapWithAlias.parsedSize == .l)
        let snapFallback = try decoder.decode(CloudSandboxSnapshot.self, from: Data(#"{"name":"only-name"}"#.utf8))
        #expect(snapFallback.id == "only-name" && snapFallback.displayName == "only-name")
        let snapList = try decoder.decode(CloudSandboxSnapshotList.self, from: Data(#"{"snapshots":[{"name":"a"}],"gallery":[{"name":"g","gallery":true}]}"#.utf8))
        #expect(snapList.snapshots.count == 1 && snapList.gallery.count == 1)

        // 5. Create & Patch requests
        let createFromSnap = CloudSandboxCreateRequest(
            name: "forked-box",
            size: .l,
            fromSnapshot: "clean-node",
            image: "agent",
            project: "proj",
            keepAwake: true,
            idleTimeoutSeconds: 600,
            wakeOnStopped: false
        )
        let createSnapObj = try JSONSerialization.jsonObject(with: try encoder.encode(createFromSnap)) as! [String: Any]
        #expect(createSnapObj["from"] as? String == "clean-node")
        #expect(createSnapObj["image"] == nil)
        #expect(createSnapObj["size"] == nil)
        #expect(createSnapObj["keep_awake"] as? Bool == true)

        let createNormal = CloudSandboxCreateRequest(name: "fresh-box", size: .m, image: "agent")
        let createNormObj = try JSONSerialization.jsonObject(with: try encoder.encode(createNormal)) as! [String: Any]
        #expect(createNormObj["image"] as? String == "agent" && createNormObj["size"] as? String == "m")

        let patchUnchanged = CloudSandboxPatchRequest(keepAwake: true, idleTimeout: .unchanged)
        let patchUnchangedJSON = String(decoding: try encoder.encode(patchUnchanged), as: UTF8.self)
        #expect(!patchUnchangedJSON.contains("idle_timeout_s"))
        #expect(try decoder.decode(CloudSandboxPatchRequest.self, from: Data(patchUnchangedJSON.utf8)).idleTimeout == .unchanged)

        let patchClear = CloudSandboxPatchRequest(keepAwake: false, idleTimeout: .clear, wakeOnStopped: true)
        let patchClearData = try encoder.encode(patchClear)
        let patchClearObj = try JSONSerialization.jsonObject(with: patchClearData) as! [String: Any]
        #expect(patchClearObj["idle_timeout_s"] is NSNull)
        #expect(try decoder.decode(CloudSandboxPatchRequest.self, from: patchClearData).idleTimeout == .clear)

        let patchSecs = CloudSandboxPatchRequest(idleTimeout: .seconds(1800))
        let patchSecsData = try encoder.encode(patchSecs)
        #expect(try decoder.decode(CloudSandboxPatchRequest.self, from: patchSecsData).idleTimeout == .seconds(1800))

        // 6. Stats (full + partial fallback), Logs, Egress, LifecycleEvent, FileEntry
        let fullStats = try decoder.decode(
            CloudSandboxStats.self,
            from: Data(#"{"box_id":"b1","state":"running","stats":{"memory_rss_bytes":100,"disk_used_bytes":200,"uptime_s":50},"cgroup":{"memory_current_bytes":300,"pids_current":12},"guest":{"memory_used_bytes":400,"memory_total_bytes":1000,"disk_used_bytes":500,"processes":9,"load_avg_1m":0.42,"uptime_s":99}}"#.utf8)
        )
        #expect(fullStats.effectiveUptimeSeconds == 99)
        #expect(fullStats.effectiveMemoryUsedBytes == 400)
        #expect(fullStats.effectiveMemoryTotalBytes == 1000)
        #expect(fullStats.effectiveDiskUsedBytes == 500)
        #expect(fullStats.effectiveProcessCount == 9)
        #expect(fullStats.effectiveLoadAvg1m == 0.42)

        let partialStats = CloudSandboxStats(
            boxID: "b2",
            stats: .init(memoryRssBytes: 111, diskUsedBytes: 222, uptimeSeconds: 33),
            cgroup: .init(memoryCurrentBytes: 333, pidsCurrent: 7)
        )
        #expect(partialStats.effectiveUptimeSeconds == 33)
        #expect(partialStats.effectiveMemoryUsedBytes == 333)
        #expect(partialStats.effectiveDiskUsedBytes == 222)
        #expect(partialStats.effectiveProcessCount == 7)
        let rssOnlyStats = CloudSandboxStats(boxID: "b3", stats: .init(memoryRssBytes: 55))
        #expect(rssOnlyStats.effectiveMemoryUsedBytes == 55)

        let logs = try decoder.decode(CloudSandboxLogs.self, from: Data(#"{"lines":["boot ok","ready"]}"#.utf8))
        #expect(logs.lines == ["boot ok", "ready"])
        let emptyLogs = try decoder.decode(CloudSandboxLogs.self, from: Data(#"{}"#.utf8))
        #expect(emptyLogs.lines.isEmpty)

        let egress = try decoder.decode(CloudSandboxEgressPolicy.self, from: Data(#"{"mode":"block_all","allow":["api.github.com"],"deny":[]}"#.utf8))
        #expect(egress.mode == .blockAll && egress.mode.displayName == "Allow-list only")
        #expect(CloudSandboxEgressPolicy.Mode.allowAll.displayName == "Allow all outbound")
        let fallbackEgress = try decoder.decode(CloudSandboxEgressPolicy.self, from: Data(#"{"mode":"unknown"}"#.utf8))
        #expect(fallbackEgress.mode == .allowAll)

        let eventStates: [(String, String?)] = [
            ("created", "creating"), ("starting", "starting"), ("started", "running"),
            ("resumed", "running"), ("resized", "running"), ("suspending", "suspending"),
            ("suspended", "suspended"), ("resuming", "resuming"), ("stopping", "stopping"),
            ("stopped", "stopped"), ("snapshotting", "snapshotting"), ("forking", "forking"),
            ("resizing", "resizing"), ("deleting", "deleting"), ("deleted", "deleted"),
            ("failed", "failed"), ("exec", nil)
        ]
        for (evType, expected) in eventStates {
            let ev = CloudSandboxLifecycleEvent(id: "e1", at: "2026-12-08T00:00:00Z", type: evType)
            #expect(ev.inferredBoxState == expected)
        }

        let lsEntries = CloudSandboxFileEntry.parseLsOutput("./\n../\nREADME.md\nsrc/\n.env\nSources/\n", directory: "/workspace/")
        #expect(lsEntries.map(\.name) == ["Sources", "src", ".env", "README.md"])
        #expect(lsEntries[0].isDirectory == true && lsEntries[0].path == "/workspace/Sources" && lsEntries[0].id == "/workspace/Sources")
        #expect(lsEntries[2].isDirectory == false && lsEntries[2].path == "/workspace/.env")
        let rootLs = CloudSandboxFileEntry.parseLsOutput("etc/\n", directory: "/")
        #expect(rootLs.first?.path == "/etc")

        // 7. Validators
        #expect(CloudSandboxValidator.isValidCreateOrRenameName("dev-box-01") == true)
        #expect(CloudSandboxValidator.isValidCreateOrRenameName("a") == true)
        #expect(CloudSandboxValidator.isValidCreateOrRenameName(String(repeating: "a", count: 24)) == true)
        #expect(CloudSandboxValidator.isValidCreateOrRenameName(String(repeating: "a", count: 25)) == false)
        #expect(CloudSandboxValidator.isValidCreateOrRenameName("") == false)
        #expect(CloudSandboxValidator.isValidCreateOrRenameName("-bad") == false)
        #expect(CloudSandboxValidator.isValidCreateOrRenameName("BadUpper") == false)
        #expect(CloudSandboxValidator.isValidCreateOrRenameName("bad_under") == false)

        #expect(CloudSandboxValidator.isValidSnapshotName("v1.2_clean-snap") == true)
        #expect(CloudSandboxValidator.isValidSnapshotName(".") == false)
        #expect(CloudSandboxValidator.isValidSnapshotName("a..b") == false)
        #expect(CloudSandboxValidator.isValidSnapshotName("bad space") == false)
        #expect(CloudSandboxValidator.isValidSnapshotName(String(repeating: "x", count: 49)) == false)

        #expect(CloudSandboxValidator.isValidExposePort(80) == true)
        #expect(CloudSandboxValidator.isValidExposePort(1024) == true)
        #expect(CloudSandboxValidator.isValidExposePort(65535) == true)
        #expect(CloudSandboxValidator.isValidExposePort(49983) == false)
        #expect(CloudSandboxValidator.isValidExposePort(443) == false)
        #expect(CloudSandboxValidator.isValidExposePort(0) == false)
        #expect(CloudSandboxValidator.isValidExposePort(70000) == false)
        #expect(CloudSandboxValidator.isPrivateOnlyPort(5900) == true)
        #expect(CloudSandboxValidator.isPrivateOnlyPort(6080) == true)
        #expect(CloudSandboxValidator.isPrivateOnlyPort(3000) == false)

        #expect(CloudSandboxValidator.resolveSandboxPath("src/main.swift") == "/workspace/src/main.swift")
        #expect(CloudSandboxValidator.resolveSandboxPath("./src//main.swift") == "/workspace/src/main.swift")
        #expect(CloudSandboxValidator.resolveSandboxPath(".") == "/workspace")
        #expect(CloudSandboxValidator.resolveSandboxPath("/etc/hosts") == "/etc/hosts")
        #expect(CloudSandboxValidator.resolveSandboxPath("/", baseDirectory: "/") == "/")
        #expect(CloudSandboxValidator.resolveSandboxPath("a.txt", baseDirectory: "bad-rel") == "/workspace/a.txt")
        #expect(CloudSandboxValidator.resolveSandboxPath("../secret") == nil)
        #expect(CloudSandboxValidator.resolveSandboxPath("foo\0bar") == nil)
        #expect(CloudSandboxValidator.resolveSandboxPath("foo\nbar") == nil)
        #expect(CloudSandboxValidator.resolveSandboxPath("foo\rbar") == nil)
        #expect(CloudSandboxValidator.resolveSandboxPath("   ") == nil)
        #expect(CloudSandboxValidator.resolveSandboxPath(String(repeating: "a", count: 4100)) == nil)
        #expect(CloudSandboxValidator.shellSingleQuote("it's ok") == "'it'\\''s ok'")

        // 8. CloudSandboxExecResult job vs job_id & round-trip
        let jobRes = try decoder.decode(CloudSandboxExecResult.self, from: Data(#"{"running":true,"job":"job-99","timed_out":false,"duration_ms":420,"stdout_truncated":true}"#.utf8))
        #expect(jobRes.running == true && jobRes.jobID == "job-99" && jobRes.durationMs == 420 && jobRes.stdoutTruncated == true)
        let jobRoundTrip = try decoder.decode(CloudSandboxExecResult.self, from: try encoder.encode(jobRes))
        #expect(jobRoundTrip == jobRes)
    }

    @Test("Performance DTO helpers precompute commandPreview, reasoningWordCount, previewSnippet, and O(1) model catalog lookup")
    func performanceDTOHelpersAndCaches() throws {
        // 1. ToolCallItem.commandPreview
        var tool = ToolCallItem(
            id: "tc-1",
            name: "run_command",
            title: "Run command",
            summary: "Running tests",
            argumentsPretty: #"{"command":"swift test --filter ZDRProtocol"}"#
        )
        #expect(tool.commandPreview == "swift test --filter ZDRProtocol")
        tool.argumentsPretty = #"{"cmd":"ls -la"}"#
        #expect(tool.commandPreview == "ls -la")
        tool.argumentsPretty = "not json"
        #expect(tool.commandPreview == nil)

        let writeTool = ToolCallItem(id: "tc-2", name: "write_file", title: "Write", summary: "Write file", argumentsPretty: #"{"path":"a.swift"}"#)
        #expect(writeTool.commandPreview == "a.swift")
        let searchTool = ToolCallItem(id: "tc-3", name: "web_search", title: "Search", summary: "Search web", argumentsPretty: #"{"queries":["swift 6","zdr"]}"#)
        #expect(searchTool.commandPreview == "swift 6, zdr")
        let emptyTool = ToolCallItem(id: "tc-4", name: "noop", title: "Noop", summary: "Noop", argumentsPretty: "{}")
        #expect(emptyTool.commandPreview == nil)

        // 2. ChatMessage.reasoningWordCount
        var msg = ChatMessage(role: .assistant, text: "Done", reasoning: "One   two\nthree\tfour")
        #expect(msg.reasoningWordCount == 4)
        msg.reasoning = "   "
        #expect(msg.reasoningWordCount == 0)
        msg.reasoning = "SingleWord"
        #expect(msg.reasoningWordCount == 1)
        let decodedMsg = try JSONDecoder().decode(ChatMessage.self, from: try JSONEncoder().encode(msg))
        #expect(decodedMsg.reasoningWordCount == 1)

        // 3. ConversationSession.previewSnippet
        var sess = ConversationSession(messages: [
            ChatMessage(role: .notice, text: "Ignored notice"),
            ChatMessage(role: .assistant, text: "### Heading\n**Bold** `code` and ```swift\nlet x = 1\n```   end")
        ])
        #expect(sess.previewSnippet == "Heading Bold code and swift let x = 1 end")

        sess.messages = [ChatMessage(role: .assistant, text: "", generatedImages: [GeneratedImageItem(prompt: "Glass cabin")])]
        #expect(sess.previewSnippet == "Glass cabin")

        sess.messages = [ChatMessage(role: .user, text: "", attachedPhotos: [AttachedPhotoItem(filename: "a.jpg", jpegData: Data([0xFF, 0xD8, 0xFF]))])]
        #expect(sess.previewSnippet == "Photo message")

        sess.messages = []
        #expect(sess.previewSnippet == "")

        let encodedSess = try JSONEncoder().encode(ConversationSession(messages: [ChatMessage(role: .user, text: "## Hello **world**")]))
        let decodedSess = try JSONDecoder().decode(ConversationSession.self, from: encodedSess)
        #expect(decodedSess.previewSnippet == "Hello world")

        // 4. O(1) ZDRModelCatalog lookup & reused JSONValue.prettyPrinted
        let defaultID = ZDRModelCatalog.defaultModelID
        #expect(ZDRModelCatalog.builtinModel(for: defaultID)?.id == defaultID)
        #expect(ZDRModelCatalog.displayName(for: defaultID) == ZDRModelCatalog.builtinModelsByID[defaultID]?.displayName)
        #expect(ZDRModelCatalog.displayName(for: "custom-model", catalogByID: [:]) == "custom-model")
        let pretty = JSONValue.object(["b": .int(2), "a": .string("hi")]).prettyPrinted
        #expect(pretty.contains("\"a\"") && pretty.contains("\"b\""))
    }

    // MARK: 2. Streaming Session, Chunked Delegate, SSE Parsers, Server Errors & Caching

    @Test("Dedicated streamingSession, ZDRChunkedHTTPStreamDelegate, SSE parsers, structured error parser, and TTL caches work cleanly")
    func streamingSessionChunkedDelegateParsersAndCaches() async throws {
        // 1. Dedicated streamingSession configuration & redirect blocking
        let prodTransport = try ZDRCloudTransport(apiKey: "zdr_b13_prod_cfg_key")
        let streamCfg = await prodTransport.streamingSessionConfigurationForTesting
        #expect(streamCfg.timeoutIntervalForRequest == 90)
        #expect(streamCfg.timeoutIntervalForResource == 3600)
        #expect(streamCfg.tlsMinimumSupportedProtocolVersion == .TLSv13)
        #expect(streamCfg.urlCache == nil)
        #expect(streamCfg.httpShouldSetCookies == false)
        #expect(await prodTransport.hasRedirectBlockingDelegateForTesting == true)

        // 2. ZDRChunkedHTTPStreamDelegate: chunked delivery, redirect block, fail-closed response validation, byte ceiling
        let delegateID = "b13-chunked-\(UUID().uuidString)"
        Build13URLProtocol.register(id: delegateID) { req in
            let url = req.url!
            switch url.path {
            case "/ok-chunks":
                return .chunked(httpResp(url, status: 200, headers: ["Content-Type": "text/plain"]), [Data("hel".utf8), Data("lo!".utf8)])
            case "/redirect":
                return .single(httpResp(url, status: 302, headers: ["Location": "https://evil.test/steal"]), Data())
            case "/overflow":
                return .chunked(httpResp(url, status: 200), [Data(repeating: 0x41, count: 60), Data(repeating: 0x42, count: 60)])
            default:
                return .single(httpResp(url, status: 200), Data())
            }
        }
        defer { Build13URLProtocol.unregister(id: delegateID) }
        let chunkSession = Build13URLProtocol.makeSession(handlerID: delegateID)

        let (_, okChunks) = try await ZDRChunkedHTTPStreamDelegate.open(
            request: URLRequest(url: URL(string: "https://api.zdr.sh/ok-chunks")!),
            on: chunkSession,
            maxTotalBytes: 1024
        )
        var assembled = Data()
        for try await chunk in okChunks { assembled.append(chunk) }
        #expect(String(decoding: assembled, as: UTF8.self) == "hello!")

        await #expect(throws: ZDRTransportError.insecureTransportBlocked) {
            _ = try await ZDRChunkedHTTPStreamDelegate.open(
                request: URLRequest(url: URL(string: "https://api.zdr.sh/redirect")!),
                on: chunkSession,
                validateResponse: { http in
                    if (300..<400).contains(http.statusCode) {
                        throw ZDRTransportError.insecureTransportBlocked
                    }
                }
            )
        }

        let (_, overflowChunks) = try await ZDRChunkedHTTPStreamDelegate.open(
            request: URLRequest(url: URL(string: "https://api.zdr.sh/overflow")!),
            on: chunkSession,
            maxTotalBytes: 100
        )
        do {
            for try await _ in overflowChunks {}
            Issue.record("Expected frameTooLarge on chunk overflow")
        } catch let err as ZDRTransportError {
            #expect(err == .frameTooLarge)
        }

        // 3. ZDRSandboxExecSSEParser (SSE + NDJSON + keepalive + oversized drop + flush)
        var execParser = ZDRSandboxExecSSEParser(maxLineBytes: 128)
        let execStream = """
        : keepalive\r
        event: stdout\r
        data: {"data":"line1\\n"}\r
        \r
        event: stderr\r
        data: {"data":"warn\\n"}\r
        \r
        {"stream":"stdout","data":"ndjson-ok\\n"}\n
        data: {"error":"boom"}\n
        event: exit\n
        data: {"exit_code":0,"timed_out":false,"duration_ms":55,"stdout_truncated":false,"stderr_truncated":true}\n
        """
        let execEvents = execParser.ingest(Data(execStream.utf8))
        #expect(execEvents == [
            .stdout("line1\n"),
            .stderr("warn\n"),
            .stdout("ndjson-ok\n"),
            .error("boom"),
            .exit(exitCode: 0, timedOut: false, durationMs: 55, stdoutTruncated: false, stderrTruncated: true)
        ])
        // Oversized line recovery + trailing flush without newline
        _ = execParser.ingest(Data(repeating: 0x41, count: 200))
        let recoveredExec = execParser.ingest(Data("tail\ndata: {\"stream\":\"stdout\",\"data\":\"ok\"}".utf8))
        #expect(recoveredExec.isEmpty)
        let flushedExec = execParser.flush()
        #expect(flushedExec == [.stdout("ok")])

        // 4. ZDRSandboxEventsSSEParser
        var eventsParser = ZDRSandboxEventsSSEParser(maxLineBytes: 160)
        let evStream = ": connected\r\nid: evt-1\r\ndata: {\"id\":\"e1\",\"at\":\"2026-12-08T10:00:00Z\",\"type\":\"resumed\",\"action\":\"resume\"}\r\n\r\nid: evt-2\ndata: {\"id\":\"e2\",\"at\":\"2026-12-08T10:01:00Z\",\"type\":\"suspended\"}"
        let parsed1 = eventsParser.ingest(Data(evStream.utf8))
        let parsed2 = eventsParser.flush()
        #expect(parsed1.count == 1 && parsed1[0].eventID == "evt-1" && parsed1[0].inferredBoxState == "running")
        #expect(parsed2.count == 1 && parsed2[0].eventID == "evt-2" && parsed2[0].inferredBoxState == "suspended")

        // 5. parseServerError across every server code & HTTP status
        let dummyURL = URL(string: "https://api.zdr.sh/v1/boxes")!
        #expect(ZDRCloudTransport.parseServerError(statusCode: 302, data: Data(), headers: httpResp(dummyURL, status: 302)) == .insecureTransportBlocked)
        #expect(ZDRCloudTransport.parseServerError(statusCode: 401, data: Data(), headers: httpResp(dummyURL, status: 401)) == .unauthorized)
        #expect(ZDRCloudTransport.parseServerError(statusCode: 402, data: Data(), headers: httpResp(dummyURL, status: 402)) == .insufficientBalance)
        #expect(ZDRCloudTransport.parseServerError(statusCode: 429, data: Data(), headers: httpResp(dummyURL, status: 429, headers: ["Retry-After": "9"])) == .rateLimited(retryAfterSeconds: 9))
        #expect(ZDRCloudTransport.parseServerError(statusCode: 400, data: Data(#"{"code":"insufficient_balance","error":"No funds"}"#.utf8), headers: httpResp(dummyURL, status: 400)) == .insufficientBalance)

        let codes = ["beta_required", "insufficient_scope", "limit_reached", "capacity_exhausted", "conflict", "invalid_name", "unsupported", "not_found", "length_required", "mystery_code"]
        for code in codes {
            let err = ZDRCloudTransport.parseServerError(
                statusCode: 409,
                data: Data("{\"code\":\"\(code)\",\"error\":\"\(code)\"}".utf8),
                headers: httpResp(dummyURL, status: 409)
            )
            if case .commandRejected(let parsedCode, let msg) = err {
                #expect(parsedCode == code)
                #expect(!msg.isEmpty && msg != code)
            } else {
                Issue.record("Expected commandRejected for \(code), got \(err)")
            }
        }
        let serverMsg500 = ZDRCloudTransport.parseServerError(statusCode: 500, data: Data(), headers: httpResp(dummyURL, status: 500))
        #expect(serverMsg500 == .serverError(statusCode: 500))

        // 6. TTL caches + in-flight dedup for fetchModels() and listCloudSandboxImages()
        let cacheID = "b13-cache-\(UUID().uuidString)"
        let modelsHits = B13Counter()
        let imagesHits = B13Counter()
        Build13URLProtocol.register(id: cacheID) { req in
            let url = req.url!
            if url.path == "/v1/models" {
                modelsHits.inc()
                return .single(httpResp(url), Data(#"{"data":[{"id":"deepseek-v4.1-flash","display_name":"DeepSeek V4.1 Flash","context_window":1048576}]}"#.utf8))
            }
            if url.path == "/v1/images" {
                imagesHits.inc()
                return .single(httpResp(url), Data(#"{"images":[{"name":"agent","display_name":"Agent","desktop":false,"is_default":true,"sizes":["micro","s","m","l"]}]}"#.utf8))
            }
            return .single(httpResp(url, status: 404), Data())
        }
        defer { Build13URLProtocol.unregister(id: cacheID) }

        let cachedTransport = try ZDRCloudTransport(
            apiKey: "zdr_b13_cache_key_0123456789",
            session: Build13URLProtocol.makeSession(handlerID: cacheID)
        )
        let m1 = try await cachedTransport.fetchModels()
        let m2 = try await cachedTransport.fetchModels()
        #expect(m1.count == 1 && m2.count == 1 && modelsHits.value == 1)

        let img1 = try await cachedTransport.listCloudSandboxImages()
        let img2 = try await cachedTransport.listCloudSandboxImages()
        #expect(img1.count == 1 && img2.count == 1 && imagesHits.value == 1)

        await cachedTransport.clearCaches()
        _ = try await cachedTransport.fetchModels()
        _ = try await cachedTransport.listCloudSandboxImages()
        #expect(modelsHits.value == 2 && imagesHits.value == 2)
    }

    // MARK: 3. Complete ZDRCloudTransport Cloud Sandbox Wire Suite

    @Test("ZDRCloudTransport implements every Build 13 /v1/boxes/*, /v1/images, and /v1/snapshots endpoint with strict validation")
    func cloudTransportAllSandboxEndpoints() async throws {
        let handlerID = "b13-sbx-api-\(UUID().uuidString)"
        let execPolls = B13Counter()
        let fileReadCalls = B13Counter()
        let capturedWriteContentLength = B13Box<String?>(nil)
        let capturedWritePath = B13Box<String?>(nil)
        let capturedPatchBody = B13Box<String>("")
        let capturedExecCwd = B13Box<String?>(nil)
        let capturedEventsAfter = B13Box<String?>(nil)
        let capturedLastEventID = B13Box<String?>(nil)
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01, 0x02, 0x03])

        Build13URLProtocol.register(id: handlerID) { req in
            let url = req.url!
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let method = req.httpMethod ?? "GET"
            let path = url.path

            if path == "/v1/boxes" && method == "GET" {
                return .single(httpResp(url), Data("{\"boxes\":[\(makeFullPublicBoxJSON())]}".utf8))
            }
            if path == "/v1/boxes" && method == "POST" {
                return .single(httpResp(url, status: 201), Data(makeFullPublicBoxJSON(id: "box-new", name: "fresh-box", state: "running").utf8))
            }
            if path == "/v1/boxes/box-uuid-1" && method == "GET" {
                return .single(httpResp(url), Data(makeFullPublicBoxJSON().utf8))
            }
            if path == "/v1/boxes/box-uuid-1" && method == "PATCH" {
                capturedPatchBody.set(String(decoding: readBody(req), as: UTF8.self))
                return .single(httpResp(url), Data(makeFullPublicBoxJSON(keepAwake: true, idleTimeoutS: nil).utf8))
            }
            if path == "/v1/boxes/box-uuid-1/rename" && method == "POST" {
                return .single(httpResp(url), Data(makeFullPublicBoxJSON(name: "renamed-box").utf8))
            }
            if path == "/v1/boxes/box-uuid-1/resize" && method == "POST" {
                return .single(httpResp(url), Data(makeFullPublicBoxJSON(size: "l").utf8))
            }
            if path == "/v1/boxes/box-uuid-1/fork" && method == "POST" {
                return .single(httpResp(url), Data("{\"boxes\":[\(makeFullPublicBoxJSON(id: "box-fork-1", name: "dev-fork-1"))]}".utf8))
            }
            if path == "/v1/boxes/box-uuid-1" && method == "DELETE" {
                return .single(httpResp(url, status: 204), Data())
            }
            if path == "/v1/boxes/box-uuid-1/suspend" && method == "POST" {
                return .single(httpResp(url), Data(makeFullPublicBoxJSON(state: "suspended").utf8))
            }
            if path == "/v1/boxes/box-uuid-1/resume" && method == "POST" {
                return .single(httpResp(url), Data(makeFullPublicBoxJSON(state: "running").utf8))
            }
            if path == "/v1/boxes/box-uuid-1/stop" && method == "POST" {
                return .single(httpResp(url), Data("{}".utf8)) // Legacy empty-body fallback!
            }
            if path == "/v1/boxes/box-uuid-1/exec" && method == "POST" {
                let obj = (try? JSONSerialization.jsonObject(with: readBody(req)) as? [String: Any]) ?? [:]
                if let cwd = obj["cwd"] as? String {
                    capturedExecCwd.set(cwd)
                }
                let hit = execPolls.inc()
                if hit == 1 {
                    return .single(httpResp(url), Data(#"{"running":true,"job":"job-42"}"#.utf8))
                } else {
                    #expect(obj["job"] as? String == "job-42")
                    return .single(httpResp(url), Data(#"{"running":false,"exit_code":0,"stdout":"polled ok\n","stderr":"","duration_ms":1200}"#.utf8))
                }
            }
            if path == "/v1/boxes/box-uuid-1/exec/stream" && method == "POST" {
                let sse = "event: stdout\ndata: {\"data\":\"step 1\\n\"}\n\n: keepalive\n\nevent: stderr\ndata: {\"data\":\"note\\n\"}\n\nevent: exit\ndata: {\"exit_code\":0,\"timed_out\":false,\"duration_ms\":90}\n\n"
                return .chunked(httpResp(url, status: 200, headers: ["Content-Type": "text/event-stream"]), [Data(sse.prefix(40).utf8), Data(sse.dropFirst(40).utf8)])
            }
            if path == "/v1/boxes/box-uuid-1/files" && method == "GET" {
                let requestedPath = comps?.queryItems?.first(where: { $0.name == "path" })?.value ?? ""
                let offset = Int(comps?.queryItems?.first(where: { $0.name == "offset" })?.value ?? "0") ?? 0
                if requestedPath == "/workspace/big.txt" {
                    fileReadCalls.inc()
                    if offset == 0 {
                        let b64 = Data("Hello ".utf8).base64EncodedString()
                        return .single(httpResp(url), Data("{\"size\":11,\"offset\":0,\"bytes\":6,\"encoding\":\"base64\",\"content\":\"\(b64)\"}".utf8))
                    } else {
                        let b64 = Data("World".utf8).base64EncodedString()
                        return .single(httpResp(url), Data("{\"size\":11,\"offset\":6,\"bytes\":5,\"encoding\":\"base64\",\"content\":\"\(b64)\"}".utf8))
                    }
                }
                if requestedPath == "/workspace/bin.dat" {
                    let b64 = Data([0x00, 0xFF, 0x10, 0x20]).base64EncodedString()
                    return .single(httpResp(url), Data("{\"size\":4,\"offset\":0,\"bytes\":4,\"encoding\":\"base64\",\"content\":\"\(b64)\"}".utf8))
                }
                if requestedPath == "/workspace/trunc.txt" {
                    let payload = String(repeating: "A", count: 2048)
                    return .single(httpResp(url, headers: ["Content-Type": "text/plain"]), Data(payload.utf8))
                }
                return .single(httpResp(url, status: 404), Data(#"{"code":"not_found","error":"Not found"}"#.utf8))
            }
            if path == "/v1/boxes/box-uuid-1/files" && method == "PUT" {
                capturedWriteContentLength.set(req.value(forHTTPHeaderField: "Content-Length"))
                capturedWritePath.set(comps?.queryItems?.first(where: { $0.name == "path" })?.value)
                return .single(httpResp(url), Data("{}".utf8))
            }
            if path == "/v1/boxes/box-uuid-1/stats" && method == "GET" {
                return .single(httpResp(url), Data(#"{"box_id":"box-uuid-1","state":"running","guest":{"memory_used_bytes":512000000,"memory_total_bytes":4294967296,"processes":24,"load_avg_1m":0.15,"uptime_s":420}}"#.utf8))
            }
            if path == "/v1/boxes/box-uuid-1/logs" && method == "GET" {
                return .single(httpResp(url), Data(#"{"lines":["[0.00] Linux boot","[0.42] Agent ready"]}"#.utf8))
            }
            if path == "/v1/boxes/box-uuid-1/screenshot" && method == "GET" {
                return .single(httpResp(url, status: 200, headers: ["Content-Type": "image/png"]), pngBytes)
            }
            if path == "/v1/boxes/bad-screen/screenshot" && method == "GET" {
                return .single(httpResp(url, status: 501), Data(#"{"code":"unsupported","error":"Desktop not enabled"}"#.utf8))
            }
            if path == "/v1/boxes/not-png/screenshot" && method == "GET" {
                return .single(httpResp(url, status: 200, headers: ["Content-Type": "image/png"]), Data("not-a-png".utf8))
            }
            if path == "/v1/boxes/box-uuid-1/ports" && method == "GET" {
                return .single(httpResp(url), Data(#"{"ports":[{"port":3000,"url":"https://3000-dev.sandbox.zdr.sh","access":"private"}]}"#.utf8))
            }
            if path == "/v1/boxes/box-uuid-1/ports/8080" && method == "PUT" {
                return .single(httpResp(url), Data(#"{"port":8080,"url":"https://8080-dev.sandbox.zdr.sh","access":"public"}"#.utf8))
            }
            if path == "/v1/boxes/box-uuid-1/ports/8080" && method == "DELETE" {
                return .single(httpResp(url, status: 204), Data())
            }
            if path == "/v1/boxes/box-uuid-1/egress" && method == "GET" {
                return .single(httpResp(url), Data(#"{"mode":"allow_all","allow":[],"deny":["169.254.169.254"]}"#.utf8))
            }
            if path == "/v1/boxes/box-uuid-1/egress" && method == "PUT" {
                return .single(httpResp(url), Data(#"{"mode":"block_all","allow":["api.github.com"],"deny":[]}"#.utf8))
            }
            if path == "/v1/boxes/box-uuid-1/events" && method == "GET" {
                capturedEventsAfter.set(comps?.queryItems?.first(where: { $0.name == "after" })?.value)
                capturedLastEventID.set(req.value(forHTTPHeaderField: "Last-Event-ID"))
                let sse = ": connected\n\nid: ev-10\ndata: {\"id\":\"ev-10\",\"at\":\"2026-12-08T10:00:00Z\",\"type\":\"suspended\"}\n\nid: ev-11\ndata: {\"id\":\"ev-11\",\"at\":\"2026-12-08T10:01:00Z\",\"type\":\"resumed\"}\n\n"
                return .single(httpResp(url, status: 200, headers: ["Content-Type": "text/event-stream"]), Data(sse.utf8))
            }
            if path == "/v1/snapshots" && method == "GET" {
                return .single(httpResp(url), Data(#"{"snapshots":[{"id":"snap-1","name":"base-v1","size":"m"}],"gallery":[{"id":"gal-1","name":"node-22","gallery":true,"size":"m"}]}"#.utf8))
            }
            if path == "/v1/boxes/box-uuid-1/snapshot" && method == "POST" {
                return .single(httpResp(url, status: 201), Data(#"{"id":"snap-2","name":"release-v2","source_box":"box-uuid-1","size":"m"}"#.utf8))
            }
            if path == "/v1/snapshots/snap-2/rename" && method == "POST" {
                return .single(httpResp(url), Data(#"{"id":"snap-2","name":"release-v2-final","source_box":"box-uuid-1","size":"m"}"#.utf8))
            }
            if path == "/v1/snapshots/snap-2" && method == "DELETE" {
                return .single(httpResp(url, status: 204), Data())
            }
            return .single(httpResp(url, status: 404), Data(#"{"code":"not_found","error":"Missing"}"#.utf8))
        }
        defer { Build13URLProtocol.unregister(id: handlerID) }

        let transport = try ZDRCloudTransport(
            apiKey: "zdr_b13_full_key_0123456789",
            projectSlug: "zdr-mobile",
            session: Build13URLProtocol.makeSession(handlerID: handlerID)
        )

        // Boxes CRUD & lifecycle
        let boxes = try await transport.listCloudSandboxes(project: "zdr-mobile")
        #expect(boxes.count == 1 && boxes[0].id == "box-uuid-1")
        let fetched = try await transport.getCloudSandbox(identifier: "box-uuid-1")
        #expect(fetched.name == "dev-sandbox-eu")
        let created = try await transport.createCloudSandbox(CloudSandboxCreateRequest(name: "fresh-box", size: .m, image: "agent"))
        #expect(created.id == "box-new")
        let patched = try await transport.patchCloudSandbox(identifier: "box-uuid-1", patch: CloudSandboxPatchRequest(keepAwake: true, idleTimeout: .clear))
        #expect(patched.keepAwake == true && patched.idleTimeoutSeconds == nil)
        #expect(capturedPatchBody.value.contains("\"idle_timeout_s\":null"))
        let renamed = try await transport.renameCloudSandbox(identifier: "box-uuid-1", newName: "renamed-box")
        #expect(renamed.name == "renamed-box")
        let resized = try await transport.resizeCloudSandbox(identifier: "box-uuid-1", size: .l)
        #expect(resized.size == "l")
        let forked = try await transport.forkCloudSandbox(identifier: "box-uuid-1", count: 1, project: "zdr-mobile")
        #expect(forked.count == 1 && forked[0].id == "box-fork-1")
        let suspended = try await transport.performCloudSandboxAction(identifier: "box-uuid-1", action: .suspend)
        #expect(suspended.isSuspended == true)
        let resumed = try await transport.performCloudSandboxAction(identifier: "box-uuid-1", action: .resume)
        #expect(resumed.isRunning == true)
        let stoppedFallback = try await transport.performCloudSandboxAction(identifier: "box-uuid-1", action: .stop)
        #expect(stoppedFallback.isStopped == true)
        try await transport.deleteCloudSandbox(identifier: "box-uuid-1")

        // Validation guards
        await #expect(throws: ZDRTransportError.validationFailed(.invalidIdentifier("sandbox name"))) {
            _ = try await transport.createCloudSandbox(CloudSandboxCreateRequest(name: "INVALID_NAME"))
        }
        await #expect(throws: ZDRTransportError.validationFailed(.invalidIdentifier("snapshot"))) {
            _ = try await transport.createCloudSandbox(CloudSandboxCreateRequest(fromSnapshot: "../bad"))
        }
        await #expect(throws: ZDRTransportError.validationFailed(.invalidIdentifier("sandbox name"))) {
            _ = try await transport.renameCloudSandbox(identifier: "box-uuid-1", newName: "-bad")
        }

        // Exec polling + streaming
        let execResult = try await transport.execCloudSandboxCommand(identifier: "box-uuid-1", command: "cargo test", timeoutSeconds: 60, user: "root")
        #expect(execPolls.value == 2)
        #expect(capturedExecCwd.value == "/workspace")
        #expect(execResult.stdout == "polled ok\n" && execResult.exitCode == 0)

        var streamEvents: [CloudSandboxExecStreamEvent] = []
        for try await ev in transport.streamCloudSandboxCommand(identifier: "box-uuid-1", command: "echo hi", user: "root") {
            streamEvents.append(ev)
        }
        #expect(streamEvents == [.stdout("step 1\n"), .stderr("note\n"), .exit(exitCode: 0, timedOut: false, durationMs: 90, stdoutTruncated: false, stderrTruncated: false)])

        // Chunked file read + binary detection + truncation + write with Content-Length
        let bigFile = try await transport.readCloudSandboxFileResult(identifier: "box-uuid-1", path: "big.txt", user: "root")
        #expect(fileReadCalls.value == 2)
        #expect(bigFile.content == "Hello World" && bigFile.totalBytes == 11 && !bigFile.isBinary && !bigFile.isTruncated)

        let binFile = try await transport.readCloudSandboxFileResult(identifier: "box-uuid-1", path: "bin.dat")
        #expect(binFile.isBinary == true && binFile.content.isEmpty)
        do {
            _ = try await transport.readCloudSandboxFile(name: "box-uuid-1", path: "bin.dat")
            Issue.record("Expected binary_file rejection")
        } catch let err as ZDRTransportError {
            if case .commandRejected(let code, _) = err {
                #expect(code == "binary_file")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        let truncFile = try await transport.readCloudSandboxFileResult(identifier: "box-uuid-1", path: "trunc.txt", maxBytes: 1024)
        #expect(truncFile.isTruncated == true && truncFile.content.count == 1024)

        try await transport.writeCloudSandboxFile(identifier: "box-uuid-1", path: "src/app.swift", content: "let x = 1\n", user: "root")
        #expect(capturedWriteContentLength.value == "10")
        #expect(capturedWritePath.value == "/workspace/src/app.swift")
        await #expect(throws: ZDRTransportError.validationFailed(.invalidIdentifier("path"))) {
            try await transport.writeCloudSandboxFile(identifier: "box-uuid-1", path: "../escape", content: "x")
        }

        // Stats, logs, screenshot, ports, egress, events, snapshots
        let stats = try await transport.fetchCloudSandboxStats(identifier: "box-uuid-1")
        #expect(stats.effectiveProcessCount == 24 && stats.effectiveUptimeSeconds == 420)

        let logs = try await transport.fetchCloudSandboxLogs(identifier: "box-uuid-1", tail: 50)
        #expect(logs.lines.count == 2)

        let screenshot = try await transport.fetchCloudSandboxScreenshot(identifier: "box-uuid-1")
        #expect(screenshot == pngBytes)
        do {
            _ = try await transport.fetchCloudSandboxScreenshot(identifier: "bad-screen")
            Issue.record("Expected unsupported error")
        } catch let err as ZDRTransportError {
            if case .commandRejected(let code, _) = err { #expect(code == "unsupported") }
        }
        await #expect(throws: ZDRTransportError.protocolViolation) {
            _ = try await transport.fetchCloudSandboxScreenshot(identifier: "not-png")
        }

        let ports = try await transport.listCloudSandboxPorts(identifier: "box-uuid-1")
        #expect(ports.count == 1 && ports[0].port == 3000)
        let exposed = try await transport.setCloudSandboxPort(identifier: "box-uuid-1", port: 8080, access: .public)
        #expect(exposed.port == 8080 && exposed.access == .public)
        try await transport.deleteCloudSandboxPort(identifier: "box-uuid-1", port: 8080)
        await #expect(throws: ZDRTransportError.validationFailed(.invalidIdentifier("port"))) {
            _ = try await transport.setCloudSandboxPort(identifier: "box-uuid-1", port: 49983, access: .private)
        }

        let egress = try await transport.fetchCloudSandboxEgress(identifier: "box-uuid-1")
        #expect(egress.mode == .allowAll)
        let updatedEgress = try await transport.updateCloudSandboxEgress(
            identifier: "box-uuid-1",
            policy: CloudSandboxEgressPolicy(mode: .blockAll, allow: ["api.github.com"])
        )
        #expect(updatedEgress.mode == .blockAll)

        var lifecycleEvents: [CloudSandboxLifecycleEvent] = []
        for try await ev in transport.streamCloudSandboxEvents(identifier: "box-uuid-1", after: "ev-9", lastEventID: "ev-9") {
            lifecycleEvents.append(ev)
        }
        #expect(capturedEventsAfter.value == "ev-9" && capturedLastEventID.value == "ev-9")
        #expect(lifecycleEvents.map(\.type) == ["suspended", "resumed"])

        let snapList = try await transport.listCloudSandboxSnapshots(project: "zdr-mobile")
        #expect(snapList.snapshots.count == 1 && snapList.gallery.count == 1)
        let createdSnap = try await transport.createCloudSandboxSnapshot(identifier: "box-uuid-1", name: "release-v2")
        #expect(createdSnap.id == "snap-2")
        let renamedSnap = try await transport.renameCloudSandboxSnapshot(identifier: "snap-2", newName: "release-v2-final")
        #expect(renamedSnap.name == "release-v2-final")
        try await transport.deleteCloudSandboxSnapshot(identifier: "snap-2")
        await #expect(throws: ZDRTransportError.validationFailed(.invalidIdentifier("snapshot name"))) {
            _ = try await transport.createCloudSandboxSnapshot(identifier: "box-uuid-1", name: "../bad")
        }
    }

    // MARK: 4. O(1) Ring Buffer, Pooled WS Connector, SVG Fast-Path & Happy-Eyeballs Race

    @Test("DurableEventDedupRingBuffer O(1) wrap-around, pooled WS connector, SVG alreadySanitized guard, and Happy-Eyeballs staggered race")
    func transportPerfRingBufferAndHappyEyeballs() async throws {
        // 1. O(1) Ring Buffer exact wrap-around eviction
        var ring = DurableEventDedupRingBuffer(capacity: 3)
        #expect(ring.insertIfNew("k0") == true)
        #expect(ring.insertIfNew("k1") == true)
        #expect(ring.insertIfNew("k2") == true)
        #expect(ring.insertIfNew("k1") == false)
        #expect(ring.count == 3)
        // Evicts k0 (head = 0 -> 1)
        #expect(ring.insertIfNew("k3") == true)
        #expect(ring.count == 3)
        #expect(ring.insertIfNew("k1") == false)
        #expect(ring.insertIfNew("k0") == true) // k0 was evicted so re-insert succeeds (evicting k1)
        #expect(ring.insertIfNew("k1") == true) // k1 was evicted!
        ring.removeAll()
        #expect(ring.count == 0)

        // 2. SVG alreadySanitized fast-path rejects malformed inputs cleanly
        await #expect(throws: ZDRImageGenerationError.creationFailed) {
            _ = try await ZDRSVGRasterizer.rasterize(svg: "not svg", size: 64, alreadySanitized: true)
        }

        // 3. URLSessionRemoteWebSocketConnector session pooling + invalidateSessions
        let pooledConnector = URLSessionRemoteWebSocketConnector()
        await #expect(throws: ZDRTransportError.insecureTransportBlocked) {
            _ = try await pooledConnector.connect(to: RemoteCarrierCandidate(
                mode: .remoteBlindRelay(harnessID: "hns-1", roomID: "room-1"),
                url: URL(string: "wss://evil.example/relay")!,
                bearerToken: nil,
                requiresTLS13: true,
                connectBudgetSeconds: 1.0
            ))
        }
        pooledConnector.invalidateSessions()

        // 4. Happy-Eyeballs Case A: Slow/hanging LAN -> Relay wins after ~40ms head-start!
        let fixture = try await B13PairedFixture.make(lanHint: "127.0.0.1:47891", relayBound: true)
        let relayDialCount = B13Counter()
        let lanDialCount = B13Counter()
        let connectorSlowLAN = B13ClosureConnector { candidate in
            if case .remoteLAN = candidate.mode {
                lanDialCount.inc()
                // Simulate blackholed off-LAN IP hanging for 6s
                try await Task.sleep(nanoseconds: 6_000_000_000)
                throw ZDRTransportError.timeout
            } else {
                relayDialCount.inc()
                let (client, server) = await B13MemorySocket.makePair()
                Task { _ = try? await fixture.runServerHandshake(on: server) }
                return client
            }
        }
        let slowLANTransport = RemotePQCHarnessTransport(
            pairedHarness: fixture.pairedRecord,
            identityStore: fixture.identityStore,
            connector: connectorSlowLAN,
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false,
            happyEyeballsHeadStartSeconds: 0.04
        )
        let started = ContinuousClock.now
        try await slowLANTransport.connect()
        let elapsed = ContinuousClock.now - started
        if case .remoteBlindRelay = slowLANTransport.mode {} else {
            Issue.record("Expected remoteBlindRelay, got \(slowLANTransport.mode)")
        }
        #expect(lanDialCount.value == 1 && relayDialCount.value == 1)
        #expect(elapsed < .seconds(4.5)) // Won way before the 6s LAN hang!
        await slowLANTransport.disconnect()

        // 5. Happy-Eyeballs Case B: Fast LAN wins WITHOUT dialing Relay!
        let relaySkippedCount = B13Counter()
        let connectorFastLAN = B13ClosureConnector { candidate in
            if case .remoteLAN = candidate.mode {
                let (client, server) = await B13MemorySocket.makePair()
                Task { _ = try? await fixture.runServerHandshake(on: server) }
                return client
            } else {
                relaySkippedCount.inc()
                throw ZDRTransportError.timeout
            }
        }
        let fastLANTransport = RemotePQCHarnessTransport(
            pairedHarness: fixture.pairedRecord,
            identityStore: fixture.identityStore,
            connector: connectorFastLAN,
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false,
            happyEyeballsHeadStartSeconds: 1.5
        )
        try await fastLANTransport.connect()
        if case .remoteLAN = fastLANTransport.mode {} else {
            Issue.record("Expected remoteLAN, got \(fastLANTransport.mode)")
        }
        #expect(relaySkippedCount.value == 0)
        await fastLANTransport.disconnect()

        // 6. Happy-Eyeballs Case C: Fast LAN failure launches Relay immediately!
        let connectorImmediateFailLAN = B13ClosureConnector { candidate in
            if case .remoteLAN = candidate.mode {
                throw ZDRTransportError.networkFailure("ECONNREFUSED")
            } else {
                let (client, server) = await B13MemorySocket.makePair()
                Task { _ = try? await fixture.runServerHandshake(on: server) }
                return client
            }
        }
        let failFastTransport = RemotePQCHarnessTransport(
            pairedHarness: fixture.pairedRecord,
            identityStore: fixture.identityStore,
            connector: connectorImmediateFailLAN,
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false,
            happyEyeballsHeadStartSeconds: 1.0
        )
        let startedFailFast = ContinuousClock.now
        try await failFastTransport.connect()
        if case .remoteBlindRelay = failFastTransport.mode {} else {
            Issue.record("Expected remoteBlindRelay, got \(failFastTransport.mode)")
        }
        #expect((ContinuousClock.now - startedFailFast) < .milliseconds(700))
        await failFastTransport.disconnect()
    }

    // MARK: 5. Coordinator Perf: StreamingDraftStore, Vault Queue + Burn Fence, Keychain-Free Redaction & Bonjour

    @Test("StreamingDraftStore isolates 120Hz deltas, SessionVaultPersistenceQueue coalesces & fences Burn, and redaction skips repeated Keychain IPC")
    @MainActor
    func coordinatorPerfDraftStoreVaultQueueAndRedaction() async throws {
        let keychain = CountingKeychainStorage()
        let apiSecret = "zdr_live_b13_secret_key_9988776655"
        try keychain.save(
            Data(apiSecret.utf8),
            service: ZDRKeychainService.cloudCredentials,
            account: "zdr-cloud-api-key"
        )

        let suite = "sh.zdr.b13.perf.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let vaultDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b13-vault-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: vaultDir)
        }

        // 1. Direct SessionVaultPersistenceQueue coalescing + flush + Burn-safety fence + parallel restore
        let directVault = EphemeralLocalVault(mode: .encryptedOnDevice, keychain: keychain, vaultDirectoryURL: vaultDir)
        let queue = SessionVaultPersistenceQueue(localVault: directVault, debounceNanoseconds: 500_000_000)
        let gen0 = await queue.currentBurnGeneration()
        let s1 = ConversationSession(id: "sess-coal", title: "v1", updatedAt: Date())
        let s2 = ConversationSession(id: "sess-coal", title: "v2", updatedAt: Date())
        let s3 = ConversationSession(id: "sess-coal", title: "v3", updatedAt: Date())
        await queue.enqueueSave(s1, generation: gen0)
        await queue.enqueueSave(s2, generation: gen0)
        await queue.enqueueSave(s3, generation: gen0)
        await queue.flushAll()
        #expect(await queue.completedWriteCount == 1) // 3 rapid saves coalesced into 1 write!

        // Natural debounce timer firing without explicit flush
        let autoQueue = SessionVaultPersistenceQueue(localVault: directVault, debounceNanoseconds: 25_000_000)
        let autoGen = await autoQueue.currentBurnGeneration()
        await autoQueue.enqueueSave(ConversationSession(id: "sess-coal", title: "v3", updatedAt: Date()), generation: autoGen)
        let writeDeadline = Date().addingTimeInterval(5.0)
        while await autoQueue.completedWriteCount < 1 && Date() < writeDeadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(await autoQueue.completedWriteCount == 1)

        // Parallel restore + autoBurn pruning
        let oldExpired = ConversationSession(id: "sess-old", title: "Old", updatedAt: Date().addingTimeInterval(-3600))
        await queue.saveImmediately(oldExpired, generation: gen0)
        let restored = await queue.restoreAllSessions(autoBurnCutoff: Date().addingTimeInterval(-60))
        #expect(restored.map(\.id) == ["sess-coal"])
        #expect(restored.first?.title == "v3")

        // Burn-safety fence: enqueue debounced save, fence immediately -> stale write NEVER lands!
        await queue.enqueueSave(ConversationSession(id: "sess-doomed", title: "Secret"), generation: gen0)
        let gen1 = await queue.fenceForBurnAll()
        #expect(gen1 == gen0 + 1)
        try await directVault.burnAll()
        // Stale gen0 enqueue after fence is also dropped immediately!
        await queue.enqueueSave(ConversationSession(id: "sess-stale", title: "Stale"), generation: gen0)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(try await directVault.listIDs().isEmpty)

        // 2. Coordinator StreamingDraftStore 120Hz isolation + Keychain-free redaction + scene lifecycle + coalesced workbench refresh
        let coord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            vaultDirectoryURL: vaultDir,
            streamCoalesceNanoseconds: 5_000_000
        )

        // StreamingDraftStore receives flushed deltas without mutating messages[0].text during 120Hz bursts
        coord.handleServerEvent(.streamDelta(sessionID: coord.activeSessionID, chunk: .reasoningDelta(index: 0, delta: "First second third")))
        coord.handleServerEvent(.streamDelta(sessionID: coord.activeSessionID, chunk: .textDelta(index: 0, delta: "Streamed body")))
        coord.flushStreamingBuffersNow()
        #expect(coord.streamingDraft.isActive == true)
        #expect(coord.streamingDraft.text == "Streamed body")
        #expect(coord.streamingDraft.reasoning == "First second third")
        #expect(coord.streamingDraft.reasoningWordCount == 3)
        #expect(coord.messages.count == 1 && coord.messages[0].text.isEmpty) // Zero text mutation in messages array during live 120Hz stream!

        // Second burst mutates ONLY streamingDraft, still leaving messages[0].text untouched
        coord.handleServerEvent(.streamDelta(sessionID: coord.activeSessionID, chunk: .textDelta(index: 0, delta: " more")))
        coord.flushStreamingBuffersNow()
        #expect(coord.streamingDraft.text == "Streamed body more")
        #expect(coord.messages[0].text.isEmpty)

        // Finish commits cleanly into messages; turnEnd finalizes & resets draft
        coord.handleServerEvent(.streamDelta(sessionID: coord.activeSessionID, chunk: .finish(reason: .stop)))
        #expect(coord.messages.count == 1)
        #expect(coord.messages[0].text == "Streamed body more")
        #expect(coord.messages[0].reasoningWordCount == 3)
        coord.handleServerEvent(.durableEvent(sessionID: coord.activeSessionID, event: SessionEvent(seq: 1, timeMs: 1000, data: .turnEnd(turnID: "t1", reason: .completed))))
        #expect(coord.streamingDraft.isActive == false)

        // Keychain-free redaction: 3 calls -> at most 1 Keychain load!
        let loadsBefore = keychain.loadCount
        let red1 = coord.redactedShareText("Leaked \(apiSecret)")
        let red2 = coord.redactedShareText("Again \(apiSecret)")
        let red3 = coord.redactedShareText("Third \(apiSecret)")
        #expect(!red1.contains(apiSecret) && !red2.contains(apiSecret) && !red3.contains(apiSecret))
        #expect(keychain.loadCount - loadsBefore <= 1)

        // flushPendingVaultWrites & setSceneActive
        await coord.flushPendingVaultWrites()
        coord.setSceneActive(false)
        coord.setSceneActive(true)

        // Coalesced refreshWorkbenchState deduplicates concurrent getState calls
        let rpcCount = B13Counter()
        let slowTransport = B13MockHarnessTransport { cmd in
            if case .getState = cmd {
                rpcCount.inc()
                try await Task.sleep(nanoseconds: 50_000_000)
                return .workbenchState(snapshot: WorkbenchState(sessions: [], activeSession: nil))
            }
            return .workbenchState(snapshot: WorkbenchState(sessions: [], activeSession: nil))
        }
        try await coord.attachAndConnect(transport: slowTransport, hydrateStateOnConnect: false)
        async let r1: Void = coord.refreshWorkbenchState()
        async let r2: Void = coord.refreshWorkbenchState()
        _ = try await (r1, r2)
        #expect(rpcCount.value == 1) // Coalesced into 1 RPC!

        // Burn wipes StreamingDraftStore & redaction snapshot
        coord.handleServerEvent(.streamDelta(sessionID: coord.activeSessionID, chunk: .textDelta(index: 0, delta: "Secret draft")))
        coord.flushStreamingBuffersNow()
        #expect(coord.streamingDraft.isActive == true)
        await coord.burnAllSessions()
        #expect(coord.streamingDraft.isActive == false)
        #expect(coord.streamingDraft.text.isEmpty)
    }

    // MARK: 6. Coordinator Cloud Sandboxes Full Lifecycle, Tools, @file Cache & Upgraded Agent Loop

    @Test("HarnessCoordinator Cloud Sandbox CRUD, optimistic states, tools, live events, @file cache, auto-resume, plan mode, streaming exec & diffs")
    @MainActor
    func coordinatorCloudSandboxesEndToEnd() async throws {
        // 1. New QA scenes & sheet IDs
        let detailSheet = ActiveCoordinatorSheet.cloudSandboxDetail(boxID: "box-uuid-1")
        let createSheet = ActiveCoordinatorSheet.createCloudSandbox
        #expect(detailSheet.id == "cloudSandboxDetail:box-uuid-1")
        #expect(createSheet.id == "createCloudSandbox")

        let handlerID = "b13-coord-sbx-\(UUID().uuidString)"
        let resumeCalls = B13Counter()
        let findCalls = B13Counter()
        let streamExecCalls = B13Counter()
        let fallbackExecCalls = B13Counter()
        let chatRound = B13Counter()
        let resizeShouldFail = B13Box<Bool>(false)
        let deleteShouldFail = B13Box<Bool>(false)
        let execStream404 = B13Box<Bool>(false)
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01])

        Build13URLProtocol.register(id: handlerID) { req in
            let url = req.url!
            let method = req.httpMethod ?? "GET"
            let path = url.path

            if path == "/v1/beta" {
                return .single(httpResp(url), Data(#"{"member":true,"product":true,"tier":"pro","enabled":true,"beta_only":true}"#.utf8))
            }
            if path == "/v1/images" {
                return .single(httpResp(url), Data(#"{"images":[{"name":"agent","display_name":"Agent","desktop":false,"is_default":true,"sizes":["micro","s","m","l"]}]}"#.utf8))
            }
            if path == "/v1/snapshots" && method == "GET" {
                return .single(httpResp(url), Data(#"{"snapshots":[{"id":"snap-1","name":"base-v1","size":"m"}],"gallery":[{"id":"gal-1","name":"node-22","gallery":true,"size":"m"}]}"#.utf8))
            }
            if path == "/v1/boxes" && method == "GET" {
                return .single(httpResp(url), Data("{\"boxes\":[\(makeFullPublicBoxJSON(id: "box-1", name: "dev-eu", state: "suspended"))]}".utf8))
            }
            if path == "/v1/boxes" && method == "POST" {
                return .single(httpResp(url, status: 201), Data(makeFullPublicBoxJSON(id: "box-2", name: "api-worker", state: "running").utf8))
            }
            if path == "/v1/boxes/box-2" && method == "GET" {
                return .single(httpResp(url), Data(makeFullPublicBoxJSON(id: "box-2", name: "api-worker", state: "running").utf8))
            }
            if path == "/v1/boxes/box-2" && method == "PATCH" {
                return .single(httpResp(url), Data(makeFullPublicBoxJSON(id: "box-2", name: "api-worker", state: "running", keepAwake: true, idleTimeoutS: nil).utf8))
            }
            if path == "/v1/boxes/box-2/rename" && method == "POST" {
                return .single(httpResp(url), Data(makeFullPublicBoxJSON(id: "box-2", name: "api-renamed", state: "running").utf8))
            }
            if path == "/v1/boxes/box-2/resize" && method == "POST" {
                if resizeShouldFail.value {
                    return .single(httpResp(url, status: 409), Data(#"{"code":"conflict","error":"Cannot shrink"}"#.utf8))
                }
                return .single(httpResp(url), Data(makeFullPublicBoxJSON(id: "box-2", name: "api-renamed", state: "running", size: "l").utf8))
            }
            if path == "/v1/boxes/box-2/fork" && method == "POST" {
                return .single(httpResp(url), Data("{\"boxes\":[\(makeFullPublicBoxJSON(id: "box-3", name: "api-fork", state: "running"))]}".utf8))
            }
            if path == "/v1/boxes/box-3" && method == "DELETE" {
                if deleteShouldFail.value {
                    return .single(httpResp(url, status: 409), Data(#"{"code":"conflict","error":"Busy"}"#.utf8))
                }
                return .single(httpResp(url, status: 204), Data())
            }
            if path == "/v1/boxes/box-1/resume" && method == "POST" {
                resumeCalls.inc()
                return .single(httpResp(url), Data(makeFullPublicBoxJSON(id: "box-1", name: "dev-eu", state: "running").utf8))
            }
            if path == "/v1/boxes/box-2/suspend" && method == "POST" {
                return .single(httpResp(url), Data(makeFullPublicBoxJSON(id: "box-2", name: "api-renamed", state: "suspended").utf8))
            }
            if path == "/v1/boxes/box-2/exec" && method == "POST" {
                let bodyObj = (try? JSONSerialization.jsonObject(with: readBody(req)) as? [String: Any]) ?? [:]
                let cmd = bodyObj["command"] as? String ?? ""
                if cmd.hasPrefix("ls -1Ap") {
                    return .single(httpResp(url), Data(#"{"exit_code":0,"stdout":"src/\nREADME.md\n","stderr":""}"#.utf8))
                }
                if cmd.hasPrefix("find ") {
                    findCalls.inc()
                    return .single(httpResp(url), Data(#"{"exit_code":0,"stdout":"./README.md\n./src/App.swift\n./src/Model.swift\n","stderr":""}"#.utf8))
                }
                fallbackExecCalls.inc()
                return .single(httpResp(url), Data(#"{"exit_code":0,"stdout":"fallback-out\n","stderr":""}"#.utf8))
            }
            if path == "/v1/boxes/box-1/exec/stream" && method == "POST" {
                streamExecCalls.inc()
                if execStream404.value {
                    return .single(httpResp(url, status: 404), Data(#"{"code":"not_found","error":"Unserved"}"#.utf8))
                }
                let sse = "event: stdout\ndata: {\"data\":\"README.md\\nsrc\\n\"}\n\nevent: exit\ndata: {\"exit_code\":0,\"timed_out\":false}\n\n"
                return .single(httpResp(url, status: 200, headers: ["Content-Type": "text/event-stream"]), Data(sse.utf8))
            }
            if path == "/v1/boxes/box-1/exec" && method == "POST" {
                fallbackExecCalls.inc()
                return .single(httpResp(url), Data(#"{"exit_code":0,"stdout":"ls-fallback\n","stderr":""}"#.utf8))
            }
            if (path == "/v1/boxes/box-2/files" || path == "/v1/boxes/box-1/files") && method == "GET" {
                let b64 = Data("old line\n".utf8).base64EncodedString()
                return .single(httpResp(url), Data("{\"size\":9,\"offset\":0,\"bytes\":9,\"encoding\":\"base64\",\"content\":\"\(b64)\"}".utf8))
            }
            if (path == "/v1/boxes/box-2/files" || path == "/v1/boxes/box-1/files") && method == "PUT" {
                return .single(httpResp(url), Data("{}".utf8))
            }
            if path == "/v1/boxes/box-2/stats" {
                return .single(httpResp(url), Data(#"{"box_id":"box-2","state":"running","guest":{"uptime_s":100,"processes":8}}"#.utf8))
            }
            if path == "/v1/boxes/box-2/logs" {
                return .single(httpResp(url), Data(#"{"lines":["boot"]}"#.utf8))
            }
            if path == "/v1/boxes/box-2/screenshot" {
                return .single(httpResp(url, headers: ["Content-Type": "image/png"]), pngBytes)
            }
            if path == "/v1/boxes/box-2/ports" && method == "GET" {
                return .single(httpResp(url), Data(#"{"ports":[]}"#.utf8))
            }
            if path == "/v1/boxes/box-2/ports/3000" && method == "PUT" {
                return .single(httpResp(url), Data(#"{"port":3000,"url":"https://3000-api.sandbox.zdr.sh","access":"private"}"#.utf8))
            }
            if path == "/v1/boxes/box-2/ports/3000" && method == "DELETE" {
                return .single(httpResp(url, status: 204), Data())
            }
            if path == "/v1/boxes/box-2/egress" && method == "GET" {
                return .single(httpResp(url), Data(#"{"mode":"allow_all","allow":[],"deny":[]}"#.utf8))
            }
            if path == "/v1/boxes/box-2/egress" && method == "PUT" {
                return .single(httpResp(url), Data(#"{"mode":"block_all","allow":["api.zdr.sh"],"deny":[]}"#.utf8))
            }
            if path == "/v1/boxes/box-2/snapshot" && method == "POST" {
                return .single(httpResp(url, status: 201), Data(#"{"id":"snap-new","name":"checkpoint-1","size":"l"}"#.utf8))
            }
            if path == "/v1/snapshots/snap-new/rename" && method == "POST" {
                return .single(httpResp(url), Data(#"{"id":"snap-new","name":"checkpoint-2","size":"l"}"#.utf8))
            }
            if path == "/v1/snapshots/snap-new" && method == "DELETE" {
                return .single(httpResp(url, status: 204), Data())
            }
            if path == "/v1/boxes/box-2/events" {
                let sse = "id: 1\ndata: {\"id\":\"1\",\"at\":\"2026-12-08T10:00:00Z\",\"type\":\"suspended\"}\n\nid: 2\ndata: {\"id\":\"2\",\"at\":\"2026-12-08T10:01:00Z\",\"type\":\"resumed\"}\n\n"
                return .single(httpResp(url, headers: ["Content-Type": "text/event-stream"]), Data(sse.utf8))
            }
            if path == "/v1/chat/completions" {
                let r = chatRound.inc()
                let sse: String
                if r == 1 {
                    // Round 1: low-risk `ls -la` (auto-approved, streamed via /exec/stream!) + `write_file` (approved -> generates diff!)
                    sse = """
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"c_ls","function":{"name":"run_command","arguments":"{\\"command\\":\\"ls -la\\"}"}}]}}]}
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"c_wr","function":{"name":"write_file","arguments":"{\\"path\\":\\"notes.txt\\",\\"content\\":\\"new line\\\\n\\"}"}}]}}]}
                    data: {"choices":[{"index":0,"finish_reason":"tool_calls"}]}
                    data: [DONE]

                    """
                } else if r == 2 {
                    sse = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Sandbox updated cleanly.\"}}]}\ndata: [DONE]\n\n"
                } else if r == 3 {
                    // Round 3 (Plan mode test): model attempts write_file -> blocked immediately without approval!
                    sse = """
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"c_plan_wr","function":{"name":"write_file","arguments":"{\\"path\\":\\"blocked.txt\\",\\"content\\":\\"nope\\"}"}}]}}]}
                    data: {"choices":[{"index":0,"finish_reason":"tool_calls"}]}
                    data: [DONE]

                    """
                } else {
                    sse = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Plan respected.\"}}]}\ndata: [DONE]\n\n"
                }
                return .single(
                    httpResp(url, headers: ["Content-Type": "text/event-stream", "Cache-Control": "no-store", "X-Token-Retention": "zdr"]),
                    Data(sse.utf8)
                )
            }
            return .single(httpResp(url, status: 404), Data())
        }
        defer { Build13URLProtocol.unregister(id: handlerID) }

        let cloud = try ZDRCloudTransport(
            apiKey: "zdr_b13_coord_key_0123456789",
            session: Build13URLProtocol.makeSession(handlerID: handlerID)
        )
        let suite = "sh.zdr.b13.coord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: cloud
        )
        coord.cloudAuthState = .signedIn(email: "dev@zdr.sh", accountName: "dev", balanceEur: 12.0)

        // Refresh, images, snapshots
        await coord.refreshCloudSandboxes()
        #expect(coord.cloudBetaStatus?.isSandboxesAvailable == true)
        #expect(coord.cloudSandboxes.count == 1 && coord.cloudSandboxes[0].isSuspended)

        await coord.loadCloudSandboxImages()
        await coord.loadCloudSandboxSnapshots()
        #expect(coord.cloudSandboxImages.count == 1)
        #expect(coord.cloudSandboxSnapshots.count == 1 && coord.cloudSandboxGallerySnapshots.count == 1)

        // Create + select + rename syncing activeTarget & sessions
        coord.openCreateCloudSandbox()
        #expect(coord.activeSheet == .createCloudSandbox)
        let created = try await coord.createCloudSandbox(CloudSandboxCreateRequest(name: "api-worker", size: .m, image: "agent"))
        #expect(created.id == "box-2" && coord.activeSheet == nil)
        #expect(coord.activeTarget == .cloudSandbox(id: "box-2", name: "api-worker"))
        coord.sessions.append(ConversationSession(id: "s-box2", title: "Work", targetName: "api-worker", targetIsHarness: false, harnessID: "box-2"))

        _ = await coord.refreshCloudSandbox(identifier: "box-2")
        _ = try await coord.patchCloudSandbox(identifier: "box-2", patch: CloudSandboxPatchRequest(keepAwake: true, idleTimeout: .clear))
        _ = try await coord.renameCloudSandbox(identifier: "box-2", newName: "api-renamed")
        #expect(coord.activeTarget == .cloudSandbox(id: "box-2", name: "api-renamed"))
        #expect(coord.sessions.first(where: { $0.id == "s-box2" })?.targetName == "api-renamed")

        // Resize error rollback -> then success
        resizeShouldFail.set(true)
        do {
            _ = try await coord.resizeCloudSandbox(identifier: "box-2", size: .l)
            Issue.record("Expected resize error")
        } catch {}
        #expect(coord.cloudSandbox(forIdentifier: "box-2")?.state == "running")
        resizeShouldFail.set(false)
        let resized = try await coord.resizeCloudSandbox(identifier: "box-2", size: .l)
        #expect(resized.size == "l")

        // Fork + delete error rollback + delete closing detail sheet
        let forks = try await coord.forkCloudSandbox(identifier: "box-2", count: 1)
        #expect(forks.count == 1 && coord.cloudSandbox(forIdentifier: "box-3") != nil)
        coord.openCloudSandboxDetail(boxID: "box-3")
        #expect(coord.activeSheet == .cloudSandboxDetail(boxID: "box-3"))
        deleteShouldFail.set(true)
        do { try await coord.deleteCloudSandbox(identifier: "box-3"); Issue.record("Expected delete error") } catch {}
        #expect(coord.cloudSandbox(forIdentifier: "box-3")?.state == "running")
        deleteShouldFail.set(false)
        try await coord.deleteCloudSandbox(identifier: "box-3")
        #expect(coord.cloudSandbox(forIdentifier: "box-3") == nil && coord.activeSheet == nil)

        // Direct tools + @file workspace cache + invalidation on write
        let dirEntries = try await coord.listCloudSandboxDirectory(identifier: "box-2")
        #expect(dirEntries.map(\.name) == ["src", "README.md"])

        await coord.requestWorkspaceFiles(query: "")
        #expect(findCalls.value == 1 && coord.workspaceFiles.count == 3)
        await coord.requestWorkspaceFiles(query: "App")
        #expect(findCalls.value == 1 && coord.workspaceFiles.map(\.path) == ["src/App.swift"])

        _ = try await coord.readCloudSandboxFile(identifier: "box-2", path: "README.md")
        try await coord.writeCloudSandboxFile(identifier: "box-2", path: "README.md", content: "updated")
        await coord.requestWorkspaceFiles(query: "")
        #expect(findCalls.value == 2) // Invalidated on write!

        _ = try await coord.fetchCloudSandboxStats(identifier: "box-2")
        _ = try await coord.fetchCloudSandboxLogs(identifier: "box-2")
        let shot = try await coord.fetchCloudSandboxScreenshot(identifier: "box-2")
        #expect(shot == pngBytes)
        _ = try await coord.listCloudSandboxPorts(identifier: "box-2")
        _ = try await coord.setCloudSandboxPort(identifier: "box-2", port: 3000, access: .private)
        #expect(coord.cloudSandbox(forIdentifier: "box-2")?.ports.contains(where: { $0.port == 3000 }) == true)
        try await coord.deleteCloudSandboxPort(identifier: "box-2", port: 3000)
        #expect(coord.cloudSandbox(forIdentifier: "box-2")?.ports.contains(where: { $0.port == 3000 }) == false)
        _ = try await coord.fetchCloudSandboxEgress(identifier: "box-2")
        _ = try await coord.updateCloudSandboxEgress(identifier: "box-2", policy: CloudSandboxEgressPolicy(mode: .blockAll, allow: ["api.zdr.sh"]))
        _ = try await coord.createCloudSandboxSnapshot(identifier: "box-2", name: "checkpoint-1")
        _ = try await coord.renameCloudSandboxSnapshot(identifier: "snap-new", newName: "checkpoint-2")
        #expect(coord.cloudSandboxSnapshots.contains(where: { $0.name == "checkpoint-2" }))
        try await coord.deleteCloudSandboxSnapshot(identifier: "snap-new")
        #expect(!coord.cloudSandboxSnapshots.contains(where: { $0.id == "snap-new" }))

        // Live SSE event subscription reconciles sandbox state
        var seenTypes: [String] = []
        for try await ev in coord.subscribeToCloudSandboxEvents(identifier: "box-2") {
            seenTypes.append(ev.type)
        }
        #expect(seenTypes == ["suspended", "resumed"])
        #expect(coord.cloudSandbox(forIdentifier: "box-2")?.state == "running")

        // Lifecycle helper (suspend)
        await coord.performCloudSandboxLifecycle(identifier: "box-2", action: .suspend)
        #expect(coord.cloudSandbox(forIdentifier: "box-2")?.isSuspended == true)

        // Agent loop on suspended box-1: auto-resumes, auto-approves `ls -la` streaming via /exec/stream, prompts for write_file, records unified diff!
        await coord.selectTarget(.cloudSandbox(id: "box-1", name: "dev-eu"))
        await coord.sendPrompt("List files and update notes")
        var deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline && coord.pendingApproval == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(resumeCalls.value == 1) // Auto-resumed suspended box!
        #expect(streamExecCalls.value == 1) // `ls -la` auto-approved & streamed via /exec/stream!
        #expect(coord.pendingApproval?.toolName == "write_file")
        await coord.resolvePendingApproval(decision: .allowOnce)

        deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline && coord.isGenerating {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coord.messages.contains(where: { $0.text.contains("Sandbox updated cleanly.") }))
        #expect(coord.sessionDiffs.contains(where: { $0.path == "notes.txt" && $0.unifiedDiff.contains("+new line") }))

        // Plan mode blocks write_file cleanly without prompting!
        coord.executionMode = .plan
        await coord.sendPrompt("Draft a plan only")
        deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline && coord.isGenerating {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coord.pendingApproval?.toolCallID != "c_plan_wr")
        let blockedTool = coord.messages.flatMap(\.toolCalls).first(where: { $0.id == "c_plan_wr" })
        #expect(blockedTool?.summary == "Blocked" && blockedTool?.isError == true)
        #expect(coord.messages.contains(where: { $0.text.contains("Plan respected.") }))

        // streamCloudSandboxQuickCommand direct wrapper + /exec/stream 404 fallback
        var quickEvents: [CloudSandboxExecStreamEvent] = []
        for try await ev in coord.streamCloudSandboxQuickCommand(identifier: "box-1", command: "ls") {
            quickEvents.append(ev)
        }
        #expect(!quickEvents.isEmpty)
    }

    // MARK: 7. Surgical Edge & Error Branch Coverage (Delegate Cancel, SSE Recovery, Fallback Exec, Stopped Auto-Start)

    @Test("Chunked stream early cancel, SSE oversized recovery, transport fallbacks, ToolCallItem Codable, and Coordinator sandbox edge branches")
    @MainActor
    func build13EdgeAndBranchCoverage() async throws {
        // 1. ZDRChunkedHTTPStreamDelegate early cancellation BEFORE headers arrive
        let cancelID = "b13-cancel-\(UUID().uuidString)"
        Build13URLProtocol.register(id: cancelID) { req in
            .delayed(httpResp(req.url!), Data("late".utf8), 10.0)
        }
        defer { Build13URLProtocol.unregister(id: cancelID) }
        let cancelSession = Build13URLProtocol.makeSession(handlerID: cancelID)

        let inFlightOpen = Task {
            try await ZDRChunkedHTTPStreamDelegate.open(
                request: URLRequest(url: URL(string: "https://api.zdr.sh/slow")!),
                on: cancelSession
            )
        }
        try await Task.sleep(nanoseconds: 25_000_000)
        inFlightOpen.cancel()
        do {
            _ = try await inFlightOpen.value
            Issue.record("Expected CancellationError on early cancel")
        } catch is CancellationError {}

        // Pre-cancelled task hits immediate cancelEarly branch
        let preCancelledOpen = Task {
            try await ZDRChunkedHTTPStreamDelegate.open(
                request: URLRequest(url: URL(string: "https://api.zdr.sh/slow")!),
                on: cancelSession
            )
        }
        preCancelledOpen.cancel()
        do {
            _ = try await preCancelledOpen.value
        } catch is CancellationError {}

        // 2. ToolCallItem Codable round-trip (covers ToolCallItem.init(from:))
        let originalTool = ToolCallItem(
            id: "tc-codable",
            name: "run_command",
            title: "Run tests",
            summary: "Exit 0",
            argumentsPretty: #"{"command":"swift test"}"#,
            output: "ok",
            isRunning: false,
            isError: false,
            durationMs: 42,
            diff: nil,
            sandbox: .firecrackerMicroVm,
            isExpanded: true
        )
        let decodedTool = try JSONDecoder().decode(ToolCallItem.self, from: try JSONEncoder().encode(originalTool))
        #expect(decodedTool.id == "tc-codable" && decodedTool.commandPreview == "swift test" && decodedTool.isExpanded == true)

        // 3. SSE parsers oversized discard + recovery + bad lines
        var evParser = ZDRSandboxEventsSSEParser(maxLineBytes: 80)
        #expect(evParser.ingest(Data(repeating: 0x41, count: 100)).isEmpty) // enters discard mode without newline
        #expect(evParser.ingest(Data(repeating: 0x42, count: 50)).isEmpty)  // stays in discard mode
        #expect(evParser.flush().isEmpty) // clears discard mode cleanly
        // Single-line >80 bytes with newline + ignored non-data line + invalid JSON + valid event
        let evMixed = String(repeating: "x", count: 90) + "\nretry: 3000\ndata: not-json\nid: ok1\ndata: {\"id\":\"e9\",\"at\":\"2026-12-08T10:00:00Z\",\"type\":\"stopped\"}\n"
        let evRecovered = evParser.ingest(Data(evMixed.utf8))
        #expect(evRecovered.count == 1 && evRecovered[0].eventID == "ok1" && evRecovered[0].inferredBoxState == "stopped")

        var exParser = ZDRSandboxExecSSEParser(maxLineBytes: 80)
        #expect(exParser.ingest(Data(repeating: 0x41, count: 100)).isEmpty)
        #expect(exParser.ingest(Data(repeating: 0x42, count: 50)).isEmpty)
        #expect(exParser.flush().isEmpty)
        let exMixed = String(repeating: "y", count: 90) + "\nignored-line\ndata: {bad}\ndata: {\"stream\":\"stdout\",\"data\":\"fine\"}\n"
        #expect(exParser.ingest(Data(exMixed.utf8)) == [.stdout("fine")])

        // 4. ZDRCloudTransport fallback decoding, UTF-8 truncation recovery, invalid base64, unauthorized & error statuses
        let edgeID = "b13-trans-edge-\(UUID().uuidString)"
        let phase = B13Box<Int>(0)
        Build13URLProtocol.register(id: edgeID) { req in
            let url = req.url!
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let path = url.path
            let p = phase.value

            if path == "/v1/boxes" && req.httpMethod == "GET" {
                if p == 0 { return .single(httpResp(url), Data("[\(makeFullPublicBoxJSON())]".utf8)) } // direct array
                if p == 1 { return .single(httpResp(url, status: 403), Data()) } // default beta_required
                if p == 2 { return .single(httpResp(url, status: 403), Data(#"{"code":"insufficient_scope","error":"No scope"}"#.utf8)) }
                return .single(httpResp(url), Data("not-json".utf8)) // protocolViolation
            }
            if path == "/v1/images" {
                if p == 0 { return .single(httpResp(url), Data(#"[{"name":"agent","display_name":"Agent"}]"#.utf8)) }
                return .single(httpResp(url), Data("{\"invalid\":true}".utf8))
            }
            if path == "/v1/snapshots" {
                if p == 0 { return .single(httpResp(url), Data(#"[{"id":"s1","name":"s1"}]"#.utf8)) }
                return .single(httpResp(url), Data("not-json".utf8))
            }
            if path == "/v1/boxes/box-uuid-1/fork" {
                if p == 0 { return .single(httpResp(url), Data(makeFullPublicBoxJSON(id: "single-fork", name: "single-fork").utf8)) }
                return .single(httpResp(url), Data("{\"bad\":1}".utf8))
            }
            if path == "/v1/boxes/box-uuid-1/ports" {
                if p == 0 { return .single(httpResp(url), Data(#"[{"port":80,"url":"https://80.zdr.sh","access":"public"}]"#.utf8)) }
                return .single(httpResp(url), Data("not-json".utf8))
            }
            if path == "/v1/boxes/box-uuid-1/files" && req.httpMethod == "GET" {
                let fp = comps?.queryItems?.first(where: { $0.name == "path" })?.value ?? ""
                if fp == "/workspace/emoji.txt" {
                    // 1022 'a' bytes + 4-byte emoji 🚀 -> split at 1024 bytes leaves 2 trailing UTF-8 bytes!
                    var bytes = Data(repeating: 0x61, count: 1022)
                    bytes.append(contentsOf: "🚀".utf8)
                    let b64 = bytes.base64EncodedString()
                    return .single(httpResp(url), Data("{\"size\":\(bytes.count),\"offset\":0,\"bytes\":\(bytes.count),\"encoding\":\"base64\",\"content\":\"\(b64)\"}".utf8))
                }
                if fp == "/workspace/badb64.txt" {
                    return .single(httpResp(url), Data(#"{"size":8,"offset":0,"bytes":8,"encoding":"base64","content":"!!!not-base64!!!"}"#.utf8))
                }
                if fp == "/workspace/plain-json.txt" {
                    let payload = String(repeating: "b", count: 1024)
                    return .single(httpResp(url), Data("{\"size\":5000,\"offset\":0,\"bytes\":1024,\"content\":\"\(payload)\"}".utf8))
                }
                return .single(httpResp(url, status: 500), Data(#"{"code":"internal","error":"Read fail"}"#.utf8))
            }
            if path == "/v1/boxes/box-uuid-1/exec/stream" || path == "/v1/boxes/box-uuid-1/events" {
                return .single(httpResp(url, status: 409), Data(#"{"code":"conflict","error":"Box stopped"}"#.utf8))
            }
            if path == "/v1/boxes/huge-screen/screenshot" {
                return .single(httpResp(url, status: 200, headers: ["Content-Type": "image/png", "Content-Length": "20000000"]), Data())
            }
            if path == "/v1/boxes/redir-screen/screenshot" {
                return .single(httpResp(url, status: 302, headers: ["Location": "https://evil.test/x.png"]), Data())
            }
            return .single(httpResp(url, status: 500), Data())
        }
        defer { Build13URLProtocol.unregister(id: edgeID) }

        let edgeTransport = try ZDRCloudTransport(
            apiKey: "zdr_b13_edge_key_0123456789",
            session: Build13URLProtocol.makeSession(handlerID: edgeID)
        )

        // Direct array fallbacks
        #expect((try await edgeTransport.listCloudSandboxes()).count == 1)
        #expect((try await edgeTransport.listCloudSandboxImages()).count == 1)
        #expect((try await edgeTransport.listCloudSandboxSnapshots()).snapshots.count == 1)
        #expect((try await edgeTransport.forkCloudSandbox(identifier: "box-uuid-1")).first?.id == "single-fork")
        #expect((try await edgeTransport.listCloudSandboxPorts(identifier: "box-uuid-1")).first?.port == 80)

        // File read UTF-8 continuation recovery, invalid base64, chunked cap, error
        let emojiRes = try await edgeTransport.readCloudSandboxFileResult(identifier: "box-uuid-1", path: "emoji.txt", maxBytes: 1024)
        #expect(emojiRes.isTruncated == true && emojiRes.isBinary == false && emojiRes.content.count == 1022)
        let badB64Res = try await edgeTransport.readCloudSandboxFileResult(identifier: "box-uuid-1", path: "badb64.txt")
        #expect(badB64Res.isBinary == true)
        let cappedJSONRes = try await edgeTransport.readCloudSandboxFileResult(identifier: "box-uuid-1", path: "plain-json.txt", maxBytes: 1024)
        #expect(cappedJSONRes.isTruncated == true && cappedJSONRes.content.count == 1024)
        do { _ = try await edgeTransport.readCloudSandboxFileResult(identifier: "box-uuid-1", path: "err.txt"); Issue.record("Expected error") } catch {}

        // Stream non-200 error + validation
        do {
            for try await _ in edgeTransport.streamCloudSandboxCommand(identifier: "box-uuid-1", command: "ls") {}
            Issue.record("Expected conflict")
        } catch let err as ZDRTransportError {
            if case .commandRejected(let code, _) = err { #expect(code == "conflict") }
        }
        do {
            for try await _ in edgeTransport.streamCloudSandboxCommand(identifier: "box-uuid-1", command: "   ") {}
            Issue.record("Expected emptyPrompt")
        } catch let err as ZDRTransportError {
            #expect(err == .validationFailed(.emptyPrompt))
        }
        do {
            for try await _ in edgeTransport.streamCloudSandboxEvents(identifier: "box-uuid-1") {}
            Issue.record("Expected conflict")
        } catch let err as ZDRTransportError {
            if case .commandRejected(let code, _) = err { #expect(code == "conflict") }
        }

        // 403 default beta_required, 403 custom scope, and protocolViolation branches
        phase.set(1)
        do { _ = try await edgeTransport.listCloudSandboxes(); Issue.record("Expected beta_required") } catch let err as ZDRTransportError {
            if case .commandRejected(let code, _) = err { #expect(code == "beta_required") }
        }
        phase.set(2)
        do { _ = try await edgeTransport.listCloudSandboxes(); Issue.record("Expected insufficient_scope") } catch let err as ZDRTransportError {
            if case .commandRejected(let code, _) = err { #expect(code == "insufficient_scope") }
        }
        phase.set(3)
        await edgeTransport.clearCaches()
        await #expect(throws: ZDRTransportError.protocolViolation) { _ = try await edgeTransport.listCloudSandboxes() }
        await #expect(throws: ZDRTransportError.protocolViolation) { _ = try await edgeTransport.listCloudSandboxImages() }
        await #expect(throws: ZDRTransportError.protocolViolation) { _ = try await edgeTransport.listCloudSandboxSnapshots() }
        await #expect(throws: ZDRTransportError.protocolViolation) { _ = try await edgeTransport.forkCloudSandbox(identifier: "box-uuid-1") }
        await #expect(throws: ZDRTransportError.protocolViolation) { _ = try await edgeTransport.listCloudSandboxPorts(identifier: "box-uuid-1") }

        // Screenshot size/redirect guards, exec validation, write size guard, snapshot invalid guards
        await #expect(throws: ZDRTransportError.frameTooLarge) {
            _ = try await edgeTransport.fetchCloudSandboxScreenshot(identifier: "huge-screen")
        }
        await #expect(throws: ZDRTransportError.insecureTransportBlocked) {
            _ = try await edgeTransport.fetchCloudSandboxScreenshot(identifier: "redir-screen")
        }
        await #expect(throws: ZDRTransportError.validationFailed(.emptyPrompt)) {
            _ = try await edgeTransport.execCloudSandboxCommand(identifier: "box-uuid-1", command: "   ")
        }
        await #expect(throws: ZDRTransportError.validationFailed(.promptTooLarge)) {
            _ = try await edgeTransport.execCloudSandboxCommand(identifier: "box-uuid-1", command: String(repeating: "a", count: 70_000))
        }
        await #expect(throws: ZDRTransportError.frameTooLarge) {
            try await edgeTransport.writeCloudSandboxFile(identifier: "box-uuid-1", path: "huge.txt", content: String(repeating: "x", count: 2 * 1024 * 1024 + 16))
        }
        await #expect(throws: ZDRTransportError.validationFailed(.invalidIdentifier("snapshot"))) {
            _ = try await edgeTransport.renameCloudSandboxSnapshot(identifier: "../bad", newName: "ok")
        }
        await #expect(throws: ZDRTransportError.validationFailed(.invalidIdentifier("snapshot name"))) {
            _ = try await edgeTransport.renameCloudSandboxSnapshot(identifier: "snap-1", newName: "../bad")
        }
        await #expect(throws: ZDRTransportError.validationFailed(.invalidIdentifier("snapshot"))) {
            try await edgeTransport.deleteCloudSandboxSnapshot(identifier: "../bad")
        }
        await #expect(throws: ZDRTransportError.validationFailed(.invalidIdentifier("port"))) {
            try await edgeTransport.deleteCloudSandboxPort(identifier: "box-uuid-1", port: 49983)
        }

        // Unauthorized guards when signed out
        await edgeTransport.updateAPIKey(nil)
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.listCloudSandboxImages() }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.listCloudSandboxSnapshots() }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.getCloudSandbox(identifier: "box-uuid-1") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.createCloudSandbox(CloudSandboxCreateRequest(name: "a")) }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.patchCloudSandbox(identifier: "a", patch: CloudSandboxPatchRequest()) }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.renameCloudSandbox(identifier: "a", newName: "b") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.resizeCloudSandbox(identifier: "a", size: .m) }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.forkCloudSandbox(identifier: "a") }
        await #expect(throws: ZDRTransportError.unauthorized) { try await edgeTransport.deleteCloudSandbox(identifier: "a") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.fetchCloudSandboxStats(identifier: "a") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.fetchCloudSandboxLogs(identifier: "a") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.fetchCloudSandboxScreenshot(identifier: "a") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.listCloudSandboxPorts(identifier: "a") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.setCloudSandboxPort(identifier: "a", port: 80, access: .public) }
        await #expect(throws: ZDRTransportError.unauthorized) { try await edgeTransport.deleteCloudSandboxPort(identifier: "a", port: 80) }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.fetchCloudSandboxEgress(identifier: "a") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.updateCloudSandboxEgress(identifier: "a", policy: CloudSandboxEgressPolicy()) }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.createCloudSandboxSnapshot(identifier: "a") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await edgeTransport.renameCloudSandboxSnapshot(identifier: "a", newName: "b") }
        await #expect(throws: ZDRTransportError.unauthorized) { try await edgeTransport.deleteCloudSandboxSnapshot(identifier: "a") }

        // 5. Coordinator edge branches: refreshCloudSandboxes signed-out/disabled/401/rename-sync + stopped auto-start + /exec/stream 404 fallback + binary/truncated read + Plan-mode run_command block + new-file diff + write failure
        let coordEdgeID = "b13-coord-edge-\(UUID().uuidString)"
        let startCalls = B13Counter()
        let startShouldFail = B13Box<Bool>(false)
        let betaMode = B13Box<Int>(0) // 0=renamed sync, 1=disabled, 2=401
        let agentRound = B13Counter()
        Build13URLProtocol.register(id: coordEdgeID) { req in
            let url = req.url!
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let method = req.httpMethod ?? "GET"
            let path = url.path

            if path == "/v1/beta" {
                let m = betaMode.value
                if m == 1 { return .single(httpResp(url), Data(#"{"enabled":false}"#.utf8)) }
                if m == 2 { return .single(httpResp(url, status: 401), Data()) }
                return .single(httpResp(url), Data(#"{"member":true,"product":true,"enabled":true,"beta_only":true}"#.utf8))
            }
            if path == "/v1/boxes" && method == "GET" {
                return .single(httpResp(url), Data("{\"boxes\":[\(makeFullPublicBoxJSON(id: "box-stop", name: "synced-name", state: "stopped"))]}".utf8))
            }
            if path == "/v1/boxes/box-stop/start" && method == "POST" {
                startCalls.inc()
                if startShouldFail.value {
                    return .single(httpResp(url, status: 503), Data(#"{"code":"capacity_exhausted","error":"Full"}"#.utf8))
                }
                return .single(httpResp(url), Data(makeFullPublicBoxJSON(id: "box-stop", name: "synced-name", state: "running").utf8))
            }
            if path == "/v1/boxes/box-stop/exec/stream" && method == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: readBody(req)) as? [String: Any]) ?? [:]
                let cmd = body["command"] as? String ?? ""
                if cmd == "ls -la" {
                    // Trigger 404 -> seamless fallback to /exec!
                    return .single(httpResp(url, status: 404), Data(#"{"code":"not_found","error":"No stream"}"#.utf8))
                }
                // Stream stderr + error + huge >64KiB output + non-zero exit
                let bigChunk = String(repeating: "Z", count: 70_000)
                let sse = "event: stdout\ndata: {\"data\":\"\(bigChunk)\"}\n\nevent: stderr\ndata: {\"data\":\"warn-err\\n\"}\n\ndata: {\"error\":\"stream-warn\"}\n\nevent: exit\ndata: {\"exit_code\":2,\"timed_out\":true}\n\n"
                return .single(httpResp(url, headers: ["Content-Type": "text/event-stream"]), Data(sse.utf8))
            }
            if path == "/v1/boxes/box-stop/exec" && method == "POST" {
                return .single(httpResp(url), Data(#"{"exit_code":1,"stdout":"out-ok","stderr":"err-line"}"#.utf8))
            }
            if path == "/v1/boxes/box-stop/files" && method == "GET" {
                let fp = comps?.queryItems?.first(where: { $0.name == "path" })?.value ?? ""
                if fp == "/workspace/bin.png" {
                    let b64 = Data([0x00, 0x89, 0x50]).base64EncodedString()
                    return .single(httpResp(url), Data("{\"size\":3,\"offset\":0,\"bytes\":3,\"encoding\":\"base64\",\"content\":\"\(b64)\"}".utf8))
                }
                if fp == "/workspace/big.log" {
                    let payload = String(repeating: "L", count: 2048)
                    return .single(httpResp(url), Data("{\"size\":5000000,\"offset\":0,\"bytes\":2048,\"content\":\"\(payload)\"}".utf8))
                }
                return .single(httpResp(url, status: 404), Data()) // brand new file for write_file
            }
            if path == "/v1/boxes/box-stop/files" && method == "PUT" {
                return .single(httpResp(url, status: 500), Data(#"{"code":"disk_full","error":"No space"}"#.utf8))
            }
            if path == "/v1/chat/completions" {
                let r = agentRound.inc()
                let sse: String
                if r == 1 {
                    sse = """
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"e_ls","function":{"name":"run_command","arguments":"{\\"command\\":\\"ls -la\\"}"}}]}}]}
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"e_cat","function":{"name":"run_command","arguments":"{\\"command\\":\\"pwd\\"}"}}]}}]}
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":2,"id":"e_bin","function":{"name":"read_file","arguments":"{\\"path\\":\\"bin.png\\"}"}}]}}]}
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":3,"id":"e_trunc","function":{"name":"read_file","arguments":"{\\"path\\":\\"big.log\\"}"}}]}}]}
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":4,"id":"e_wr_fail","function":{"name":"write_file","arguments":"{\\"path\\":\\"brandnew.txt\\",\\"content\\":\\"hello\\"}"}}]}}]}
                    data: {"choices":[{"index":0,"finish_reason":"tool_calls"}]}
                    data: [DONE]

                    """
                } else if r == 2 {
                    sse = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Edge agent done.\"}}]}\ndata: [DONE]\n\n"
                } else if r == 3 {
                    // Plan mode blocking non-read-only run_command (`cargo build`)
                    sse = """
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"e_plan_cmd","function":{"name":"run_command","arguments":"{\\"command\\":\\"cargo build\\"}"}}]}}]}
                    data: {"choices":[{"index":0,"finish_reason":"tool_calls"}]}
                    data: [DONE]

                    """
                } else {
                    sse = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Plan cmd blocked.\"}}]}\ndata: [DONE]\n\n"
                }
                return .single(
                    httpResp(url, headers: ["Content-Type": "text/event-stream", "Cache-Control": "no-store", "X-Token-Retention": "zdr"]),
                    Data(sse.utf8)
                )
            }
            return .single(httpResp(url, status: 404), Data())
        }
        defer { Build13URLProtocol.unregister(id: coordEdgeID) }

        let coordCloud = try ZDRCloudTransport(
            apiKey: "zdr_b13_coord_edge_key_0123456789",
            session: Build13URLProtocol.makeSession(handlerID: coordEdgeID)
        )
        let suite = "sh.zdr.b13.coord.edge.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: coordCloud
        )

        // Signed-out refreshCloudSandboxes resets state cleanly
        await coord.refreshCloudSandboxes()
        #expect(coord.cloudBetaEnabled == false && coord.cloudSandboxes.isEmpty)

        // Signed-in refresh syncs renamed active sandbox target
        coord.cloudAuthState = .signedIn(email: "e@zdr.sh", accountName: "e", balanceEur: 10.0)
        await coord.selectTarget(.cloudSandbox(id: "box-stop", name: "old-name"))
        await coord.refreshCloudSandboxes()
        #expect(coord.activeTarget == .cloudSandbox(id: "box-stop", name: "synced-name"))

        // Auto-start failure on stopped sandbox sets bannerError and aborts cleanly
        startShouldFail.set(true)
        await coord.sendPrompt("Wake stopped box fail")
        var deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline && coord.isGenerating {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(startCalls.value == 1 && coord.bannerError != nil)
        coord.bannerError = nil

        // Auto-start success + 404 /exec fallback + huge streamed stderr/error + binary/truncated reads + write failure
        startShouldFail.set(false)
        await coord.sendPrompt("Run all edge tools")
        deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline && coord.pendingApproval == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(startCalls.value == 2)
        #expect(coord.pendingApproval?.toolName == "write_file")
        await coord.resolvePendingApproval(decision: .allowOnce)
        deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline && coord.isGenerating {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coord.messages.contains(where: { $0.text.contains("Edge agent done.") }))
        let allTools = coord.messages.flatMap(\.toolCalls)
        #expect(allTools.first(where: { $0.id == "e_ls" })?.output.contains("out-ok") == true)
        let eCatTool = allTools.first(where: { $0.id == "e_cat" })
        #expect((eCatTool?.output.utf8.count ?? 0) <= 66_000)
        #expect(eCatTool?.output.contains("warn-err") == true && eCatTool?.output.contains("stream-warn") == true && eCatTool?.isError == true)
        #expect(allTools.first(where: { $0.id == "e_bin" })?.output.contains("Binary file") == true)
        #expect(allTools.first(where: { $0.id == "e_wr_fail" })?.isError == true)

        // Plan mode blocks non-read-only run_command without prompting
        coord.executionMode = .plan
        await coord.sendPrompt("Build in plan mode")
        deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline && coord.isGenerating {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coord.messages.flatMap(\.toolCalls).first(where: { $0.id == "e_plan_cmd" })?.summary == "Blocked")

        // listCloudSandboxDirectory error & invalid path + suspended auto-resume failure rollback
        await #expect(throws: ZDRTransportError.validationFailed(.invalidIdentifier("path"))) {
            _ = try await coord.listCloudSandboxDirectory(identifier: "box-stop", directory: "../bad")
        }
        do {
            _ = try await coord.listCloudSandboxDirectory(identifier: "box-stop", directory: "/workspace")
            Issue.record("Expected ls_failed on exit_code 1")
        } catch let err as ZDRTransportError {
            if case .commandRejected(let code, _) = err { #expect(code == "ls_failed") }
        }

        // Suspended box auto-resume failure rolls optimistic state back cleanly to "suspended"
        coord.cloudSandboxes = [CloudSandboxSummary(id: "box-susp-fail", name: "susp-fail", state: "suspended")]
        await coord.selectTarget(.cloudSandbox(id: "box-susp-fail", name: "susp-fail"))
        coord.bannerError = nil
        await coord.sendPrompt("Wake suspended fail")
        deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline && coord.isGenerating {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coord.cloudSandbox(forIdentifier: "box-susp-fail")?.state == "suspended")
        #expect(coord.bannerError != nil)

        // refreshCloudSandboxes disabled & 401 unauthorized branches
        betaMode.set(1)
        await coord.refreshCloudSandboxes()
        #expect(coord.cloudBetaEnabled == false && coord.cloudSandboxes.isEmpty)
        betaMode.set(2)
        await coord.refreshCloudSandboxes()
        #expect(coord.bannerError?.kind == .unauthorized)
    }
}
