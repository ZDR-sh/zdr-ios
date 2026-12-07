import CryptoKit
import Foundation
import ZDRCrypto

// MARK: - Connection Preference & Carrier Abstraction

public enum RemoteConnectionPreference: String, Codable, Sendable, CaseIterable, Hashable {
    case automatic
    case relayOnly = "relay-only"

    public var displayName: String {
        switch self {
        case .automatic: "Automatic"
        case .relayOnly: "Private relay only"
        }
    }
}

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

// MARK: - Production URLSession WebSocket Connector

private final class URLSessionRemoteWebSocketLink: RemoteWebSocketLink, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let session: URLSession
    private let ownsSession: Bool

    init(task: URLSessionWebSocketTask, session: URLSession, ownsSession: Bool) {
        self.task = task
        self.session = session
        self.ownsSession = ownsSession
    }

    func send(_ message: RemoteSocketMessage) async throws {
        let wsMessage: URLSessionWebSocketTask.Message
        switch message {
        case .text(let str):
            wsMessage = .string(str)
        case .binary(let data):
            wsMessage = .data(data)
        }
        try await task.send(wsMessage)
    }

    func receive() async throws -> RemoteSocketMessage {
        let msg = try await task.receive()
        switch msg {
        case .string(let str):
            return .text(str)
        case .data(let data):
            return .binary(data)
        @unknown default:
            throw ZDRTransportError.protocolViolation
        }
    }

    func close() async {
        task.cancel(with: .normalClosure, reason: nil)
        if ownsSession {
            session.invalidateAndCancel()
        }
    }
}

public struct URLSessionRemoteWebSocketConnector: RemoteWebSocketConnector, Sendable {
    public init() {}

    public func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink {
        if candidate.requiresTLS13 {
            guard candidate.url.scheme?.lowercased() == "wss",
                  candidate.url.host?.lowercased() == "api.zdr.sh" else {
                throw ZDRTransportError.insecureTransportBlocked
            }
        }

        let session: URLSession = candidate.requiresTLS13
            ? ZDRURLSessionFactory.makeEphemeralTLS13Session(
                timeoutIntervalForRequest: candidate.connectBudgetSeconds
            )
            : ZDRURLSessionFactory.makeLocalEphemeralSession(
                timeoutIntervalForRequest: candidate.connectBudgetSeconds
            )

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
        return URLSessionRemoteWebSocketLink(task: wsTask, session: session, ownsSession: true)
    }
}

// MARK: - Mode B: RemotePQCHarnessTransport (`zdr-remote/v1`)

public actor RemotePQCHarnessTransport: HarnessTransport {
    private static let maxSeenEventKeys = 4096
    private static let keepaliveIntervalSeconds: UInt64 = 25
    private static let handshakeTimeoutSeconds: UInt64 = 8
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
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private let stateContinuation: AsyncStream<TransportConnectionState>.Continuation
    private let eventContinuation: AsyncThrowingStream<ServerEvent, Error>.Continuation

    private let modeBox: LockedModeBox
    private var activeLink: (any RemoteWebSocketLink)?
    private var activeDeviceID: String?
    private var session: XWingSession?
    private var rekeyInFlight = false
    private var receiveTask: Task<Void, Never>?
    private var keepaliveTask: Task<Void, Never>?
    private var pendingReplies: [String: CheckedContinuation<ServerEvent, Error>] = [:]
    private var seenDurableEventKeys: Set<String> = []
    private var seenDurableEventOrder: [String] = []
    private var lastPongAt: Date?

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
        allowLoopbackForTesting: Bool = false
    ) {
        self.pairedHarness = pairedHarness
        self.identityStore = identityStore
        self.bonjourEndpointHint = bonjourEndpointHint
        self.cloudAPIKey = cloudAPIKey
        self.connectionPreference = connectionPreference
        self.connector = connector
        self.allowLoopbackForTesting = allowLoopbackForTesting

        let initialMode: HarnessTransportMode
        if let lan = bonjourEndpointHint ?? pairedHarness.lanHint {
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
    }

    /// Computes ordered failover candidates: 1) Bonjour LAN -> 2) Tailscale/LAN hint -> 3) Blind Relay.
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

        if pairedHarness.relayAccountBound || connectionPreference == .relayOnly,
           let apiKey = cloudAPIKey, !apiKey.isEmpty {
            let roomID = pairedHarness.relayRoomID(forDeviceID: deviceID)
            if let relayURL = Self.makeRelayWebSocketURL(roomID: roomID, role: "client") {
                candidates.append(
                    RemoteCarrierCandidate(
                        mode: .remoteBlindRelay(harnessID: pairedHarness.harnessID, roomID: roomID),
                        url: relayURL,
                        bearerToken: apiKey,
                        requiresTLS13: true,
                        connectBudgetSeconds: 6.0
                    )
                )
            }
        }

        return candidates
    }

    public func connect() async throws {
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

        var lastError: ZDRTransportError = .handshakeFailed

        for candidate in candidates {
            do {
                let (link, establishedSession, readyEvent) = try await connectCandidate(
                    candidate,
                    identity: identity
                )
                guard case .ready(let serverVersion, _, let zdrEnforced) = readyEvent else {
                    await link.close()
                    throw ZDRTransportError.protocolViolation
                }
                guard zdrEnforced else {
                    await link.close()
                    throw ZDRTransportError.zdrRetentionUnverified
                }

                self.activeLink = link
                self.activeDeviceID = identity.deviceID
                self.session = establishedSession
                self.modeBox.set(candidate.mode)
                self.lastPongAt = Date()

                transition(to: .connected(serverVersion: serverVersion, zdrEnforced: true))
                eventContinuation.yield(readyEvent)

                startBackgroundTasks(link: link)
                return
            } catch let err as ZDRTransportError {
                lastError = err
                if err == .peerRevoked || err == .zdrRetentionUnverified {
                    transition(to: .failed(err))
                    throw err
                }
            } catch {
                lastError = .networkFailure(error.localizedDescription)
            }
        }

        transition(to: .failed(lastError))
        throw lastError
    }

    public func disconnect() async {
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
            session?.zeroizeKeys()
            session = nil
        }
        activeDeviceID = nil

        if let link = activeLink {
            await link.close()
            activeLink = nil
        }

        failAllPendingReplies(with: ZDRTransportError.notConnected)
        seenDurableEventKeys.removeAll()
        seenDurableEventOrder.removeAll()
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
        if let currentSession = session, currentSession.needsRekey(), !rekeyInFlight {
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
            sealedFrame = try currentSession.seal(frameType: .commandEnvelope, plaintext: payload)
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
    /// and closes the connection immediately.
    public func sendRevokePairing() async throws {
        let identity = try await identityStore.loadOrCreateIdentity()
        let revokeMsg = try RevokePairingMessage.createSigned(
            harnessID: pairedHarness.harnessID,
            identity: identity
        )
        let payload = try encoder.encode(revokeMsg)

        if let link = activeLink, var currentSession = session {
            // Clear stored reference BEFORE zeroizeKeys() so CoW refcount is 1 for in-place wipe.
            session = nil
            if let frame = try? currentSession.seal(frameType: .revokePairing, plaintext: payload) {
                try? await link.send(.binary(frame))
            }
            currentSession.zeroizeKeys()
            await link.close()
            activeLink = nil
        } else {
            session?.zeroizeKeys()
            session = nil
        }
        activeDeviceID = nil

        receiveTask?.cancel()
        keepaliveTask?.cancel()
        failAllPendingReplies(with: ZDRTransportError.peerRevoked)
        transition(to: .disconnected)
    }

    /// Current epoch number for telemetry/testing (never shown in UI).
    public func currentEpoch() -> UInt32? {
        session?.currentEpoch
    }

    public func lastKeepalivePong() -> Date? {
        lastPongAt
    }

    // MARK: - Handshake & Receive Loop

    private func connectCandidate(
        _ candidate: RemoteCarrierCandidate,
        identity: any DeviceSigningIdentity
    ) async throws -> (any RemoteWebSocketLink, XWingSession, ServerEvent) {
        let link = try await connector.connect(to: candidate)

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
            try await link.send(.text(helloJSON))

            let serverHelloMsg = try await receiveWithTimeout(
                link: link,
                timeoutSeconds: Self.handshakeTimeoutSeconds
            )
            let serverHelloData: Data
            switch serverHelloMsg {
            case .text(let text):
                serverHelloData = Data(text.utf8)
            case .binary(let data):
                serverHelloData = data
            }

            let serverHello: ServerHelloMessage
            do {
                serverHello = try decoder.decode(ServerHelloMessage.self, from: serverHelloData)
            } catch {
                throw ZDRTransportError.handshakeFailed
            }

            let (establishedSession, clientFinishedFrame) = try handshake.complete(serverHello: serverHello)
            var liveSession = establishedSession

            try await link.send(.binary(clientFinishedFrame))

            // Expect first encrypted ServerEvent.ready (`0x03`, epoch 0, seq 0).
            let readyMsg = try await receiveWithTimeout(
                link: link,
                timeoutSeconds: Self.handshakeTimeoutSeconds
            )
            guard case .binary(let readyFrameData) = readyMsg else {
                liveSession.zeroizeKeys()
                throw ZDRTransportError.protocolViolation
            }

            let (header, plaintext) = try liveSession.open(readyFrameData)
            guard header.frameType == .serverEvent else {
                liveSession.zeroizeKeys()
                throw ZDRTransportError.protocolViolation
            }

            let envelope = try decoder.decode(RemoteEventEnvelope.self, from: plaintext)
            return (link, liveSession, envelope.event)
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

    private func sendAndAwaitReply(
        requestID: String,
        frame: Data,
        link: any RemoteWebSocketLink
    ) async throws -> ServerEvent {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pendingReplies[requestID] = continuation
                Task {
                    do {
                        try await link.send(.binary(frame))
                    } catch {
                        self.failSinglePendingReply(
                            requestID: requestID,
                            error: (error as? ZDRTransportError) ?? .networkFailure(error.localizedDescription)
                        )
                    }
                }
            }
        } onCancel: {
            Task {
                await self.failSinglePendingReply(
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

    private func startBackgroundTasks(link: any RemoteWebSocketLink) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            await self?.runReceiveLoop(link: link)
        }

        keepaliveTask?.cancel()
        keepaliveTask = Task { [weak self] in
            await self?.runKeepaliveLoop(link: link)
        }
    }

    private func runReceiveLoop(link: any RemoteWebSocketLink) async {
        while !Task.isCancelled {
            do {
                let message = try await link.receive()
                guard case .binary(let frameData) = message else {
                    continue
                }
                guard frameData.count <= ZDRRemoteConstants.maxFrameBytes else {
                    throw ZDRTransportError.frameTooLarge
                }
                guard var currentSession = session else {
                    throw ZDRTransportError.notConnected
                }
                let (header, plaintext) = try currentSession.open(frameData)
                session = currentSession
                try await handleDecryptedFrame(header: header, plaintext: plaintext, link: link)
            } catch {
                if !Task.isCancelled {
                    let mapped: ZDRTransportError
                    if let tErr = error as? ZDRTransportError {
                        mapped = tErr
                    } else if let cErr = error as? ZDRCryptoError {
                        mapped = mapCryptoError(cErr)
                    } else {
                        mapped = .networkFailure(error.localizedDescription)
                    }
                    session?.zeroizeKeys()
                    session = nil
                    activeLink = nil
                    keepaliveTask?.cancel()
                    failAllPendingReplies(with: mapped)
                    transition(to: .failed(mapped))
                    eventContinuation.finish(throwing: mapped)
                }
                return
            }
        }
    }

    private func handleDecryptedFrame(
        header: ZDRFrameHeader,
        plaintext: Data,
        link: any RemoteWebSocketLink
    ) async throws {
        switch header.frameType {
        case .serverEvent:
            let envelope = try decoder.decode(RemoteEventEnvelope.self, from: plaintext)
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
            let responseFrame = try currentSession.handleRekeyRequest(plaintext)
            session = currentSession
            try await link.send(.binary(responseFrame))

        case .rekeyResponse:
            guard var currentSession = session else { throw ZDRTransportError.notConnected }
            try currentSession.handleRekeyResponse(plaintext)
            session = currentSession
            rekeyInFlight = false

        case .keepalivePing:
            guard var currentSession = session else { return }
            let pongFrame = try currentSession.seal(frameType: .keepalivePong, plaintext: plaintext)
            session = currentSession
            try await link.send(.binary(pongFrame))

        case .keepalivePong:
            lastPongAt = Date()

        case .sessionClose:
            throw ZDRTransportError.notConnected

        case .revokePairing:
            let revoke = try decoder.decode(RevokePairingMessage.self, from: plaintext)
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

    private func runKeepaliveLoop(link: any RemoteWebSocketLink) async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: Self.keepaliveIntervalSeconds * 1_000_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, var currentSession = session else { return }
            if currentSession.needsRekey(), !rekeyInFlight {
                try? await initiateRekeyLocked(link: link)
                guard let refreshed = session else { return }
                currentSession = refreshed
            }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000).bigEndian
            let pingPayload = withUnsafeBytes(of: nowMs) { Data($0) }
            if let frame = try? currentSession.seal(frameType: .keepalivePing, plaintext: pingPayload) {
                session = currentSession
                try? await link.send(.binary(frame))
            }
        }
    }

    private func initiateRekeyLocked(link: any RemoteWebSocketLink) async throws {
        guard var currentSession = session else {
            throw ZDRTransportError.notConnected
        }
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

    private func shouldForwardEvent(_ event: ServerEvent) -> Bool {
        guard case .durableEvent(let sessionID, let sessionEvent) = event else {
            return true
        }
        let key = "\(sessionID):\(sessionEvent.seq)"
        if seenDurableEventKeys.contains(key) {
            return false
        }
        seenDurableEventKeys.insert(key)
        seenDurableEventOrder.append(key)
        if seenDurableEventOrder.count > Self.maxSeenEventKeys {
            let evicted = seenDurableEventOrder.removeFirst()
            seenDurableEventKeys.remove(evicted)
        }
        return true
    }

    private func receiveWithTimeout(
        link: any RemoteWebSocketLink,
        timeoutSeconds: UInt64
    ) async throws -> RemoteSocketMessage {
        try await withThrowingTaskGroup(of: RemoteSocketMessage.self) { group in
            group.addTask {
                try await link.receive()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutSeconds * 1_000_000_000)
                throw ZDRTransportError.timeout
            }
            guard let first = try await group.next() else {
                throw ZDRTransportError.timeout
            }
            group.cancelAll()
            return first
        }
    }

    private func transition(to next: TransportConnectionState) {
        stateContinuation.yield(next)
    }

    private func mapCryptoError(_ error: ZDRCryptoError) -> ZDRTransportError {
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
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private var activeLink: (any RemoteWebSocketLink)?
    private var activeSession: PairingClientSession?
    private var activeIdentity: (any DeviceSigningIdentity)?

    public init(
        identityStore: DeviceIdentityStore,
        pairedStore: PairedHarnessStore,
        connector: any RemoteWebSocketConnector = URLSessionRemoteWebSocketConnector(),
        allowLoopbackForTesting: Bool = false
    ) {
        self.identityStore = identityStore
        self.pairedStore = pairedStore
        self.connector = connector
        self.allowLoopbackForTesting = allowLoopbackForTesting
    }

    /// Step 1: Parse QR URI, connect over LAN or hardcoded relay, perform PairInit/PairResponse,
    /// verify SHA3-256 fingerprint commitment, and return the 6-digit verification code for the user.
    public func beginPairing(
        qrURI: String,
        deviceName: String = "iPhone",
        cloudAPIKey: String? = nil,
        discoveredLANEndpoint: String? = nil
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
        if let lan = qr.lanEndpoint ?? discoveredLANEndpoint,
           PairingQRParser.isAllowedLocalEndpoint(lan, allowLoopback: allowLoopbackForTesting),
           let url = RemotePQCHarnessTransport.makeDirectWebSocketURL(endpoint: lan) {
            candidates.append(
                RemoteCarrierCandidate(
                    mode: RemotePQCHarnessTransport.classifyDirectMode(harnessID: qr.harnessID, endpoint: lan),
                    url: url,
                    bearerToken: nil,
                    requiresTLS13: false,
                    connectBudgetSeconds: 3.0
                )
            )
        }
        if let relayRoom = qr.relayRoomID, let key = cloudAPIKey, !key.isEmpty {
            let roomHex = ZDRHex.encode(relayRoom)
            if let url = RemotePQCHarnessTransport.makeRelayWebSocketURL(roomID: roomHex, role: "client") {
                candidates.append(
                    RemoteCarrierCandidate(
                        mode: .remoteBlindRelay(harnessID: qr.harnessID, roomID: roomHex),
                        url: url,
                        bearerToken: key,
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
        let receiveTimeoutSeconds = max(UInt64(1), min(UInt64(15), UInt64(max(1, qr.expiresAt.timeIntervalSinceNow))))
        for candidate in candidates {
            var openedLink: (any RemoteWebSocketLink)?
            do {
                let link = try await connector.connect(to: candidate)
                openedLink = link
                let initData = try encoder.encode(pairInit)
                guard let initJSON = String(data: initData, encoding: .utf8) else {
                    throw ZDRTransportError.protocolViolation
                }
                try await link.send(.text(initJSON))

                let replyMsg = try await receiveWithTimeout(link: link, timeoutSeconds: receiveTimeoutSeconds)
                let replyData: Data
                switch replyMsg {
                case .text(let t): replyData = Data(t.utf8)
                case .binary(let d): replyData = d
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
        timeoutSeconds: UInt64
    ) async throws -> RemoteSocketMessage {
        try await withThrowingTaskGroup(of: RemoteSocketMessage.self) { group in
            group.addTask {
                try await link.receive()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutSeconds * 1_000_000_000)
                throw ZDRTransportError.timeout
            }
            guard let first = try await group.next() else {
                throw ZDRTransportError.timeout
            }
            group.cancelAll()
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
