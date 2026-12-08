import Foundation

// MARK: - Transport Connection State & Mode

public enum TransportConnectionState: Sendable, Equatable {
    case disconnected
    case connecting
    case handshaking
    case connected(serverVersion: String, zdrEnforced: Bool)
    case reconnecting(attempt: Int)
    case failed(ZDRTransportError)
}

public enum HarnessTransportMode: Sendable, Equatable, Hashable {
    case loopback(host: String, port: UInt16)
    case remoteLAN(harnessID: String, endpoint: String)
    case remoteTailscale(harnessID: String, endpoint: String)
    case remoteBlindRelay(harnessID: String, roomID: String)

    public var connectionLabel: String {
        switch self {
        case .loopback:
            return "Local simulator"
        case .remoteLAN:
            return "Direct on Wi-Fi"
        case .remoteTailscale:
            return "Private network"
        case .remoteBlindRelay:
            return "Private relay"
        }
    }
}

// MARK: - Transport Error (100% Plain-English Non-Disclosure Compliant)

public typealias TransportError = ZDRTransportError

public enum ZDRTransportError: Error, LocalizedError, Sendable, Equatable {
    case nonLoopbackHostRejected
    case insecureTransportBlocked
    case invalidEndpointURL
    case invalidVerificationURL
    case notConnected
    case unauthorized
    case untrustedHost
    case insufficientBalance
    case rateLimited(retryAfterSeconds: Int)
    case zdrRetentionUnverified
    case zdrRouteUnavailable
    case imageEndpointUnserved
    case contextWindowExceeded
    case serverHealthCheckFailed
    case handshakeFailed
    case peerRevoked
    case frameTooLarge
    case protocolViolation
    case commandRejected(code: String, message: String)
    case timeout
    case deviceLoginDenied
    case deviceLoginExpired
    case deviceKeyLimitReached
    case validationFailed(WireValidationError)
    case networkFailure(String)
    case serverError(statusCode: Int)

    public var errorDescription: String? {
        switch self {
        case .nonLoopbackHostRejected:
            return "Local direct connections only allow this computer on loopback."
        case .insecureTransportBlocked:
            return "An encrypted connection is required. Request blocked."
        case .invalidEndpointURL:
            return "The connection address is not valid."
        case .invalidVerificationURL:
            return "Sign-in could not be verified. Please try again."
        case .notConnected:
            return "Your paired computer is not connected."
        case .unauthorized:
            return "Your session expired or your key is invalid. Please sign in again."
        case .untrustedHost:
            return "The connection was rejected by the local computer."
        case .insufficientBalance:
            return "No usage credit remaining on this account."
        case .rateLimited(let seconds):
            if seconds > 0 {
                return "Too many requests. Try again in \(seconds) seconds."
            }
            return "Too many requests. Please wait a moment and try again."
        case .zdrRetentionUnverified:
            return "Private serving could not be verified. Request blocked."
        case .zdrRouteUnavailable:
            return "Stopped before sending. Zero-retention routing is currently unavailable."
        case .imageEndpointUnserved:
            return "Dedicated image generation is not active on this server yet."
        case .contextWindowExceeded:
            return "This conversation is too long for the selected model. Start a new chat or shorten your message."
        case .serverHealthCheckFailed:
            return "Could not verify the local computer is ready for private sessions."
        case .handshakeFailed:
            return "Could not establish a private connection with your computer."
        case .peerRevoked:
            return "This device was removed on your computer. Pair it again to reconnect."
        case .frameTooLarge:
            return "The message exceeded the maximum allowed size."
        case .protocolViolation:
            return "Received an unexpected response from the connection."
        case .commandRejected(_, let message):
            let cleaned = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? "The action could not be completed on your computer." : cleaned
        case .timeout:
            return "The connection timed out. Check that your computer is awake and online."
        case .deviceLoginDenied:
            return "Sign-in was canceled."
        case .deviceLoginExpired:
            return "The sign-in code expired. Start sign-in again."
        case .deviceKeyLimitReached:
            return "Your account reached its device key limit. Revoke an unused key at zdr.sh."
        case .validationFailed(let err):
            return err.localizedDescription
        case .networkFailure:
            return "Could not reach the server. Check your internet connection and try again."
        case .serverError:
            return "The service returned an unexpected error. Please try again."
        }
    }
}

// MARK: - Core Transport Protocols

public protocol HarnessTransport: Sendable {
    var mode: HarnessTransportMode { get }
    var stateStream: AsyncStream<TransportConnectionState> { get }
    var eventStream: AsyncThrowingStream<ServerEvent, Error> { get }

    func connect() async throws
    func disconnect() async
    func send(_ command: ClientCommand, requestID: String) async throws -> ServerEvent
}

// MARK: - Cloud Inference Types & Protocol

public struct CloudChatMessage: Codable, Sendable, Equatable {
    public let role: MessageRole
    public let content: String
    public let toolCallID: String?
    public let imageDataURLs: [String]
    public let toolCalls: [CloudToolCall]?

    private enum CodingKeys: String, CodingKey {
        case role
        case content
        case toolCallID = "tool_call_id"
        case imageDataURLs = "image_data_urls"
        case toolCalls = "tool_calls"
    }

    public init(
        role: MessageRole,
        content: String,
        toolCallID: String? = nil,
        imageDataURLs: [String] = [],
        toolCalls: [CloudToolCall]? = nil
    ) {
        self.role = role
        self.content = content
        self.toolCallID = toolCallID
        self.imageDataURLs = imageDataURLs
        self.toolCalls = toolCalls
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.role = try container.decode(MessageRole.self, forKey: .role)
        self.content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
        self.toolCallID = try container.decodeIfPresent(String.self, forKey: .toolCallID)
        self.imageDataURLs = try container.decodeIfPresent([String].self, forKey: .imageDataURLs) ?? []
        self.toolCalls = try container.decodeIfPresent([CloudToolCall].self, forKey: .toolCalls)
    }
}

public struct CloudToolDefinition: Codable, Sendable, Equatable {
    public let name: String
    public let description: String
    public let parameters: JSONValue

    public init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

public struct CloudChatRequest: Sendable, Equatable {
    public let model: String
    public let messages: [CloudChatMessage]
    public let effort: ReasoningEffort
    public let maxTokens: Int
    public let fallbackModels: [String]
    public let tools: [CloudToolDefinition]

    public init(
        model: String = ZDRModelCatalog.defaultModelID,
        messages: [CloudChatMessage],
        effort: ReasoningEffort = .medium,
        maxTokens: Int = 8192,
        fallbackModels: [String] = [],
        tools: [CloudToolDefinition] = []
    ) {
        self.model = model
        self.messages = messages
        self.effort = effort
        self.maxTokens = maxTokens
        self.fallbackModels = fallbackModels
        self.tools = tools
    }
}

public enum CloudStreamEvent: Sendable, Equatable {
    case meta(ZdrResponseMeta)
    case chunk(StreamChunk)
    case completed
}

public struct DeviceLoginStartResponse: Codable, Sendable, Equatable {
    public let deviceCode: String
    public let userCode: String
    public let verificationURI: String
    public let verificationURIComplete: String
    public let expiresIn: UInt64
    public let interval: UInt64

    private enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case verificationURIComplete = "verification_uri_complete"
        case expiresIn = "expires_in"
        case interval
    }

    public init(
        deviceCode: String,
        userCode: String,
        verificationURI: String,
        verificationURIComplete: String,
        expiresIn: UInt64,
        interval: UInt64
    ) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURI = verificationURI
        self.verificationURIComplete = verificationURIComplete
        self.expiresIn = expiresIn
        self.interval = interval
    }
}

public enum DeviceLoginPollResult: Sendable, Equatable {
    case pending
    case slowDown(intervalSeconds: UInt64)
    case approved(apiKey: String, accountName: String, baseURL: String)
    case denied
    case expired
    case keyLimitReached
}

public protocol CloudInferenceTransport: Sendable {
    func fetchModels() async throws -> [ZdrModelInfo]
    func fetchAccount() async throws -> ZdrAccountProfile
    func fetchUsage() async throws -> ZdrUsageSummary
    func streamChatCompletion(_ request: CloudChatRequest) -> AsyncThrowingStream<CloudStreamEvent, Error>
}

// MARK: - Strict Redirect-Blocking Delegate & Hardened Ephemeral URLSession Factory

/// Strict `URLSessionTaskDelegate` that refuses all HTTP redirections so authenticated API
/// requests, WebSocket upgrades, and cloud image downloads can NEVER follow 3xx redirects
/// or leak `Authorization: Bearer` tokens to redirected hosts.
public final class ZDRRedirectBlockingDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    public override init() {
        super.init()
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public enum ZDRURLSessionFactory: Sendable {
    /// Hardened ephemeral session enforcing TLS 1.3 minimum, zero URLCache (`nil`),
    /// zero cookies, and strict HTTP redirect blocking by default.
    public static func makeEphemeralTLS13Session(
        delegate: URLSessionDelegate? = nil,
        timeoutIntervalForRequest: TimeInterval = 60,
        timeoutIntervalForResource: TimeInterval = 300,
        protocolClasses: [AnyClass]? = nil
    ) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.tlsMinimumSupportedProtocolVersion = .TLSv13
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = timeoutIntervalForRequest
        config.timeoutIntervalForResource = timeoutIntervalForResource
        if let protocolClasses {
            config.protocolClasses = protocolClasses
        }
        let effectiveDelegate = delegate ?? ZDRRedirectBlockingDelegate()
        return URLSession(configuration: config, delegate: effectiveDelegate, delegateQueue: nil)
    }

    /// Ephemeral session for loopback or local private-subnet transports with zero cache/cookies
    /// and strict HTTP redirect blocking by default.
    public static func makeLocalEphemeralSession(
        delegate: URLSessionDelegate? = nil,
        timeoutIntervalForRequest: TimeInterval = 30,
        timeoutIntervalForResource: TimeInterval = 300,
        protocolClasses: [AnyClass]? = nil
    ) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = timeoutIntervalForRequest
        config.timeoutIntervalForResource = timeoutIntervalForResource
        if let protocolClasses {
            config.protocolClasses = protocolClasses
        }
        let effectiveDelegate = delegate ?? ZDRRedirectBlockingDelegate()
        return URLSession(configuration: config, delegate: effectiveDelegate, delegateQueue: nil)
    }
}
