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
    /// Signs the phone in with the account API key it holds: the key is the
    /// credential, and the answer is the `__Host-rd_session` cookie every
    /// account route reads. The account API authenticates a browser session,
    /// and a phone has none — the device login mints a key, and `/api/*` is
    /// mounted behind the session — so this is the exchange that makes the
    /// surface reachable at all.
    ///
    /// Idempotent: the transport keeps the cookie the deployment answers with,
    /// and a second call on a live session is one request. A deployment that
    /// does not serve the route (404/405) leaves the client with the bearer
    /// token, which the account API answers 401: the caller reports signed out
    /// rather than pretending. The default implementation is a no-op, which is
    /// what a test's fake transport wants.
    func bootstrapSession(force: Bool) async throws
    /// GET /api/agents
    func fetchHome() async throws -> HostedAgentHome
    /// POST /api/agents
    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome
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
    /// A deployment that serves no session exchange leaves the client with the
    /// bearer key, and the routes that need a session answer 401; a fake
    /// transport in a test needs no session at all. Neither has anything to do
    /// here, so the default is a no-op and only the real transport overrides it.
    func bootstrapSession(force: Bool) async throws {}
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

    public let apiOrigin: URL
    private let accountID: String
    private let apiKey: String
    private let session: URLSession
    private var cachedAccountID: String?
    /// The session cookie the platform issued, kept here rather than only in the
    /// shared store. The cookie is `__Host-`-prefixed and `Secure`, and a
    /// development deployment answers on plain http: a cookie jar that refuses
    /// it would leave every account route 401 with no way to see why. The
    /// transport reads the answer's `Set-Cookie` and presents it, which is what
    /// the jar was doing for a browser.
    private var sessionCookie: String?
    /// The account-list read the first request starts; the rest await it.
    private var accountLookup: Task<String?, Never>?

    public init(
        apiOrigin: URL,
        accountID: String,
        apiKey: String,
        session: URLSession = .shared
    ) {
        self.apiOrigin = apiOrigin
        self.accountID = accountID
        self.apiKey = apiKey
        self.session = session
    }

    /// The URLSession the app should use: the shared cookie store (so the
    /// session cookie sign-in left is presented) and no caching for the account
    /// API, whose answers are all `no-store`.
    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.httpShouldSetCookies = true
        configuration.httpCookieStorage = .shared
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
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
        let basePath = components?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        var path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !basePath.isEmpty {
            path = basePath + "/" + path
        }
        components?.path = "/" + path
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
            if let token = csrfToken(for: url) {
                request.setValue(token, forHTTPHeaderField: Self.csrfHeaderName)
            }
        }
        return request
    }

    /// Presents the session cookie the platform issued, plus the CSRF token the
    /// double submit needs. The two travel together: a request that carries one
    /// and not the other is refused (401 or 403) with no way to tell which.
    private func applySessionCookie(to request: inout URLRequest, url: URL) {
        guard let sessionCookie else { return }
        var cookies = ["\(Self.sessionCookieName)=\(sessionCookie)"]
        if let token = csrfToken(for: url) {
            cookies.append("\(Self.csrfCookieName)=\(token)")
        }
        request.setValue(cookies.joined(separator: "; "), forHTTPHeaderField: "Cookie")
    }

    /// The session the platform issued in this answer, when it carried one.
    private func rememberSession(from http: HTTPURLResponse) {
        let header = http.allHeaderFields
            .compactMap { key, value -> String? in
                guard (key as? String)?.caseInsensitiveCompare("Set-Cookie") == .orderedSame else { return nil }
                return value as? String
            }
            .joined(separator: "\n")
        guard !header.isEmpty else { return }
        let pattern = "\(Self.sessionCookieName)=([^;,\\s]+)"
        guard let match = header.range(of: pattern, options: .regularExpression) else { return }
        let pair = String(header[match])
        sessionCookie = String(pair.dropFirst(Self.sessionCookieName.count + 1))
    }

    /// The double-submit token for this origin, from the shared cookie store.
    /// `URLSession` attaches cookies to the request by itself; a header the
    /// browser derives from one has to be read explicitly.
    private func csrfToken(for url: URL) -> String? {
        let storage = session.configuration.httpCookieStorage ?? HTTPCookieStorage.shared
        return storage.cookies(for: url)?.first(where: { $0.name == Self.csrfCookieName })?.value
    }

    private func perform(_ original: URLRequest, retryOnCSRF: Bool = true) async throws -> Data {
        try await performAnswer(original, retryOnCSRF: retryOnCSRF).data
    }

    /// The same exchange as `perform`, with the response: the transcript read
    /// needs `X-Has-More` from the answer, and a request that skips this path
    /// also skips the account header and the CSRF retry.
    private func performAnswer(
        _ original: URLRequest,
        retryOnCSRF: Bool = true
    ) async throws -> (data: Data, http: HTTPURLResponse) {
        var request = original
        if request.value(forHTTPHeaderField: Self.accountHeaderName) == nil,
           let account = await accountIdentifier() {
            request.setValue(account, forHTTPHeaderField: Self.accountHeaderName)
        }
        var data: Data
        var response: URLResponse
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
        let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
        if http.statusCode == 403,
           retryOnCSRF,
           body?.error.code == "csrf" {
            // The refusal re-issues the CSRF cookie; the retry carries it.
            var retry = original
            if let url = request.url, let token = csrfToken(for: url) {
                retry.setValue(token, forHTTPHeaderField: Self.csrfHeaderName)
            }
            return try await performAnswer(retry, retryOnCSRF: false)
        }
        // The account routes name the account in a header. A client that was
        // signed in before it knew the id learns it here, once, from the account
        // list, and the retry carries it.
        if http.statusCode == 400,
           let code = body?.error.code,
           code == "account_required" || code == "invalid_account",
           request.value(forHTTPHeaderField: Self.accountHeaderName) == nil {
            cachedAccountID = nil
            if let account = await accountIdentifier() {
                var retry = original
                retry.setValue(account, forHTTPHeaderField: Self.accountHeaderName)
                return try await performAnswer(retry, retryOnCSRF: retryOnCSRF)
            }
        }
        try Self.validate(http: http, data: data)
        return (data, http)
    }

    /// The account the `X-Account-Id` header names.
    ///
    /// The app's sign-in mints an API key, and the account routes identify the
    /// account by header and session; the client reads the id from the account
    /// list when it was not given one. A deployment with one account answers
    /// with that account, which is what a phone with one signed-in account has.
    private func accountIdentifier() async -> String? {
        if !accountID.isEmpty { return accountID }
        if let cachedAccountID { return cachedAccountID }
        // The read is shared, not repeated: the first request that needs the id
        // starts it, and every request that arrives while it is in flight awaits
        // that one. A "in flight" flag alone leaks, because the actor re-enters
        // at the await: the concurrent reads of a load (transcript, runs,
        // events) then found no id and went out without `X-Account-Id`, which
        // the account routes answer 400 account_required.
        if let lookup = accountLookup {
            return await lookup.value
        }
        let lookup = Task { [weak self] () -> String? in
            guard let self else { return nil }
            // The read must not go through `perform`, which is waiting on this
            // very task for the account header: it would wait on itself.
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

    private func cacheAccount(_ id: String?) async {
        cachedAccountID = id
    }

    /// GET /api/accounts: the accounts the signed-in user is a member of.
    public func fetchAccountIDs() async throws -> [String] {
        try await readAccountIDs()
    }

    /// The account list, read without resolving the account header: the read is
    /// what learns the header, so it cannot need one.
    private func readAccountIDs() async throws -> [String] {
        struct AccountRow: Decodable { var id: String }
        var request = try request(path: "api/accounts")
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
        rememberSession(from: http)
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

    private static func validate(http: HTTPURLResponse, data: Data) throws {
        guard !(200..<300).contains(http.statusCode) else { return }
        let requestID = http.value(forHTTPHeaderField: "X-Request-Id")
        let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
        let code = body?.error.code
        let detail = body?.error.message
        let retryAfter = (http.value(forHTTPHeaderField: "Retry-After")).flatMap(Int.init)

        switch http.statusCode {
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

    // MARK: Home and lifecycle

    /// The account session, as the transport can see it. The cookie is
    /// HttpOnly, so the store reads it here rather than in JS: it is the one
    /// fact that says whether `/api/*` will answer.
    public func sessionEstablished() async -> Bool {
        if sessionCookie != nil { return true }
        guard let url = try? request(path: "api/agents").url else { return false }
        return (session.configuration.httpCookieStorage ?? HTTPCookieStorage.shared)
            .cookies(for: url)?
            .contains(where: { $0.name == Self.sessionCookieName }) ?? false
    }

    /// Drops the session cookie the transport holds, so the next exchange is
    /// not short-circuited by a cookie the platform has already forgotten.
    private func forgetSession() async {
        sessionCookie = nil
        let storage = session.configuration.httpCookieStorage ?? HTTPCookieStorage.shared
        guard let url = try? request(path: "api/agents").url else { return }
        let sessionCookies = storage.cookies(for: url) ?? []
        for cookie in sessionCookies where cookie.name == Self.sessionCookieName {
            storage.deleteCookie(cookie)
        }
    }

    public func bootstrapSession(force: Bool) async throws {
        // The cookie this transport holds is not proof the platform still has
        // the session: a revoked or expired one stays in the store until the
        // next answer says otherwise. `force` is that answer, and the caller
        // asks for it after a 401 rather than trusting the cookie.
        if force {
            await forgetSession()
        } else if await sessionEstablished() {
            return
        }
        let body = Data("{}".utf8)
        var request = try request(path: "api/auth/session", method: "POST", body: body)
        // No account header: the account is what the session is for, so the
        // exchange cannot need one. Going through `perform` would resolve the
        // account first, and that read answers 401 until the session exists.
        if let token = csrfToken(for: request.url!) {
            request.setValue(token, forHTTPHeaderField: Self.csrfHeaderName)
        }
        var data: Data
        var response: URLResponse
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
        rememberSession(from: http)
        if http.statusCode == 403, let token = csrfToken(for: request.url!) {
            // The double submit the route group checks: the refusal carried a
            // fresh token, and the retry carries it.
            var retry = request
            retry.setValue(token, forHTTPHeaderField: Self.csrfHeaderName)
            (data, response) = try await session.data(for: retry)
            guard let retried = response as? HTTPURLResponse else {
                throw HostedAgentError(kind: .invalidResponse)
            }
            if retried.statusCode == 404 || retried.statusCode == 405 {
                return
            }
            try Self.validate(http: retried, data: data)
        } else if http.statusCode == 404 || http.statusCode == 405 {
            // A deployment before the exchange: the key is sent as a bearer by
            // every request anyway, and the routes answer 401. The caller says
            // signed out; nothing is guessed.
            return
        } else {
            try Self.validate(http: http, data: data)
        }
        // The account id lookup that ran before the session existed answered
        // 401 and remembered it; with a session the next request has to read it
        // again, or every call would go without `X-Account-Id` and be refused
        // account_required.
        cachedAccountID = nil
    }

    public func fetchHome() async throws -> HostedAgentHome {
        let data = try await perform(try request(path: "api/agents"))
        return try decode(HostedAgentHome.self, data)
    }

    public func createAgent(name: String, purpose: String) async throws -> HostedAgentHome {
        let body = try JSONEncoder().encode(["name": name, "purpose": purpose])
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
        let request = try request(
            path: "api/chat/conversations/\(escaped(conversationID))/messages",
            query: query
        )
        // The read carries the account header and the CSRF retry like every
        // other account route; the answer's `X-Has-More` is the page's cursor.
        let (data, http) = try await performAnswer(request)
        let messages = try decode([HostedAgentMessage].self, data)
        let hasMore = (http.value(forHTTPHeaderField: "X-Has-More")).map { $0 == "true" } ?? false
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
        let body: Data
        do {
            // The request body is the chat completion the route documents: the
            // conversation to append to, the turn the client will name it by,
            // and the streaming options the route forces anyway.
            body = try JSONSerialization.data(withJSONObject: [
                "model": model,
                "messages": [["role": "user", "content": text]],
                "stream": true,
                "stream_options": ["include_usage": true],
                "conversation_id": conversationID,
                "turn_id": turnID,
            ])
        } catch {
            continuation.finish(throwing: HostedAgentError(kind: .invalidResponse))
            return HostedAgentTurnStream(events: stream) { continuation.finish() }
        }
        let session = self.session
        let account = await accountIdentifier()
        let request: URLRequest
        do {
            request = try makeTurnRequest(body: body, account: account)
        } catch {
            continuation.finish(throwing: error)
            return HostedAgentTurnStream(events: stream) { continuation.finish() }
        }

        let task = Task {
            do {
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw HostedAgentError(kind: .invalidResponse)
                }
                if !(200..<300).contains(http.statusCode) {
                    var data = Data()
                    for try await byte in bytes {
                        data.append(byte)
                        if data.count > 64 * 1024 { break }
                    }
                    try Self.validate(http: http, data: data)
                    continuation.finish()
                    return
                }

                // The body is read as bytes and split here rather than with
                // `AsyncBytes.lines`: the framing is the paper protocol's, the
                // line ceiling is ours, and a line that runs away is dropped
                // instead of buffered without bound.
                var parser = HostedAgentSSEFrameParser()
                var line = [UInt8]()
                var droppingLine = false

                for try await byte in bytes {
                    try Task.checkCancellation()
                    if byte == 0x0A {
                        let text = String(decoding: line, as: UTF8.self)
                        line.removeAll(keepingCapacity: true)
                        let dropped = droppingLine
                        droppingLine = false
                        guard !dropped else { continue }
                        if let frame = parser.ingest(line: text),
                           let event = HostedAgentTurnFrameDecoder.event(for: frame) {
                            continuation.yield(event)
                            // [DONE] and an error frame both end the turn; a
                            // dropped connection does not, and is reported as
                            // the drop it is.
                            switch event {
                            case .done, .failure:
                                continuation.finish()
                                return
                            default:
                                break
                            }
                        }
                    } else if !droppingLine {
                        line.append(byte)
                        if line.count > HostedAgentSSEFrameParser.maxFrameBytes {
                            line.removeAll(keepingCapacity: true)
                            droppingLine = true
                        }
                    }
                }
                if !droppingLine, !line.isEmpty,
                   let frame = parser.ingest(line: String(decoding: line, as: UTF8.self)),
                   let event = HostedAgentTurnFrameDecoder.event(for: frame) {
                    continuation.yield(event)
                    switch event {
                    case .done, .failure:
                        continuation.finish()
                        return
                    default:
                        break
                    }
                }
                if let frame = parser.finish(),
                   let event = HostedAgentTurnFrameDecoder.event(for: frame) {
                    continuation.yield(event)
                    switch event {
                    case .done, .failure:
                        continuation.finish()
                        return
                    default:
                        break
                    }
                }
                // A stream that ends without [DONE] is a drop, not a success.
                continuation.finish(throwing: HostedAgentError(kind: .streamClosed, detail: "the stream ended without [DONE]"))
            } catch is CancellationError {
                continuation.finish()
            } catch let error as HostedAgentError {
                continuation.finish(throwing: error)
            } catch let error as URLError {
                continuation.finish(throwing: Self.map(error))
            } catch {
                continuation.finish(throwing: HostedAgentError(kind: .streamClosed, detail: String(describing: error)))
            }
        }

        // Cancelling the URLSession request closes the connection; the gateway
        // reads that as the customer's stop and marks the run stopped.
        return HostedAgentTurnStream(events: stream) {
            task.cancel()
            continuation.finish()
        }
    }

    private func makeTurnRequest(body: Data, account: String?) throws -> URLRequest {
        var components = URLComponents(url: apiOrigin, resolvingAgainstBaseURL: false)
        let basePath = components?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        var path = "api/chat/turns"
        if !basePath.isEmpty { path = basePath + "/" + path }
        components?.path = "/" + path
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
        if let sessionCookie {
            request.setValue("\(Self.sessionCookieName)=\(sessionCookie)", forHTTPHeaderField: "Cookie")
        }
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        let storage = session.configuration.httpCookieStorage ?? HTTPCookieStorage.shared
        if let token = storage.cookies(for: url)?.first(where: { $0.name == Self.csrfCookieName })?.value {
            request.setValue(token, forHTTPHeaderField: Self.csrfHeaderName)
        }
        return request
    }

    private func escaped(_ component: String) -> String {
        component.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? component
    }
}
