import Foundation

/// O(1) fixed-capacity ring buffer for durable event deduplication (`P2.2`),
/// eliminating O(N) `Array.removeFirst()` shifts at 4096 capacity.
internal struct DurableEventDedupRingBuffer: Sendable {
    private let capacity: Int
    private var seenKeys: Set<String> = []
    private var ring: [String] = []
    private var head: Int = 0

    internal var count: Int { seenKeys.count }

    internal init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    /// Inserts `key` and returns `true` if unseen; returns `false` if duplicate.
    internal mutating func insertIfNew(_ key: String) -> Bool {
        guard !seenKeys.contains(key) else {
            return false
        }
        if ring.count < capacity {
            ring.append(key)
        } else {
            let evicted = ring[head]
            seenKeys.remove(evicted)
            ring[head] = key
            head += 1
            if head >= capacity {
                head = 0
            }
        }
        seenKeys.insert(key)
        return true
    }

    internal mutating func removeAll() {
        seenKeys.removeAll(keepingCapacity: false)
        ring.removeAll(keepingCapacity: false)
        head = 0
    }
}

/// Mode A: Zero-trust loopback daemon transport (`127.0.0.1` / `localhost` only).
/// Connects to `zdr-harness` (`zdr serve --port <p>` or `zdr-desktop`) from iOS Simulator.
public actor LoopbackHarnessTransport: HarnessTransport {
    public static let maxRequestBodyBytes = 512 * 1024
    private static let maxSeenEventKeys = 4096

    public nonisolated let mode: HarnessTransportMode
    public nonisolated let stateStream: AsyncStream<TransportConnectionState>
    public nonisolated let eventStream: AsyncThrowingStream<ServerEvent, Error>

    private let host: String
    private let port: UInt16
    private let authToken: String
    private let session: URLSession
    private let ownsSession: Bool
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private let stateContinuation: AsyncStream<TransportConnectionState>.Continuation
    private let eventContinuation: AsyncThrowingStream<ServerEvent, Error>.Continuation

    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var currentState: TransportConnectionState = .disconnected

    // Bounded O(1) ring-buffer deduplication cache for durable events keyed by "\(sessionID):\(seq)".
    private var durableEventDedup = DurableEventDedupRingBuffer(capacity: LoopbackHarnessTransport.maxSeenEventKeys)

    /// Returns `true` strictly for `127.0.0.1` or `localhost` (case-insensitive).
    public static func isAllowedLoopbackHost(_ rawHost: String) -> Bool {
        let normalized = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "127.0.0.1" || normalized == "localhost"
    }

    public init(
        host: String = "127.0.0.1",
        port: UInt16,
        authToken: String,
        session: URLSession? = nil
    ) throws {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isAllowedLoopbackHost(normalizedHost) else {
            throw ZDRTransportError.nonLoopbackHostRejected
        }
        guard port > 0 else {
            throw ZDRTransportError.invalidEndpointURL
        }
        if authToken.utf8.count < 32 || authToken.utf8.count > 256 {
            throw ZDRTransportError.validationFailed(.invalidAuthToken)
        }

        self.host = normalizedHost
        self.port = port
        self.authToken = authToken
        self.mode = .loopback(host: normalizedHost, port: port)
        if let session {
            self.session = session
            self.ownsSession = false
        } else {
            self.session = ZDRURLSessionFactory.makeLocalEphemeralSession()
            self.ownsSession = true
        }
        self.encoder = JSONEncoder()
        self.decoder = JSONDecoder()

        let (sStream, sCont) = AsyncStream<TransportConnectionState>.makeStream()
        let (eStream, eCont) = AsyncThrowingStream<ServerEvent, Error>.makeStream()
        self.stateStream = sStream
        self.stateContinuation = sCont
        self.eventStream = eStream
        self.eventContinuation = eCont
    }

    deinit {
        receiveTask?.cancel()
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        if ownsSession {
            session.invalidateAndCancel()
        }
        eventContinuation.finish()
        stateContinuation.finish()
    }

    public func connect() async throws {
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil

        guard Self.isAllowedLoopbackHost(host) else {
            let err = ZDRTransportError.nonLoopbackHostRejected
            transition(to: .failed(err))
            throw err
        }

        transition(to: .connecting)

        // 1. Health pre-check enforcing zdr_enforced == true before opening WebSocket.
        let health = try await verifyDaemonHealth()
        guard health.status.lowercased() == "ok" else {
            let err = ZDRTransportError.serverHealthCheckFailed
            transition(to: .failed(err))
            throw err
        }
        guard health.zdrEnforced else {
            let err = ZDRTransportError.zdrRetentionUnverified
            transition(to: .failed(err))
            throw err
        }

        transition(to: .handshaking)

        // 2. Open WebSocket /v1/daemon/events?token=<pctEncoded> FIRST and await ServerEvent.ready.
        guard let wsRequest = makeWebSocketRequest() else {
            let err = ZDRTransportError.invalidEndpointURL
            transition(to: .failed(err))
            throw err
        }

        let wsTask = session.webSocketTask(with: wsRequest)
        wsTask.maximumMessageSize = Self.maxRequestBodyBytes + 16_384
        self.webSocketTask = wsTask
        wsTask.resume()

        let firstEvent: ServerEvent
        do {
            let firstMessage = try await receiveWithTimeout(wsTask, timeoutSeconds: 10)
            firstEvent = try decodeServerEvent(from: firstMessage)
        } catch let err as ZDRTransportError {
            wsTask.cancel(with: .policyViolation, reason: nil)
            self.webSocketTask = nil
            transition(to: .failed(err))
            throw err
        } catch {
            wsTask.cancel(with: .goingAway, reason: nil)
            self.webSocketTask = nil
            let err = ZDRTransportError.networkFailure(error.localizedDescription)
            transition(to: .failed(err))
            throw err
        }

        guard case .ready(let serverVersion, _, let zdrEnforced) = firstEvent else {
            wsTask.cancel(with: .policyViolation, reason: nil)
            self.webSocketTask = nil
            let err = ZDRTransportError.protocolViolation
            transition(to: .failed(err))
            throw err
        }

        guard zdrEnforced else {
            wsTask.cancel(with: .policyViolation, reason: nil)
            self.webSocketTask = nil
            let err = ZDRTransportError.zdrRetentionUnverified
            transition(to: .failed(err))
            throw err
        }

        transition(to: .connected(serverVersion: serverVersion, zdrEnforced: true))
        eventContinuation.yield(firstEvent)

        // 3. Start background receive loop (suspends outside actor so deinit is never blocked by a retain cycle).
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await wsTask.receive()
                    guard !Task.isCancelled, let self else { return }
                    let shouldContinue = await self.processReceivedWebSocketMessage(message)
                    if !shouldContinue { return }
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    await self.handleReceiveLoopFailure(error)
                    return
                }
            }
        }
    }

    public func disconnect() async {
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        durableEventDedup.removeAll()
        transition(to: .disconnected)
        eventContinuation.finish()
        stateContinuation.finish()
    }

    public func send(_ command: ClientCommand, requestID: String = ZDRBrandedID.makeRequestID()) async throws -> ServerEvent {
        guard Self.isAllowedLoopbackHost(host) else {
            throw ZDRTransportError.nonLoopbackHostRejected
        }

        let envelope = ClientEnvelope(
            requestID: requestID,
            authToken: authToken,
            command: command
        )
        do {
            try envelope.validateBounds()
        } catch let err as WireValidationError {
            throw ZDRTransportError.validationFailed(err)
        }

        let bodyData = try encoder.encode(envelope)
        guard bodyData.count <= Self.maxRequestBodyBytes else {
            throw ZDRTransportError.frameTooLarge
        }

        guard var request = makeHTTPRequest(path: "/v1/daemon/command", method: "POST") else {
            throw ZDRTransportError.invalidEndpointURL
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = bodyData

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ZDRTransportError.networkFailure(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }

        switch http.statusCode {
        case 200:
            do {
                let event = try decoder.decode(ServerEvent.self, from: data)
                if case .commandRejected(_, let code, let message) = event {
                    throw ZDRTransportError.commandRejected(code: code, message: message)
                }
                return event
            } catch let err as ZDRTransportError {
                throw err
            } catch {
                throw ZDRTransportError.protocolViolation
            }
        case 401:
            throw ZDRTransportError.unauthorized
        case 403:
            throw ZDRTransportError.untrustedHost
        case 429:
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init) ?? 2
            throw ZDRTransportError.rateLimited(retryAfterSeconds: retryAfter)
        case 400, 422:
            if let rejected = try? decoder.decode(ServerEvent.self, from: data),
               case .commandRejected(_, let code, let message) = rejected {
                throw ZDRTransportError.commandRejected(code: code, message: message)
            }
            throw ZDRTransportError.serverError(statusCode: http.statusCode)
        default:
            throw ZDRTransportError.serverError(statusCode: http.statusCode)
        }
    }

    /// Directly verifies `GET /v1/daemon/health` (exposed internally for unit testing).
    public func verifyDaemonHealth() async throws -> DaemonHealthResponse {
        guard Self.isAllowedLoopbackHost(host) else {
            throw ZDRTransportError.nonLoopbackHostRejected
        }
        guard let request = makeHTTPRequest(path: "/v1/daemon/health", method: "GET") else {
            throw ZDRTransportError.invalidEndpointURL
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ZDRTransportError.networkFailure(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }
        if http.statusCode == 403 {
            throw ZDRTransportError.untrustedHost
        }
        if http.statusCode == 429 {
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init) ?? 2
            throw ZDRTransportError.rateLimited(retryAfterSeconds: retryAfter)
        }
        guard http.statusCode == 200 else {
            throw ZDRTransportError.serverHealthCheckFailed
        }

        do {
            return try decoder.decode(DaemonHealthResponse.self, from: data)
        } catch {
            throw ZDRTransportError.serverHealthCheckFailed
        }
    }

    // MARK: - Durable Event Deduplication

    /// Returns `true` if the event should be forwarded, `false` if duplicate.
    func shouldForwardEvent(_ event: ServerEvent) -> Bool {
        guard case .durableEvent(let sessionID, let sessionEvent) = event else {
            return true
        }
        return durableEventDedup.insertIfNew("\(sessionID):\(sessionEvent.seq)")
    }

    // MARK: - Private Helpers

    private func hostHeaderValue() -> String {
        "\(host):\(port)"
    }

    private func makeHTTPRequest(path: String, method: String) -> URLRequest? {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = Int(port)
        components.path = path
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(hostHeaderValue(), forHTTPHeaderField: "Host")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // Explicitly omit Origin header on native iOS requests.
        request.setValue(nil, forHTTPHeaderField: "Origin")
        return request
    }

    internal func makeWebSocketRequest() -> URLRequest? {
        var components = URLComponents()
        components.scheme = "ws"
        components.host = host
        components.port = Int(port)
        components.path = "/v1/daemon/events"
        components.queryItems = [URLQueryItem(name: "token", value: authToken)]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(hostHeaderValue(), forHTTPHeaderField: "Host")
        request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        request.setValue(authToken, forHTTPHeaderField: "X-Zdr-Token")
        // Explicitly omit Origin header on native iOS requests.
        request.setValue(nil, forHTTPHeaderField: "Origin")
        return request
    }

    private func decodeServerEvent(from message: URLSessionWebSocketTask.Message) throws -> ServerEvent {
        let data: Data
        switch message {
        case .string(let text):
            data = Data(text.utf8)
        case .data(let raw):
            data = raw
        @unknown default:
            throw ZDRTransportError.protocolViolation
        }
        guard data.count <= Self.maxRequestBodyBytes + 16_384 else {
            throw ZDRTransportError.frameTooLarge
        }
        do {
            return try decoder.decode(ServerEvent.self, from: data)
        } catch {
            throw ZDRTransportError.protocolViolation
        }
    }

    private func receiveWithTimeout(
        _ wsTask: URLSessionWebSocketTask,
        timeoutSeconds: UInt64
    ) async throws -> URLSessionWebSocketTask.Message {
        try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
            group.addTask {
                try await wsTask.receive()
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

    private func processReceivedWebSocketMessage(_ message: URLSessionWebSocketTask.Message) -> Bool {
        do {
            let event = try decodeServerEvent(from: message)
            if shouldForwardEvent(event) {
                eventContinuation.yield(event)
            }
            return true
        } catch {
            handleReceiveLoopFailure(error)
            return false
        }
    }

    private func handleReceiveLoopFailure(_ error: Error) {
        let transportError = (error as? ZDRTransportError)
            ?? .networkFailure(error.localizedDescription)
        transition(to: .failed(transportError))
        eventContinuation.finish(throwing: transportError)
    }

    private func transition(to next: TransportConnectionState) {
        currentState = next
        stateContinuation.yield(next)
    }
}
