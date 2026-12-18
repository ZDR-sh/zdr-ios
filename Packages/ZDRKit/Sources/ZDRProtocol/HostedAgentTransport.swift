import Foundation

// MARK: - Transport seam

/// Everything the agent surface needs from the platform, one method per route
/// the gateway serves (`gateway/internal/agents`, `gateway/internal/chat`).
///
/// Every path is built from the configured origin and the agent's or the
/// conversation's id, so a caller cannot read another account's rows by
/// construction. `HostedAgentHTTPTransport` is the real implementation; tests
/// inject a fake to exercise the store without a network.
public protocol HostedAgentTransport: Sendable {
    /// POST /api/auth/session
    ///
    /// Exchanges the device API key (`Bearer`) for the `__Host-rd_session`
    /// cookie every `/api/*` account route reads. Idempotent when a session is
    /// already established unless `force` is `true` (e.g. after a 401).
    func bootstrapSession(force: Bool) async throws
    /// Wipes in-memory session/CSRF cookies and cached account state on Burn or sign-out.
    func resetSessionForBurn() async
    /// GET /api/agents
    func fetchHome() async throws -> HostedAgentHome
    /// POST /api/agents
    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome
    /// POST /api/agents with the runtime kind the home response named. The
    /// gateway accepts `kind` as an optional field; an empty/nil kind leaves
    /// the deployment's default in force.
    func createAgent(name: String, purpose: String, kind: String?) async throws -> HostedAgentHome
    /// GET /api/agents/{id}/settings
    func fetchAgentSettings(agentID: String) async throws -> HostedAgentSettings
    /// PATCH /api/agents/{id}/settings
    func updateAgentSettings(agentID: String, patch: HostedAgentSettingsPatch) async throws -> HostedAgentSettings
    /// POST /api/agents/{id}/conversation
    func bindConversation(agentID: String) async throws -> HostedAgentConversation
    /// GET /api/agents/{id}/runs
    func fetchRuns(agentID: String) async throws -> HostedAgentRunList
    /// GET /api/agents/{id}/events (a JSON snapshot of the newest transitions)
    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition]
    /// GET /api/chat/conversations/{id}/messages
    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage
    /// POST /api/agents/{id}/approvals/{approvalId}
    func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval
    /// POST /api/agents/{id}/pause | /resume
    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState
    /// POST /api/agents/{id}/rebuild
    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome
    /// DELETE /api/agents/{id}
    func deleteAgent(agentID: String) async throws
    /// POST /api/chat/turns, read as its server-sent event stream.
    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream
}

public extension HostedAgentTransport {
    func bootstrapSession(force: Bool) async throws {}
    func resetSessionForBurn() async {}
    /// Transports written before the kind picker did not carry a kind; they
    /// keep their old create behaviour. The HTTP transport sends it when set.
    func createAgent(name: String, purpose: String, kind: String?) async throws -> HostedAgentHome {
        try await createAgent(name: name, purpose: purpose)
    }
    /// A transport that does not serve the settings routes says so with a
    /// typed error rather than inventing an empty answer.
    func fetchAgentSettings(agentID: String) async throws -> HostedAgentSettings {
        throw HostedAgentError(
            kind: .unsupported,
            code: "settings_unavailable",
            detail: "This agent's settings are not available."
        )
    }
    func updateAgentSettings(agentID: String, patch: HostedAgentSettingsPatch) async throws -> HostedAgentSettings {
        throw HostedAgentError(
            kind: .unsupported,
            code: "settings_unavailable",
            detail: "This agent's settings are not available."
        )
    }
}

/// One turn stream plus the handle that ends it.
///
/// The turn has no stop route: the gateway stops the run when the request it is
/// writing goes away (`internal/chat/agent.go`, the reader-cancelled branch).
/// Cancelling the URLSession request is therefore the platform's stop, and
/// `cancel()` is that cancellation.
public final class HostedAgentTurnStream: @unchecked Sendable {
    public let events: AsyncThrowingStream<HostedAgentTurnEvent, Error>
    private let cancellation: @Sendable () -> Void

    public init(
        events: AsyncThrowingStream<HostedAgentTurnEvent, Error>,
        cancellation: @escaping @Sendable () -> Void
    ) {
        self.events = events
        self.cancellation = cancellation
    }

    public func cancel() {
        cancellation()
    }
}

// MARK: - HTTP implementation

/// The account API over HTTPS.
///
/// Authentication is the account session's, exactly as the web console uses it:
/// the `__Host-rd_session` cookie from the shared cookie store, the
/// `X-Account-Id` header naming the account, and, on every write, the
/// `X-CSRF-Token` double submit read from the `__Host-rd_csrf` cookie. The API
/// key is sent as a bearer token as well: `/v1/*` accepts it today, so sending
/// it costs nothing and keeps a deployment that accepts both working.
public actor HostedAgentHTTPTransport: HostedAgentTransport {
    public static let sessionCookieName = "__Host-rd_session"
    public static let csrfCookieName = "__Host-rd_csrf"
    public static let csrfHeaderName = "X-CSRF-Token"
    public static let accountHeaderName = "X-Account-Id"

    public nonisolated let apiOrigin: URL
    private let accountID: String
    private let apiKey: String
    private let session: URLSession
    private let ownsSession: Bool
    private let allowLoopbackForTesting: Bool
    private var cachedAccountID: String?
    /// In-memory session cookie captured from `Set-Cookie`, presented explicitly
    /// alongside any CSRF cookie so `__Host-` `Secure` cookies also work against
    /// plain-HTTP loopback development origins.
    private var sessionCookie: String?
    private var csrfCookieValue: String?
    /// Single-flight account-list read shared by concurrent requests on first load.
    private var accountLookup: Task<String?, Never>?

    private static let pathSegmentAllowedCharacters = CharacterSet.urlPathAllowed
        .subtracting(CharacterSet(charactersIn: "/?"))

    public init(
        apiOrigin: URL,
        accountID: String,
        apiKey: String,
        session: URLSession? = nil,
        allowLoopbackForTesting: Bool = false
    ) throws {
        try ZDRCloudTransport.validateOriginURL(apiOrigin, allowLoopback: allowLoopbackForTesting)
        self.apiOrigin = apiOrigin
        self.accountID = accountID
        self.apiKey = apiKey
        self.allowLoopbackForTesting = allowLoopbackForTesting
        if let session {
            self.session = session
            self.ownsSession = false
        } else {
            self.session = Self.makeSession()
            self.ownsSession = true
        }
    }

    deinit {
        accountLookup?.cancel()
        if ownsSession {
            session.invalidateAndCancel()
        }
    }

    internal nonisolated var sessionConfigurationForTesting: URLSessionConfiguration {
        session.configuration
    }

    internal nonisolated var hasRedirectBlockingDelegateForTesting: Bool {
        session.delegate is ZDRRedirectBlockingDelegate
    }

    /// The URLSession the app should use: ephemeral (zero disk cookie/credential persistence),
    /// TLS 1.3 minimum, zero URL cache, and redirect blocking so session cookies and Bearer tokens
    /// never leak across 3xx redirects. Session and CSRF cookies are managed strictly in memory.
    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv13
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        return URLSession(
            configuration: configuration,
            delegate: ZDRRedirectBlockingDelegate(),
            delegateQueue: nil
        )
    }

    // MARK: Requests

    private func request(
        path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: Data? = nil,
        timeout: TimeInterval = 30
    ) throws -> URLRequest {
        var components = URLComponents(url: apiOrigin, resolvingAgainstBaseURL: false)
        let basePath = components?.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        var encodedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !basePath.isEmpty {
            encodedPath = basePath + "/" + encodedPath
        }
        components?.percentEncodedPath = "/" + encodedPath
        components?.queryItems = query.isEmpty ? nil : query
        guard let url = components?.url else { throw HostedAgentError(kind: .invalidResponse) }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("ios", forHTTPHeaderField: "X-ZDR-Client")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        applySessionCookie(to: &request, url: url)
        if method != "GET", method != "HEAD" {
            if let body {
                request.httpBody = body
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            // The double submit the route group checks. Without the cookie the
            // request is still sent: the refusal re-issues it and `perform`
            // retries once with the fresh value.
            if let token = resolvedCSRFToken(for: url, response: nil) {
                request.setValue(token, forHTTPHeaderField: Self.csrfHeaderName)
            }
        }
        return request
    }

    private func applySessionCookie(to request: inout URLRequest, url: URL) {
        var cookies: [String] = []
        if let sessionCookie, !sessionCookie.isEmpty {
            cookies.append("\(Self.sessionCookieName)=\(sessionCookie)")
        }
        if let token = resolvedCSRFToken(for: url, response: nil), !token.isEmpty {
            cookies.append("\(Self.csrfCookieName)=\(token)")
        }
        if !cookies.isEmpty {
            request.setValue(cookies.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        }
    }

    private func rememberCookies(from http: HTTPURLResponse) {
        if let session = Self.extractSetCookieValue(named: Self.sessionCookieName, from: http) {
            sessionCookie = session
        }
        if let csrf = Self.extractSetCookieValue(named: Self.csrfCookieName, from: http) {
            csrfCookieValue = csrf
        }
    }

    internal nonisolated static func extractSetCookieValue(named name: String, from http: HTTPURLResponse) -> String? {
        let prefix = "\(name)="
        for (key, value) in http.allHeaderFields {
            guard (key as? String)?.caseInsensitiveCompare("Set-Cookie") == .orderedSame,
                  let header = value as? String,
                  !header.isEmpty else {
                continue
            }
            if let found = scanCookieValue(prefix: prefix, in: header) {
                return found
            }
        }
        return nil
    }

    private nonisolated static func scanCookieValue(prefix: String, in header: String) -> String? {
        var searchStart = header.startIndex
        while searchStart < header.endIndex,
              let range = header.range(of: prefix, range: searchStart..<header.endIndex) {
            let validBoundary: Bool
            if range.lowerBound == header.startIndex {
                validBoundary = true
            } else {
                let prev = header[header.index(before: range.lowerBound)]
                validBoundary = prev == "," || prev == ";" || prev.isWhitespace || prev.isNewline
            }
            if validBoundary {
                let valueStart = range.upperBound
                var valueEnd = valueStart
                while valueEnd < header.endIndex {
                    let ch = header[valueEnd]
                    if ch == ";" || ch == "," || ch.isWhitespace || ch.isNewline {
                        break
                    }
                    valueEnd = header.index(after: valueEnd)
                }
                if valueEnd > valueStart {
                    return String(header[valueStart..<valueEnd])
                }
            }
            searchStart = range.upperBound
        }
        return nil
    }

    private func resolvedCSRFToken(for url: URL, response: HTTPURLResponse?) -> String? {
        if let response,
           let parsed = Self.extractSetCookieValue(named: Self.csrfCookieName, from: response) {
            csrfCookieValue = parsed
            return parsed
        }
        if let csrfCookieValue, !csrfCookieValue.isEmpty {
            return csrfCookieValue
        }
        return Self.csrfToken(for: url, response: response, session: session)
    }

    /// The double-submit token for this origin, preferring a freshly re-issued
    /// `Set-Cookie` on a 403 refusal and falling back to the session's cookie store.
    private nonisolated static func csrfToken(
        for url: URL,
        response: HTTPURLResponse?,
        session: URLSession
    ) -> String? {
        if let response,
           let fields = response.allHeaderFields as? [String: String],
           let cookie = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
               .first(where: { $0.name == Self.csrfCookieName }) {
            return cookie.value
        }
        if let response,
           let parsed = extractSetCookieValue(named: Self.csrfCookieName, from: response) {
            return parsed
        }
        let storage = session.configuration.httpCookieStorage ?? HTTPCookieStorage.shared
        return storage.cookies(for: url)?.first(where: { $0.name == Self.csrfCookieName })?.value
    }

    private func perform(
        _ original: URLRequest,
        retryOnCSRF: Bool = true,
        allowAccountRetry: Bool = true,
        allowSessionRetry: Bool = true
    ) async throws -> Data {
        let (data, _) = try await performWithResponse(
            original,
            retryOnCSRF: retryOnCSRF,
            allowAccountRetry: allowAccountRetry,
            allowSessionRetry: allowSessionRetry
        )
        return data
    }

    private func performWithResponse(
        _ original: URLRequest,
        retryOnCSRF: Bool = true,
        allowAccountRetry: Bool = true,
        allowSessionRetry: Bool = true
    ) async throws -> (Data, HTTPURLResponse) {
        var request = original
        if allowAccountRetry,
           request.value(forHTTPHeaderField: Self.accountHeaderName) == nil,
           let account = await accountIdentifier() {
            request.setValue(account, forHTTPHeaderField: Self.accountHeaderName)
        }
        if let url = request.url {
            applySessionCookie(to: &request, url: url)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw Self.map(error)
        } catch {
            throw HostedAgentError(kind: .offline, detail: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw HostedAgentError(kind: .invalidResponse)
        }
        rememberCookies(from: http)
        if http.statusCode == 401,
           allowSessionRetry,
           !apiKey.isEmpty {
            try await bootstrapSession(force: true)
            var retry = original
            if let url = retry.url {
                applySessionCookie(to: &retry, url: url)
                if retry.httpMethod != "GET", retry.httpMethod != "HEAD",
                   let token = resolvedCSRFToken(for: url, response: nil) {
                    retry.setValue(token, forHTTPHeaderField: Self.csrfHeaderName)
                }
            }
            if let account = request.value(forHTTPHeaderField: Self.accountHeaderName) {
                retry.setValue(account, forHTTPHeaderField: Self.accountHeaderName)
            }
            return try await performWithResponse(
                retry,
                retryOnCSRF: retryOnCSRF,
                allowAccountRetry: allowAccountRetry,
                allowSessionRetry: false
            )
        }
        let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
        if http.statusCode == 403,
           retryOnCSRF,
           body?.error.code == "csrf" {
            // The refusal re-issues the CSRF cookie; the retry carries it.
            var retry = original
            if let url = request.url, let token = resolvedCSRFToken(for: url, response: http) {
                retry.setValue(token, forHTTPHeaderField: Self.csrfHeaderName)
            }
            if let account = request.value(forHTTPHeaderField: Self.accountHeaderName) {
                retry.setValue(account, forHTTPHeaderField: Self.accountHeaderName)
            }
            return try await performWithResponse(
                retry,
                retryOnCSRF: false,
                allowAccountRetry: allowAccountRetry,
                allowSessionRetry: allowSessionRetry
            )
        }
        // The account routes name the account in a header. A client that was
        // signed in before it knew the id learns it here, once, from the account
        // list, and the retry carries it.
        if allowAccountRetry,
           accountID.isEmpty,
           http.statusCode == 400,
           let code = body?.error.code,
           code == "account_required" || code == "invalid_account" {
            if let account = await refreshAccountIdentifier() {
                var retry = original
                retry.setValue(account, forHTTPHeaderField: Self.accountHeaderName)
                return try await performWithResponse(
                    retry,
                    retryOnCSRF: retryOnCSRF,
                    allowAccountRetry: false,
                    allowSessionRetry: allowSessionRetry
                )
            }
        }
        try Self.validate(http: http, data: data)
        return (data, http)
    }

    /// The account the `X-Account-Id` header names.
    ///
    /// Shared single-flight lookup: concurrent requests on initial load await
    /// the same `/api/accounts` read instead of re-entering the actor without
    /// `X-Account-Id`.
    private func accountIdentifier() async -> String? {
        if !accountID.isEmpty { return accountID }
        if let cachedAccountID { return cachedAccountID }
        if let lookup = accountLookup {
            return await lookup.value
        }
        let lookup = Task<String?, Never> { [weak self] in
            guard let self else { return nil }
            let ids = try? await self.readAccountIDs()
            let first = ids?.first
            await self.cacheAccount(first)
            return first
        }
        accountLookup = lookup
        let value = await lookup.value
        accountLookup = nil
        return value
    }

    private func cacheAccount(_ id: String?) {
        cachedAccountID = id
    }

    private func refreshAccountIdentifier() async -> String? {
        guard accountID.isEmpty else { return accountID }
        accountLookup?.cancel()
        accountLookup = nil
        cachedAccountID = nil
        return await accountIdentifier()
    }

    /// GET /api/accounts: the accounts the signed-in user is a member of.
    public func fetchAccountIDs() async throws -> [String] {
        try await readAccountIDs()
    }

    /// Reads `/api/accounts` directly without resolving `X-Account-Id` so it
    /// can never deadlock on `accountLookup` or recurse on 400.
    private func readAccountIDs() async throws -> [String] {
        struct AccountRow: Decodable { var id: String }
        var req = try request(path: "api/accounts")
        if let url = req.url {
            applySessionCookie(to: &req, url: url)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch let error as URLError {
            throw Self.map(error)
        } catch {
            throw HostedAgentError(kind: .offline, detail: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw HostedAgentError(kind: .invalidResponse)
        }
        rememberCookies(from: http)
        try Self.validate(http: http, data: data)
        let rows = try JSONDecoder().decode([AccountRow].self, from: data)
        return rows.map(\.id)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw HostedAgentError(kind: .invalidResponse)
        }
    }

    // MARK: Error mapping

    struct ErrorBody: Decodable {
        struct Detail: Decodable {
            var code: String
            var message: String
        }

        var error: Detail
    }

    static func map(_ error: URLError) -> HostedAgentError {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
             .cannotConnectToHost, .dataNotAllowed, .internationalRoamingOff,
             .secureConnectionFailed, .serverCertificateUntrusted, .timedOut,
             .cannotLoadFromNetwork:
            return HostedAgentError(kind: .offline, detail: error.localizedDescription)
        case .cancelled:
            return HostedAgentError(kind: .streamClosed, detail: "the request was cancelled")
        default:
            return HostedAgentError(kind: .serverUnavailable, detail: error.localizedDescription)
        }
    }

    static func map(_ error: ZDRTransportError) -> HostedAgentError {
        switch error {
        case .networkFailure(let detail):
            return HostedAgentError(kind: .offline, detail: detail)
        case .protocolViolation, .frameTooLarge:
            return HostedAgentError(kind: .invalidResponse, detail: error.localizedDescription)
        default:
            return HostedAgentError(kind: .streamClosed, detail: error.localizedDescription)
        }
    }

    private static func validate(http: HTTPURLResponse, data: Data) throws {
        guard !(200..<300).contains(http.statusCode) else { return }
        let requestID = http.value(forHTTPHeaderField: "X-Request-Id")
        let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
        let code = body?.error.code
        let detail = body?.error.message
        let retryAfter = (http.value(forHTTPHeaderField: "Retry-After")).flatMap(Int.init)

        switch http.statusCode {
        case 300..<400:
            throw HostedAgentError(
                kind: .forbidden,
                status: http.statusCode,
                code: code ?? "redirect_blocked",
                requestID: requestID,
                detail: detail ?? "Redirects are not permitted on account routes."
            )
        case 401:
            throw HostedAgentError(kind: .notSignedIn, status: 401, code: code, requestID: requestID, detail: detail)
        case 402:
            throw HostedAgentError(kind: .paymentRequired, status: 402, code: code, requestID: requestID, detail: detail)
        case 403:
            throw HostedAgentError(kind: .forbidden, status: 403, code: code, requestID: requestID, detail: detail)
        case 404:
            throw HostedAgentError(kind: .notFound, status: 404, code: code, requestID: requestID, detail: detail)
        case 409:
            throw HostedAgentError(kind: .conflict, status: 409, code: code, requestID: requestID, detail: detail)
        case 410:
            throw HostedAgentError(kind: .gone, status: 410, code: code, requestID: requestID, detail: detail)
        case 429:
            throw HostedAgentError(
                kind: .rateLimited,
                status: 429,
                code: code,
                requestID: requestID,
                retryAfterSeconds: retryAfter,
                detail: detail
            )
        case 500..<600:
            throw HostedAgentError(
                kind: .serverUnavailable,
                status: http.statusCode,
                code: code,
                requestID: requestID,
                detail: detail
            )
        default:
            throw HostedAgentError(
                kind: .invalidResponse,
                status: http.statusCode,
                code: code,
                requestID: requestID,
                detail: detail
            )
        }
    }

    // MARK: Session exchange & home/lifecycle

    /// Whether the transport holds a session cookie (either in memory or in the
    /// session's cookie storage).
    public func sessionEstablished() async -> Bool {
        if let sessionCookie, !sessionCookie.isEmpty { return true }
        guard let url = try? request(path: "api/agents").url else { return false }
        return (session.configuration.httpCookieStorage ?? HTTPCookieStorage.shared)
            .cookies(for: url)?
            .contains(where: { $0.name == Self.sessionCookieName }) ?? false
    }

    /// Drops the session and CSRF cookies held by this transport and its cookie
    /// store, and cancels any in-flight account lookup.
    public func resetSessionForBurn() async {
        accountLookup?.cancel()
        accountLookup = nil
        cachedAccountID = nil
        forgetSession()
    }

    private func forgetSession() {
        sessionCookie = nil
        csrfCookieValue = nil
        let storage = session.configuration.httpCookieStorage ?? HTTPCookieStorage.shared
        guard let url = try? request(path: "api/agents").url else { return }
        let cookies = storage.cookies(for: url) ?? []
        for cookie in cookies where cookie.name == Self.sessionCookieName || cookie.name == Self.csrfCookieName {
            storage.deleteCookie(cookie)
        }
    }

    public func bootstrapSession(force: Bool) async throws {
        if force {
            forgetSession()
        } else if await sessionEstablished() {
            return
        }
        let body = Data("{}".utf8)
        let req = try request(path: "api/auth/session", method: "POST", body: body)
        var data: Data
        var response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch let error as URLError {
            throw Self.map(error)
        } catch {
            throw HostedAgentError(kind: .offline, detail: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw HostedAgentError(kind: .invalidResponse)
        }
        rememberCookies(from: http)
        if http.statusCode == 403,
           let url = req.url,
           let token = resolvedCSRFToken(for: url, response: http) {
            var retry = req
            retry.setValue(token, forHTTPHeaderField: Self.csrfHeaderName)
            applySessionCookie(to: &retry, url: url)
            do {
                (data, response) = try await session.data(for: retry)
            } catch let error as URLError {
                throw Self.map(error)
            } catch {
                throw HostedAgentError(kind: .offline, detail: error.localizedDescription)
            }
            guard let retried = response as? HTTPURLResponse else {
                throw HostedAgentError(kind: .invalidResponse)
            }
            rememberCookies(from: retried)
            if retried.statusCode == 404 || retried.statusCode == 405 {
                return
            }
            try Self.validate(http: retried, data: data)
        } else if http.statusCode == 404 || http.statusCode == 405 {
            return
        } else {
            try Self.validate(http: http, data: data)
        }
        accountLookup?.cancel()
        accountLookup = nil
        cachedAccountID = nil
    }

    public func fetchHome() async throws -> HostedAgentHome {
        let data = try await perform(try request(path: "api/agents"))
        return try decode(HostedAgentHome.self, data)
    }

    public func createAgent(name: String, purpose: String) async throws -> HostedAgentHome {
        try await createAgent(name: name, purpose: purpose, kind: nil)
    }

    public func createAgent(name: String, purpose: String, kind: String?) async throws -> HostedAgentHome {
        var payload: [String: String] = ["name": name, "purpose": purpose]
        // `kind` is optional on POST /api/agents: an absent or empty kind gets
        // the deployment's default. Send it only when the home response named
        // one, so an older gateway that ignores the field keeps working.
        if let kind = kind?.trimmingCharacters(in: .whitespacesAndNewlines), !kind.isEmpty {
            payload["kind"] = kind
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        // Provisioning a machine takes minutes, not seconds.
        let request = try request(path: "api/agents", method: "POST", body: body, timeout: 300)
        let data = try await perform(request)
        return try decode(HostedAgentHome.self, data)
    }

    public func updateProfile(agentID: String, name: String?, purpose: String?) async throws -> HostedAgentHome {
        var payload: [String: String] = [:]
        if let name { payload["name"] = name }
        if let purpose { payload["purpose"] = purpose }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let request = try request(path: "api/agents/\(escaped(agentID))", method: "PATCH", body: body)
        let data = try await perform(request)
        return try decode(HostedAgentHome.self, data)
    }

    // MARK: Agent settings

    public func fetchAgentSettings(agentID: String) async throws -> HostedAgentSettings {
        let data = try await perform(try request(path: "api/agents/\(escaped(agentID))/settings"))
        return try decode(HostedAgentSettings.self, data)
    }

    public func updateAgentSettings(agentID: String, patch: HostedAgentSettingsPatch) async throws -> HostedAgentSettings {
        let body = try JSONEncoder().encode(patch)
        let request = try request(
            path: "api/agents/\(escaped(agentID))/settings",
            method: "PATCH",
            body: body
        )
        let data = try await perform(request)
        return try decode(HostedAgentSettings.self, data)
    }

    public func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        let request = try request(path: "api/agents/\(escaped(agentID))/conversation", method: "POST")
        let data = try await perform(request)
        return try decode(HostedAgentConversation.self, data)
    }

    public func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState {
        let action = paused ? "pause" : "resume"
        let request = try request(path: "api/agents/\(escaped(agentID))/\(action)", method: "POST")
        let data = try await perform(request)
        struct StateAnswer: Decodable { var state: String }
        let answer = try decode(StateAnswer.self, data)
        return HostedAgentState(wire: answer.state)
    }

    public func rebuild(agentID: String, note: String) async throws -> HostedAgentHome {
        let body = try JSONEncoder().encode(["note": note])
        let request = try request(
            path: "api/agents/\(escaped(agentID))/rebuild",
            method: "POST",
            body: body,
            timeout: 300
        )
        let data = try await perform(request)
        return try decode(HostedAgentHome.self, data)
    }

    public func deleteAgent(agentID: String) async throws {
        let request = try request(path: "api/agents/\(escaped(agentID))", method: "DELETE")
        _ = try await perform(request)
    }

    // MARK: Runs and transitions

    public func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        let data = try await perform(try request(path: "api/agents/\(escaped(agentID))/runs"))
        return try decode(HostedAgentRunList.self, data)
    }

    public func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] {
        let data = try await perform(try request(path: "api/agents/\(escaped(agentID))/events"))
        return try decode(HostedAgentTransitionList.self, data).events
    }

    // MARK: Approvals

    public func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval {
        let payload: [String: String]
        switch decision {
        case .allow:
            payload = ["decision": "approve", "scope": "once"]
        case .deny:
            payload = ["decision": "deny"]
        case .allowSession:
            payload = ["decision": "approve", "scope": "session"]
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let request = try request(
            path: "api/agents/\(escaped(agentID))/approvals/\(escaped(approvalID))",
            method: "POST",
            body: body
        )
        let data = try await perform(request)
        struct Answer: Decodable { var approval: HostedAgentApproval }
        return try decode(Answer.self, data).approval
    }

    // MARK: Transcript

    public func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        var query: [URLQueryItem] = []
        if let sequence {
            query.append(URLQueryItem(name: "after", value: String(sequence)))
        }
        let req = try request(
            path: "api/chat/conversations/\(escaped(conversationID))/messages",
            query: query
        )
        let (data, http) = try await performWithResponse(req)
        let messages = try decode([HostedAgentMessage].self, data)
        let hasMore = (http.value(forHTTPHeaderField: "X-Has-More")).map { $0.lowercased() == "true" } ?? false
        return HostedAgentMessagePage(messages: messages, hasMore: hasMore)
    }

    // MARK: Turn stream

    public func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        let (stream, continuation) = AsyncThrowingStream<HostedAgentTurnEvent, Error>.makeStream()
        let session = self.session
        let initialAccount = await accountIdentifier()

        let task = Task { [weak self] in
            do {
                var payload: [String: Any] = [
                    "messages": [["role": "user", "content": text]],
                    "stream": true,
                    "stream_options": ["include_usage": true],
                    "conversation_id": conversationID,
                    "turn_id": turnID,
                ]
                // The product's model is the deployment default; when the home
                // response named none, omit the field and let the platform pick
                // its own default rather than inventing a model id here.
                if !model.isEmpty {
                    payload["model"] = model
                }
                let body = try JSONSerialization.data(withJSONObject: payload)
                guard let transportForInit = self else {
                    continuation.finish()
                    return
                }
                var currentRequest = try await transportForInit.makeTurnRequest(body: body, account: initialAccount)
                var retriedCSRF = false
                var retriedAccount = false
                var retriedSession = false

                var opened: ZDRChunkedHTTPStreamDelegate.OpenResult!
                while opened == nil {
                    try Task.checkCancellation()
                    let (http, chunks) = try await ZDRChunkedHTTPStreamDelegate.open(
                        request: currentRequest,
                        on: session
                    )
                    if let transport = self {
                        await transport.rememberCookies(from: http)
                    }
                    if !(200..<300).contains(http.statusCode) {
                        var errorData = Data()
                        for try await chunk in chunks {
                            if errorData.count < 64 * 1024 {
                                let remaining = 64 * 1024 - errorData.count
                                errorData.append(chunk.prefix(remaining))
                            }
                            if errorData.count >= 64 * 1024 { break }
                        }
                        let errorBody = try? JSONDecoder().decode(ErrorBody.self, from: errorData)
                        if http.statusCode == 401,
                           !retriedSession,
                           let transport = self {
                            retriedSession = true
                            try? await transport.bootstrapSession(force: true)
                            if let url = currentRequest.url {
                                currentRequest = await transport.refreshTurnCookies(on: currentRequest, url: url)
                            }
                            continue
                        }
                        if http.statusCode == 403,
                           !retriedCSRF,
                           errorBody?.error.code == "csrf" {
                            retriedCSRF = true
                            if let url = currentRequest.url,
                               let token = Self.csrfToken(for: url, response: http, session: session) {
                                currentRequest.setValue(token, forHTTPHeaderField: Self.csrfHeaderName)
                                if let transport = self {
                                    currentRequest = await transport.refreshTurnCookies(on: currentRequest, url: url)
                                }
                            }
                            continue
                        }
                        if http.statusCode == 400,
                           !retriedAccount,
                           let code = errorBody?.error.code,
                           code == "account_required" || code == "invalid_account",
                           let transport = self,
                           transport.accountID.isEmpty,
                           let refreshed = await transport.refreshAccountIdentifier() {
                            retriedAccount = true
                            currentRequest.setValue(refreshed, forHTTPHeaderField: Self.accountHeaderName)
                            continue
                        }
                        try Self.validate(http: http, data: errorData)
                    }
                    opened = (http, chunks)
                }

                let (_, chunks) = opened!

                // Chunked SSE line scanning: splits on `0x0A` across Data slices
                // while enforcing the 4 MiB line/frame ceiling without byte-by-byte
                // async iteration overhead.
                var parser = HostedAgentSSEFrameParser()
                var lineBuffer = Data()
                var droppingLine = false
                let maxLineBytes = HostedAgentSSEFrameParser.maxFrameBytes

                func emitLine(_ data: Data) -> Bool {
                    let lineText = String(decoding: data, as: UTF8.self)
                    if let frame = parser.ingest(line: lineText),
                       let event = HostedAgentTurnFrameDecoder.event(for: frame) {
                        continuation.yield(event)
                        switch event {
                        case .done, .failure, .stopped:
                            // `run.failed code=stopped` / `run.stopped` is the
                            // terminal frame of a stopped run; the stream is
                            // over even when no `[DONE]` follows.
                            continuation.finish()
                            return true
                        default:
                            return false
                        }
                    }
                    return false
                }

                for try await chunk in chunks {
                    try Task.checkCancellation()
                    var cursor = chunk.startIndex
                    while cursor < chunk.endIndex {
                        if let newlineIndex = chunk[cursor...].firstIndex(of: 0x0A) {
                            let segment = chunk[cursor..<newlineIndex]
                            cursor = chunk.index(after: newlineIndex)
                            if droppingLine {
                                droppingLine = false
                                lineBuffer.removeAll(keepingCapacity: true)
                                continue
                            }
                            if lineBuffer.isEmpty {
                                if segment.count <= maxLineBytes {
                                    if emitLine(Data(segment)) { return }
                                }
                            } else if lineBuffer.count + segment.count <= maxLineBytes {
                                lineBuffer.append(segment)
                                let completed = lineBuffer
                                lineBuffer.removeAll(keepingCapacity: true)
                                if emitLine(completed) { return }
                            } else {
                                lineBuffer.removeAll(keepingCapacity: true)
                            }
                        } else {
                            let remainder = chunk[cursor..<chunk.endIndex]
                            cursor = chunk.endIndex
                            if !droppingLine {
                                if lineBuffer.count + remainder.count > maxLineBytes {
                                    lineBuffer.removeAll(keepingCapacity: true)
                                    droppingLine = true
                                } else {
                                    lineBuffer.append(remainder)
                                }
                            }
                        }
                    }
                }
                if !droppingLine, !lineBuffer.isEmpty {
                    if emitLine(lineBuffer) { return }
                }
                if let frame = parser.finish(),
                   let event = HostedAgentTurnFrameDecoder.event(for: frame) {
                    continuation.yield(event)
                    if case .done = event {
                        continuation.finish()
                        return
                    }
                    if case .failure = event {
                        continuation.finish()
                        return
                    }
                    if case .stopped = event {
                        continuation.finish()
                        return
                    }
                }
                // A stream that ends without [DONE] is a drop, not a success.
                continuation.finish(throwing: HostedAgentError(kind: .streamClosed, detail: "the stream ended without [DONE]"))
            } catch is CancellationError {
                continuation.finish()
            } catch {
                continuation.finish(throwing: Self.mapTurnStreamError(error))
            }
        }

        // Cancelling the URLSession request closes the connection; the gateway
        // reads that as the customer's stop and marks the run stopped.
        return HostedAgentTurnStream(events: stream) {
            task.cancel()
            continuation.finish()
        }
    }

    internal nonisolated static func mapTurnStreamError(_ error: Error) -> HostedAgentError {
        if let hosted = error as? HostedAgentError {
            return hosted
        }
        if let transportErr = error as? ZDRTransportError {
            return Self.map(transportErr)
        }
        if let urlErr = error as? URLError {
            return Self.map(urlErr)
        }
        return HostedAgentError(kind: .streamClosed, detail: String(describing: error))
    }

    private func refreshTurnCookies(on request: URLRequest, url: URL) -> URLRequest {
        var updated = request
        applySessionCookie(to: &updated, url: url)
        if let token = resolvedCSRFToken(for: url, response: nil) {
            updated.setValue(token, forHTTPHeaderField: Self.csrfHeaderName)
        }
        return updated
    }

    private func makeTurnRequest(body: Data, account: String?) throws -> URLRequest {
        var components = URLComponents(url: apiOrigin, resolvingAgainstBaseURL: false)
        let basePath = components?.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        var encodedPath = "api/chat/turns"
        if !basePath.isEmpty { encodedPath = basePath + "/" + encodedPath }
        components?.percentEncodedPath = "/" + encodedPath
        guard let url = components?.url else { throw HostedAgentError(kind: .invalidResponse) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        // A turn can be long; the stream is the deadline, not the request.
        request.timeoutInterval = 60 * 60
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("ios", forHTTPHeaderField: "X-ZDR-Client")
        if let account, !account.isEmpty {
            request.setValue(account, forHTTPHeaderField: Self.accountHeaderName)
        }
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        applySessionCookie(to: &request, url: url)
        if let token = resolvedCSRFToken(for: url, response: nil) {
            request.setValue(token, forHTTPHeaderField: Self.csrfHeaderName)
        }
        return request
    }

    private func escaped(_ component: String) -> String {
        component.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowedCharacters) ?? component
    }
}
