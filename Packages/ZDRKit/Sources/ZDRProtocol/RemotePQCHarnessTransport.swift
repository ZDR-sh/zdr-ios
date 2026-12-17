import CryptoKit
import Foundation
import Network
import os
import ZDRCrypto

// MARK: - Connection Preference & Carrier Abstraction

public enum RemoteConnectionPreference: String, Codable, Sendable, CaseIterable, Hashable {
    case automatic
    case relayOnly = "relay-only"

    public static var privateRelayOnly: RemoteConnectionPreference { .relayOnly }

    public var displayName: String {
        switch self {
        case .automatic: "Automatic"
        case .relayOnly: "Private relay only"
        }
    }
}

public typealias PairedHarnessConnectionPreference = RemoteConnectionPreference

public enum RemoteSocketMessage: Sendable, Equatable {
    case text(String)
    case binary(Data)
}

public protocol RemoteWebSocketLink: Sendable {
    func send(_ message: RemoteSocketMessage) async throws
    func receive() async throws -> RemoteSocketMessage
    func close() async
}

public struct RemoteCarrierCandidate: Sendable, Equatable {
    public let mode: HarnessTransportMode
    public let url: URL
    public let bearerToken: String?
    public let requiresTLS13: Bool
    public let connectBudgetSeconds: TimeInterval

    public init(
        mode: HarnessTransportMode,
        url: URL,
        bearerToken: String? = nil,
        requiresTLS13: Bool = false,
        connectBudgetSeconds: TimeInterval = 2.5
    ) {
        self.mode = mode
        self.url = url
        self.bearerToken = bearerToken
        self.requiresTLS13 = requiresTLS13
        self.connectBudgetSeconds = connectBudgetSeconds
    }
}

public protocol RemoteWebSocketConnector: Sendable {
    func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink
}

// MARK: - Network Path Monitoring (`NWPathMonitor`)

public struct RemoteNetworkPathSnapshot: Sendable, Equatable {
    public let isSatisfied: Bool
    public let usesWiFi: Bool
    public let usesCellular: Bool
    public let usesWiredEthernet: Bool
    public let interfaceSignature: String

    public init(
        isSatisfied: Bool,
        usesWiFi: Bool = false,
        usesCellular: Bool = false,
        usesWiredEthernet: Bool = false
    ) {
        self.isSatisfied = isSatisfied
        self.usesWiFi = usesWiFi
        self.usesCellular = usesCellular
        self.usesWiredEthernet = usesWiredEthernet
        var parts: [String] = [isSatisfied ? "satisfied" : "unsatisfied"]
        if usesWiFi { parts.append("wifi") }
        if usesCellular { parts.append("cellular") }
        if usesWiredEthernet { parts.append("wired") }
        self.interfaceSignature = parts.joined(separator: ":")
    }
}

public protocol RemoteNetworkPathMonitoring: Sendable {
    var pathStream: AsyncStream<RemoteNetworkPathSnapshot> { get }
    func start()
    func stop()
}

public final class NWRemoteNetworkPathMonitor: RemoteNetworkPathMonitoring, @unchecked Sendable {
    public let pathStream: AsyncStream<RemoteNetworkPathSnapshot>

    private let continuation: AsyncStream<RemoteNetworkPathSnapshot>.Continuation
    private let queue = DispatchQueue(label: "sh.zdr.ios.remote-network-monitor", qos: .utility)
    private let lock = NSLock()
    private var monitor: NWPathMonitor?

    public init() {
        let (stream, cont) = AsyncStream<RemoteNetworkPathSnapshot>.makeStream()
        self.pathStream = stream
        self.continuation = cont
    }

    deinit {
        stop()
        continuation.finish()
    }

    public func start() {
        lock.lock()
        guard monitor == nil else {
            lock.unlock()
            return
        }
        let nwMonitor = NWPathMonitor()
        self.monitor = nwMonitor
        lock.unlock()

        let cont = self.continuation
        nwMonitor.pathUpdateHandler = { path in
            let snapshot = RemoteNetworkPathSnapshot(
                isSatisfied: path.status == .satisfied,
                usesWiFi: path.usesInterfaceType(.wifi),
                usesCellular: path.usesInterfaceType(.cellular),
                usesWiredEthernet: path.usesInterfaceType(.wiredEthernet)
            )
            cont.yield(snapshot)
        }
        nwMonitor.start(queue: queue)
    }

    public func stop() {
        lock.lock()
        let active = monitor
        monitor = nil
        lock.unlock()
        active?.cancel()
    }
}

// MARK: - Production URLSession WebSocket Connector

internal final class URLSessionRemoteWebSocketLink: RemoteWebSocketLink, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let session: URLSession
    private let ownsSession: Bool
    private let closeLock = NSLock()
    private var isClosed = false

    init(task: URLSessionWebSocketTask, session: URLSession, ownsSession: Bool) {
        self.task = task
        self.session = session
        self.ownsSession = ownsSession
    }

    deinit {
        closeSyncIfNeeded()
    }

    func send(_ message: RemoteSocketMessage) async throws {
        let wsMessage: URLSessionWebSocketTask.Message
        switch message {
        case .text(let str):
            wsMessage = .string(str)
        case .binary(let data):
            wsMessage = .data(data)
        }
        do {
            try await task.send(wsMessage)
        } catch {
            throw mapTaskError(error)
        }
    }

    func receive() async throws -> RemoteSocketMessage {
        do {
            let msg = try await task.receive()
            switch msg {
            case .string(let str):
                return .text(str)
            case .data(let data):
                return .binary(data)
            @unknown default:
                throw ZDRTransportError.protocolViolation
            }
        } catch let err as ZDRTransportError {
            throw err
        } catch {
            throw mapTaskError(error)
        }
    }

    func close() async {
        closeSyncIfNeeded()
    }

    private func closeSyncIfNeeded() {
        let shouldClose = closeLock.withLock { () -> Bool in
            guard !isClosed else { return false }
            isClosed = true
            return true
        }
        guard shouldClose else { return }
        task.cancel(with: .normalClosure, reason: nil)
        if ownsSession {
            session.invalidateAndCancel()
        }
    }

    internal func mapTaskError(_ error: Error) -> ZDRTransportError {
        if let http = task.response as? HTTPURLResponse {
            switch http.statusCode {
            case 401, 403:
                return .unauthorized
            case 429:
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init) ?? 5
                return .rateLimited(retryAfterSeconds: retryAfter)
            case 500...599:
                return .serverError(statusCode: http.statusCode)
            default:
                break
            }
        }
        if let urlError = error as? URLError, urlError.code == .timedOut {
            return .timeout
        }
        return .networkFailure(error.localizedDescription)
    }
}

public final class URLSessionRemoteWebSocketConnector: RemoteWebSocketConnector, Sendable {
    /// Long-lived WebSocket resource timeout (7 days) so iOS URLSession does not kill active tunnels at 5m.
    private static let longLivedResourceTimeoutSeconds: TimeInterval = 86_400 * 7

    private struct SessionPool: Sendable {
        var tls13Session: URLSession?
        var localSession: URLSession?
    }

    private let poolLock = OSAllocatedUnfairLock<SessionPool>(initialState: SessionPool())

    public init() {}

    deinit {
        invalidateSessions()
    }

    /// Invalidates any pooled ephemeral WebSocket sessions (for clean disconnect / Burn teardown).
    public func invalidateSessions() {
        let (tls, local) = poolLock.withLock { pool -> (URLSession?, URLSession?) in
            let old = (pool.tls13Session, pool.localSession)
            pool.tls13Session = nil
            pool.localSession = nil
            return old
        }
        tls?.invalidateAndCancel()
        local?.invalidateAndCancel()
    }

    internal static func makeSession(for candidate: RemoteCarrierCandidate) -> URLSession {
        let enforceTLS13 = candidate.requiresTLS13 || candidate.url.scheme?.lowercased() == "wss"
        return enforceTLS13
            ? ZDRURLSessionFactory.makeEphemeralTLS13Session(
                timeoutIntervalForRequest: candidate.connectBudgetSeconds,
                timeoutIntervalForResource: Self.longLivedResourceTimeoutSeconds
            )
            : ZDRURLSessionFactory.makeLocalEphemeralSession(
                timeoutIntervalForRequest: candidate.connectBudgetSeconds,
                timeoutIntervalForResource: Self.longLivedResourceTimeoutSeconds
            )
    }

    private func sharedSession(for candidate: RemoteCarrierCandidate) -> URLSession {
        let enforceTLS13 = candidate.requiresTLS13 || candidate.url.scheme?.lowercased() == "wss"
        return poolLock.withLock { pool in
            if enforceTLS13 {
                if let existing = pool.tls13Session {
                    return existing
                }
                let created = ZDRURLSessionFactory.makeEphemeralTLS13Session(
                    timeoutIntervalForRequest: max(candidate.connectBudgetSeconds, 10.0),
                    timeoutIntervalForResource: Self.longLivedResourceTimeoutSeconds
                )
                pool.tls13Session = created
                return created
            } else {
                if let existing = pool.localSession {
                    return existing
                }
                let created = ZDRURLSessionFactory.makeLocalEphemeralSession(
                    timeoutIntervalForRequest: max(candidate.connectBudgetSeconds, 10.0),
                    timeoutIntervalForResource: Self.longLivedResourceTimeoutSeconds
                )
                pool.localSession = created
                return created
            }
        }
    }

    public func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink {
        if candidate.requiresTLS13 {
            guard candidate.url.scheme?.lowercased() == "wss",
                  candidate.url.host?.lowercased() == "api.zdr.sh" else {
                throw ZDRTransportError.insecureTransportBlocked
            }
        }

        let session = sharedSession(for: candidate)

        var request = URLRequest(url: candidate.url)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = candidate.connectBudgetSeconds
        if let token = candidate.bearerToken, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        // Omit Origin on native iOS requests.
        request.setValue(nil, forHTTPHeaderField: "Origin")

        let wsTask = session.webSocketTask(with: request)
        wsTask.maximumMessageSize = ZDRRemoteConstants.maxFrameBytes + 4096
        wsTask.resume()
        return URLSessionRemoteWebSocketLink(task: wsTask, session: session, ownsSession: false)
    }
}

// MARK: - Mode B: RemotePQCHarnessTransport (`zdr-remote/v1`)

public actor RemotePQCHarnessTransport: HarnessTransport {
    private static let maxSeenEventKeys = 4096
    public static let defaultKeepaliveIntervalSeconds: TimeInterval = 25.0
    public static let defaultKeepalivePongTimeoutSeconds: TimeInterval = 12.0
    public static let defaultReconnectBackoffSeconds: [TimeInterval] = [1.0, 2.0, 4.0, 8.0, 15.0]
    public static let defaultReconnectJitterFraction: Double = 0.15
    public static let defaultHappyEyeballsHeadStartSeconds: TimeInterval = 0.35
    private static let handshakeTimeoutSeconds: TimeInterval = 8.0
    private static let commandTimeoutSeconds: UInt64 = 120

    public nonisolated let stateStream: AsyncStream<TransportConnectionState>
    public nonisolated let eventStream: AsyncThrowingStream<ServerEvent, Error>

    private let pairedHarness: PairedHarnessRecord
    private let identityStore: DeviceIdentityStore
    private let bonjourEndpointHint: String?
    private let cloudAPIKey: String?
    private let connectionPreference: RemoteConnectionPreference
    private let allowLoopbackForTesting: Bool
    private let connector: any RemoteWebSocketConnector
    private let keepaliveIntervalSeconds: TimeInterval
    private let keepalivePongTimeoutSeconds: TimeInterval
    private let reconnectBackoffSeconds: [TimeInterval]
    private let reconnectJitterFraction: Double
    private let autoReconnectEnabled: Bool
    private let maxReconnectAttempts: Int?
    private let happyEyeballsHeadStartSeconds: TimeInterval
    private let nowProvider: @Sendable () -> Date
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private let stateContinuation: AsyncStream<TransportConnectionState>.Continuation
    private let eventContinuation: AsyncThrowingStream<ServerEvent, Error>.Continuation

    private let modeBox: LockedModeBox
    private var activeLink: (any RemoteWebSocketLink)?
    private var activeDeviceID: String?
    private var session: XWingSession?
    private var rekeyInFlight = false
    private var linkGeneration: UInt64 = 0
    private var isExplicitlyDisconnected = false
    private var isPermanentlyStopped = false
    private var receiveTask: Task<Void, Never>?
    private var keepaliveTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private var resumeTask: Task<Void, Never>?
    private var reconnectWakeupContinuation: CheckedContinuation<Bool, Never>?
    private var nextPongWaiterID: UInt64 = 0
    private var pendingPongWaiters: [UInt64: CheckedContinuation<Bool, Never>] = [:]
    private var pongCount: UInt64 = 0
    private var pendingReplies: [String: CheckedContinuation<ServerEvent, Error>] = [:]
    private var durableEventDedup = DurableEventDedupRingBuffer(capacity: RemotePQCHarnessTransport.maxSeenEventKeys)
    private var lastReceivedEventSeq: UInt64?
    private var lastPongAt: Date?
    private var lastNetworkSignature: String?

    public nonisolated var mode: HarnessTransportMode {
        modeBox.current
    }

    public init(
        pairedHarness: PairedHarnessRecord,
        identityStore: DeviceIdentityStore,
        bonjourEndpointHint: String? = nil,
        cloudAPIKey: String? = nil,
        connectionPreference: RemoteConnectionPreference = .automatic,
        connector: any RemoteWebSocketConnector = URLSessionRemoteWebSocketConnector(),
        allowLoopbackForTesting: Bool = false,
        keepaliveIntervalSeconds: TimeInterval = RemotePQCHarnessTransport.defaultKeepaliveIntervalSeconds,
        keepalivePongTimeoutSeconds: TimeInterval = RemotePQCHarnessTransport.defaultKeepalivePongTimeoutSeconds,
        reconnectBackoffSeconds: [TimeInterval] = RemotePQCHarnessTransport.defaultReconnectBackoffSeconds,
        reconnectJitterFraction: Double = RemotePQCHarnessTransport.defaultReconnectJitterFraction,
        autoReconnectEnabled: Bool = true,
        maxReconnectAttempts: Int? = nil,
        happyEyeballsHeadStartSeconds: TimeInterval = RemotePQCHarnessTransport.defaultHappyEyeballsHeadStartSeconds,
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.pairedHarness = pairedHarness
        self.identityStore = identityStore
        self.bonjourEndpointHint = bonjourEndpointHint
        self.cloudAPIKey = cloudAPIKey
        self.connectionPreference = connectionPreference
        self.connector = connector
        self.allowLoopbackForTesting = allowLoopbackForTesting
        self.keepaliveIntervalSeconds = max(0.01, keepaliveIntervalSeconds)
        self.keepalivePongTimeoutSeconds = max(0.01, keepalivePongTimeoutSeconds)
        self.reconnectBackoffSeconds = reconnectBackoffSeconds.isEmpty
            ? Self.defaultReconnectBackoffSeconds
            : reconnectBackoffSeconds
        self.reconnectJitterFraction = min(max(0.0, reconnectJitterFraction), 0.5)
        self.autoReconnectEnabled = autoReconnectEnabled
        self.maxReconnectAttempts = maxReconnectAttempts
        self.happyEyeballsHeadStartSeconds = max(0.01, happyEyeballsHeadStartSeconds)
        self.nowProvider = nowProvider

        let initialMode: HarnessTransportMode
        if connectionPreference == .automatic,
           let lan = bonjourEndpointHint ?? pairedHarness.lanHint {
            initialMode = Self.classifyDirectMode(harnessID: pairedHarness.harnessID, endpoint: lan)
        } else {
            initialMode = .remoteBlindRelay(harnessID: pairedHarness.harnessID, roomID: "")
        }
        self.modeBox = LockedModeBox(initialMode)

        let (sStream, sCont) = AsyncStream<TransportConnectionState>.makeStream()
        let (eStream, eCont) = AsyncThrowingStream<ServerEvent, Error>.makeStream()
        self.stateStream = sStream
        self.stateContinuation = sCont
        self.eventStream = eStream
        self.eventContinuation = eCont
    }

    deinit {
        receiveTask?.cancel()
        keepaliveTask?.cancel()
        reconnectTask?.cancel()
        probeTask?.cancel()
        resumeTask?.cancel()
        for (_, cont) in pendingPongWaiters {
            cont.resume(returning: false)
        }
        reconnectWakeupContinuation?.resume(returning: false)
        for (_, cont) in pendingReplies {
            cont.resume(throwing: ZDRTransportError.notConnected)
        }
        var oldSession = session
        session = nil
        oldSession?.zeroizeKeys()
        if let link = activeLink {
            Task.detached(priority: .utility) {
                await link.close()
            }
        }
        eventContinuation.finish()
        stateContinuation.finish()
    }

    /// Computes ordered failover candidates:
    /// - `.automatic`: 1) Bonjour LAN -> 2) Saved LAN/Tailscale -> 3) Blind Relay (authenticated when signed in, anonymous otherwise).
    /// - `.privateRelayOnly` (`.relayOnly`): ONLY Blind Relay (`wss://api.zdr.sh/v1/remote/relay`), zero LAN traffic.
    public func buildCarrierCandidates(deviceID: String) -> [RemoteCarrierCandidate] {
        var candidates: [RemoteCarrierCandidate] = []
        var seenDirect: Set<String> = []

        if connectionPreference == .automatic {
            if let bonjour = bonjourEndpointHint,
               PairingQRParser.isAllowedLocalEndpoint(bonjour, allowLoopback: allowLoopbackForTesting),
               let url = Self.makeDirectWebSocketURL(endpoint: bonjour) {
                seenDirect.insert(bonjour)
                candidates.append(
                    RemoteCarrierCandidate(
                        mode: .remoteLAN(harnessID: pairedHarness.harnessID, endpoint: bonjour),
                        url: url,
                        bearerToken: nil,
                        requiresTLS13: false,
                        connectBudgetSeconds: 2.0
                    )
                )
            }

            if let hint = pairedHarness.lanHint,
               !seenDirect.contains(hint),
               PairingQRParser.isAllowedLocalEndpoint(hint, allowLoopback: allowLoopbackForTesting),
               let url = Self.makeDirectWebSocketURL(endpoint: hint) {
                candidates.append(
                    RemoteCarrierCandidate(
                        mode: Self.classifyDirectMode(harnessID: pairedHarness.harnessID, endpoint: hint),
                        url: url,
                        bearerToken: nil,
                        requiresTLS13: false,
                        connectBudgetSeconds: 2.5
                    )
                )
            }
        }

        if pairedHarness.relayAccountBound {
            let trimmedKey = cloudAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveBearer = (trimmedKey?.isEmpty == false) ? trimmedKey : nil
            let roomID = pairedHarness.relayRoomID(forDeviceID: deviceID)
            if let relayURL = Self.makeRelayWebSocketURL(roomID: roomID, role: "client") {
                candidates.append(
                    RemoteCarrierCandidate(
                        mode: .remoteBlindRelay(harnessID: pairedHarness.harnessID, roomID: roomID),
                        url: relayURL,
                        bearerToken: effectiveBearer,
                        requiresTLS13: true,
                        connectBudgetSeconds: 6.0
                    )
                )
            }
        }

        return candidates
    }

    public func connect() async throws {
        isExplicitlyDisconnected = false
        isPermanentlyStopped = false
        reconnectTask?.cancel()
        reconnectTask = nil
        probeTask?.cancel()
        probeTask = nil
        resumeTask?.cancel()
        resumeTask = nil
        cancelReconnectWaiter()

        transition(to: .connecting)

        let identity: any DeviceSigningIdentity
        do {
            identity = try await identityStore.loadOrCreateIdentity()
        } catch {
            let err = ZDRTransportError.handshakeFailed
            transition(to: .failed(err))
            throw err
        }

        let candidates = buildCarrierCandidates(deviceID: identity.deviceID)
        guard !candidates.isEmpty else {
            let err = ZDRTransportError.notConnected
            transition(to: .failed(err))
            throw err
        }

        do {
            let result = try await dialFirstCandidate(candidates: candidates, identity: identity)
            self.linkGeneration &+= 1
            let generation = self.linkGeneration
            self.activeLink = result.link
            self.activeDeviceID = identity.deviceID
            self.session = result.session
            self.modeBox.set(result.mode)
            self.lastPongAt = Date()
            self.rekeyInFlight = false
            if let seq = result.readyEnvelopeSeq {
                self.recordReceivedEventSeq(seq)
            }

            transition(to: .connected(serverVersion: result.serverVersion, zdrEnforced: true))
            eventContinuation.yield(result.readyEvent)

            startBackgroundTasks(link: result.link, generation: generation)
        } catch {
            let mapped = (error as? ZDRTransportError) ?? .networkFailure(error.localizedDescription)
            if Self.isTerminalError(mapped) {
                isPermanentlyStopped = true
            }
            transition(to: .failed(mapped))
            throw mapped
        }
    }

    public func disconnect() async {
        isExplicitlyDisconnected = true
        linkGeneration &+= 1

        reconnectTask?.cancel()
        reconnectTask = nil
        probeTask?.cancel()
        probeTask = nil
        resumeTask?.cancel()
        resumeTask = nil
        cancelReconnectWaiter()
        resolveAllPendingPongs(received: false)

        receiveTask?.cancel()
        receiveTask = nil
        keepaliveTask?.cancel()
        keepaliveTask = nil

        if let link = activeLink, var currentSession = session {
            // Clear stored reference BEFORE zeroizeKeys() so CoW refcount is 1 for in-place wipe.
            session = nil
            if let closeFrame = try? currentSession.seal(
                frameType: .sessionClose,
                plaintext: Data("client-disconnect".utf8)
            ) {
                try? await link.send(.binary(closeFrame))
            }
            currentSession.zeroizeKeys()
        } else {
            var oldSession = session
            session = nil
            oldSession?.zeroizeKeys()
        }
        activeDeviceID = nil

        if let link = activeLink {
            activeLink = nil
            await link.close()
        }

        failAllPendingReplies(with: ZDRTransportError.notConnected)
        durableEventDedup.removeAll()
        lastReceivedEventSeq = nil
        rekeyInFlight = false

        transition(to: .disconnected)
        eventContinuation.finish()
        stateContinuation.finish()
    }

    public func send(
        _ command: ClientCommand,
        requestID: String = ZDRBrandedID.makeRequestID()
    ) async throws -> ServerEvent {
        let envelope = RemoteCommandEnvelope(requestID: requestID, command: command)
        do {
            try envelope.validateBounds()
        } catch let err as WireValidationError {
            throw ZDRTransportError.validationFailed(err)
        }

        guard let link = activeLink, session != nil else {
            throw ZDRTransportError.notConnected
        }

        // Proactively rotate session keys before soft limits are crossed.
        let now = nowProvider()
        if let currentSession = session, currentSession.needsRekey(now: now), !rekeyInFlight {
            try await initiateRekeyLocked(link: link)
        }

        let payload = try encoder.encode(envelope)
        guard payload.count <= ZDRRemoteConstants.maxPlaintextBytes else {
            throw ZDRTransportError.frameTooLarge
        }

        let sealedFrame: Data
        do {
            guard var currentSession = session else {
                throw ZDRTransportError.notConnected
            }
            sealedFrame = try currentSession.seal(frameType: .commandEnvelope, plaintext: payload, now: now)
            session = currentSession
        } catch let err as ZDRCryptoError {
            throw mapCryptoError(err)
        }

        return try await withThrowingTaskGroup(of: ServerEvent.self) { group in
            group.addTask {
                try await self.sendAndAwaitReply(
                    requestID: requestID,
                    frame: sealedFrame,
                    link: link
                )
            }
            group.addTask {
                try await Task.sleep(nanoseconds: Self.commandTimeoutSeconds * 1_000_000_000)
                throw ZDRTransportError.timeout
            }
            guard let result = try await group.next() else {
                throw ZDRTransportError.timeout
            }
            group.cancelAll()
            return result
        }
    }

    /// Manually triggers an in-session PQC key rotation (`RekeyRequest`, `0x04`).
    public func triggerRekey() async throws {
        guard let link = activeLink, session != nil else {
            throw ZDRTransportError.notConnected
        }
        try await initiateRekeyLocked(link: link)
    }

    /// Sends an ML-DSA-65 signed `RevokePairing` (`0x09`) frame if connected, zeroizes session keys,
    /// stops any auto-reconnect permanently, and closes the connection immediately.
    public func sendRevokePairing() async throws {
        isExplicitlyDisconnected = true
        isPermanentlyStopped = true
        linkGeneration &+= 1

        reconnectTask?.cancel()
        reconnectTask = nil
        probeTask?.cancel()
        probeTask = nil
        resumeTask?.cancel()
        resumeTask = nil
        cancelReconnectWaiter()
        resolveAllPendingPongs(received: false)

        let identity = try await identityStore.loadOrCreateIdentity()
        let revokeMsg = try RevokePairingMessage.createSigned(
            harnessID: pairedHarness.harnessID,
            identity: identity
        )
        let payload = try encoder.encode(revokeMsg)

        // Clear stored references BEFORE zeroizeKeys() so CoW refcount is 1 for in-place wipe.
        let link = activeLink
        var currentSession = session
        activeLink = nil
        session = nil
        if let link, var activeSession = currentSession {
            if let frame = try? activeSession.seal(frameType: .revokePairing, plaintext: payload) {
                try? await link.send(.binary(frame))
            }
            activeSession.zeroizeKeys()
            currentSession = nil
        } else {
            currentSession?.zeroizeKeys()
        }
        await link?.close()
        activeDeviceID = nil

        receiveTask?.cancel()
        receiveTask = nil
        keepaliveTask?.cancel()
        keepaliveTask = nil
        failAllPendingReplies(with: ZDRTransportError.peerRevoked)
        transition(to: .disconnected)
    }

    /// Notifies the transport of an `NWPathMonitor` network transition (e.g., Wi-Fi <-> 5G or offline -> online).
    public func handleNetworkPathChange(_ snapshot: RemoteNetworkPathSnapshot) async {
        let previous = lastNetworkSignature
        lastNetworkSignature = snapshot.interfaceSignature

        guard !isExplicitlyDisconnected, !isPermanentlyStopped else { return }

        // If waiting in reconnect backoff and a viable path returned, wake immediately.
        if snapshot.isSatisfied, reconnectTask != nil {
            wakeReconnectWaiter()
            return
        }

        // Ignore the initial baseline path or no-op updates.
        guard let previous, previous != snapshot.interfaceSignature else { return }
        guard let link = activeLink else { return }
        let generation = linkGeneration

        if !snapshot.isSatisfied {
            await handleLinkLoss(
                error: .networkFailure("Network connection lost."),
                generation: generation
            )
            return
        }

        // Leaving Wi-Fi onto cellular invalidates direct LAN links immediately -> fail over to Blind Relay.
        if case .remoteLAN = modeBox.current, !snapshot.usesWiFi && snapshot.usesCellular {
            await handleLinkLoss(
                error: .networkFailure("Network switched from Wi-Fi to cellular."),
                generation: generation
            )
            return
        }

        // Otherwise send an immediate short-timeout keepalive probe to verify the active socket.
        // Single-flight probe so rapid path flaps never cancel an active keepalive waiter.
        if probeTask == nil {
            let probeTimeout = min(keepalivePongTimeoutSeconds, 4.0)
            probeTask = Task { [weak self] in
                defer {
                    Task { [weak self] in
                        await self?.clearProbeTask(forGeneration: generation)
                    }
                }
                _ = await self?.performKeepaliveProbe(
                    link: link,
                    generation: generation,
                    pongTimeoutSeconds: probeTimeout
                )
            }
        }
    }

    /// Current epoch number for telemetry/testing (never shown in UI).
    public func currentEpoch() -> UInt32? {
        session?.currentEpoch
    }

    public func lastKeepalivePong() -> Date? {
        lastPongAt
    }

    /// Highest monotonic `RemoteEventEnvelope.seq` received on this connection for gapless resume.
    public func lastReceivedSequence() -> UInt64? {
        lastReceivedEventSeq
    }

    private func recordReceivedEventSeq(_ seq: UInt64) {
        if let existing = lastReceivedEventSeq {
            lastReceivedEventSeq = max(existing, seq)
        } else {
            lastReceivedEventSeq = seq
        }
    }

    // MARK: - Candidate Dialing & Handshake

    private struct DialResult: Sendable {
        let link: any RemoteWebSocketLink
        var session: XWingSession
        let readyEvent: ServerEvent
        let readyEnvelopeSeq: UInt64?
        let mode: HarnessTransportMode
        let serverVersion: String
    }

    private enum HappyEyeballsOutcome: Sendable {
        case connected(index: Int, DialResult)
        case failed(index: Int, ZDRTransportError)
        case headStartElapsed
    }

    internal nonisolated static func mapDialTaskError(_ error: Error) -> ZDRTransportError {
        if let err = error as? ZDRTransportError {
            return err
        }
        if error is CancellationError {
            return .timeout
        }
        return .networkFailure(error.localizedDescription)
    }

    /// Happy-Eyeballs staggered race (`P1.7`): dials LAN first, launches Blind Relay fallback after
    /// `happyEyeballsHeadStartSeconds` (default 350ms) or immediately on fast LAN failure, and cancels
    /// + cleanly closes/zeroizes whichever leg loses the race.
    private func dialFirstCandidate(
        candidates: [RemoteCarrierCandidate],
        identity: any DeviceSigningIdentity
    ) async throws -> DialResult {
        guard let primary = candidates.first else {
            throw ZDRTransportError.handshakeFailed
        }

        // Single candidate or relay-first: dial sequentially without overhead.
        if candidates.count == 1 || primary.requiresTLS13 {
            return try await dialCandidatesSequentially(candidates, identity: identity)
        }

        let fallbacks = Array(candidates.dropFirst())
        let headStartNs = UInt64(happyEyeballsHeadStartSeconds * 1_000_000_000)
        let primaryRespondedLock = OSAllocatedUnfairLock<Bool>(initialState: false)

        let outcome: Result<DialResult, ZDRTransportError> = await withTaskGroup(of: HappyEyeballsOutcome.self) { group in
            // Leg 0: direct LAN/Tailscale candidate starts immediately.
            group.addTask {
                let budget = primary.connectBudgetSeconds
                do {
                    let result = try await self.dialAndVerifyCandidate(
                        primary,
                        identity: identity,
                        handshakeTimeoutSeconds: budget,
                        onServerHelloReceived: {
                            primaryRespondedLock.withLock { $0 = true }
                        }
                    )
                    return .connected(index: 0, result)
                } catch {
                    return .failed(index: 0, Self.mapDialTaskError(error))
                }
            }

            // Head-start timer: launches fallback leg if LAN hasn't received ServerHello within head-start window.
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: headStartNs)
                } catch {
                    return .failed(index: -1, .timeout)
                }
                return .headStartElapsed
            }

            var fallbacksStarted = false
            var winner: DialResult?
            var terminalError: ZDRTransportError?
            var lastError: ZDRTransportError = .handshakeFailed

            func launchFallbacksIfNeeded() {
                guard !fallbacksStarted, winner == nil else { return }
                fallbacksStarted = true
                group.addTask {
                    do {
                        let result = try await self.dialCandidatesSequentially(fallbacks, identity: identity)
                        return .connected(index: 1, result)
                    } catch {
                        return .failed(index: 1, Self.mapDialTaskError(error))
                    }
                }
            }

            while let outcome = await group.next() {
                switch outcome {
                case .connected(_, var result):
                    if winner == nil {
                        winner = result
                        group.cancelAll()
                    } else {
                        // Losing leg completed right as we canceled: zeroize PQC keys & close socket immediately.
                        result.session.zeroizeKeys()
                        await result.link.close()
                    }

                case .headStartElapsed:
                    // Only launch Relay if LAN has not yet answered with ServerHello.
                    if !primaryRespondedLock.withLock({ $0 }) {
                        launchFallbacksIfNeeded()
                    }

                case .failed(let idx, let err):
                    if idx < 0 { continue }
                    lastError = err
                    if Self.isTerminalError(err) {
                        terminalError = err
                        if idx == 0 && !fallbacksStarted {
                            group.cancelAll()
                            break
                        }
                    }
                    if idx == 0 {
                        // LAN failed fast before head-start elapsed: kick off Relay immediately!
                        launchFallbacksIfNeeded()
                    }
                }
            }

            if let winner {
                return .success(winner)
            }
            if let terminalError {
                return .failure(terminalError)
            }
            return .failure(lastError)
        }
        return try outcome.get()
    }

    private func dialCandidatesSequentially(
        _ candidates: [RemoteCarrierCandidate],
        identity: any DeviceSigningIdentity
    ) async throws -> DialResult {
        var lastError: ZDRTransportError = .handshakeFailed

        for (index, candidate) in candidates.enumerated() {
            let hasFallback = index < candidates.count - 1
            let handshakeBudget: TimeInterval = hasFallback && !candidate.requiresTLS13
                ? candidate.connectBudgetSeconds
                : max(candidate.connectBudgetSeconds, Self.handshakeTimeoutSeconds)

            do {
                return try await dialAndVerifyCandidate(
                    candidate,
                    identity: identity,
                    handshakeTimeoutSeconds: handshakeBudget
                )
            } catch let err as ZDRTransportError {
                lastError = err
                if Self.isTerminalError(err) {
                    throw err
                }
            } catch {
                lastError = .networkFailure(error.localizedDescription)
            }
        }

        throw lastError
    }

    private func dialAndVerifyCandidate(
        _ candidate: RemoteCarrierCandidate,
        identity: any DeviceSigningIdentity,
        handshakeTimeoutSeconds: TimeInterval,
        onServerHelloReceived: (@Sendable () -> Void)? = nil
    ) async throws -> DialResult {
        let (link, establishedSession, readyEvent, readySeq) = try await connectCandidate(
            candidate,
            identity: identity,
            handshakeTimeoutSeconds: handshakeTimeoutSeconds,
            onServerHelloReceived: onServerHelloReceived
        )
        guard case .ready(let serverVersion, _, let zdrEnforced) = readyEvent else {
            var sess = establishedSession
            sess.zeroizeKeys()
            await link.close()
            throw ZDRTransportError.protocolViolation
        }
        guard zdrEnforced else {
            var sess = establishedSession
            sess.zeroizeKeys()
            await link.close()
            throw ZDRTransportError.zdrRetentionUnverified
        }
        return DialResult(
            link: link,
            session: establishedSession,
            readyEvent: readyEvent,
            readyEnvelopeSeq: readySeq,
            mode: candidate.mode,
            serverVersion: serverVersion
        )
    }

    private func connectCandidate(
        _ candidate: RemoteCarrierCandidate,
        identity: any DeviceSigningIdentity,
        handshakeTimeoutSeconds: TimeInterval,
        onServerHelloReceived: (@Sendable () -> Void)? = nil
    ) async throws -> (any RemoteWebSocketLink, XWingSession, ServerEvent, UInt64?) {
        let link = try await withTimeout(seconds: candidate.connectBudgetSeconds) {
            try await self.connector.connect(to: candidate)
        }

        do {
            transition(to: .handshaking)

            let (clientHello, handshakeStart) = try XWingClientHandshake.start(
                identity: identity,
                pairedHarness: pairedHarness
            )
            var handshake = handshakeStart

            let helloData = try encoder.encode(clientHello)
            guard let helloJSON = String(data: helloData, encoding: .utf8) else {
                throw ZDRTransportError.protocolViolation
            }
            try await withTimeout(seconds: handshakeTimeoutSeconds) {
                try await withTaskCancellationHandler {
                    try await link.send(.text(helloJSON))
                } onCancel: {
                    Task { await link.close() }
                }
            }

            let serverHelloMsg = try await receiveWithTimeout(
                link: link,
                timeoutSeconds: handshakeTimeoutSeconds
            )
            onServerHelloReceived?()
            let serverHelloData: Data
            switch serverHelloMsg {
            case .text(let text):
                serverHelloData = Data(text.utf8)
            case .binary(let data):
                serverHelloData = data
            }

            guard serverHelloData.count <= ZDRRemoteConstants.maxFrameBytes else {
                throw ZDRTransportError.frameTooLarge
            }

            let serverHello: ServerHelloMessage
            do {
                serverHello = try decoder.decode(ServerHelloMessage.self, from: serverHelloData)
            } catch {
                throw ZDRTransportError.handshakeFailed
            }

            let (establishedSession, clientFinishedFrame) = try handshake.complete(serverHello: serverHello)
            var liveSession = establishedSession

            do {
                try await withTimeout(seconds: handshakeTimeoutSeconds) {
                    try await withTaskCancellationHandler {
                        try await link.send(.binary(clientFinishedFrame))
                    } onCancel: {
                        Task { await link.close() }
                    }
                }

                // Expect first encrypted ServerEvent.ready (`0x03`, epoch 0, seq 0).
                let readyMsg = try await receiveWithTimeout(
                    link: link,
                    timeoutSeconds: handshakeTimeoutSeconds
                )
                guard case .binary(let readyFrameData) = readyMsg else {
                    throw ZDRTransportError.protocolViolation
                }

                let (header, plaintext) = try liveSession.open(readyFrameData)
                guard header.frameType == .serverEvent else {
                    throw ZDRTransportError.protocolViolation
                }

                let envelope: RemoteEventEnvelope
                do {
                    envelope = try decoder.decode(RemoteEventEnvelope.self, from: plaintext)
                } catch {
                    throw ZDRTransportError.protocolViolation
                }
                return (link, liveSession, envelope.event, envelope.seq)
            } catch {
                liveSession.zeroizeKeys()
                throw error
            }
        } catch let err as ZDRCryptoError {
            await link.close()
            throw mapCryptoError(err)
        } catch let err as ZDRTransportError {
            await link.close()
            throw err
        } catch {
            await link.close()
            throw ZDRTransportError.networkFailure(error.localizedDescription)
        }
    }

    // MARK: - Receive Loop, Heartbeat & Auto-Reconnect

    private func sendAndAwaitReply(
        requestID: String,
        frame: Data,
        link: any RemoteWebSocketLink
    ) async throws -> ServerEvent {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pendingReplies[requestID] = continuation
                Task { [weak self] in
                    do {
                        try await link.send(.binary(frame))
                    } catch {
                        await self?.failSinglePendingReply(
                            requestID: requestID,
                            error: (error as? ZDRTransportError) ?? .networkFailure(error.localizedDescription)
                        )
                    }
                }
            }
        } onCancel: {
            Task { [weak self] in
                await self?.failSinglePendingReply(
                    requestID: requestID,
                    error: CancellationError()
                )
            }
        }
    }

    private func failSinglePendingReply(requestID: String, error: Error) {
        if let cont = pendingReplies.removeValue(forKey: requestID) {
            cont.resume(throwing: error)
        }
    }

    private func failAllPendingReplies(with error: Error) {
        let pending = pendingReplies
        pendingReplies.removeAll()
        for (_, cont) in pending {
            cont.resume(throwing: error)
        }
    }

    private func startBackgroundTasks(link: any RemoteWebSocketLink, generation: UInt64) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await link.receive()
                    guard !Task.isCancelled, let self else { return }
                    let shouldContinue = await self.processReceivedMessage(
                        message,
                        link: link,
                        generation: generation
                    )
                    if !shouldContinue { return }
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    await self.handleReceiveLoopError(error, generation: generation)
                    return
                }
            }
        }

        let intervalNs = UInt64(max(0.01, keepaliveIntervalSeconds) * 1_000_000_000)
        let pongTimeout = keepalivePongTimeoutSeconds
        keepaliveTask?.cancel()
        keepaliveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: intervalNs)
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                let alive = await self.performKeepaliveProbe(
                    link: link,
                    generation: generation,
                    pongTimeoutSeconds: pongTimeout
                )
                if !alive { return }
            }
        }
    }

    private func processReceivedMessage(
        _ message: RemoteSocketMessage,
        link: any RemoteWebSocketLink,
        generation: UInt64
    ) async -> Bool {
        guard generation == linkGeneration else { return false }
        guard case .binary(let frameData) = message else {
            return true
        }
        do {
            guard frameData.count <= ZDRRemoteConstants.maxFrameBytes else {
                throw ZDRTransportError.frameTooLarge
            }
            guard var currentSession = session else {
                throw ZDRTransportError.notConnected
            }
            let (header, plaintext) = try currentSession.open(frameData)
            session = currentSession
            try await handleDecryptedFrame(header: header, plaintext: plaintext, link: link)
            return generation == linkGeneration
        } catch {
            await handleReceiveLoopError(error, generation: generation)
            return false
        }
    }

    private func handleReceiveLoopError(_ error: Error, generation: UInt64) async {
        guard !Task.isCancelled, generation == linkGeneration else { return }
        let mapped: ZDRTransportError
        if let tErr = error as? ZDRTransportError {
            mapped = tErr
        } else if let cErr = error as? ZDRCryptoError {
            mapped = mapCryptoError(cErr)
        } else {
            mapped = .networkFailure(error.localizedDescription)
        }
        await handleLinkLoss(error: mapped, generation: generation)
    }

    private func handleDecryptedFrame(
        header: ZDRFrameHeader,
        plaintext: Data,
        link: any RemoteWebSocketLink
    ) async throws {
        switch header.frameType {
        case .serverEvent:
            let envelope: RemoteEventEnvelope
            do {
                envelope = try decoder.decode(RemoteEventEnvelope.self, from: plaintext)
            } catch {
                throw ZDRTransportError.protocolViolation
            }
            if let envSeq = envelope.seq {
                recordReceivedEventSeq(envSeq)
            }
            if let replyTo = envelope.replyTo,
               let cont = pendingReplies.removeValue(forKey: replyTo) {
                if case .commandRejected(_, let code, let message) = envelope.event {
                    cont.resume(throwing: ZDRTransportError.commandRejected(code: code, message: message))
                } else {
                    cont.resume(returning: envelope.event)
                }
            } else if shouldForwardEvent(envelope.event) {
                eventContinuation.yield(envelope.event)
            }

        case .rekeyRequest:
            guard var currentSession = session else { throw ZDRTransportError.notConnected }
            if let requestedEpoch = Self.rekeyEpoch(in: plaintext) {
                // Duplicate/stale request for an epoch we already promoted to:
                // acknowledge by ignoring it so a crossed or retransmitted
                // request can never tear the connection down.
                if requestedEpoch <= currentSession.currentEpoch {
                    return
                }
                // Crossing rekey tie-break: the client-initiated request wins.
                // This transport is always the paired device (client), so while
                // our own request for this epoch is in flight the harness's
                // request is left to the harness to answer: it handles ours,
                // promotes from our ephemeral X-Wing key and returns the
                // response that completes both sides on the same epoch keys.
                if rekeyInFlight, requestedEpoch == currentSession.currentEpoch + 1 {
                    return
                }
            }
            let responseFrame = try currentSession.handleRekeyRequest(plaintext)
            session = currentSession
            try await link.send(.binary(responseFrame))

        case .rekeyResponse:
            guard var currentSession = session else { throw ZDRTransportError.notConnected }
            if let responseEpoch = Self.rekeyEpoch(in: plaintext) {
                // A late/duplicate response for an epoch already active (e.g.
                // the losing half of a crossing rekey) is stale, not an
                // invalid epoch: keep the connection and the keys promoted by
                // the winning request, and only consume a response that
                // acknowledges the epoch we are waiting for.
                let expectedEpoch = currentSession.currentEpoch &+ 1
                if responseEpoch <= currentSession.currentEpoch {
                    return
                }
                guard responseEpoch == expectedEpoch else {
                    throw ZDRCryptoError.invalidEpoch
                }
            }
            try currentSession.handleRekeyResponse(plaintext)
            session = currentSession
            rekeyInFlight = false

        case .keepalivePing:
            guard var currentSession = session else { return }
            let pongFrame = try currentSession.seal(frameType: .keepalivePong, plaintext: plaintext)
            session = currentSession
            try await link.send(.binary(pongFrame))

        case .keepalivePong:
            pongCount &+= 1
            lastPongAt = Date()
            resolveAllPendingPongs(received: true)

        case .sessionClose:
            throw ZDRTransportError.notConnected

        case .revokePairing:
            let revoke: RevokePairingMessage
            do {
                revoke = try decoder.decode(RevokePairingMessage.self, from: plaintext)
            } catch {
                throw ZDRTransportError.protocolViolation
            }
            let harnessPubKey = try MLDSA65.PublicKey(rawRepresentation: pairedHarness.harnessSigPK)
            guard revoke.harnessID == pairedHarness.harnessID,
                  let myDeviceID = activeDeviceID,
                  revoke.deviceID == myDeviceID,
                  revoke.verify(using: harnessPubKey) else {
                throw ZDRTransportError.protocolViolation
            }
            throw ZDRTransportError.peerRevoked

        case .clientFinished, .commandEnvelope:
            throw ZDRTransportError.protocolViolation
        }
    }

    @discardableResult
    private func performKeepaliveProbe(
        link: any RemoteWebSocketLink,
        generation: UInt64,
        pongTimeoutSeconds: TimeInterval
    ) async -> Bool {
        guard !Task.isCancelled, generation == linkGeneration, var currentSession = session else {
            return false
        }

        let now = nowProvider()
        if currentSession.needsRekey(now: now), !rekeyInFlight {
            do {
                try await initiateRekeyLocked(link: link)
            } catch {
                let mapped = (error as? ZDRTransportError) ?? .networkFailure(error.localizedDescription)
                await handleLinkLoss(error: mapped, generation: generation)
                return false
            }
            guard generation == linkGeneration, let refreshed = session else { return false }
            currentSession = refreshed
        }

        let baselinePongCount = pongCount
        let nowMs = Int64(now.timeIntervalSince1970 * 1000).bigEndian
        let pingPayload = withUnsafeBytes(of: nowMs) { Data($0) }
        let frame: Data
        do {
            frame = try currentSession.seal(frameType: .keepalivePing, plaintext: pingPayload, now: now)
            session = currentSession
        } catch {
            let mapped = (error as? ZDRCryptoError).map(mapCryptoError) ?? .protocolViolation
            await handleLinkLoss(error: mapped, generation: generation)
            return false
        }

        do {
            try await link.send(.binary(frame))
        } catch {
            let mapped = (error as? ZDRTransportError) ?? .networkFailure(error.localizedDescription)
            await handleLinkLoss(error: mapped, generation: generation)
            return false
        }

        guard !Task.isCancelled, generation == linkGeneration else { return false }

        // If pong already arrived while awaiting send, link is healthy.
        if pongCount > baselinePongCount {
            return true
        }

        let receivedPong = await waitForPong(
            timeoutSeconds: pongTimeoutSeconds,
            generation: generation,
            baselinePongCount: baselinePongCount
        )
        guard !Task.isCancelled, generation == linkGeneration else { return false }

        if !receivedPong {
            await handleLinkLoss(error: .timeout, generation: generation)
            return false
        }
        return true
    }

    private func waitForPong(
        timeoutSeconds: TimeInterval,
        generation: UInt64,
        baselinePongCount: UInt64
    ) async -> Bool {
        if pongCount > baselinePongCount {
            return true
        }
        nextPongWaiterID &+= 1
        let waiterID = nextPongWaiterID
        let timeoutNs = UInt64(max(0.01, timeoutSeconds) * 1_000_000_000)
        let timerTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: timeoutNs)
                await self?.resolvePongWaiter(id: waiterID, received: false)
            } catch {}
        }
        let received = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if self.pongCount > baselinePongCount || generation != self.linkGeneration {
                    continuation.resume(returning: self.pongCount > baselinePongCount)
                    return
                }
                self.pendingPongWaiters[waiterID] = continuation
            }
        } onCancel: {
            Task { await self.resolvePongWaiter(id: waiterID, received: false) }
        }
        timerTask.cancel()
        return received
    }

    private func resolvePongWaiter(id waiterID: UInt64, received: Bool) {
        if let cont = pendingPongWaiters.removeValue(forKey: waiterID) {
            cont.resume(returning: received)
        }
    }

    private func resolveAllPendingPongs(received: Bool) {
        let waiters = pendingPongWaiters
        pendingPongWaiters.removeAll()
        for (_, cont) in waiters {
            cont.resume(returning: received)
        }
    }

    private func clearProbeTask(forGeneration generation: UInt64) {
        if generation == linkGeneration {
            probeTask = nil
        }
    }

    private func handleLinkLoss(error: ZDRTransportError, generation: UInt64) async {
        guard generation == linkGeneration, !isExplicitlyDisconnected, !isPermanentlyStopped else {
            return
        }
        // Advance generation synchronously BEFORE any await so concurrent receive/keepalive tasks exit quietly.
        linkGeneration &+= 1
        resolveAllPendingPongs(received: false)

        receiveTask?.cancel()
        receiveTask = nil
        keepaliveTask?.cancel()
        keepaliveTask = nil
        probeTask?.cancel()
        probeTask = nil

        var oldSession = session
        session = nil
        oldSession?.zeroizeKeys()

        let deadLink = activeLink
        activeLink = nil
        rekeyInFlight = false
        failAllPendingReplies(with: error)

        if let deadLink {
            await deadLink.close()
        }

        guard !isExplicitlyDisconnected, !isPermanentlyStopped else { return }

        if Self.isTerminalError(error) || !autoReconnectEnabled {
            if Self.isTerminalError(error) {
                isPermanentlyStopped = true
            }
            transition(to: .failed(error))
            eventContinuation.finish(throwing: error)
            return
        }

        startAutoReconnectLoopIfNeeded()
    }

    private func startAutoReconnectLoopIfNeeded() {
        guard reconnectTask == nil, !isExplicitlyDisconnected, !isPermanentlyStopped else { return }
        reconnectTask = Task { [weak self] in
            await self?.runAutoReconnectLoop()
        }
    }

    private func runAutoReconnectLoop() async {
        var attempt = 0
        while !Task.isCancelled && !isExplicitlyDisconnected && !isPermanentlyStopped {
            attempt += 1
            if let maxReconnectAttempts, attempt > maxReconnectAttempts {
                let err = ZDRTransportError.notConnected
                reconnectTask = nil
                transition(to: .failed(err))
                eventContinuation.finish(throwing: err)
                return
            }

            transition(to: .reconnecting(attempt: attempt))

            let delaySeconds = computeBackoffDelaySeconds(attempt: attempt)
            let wokenByPathChange = await sleepForReconnect(seconds: delaySeconds)
            if Task.isCancelled || isExplicitlyDisconnected || isPermanentlyStopped {
                return
            }
            if wokenByPathChange {
                attempt = 1
            }

            do {
                let identity = try await identityStore.loadOrCreateIdentity()
                let candidates = buildCarrierCandidates(deviceID: identity.deviceID)
                guard !candidates.isEmpty else {
                    throw ZDRTransportError.notConnected
                }
                let result = try await dialFirstCandidate(candidates: candidates, identity: identity)
                guard !Task.isCancelled && !isExplicitlyDisconnected && !isPermanentlyStopped else {
                    var sess = result.session
                    sess.zeroizeKeys()
                    await result.link.close()
                    return
                }

                self.linkGeneration &+= 1
                let generation = self.linkGeneration
                self.activeLink = result.link
                self.activeDeviceID = identity.deviceID
                self.session = result.session
                self.modeBox.set(result.mode)
                self.lastPongAt = Date()
                self.rekeyInFlight = false
                self.reconnectTask = nil

                let resumeSeqBeforeReconnect = self.lastReceivedEventSeq
                if let seq = result.readyEnvelopeSeq {
                    self.recordReceivedEventSeq(seq)
                }

                transition(to: .connected(serverVersion: result.serverVersion, zdrEnforced: true))
                eventContinuation.yield(result.readyEvent)
                startBackgroundTasks(link: result.link, generation: generation)

                if let lastSeq = resumeSeqBeforeReconnect {
                    resumeTask?.cancel()
                    resumeTask = Task { [weak self] in
                        await self?.performGaplessResumeIfNeeded(lastSeq: lastSeq, generation: generation)
                    }
                }
                return
            } catch {
                if let err = error as? ZDRTransportError, Self.isTerminalError(err) {
                    isPermanentlyStopped = true
                    reconnectTask = nil
                    transition(to: .failed(err))
                    eventContinuation.finish(throwing: err)
                    return
                }
            }
        }
        reconnectTask = nil
    }

    private func performGaplessResumeIfNeeded(lastSeq: UInt64, generation: UInt64) async {
        guard !Task.isCancelled, generation == linkGeneration, activeLink != nil else { return }
        do {
            let reply = try await send(
                .resumeFromSeq(lastSeq: lastSeq),
                requestID: ZDRBrandedID.makeRequestID()
            )
            guard !Task.isCancelled, generation == linkGeneration else { return }
            if shouldForwardEvent(reply) {
                eventContinuation.yield(reply)
            }
        } catch {
            // Fall back cleanly to full `getState` if server rejected `resumeFromSeq` (e.g. ring buffer rolled over or v0.12.x host).
            guard !Task.isCancelled, generation == linkGeneration, activeLink != nil else { return }
            if let fallback = try? await send(
                .getState(sessionID: nil),
                requestID: ZDRBrandedID.makeRequestID()
            ), !Task.isCancelled, generation == linkGeneration {
                if shouldForwardEvent(fallback) {
                    eventContinuation.yield(fallback)
                }
            }
        }
    }

    private func computeBackoffDelaySeconds(attempt: Int) -> TimeInterval {
        let idx = min(max(0, attempt - 1), reconnectBackoffSeconds.count - 1)
        let base = reconnectBackoffSeconds[idx]
        guard reconnectJitterFraction > 0 else { return base }
        let span = base * reconnectJitterFraction
        let jitter = Double.random(in: -span...span)
        return max(0.01, base + jitter)
    }

    private func sleepForReconnect(seconds: TimeInterval) async -> Bool {
        let sleepNs = UInt64(max(0.01, seconds) * 1_000_000_000)
        let sleepTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: sleepNs)
                await self?.finishReconnectSleep(wokenByPathChange: false)
            } catch {}
        }
        let woken = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.reconnectWakeupContinuation?.resume(returning: false)
                self.reconnectWakeupContinuation = continuation
            }
        } onCancel: {
            Task { await self.finishReconnectSleep(wokenByPathChange: false) }
        }
        sleepTask.cancel()
        return woken
    }

    private func wakeReconnectWaiter() {
        finishReconnectSleep(wokenByPathChange: true)
    }

    private func cancelReconnectWaiter() {
        finishReconnectSleep(wokenByPathChange: false)
    }

    private func finishReconnectSleep(wokenByPathChange: Bool) {
        if let cont = reconnectWakeupContinuation {
            reconnectWakeupContinuation = nil
            cont.resume(returning: wokenByPathChange)
        }
    }

    private func initiateRekeyLocked(link: any RemoteWebSocketLink) async throws {
        guard var currentSession = session else {
            throw ZDRTransportError.notConnected
        }
        // A second trigger while the first request is in flight must not replace
        // the pending ephemeral key: the peer's response is bound to it.
        guard !rekeyInFlight else { return }
        rekeyInFlight = true
        do {
            let rekeyFrame = try currentSession.initiateRekey()
            session = currentSession
            try await link.send(.binary(rekeyFrame))
        } catch {
            rekeyInFlight = false
            throw error
        }
    }

    /// Reads the big-endian target epoch prefix both rekey payloads carry before
    /// the X-Wing key material.
    private static func rekeyEpoch(in payload: Data) -> UInt32? {
        guard payload.count >= 4 else { return nil }
        return payload.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    internal func shouldForwardEvent(_ event: ServerEvent) -> Bool {
        guard case .durableEvent(let sessionID, let sessionEvent) = event else {
            return true
        }
        return durableEventDedup.insertIfNew("\(sessionID):\(sessionEvent.seq)")
    }

    private func receiveWithTimeout(
        link: any RemoteWebSocketLink,
        timeoutSeconds: TimeInterval
    ) async throws -> RemoteSocketMessage {
        try await withTimeout(seconds: timeoutSeconds) {
            try await withTaskCancellationHandler {
                try await link.receive()
            } onCancel: {
                Task { await link.close() }
            }
        }
    }

    private func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let timeoutNs = UInt64(max(0.05, seconds) * 1_000_000_000)
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutNs)
                throw ZDRTransportError.timeout
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else {
                throw ZDRTransportError.timeout
            }
            return first
        }
    }

    private func transition(to next: TransportConnectionState) {
        stateContinuation.yield(next)
    }

    internal static func isTerminalError(_ error: ZDRTransportError) -> Bool {
        switch error {
        case .peerRevoked, .unauthorized, .zdrRetentionUnverified, .insecureTransportBlocked:
            return true
        default:
            return false
        }
    }

    internal func mapCryptoError(_ error: ZDRCryptoError) -> ZDRTransportError {
        switch error {
        case .frameTooLarge:
            return .frameTooLarge
        case .deviceRevoked:
            return .peerRevoked
        case .invalidSignature, .authenticationFailed, .fingerprintMismatch, .handshakeClockSkew:
            return .handshakeFailed
        default:
            return .protocolViolation
        }
    }

    // MARK: - Static URL & Mode Helpers

    public static func makeDirectWebSocketURL(endpoint: String) -> URL? {
        URL(string: "ws://\(endpoint)/v1/remote/ws")
    }

    public static func makeRelayWebSocketURL(roomID: String, role: String) -> URL? {
        var components = URLComponents(url: PairingQRPayload.hardcodedRelayBaseURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "room", value: roomID),
            URLQueryItem(name: "role", value: role)
        ]
        return components?.url
    }

    public static func classifyDirectMode(harnessID: String, endpoint: String) -> HarnessTransportMode {
        let host = endpoint.split(separator: ":", maxSplits: 1).first.map(String.init) ?? endpoint
        if host.hasPrefix("100.") {
            let octets = host.split(separator: ".").compactMap { Int($0) }
            if octets.count == 4, (64...127).contains(octets[1]) {
                return .remoteTailscale(harnessID: harnessID, endpoint: endpoint)
            }
        }
        return .remoteLAN(harnessID: harnessID, endpoint: endpoint)
    }
}

private final class LockedModeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: HarnessTransportMode

    init(_ initial: HarnessTransportMode) {
        self.value = initial
    }

    var current: HarnessTransportMode {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: HarnessTransportMode) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }
}

// MARK: - Mode B Interactive Pairing Client (QR -> SAS -> Confirm -> Keychain)

public struct PendingPairingVerification: Sendable, Equatable {
    public let harnessID: String
    public let displayName: String
    public let verificationCode: String
    public let connectionLabel: String
    public let expiresAt: Date

    public init(
        harnessID: String,
        displayName: String,
        verificationCode: String,
        connectionLabel: String,
        expiresAt: Date
    ) {
        self.harnessID = harnessID
        self.displayName = displayName
        self.verificationCode = verificationCode
        self.connectionLabel = connectionLabel
        self.expiresAt = expiresAt
    }
}

public actor RemotePairingClient {
    private let identityStore: DeviceIdentityStore
    private let pairedStore: PairedHarnessStore
    private let connector: any RemoteWebSocketConnector
    private let allowLoopbackForTesting: Bool
    private let lanConnectBudgetSeconds: TimeInterval
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private var activeLink: (any RemoteWebSocketLink)?
    private var activeSession: PairingClientSession?
    private var activeIdentity: (any DeviceSigningIdentity)?

    public init(
        identityStore: DeviceIdentityStore,
        pairedStore: PairedHarnessStore,
        connector: any RemoteWebSocketConnector = URLSessionRemoteWebSocketConnector(),
        allowLoopbackForTesting: Bool = false,
        lanConnectBudgetSeconds: TimeInterval = 2.5
    ) {
        self.identityStore = identityStore
        self.pairedStore = pairedStore
        self.connector = connector
        self.allowLoopbackForTesting = allowLoopbackForTesting
        self.lanConnectBudgetSeconds = max(0.05, lanConnectBudgetSeconds)
    }

    deinit {
        activeSession?.cancel()
        if let link = activeLink {
            Task.detached(priority: .utility) {
                await link.close()
            }
        }
    }

    /// Derives the domain-separated 64-hex Blind Relay room identifier for off-LAN pairing:
    /// `hex(SHA3_256("zdr-pair-room-v1\0" || relay_16))`.
    public static func derivePairingRelayRoomID(relaySecret16: Data) -> String {
        var hasher = SHA3_256()
        hasher.update(data: Data("zdr-pair-room-v1\0".utf8))
        hasher.update(data: relaySecret16)
        return ZDRHex.encode(Data(hasher.finalize()))
    }

    /// Step 1: Parse QR URI, connect over LAN (2.5s budget) or hardcoded Blind Relay
    /// (`wss://api.zdr.sh/v1/remote/relay?room=<pairRoomHex>&role=client` with TLS 1.3 + Bearer auth),
    /// perform PairInit/PairResponse, verify SHA3-256 fingerprint commitment, and return the 6-digit match code.
    public func beginPairing(
        qrURI: String,
        deviceName: String = "iPhone",
        cloudAPIKey: String? = nil,
        discoveredLANEndpoint: String? = nil,
        connectionPreference: RemoteConnectionPreference = .automatic
    ) async throws -> PendingPairingVerification {
        await cancelPairing()

        let qr = try PairingQRParser.parse(
            qrURI,
            allowLoopback: allowLoopbackForTesting,
            allowDiscoveryOnly: discoveredLANEndpoint != nil
        )
        let identity = try await identityStore.loadOrCreateIdentity()
        let (pairInit, clientSession) = try PairingClientSession.start(
            qr: qr,
            identity: identity,
            deviceName: deviceName
        )

        var candidates: [RemoteCarrierCandidate] = []
        var seenDirect: Set<String> = []
        if connectionPreference == .automatic {
            for lan in [discoveredLANEndpoint, qr.lanEndpoint].compactMap({ $0 }) {
                guard !seenDirect.contains(lan),
                      PairingQRParser.isAllowedLocalEndpoint(lan, allowLoopback: allowLoopbackForTesting),
                      let url = RemotePQCHarnessTransport.makeDirectWebSocketURL(endpoint: lan) else {
                    continue
                }
                seenDirect.insert(lan)
                candidates.append(
                    RemoteCarrierCandidate(
                        mode: RemotePQCHarnessTransport.classifyDirectMode(harnessID: qr.harnessID, endpoint: lan),
                        url: url,
                        bearerToken: nil,
                        requiresTLS13: false,
                        connectBudgetSeconds: lanConnectBudgetSeconds
                    )
                )
            }
        }
        if let relayRoom = qr.relayRoomID {
            let trimmedKey = cloudAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveBearer = (trimmedKey?.isEmpty == false) ? trimmedKey : nil
            let pairRoomHex = Self.derivePairingRelayRoomID(relaySecret16: relayRoom)
            if let url = RemotePQCHarnessTransport.makeRelayWebSocketURL(roomID: pairRoomHex, role: "client") {
                candidates.append(
                    RemoteCarrierCandidate(
                        mode: .remoteBlindRelay(harnessID: qr.harnessID, roomID: pairRoomHex),
                        url: url,
                        bearerToken: effectiveBearer,
                        requiresTLS13: true,
                        connectBudgetSeconds: 6.0
                    )
                )
            }
        }

        guard !candidates.isEmpty else {
            throw ZDRTransportError.notConnected
        }

        var lastError: Error = ZDRTransportError.handshakeFailed
        let remainingTTLSeconds = max(1.0, min(15.0, max(1.0, qr.expiresAt.timeIntervalSinceNow)))
        for (index, candidate) in candidates.enumerated() {
            let hasFallback = index < candidates.count - 1
            let stepBudgetSeconds: TimeInterval = hasFallback && !candidate.requiresTLS13
                ? candidate.connectBudgetSeconds
                : remainingTTLSeconds
            var openedLink: (any RemoteWebSocketLink)?
            do {
                let link = try await withTimeout(seconds: candidate.connectBudgetSeconds) {
                    try await self.connector.connect(to: candidate)
                }
                openedLink = link
                let initData = try encoder.encode(pairInit)
                guard let initJSON = String(data: initData, encoding: .utf8) else {
                    throw ZDRTransportError.protocolViolation
                }
                try await withTimeout(seconds: stepBudgetSeconds) {
                    try await link.send(.text(initJSON))
                }

                let replyMsg = try await receiveWithTimeout(link: link, timeoutSeconds: stepBudgetSeconds)
                let replyData: Data
                switch replyMsg {
                case .text(let t): replyData = Data(t.utf8)
                case .binary(let d): replyData = d
                }
                guard replyData.count <= ZDRRemoteConstants.maxFrameBytes else {
                    throw ZDRTransportError.frameTooLarge
                }

                let pairResponse = try decoder.decode(PairResponseMessage.self, from: replyData)
                var mutableSession = clientSession
                let (_, formattedCode) = try mutableSession.processResponse(pairResponse)

                self.activeLink = link
                self.activeSession = mutableSession
                self.activeIdentity = identity

                return PendingPairingVerification(
                    harnessID: qr.harnessID,
                    displayName: qr.displayName,
                    verificationCode: formattedCode,
                    connectionLabel: candidate.mode.connectionLabel,
                    expiresAt: qr.expiresAt
                )
            } catch {
                if let link = openedLink {
                    await link.close()
                }
                lastError = error
            }
        }
        throw lastError
    }

    private func receiveWithTimeout(
        link: any RemoteWebSocketLink,
        timeoutSeconds: TimeInterval
    ) async throws -> RemoteSocketMessage {
        try await withTimeout(seconds: timeoutSeconds) {
            try await withTaskCancellationHandler {
                try await link.receive()
            } onCancel: {
                Task { await link.close() }
            }
        }
    }

    private func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let timeoutNs = UInt64(max(0.05, seconds) * 1_000_000_000)
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutNs)
                throw ZDRTransportError.timeout
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else {
                throw ZDRTransportError.timeout
            }
            return first
        }
    }

    /// Step 2: Called ONLY after the user confirms the 6-digit verification code matches their computer.
    public func confirmPairing() async throws -> PairedHarnessRecord {
        guard let link = activeLink,
              var session = activeSession,
              let identity = activeIdentity else {
            throw ZDRTransportError.protocolViolation
        }
        // Clear stored session reference immediately so cancel()/finalize() holds refcount 1.
        activeSession = nil
        activeIdentity = nil

        do {
            let confirmMsg = try session.buildUserConfirmedMessage(identity: identity)
            let confirmData = try encoder.encode(confirmMsg)
            guard let confirmJSON = String(data: confirmData, encoding: .utf8) else {
                throw ZDRTransportError.protocolViolation
            }
            try await link.send(.text(confirmJSON))

            let completeRaw = try await receiveWithTimeout(link: link, timeoutSeconds: 60)
            let completeData: Data
            switch completeRaw {
            case .text(let t): completeData = Data(t.utf8)
            case .binary(let d): completeData = d
            }
            guard completeData.count <= ZDRRemoteConstants.maxFrameBytes else {
                throw ZDRTransportError.frameTooLarge
            }

            let completeMsg = try decoder.decode(PairCompleteMessage.self, from: completeData)
            let record = try session.finalize(complete: completeMsg)
            try await pairedStore.save(record)

            await link.close()
            activeLink = nil
            return record
        } catch {
            session.cancel()
            await link.close()
            activeLink = nil
            throw error
        }
    }

    /// Aborts an in-progress pairing ceremony and zeroizes temporary pairing secrets.
    public func cancelPairing() async {
        activeSession?.cancel()
        activeSession = nil
        activeIdentity = nil
        if let link = activeLink {
            await link.close()
            activeLink = nil
        }
    }
}
